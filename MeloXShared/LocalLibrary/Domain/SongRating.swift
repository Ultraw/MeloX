import Foundation

nonisolated enum SongRating {
    static func addingCompletion(to rating: Double) -> Double { min(5, max(0, rating) + 0.5) }
    static func filledDots(for rating: Double) -> Int { Int(min(5, max(0, rating)).rounded(.down)) }
    static func text(_ rating: Double) -> String { rating.formatted(.number.precision(.fractionLength(0...1))) }
}

extension LocalLibraryState {
    nonisolated func rating(for track: LocalTrack) -> Double {
        min(5, Double(track.rating) + (userContent.halfRatedSongs.contains(track.id) ? 0.5 : 0))
    }
    nonisolated func track(linkedToCloudSong id: Int) -> LocalTrack? {
        let linked = tracks.filter {
            guard let link = userContent.cloudSongs[$0.id] else { return false }
            return link.song.id == id && link.matches($0)
        }
        return linked.count == 1 ? linked.first : nil
    }
}

/// Shares the existing local-only online ratings with AppStorage observers.
@MainActor enum LocalCloudSongRatings {
    static let key = "desktop.neteaseSongRatings"
    static func decode(_ text: String) -> [String: Double] {
        (try? JSONDecoder().decode([String: Double].self, from: Data(text.utf8))) ?? [:]
    }
    static func set(_ rating: Double, songID: Int, defaults: UserDefaults = .standard) {
        guard songID > 0, rating.isFinite, (0...5).contains(rating) else { return }
        var values = decode(defaults.string(forKey: key) ?? "{}")
        values[String(songID)] = rating == 0 ? nil : rating
        if let data = try? JSONEncoder().encode(values), let text = String(data: data, encoding: .utf8) {
            defaults.set(text, forKey: key)
        }
    }
    static func complete(songID: Int, defaults: UserDefaults = .standard) {
        let rating = decode(defaults.string(forKey: key) ?? "{}")[String(songID)] ?? 0
        set(SongRating.addingCompletion(to: rating), songID: songID, defaults: defaults)
    }
}
