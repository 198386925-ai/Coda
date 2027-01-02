import Combine
import Foundation

@MainActor
final class PlaylistContent: ObservableObject {
    let playlistID: Int
    @Published var detail: PlaylistDetail?
    @Published var tracks: [Track] = [] {
        didSet { rebuildOrdered() }
    }
    @Published var sortOrder: PlaylistTrackSort = .addedNewestFirst {
        didSet {
            if persistsSortOrder {
                UserDefaults.standard.set(sortOrder.rawValue, forKey: Self.sortKey(playlistID))
            }
            rebuildOrdered()
        }
    }
    private let persistsSortOrder: Bool
    private(set) var orderedTracks: [Track] = []
    /// Search results, rebuilt only when the list, order or query changes —
    /// never recomputed by a view body (download progress included).
    private(set) var filteredTracks: [Track] = []
    private var searchHaystacks: [String] = []
    private var haystackCache: [String: String] = [:]
    @Published var privileges: [Int: TrackPrivilege] = [:]
    @Published var isLoading = true
    @Published var isLoadingMore = false
    @Published var errorMessage: String?
    @Published var filter = "" {
        didSet { rebuildFiltered() }
    }
    private(set) var loadedScope: String?
    private var reducedRecommendationIDs: Set<Int> = []
    private var recommendationReplacements: [Int: Track] = [:]
    /// Occurrences deleted here that the server may not have caught up with:
    /// track ID -> how many occurrences to keep hiding on refresh.
    private var removedOccurrences: [Int: Int] = [:]
    private var loadGeneration = 0
    private let detailLoader: (Int) async throws -> PlaylistDetailPage
    private let tracksLoader: ([Int]) async throws -> SongDetailPage
    private let snapshots: PlaylistSnapshotStore?
    private let accountScope: @MainActor () -> String?

    init(playlistID: Int,
         persistsSortOrder: Bool = true,
         snapshots: PlaylistSnapshotStore? = .shared,
         accountScope: @escaping @MainActor () -> String? = { AccountStore.shared.offlineScope },
         detailLoader: @escaping (Int) async throws -> PlaylistDetailPage = { try await MusicLibrary.playlistDetail(id: $0) },
         tracksLoader: @escaping ([Int]) async throws -> SongDetailPage = { try await MusicLibrary.songDetails(ids: $0) }) {
        self.playlistID = playlistID
        self.persistsSortOrder = persistsSortOrder
        self.detailLoader = detailLoader
        self.tracksLoader = tracksLoader
        self.snapshots = snapshots
        self.accountScope = accountScope
        if persistsSortOrder,
           let saved = UserDefaults.standard.string(forKey: Self.sortKey(playlistID)),
           let order = PlaylistTrackSort(rawValue: saved) {
            sortOrder = order
        }
    }

    private static func sortKey(_ playlistID: Int) -> String { "playlist.sort.\(playlistID)" }

    private func rebuildOrdered() {
        orderedTracks = sortOrder.sorted(tracks)
        // Pinyin folding is the expensive part; reuse it across the chunks
        // of a large playlist instead of refolding every loaded song.
        if haystackCache.count > max(1_000, tracks.count * 2) { haystackCache = [:] }
        searchHaystacks = orderedTracks.map { track in
            let key = "\(track.id)|\(track.name)|\(track.artistNames)|\(track.album.name)"
            if let cached = haystackCache[key] { return cached }
            let haystack = track.searchHaystack
            haystackCache[key] = haystack
            return haystack
        }
        rebuildFiltered()
    }

    private func rebuildFiltered() {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { filteredTracks = orderedTracks; return }
        filteredTracks = zip(orderedTracks, searchHaystacks)
            .filter { Track.matches(haystack: $0.1, query: query) }
            .map(\.0)
    }

