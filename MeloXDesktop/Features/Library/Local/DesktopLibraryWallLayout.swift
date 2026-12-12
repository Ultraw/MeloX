import SwiftUI

/// Geometry changes stay inside the wall; covers receive the final shared width.
struct DesktopLibraryWallLayout<Content: View>: View {
    @AppStorage("localLibrary.v2.wallSize") private var savedSize = 2
    @State private var containerWidth: CGFloat = 800
    let isEnabled: Bool
    let itemCount: Int
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        let grid = LocalLibraryWallScale.grid(containerWidth: Double(containerWidth), level: savedSize)
        let width = CGFloat(grid.tileWidth)
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 24), count: grid.columns),
                  alignment: .leading, spacing: 25) {
            content(width)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 34).padding(.vertical, 24)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(width - containerWidth) > 0.5 { containerWidth = width }
        }
        .modifier(DesktopLibraryWallZoom(level: $savedSize, isEnabled: isEnabled, grid: grid, itemCount: itemCount))
    }
}
