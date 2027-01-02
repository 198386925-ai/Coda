import Foundation
import Testing
@testable import CodaCore

@Suite("Playlist Search")
@MainActor
struct PlaylistSearchTests {
    @Test func searchesAllLoadedTracksInPlaylistOrder() throws {
        let model = PlaylistContent(playlistID: 1, persistsSortOrder: false)
        model.tracks = try (1...2_500).map { try track(id: $0, name: "Ordinary") }
        model.tracks[499] = try track(id: 500, name: "夜曲")
        model.tracks[2_499] = try track(id: 2_500, name: "夜曲 (Live)")

        model.filter = "夜曲"
        #expect(model.filteredTracks.map(\.id) == [500, 2_500])
        #expect(model.tracks.count == 2_500)

        model.filter = "不存在的歌曲"
        #expect(model.filteredTracks.isEmpty)

        model.filter = " \n "
        #expect(model.filteredTracks.map(\.id) == model.tracks.map(\.id))
    }

    @Test(arguments: ["\n 夜曲 \n", "周杰伦", "NOVEMBER", "cafe"])
    func searchesSongArtistAndAlbum(query: String) throws {
        let model = PlaylistContent(playlistID: 1, persistsSortOrder: false)
        model.tracks = [
            try track(id: 1, name: "夜曲", artist: "周杰伦", album: "November Café"),
            try track(id: 2, name: "Other", artist: "Other", album: "Other"),
        ]

        model.filter = query
        #expect(model.filteredTracks.map(\.id) == [1])
    }

    @Test func updatesResultsAsMoreTracksArriveOrAreRemoved() async throws {
        let model = PlaylistContent(playlistID: 1, persistsSortOrder: false)
        model.tracks = [try track(id: 1, name: "Other")]
        model.filter = "夜曲"
        #expect(model.filteredTracks.isEmpty)

        let matching = try track(id: 2, name: "夜曲")
        model.tracks.append(matching)
        #expect(model.filteredTracks.map(\.id) == [2])

        await model.remove(matching)
        #expect(model.filteredTracks.isEmpty)

        model.filter = ""
        #expect(model.filteredTracks.map(\.id) == [1])
    }

    @Test(arguments: [
        (PlaylistTrackSort.addedNewestFirst, [30, 10, 20]),
        (.addedOldestFirst, [20, 10, 30]),
        (.songName, [10, 20, 30]),
        (.albumName, [30, 20, 10]),
        (.artistName, [10, 20, 30]),
    ])
    func sortsStablyWithoutChangingCanonicalOrder(order: PlaylistTrackSort, expected: [Int]) throws {
        let model = PlaylistContent(playlistID: 1, persistsSortOrder: false)
        model.tracks = [
            try track(id: 30, name: "Song 10", artist: "B", album: "A"),
            try track(id: 10, name: "Song 2", artist: "A", album: "B"),
            try track(id: 20, name: "Song 2", artist: "A", album: "A"),
        ]

        model.sortOrder = order
        #expect(model.filteredTracks.map(\.id) == expected)
        #expect(model.tracks.map(\.id) == [30, 10, 20])
    }

    @Test func keepsSortOrderWhileSearchingLoadingAndClearing() async throws {
        let model = PlaylistContent(playlistID: 1, persistsSortOrder: false)
        model.tracks = [try track(id: 1, name: "Song 10")]
        model.sortOrder = .songName
        model.filter = "song"

        let earlier = try track(id: 2, name: "Song 2")
        model.tracks.append(earlier)
        #expect(model.filteredTracks.map(\.id) == [2, 1])

        model.filter = "10"
        #expect(model.filteredTracks.map(\.id) == [1])

        model.filter = ""
        #expect(model.filteredTracks.map(\.id) == [2, 1])

        await model.remove(earlier)
        #expect(model.filteredTracks.map(\.id) == [1])
    }

    @Test(arguments: ["ai ni", "aini", "lbjay", "来不及", "h3r3 ai", "别名歌"])
    func searchesPinyinMultiWordAndAlias(query: String) throws {
        let model = PlaylistContent(playlistID: 1, persistsSortOrder: false)
        let data = try JSONSerialization.data(withJSONObject: [
            "id": 1, "name": "来不及爱你", "alia": ["别名歌"],
            "ar": [["id": 1, "name": "h3R3"]],
            "al": ["id": 1, "name": "来不及爱你"], "dt": 1,
        ])
        model.tracks = [try JSONDecoder().decode(Track.self, from: data),
                        try track(id: 2, name: "Other")]
        model.filter = query
        #expect(model.filteredTracks.map(\.id) == [1])
    }

    @Test func removingOneDuplicateLeavesTheOther() async throws {
        let model = PlaylistContent(playlistID: 1, persistsSortOrder: false, snapshots: nil, accountScope: { "a" })
        let song = try track(id: 7, name: "Dup")
        model.tracks = [song, try track(id: 8, name: "Other"), song]
        let index = await model.remove(song, occurrence: 1)
        #expect(index == 2)
        #expect(model.tracks.map(\.id) == [7, 8])
        await model.restore(song, at: 2)
        #expect(model.tracks.map(\.id) == [7, 8, 7])
    }

    @Test func addedTimeSortUsesRealTimesWhenPresent() throws {
        func dated(id: Int, addedAt: Int) throws -> Track {
            let data = try JSONSerialization.data(withJSONObject: [
                "id": id, "name": "Song \(id)", "addedAt": addedAt,
                "ar": [["id": 1, "name": "Artist"]], "al": ["id": 1, "name": "Album"], "dt": 1,
            ])
            return try JSONDecoder().decode(Track.self, from: data)
        }
        let tracks = [try dated(id: 1, addedAt: 300), try dated(id: 2, addedAt: 100),
                      try dated(id: 3, addedAt: 200)]
        #expect(PlaylistTrackSort.addedNewestFirst.sorted(tracks).map(\.id) == [1, 3, 2])
        #expect(PlaylistTrackSort.addedOldestFirst.sorted(tracks).map(\.id) == [2, 3, 1])
        #expect(PlaylistTrackSort.addedNewestFirst.label(hasAddedTimes: true).contains("添加时间"))
        #expect(PlaylistTrackSort.addedNewestFirst.label(hasAddedTimes: false) == "默认顺序")
    }

    private func track(id: Int, name: String, artist: String = "Artist", album: String = "Album") throws -> Track {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": id, "name": name,
            "ar": [["id": 1, "name": artist]],
            "al": ["id": 1, "name": album], "dt": 1,
        ])
        return try JSONDecoder().decode(Track.self, from: data)
    }
}