    var isSearching: Bool {
        !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Every membership entry is present as a loaded track.
    var isComplete: Bool {
        guard let detail else { return false }
        return detail.trackIds.count == detail.trackCount
            && tracks.count + reducedRecommendationIDs.count >= detail.trackIds.count
    }

    /// Why the list on screen is not the whole playlist, if it is not.
    var incompleteMessage: String? {
        guard let detail, detail.trackCount > 0 else { return nil }
        if detail.trackIds.count < detail.trackCount {
            return String(localized: "歌单数据不完整：应有 \(detail.trackCount) 首，只拿到 \(detail.trackIds.count) 首，请重试")
        }
        if !isLoading, !isLoadingMore, tracks.count < detail.trackIds.count {
            return String(localized: "歌单还没载完：已载入 \(tracks.count)/\(detail.trackCount) 首，请重试")
        }
        return nil
    }

    var canDownloadAll: Bool {
        guard let detail, !isLoading, !isLoadingMore, !tracks.isEmpty else { return false }
        return detail.trackIds.count == detail.trackCount
            && tracks.count == detail.trackIds.count
            && Set(tracks.map(\.id)) == Set(detail.trackIds.map(\.id))
    }

    /// Loads until the whole playlist is present, or reports how far it got.
    /// Play-all and in-playlist search wait for this instead of silently
    /// using the partial list.
    @discardableResult
    func loadAll(summary: PlaylistSummary? = nil) async -> Bool {
        if isComplete { return true }
        await load(summary: summary)
        return isComplete
    }

    func load(allowNetwork: Bool = true, summary: PlaylistSummary? = nil, background: Bool = false) async {
        loadGeneration += 1
        let generation = loadGeneration
        let scope = accountScope()
        if loadedScope != scope {
            detail = nil
            tracks = []
            privileges = [:]
            reducedRecommendationIDs = []
            recommendationReplacements = [:]
            removedOccurrences = [:]
            // A search typed under the previous account must not filter the
            // new account's list into looking empty.
            filter = ""
            loadedScope = scope
        }
        isLoading = tracks.isEmpty
        isLoadingMore = false
        errorMessage = nil
        defer { if generation == loadGeneration { isLoading = false; isLoadingMore = false } }
        // Without an account scope (the profile is still loading, or failed to)
        // there is no snapshot to read or write; the network still answers.
        if let scope, let snapshots, let saved = await snapshots.load(id: playlistID, scope: scope) {
            guard valid(generation, scope: scope) else { return }
            let saved = applyingRecommendations(to: saved)
            detail = saved.detail
            tracks = saved.detail.tracks
            privileges = saved.privileges
            isLoading = false
            if background, !saved.needsBackgroundRefresh(summary: summary) { return }
        }
        guard valid(generation, scope: scope) else { return }
        if detail == nil, let summary { detail = PlaylistDetail(summary: summary) }
        guard allowNetwork else {
            // Half a playlist from cache, offline: say so instead of
            // silently presenting it as the whole list.
            if let message = incompleteMessage { errorMessage = message }
            return
        }
        var token: UUID?
        if let scope, let snapshots {
            token = await snapshots.beginRefresh(id: playlistID, scope: scope, background: background)
            if token == nil { return }
        }
        defer {
            if let snapshots, let scope, let token {
                Task { await snapshots.finishRefresh(id: playlistID, scope: scope, token: token) }
            }
        }
        do {
            let response = try await detailLoader(playlistID)
            guard await current(generation, scope: scope, token: token, background: background) else { return }
            var loaded = response.playlist
            // Some responses include songs but omit membership IDs. Preserve
            // that order without treating a partial response as a complete list.
            if loaded.trackIds.isEmpty, !loaded.tracks.isEmpty {
                loaded.trackIds = loaded.tracks.map { TrackIDRef(id: $0.id) }
            }
            loaded = applyingRecommendations(to: .init(detail: loaded, privileges: [:])).detail
            // A truncated membership response cannot remove the tail of a
            // complete saved list; a partial one is shown, flagged as such.
            if loaded.trackIds.count < loaded.trackCount, isComplete {
                errorMessage = String(localized: "歌单数据不完整，请重试")
                return
            }
            applyRemovedOccurrences(to: &loaded)
            let known = Dictionary((tracks + loaded.tracks).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
            loaded.tracks = loaded.trackIds.compactMap { known[$0.id] }
            detail = loaded
            tracks = loaded.tracks.filter { !reducedRecommendationIDs.contains($0.id) }
            let ids = Set(loaded.trackIds.map(\.id))
            if let fresh = response.privileges {
                // The response is the current truth for the tracks it covers;
                // a cached VIP/no-copyright flag must not outlive it.
                let covered = Set(loaded.tracks.map(\.id))
                privileges = privileges.filter { ids.contains($0.key) && !covered.contains($0.key) }
                merge(privileges: fresh)
            } else {
                merge(privileges: nil, retaining: ids)
            }
            if let message = incompleteMessage { errorMessage = message }
            isLoading = false
            await save(scope: scope, token: token)
            try await loadRemainingTracks(generation: generation, scope: scope, token: token, background: background)
        } catch {
            guard await current(generation, scope: scope, token: token, background: background) else { return }
            errorMessage = error is OfflineAudioError
                ? String(localized: "无法加载歌单，请重试") : error.localizedDescription
        }
    }

    private func loadRemainingTracks(generation: Int, scope: String?, token: UUID?, background: Bool) async throws {
        guard let detail, tracks.count < detail.trackIds.count else { return }
        isLoadingMore = true
        let loadedIDs = Set(tracks.map(\.id))
        let remaining = detail.trackIds.map(\.id).filter { !loadedIDs.contains($0) && !reducedRecommendationIDs.contains($0) }
        for chunk in stride(from: 0, to: remaining.count, by: 500)
            .map({ Array(remaining.dropFirst($0).prefix(500)) }) {
            guard await current(generation, scope: scope, token: token, background: background) else { return }
            let response = try await tracksLoader(chunk)
            guard await current(generation, scope: scope, token: token, background: background) else { return }
            let known = Dictionary((tracks + response.songs).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
            tracks = (self.detail?.trackIds ?? []).compactMap { known[$0.id] }
                .filter { !reducedRecommendationIDs.contains($0.id) }
            merge(privileges: response.privileges)
            await save(scope: scope, token: token)
        }
    }

    private func valid(_ generation: Int, scope: String?) -> Bool {
        generation == loadGeneration && !Task.isCancelled && scope == accountScope()
    }

    private func current(_ generation: Int, scope: String?, token: UUID?, background: Bool) async -> Bool {
        guard valid(generation, scope: scope) else { return false }
        // Each visible caller finishes its own list. The newest refresh alone
        // may save the shared snapshot; superseded background work can stop.
        if background, let snapshots, let scope, let token,
           !(await snapshots.isCurrent(id: playlistID, scope: scope, token: token)) { return false }
        return valid(generation, scope: scope)
    }

    private func save(scope: String?, token: UUID?) async {
        guard let snapshots, let scope, let token, var detail, scope == accountScope(), !Task.isCancelled else { return }
        detail.tracks = tracks
        try? await snapshots.save(.init(detail: detail, privileges: privileges), scope: scope, token: token)
    }

    private func merge(privileges list: [TrackPrivilege]?, retaining ids: Set<Int>? = nil) {
        // Publish a complete response once. Mutating the @Published dictionary
        // per song notifies every observer and can copy a retained dictionary
        // for each of the 500 entries in a page.
        var merged = ids.map { ids in privileges.filter { ids.contains($0.key) } } ?? privileges
        for privilege in list ?? [] {
            merged[privilege.id] = privilege
        }
        if merged != privileges { privileges = merged }
    }

    /// Hides occurrences the user deleted here from a refresh that still
    /// returns them, until the server stops returning them.
    private func applyRemovedOccurrences(to loaded: inout PlaylistDetail) {
        guard !removedOccurrences.isEmpty else { return }
        for (trackID, count) in removedOccurrences {
            let present = loaded.trackIds.filter { $0.id == trackID }.count
            if present == 0 {
                removedOccurrences[trackID] = nil
                continue
            }
            var snapshot = PlaylistSnapshot(detail: loaded, privileges: [:])
            for _ in 0..<min(count, present) {
                snapshot.removeOccurrence(trackID, occurrence: 0)
            }
            loaded = snapshot.detail
            // trackCount keeps the server's total minus what we hid, so the
            // incomplete check does not fire on our own deletion.
            loaded.trackCount = loaded.trackIds.count
        }
    }

    /// Removes one occurrence of a (possibly repeated) song. Returns the
    /// canonical index it occupied, for undo.
    @discardableResult
    func remove(_ track: Track, occurrence: Int = 0) async -> Int? {
        var seen = 0
        let index = tracks.firstIndex { candidate in
            guard candidate.id == track.id else { return false }
            defer { seen += 1 }
            return seen == occurrence
        }
        guard let index else { return nil }
        removedOccurrences[track.id, default: 0] += 1
        tracks.remove(at: index)
        if var detail {
            var snapshot = PlaylistSnapshot(detail: detail, privileges: privileges)
            snapshot.removeOccurrence(track.id, occurrence: occurrence)
            self.detail = snapshot.detail
            privileges = snapshot.privileges
        }
        if let scope = loadedScope, scope == accountScope() {
            try? await snapshots?.remove(trackID: track.id, playlistID: playlistID,
                                         scope: scope, occurrence: occurrence)
        }
        return index
    }

    /// Puts a removed occurrence back (undo), at its old position.
    func restore(_ track: Track, at index: Int) async {
        if let count = removedOccurrences[track.id] {
            removedOccurrences[track.id] = count > 1 ? count - 1 : nil
        }
        let position = min(max(0, index), tracks.count)
        tracks.insert(track, at: position)
        if var detail {
            detail.tracks = tracks
            detail.trackIds.insert(TrackIDRef(id: track.id),
                                   at: min(position, detail.trackIds.count))
            detail.trackCount = detail.trackIds.count
            self.detail = detail
        }
        await persistSnapshot()
    }

    /// Writes the current detail (rename, subscribe state, …) back to the
    /// snapshot so an offline reopen does not resurrect the old values.
    func persistSnapshot() async {
        guard let snapshots, let scope = loadedScope, scope == accountScope(),
              var detail else { return }
        detail.tracks = tracks
        try? await snapshots.update(.init(detail: detail, privileges: privileges), scope: scope)
    }

    private func applyingRecommendations(to snapshot: PlaylistSnapshot) -> PlaylistSnapshot {
        var snapshot = snapshot
        for (id, replacement) in recommendationReplacements {
            snapshot.replaceRecommendation(id, with: replacement)
        }
        return snapshot
    }

    @discardableResult
    func replaceRecommendation(_ rejected: Track, with replacement: Track) -> Task<Void, Never>? {
        guard tracks.replaceRecommendation(rejected, with: replacement) else { return nil }
        // A replacement occupies the same position in membership as in the
        // visible list, so subsequent pages and offline loads preserve it.
        for (id, previous) in recommendationReplacements where previous.id == rejected.id {
            recommendationReplacements[id] = replacement
        }
        recommendationReplacements[rejected.id] = replacement
        reducedRecommendationIDs.insert(rejected.id)
        if var detail {
            detail.tracks = tracks
            let snapshot = applyingRecommendations(to: .init(detail: detail, privileges: privileges))
            self.detail = snapshot.detail
            privileges = snapshot.privileges
        }
        guard let snapshots, let scope = loadedScope, scope == accountScope() else { return nil }
        return Task {
            guard scope == accountScope() else { return }
            try? await snapshots.replaceRecommendation(trackID: rejected.id, with: replacement,
                                                       playlistID: playlistID, scope: scope)
        }
    }
}
