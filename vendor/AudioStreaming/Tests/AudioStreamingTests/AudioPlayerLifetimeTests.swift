import AVFoundation
import XCTest
@testable import AudioStreaming

final class AudioPlayerLifetimeTests: XCTestCase {
    @MainActor
    func testStoppedPlayersReleaseTheirRenderGraphs() async throws {
        for _ in 0..<3 {
            var instance: AudioPlayer? = AudioPlayer()
            instance?.volume = 0
            weak var player = instance
            weak var engine = instance?.mainMixerNode.engine
            XCTAssertNotNil(engine)
            // Allow asynchronous output-unit initialization to complete.
            try await Task.sleep(for: .milliseconds(250))
            instance?.stop()
            instance = nil
            let deadline = Date().addingTimeInterval(2)
            while (player != nil || engine != nil), Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertNil(player, "A stopped decoder must be released between tracks")
            XCTAssertNil(engine, "The manual-rendering callbacks must not retain a discarded engine")
        }
    }
}
