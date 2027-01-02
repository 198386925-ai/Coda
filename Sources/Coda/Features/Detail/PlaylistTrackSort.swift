import Foundation

enum PlaylistTrackSort: String, CaseIterable {
    case addedNewestFirst = "添加时间（由新到旧）"
    case addedOldestFirst = "添加时间（由旧到新）"
    case songName = "歌曲名"
    case albumName = "专辑名"
    case artistName = "歌手名"

    /// The label shown in the sort menu. Without per-song add times the
    /// first two orders are just the playlist's own order and its reverse,
    /// and they say so instead of claiming to be an add time.
    func label(hasAddedTimes: Bool) -> String {
        switch self {
        case .addedNewestFirst: return hasAddedTimes ? rawValue : String(localized: "默认顺序")
        case .addedOldestFirst: return hasAddedTimes ? rawValue : String(localized: "倒序")
        default: return rawValue
        }
    }

    static func hasAddedTimes(_ tracks: [Track]) -> Bool {
        tracks.contains { ($0.addedAtMS ?? 0) > 0 }
    }

    func sorted(_ tracks: [Track]) -> [Track] {
        switch self {
        case .addedNewestFirst, .addedOldestFirst:
            guard Self.hasAddedTimes(tracks) else {
                // The liked playlist is supplied in newest-addition order;
                // an ordinary playlist in its arranged order. Preserve that
                // order or reverse it; song IDs say nothing about add time.
                return self == .addedNewestFirst ? tracks : Array(tracks.reversed())
            }
            let newestFirst = self == .addedNewestFirst
            return tracks.enumerated().sorted { lhs, rhs in
                let left = lhs.element.addedAtMS ?? 0
                let right = rhs.element.addedAtMS ?? 0
                if left != right { return newestFirst ? left > right : left < right }
                return lhs.offset < rhs.offset
            }.map(\.element)
        case .songName, .albumName, .artistName:
            let name: (Track) -> String = switch self {
            case .songName: { $0.name }
            case .albumName: { $0.album.name }
            default: { $0.artistNames }
            }
            let entries = tracks.enumerated().map { (index: $0.offset, track: $0.element, name: name($0.element)) }
            return entries.sorted {
                let comparison = $0.name.localizedStandardCompare($1.name)
                return comparison == .orderedSame ? $0.index < $1.index : comparison == .orderedAscending
            }.map(\.track)
        }
    }
}
