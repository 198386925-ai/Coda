import Foundation

struct PlaylistSnapshot: Codable {
    var detail: PlaylistDetail
    var privileges: [Int: TrackPrivilege]
    var savedAt: Date = .now

    var isComplete: Bool {
        detail.trackIds.count == detail.trackCount
            && Set(detail.tracks.map(\.id)) == Set(detail.trackIds.map(\.id))
    }

    func needsBackgroundRefresh(summary: PlaylistSummary?, now: Date = .now) -> Bool {
        guard isComplete else { return true }
        if let summary {
            guard summary.trackCount == detail.trackCount, summary.name == detail.name else { return true }
            if let updated = summary.updateTime, updated > 0, detail.updateTime > 0 {
                return updated != detail.updateTime
            }
        }
        let age = now.timeIntervalSince(savedAt)
        return age < 0 || age >= 5 * 60
    }

    mutating func remove(_ ids: Set<Int>) {
        detail.tracks.removeAll { ids.contains($0.id) }
        detail.trackIds.removeAll { ids.contains($0.id) }
        detail.trackCount = detail.trackIds.count
        privileges = privileges.filter { !ids.contains($0.key) }
    }

    /// Removes one occurrence of a repeated song, leaving the others.
    mutating func removeOccurrence(_ trackID: Int, occurrence: Int) {
        func dropOne<T>(_ array: inout [T], id: (T) -> Int) {
            var seen = 0
            if let index = array.firstIndex(where: { element in
                guard id(element) == trackID else { return false }
                defer { seen += 1 }
                return seen == occurrence
            }) { array.remove(at: index) }
        }
        dropOne(&detail.tracks) { $0.id }
        dropOne(&detail.trackIds) { $0.id }
        detail.trackCount = detail.trackIds.count
        if !detail.trackIds.contains(where: { $0.id == trackID }) {
            privileges[trackID] = nil
        }
    }

    mutating func replaceRecommendation(_ trackID: Int, with replacement: Track) {
        guard detail.trackIds.contains(where: { $0.id == trackID })
                || detail.tracks.contains(where: { $0.id == trackID }) else { return }
        let previousCount = detail.trackIds.count
        var seen: Set<Int> = []
        detail.trackIds = detail.trackIds.map { $0.id == trackID ? TrackIDRef(id: replacement.id) : $0 }
            .filter { seen.insert($0.id).inserted }
        detail.trackCount -= previousCount - detail.trackIds.count
        seen = []
        detail.tracks = detail.tracks.map { $0.id == trackID ? replacement : $0 }
            .filter { seen.insert($0.id).inserted }
        privileges[trackID] = nil
        if let privilege = replacement.embeddedPrivilege { privileges[replacement.id] = privilege }
    }
}

