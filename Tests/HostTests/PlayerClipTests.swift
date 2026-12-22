import XCTest
@testable import Host

/// The clip in the checkout, made by scripts/make-player-clip.sh.
final class PlayerClipTests: XCTestCase {
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("assets/player-clip")

    private func lines(_ name: String) throws -> [String] {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8).components(separatedBy: "\n")
    }

    /// `NAME=value` and `NAME="value"` of a playlist line.
    private func attribute(_ name: String, _ line: String) -> String? {
        guard let found = line.range(of: "[:,]\(name)=(\"[^\"]*\"|[^,]*)", options: .regularExpression) else { return nil }
        return line[found].split(separator: "=", maxSplits: 1).last.map { $0.trimmingCharacters(in: ["\""]) }
    }

    /// The files a playlist names: its plain lines and every `URI="…"`.
    private func names(_ lines: [String]) -> [String] {
        lines.compactMap { $0.hasPrefix("#") ? attribute("URI", $0) : $0.isEmpty ? nil : $0 }
    }

    /// Of each media playlist.
    private func durations(_ playlist: String) throws -> [Double] {
        try lines(playlist).filter { $0.hasPrefix("#EXTINF:") }
            .map { try XCTUnwrap(Double($0.dropFirst(8).prefix { $0 != "," }), $0) }
    }

    func testMasterListsQualitiesAudioAndSubtitles() throws {
        let master = try lines("master.m3u8")
        let heights = master.filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
            .map { attribute("RESOLUTION", $0)?.components(separatedBy: "x").last }
        XCTAssertEqual(heights, ["360", "720", "1080"])
        for type in ["AUDIO", "SUBTITLES"] {
            let options = master.filter { $0.hasPrefix("#EXT-X-MEDIA:") && attribute("TYPE", $0) == type }
            XCTAssertEqual(options.map { attribute("LANGUAGE", $0) }, ["en", "th"], type)
            XCTAssertEqual(options.map { attribute("NAME", $0) }, ["English", "ไทย"], type)
            XCTAssertEqual(options.map { attribute("DEFAULT", $0) }, [type == "AUDIO" ? "YES" : "NO", "NO"], type)
        }
    }

    func testEveryFileExistsAndNoneIsRemote() throws {
        let playlists = names(try lines("master.m3u8"))
        XCTAssertEqual(playlists.count, 7)
        var named = Set(playlists + ["master.m3u8"])
        for playlist in playlists { named.formUnion(names(try lines(playlist))) }
        for name in named where name.hasSuffix(".m3u8") {
            XCTAssertFalse(try lines(name).joined(separator: "\n").contains("http"), name)
        }
        XCTAssertEqual(named, Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)))
    }

    func testEveryPlaylistIsAMinuteAndEnds() throws {
        for playlist in names(try lines("master.m3u8")) {
            let sum = try durations(playlist).reduce(0, +)
            XCTAssertTrue((59...61).contains(sum), "\(playlist): \(sum)")
            XCTAssertEqual(try lines(playlist).last { !$0.isEmpty }, "#EXT-X-ENDLIST", playlist)
        }
    }

    func testQualitiesSwitchAtTheSameTimes() throws {
        let videos = names(try lines("master.m3u8").filter { !$0.hasPrefix("#EXT-X-MEDIA:") })
        XCTAssertEqual(videos.count, 3)
        for video in videos {
            XCTAssertEqual(try durations(video), Array(repeating: 2, count: 30), video)
        }
    }

    /// An app that seeks without tolerances may land at the start of a segment.
    func testSegmentsAreShort() throws {
        for playlist in names(try lines("master.m3u8")) {
            XCTAssertLessThanOrEqual(try XCTUnwrap(durations(playlist).max()), 2.1, playlist)
        }
    }

    func testSubtitlesNameTheSecond() throws {
        for (language, word) in [("en", "English"), ("th", "ไทย")] {
            let playlist = try XCTUnwrap(names(try lines("master.m3u8")).first { $0.contains("sub") && $0.contains(language) })
            let text = try names(try lines(playlist)).flatMap { try lines($0) }
            XCTAssertEqual(text.filter { $0.hasPrefix(word) }, (0..<60).map { "\(word) \($0)" })
            let at = try XCTUnwrap(text.firstIndex(of: "\(word) 12"))
            XCTAssertEqual(text[at - 1], "00:00:12.000 --> 00:00:13.000")
        }
    }

    func testStaysSmall() throws {
        let sizes = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            .map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        XCTAssertGreaterThan(sizes.count, 0)
        XCTAssertLessThan(sizes.reduce(0, +), 10 * 1024 * 1024)
    }
}
