import Foundation
import AVFoundation
import CryptoKit

/// Runs the unchanged production BeatNet analyzer and production PlaybackSource on one authorized real file.
@main struct BeatAnalysisCheck {
    static func main() async throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        let before = try digest(url)
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        let source = PlaybackSource(url: url, bitrate: nil, format: url.pathExtension)
        let analysis = try await AutoMixAudioAnalyzer().analyzeFullTrack(
            AutoMixAnalysisRequest(songID: Int.min / 2 + 100, source: source, duration: duration, isDownloaded: false))
        guard analysis.bpm.isFinite, analysis.bpm > 0, !analysis.beats.isEmpty,
              analysis.featureStatistics.finiteValueCount == analysis.featureStatistics.valueCount,
              before == (try digest(url)) else { throw CocoaError(.fileReadCorruptFile) }
        let result: [String: Any] = ["file": url.lastPathComponent, "bpm": analysis.bpm,
            "confidence": analysis.confidence, "beats": analysis.beats.count,
            "downbeats": analysis.downbeats.count, "segments": analysis.analyzedSegmentCount,
            "featuresFinite": true, "sourceSHA256Unchanged": true, "status": "passed",
            "scope": "production full-track BeatNet analysis; BPM is an algorithm estimate"]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output, options: .atomic)
        print(String(decoding: data, as: UTF8.self))
    }
    private static func digest(_ url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
        return hash.finalize()
    }
}
