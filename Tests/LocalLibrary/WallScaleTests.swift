import XCTest
@testable import MeloXLocalLibrary

final class WallScaleTests: XCTestCase {
    func testPinchDirectionAndFourLevelLimits() {
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 2, current: 2, magnification: 1.25), 3)
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 2, current: 2, magnification: 0.8), 1)
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 1, current: 1, magnification: 3), 4)
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 4, current: 4, magnification: 0.3), 1)
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 4, current: 4, magnification: 100), 4)
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 1, current: 1, magnification: 0.001), 1)
    }
    func testPinchBoundaryHysteresisAndReversal() {
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 2, current: 2, magnification: 1.02), 2)
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 2, current: 2, magnification: 1.19), 2)
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 2, current: 2, magnification: 1.22), 3)
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 2, current: 3, magnification: 1.19), 3)
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 2, current: 3, magnification: 1.1), 2)
        // A second gesture takes the saved level as its new starting point.
        XCTAssertEqual(LocalLibraryWallScale.pinching(from: 3, current: 3, magnification: 1.25), 4)
    }
    func testInvalidGestureInputKeepsCurrentLevel() {
        for scale: Double in [0, -1, .nan, .infinity, -.infinity] {
            XCTAssertEqual(LocalLibraryWallScale.pinching(from: 2, current: 3, magnification: scale), 3)
        }
    }
    func testKeyboardAndSliderShareExistingLevelBounds() {
        XCTAssertEqual(LocalLibraryWallScale.stepping(2, by: 1), 3)
        XCTAssertEqual(LocalLibraryWallScale.stepping(2, by: -1), 1)
        XCTAssertEqual(LocalLibraryWallScale.stepping(4, by: 1), 4)
        XCTAssertEqual(LocalLibraryWallScale.stepping(1, by: -1), 1)
        XCTAssertEqual(LocalLibraryWallScale.stepping(99, by: -1), 3)
        XCTAssertEqual(LocalLibraryWallScale.widths, [110, 150, 205, 280])
    }
    func testPreviewRespectsZoomLimitsWithoutChangingCommittedLevel() {
        XCTAssertEqual(LocalLibraryWallScale.preview(from: 2, magnification: 1.17), 1.17)
        XCTAssertEqual(LocalLibraryWallScale.preview(from: 1, magnification: 0.5), 1)
        XCTAssertEqual(LocalLibraryWallScale.preview(from: 4, magnification: 2), 1)
        XCTAssertEqual(LocalLibraryWallScale.preview(from: 2, magnification: .nan), 1)
    }
    func testResolvedGridFitsViewportAtEverySizeAndSmallWindow() {
        for width in [20.0, 320, 800, 1348, 2560] {
            for level in 1...4 {
                let grid = LocalLibraryWallScale.grid(containerWidth: width, level: level)
                XCTAssertGreaterThanOrEqual(grid.columns, 1)
                XCTAssertGreaterThan(grid.tileWidth, 0)
                let occupied = Double(grid.columns) * grid.tileWidth + Double(grid.columns - 1) * 24
                XCTAssertLessThanOrEqual(occupied, max(1, width - 68) + 0.001)
                XCTAssertLessThanOrEqual(grid.tileWidth, LocalLibraryWallScale.widths[level - 1] + 40)
            }
        }
        XCTAssertEqual(LocalLibraryWallScale.grid(containerWidth: .nan, level: 2),
                       LocalLibraryWallScale.grid(containerWidth: 800, level: 2))
    }
    func testScrollAnchorSurvivesColumnCountAndTileSizeChange() throws {
        let before = LocalLibraryWallScale.grid(containerWidth: 1348, level: 2)
        let after = LocalLibraryWallScale.grid(containerWidth: 1348, level: 4)
        let count = 1973
        func height(_ grid: LocalLibraryWallScale.Grid) -> Double {
            let rows = (count + grid.columns - 1) / grid.columns
            return 48 + Double(rows) * (grid.tileWidth + 60) + Double(rows - 1) * 25
        }
        let anchor = try XCTUnwrap(LocalLibraryWallScale.anchor(grid: before, count: count, height: height(before), x: 500, y: 9000))
        let target = try XCTUnwrap(LocalLibraryWallScale.position(of: anchor, grid: after, count: count, height: height(after)))
        let roundTrip = try XCTUnwrap(LocalLibraryWallScale.anchor(grid: after, count: count, height: height(after),
            x: 34 + Double(anchor.item % after.columns) * (after.tileWidth + 24) + 5, y: target))
        XCTAssertEqual(roundTrip.item, anchor.item)
        XCTAssertEqual(roundTrip.rowFraction, anchor.rowFraction, accuracy: 0.0001)
    }
    func testScrollAnchorRejectsInvalidGeometryAndClampsPartialLastRow() throws {
        let grid = LocalLibraryWallScale.Grid(columns: 4, tileWidth: 150)
        XCTAssertNil(LocalLibraryWallScale.anchor(grid: grid, count: 0, height: 400, x: 50, y: 50))
        XCTAssertNil(LocalLibraryWallScale.anchor(grid: grid, count: 10, height: .nan, x: 50, y: 50))
        let last = try XCTUnwrap(LocalLibraryWallScale.anchor(grid: grid, count: 10, height: 800, x: 1e100, y: 1e100))
        XCTAssertEqual(last.item, 9)
        XCTAssertEqual(last.rowFraction, 1)
        XCTAssertNil(LocalLibraryWallScale.position(of: .init(item: 9, rowFraction: .nan), grid: grid, count: 10, height: 800))
    }
}
