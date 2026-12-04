import XCTest
@testable import MeloXLocalLibrary

final class PlaybackStatisticsTests: XCTestCase {
    func testListeningThresholdSeekPauseAndDuplicateFinish() {
        var tracker = LocalPlaybackStatistics()
        let id = LocalLibraryStore.playbackIDs.lowerBound + 99
        let start = Date(timeIntervalSince1970: 10_000)
        tracker.begin(id, duration: 240, position: 0, at: start)
        XCTAssertTrue(tracker.sample(position: 0, rate: 1, at: start, discontinuity: false).isEmpty)
        var events: [LocalPlaybackEvent] = []
        for second in 1...10 { events += tracker.sample(position: Double(second), rate: 1, at: start.addingTimeInterval(Double(second)), discontinuity: false) }
        tracker.resetClock(position: 100, at: start.addingTimeInterval(10))
        XCTAssertTrue(tracker.sample(position: 100, rate: 0, at: start.addingTimeInterval(1_000), discontinuity: true).isEmpty)
        XCTAssertTrue(events.isEmpty)
        _ = tracker.sample(position: 100, rate: 1, at: start.addingTimeInterval(1_001), discontinuity: false)
        for second in 1...25 { events += tracker.sample(position: 100 + Double(second), rate: 1, at: start.addingTimeInterval(1_001 + Double(second)), discontinuity: false) }
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.kind, .played)
        let skip = tracker.finish(manuallySkipped: true, at: start.addingTimeInterval(1_030))
        XCTAssertEqual(skip.count, 1)
        XCTAssertEqual(skip.first?.kind, .skipped)
        XCTAssertEqual(skip.first?.sessionID, events.first?.sessionID)
        XCTAssertTrue(tracker.finish(manuallySkipped: true, at: start).isEmpty)
    }
    func testShortTrackHalfDurationAndPreloadDoesNotCount() {
        var tracker = LocalPlaybackStatistics()
        let id = LocalLibraryStore.playbackIDs.lowerBound + 100
        let start = Date(timeIntervalSince1970: 1_000)
        tracker.begin(id, duration: 4, position: 0, at: start)
        XCTAssertTrue(tracker.finish(manuallySkipped: true, at: start).isEmpty)
        tracker.begin(id, duration: 4, position: 0, at: start)
        _ = tracker.sample(position: 0, rate: 1, at: start, discontinuity: false)
        XCTAssertTrue(tracker.sample(position: 1, rate: 1, at: start.addingTimeInterval(1), discontinuity: false).isEmpty)
        XCTAssertEqual(tracker.sample(position: 2, rate: 1, at: start.addingTimeInterval(2), discontinuity: false).count, 1)
        XCTAssertTrue(tracker.finish(manuallySkipped: false, at: start.addingTimeInterval(4)).isEmpty)
        tracker.begin(123, duration: 4, position: 0, at: start)
        XCTAssertTrue(tracker.sample(position: 4, rate: 1, at: start.addingTimeInterval(4), discontinuity: false).isEmpty)
    }
}
