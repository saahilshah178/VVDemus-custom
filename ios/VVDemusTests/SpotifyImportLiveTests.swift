import XCTest
@testable import VVDemus

/// Runs a real Spotify link through the real importer and prints what every row became.
///
/// `TrackMatcherTests` can only pin the cases somebody already thought of. What it cannot say is
/// how a particular playlist fares against today's YouTube Music, and the failure that matters —
/// a row matched to the wrong recording — is invisible in the summary, which counts it as a
/// success. This prints both sides next to each other so a person can read down the list.
///
/// Opt-in by environment rather than by a `skippedTests` entry, because it needs a link anyway:
///
/// ```
/// TEST_RUNNER_SPOTIFY_PLAYLIST_LINK='https://open.spotify.com/playlist/…' \
///   xcodebuild test -scheme VVDemus -destination '…' \
///   -only-testing:VVDemusTests/SpotifyImportLiveTests
/// ```
///
/// Nothing reaches the simulator's library: the store is a recording double.
@MainActor
final class SpotifyImportLiveTests: XCTestCase {

    private final class RecordingStore: PlaylistWriting {
        private(set) var name: String?
        private(set) var tracks: [Track] = []

        @discardableResult
        func create(name: String) -> Playlist {
            self.name = name
            return Playlist(name: name)
        }

        func addTrack(_ track: Track, to playlist: Playlist) { tracks.append(track) }
    }

    private final class Recorder {
        var page: SpotifyPlaylistPage?
        var candidates: [String: [Track]] = [:]
    }

    func testImportsTheLinkInTheEnvironment() async throws {
        guard let link = ProcessInfo.processInfo.environment["SPOTIFY_PLAYLIST_LINK"], !link.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_SPOTIFY_PLAYLIST_LINK to run this against the network.")
        }

        let store = RecordingStore()
        let recorder = Recorder()
        let importer = SpotifyImporter(
            fetchPage: { id in
                let page = try await SpotifyImportClient.fetch(playlistId: id)
                await MainActor.run { recorder.page = page }
                return page
            },
            search: { query in
                let found = try await APIClient.shared.search(query, limit: SpotifyImporter.searchLimit)
                await MainActor.run { recorder.candidates[query] = found }
                return found
            },
            store: store
        )
        await importer.run(link: link, name: nil)

        guard case .finished(let summary) = importer.phase else {
            return XCTFail("The import did not finish: \(importer.phase)")
        }
        let page = try XCTUnwrap(recorder.page)

        print("LIVE \"\(summary.playlistName)\": added \(summary.added) of \(summary.requested), "
              + "\(summary.misses.count) missed, stopped early: \(summary.stoppedEarly)")
        for (index, row) in page.tracks.enumerated() {
            let wanted = "\(row.title) | \(row.artist) | \((row.durationMs ?? 0) / 1000)s"
            let candidates = recorder.candidates[SpotifyImporter.searchQuery(for: row)] ?? []
            if let match = TrackMatcher.bestMatch(for: row, among: candidates) {
                print("LIVE \(index + 1) OK   \(wanted)\nLIVE        -> \(Self.describe(match))")
            } else {
                print("LIVE \(index + 1) MISS \(wanted)")
                for candidate in candidates { print("LIVE        ?? \(Self.describe(candidate))") }
            }
        }
        // The whole result as data, so it can be compared between runs.
        let json = try JSONEncoder().encode(store.tracks)
        print("LIVEJSON \(String(decoding: json, as: UTF8.self))")

        XCTAssertFalse(summary.stoppedEarly, "The rate limiter cut the run short, so the counts mean nothing")
        XCTAssertGreaterThan(summary.added, 0)
    }

    private static func describe(_ track: Track) -> String {
        "\(track.title) | \(track.artist) | \(track.durationSeconds.map { "\($0)s" } ?? "?") | \(track.videoId)"
    }
}
