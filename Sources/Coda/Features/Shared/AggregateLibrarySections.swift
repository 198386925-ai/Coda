import SwiftUI

extension AggregateMode {
    /// 「我喜欢」 leads, then the lists the user made, then the saved ones.
    func orderedPlaylists(of provider: MusicProvider, likedID: Int?) -> [PlaylistSummary] {
        let all = playlists(of: provider)
        let isLiked = { (playlist: PlaylistSummary) in playlist.isLikedSongsList || playlist.id == likedID }
        let rest = all.filter { !isLiked($0) }
        return all.filter(isLiked) + rest.filter { isCreated($0, on: provider) } + rest.filter { !isCreated($0, on: provider) }
    }
}

/// The order the user dragged the library's playlists into, kept on this device.
enum LibraryPlaylistOrder {
    static let storageKey = "libraryPlaylistOrder"

    static func decode(_ stored: String) -> [String] {
        stored.split(separator: "\n").map(String.init)
    }

    static func encode(_ ids: [String]) -> String { ids.joined(separator: "\n") }

    /// Lists the user has not placed yet (new ones, or a platform signed in later)
    /// lead in the default order; the rest follow the saved order.
    static func apply(_ stored: [String], to entries: [LibraryPlaylistEntry]) -> [LibraryPlaylistEntry] {
        guard !stored.isEmpty else { return entries }
        let rank = Dictionary(stored.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let unplaced = entries.filter { rank[$0.id] == nil }
        let placed = entries.filter { rank[$0.id] != nil }.sorted { rank[$0.id]! < rank[$1.id]! }
        return unplaced + placed
    }
}

/// How the library lays out its playlists; the user picks it on the page.
enum LibraryPlaylistLayout: String, CaseIterable, Identifiable {
    /// Every platform's lists in one horizontally scrolling row.
    case merged
    /// One horizontally scrolling row per platform.
    case byPlatform

    static let storageKey = "libraryPlaylistLayout"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .merged: "全部歌单"
        case .byPlatform: "按平台分组"
        }
    }

    var systemImage: String {
        switch self {
        case .merged: "list.bullet"
        case .byPlatform: "rectangle.grid.1x2"
        }
    }
}

/// Every playlist of one platform, as a grid.
struct PlatformPlaylistsView: View {
    let provider: MusicProvider
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var mode = AggregateMode.shared
    @AppStorage(LibraryPlaylistOrder.storageKey) private var storedOrder = ""

