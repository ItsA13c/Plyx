import Foundation

/// Transforms CoreMotion device-frame vectors into a consistent screen-aligned
/// right-handed basis `(right, up, out)` regardless of landscape orientation.
public enum OrientationResolver {
    /// Resolves a CoreMotion device-frame vector into `(x: right, y: up, z: outTowardUser)`.
    public static func resolve(_ vector: Vec3, orientation: DeviceOrientationMode) -> Vec3 {
        switch orientation {
        case .landscapeLeft:
            // USB-C on right, Dynamic Island on left:
            // CoreMotion +X points Up, +Y points Left, +Z points Out.
            return Vec3(x: -vector.y, y: vector.x, z: vector.z)
        case .landscapeRight:
            // USB-C on left, Dynamic Island on right:
            // CoreMotion +X points Down, +Y points Right, +Z points Out.
            return Vec3(x: vector.y, y: -vector.x, z: vector.z)
        }
    }
}
