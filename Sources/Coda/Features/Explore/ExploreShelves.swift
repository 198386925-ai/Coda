import SwiftUI

/// The explore page's browse content: every enabled platform's charts, then one
/// two-row cover shelf per playlist category with all platforms' playlists.
struct ExploreShelves: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    @ObservedObject private var catalog = ExploreCatalog.shared

    var body: some View {
        PageSectionStack(spacing: HomeLayout.sectionSpacing) {
            if aggregate.browsingProviders.contains(where: { $0.supports(.toplists) }) {
                ExploreToplists(providers: aggregate.browsingProviders)
                    .pageSection(kind: "explore-toplists", estimatedHeight: 620)
            }
            ForEach(catalog.categories) { category in
                ExploreCategoryShelf(category: category)
                    .pageSection(kind: "explore-category", estimatedHeight: 480)
            }
        }
        .task(id: ExploreCatalog.providers) { await catalog.load() }
    }
}

/// The charts of every aggregated platform in one shelf.
private struct ExploreToplists: View {
    let providers: [MusicProvider]
    private var phoneLayout = PhonePageLayout()
    @ObservedObject private var model = HomeViewModel.aggregateToplists

    init(providers: [MusicProvider]) { self.providers = providers }

    var body: some View {
        // The container keeps the shelf exactly one row of the lazy stack.
        VStack(alignment: .leading, spacing: 0) {
            HomeToplistsSection(model: model, contentInset: phoneLayout.contentInset)
            if model.toplists.isEmpty, !model.loadingModules.contains(.toplists) {
                HStack(spacing: Theme.Spacing.control) {
                    Text("暂无内容").foregroundStyle(.secondary)
                    Button("重试") { Task { await model.loadToplists(of: providers, force: true) } }
                }
                .font(Theme.Typography.secondary)
                .frame(maxWidth: .infinity, minHeight: 64)
            }
        }
        .environment(\.denseTrackRows, true)
        .accessibilityIdentifier("exploreToplists")
        .task(id: providers) { await model.loadToplists(of: providers) }
    }
}

private struct ExploreCategoryShelf: View {
    let category: ExploreCategory
    private var phoneLayout = PhonePageLayout()
    @Environment(\.openDestination) private var openDestination
    @ObservedObject private var model: ExploreCategoryModel

    init(category: ExploreCategory) {
        self.category = category
        model = .shared(category.title)
    }

    /// Same cover size as the home shelves and radar cards.
    private var cardWidth: CGFloat { HomeLayout.coverSize }

    var body: some View {
        VStack(alignment: .leading, spacing: HomeLayout.headerSpacing) {
            SectionHeader(title: LocalizedStringKey(category.title), action: {
                openDestination(.exploreCategory(category.title))
            })
                .frame(maxWidth: .infinity, minHeight: HomeLayout.headerHeight, alignment: .leading)
                .padding(.horizontal, phoneLayout.contentInset)

            if model.items.isEmpty, let error = model.errorMessage {
                HStack(spacing: Theme.Spacing.control) {
                    Text(error).foregroundStyle(.secondary).lineLimit(2)
                    Button("重试") { Task { await model.refresh(category, force: true) } }
                }
                .font(Theme.Typography.secondary)
                .frame(maxWidth: .infinity, minHeight: 64)
                .padding(.horizontal, phoneLayout.contentInset)
            } else if model.items.isEmpty, !model.isLoading, model.isSettled {
                Text("暂无歌单")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                HomeCoverShelf(items: model.items, loading: pageLoading, cardWidth: cardWidth) { item in
                    NavigationLink(value: Destination.playlist(item.playlist.id)) {
                        PlaylistCoverCard(playlist: item.playlist, size: cardWidth,
                                          cornerRadius: HomeLayout.coverCornerRadius, badge: item.provider) {
                            Task { await ExplorePlayback.play(item.playlist) }
                        }
                    }
                    .buttonStyle(.interactiveCard)
                }
            }
        }
        .accessibilityIdentifier("exploreShelf-\(category.title)")
        .task(id: ExploreCategoryModel.refreshKey(of: category)) { await model.refresh(category) }
    }

    private var pageLoading: HorizontalPageLoading {
        .init(hasMore: model.hasMore, isLoading: model.isLoading, error: model.errorMessage,
              loadMore: { await model.loadMore() }, revision: model.revision)
    }
}

/// The full playlist list of one 精选 category, opened from its shelf header.
struct ExploreCategoryView: View {
    let title: String
    private var phoneLayout = PhonePageLayout()
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    @ObservedObject private var catalog = ExploreCatalog.shared
    @ObservedObject private var model: ExploreCategoryModel

    init(category: String) {
        title = category
        model = .shared(category)
    }

    var body: some View {
        let category = catalog.category(titled: title) ?? ExploreCategory(title: title, sources: [])
        ScenePreservingScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.section) {
                CardGrid {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        NavigationLink(value: Destination.playlist(item.playlist.id)) {
                            PlaylistCoverCard(playlist: item.playlist, badge: item.provider) {
                                Task { await ExplorePlayback.play(item.playlist) }
                            }
                        }
                        .buttonStyle(.cardPress)
                        .staggeredAppearance(index: index % 10, id: "explore-category-\(item.id)")
                    }
                }
                .padding(.horizontal, phoneLayout.contentInset)
                .pageHeaderTopPadding(8)

