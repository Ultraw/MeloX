import Foundation

nonisolated enum LocalLibraryWallScale {
    static let widths: [Double] = [110, 150, 205, 280]
    static func clamped(_ level: Int) -> Int { min(widths.count, max(1, level)) }
    static func stepping(_ level: Int, by step: Int) -> Int { clamped(clamped(level) + step) }

    static func preview(from level: Int, magnification: Double) -> Double {
        guard magnification.isFinite, magnification > 0 else { return 1 }
        let width = widths[clamped(level) - 1]
        return min(widths.last! / width, max(widths[0] / width, magnification))
    }

    struct Grid: Equatable, Sendable {
        let columns: Int
        let tileWidth: Double
    }
    struct Anchor: Equatable, Sendable {
        let item: Int
        let rowFraction: Double
    }
    /// The grid has uniform single-line metadata. Its total height gives us the
    /// actual row stride without geometry observers on every card.
    static func anchor(grid: Grid, count: Int, height: Double, x: Double, y: Double) -> Anchor? {
        guard count > 0, grid.columns > 0, height.isFinite, x.isFinite, y.isFinite else { return nil }
        let rows = (count + grid.columns - 1) / grid.columns
        let stride = (height - 48 + 25) / Double(rows)
        guard stride > 0 else { return nil }
        let rowPosition = max(0, (y - 24) / stride)
        let row = Int(min(Double(rows - 1), rowPosition))
        let column = Int(min(Double(grid.columns - 1), max(0, (x - 34) / (grid.tileWidth + 24))))
        return Anchor(item: min(count - 1, row * grid.columns + column), rowFraction: min(1, max(0, rowPosition - Double(row))))
    }
    static func position(of anchor: Anchor, grid: Grid, count: Int, height: Double) -> Double? {
        guard count > 0, grid.columns > 0, height.isFinite, anchor.rowFraction.isFinite else { return nil }
        let rows = (count + grid.columns - 1) / grid.columns
        let stride = (height - 48 + 25) / Double(rows)
        guard stride > 0 else { return nil }
        let item = min(count - 1, max(0, anchor.item))
        let result = 24 + (Double(item / grid.columns) + min(1, max(0, anchor.rowFraction))) * stride
        return result.isFinite ? result : nil
    }
    /// Resolve adaptive columns once for the wall, rather than measuring every cover.
    static func grid(containerWidth: Double, level: Int) -> Grid {
        let width = containerWidth.isFinite ? min(100_000, max(1, containerWidth)) : 800
        let available = max(1, width - 68)
        let minimum = widths[clamped(level) - 1]
        let count = max(1, Int((available + 24) / (minimum + 24)))
        return Grid(columns: count, tileWidth: min(minimum + 40, (available - Double(count - 1) * 24) / Double(count)))
    }

    /// A little hysteresis keeps a pinch near a boundary from repeatedly reflowing the grid.
    static func pinching(from initial: Int, current: Int, magnification: Double) -> Int {
        var level = clamped(current)
        guard magnification.isFinite, magnification > 0 else { return level }
        let ratio = pow(widths[widths.count - 1] / widths[0], 1 / Double(widths.count - 1))
        let target = Double(clamped(initial)) + log(magnification) / log(ratio)
        while level < widths.count, target >= Double(level) + 0.6 { level += 1 }
        while level > 1, target <= Double(level) - 0.6 { level -= 1 }
        return level
    }
}
