import Observation

/// Cell/menu closures share one current projection instead of retaining historical
/// copies of all tracks, indexes and album groups through captured view values.
@MainActor @Observable
final class DesktopLibraryProjectionStorage {
    var value = DesktopLibraryProjection()
}