    var body: some View {
        let likedID = provider == account.provider ? account.likedSongsPlaylist?.id : nil
        let entries = mode.orderedPlaylists(of: provider, likedID: likedID)
            .map { LibraryPlaylistEntry(playlist: $0, provider: provider) }
        // The order the user set on the library page, within this platform.
        let playlists = LibraryPlaylistOrder.apply(LibraryPlaylistOrder.decode(storedOrder), to: entries).map(\.playlist)
        ScenePreservingScrollView {
            VStack(spacing: Theme.Spacing.section) {
                if playlists.isEmpty && mode.loadingProviders.contains(provider) {
                    MusicLibraryCardLoadingView()
                } else if let error = mode.libraries[provider]?.error, playlists.isEmpty {
                    ErrorStateView(message: error) { Task { await mode.refresh(force: true) } }
                } else if playlists.isEmpty {
                    EmptyStateView(icon: "music.note.list", title: "暂无歌单")
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    CardGrid {
                        ForEach(playlists) { playlist in
                            NavigationLink(value: Destination.playlist(playlist.id)) {
                                PlaylistCoverCard(playlist: playlist, badge: provider,
                                                  badgeLabel: String(localized: "\(playlist.trackCount) 首"))
                            }
                            .buttonStyle(.interactiveCard)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, Theme.Spacing.component)
        }
        .loadingCrossfade(playlists.isEmpty && mode.loadingProviders.contains(provider))
        .navigationTitle(provider.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// One playlist of the merged library, with the platform it comes from.
struct LibraryPlaylistEntry: Identifiable {
    let playlist: PlaylistSummary
    let provider: MusicProvider
    var id: String { "\(provider.rawValue):\(playlist.id)" }
}

/// Every signed-in platform's playlists, in one row or one shelf per platform as the
/// user chooses, under a row that reorders them and creates a new one on a chosen platform.
struct AggregateLibrarySections: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var mode = AggregateMode.shared
    @ObservedObject private var collections = AggregateCollections.shared
    @Environment(\.openDestination) private var openDestination
    var sectionSpacing: CGFloat = Theme.Spacing.control
    /// The enclosing List already insets its section contents.
    var insetsHeaders = true
    @AppStorage(LibraryPlaylistOrder.storageKey) private var storedOrder = ""
    @AppStorage(LibraryPlaylistLayout.storageKey) private var layout = LibraryPlaylistLayout.merged
    @State private var isReordering = false
    @State private var renaming: LibraryPlaylistEntry?
    @State private var renameText = ""
    @State private var removing: LibraryPlaylistEntry?
    @State private var creatingFor: MusicProvider?
    @State private var newPlaylistName = ""
    @State private var lastOpen: (id: String, at: Date)?
    @State private var busyEntryID: String?

    private var inset: CGFloat { insetsHeaders ? Theme.Layout.contentInset : 0 }

    var body: some View {
        if mode.providers.isEmpty {
            if collections.albums.isEmpty, !collections.failures.isEmpty {
                albumFailureRow
            }
            // No signed-in account: local collections (and a guest note)
            // still show instead of the whole section vanishing.
            if !mode.guestProviders.isEmpty {
                Text(String(localized: "游客浏览"))
                    .font(Theme.Typography.secondary)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, inset)
            }
            if !collections.albums.isEmpty { albumSection }
        } else {
            playlistSection
            if !collections.albums.isEmpty { albumSection }
            else if !collections.failures.isEmpty { albumFailureRow }
        }
    }

    private var albumFailureRow: some View {
        HStack(spacing: Theme.Spacing.small) {
            Text(String(localized: "收藏的专辑加载失败")).foregroundStyle(.secondary)
            Button("重试") { Task { await collections.refresh(force: true) } }
                .frame(minHeight: 44)
        }
        .font(Theme.Typography.secondary)
        .padding(.horizontal, inset)
    }

    // MARK: - Playlists

    private var playlistSection: some View {
        let entries = LibraryPlaylistOrder.apply(LibraryPlaylistOrder.decode(storedOrder), to: defaultEntries)
        return VStack(alignment: .leading, spacing: sectionSpacing) {
            controls(count: entries.count)
                .padding(.horizontal, inset)
            if layout == .merged { failures }
            Group {
                if layout == .byPlatform {
                    platformShelves(entries)
                } else if entries.isEmpty {
                    emptyState
                } else {
                    playlistRows(entries)
                }
            }
            .alert("重命名歌单", isPresented: Binding(get: { renaming != nil },
                                                 set: { if !$0 { renaming = nil } })) {
                TextField("歌单名称", text: $renameText)
                Button("保存") { if let entry = renaming { rename(entry) } }
                    .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog(removing.map { removalTitle($0) } ?? "",
                                isPresented: Binding(get: { removing != nil },
                                                     set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible,
                                presenting: removing) { entry in
                Button(isOwn(entry) ? "删除歌单" : "取消收藏", role: .destructive) { remove(entry) }
                Button("取消", role: .cancel) {}
            } message: { entry in
                Text(isOwn(entry) ? "「\(entry.playlist.name)」将从\(entry.provider.name)账号中删除。"
                                  : "「\(entry.playlist.name)」将从\(entry.provider.name)的收藏中移除。")
            }
            // A platform still loading says so, instead of its lists
            // suddenly inserting when they arrive.
            if layout == .merged, !entries.isEmpty, !mode.loadingProviders.isEmpty {
                HStack(spacing: Theme.Spacing.small) {
                    ProgressView().controlSize(.small)
                    Text(mode.loadingProviders.map(\.name).joined(separator: "、"))
                }
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .padding(.horizontal, inset)
            }
        }
        .accessibilityElement(children: .contain)
        .alert("新建歌单", isPresented: Binding(get: { creatingFor != nil },
                                             set: { if !$0 { creatingFor = nil } })) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("创建") { if let provider = creatingFor { createPlaylist(on: provider) } }
                .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) { newPlaylistName = "" }
        } message: {
            Text(creatingFor?.name ?? "")
        }
        .sheet(isPresented: $isReordering) {
            LibraryPlaylistOrderSheet(entries: entries, showsPlatform: showsPlatformBadges) { ordered in
                storedOrder = ordered.map { LibraryPlaylistOrder.encode($0.map(\.id)) } ?? ""
            }
        }
    }


    /// One big card per platform, rows inside it split by hairlines.
    /// Cover 36, row 48.
    private func playlistRows(_ entries: [LibraryPlaylistEntry]) -> some View {
        LazyVStack(alignment: .leading, spacing: Theme.Spacing.section) {
            ForEach(mode.providers.filter { p in entries.contains { $0.provider == p } }) { provider in
                VStack(alignment: .leading, spacing: sectionSpacing) {
                    if layout == .merged {
                        PlatformSectionHeader(provider: provider,
                                              count: entries.filter { $0.provider == provider }.count) {
                            openDestination(.platformPlaylists(provider))
                        }
                    }
                    platformCard(entries.filter { $0.provider == provider })
                }
            }
        }
        .padding(.horizontal, inset)
    }

    private func platformCard(_ entries: [LibraryPlaylistEntry]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 {
                    Divider().padding(.leading, 64)
                }
                Button { open(entry) } label: {
                    HStack(spacing: Theme.Spacing.component) {
                        CachedAsyncImage(url: entry.playlist.coverURL?.resizedImageURL(128))
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.playlist.name.trimmingCharacters(in: .whitespaces).isEmpty
                                 ? String(localized: "未命名歌单") : entry.playlist.name)
                                .font(Theme.Typography.cardTitle)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(entry.playlist.trackCount > 0
                                 ? "\(isLiked(entry) ? String(localized: "我喜欢") : isOwn(entry) ? String(localized: "自建") : String(localized: "收藏")) · \(String(localized: "\(entry.playlist.trackCount) 首"))"
                                 : String(localized: "歌单"))
                                .font(Theme.Typography.secondary)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, Theme.Spacing.control)
                    .padding(.vertical, 6)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                // Plain style: the row must not scale inside its card
                // (the divider stayed put) or delay the push.
                .buttonStyle(.plain)
                .accessibilityLabel("\(entry.playlist.name)，\(entry.provider.name)，\(entry.playlist.trackCount) 首")
                .accessibilityAction(named: Text("播放")) {
                    CoverFlowPlayback.shared.play(.playlist(entry.playlist.id, name: entry.playlist.name))
                }
                .contextMenu { playlistMenu(entry) }
            }
        }
        .background(.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
    }

    // MARK: - By platform

    /// One shelf per signed-in platform, keeping the user's order within each.
    private func platformShelves(_ entries: [LibraryPlaylistEntry]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.section) {
            ForEach(mode.providers.filter { provider in
                entries.contains { $0.provider == provider }
                    || mode.loadingProviders.contains(provider)
                    || mode.libraries[provider]?.error != nil
            }) { provider in
                platformShelf(provider, entries: entries.filter { $0.provider == provider })
            }
        }
    }

    private func platformShelf(_ provider: MusicProvider, entries: [LibraryPlaylistEntry]) -> some View {
        let error = mode.libraries[provider]?.error
        return VStack(alignment: .leading, spacing: sectionSpacing) {
            PlatformSectionHeader(provider: provider, count: entries.count) {
                openDestination(.platformPlaylists(provider))
            }
            .padding(.horizontal, inset)
            if entries.isEmpty {
                Group {
                    if mode.loadingProviders.contains(provider) {
                        ProgressView()
                    } else if let error {
                        HStack(spacing: Theme.Spacing.small) {
                            Text(error)
                            Button("重试") { Task { await mode.refresh(force: true) } }
                        }
                    } else {
                        Text("暂无歌单")
                    }
                }
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 56)
            } else {
                playlistRows(entries)
                if let error {
                    HStack(spacing: Theme.Spacing.small) {
                        Text(error).foregroundStyle(.secondary)
                        Button("重试") { Task { await mode.refresh(force: true) } }
                    }
                    .font(Theme.Typography.secondary)
                    .padding(.horizontal, inset)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Marks tell the platforms apart only once there is more than one.
    private var showsPlatformBadges: Bool { mode.providers.count > 1 }

    /// Every platform's 「我喜欢」, then the lists the user made, then the saved ones.
    private var defaultEntries: [LibraryPlaylistEntry] {
        let all = mode.providers.flatMap { provider in
            mode.orderedPlaylists(of: provider, likedID: likedID(of: provider))
                .map { LibraryPlaylistEntry(playlist: $0, provider: provider) }
        }
        func rank(_ entry: LibraryPlaylistEntry) -> Int {
            if entry.playlist.isLikedSongsList || entry.playlist.id == likedID(of: entry.provider) { return 0 }
            return mode.isCreated(entry.playlist, on: entry.provider) ? 1 : 2
        }
        let ranked = all.map { (entry: $0, rank: rank($0)) }
        var seen = Set<String>()
        return (0...2).flatMap { value in ranked.filter { $0.rank == value }.map(\.entry) }
            .filter { seen.insert($0.id).inserted }
    }

    private func likedID(of provider: MusicProvider) -> Int? {
        provider == account.provider ? account.likedSongsPlaylist?.id : nil
    }

    // MARK: - Long press

    private func open(_ entry: LibraryPlaylistEntry) {
        // A double tap must not push the same playlist twice.
        if let lastOpen, lastOpen.id == entry.id,
           Date().timeIntervalSince(lastOpen.at) < 0.8 { return }
        lastOpen = (entry.id, Date())
        openDestination(.playlist(entry.playlist.id))
    }

    private func isLiked(_ entry: LibraryPlaylistEntry) -> Bool {
        entry.playlist.isLikedSongsList || entry.playlist.id == likedID(of: entry.provider)
    }

    private func isOwn(_ entry: LibraryPlaylistEntry) -> Bool {
        mode.isCreated(entry.playlist, on: entry.provider)
    }

    private func canRename(_ entry: LibraryPlaylistEntry) -> Bool {
        isOwn(entry) && !isLiked(entry) && entry.provider.supportsPlaylistRename
    }

    private func canDelete(_ entry: LibraryPlaylistEntry) -> Bool {
        isOwn(entry) && !isLiked(entry) && entry.provider.supports(.playlistDeletion)
    }

    private func canUnsubscribe(_ entry: LibraryPlaylistEntry) -> Bool {
        !isOwn(entry) && entry.provider.supports(.playlistSubscriptions)
    }

    private func removalTitle(_ entry: LibraryPlaylistEntry) -> String {
        isOwn(entry) ? String(localized: "删除歌单？") : String(localized: "取消收藏歌单？")
    }

    @ViewBuilder
    private func playlistMenu(_ entry: LibraryPlaylistEntry) -> some View {
        Button {
            CoverFlowPlayback.shared.play(.playlist(entry.playlist.id, name: entry.playlist.name))
        } label: { Label("播放", systemImage: "play") }
        Button { open(entry) } label: {
            Label("打开歌单", systemImage: "music.note.list")
        }
        if canRename(entry) || canDelete(entry) || canUnsubscribe(entry) { Divider() }
        if canRename(entry) {
            Button {
                renameText = entry.playlist.name
                renaming = entry
            } label: { Label("重命名", systemImage: "pencil") }
            .disabled(isOffline || removing != nil || busyEntryID == entry.id)
        }
        if canDelete(entry) {
            Button(role: .destructive) { removing = entry } label: {
                Label("删除歌单", systemImage: "trash")
            }
            .disabled(isOffline || renaming != nil || busyEntryID == entry.id)
        } else if canUnsubscribe(entry) {
            Button(role: .destructive) { removing = entry } label: {
                Label("取消收藏", systemImage: "star.slash")
            }
            .disabled(isOffline || renaming != nil || busyEntryID == entry.id)
        }
        if isOffline, canRename(entry) || canDelete(entry) || canUnsubscribe(entry) {
            Text("离线时不能重命名、删除或取消收藏")
        }
    }

    private var isOffline: Bool {
        let network = DownloadManager.shared.network
        return network.isKnown && !network.connected
    }

    private func rename(_ entry: LibraryPlaylistEntry) {
        guard busyEntryID == nil else { return }
        busyEntryID = entry.id
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != entry.playlist.name else { busyEntryID = nil; return }
        guard !isOffline else {
            busyEntryID = nil
            ToastCenter.shared.show(String(localized: "离线时不能重命名，联网后再试"))
            return
        }
        Task {
            defer { busyEntryID = nil }
            do {
                // The platform API updates the library list itself.
                _ = try await MusicProviderContext.scope(entry.provider) {
                    try await PlatformCatalogStore.shared.renamePlaylist(id: entry.playlist.id, name: name)
                }
                ToastCenter.shared.show(String(localized: "歌单已重命名"))
            } catch is CancellationError {
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func remove(_ entry: LibraryPlaylistEntry) {
        guard busyEntryID == nil else { return }
        busyEntryID = entry.id
        guard !isOffline else {
            busyEntryID = nil
            ToastCenter.shared.show(String(localized: "离线时不能删除或取消收藏，联网后再试"))
            return
        }
        let deleting = isOwn(entry)
        Task {
            defer { busyEntryID = nil }
            do {
                try await MusicProviderContext.scope(entry.provider) {
                    if deleting {
                        try await MusicLibrary.deletePlaylist(id: entry.playlist.id)
                    } else {
                        try await MusicLibrary.subscribePlaylist(id: entry.playlist.id, subscribe: false)
                    }
                }
                await PlaylistSnapshotStore.shared.delete(id: entry.playlist.id)
                PlayerService.shared.forgetPlaylist(id: entry.playlist.id)
                ToastCenter.shared.show(deleting ? String(localized: "歌单已删除") : String(localized: "已取消收藏"))
                await reloadLibrary(of: entry.provider)
            } catch is CancellationError {
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    /// The current platform's lists live on the account; the others on the aggregate.
    private func reloadLibrary(of provider: MusicProvider) async {
        if provider == account.provider {
            await account.refreshLibrary(force: true)
        } else {
            await mode.refresh(force: true)
        }
    }

    // MARK: - Controls

    /// Signed-in platforms a playlist can be created on, in the user's order.
    private var creatableProviders: [MusicProvider] {
        mode.providers.filter { $0.supports(.playlistCreation) }
    }

    private func controls(count: Int) -> some View {
        HStack(spacing: Theme.Spacing.small) {
            sortMenu(count: count)

            Text("\(count) 个歌单")
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityHidden(true)

            Spacer(minLength: 0)

            if !creatableProviders.isEmpty {
                Menu {
                    Section("新建歌单") {
                        ForEach(creatableProviders) { provider in
                            Button(provider.name) {
                                newPlaylistName = ""
                                creatingFor = provider
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .libraryGlass(in: Circle(), interactive: true)
                }
                .modifier(BorderlessMenu())
                .help("新建歌单")
                .accessibilityLabel("新建歌单")
            }
        }
        .aboveHorizontalScroller()
    }

    /// The order of the playlists, and whether they show as one row or one shelf per platform.
    private func sortMenu(count: Int) -> some View {
        Menu {
            Picker("显示方式", selection: $layout) {
                ForEach(LibraryPlaylistLayout.allCases) { option in
                    Label(option.title, systemImage: option.systemImage).tag(option)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button { isReordering = true } label: {
                Label("调整歌单顺序…", systemImage: "arrow.up.arrow.down")
            }
            .disabled(count < 2)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                Text("排序")
                    .font(Theme.Typography.secondary.weight(.semibold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .libraryGlass(in: Capsule())
        }
        .modifier(BorderlessMenu())
        .help("排序与显示方式")
        .accessibilityLabel("排序与显示方式")
        .accessibilityValue(Text(layout.title))
    }

    // MARK: - States

    @ViewBuilder
    private var emptyState: some View {
        Group {
            if !mode.loadingProviders.isEmpty {
                ProgressView()
            } else if mode.providers.contains(where: { mode.libraries[$0]?.error != nil }) {
                EmptyView()
            } else {
                Text("暂无歌单")
            }
        }
        .font(Theme.Typography.secondary)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 56)
    }

    /// A platform that failed to load says so under the grid, keeping the others' lists.
    @ViewBuilder
    private var failures: some View {
        let failed = mode.providers.filter { mode.libraries[$0]?.error != nil }
        if !failed.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                ForEach(failed) { provider in
                    HStack(spacing: Theme.Spacing.small) {
                        PlatformMark(provider: provider, size: 16)
                        Text(mode.libraries[provider]?.error ?? "").lineLimit(2).foregroundStyle(.secondary)
                        Button("重试") { Task { await mode.refresh(force: true) } }
                    }
                }
            }
            .font(Theme.Typography.secondary)
            .padding(.horizontal, inset)
        }
    }

    // MARK: - Albums

    /// The latest saves; the header opens the whole wall.
    private var albumSection: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            SectionHeader(title: "收藏的专辑", subtitle: "\(collections.albums.count)") { openDestination(.collections) }
                .padding(.horizontal, inset)
            HomeCoverShelf(items: Array(collections.albums.prefix(24)), cardWidth: Theme.Layout.cardSize, rows: 1, horizontalInset: max(inset, 16)) { album in
                Button { openDestination(.album(album.shown.id)) } label: {
                    AlbumWallCard(album: album.shown, providers: album.providers)
                }
                .buttonStyle(.interactiveCard)
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Actions

    private func createPlaylist(on provider: MusicProvider) {
        let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        newPlaylistName = ""
        guard !name.isEmpty else { return }
        Task {
            do {
                _ = try await MusicProviderContext.scope(provider) {
                    try await MusicLibrary.createPlaylist(name: name, isPrivate: false)
                }
                ToastCenter.shared.show(String(localized: "歌单已创建"))
                await reloadLibrary(of: provider)
            } catch is CancellationError {
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }
}

/// A platform's name opening its playlists, nudging its chevron on hover like `SectionHeader`.
private struct PlatformSectionHeader: View {
    let provider: MusicProvider
    let count: Int
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.small) {
            Button(action: action) {
                HStack(alignment: .center, spacing: Theme.Spacing.small) {
                    PlatformMark(provider: provider, size: 20)
                    HStack(spacing: Theme.Spacing.tight) {
                        Text(provider.name)
                            .font(Theme.Typography.sectionTitle.weight(.semibold))
                            .foregroundStyle(.primary)
                        DisclosureChevron()
                            .offset(x: isHovering ? 2 : 0)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.headerPress)
            .scrollAwareHover { hovering in
                withAnimation(AppAnimation.quick) { isHovering = hovering }
            }
            .accessibilityLabel(provider.name)
            .accessibilityValue(String(localized: "\(count) 个歌单"))
            Text("\(count)")
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Spacer()
        }
        // iOS 16: the shelf below widens its hit area over this row.
        .aboveHorizontalScroller()
    }
}

/// A menu drawn as its own label, without the platform's button chrome.
private struct BorderlessMenu: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(.plain)
            #if os(macOS)
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            #endif
    }
}

/// Drag the library's playlists into the order the page shows them in.
private struct LibraryPlaylistOrderSheet: View {
    let showsPlatform: Bool
    /// The new order, or nil to go back to the default one.
    let onSave: ([LibraryPlaylistEntry]?) -> Void
    @State private var entries: [LibraryPlaylistEntry]
    private let incoming: [LibraryPlaylistEntry]
    @Environment(\.dismiss) private var dismiss

    init(entries: [LibraryPlaylistEntry], showsPlatform: Bool, onSave: @escaping ([LibraryPlaylistEntry]?) -> Void) {
        _entries = State(initialValue: entries)
        incoming = entries
        self.showsPlatform = showsPlatform
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            List {
                // Grouped by platform, matching the page: dragging across
                // platforms never took effect there, so it is not offered.
                ForEach(providersInOrder, id: \.self) { provider in
                    Section {
                        ForEach(entries.filter { $0.provider == provider }) { row($0) }
                            .onMove { move($0, to: $1, within: provider) }
                    } header: {
                        Text(provider.name)
                    }
                }
                Section {
                    Text("拖动歌单调整在音乐库中的顺序，新歌单会排在最前。")
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("恢复默认顺序") {
                        onSave(nil)
                        dismiss()
                    }
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .onChange(of: incoming.map(\.id)) { _ in
                // The library refreshed under the sheet: keep the dragged
                // order for lists that remain, drop gone ones, append new.
                let fresh = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                entries = entries.compactMap { fresh[$0.id] }
                    + incoming.filter { entry in !entries.contains { $0.id == entry.id } }
            }
            .navigationTitle("调整歌单顺序")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onSave(entries)
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 520)
        #endif
    }

    private var providersInOrder: [MusicProvider] {
        var seen: [MusicProvider] = []
        for entry in entries where !seen.contains(entry.provider) { seen.append(entry.provider) }
        return seen
    }

    private func move(_ source: IndexSet, to destination: Int, within provider: MusicProvider) {
        var group = entries.filter { $0.provider == provider }
        group.move(fromOffsets: source, toOffset: destination)
        var iterator = group.makeIterator()
        entries = entries.map { $0.provider == provider ? iterator.next()! : $0 }
    }

    private func row(_ entry: LibraryPlaylistEntry) -> some View {
        HStack(spacing: Theme.Spacing.control) {
            CachedAsyncImage(url: entry.playlist.coverURL?.resizedImageURL(128))
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.playlist.name)
                    .font(Theme.Typography.cardTitle)
                    .lineLimit(1)
                Text(showsPlatform ? "\(entry.provider.name) · \(String(localized: "\(entry.playlist.trackCount) 首歌曲"))"
                                   : String(localized: "\(entry.playlist.trackCount) 首歌曲"))
                    .font(Theme.Typography.secondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            #if os(macOS)
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            #endif
        }
        .accessibilityElement(children: .combine)
    }
}
