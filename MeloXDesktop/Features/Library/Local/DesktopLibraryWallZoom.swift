import SwiftUI

/// Gesture updates go straight to a viewport-sized Core Animation layer. SwiftUI
/// only receives the final four-level change, never per-frame magnification.
struct DesktopLibraryWallZoom: ViewModifier {
    @Binding var level: Int
    let isEnabled: Bool
    let grid: LocalLibraryWallScale.Grid
    let itemCount: Int
    @State private var surface = DesktopLibraryWallZoomSurface.Controller()
    @GestureState private var isPinching = false

    func body(content: Content) -> some View {
        content
            .background {
                DesktopLibraryWallZoomSurface(controller: surface, level: $level,
                    isEnabled: isEnabled, grid: grid, itemCount: itemCount)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .simultaneousGesture(
                MagnifyGesture(minimumScaleDelta: 0.001)
                    .updating($isPinching) { _, active, _ in if !active { active = true } }
                    .onChanged { value in
                        guard isEnabled else { return }
                        surface.preview(magnification: Double(value.magnification), anchor: value.startAnchor, level: level)
                    }
                    .onEnded { value in
                        guard isEnabled else { return }
                        surface.end(magnification: Double(value.magnification))
                    }
            )
            .onChange(of: isPinching) { _, active in if !active { surface.cancelGestureIfNeeded() } }
            .onChange(of: isEnabled) { _, active in if !active { surface.cancel() } }
    }
}