                if model.isLoading {
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Spacing.phonePage)
                } else if let error = model.errorMessage {
                    ErrorStateView(message: error) { Task { await model.loadMore() } }
                } else if model.hasMore {
                    Color.clear.frame(height: 1)
                        .onAppear { Task { await model.loadMore() } }
                } else if model.items.isEmpty, model.isSettled {
                    EmptyStateView(icon: "music.note.list", title: "暂无歌单")
                        .padding(.vertical, Theme.Spacing.section)
                }

                PlayerClearanceSpacer()
            }
        }
        .navigationTitle(LocalizedStringKey(title))
        .task { await catalog.load() }
        .task(id: ExploreCategoryModel.refreshKey(of: category)) { await model.refresh(category) }
    }
}

private enum ExplorePlayback {
    @MainActor
    static func play(_ playlist: PlaylistSummary) async {
        do {
            let detail = try await MusicLibrary.playlistDetail(id: playlist.id)
            var tracks = detail.playlist.tracks
            if tracks.isEmpty {
                tracks = try await MusicLibrary.songDetails(ids: Array(detail.playlist.trackIds.prefix(500).map(\.id))).songs
            }
            guard !Task.isCancelled else { return }
            PlayerService.shared.play(tracks: tracks, source: .playlist(playlist.id),
                                      context: .playlist(id: playlist.id, name: playlist.name))
        } catch {
            ToastCenter.shared.show(error.localizedDescription)
        }
    }
}

/// 精选 in kumone's shape: category chips over a two-column playlist grid.
/// Categories and playlists are Coda's own explore feeds; 「全部」 is the
/// first (recommended) category.
struct KumoneExploreView: View {
    @ObservedObject private var catalog = ExploreCatalog.shared
    @State private var selectedTitle: String?

    private var categories: [ExploreCategory] { catalog.categories }
    private var selected: ExploreCategory? {
        if let selectedTitle, let match = categories.first(where: { $0.title == selectedTitle }) { return match }
        return categories.first
    }

    var body: some View {
        ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if os(iOS)
                AppTabRootTitleHeader(pageGapBelow: 2)
                #endif
                chips
                if let selected {
                    KumoneExploreGrid(category: selected)
                        .id(selected.title)
                        .padding(.top, 18)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                }
                PlayerClearanceSpacer()
            }
            .appTabRootTitleLift()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .appTabRootNavigationTitle(String(localized: "精选"))
        .task(id: ExploreCatalog.providers) { await catalog.load() }
    }

    private var chips: some View {
        ScenePreservingScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: String(localized: "全部"), isOn: selectedTitle == nil) { selectedTitle = nil }
                ForEach(categories.dropFirst()) { category in
                    chip(title: category.title, isOn: selectedTitle == category.title) {
                        selectedTitle = category.title
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 0)
            .padding(.bottom, 2)
        }
    }

    private func chip(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isOn ? .semibold : .medium))
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .frame(height: 27)
                .background(isOn ? Color(red: 0xEC / 255, green: 0x49 / 255, blue: 0x49 / 255)
                                 : Color.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.pressable)
    }
}

private struct KumoneExploreGrid: View {
    let category: ExploreCategory
    @ObservedObject private var model: ExploreCategoryModel

    init(category: ExploreCategory) {
        self.category = category
        model = .shared(category.title)
    }

    var body: some View {
        Group {
            if model.items.isEmpty, let error = model.errorMessage {
                HStack(spacing: Theme.Spacing.control) {
                    Text(error).foregroundStyle(.secondary).lineLimit(2)
                    Button("重试") { Task { await model.refresh(category, force: true) } }
                }
                .font(Theme.Typography.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
                .padding(.horizontal, 24)
            } else if model.items.isEmpty, !model.isLoading, model.isSettled {
                Text("暂无歌单").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)],
                          spacing: 20) {
                    ForEach(model.items) { item in
                        NavigationLink(value: Destination.playlist(item.playlist.id)) {
                            KumonePlaylistCard(playlist: item.playlist)
                        }
                        .buttonStyle(.cardPress)
                    }
                }
                .padding(.horizontal, 24)
                if model.isLoading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 8)
                } else if model.hasMore {
                    Color.clear.frame(height: 1)
                        .onAppear { Task { await model.loadMore() } }
                }
            }
        }
        .task(id: ExploreCategoryModel.refreshKey(of: category)) { await model.refresh(category) }
    }
}

/// Square cover, play-count badge, two-line 13pt title, no subtitle.
private struct KumonePlaylistCard: View {
    let playlist: PlaylistSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .topTrailing) {
                    CachedAsyncImage(url: playlist.coverURL?.resizedImageURL(512))
                        .frame(width: geo.size.width, height: geo.size.width)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
                    if playlist.playCount > 0 {
                        PlayCountBadge(count: playlist.playCount).padding(6)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            Text(playlist.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
        }
        .contentShape(Rectangle())
    }
}
