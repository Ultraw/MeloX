import XCTest
@testable import MeloXLocalLibrary

final class LyricsSidecarTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/Music")
    private var audio: URL { directory.appendingPathComponent("Artist - Song (theater version).mp3") }
    private func file(_ name: String) -> URL { directory.appendingPathComponent(name) }

    func testAlbumSuffixIsMatchedWithoutRenamingFiles() {
        let lyric = file("Artist - Song (theater version) - Best [Disc 2].lrc")
        XCTAssertTrue(LocalLyricsSidecar.directCandidates(for: audio, album: "Best [Disc 2]").contains(lyric))
        XCTAssertEqual(LocalLyricsSidecar.matchingFiles(for: audio, album: "Best [Disc 2]", in: [lyric]), [lyric])
    }

    func testExactStemAndFormatPriorityDoesNotDependOnDirectoryOrder() {
        let lrc = file("Artist - Song (theater version).lrc")
        let ttml = file("Artist - Song (theater version).ttml")
        let album = file("Artist - Song (theater version) - Best.lrc")
        XCTAssertEqual(LocalLyricsSidecar.matchingFiles(for: audio, album: "Best", in: [album, ttml, lrc]), [lrc, ttml, album])
    }

    func testDifferentVersionOrAlbumDoesNotMatch() {
        let others = [file("Artist - Song (live) - Best.lrc"), file("Artist - Song (theater version) - Other.lrc"),
                      file("Artist - Song (theater version) extended.lrc"), file("Artist - Song.lrc")]
        XCTAssertTrue(LocalLyricsSidecar.matchingFiles(for: audio, album: "Best", in: others).isEmpty)
        XCTAssertTrue(LocalLyricsSidecar.matchingFiles(for: audio, album: nil,
            in: [file("Artist - Song (theater version) - Best.lrc")]).isEmpty)
    }

    func testUnicodeNormalizationWidthCaseAndUppercaseExtension() {
        let audio = file("歌手 - 街て\u{3099}.mp3")
        let lyric = file("歌手 - 街で - ＢＥＳＴ.LRC")
        XCTAssertEqual(LocalLyricsSidecar.matchingFiles(for: audio, album: "best", in: [lyric]), [lyric])
    }

    func testAmbiguousNormalizedNamesAreNotChosenArbitrarily() {
        let a = file("ARTIST - SONG (THEATER VERSION).LRC")
        let b = file("artist - song (theater version).LRC")
        XCTAssertTrue(LocalLyricsSidecar.matchingFiles(for: audio, album: nil, in: [a,b]).isEmpty)
        let exact = file("Artist - Song (theater version).lrc")
        XCTAssertEqual(LocalLyricsSidecar.matchingFiles(for: audio, album: nil, in: [a,exact,b]), [exact])
    }

    func testAlbumMetadataCannotTurnSidecarLookupIntoANestedPath() {
        let candidates = LocalLyricsSidecar.directCandidates(for: audio, album: "../../Other")
        XCTAssertEqual(candidates.count, 3)
        XCTAssertTrue(candidates.allSatisfy { $0.deletingLastPathComponent().pathComponents == directory.pathComponents })
    }
}
