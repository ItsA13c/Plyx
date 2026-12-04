import CoreGraphics
import PlyxInputEngine

/// Orientation-aware landscape margins that give the Dynamic Island side extra breathing room
/// while keeping the opposite clean bezel snug and balanced.
struct LandscapeMargins {
    let leading: CGFloat
    let trailing: CGFloat
    let bottom: CGFloat

    static func forOrientation(_ orientation: DeviceOrientationMode) -> LandscapeMargins {
        // In iOS:
        // - .landscapeRight places the Dynamic Island on the LEFT (leading) edge.
        // - .landscapeLeft places the Dynamic Island on the RIGHT (trailing) edge.
        switch orientation {
        case .landscapeRight:
            return LandscapeMargins(leading: 72, trailing: 54, bottom: 12)
        case .landscapeLeft:
            return LandscapeMargins(leading: 54, trailing: 72, bottom: 12)
        }
    }
}
