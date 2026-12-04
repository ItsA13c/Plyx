import Foundation

/// Translates angular velocity (rad/s) into integer-stepped relative mouse deltas
/// while accumulating sub-pixel remainders across frames.
public struct MouseDeltaTranslator: Sendable {
    private var remainder: Vec2 = .zero

    public init() {}

    public mutating func reset() {
        remainder = .zero
    }

    public mutating func translate(
        smoothedGyro: Vec2,
        deltaTime: Float,
        gyroActive: Bool,
        shaping: SignalShapingConfig
    ) -> Vec2 {
        guard gyroActive, deltaTime > 0 else {
            remainder = .zero
            return .zero
        }

        let dirX: Float = shaping.invertX ? -1.0 : 1.0
        let dirY: Float = shaping.invertY ? -1.0 : 1.0
        let scale = deltaTime * shaping.mousePixelsPerRadian

        let rawDeltaX = smoothedGyro.x * scale * shaping.sensitivityX * dirX
        let rawDeltaY = smoothedGyro.y * scale * shaping.sensitivityY * dirY

        let totalX = remainder.x + rawDeltaX
        let totalY = remainder.y + rawDeltaY

        let pixelX = truncf(totalX)
        let pixelY = truncf(totalY)

        remainder = Vec2(x: totalX - pixelX, y: totalY - pixelY)
        return Vec2(x: pixelX, y: pixelY)
    }
}