/// Library metadata is app data, independent of evictable audio and artwork.
actor PlaylistSnapshotStore {
    static let shared = PlaylistSnapshotStore(directory: CodaPaths.applicationSupport.appendingPathComponent("playlists"))
    let directory: URL
    private var refreshes: [URL: (token: UUID, background: Bool)] = [:]
    private var foregroundRefreshes: [URL: Set<UUID>] = [:]
    private var removedTracks: [URL: [Int: Int]] = [:]
    private var lastPrune: Date?
    private var recommendationReplacements: [URL: [Int: Track]] = [:]

    init(directory: URL) { self.directory = directory }

    func load(id: Int, scope: String) -> PlaylistSnapshot? {
        guard let data = try? Data(contentsOf: file(id: id, scope: scope)),
              let snapshot = try? JSONDecoder().decode(PlaylistSnapshot.self, from: data),
              snapshot.detail.id == id else { return nil }
        return snapshot
    }

    /// An opened playlist takes priority over a background library refresh.
    func beginRefresh(id: Int, scope: String, background: Bool) -> UUID? {
        let url = file(id: id, scope: scope)
        if background, foregroundRefreshes[url]?.isEmpty == false { return nil }
        let token = UUID()
        if !background { foregroundRefreshes[url, default: []].insert(token) }
        refreshes[url] = (token, background)
        removedTracks[url] = [:]
        recommendationReplacements[url] = [:]
        return token
    }

    func isCurrent(id: Int, scope: String, token: UUID) -> Bool {
        refreshes[file(id: id, scope: scope)]?.token == token
    }

    func finishRefresh(id: Int, scope: String, token: UUID) {
        let url = file(id: id, scope: scope)
        foregroundRefreshes[url]?.remove(token)
        if foregroundRefreshes[url]?.isEmpty == true { foregroundRefreshes[url] = nil }
        guard refreshes[url]?.token == token else { return }
        refreshes[url] = nil
        removedTracks[url] = nil
        recommendationReplacements[url] = nil
    }

    func save(_ snapshot: PlaylistSnapshot, scope: String, token: UUID) throws {
        let url = file(id: snapshot.detail.id, scope: scope)
        guard refreshes[url]?.token == token else { return }
        var snapshot = snapshot
        pruneIfDue()
        for (id, replacement) in recommendationReplacements[url] ?? [:] {
            snapshot.replaceRecommendation(id, with: replacement)
        }
        for (trackID, count) in removedTracks[url] ?? [:] {
            for _ in 0..<count { snapshot.removeOccurrence(trackID, occurrence: 0) }
        }
        try write(snapshot, to: url)
    }

    /// Writes a snapshot outside a refresh (rename, subscribe, undo),
    /// still honouring deletions recorded during an in-flight refresh.
    func update(_ snapshot: PlaylistSnapshot, scope: String) throws {
        let url = file(id: snapshot.detail.id, scope: scope)
        var snapshot = snapshot
        for (id, replacement) in recommendationReplacements[url] ?? [:] {
            snapshot.replaceRecommendation(id, with: replacement)
        }
        for (trackID, count) in removedTracks[url] ?? [:] {
            for _ in 0..<count { snapshot.removeOccurrence(trackID, occurrence: 0) }
        }
        try write(snapshot, to: url)
    }

    func remove(trackID: Int, playlistID: Int, scope: String, occurrence: Int = 0) throws {
        let url = file(id: playlistID, scope: scope)
        if refreshes[url] != nil { removedTracks[url, default: [:]][trackID, default: 0] += 1 }
        guard var snapshot = load(id: playlistID, scope: scope) else { return }
        snapshot.removeOccurrence(trackID, occurrence: occurrence)
        try write(snapshot, to: url)
    }

    /// A deleted or unsubscribed playlist leaves no snapshot behind, in any
    /// account scope, so history cannot resurrect it offline.
    func delete(id: Int) {
        let scopes = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        for scope in scopes {
            let url = scope.appendingPathComponent("\(id).json")
            try? FileManager.default.removeItem(at: url)
            refreshes[url] = nil
            foregroundRefreshes[url] = nil
            removedTracks[url] = nil
            recommendationReplacements[url] = nil
        }
    }

    /// Snapshots are a cache, not an archive: drop ones untouched for
    /// `maxAge`, then the oldest until the whole store fits `maxBytes`.
    func prune(maxAge: TimeInterval = 90 * 86_400, maxBytes: Int64 = 64 * 1_024 * 1_024,
               now: Date = .now) {
        let manager = FileManager.default
        guard let scopes = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return }
        var files: [(url: URL, size: Int64, modified: Date)] = []
        for scope in scopes {
            for url in (try? manager.contentsOfDirectory(
                at: scope, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? [] {
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                files.append((url, Int64(values?.fileSize ?? 0),
                              values?.contentModificationDate ?? .distantPast))
            }
        }
        var total: Int64 = 0
        for file in files.sorted(by: { $0.modified > $1.modified }) {
            total += file.size
            if now.timeIntervalSince(file.modified) > maxAge || total > maxBytes {
                try? manager.removeItem(at: file.url)
                total -= file.size
            }
        }
    }

    private func pruneIfDue() {
        let now = Date()
        if let lastPrune, now.timeIntervalSince(lastPrune) < 86_400 { return }
        lastPrune = now
        prune(now: now)
    }

    func replaceRecommendation(trackID: Int, with replacement: Track, playlistID: Int, scope: String) throws {
        let url = file(id: playlistID, scope: scope)
        if refreshes[url] != nil {
            for (id, previous) in recommendationReplacements[url] ?? [:] where previous.id == trackID {
                recommendationReplacements[url]?[id] = replacement
            }
            recommendationReplacements[url, default: [:]][trackID] = replacement
        }
        guard var snapshot = load(id: playlistID, scope: scope) else { return }
        snapshot.replaceRecommendation(trackID, with: replacement)
        try write(snapshot, to: url)
    }

    private func file(id: Int, scope: String) -> URL {
        directory.appendingPathComponent(OfflineMetadataStore.key(scope), isDirectory: true)
            .appendingPathComponent("\(id).json")
    }

    private func write(_ snapshot: PlaylistSnapshot, to url: URL) throws {
        try DownloadFileProtection.prepareDirectory(url.deletingLastPathComponent())
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        try DownloadFileProtection.protect(url)
    }
}
