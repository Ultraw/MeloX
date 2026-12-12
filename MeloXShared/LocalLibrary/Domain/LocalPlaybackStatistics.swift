import Foundation

nonisolated struct LocalPlaybackEvent: Sendable {
    enum Kind: String, Sendable { case played, skipped, completed }
    var sessionID: UUID
    var playbackID: Int64
    var kind: Kind
    var date: Date
    var key: String { sessionID.uuidString + ":" + kind.rawValue }
}

/// Counts listened time from clock intervals. Seeking and paused time do not count as listening.
nonisolated struct LocalPlaybackStatistics {
    private struct Session {
        var id = UUID()
        var track: Int64
        var duration: Double
        var position: Double
        var date: Date
        var rate = 0.0
        var listened = 0.0
        var completionListened = 0.0
        var counted = false
        var canComplete: Bool
    }
    private var session: Session?
    mutating func begin(_ track: Int64, duration: Double, position: Double, at date: Date) {
        guard LocalLibraryStore.playbackIDs.contains(track) || track > 0 else { session = nil; return }
        if session?.track == track { resetClock(position: position, at: date); return }
        session = Session(track: track, duration: duration, position: position, date: date, canComplete: position <= 0.5)
    }
    mutating func updateDuration(_ duration: Double) {
        if duration.isFinite, duration > 0 { session?.duration = duration }
    }
    mutating func resetClock(position: Double, at date: Date, seeking: Bool = false) {
        if seeking {
            session?.canComplete = position <= 0.5
            session?.completionListened = 0
        }
        session?.position = position; session?.date = date; session?.rate = 0
    }
    mutating func sample(position: Double, rate: Double, at date: Date, discontinuity: Bool) -> [LocalPlaybackEvent] {
        guard var current = session else { return [] }
        let elapsed = date.timeIntervalSince(current.date)
        let delta = position - current.position
        if !discontinuity, current.rate > 0, elapsed > 0, elapsed < 5, delta > 0, delta <= elapsed * 2 + 0.5 {
            let listened = min(delta, elapsed * current.rate)
            current.listened += listened
            current.completionListened += listened
        }
        current.date = date; current.position = position; current.rate = rate
        var events: [LocalPlaybackEvent] = []
        let threshold = min(30, current.duration / 2)
        if LocalLibraryStore.playbackIDs.contains(current.track), !current.counted, threshold > 0, current.listened >= threshold {
            current.counted = true
            events = [LocalPlaybackEvent(sessionID: current.id, playbackID: current.track, kind: .played, date: date)]
        }
        session = current
        return events
    }
    mutating func finish(manuallySkipped: Bool, naturallyEnded: Bool = true, at date: Date) -> [LocalPlaybackEvent] {
        defer { session = nil }
        guard let current = session, current.duration.isFinite, current.duration > 0 else { return [] }
        // Require an uninterrupted traversal from the start. Leave a small allowance
        // for the engine's first/final clock samples, never for skipped sections.
        let tolerance = min(2, current.duration * 0.02)
        if !manuallySkipped, naturallyEnded, current.canComplete,
           current.completionListened >= current.duration - tolerance,
           current.position >= current.duration - tolerance {
            return [LocalPlaybackEvent(sessionID: current.id, playbackID: current.track, kind: .completed, date: date)]
        }
        guard manuallySkipped, LocalLibraryStore.playbackIDs.contains(current.track), current.listened > 0,
              current.position < current.duration * 0.9 else { return [] }
        return [LocalPlaybackEvent(sessionID: current.id, playbackID: current.track, kind: .skipped, date: date)]
    }
}
