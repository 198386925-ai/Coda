import SwiftUI

/// The bottom bar's search button, while a playlist page is showing,
/// searches that playlist in place instead of jumping to the search tab.
///
/// Pages register a token in a stack: the same playlist opened in two
/// places, or in two tabs, keeps one registration per page instance, and
/// only the topmost visible page answers. Registering by playlist ID made
/// the second page steal (and then unregister) the first page's search,
/// and a tab switch left the button bound to the previous tab's page.
@MainActor
final class PlaylistBottomSearch: ObservableObject {
    static let shared = PlaylistBottomSearch()
    @Published private(set) var request = 0
    private var stack: [UUID] = []

    var topToken: UUID? { stack.last }

    func activate(token: UUID) {
        stack.removeAll { $0 == token }
        stack.append(token)
    }

    func deactivate(token: UUID) {
        stack.removeAll { $0 == token }
    }

    func requestSearch() { request += 1 }
}

private struct PlaylistPageVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Whether this page's tab is the one on screen. Every tab stays
    /// mounted in the custom tab interface, so appearance alone cannot
    /// tell which playlist page the bottom search belongs to.
    var playlistPageVisible: Bool {
        get { self[PlaylistPageVisibleKey.self] }
        set { self[PlaylistPageVisibleKey.self] = newValue }
    }
}

/// System search field for the playlist page: on iOS 26 it lives in the
/// bottom bar, presented by the bar's search button or by the tab bar
/// intercept above. Filters the current page, never leaves it.
struct PlaylistBottomSearchField: ViewModifier {
    @Binding var text: String
    @Binding var presented: Bool
    let enabled: Bool

    func body(content: Content) -> some View {
        #if os(iOS)
        if enabled, #available(iOS 17.0, *) {
            content.searchable(text: $text, isPresented: $presented,
                               prompt: Text("在歌单中搜索"))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct PlaylistSearchActionKey: LayoutValueKey {
    static let defaultValue = false
}

/// Fill one horizontal bar. Text controls share the available width while
/// icon-only actions retain a compact hit target; search participates in the row.
struct PlaylistActionLayout: Layout {
    var spacing: CGFloat

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        guard !subviews.isEmpty else { return [] }
        let gap = min(spacing, width / CGFloat(max(1, subviews.count * 4)))
        let icons = subviews.map { !$0[PlaylistSearchActionKey.self] && $0.sizeThatFits(.unspecified).width <= 44 }
        let iconCount = icons.filter { $0 }.count
        let flexibleCount = subviews.count - iconCount
        let usable = max(0, width - gap * CGFloat(subviews.count - 1))
        let iconWidth = min(44, usable / CGFloat(subviews.count))
        let flexibleWidth = flexibleCount > 0
            ? max(0, usable - CGFloat(iconCount) * iconWidth) / CGFloat(flexibleCount) : iconWidth
        var x: CGFloat = 0
        return icons.map { icon in
            let itemWidth = icon ? iconWidth : flexibleWidth
            defer { x += itemWidth + gap }
            return CGRect(x: x, y: 0, width: itemWidth, height: 44)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let idealWidth = subviews.reduce(CGFloat.zero) { $0 + $1.sizeThatFits(.unspecified).width }
            + spacing * CGFloat(max(0, subviews.count - 1))
        return CGSize(width: max(1, proposal.width ?? idealWidth), height: subviews.isEmpty ? 0 : 44)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.midX, y: bounds.minY + frame.midY),
                       anchor: .center, proposal: ProposedViewSize(frame.size))
        }
    }
}


struct PlaylistDetailView: View {
    let playlistID: Int
    var isLikedList = false
    var recommendationContext: RecommendationContext?
    var onDeleted: (() -> Void)?

