import XCTest
@testable import MeloXLocalLibrary

final class AlphabetIndexTests: XCTestCase {
    func testChineseLatinAccentsNumbersAndLeadingSymbols() {
        let examples = ["周杰伦": "Z", "陈奕迅": "C", "【棕噪音】": "Z", "...Baby One More Time": "B",
                        "Édith Piaf": "E", "Ｂｅａｔｌｅｓ": "B", "  7 AND 5": "#", "🎵": "#", "": "#"]
        for (name, expected) in examples {
            XCTAssertEqual(LocalLibraryAlphabetIndex.initial(for: name), expected, name)
        }
    }

    func testRailOrderIsFixedWhileTargetsFollowDisplayedOrder() {
        let items: [LocalLibraryAlphabetIndex.Item] = [
            .init(id: "zhou", title: "周杰伦"), .init(id: "zhang", title: "张信哲"),
            .init(id: "adele", title: "Adele"), .init(id: "seven", title: "7 AND 5")
        ]
        let ascending = LocalLibraryAlphabetIndex.entries(for: .init(items: items))
        XCTAssertEqual(ascending.map(\.letter), ["#", "A", "Z"])
        XCTAssertEqual(ascending.last?.target.id, "zhou")
        let descending = LocalLibraryAlphabetIndex.entries(for: .init(items: items.reversed()))
        XCTAssertEqual(descending.map(\.letter), ["#", "A", "Z"])
        XCTAssertEqual(descending.last?.target.id, "zhang")
        let filtered = LocalLibraryAlphabetIndex.entries(for: .init(items: [items[2]]))
        XCTAssertEqual(filtered.map(\.target.id), ["adele"])
        XCTAssertTrue(LocalLibraryAlphabetIndex.entries(for: .init(items: [])).isEmpty)
    }
    func testAllLettersRemainCanonicalWithScrambledOrReversedContent() {
        let alphabet = (65...90).compactMap { UnicodeScalar($0).map(String.init) }
        let scrambled = ["M", "Z", "C", "A", "T", "G", "B", "Y", "E", "N", "H", "X", "L", "F", "U", "D", "R", "I", "W", "K", "S", "J", "V", "O", "Q", "P"]
        let items = scrambled.map { LocalLibraryAlphabetIndex.Item(id: $0, title: $0 + " Song") }
            + [.init(id: "numeric", title: "7 AND 5")]
        for content in [items, Array(items.reversed())] {
            let entries = LocalLibraryAlphabetIndex.entries(for: .init(items: content))
            XCTAssertEqual(entries.map(\.letter), ["#"] + alphabet)
            XCTAssertEqual(entries.map(\.target.id), ["numeric"] + alphabet)
        }
    }

    func testMixedScriptCollationNeverDeterminesRailOrder() {
        let items: [LocalLibraryAlphabetIndex.Item] = [
            .init(id: "round", title: "’Round Midnight"), .init(id: "song", title: "🎵Song"),
            .init(id: "numeric", title: "1234"), .init(id: "a", title: "阿"),
            .init(id: "zhou", title: "周杰伦"), .init(id: "adele", title: "Adele")
        ]
        let entries = LocalLibraryAlphabetIndex.entries(for: .init(items: items))
        XCTAssertEqual(entries.map(\.letter), ["#", "A", "R", "S", "Z"])
        XCTAssertEqual(entries.first { $0.letter == "A" }?.target.id, "a")
        let reversed = LocalLibraryAlphabetIndex.entries(for: .init(items: items.reversed()))
        XCTAssertEqual(reversed.map(\.letter), entries.map(\.letter))
        XCTAssertEqual(reversed.first { $0.letter == "A" }?.target.id, "adele")
    }

}
