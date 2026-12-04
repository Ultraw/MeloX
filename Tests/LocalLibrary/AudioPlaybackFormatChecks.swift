import Foundation
import AVFoundation

@main struct AudioPlaybackFormatChecks {
    @MainActor static func main() async throws {
        var ticks = 0
        let heartbeat = Task { @MainActor in
            for _ in 0..<30 { ticks += 1; try await Task.sleep(for: .milliseconds(10)) }
        }
        let format = await AudioPlaybackFormat.load(from: URL(fileURLWithPath: "/probe.flac")) { _ in
            precondition(!Thread.isMainThread, "Blocking local file probe ran on the UI thread")
            Thread.sleep(forTimeInterval: 0.2)
            return AudioPlaybackFormatDetails(sampleRate: 96_000, channels: 2,
                layout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Stereo))
        }
        precondition(ticks >= 10, "UI executor did not remain responsive during the file probe")
        precondition(format?.sampleRate == 96_000 && format?.channelCount == 2 && format?.isInterleaved == true)
        precondition(format?.channelLayout?.layoutTag == kAudioChannelLayoutTag_Stereo)
        precondition(format?.commonFormat == .pcmFormatFloat32)
        heartbeat.cancel()
        let task = Task { @MainActor in
            await AudioPlaybackFormat.load(from: URL(fileURLWithPath: "/cancel.flac")) { _ in
                Thread.sleep(forTimeInterval: 0.02)
                return AudioPlaybackFormatDetails(sampleRate: 44_100, channels: 1)
            }
        }
        task.cancel()
        let cancelled = await task.value
        precondition(cancelled == nil, "Cancelled probe published a format")
        let real = await AudioPlaybackFormat.load(from: URL(fileURLWithPath: CommandLine.arguments[1]))
        precondition(real?.sampleRate == 44_100 && real?.channelCount == 1 && real?.commonFormat == .pcmFormatFloat32)
        print("Audio format: background probe, UI heartbeat, channel layout, cancellation and real FLAC passed")
    }
}