    @State private var refreshGate = PanelRefreshGate()
    @StateObject private var model: PlaylistContent
    // Only the network state is observed, not the whole download manager:
    // a progress tick must not re-evaluate the entire playlist page.
    @State private var network = DownloadManager.shared.network
    // This page only sends playback commands; individual rows observe playback.
    private let player = PlayerService.shared
    @EnvironmentObject private var account: AccountStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.playlistPageVisible) private var pageVisible
    @State private var showFullDescription = false
    @State private var isSubscribing = false
    @State private var confirmUnsubscribe = false
    @State private var isDeleting = false
    @State private var confirmDelete = false
    @State private var showRename = false
    @State private var isRenaming = false
    @State private var playlistName = ""
    @State private var heartbeatTask: Task<Void, Never>?
    @State private var undoRemoval: (track: Track, index: Int)?
    @State private var undoTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @State private var searchFocused = false
    @ObservedObject private var bottomSearch = PlaylistBottomSearch.shared
    @State private var bottomSearchToken = UUID()
    #if os(iOS)
    @State private var showSearch = false
    #endif

    init(playlistID: Int, isLikedList: Bool = false, recommendationContext: RecommendationContext? = nil, onDeleted: (() -> Void)? = nil) {
        self.playlistID = playlistID
        self.isLikedList = isLikedList
        self.recommendationContext = recommendationContext
        self.onDeleted = onDeleted
        _model = StateObject(wrappedValue: PlaylistContent(playlistID: playlistID))
    }

    /// The library summary for this playlist, from whichever account list
    /// holds it. It is refreshed with the library, so it is the newest
    /// name/cover/count the page has.
    private var summary: PlaylistSummary? {
        if provider == account.provider {
            return account.userPlaylists.first { $0.id == playlistID }
        }
        return AggregateMode.shared.playlists(of: provider).first { $0.id == playlistID }
    }

    /// Account metadata is already available when the sidebar opens liked songs.
    /// Keep its real header mounted while the async snapshot/network load fills
    /// in the tracks, rather than swapping a skeleton for a different hierarchy.
    private var displayedDetail: PlaylistDetail? {
        if model.loadedScope == account.offlineScope, var detail = model.detail {
            // Name, cover and count follow the newest summary, not the
            // snapshot the tracks came from.
            if let summary {
                detail.name = summary.name
                if let cover = summary.coverURL { detail.coverImgUrl = cover }
                detail.trackCount = max(summary.trackCount, detail.trackIds.count)
            }
            return detail
        }
        guard account.authenticatedAccountID != nil, let summary,
              isLikedList || summary.isLikedSongsList else { return nil }
        return PlaylistDetail(summary: summary)
    }

    private var isOwnPlaylist: Bool {
        if provider != account.provider {
            if AggregateMode.shared.owns(creatorID: displayedDetail?.creator?.userId, on: provider) {
                return true
            }
            // Profile not loaded yet: a playlist in the account's own list
            // that is not a subscription is the account's own.
            return summary.map { !$0.subscribed } ?? false
        }
        if let userID = account.profile?.userId,
           let creatorID = displayedDetail?.creator?.userId {
            return creatorID == userID
        }
        // The profile has not arrived: do not demote the user's own
        // playlist to someone else's and hide rename/delete.
        return summary.map { !$0.subscribed } ?? isLikedList
    }

    /// The platform this playlist belongs to.
    private var provider: MusicProvider { account.provider(for: playlistID) }

    private var isLikedPlaylist: Bool {
        isLikedList || (displayedDetail?.specialType == 5 && isOwnPlaylist)
    }

    private var isCompact: Bool { phoneLayout.isEnabled }
    private var isOffline: Bool { network.isKnown && !network.connected }

    var phoneLayout = PhonePageLayout()
    private var usesPhoneHeader: Bool { phoneLayout.isEnabled }

    private var supportsPlaylistSearch: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    private var isSearchActive: Bool {
        #if os(iOS)
        return supportsPlaylistSearch && showSearch
        #else
        return false
        #endif
    }

    /// VIP / no-copyright / delisted marks for the rows.
    private var playabilities: [Int: TrackPlayability] {
        Dictionary(uniqueKeysWithValues: model.tracks.map { track in
            (track.id, track.playability(privilege: model.privileges[track.id],
                                          isLoggedIn: account.isLoggedIn(on: provider),
                                          vipType: account.vipType))
        })
    }

    var body: some View {
        ScrollViewReader { proxy in
            onlineContent
                #if os(iOS)
                .modifier(PlaylistBottomSearchField(text: $model.filter,
                                                    presented: $showSearch,
                                                    enabled: phoneLayout.isEnabled))
                .onAppear { if pageVisible { bottomSearch.activate(token: bottomSearchToken) } }
                .onDisappear { bottomSearch.deactivate(token: bottomSearchToken) }
                .onChange(of: pageVisible) { visible in
                    if visible { bottomSearch.activate(token: bottomSearchToken) }
                    else { bottomSearch.deactivate(token: bottomSearchToken) }
                }
                .onChange(of: bottomSearch.request) { _ in
                    if bottomSearch.topToken == bottomSearchToken { showSearch = true }
                }
                #endif
                .onReceive(DownloadManager.shared.$network) { network = $0 }
                .onDisappear {
                    heartbeatTask?.cancel()
                    heartbeatTask = nil
                }
                .panelRefresh(key: "playlist:\(playlistID):\(account.sessionRevision):\(account.libraryRevision):\(network.isKnown):\(network.connected)") {
                    await loadPlaylist(force: $0)
                }

        }
        .phoneCoverFlow(title: displayedDetail?.name ?? "", tracks: model.loadedScope == account.offlineScope ? playable : [],
                        isLoading: model.isLoading, cover: displayedDetail?.coverURL, source: displayedDetail?.playSource ?? .playlist(playlistID),
                        context: displayedDetail.map { .playlist(id: playlistID, name: $0.name) })
        .overlay(alignment: .bottom) { undoBar }
        .confirmationDialog("删除歌单？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除歌单", role: .destructive) { deletePlaylist() }
            Button("取消", role: .cancel) {}
        } message: { Text("歌单将从当前音乐账户中删除。") }
        .confirmationDialog("取消收藏歌单？", isPresented: $confirmUnsubscribe, titleVisibility: .visible) {
            Button("取消收藏", role: .destructive) {
                if let detail = displayedDetail { performToggleSubscribe(detail) }
            }
            Button("保留收藏", role: .cancel) {}
        } message: { Text("歌单会从你的收藏中移除，之后可以重新收藏。") }
        .alert("重命名歌单", isPresented: $showRename) {
            TextField("歌单名称", text: $playlistName)
            Button("保存") { renamePlaylist() }
                .disabled(playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) {}
        } message: {
            if playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("歌单名称不能为空。")
            }
        }
    }

    @ViewBuilder
    private var undoBar: some View {
        if let undoRemoval {
            HStack(spacing: Theme.Spacing.component) {
                Text("已删除「\(undoRemoval.track.name)」")
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("撤销") { undoRemove() }
                    .fontWeight(.semibold)
            }
            .font(Theme.Typography.secondary)
            .padding(.horizontal, Theme.Spacing.page)
            .padding(.vertical, Theme.Spacing.component)
            .compatGlass(in: Capsule())
            .padding(.horizontal, Theme.Layout.contentInset)
            .padding(.bottom, Theme.Spacing.page)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func renamePlaylist() {
        let name = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isRenaming, !isDeleting, isOwnPlaylist, !isLikedPlaylist else { return }
        guard !isOffline else {
            ToastCenter.shared.show(String(localized: "离线时不能重命名，联网后再试"))
            return
        }
        isRenaming = true
        Task {
            defer { isRenaming = false }
            do {
                let verified = try await MusicProviderContext.scope(provider) {
                    try await PlatformCatalogStore.shared.renamePlaylist(id: playlistID, name: name)
                }
                model.detail?.name = verified
                account.renameCreatedPlaylist(id: playlistID, name: verified)
                await model.persistSnapshot()
                ToastCenter.shared.show("歌单已重命名")
            } catch { ToastCenter.shared.show(error.localizedDescription) }
        }
    }

    private func deletePlaylist() {
        guard !isDeleting, !isRenaming, !showRename, isOwnPlaylist, !isLikedPlaylist else { return }
        guard !isOffline else {
            ToastCenter.shared.show(String(localized: "离线时不能删除歌单，联网后再试"))
            return
        }
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                try await MusicProviderContext.scope(provider) {
                    try await MusicLibrary.deletePlaylist(id: playlistID)
                }
                account.removeCreatedPlaylist(id: playlistID)
                await PlaylistSnapshotStore.shared.delete(id: playlistID)
                player.forgetPlaylist(id: playlistID)
                await account.refreshLibrary()
                ToastCenter.shared.show("歌单已删除")
                if let onDeleted { onDeleted() } else { dismiss() }
            } catch { ToastCenter.shared.show("删除失败：\(error.localizedDescription)") }
        }
    }

    private func loadPlaylist(force: Bool = true) async {
        let key = "\(playlistID):\(account.offlineScope ?? "pending"):\(account.libraryRevision):\(isOffline)"
        guard let ticket = refreshGate.begin(key: key, lifetime: 300, force: force) else { return }
        let allowNetwork = !isOffline
        await model.load(allowNetwork: allowNetwork, summary: summary)
        refreshGate.finish(ticket, success: allowNetwork && model.errorMessage == nil && model.detail != nil)
    }

    /// Play-all: the search results while searching, otherwise the whole
    /// playlist — loaded first, with any shortfall said out loud.
    private func playAll(_ detail: PlaylistDetail) {
        if model.isSearching {
            let results = model.filteredTracks
            guard !results.isEmpty else { return }
            player.play(tracks: results, source: detail.playSource,
                        context: .playlist(id: playlistID, name: detail.name))
            return
        }
        Task {
            let complete = await model.loadAll(summary: summary)
            guard !playable.isEmpty else { return }
            if !complete {
                ToastCenter.shared.show(String(localized:
                    "歌单还没载完，先播放已载入的 \(playable.count)/\(detail.trackCount) 首"))
            }
            player.play(tracks: playable, source: detail.playSource,
                        context: .playlist(id: playlistID, name: detail.name))
        }
    }

    @ViewBuilder
    private var onlineContent: some View {
        Group {
            if let detail = displayedDetail {
                let filteredTracks = model.loadedScope == account.offlineScope ? model.filteredTracks : []
                let hasSearchQuery = model.isSearching
                SongCollectionSplitPage {
                    collectionHeader(detail)
                } content: {
                    #if os(iOS)
                    if isSearchActive && !usesPhoneHeader {
                        HStack(spacing: Theme.Spacing.tight) {
                            PlaylistSearchField(text: $model.filter, isFocused: $searchFocused)
                            Button("取消") {
                                model.filter = ""
                                searchFocused = false
                                withAnimation(AppAnimation.standard) { showSearch = false }
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, Theme.Spacing.small)
                        }
                        .frame(height: 52)
                        .padding(.horizontal, isCompact ? 8 : Theme.Layout.contentInset - 8)
                        .padding(.top, Theme.Spacing.small)
                        .transition(.opacity)
                    }

                    if supportsPlaylistSearch && hasSearchQuery {
                        HStack {
                            // The count is only final once the whole playlist
                            // is loaded; until then say it is still loading
                            // instead of showing a number that keeps jumping.
                            if model.isComplete {
                                Text("找到 \(filteredTracks.count) 首匹配歌曲")
                            } else {
                                Text("正在载入全部歌曲后搜索…")
                            }
                            if !isSearchActive {
                                Spacer()
                                Button("清空搜索") { model.filter = "" }
                            }
                        }
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.Layout.contentInset)
                        .padding(.top, isCompact ? 0 : Theme.Spacing.component)
                        .task(id: hasSearchQuery) {
                            if hasSearchQuery, !model.isComplete, !isOffline {
                                await model.loadAll(summary: summary)
                            }
                        }
                    }
                    #endif

                    if hasSearchQuery && filteredTracks.isEmpty && model.isComplete && model.errorMessage == nil {
                        EmptyStateView(icon: "magnifyingglass", title: "没有匹配的歌曲",
                                       subtitle: "试试其他歌名、歌手或专辑")
                            .frame(minHeight: 180)
                    }

                    if !filteredTracks.isEmpty {
                        MusicTrackPanel(
                            tracks: filteredTracks,
                            source: detail.playSource,
                            context: .playlist(id: playlistID, name: detail.name),
                            playbackQueue: hasSearchQuery ? filteredTracks : playable,
                            playabilities: playabilities,
                            showsLikeButton: true,
                            removableFromPlaylistID: isOwnPlaylist && !isLikedPlaylist
                                && provider.supports(.playlistChanges) ? playlistID : nil,
                            onRemoved: { track, occurrence in
                                Task { await removed(track, occurrence: occurrence) }
                            },
                            recommendationContext: recommendationContext,
                            onRecommendationReduced: { model.replaceRecommendation($0, with: $1) }
                        )
                    }

                    playlistStatus(detail, searching: hasSearchQuery)
                }
            } else if model.isLoading {
                SongCollectionSplitPage {
                    loadingHeader
                } content: {
                    MusicLibraryLoadingView()
                }
            } else {
                ScenePreservingScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                        if isOffline {
                            EmptyStateView(icon: "music.note.list", title: "联网后载入歌曲")
                                .frame(minHeight: 400)
                        } else {
                            ErrorStateView(message: model.errorMessage ?? String(localized: "无法加载歌单，请重试")) {
                                Task { await loadPlaylist() }
                            }
                            .frame(minHeight: 400)
                        }
                        PlayerClearanceSpacer()
                    }
                }
            }
        }
        .id("playlistTop")
        .loadingCrossfade(model.isLoading)
        .modifier(DetailArtworkBackground(artworkURL: displayedDetail?.coverURL))
        .musicLibraryNavigationTitle(displayedDetail?.name ?? String(localized: "歌单"), enabled: true)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        #endif
    }

    private func removed(_ track: Track, occurrence: Int) async {
        guard let index = await model.remove(track, occurrence: occurrence) else { return }
        undoTask?.cancel()
        withAnimation(AppAnimation.standard) { undoRemoval = (track, index) }
        undoTask = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(AppAnimation.standard) { undoRemoval = nil }
        }
    }

    private func undoRemove() {
        guard let undoRemoval else { return }
        self.undoRemoval = nil
        undoTask?.cancel()
        Task {
            do {
                try await MusicProviderContext.scope(provider) {
                    try await MusicLibrary.playlistTracks(op: "add", playlistID: playlistID,
                                                          trackIDs: [undoRemoval.track.id])
                }
                await model.restore(undoRemoval.track, at: undoRemoval.index)
                ToastCenter.shared.show(String(localized: "已恢复"))
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    @ViewBuilder
    private func playlistStatus(_ detail: PlaylistDetail, searching: Bool) -> some View {
        // One fixed-height status row: loading more must not change the
        // page height and make the list (and search field) jump.
        Group {
            if searching {
                Color.clear
            } else if model.isLoading || model.isLoadingMore {
                HStack(spacing: Theme.Spacing.small) {
                    ProgressView()
                    Text(model.tracks.isEmpty ? String(localized: "正在载入歌曲…")
                         : String(localized: "已载入 \(model.tracks.count)/\(detail.trackCount) 首，继续载入…"))
                }
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Layout.contentInset)
            } else if model.tracks.isEmpty {
                if let message = model.errorMessage {
                    ErrorStateView(message: message) { Task { await loadPlaylist() } }
                } else if detail.trackCount > 0, !isOffline {
                    ErrorStateView(message: String(localized: "歌单数据不完整，请重试")) { Task { await loadPlaylist() } }
                } else {
                    Text(detail.trackCount == 0 ? String(localized: "歌单暂无歌曲") : String(localized: "联网后载入歌曲"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Spacing.largeSection)
                }
            } else if let message = model.incompleteMessage ?? model.errorMessage {
                HStack(spacing: Theme.Spacing.small) {
                    Text(message)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Button("重试") { Task { await loadPlaylist() } }
                        .font(Theme.Typography.caption.weight(.semibold))
                }
                .padding(.horizontal, Theme.Layout.contentInset)
            } else if model.tracks.count < detail.trackCount {
                Text("已载入 \(model.tracks.count)/\(detail.trackCount) 首")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.Layout.contentInset)
            } else {
                Color.clear
            }
        }
        .frame(minHeight: 44, alignment: .leading)
    }

    private func collectionHeader(_ detail: PlaylistDetail) -> some View {
        PlaylistHeader(
            artworkURL: detail.coverURL,
            title: detail.name,
            subtitle: detail.creator?.nickname ?? provider.name,
            avatarURL: detail.creator?.avatarUrl,
            metadataText: detail.playCount > 0
                ? String(localized: "\(detail.trackCount) 首歌曲 · \(Formatters.playCount(detail.playCount)) 次播放")
                : String(localized: "\(detail.trackCount) 首歌曲"),
            filter: $model.filter, searchFocused: $searchFocused,
            showsSearchBar: !phoneLayout.isEnabled
        ) {
            detailActions(detail)
        }
    }

    private func detailActions(_ detail: PlaylistDetail, horizontalPadding: CGFloat? = nil) -> some View {
        PlaylistPrimaryActions(
            isSaved: detail.subscribed || isOwnPlaylist,
            canSave: canSave(detail),
            canPlay: !playable.isEmpty,
            isSaving: isSubscribing,
            onToggleSaved: { toggleSubscribe(detail) },
            onPlayAll: { playAll(detail) },
            horizontalPadding: horizontalPadding
        ) {
            playlistMoreMenu(detail)
        }
    }

    private var downloadBlockReason: String? {
        if isOffline { return String(localized: "离线时不能下载") }
        if model.isLoading || model.isLoadingMore {
            return String(localized: "歌曲还没载完")
        }
        if model.tracks.isEmpty { return String(localized: "歌单暂无歌曲") }
        if !model.isComplete {
            return String(localized: "只载入了 \(model.tracks.count)/\(displayedDetail?.trackCount ?? 0) 首")
        }
        return nil
    }

    private func playlistMoreMenu(_ detail: PlaylistDetail) -> some View {
        Menu {
            Button { showFullDescription = true } label: {
                Label("歌单简介", systemImage: "text.alignleft")
            }
            if isLikedPlaylist, provider.supports(.intelligenceList) {
                Button(action: startHeartbeat) { Label("心动", systemImage: "waveform.path.ecg") }
                    .disabled(playable.isEmpty || heartbeatTask != nil)
            }
            if isOwnPlaylist, !isLikedPlaylist, provider.supportsPlaylistRename {
                Button("重命名歌单") {
                    playlistName = detail.name
                    showRename = true
                }
                .disabled(isRenaming || isDeleting || confirmDelete || isOffline)
            }
            if isOwnPlaylist, !isLikedPlaylist, provider.supports(.playlistDeletion) {
                Button("删除歌单", role: .destructive) { confirmDelete = true }
                    .disabled(isDeleting || isRenaming || showRename || isOffline)
            }
            if isOffline {
                Text("离线时不能重命名、删除或下载，联网后再试")
            }
            Menu {
                Picker("排序方式", selection: $model.sortOrder) {
                    ForEach(PlaylistTrackSort.allCases, id: \.self) { order in
                        Text(order.label(hasAddedTimes: PlaylistTrackSort.hasAddedTimes(model.tracks)))
                            .tag(order)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: { Label("排序方式", systemImage: "arrow.up.arrow.down") }
            // Download in the order on screen, not the canonical order.
            DownloadCollectionButton(tracks: model.orderedTracks, owner: "playlist:\(playlistID)",
                                     name: detail.name,
                                     enabled: model.canDownloadAll && !isOffline,
                                     disabledReason: downloadBlockReason,
                                     menuPresentation: true)
        } label: {
            PlaylistMoreLabel()
        }
        .sheet(isPresented: $showFullDescription) {
            ScenePreservingScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.component) {
                    Text(detail.name)
                        .font(Theme.Typography.detailTitle)
                    let description = (detail.description ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if description.isEmpty {
                        Text("这个歌单还没有简介。")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(description)
                    }
                }
                .padding(Theme.Spacing.page)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            #if os(iOS)
            .presentationDetents([.medium, .large])
            #endif
        }
        .accessibilityLabel("更多操作")
        .accessibilityIdentifier("playlistMoreActions")
    }

    /// Gray tracks resolve from other sources, so every track is playable.
    private var playable: [Track] { model.orderedTracks }

    private func startHeartbeat() {
        // One tap, one start: repeated taps must not race each other, and
        // leaving the page cancels a start still in flight.
        guard heartbeatTask == nil else { return }
        heartbeatTask = Task {
            defer { heartbeatTask = nil }
            guard let seed = playable.randomElement() else { return }
            do {
                let tracks = try await MusicLibrary.intelligenceList(songID: seed.id, playlistID: playlistID)
                guard !Task.isCancelled, !tracks.isEmpty else {
                    if !Task.isCancelled {
                        ToastCenter.shared.show(String(localized: "心动模式暂时不可用"))
                    }
                    return
                }
                player.play(tracks: tracks, source: .playlist(playlistID), context: .heartbeat)
                ToastCenter.shared.show(String(localized: "已开启心动模式"))
            } catch {
                if !Task.isCancelled {
                    ToastCenter.shared.show(error.localizedDescription)
                }
            }
        }
    }

    /// Whether the star is tappable at all; login/offline are explained on
    /// tap instead of leaving a silently dead button.
    private func canSave(_ detail: PlaylistDetail) -> Bool {
        provider.supports(.playlistSubscriptions) && !isOwnPlaylist &&
            (provider.platform as? any PlatformPlaylistSubscriptions)?.canSubscribe(to: detail) != false
    }

    private func toggleSubscribe(_ detail: PlaylistDetail) {
        guard !isSubscribing, canSave(detail) else { return }
        guard account.isLoggedIn(on: provider) else {
            ToastCenter.shared.show(String(localized: "登录后即可收藏歌单"))
            return
        }
        guard !isOffline else {
            ToastCenter.shared.show(String(localized: "离线时不能收藏，联网后再试"))
            return
        }
        if detail.subscribed {
            confirmUnsubscribe = true
        } else {
            performToggleSubscribe(detail)
        }
    }

    private func performToggleSubscribe(_ detail: PlaylistDetail) {
        guard !isSubscribing else { return }
        let binding = MusicProviderContext.shared.authenticationKey
        let target = !detail.subscribed
        isSubscribing = true
        Task {
            defer { isSubscribing = false }
            do {
                try await MusicProviderContext.scope(provider) {
                    try await MusicLibrary.subscribePlaylist(id: detail.id, subscribe: target)
                }
                guard binding == MusicProviderContext.shared.authenticationKey else { return }
                model.detail?.subscribed = target
                await model.persistSnapshot()
                if !target {
                    await PlaylistSnapshotStore.shared.delete(id: playlistID)
                    player.forgetPlaylist(id: playlistID)
                }
                await account.refreshLibrary()
            } catch {
                guard binding == MusicProviderContext.shared.authenticationKey else { return }
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private var loadingHeader: some View {
        MusicLibraryHeaderSkeleton()
    }
}
