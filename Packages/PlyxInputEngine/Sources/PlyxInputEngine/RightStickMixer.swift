import Foundation

/// Applies physical thumbstick deadzone, mixes shaped gyro stick deltas with the
/// physical right stick, and clamps output cleanly to `[-1.0, 1.0]`.
public enum RightStickMixer {
    public static func applyDeadzone(to stick: Vec2, deadzone: Float) -> Vec2 {
        let dz = min(max(deadzone, 0.0), 0.95)
        let mag = stick.magnitude
        guard mag > dz else { return .zero }

        let normalized = min(1.0, (mag - dz) / max(1e-5, 1.0 - dz))
        let scale = normalized / mag
        return Vec2(x: stick.x * scale, y: stick.y * scale)
    }

    public static func mix(
        physicalRightStick: Vec2,
        gyroStickDelta: Vec2,
        shaping: SignalShapingConfig
    ) -> Vec2 {
        let physical = applyDeadzone(to: physicalRightStick, deadzone: shaping.stickDeadzone)
        let combined = Vec2(
            x: physical.x + gyroStickDelta.x,
            y: physical.y + gyroStickDelta.y
        )

        switch shaping.antiDeadzoneShape {
        case .circular:
            let mag = combined.magnitude
            if mag > 1.0 {
                return Vec2(x: combined.x / mag, y: combined.y / mag)
            }
            return Vec2(
                x: min(max(combined.x, -1.0), 1.0),
                y: min(max(combined.y, -1.0), 1.0)
            )

        case .axial:
            return Vec2(
                x: min(max(combined.x, -1.0), 1.0),
                y: min(max(combined.y, -1.0), 1.0)
            )
        }
    }
}
