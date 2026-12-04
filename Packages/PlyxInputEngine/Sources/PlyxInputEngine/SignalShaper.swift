import Foundation

/// Applies thresholded steady-aim smoothing, sensitivity, inversion, response curve,
/// and circular/axial anti-deadzone compensation.
public struct SignalShaper: Sendable {
    private var smoothedGyro: Vec2 = .zero

    public init() {}

    public mutating func reset() {
        smoothedGyro = .zero
    }

    public mutating func smooth(
        rawGyro2D: Vec2,
        gyroActive: Bool,
        config: SignalShapingConfig
    ) -> Vec2 {
        guard gyroActive else {
            smoothedGyro = .zero
            return .zero
        }

        let threshold = config.steadyAimThreshold
        let smoothing = min(max(config.steadyAimSmoothing, 0.0), 0.99)

        if smoothing > 0 && threshold > 0 {
            let speed = rawGyro2D.magnitude
            if speed < threshold {
                let blend = min(max(speed / threshold, 0.0), 1.0)
                let prevWeight = smoothing * (1.0 - blend)
                let currWeight = 1.0 - prevWeight
                smoothedGyro = Vec2(
                    x: smoothedGyro.x * prevWeight + rawGyro2D.x * currWeight,
                    y: smoothedGyro.y * prevWeight + rawGyro2D.y * currWeight
                )
            } else {
                smoothedGyro = rawGyro2D
            }
        } else {
            smoothedGyro = rawGyro2D
        }

        return smoothedGyro
    }

    public func shapeForStick(
        smoothedGyro: Vec2,
        config: SignalShapingConfig
    ) -> Vec2 {
        let dirX: Float = config.invertX ? -1.0 : 1.0
        let dirY: Float = config.invertY ? -1.0 : 1.0

        let scaled = Vec2(
            x: smoothedGyro.x * config.sensitivityX * dirX,
            y: smoothedGyro.y * config.sensitivityY * dirY
        )

        let exponent = max(config.responseCurveExponent, 0.01)
        let anti = min(max(config.antiDeadzone, 0.0), 0.95)
        let outer = min(max(config.outerDeadzone, anti), 1.0)
        let range = outer - anti

        switch config.antiDeadzoneShape {
        case .circular:
            let mag = scaled.magnitude
            guard mag > 1e-5 else { return .zero }

            let clampedMag = min(mag, 1.0)
            let curved = powf(clampedMag, exponent)
            let compensated = anti + curved * range
            let scale = compensated / mag
            return Vec2(x: scaled.x * scale, y: scaled.y * scale)

        case .axial:
            return Vec2(
                x: shapeAxis(scaled.x, exponent: exponent, anti: anti, range: range),
                y: shapeAxis(scaled.y, exponent: exponent, anti: anti, range: range)
            )
        }
    }

    private func shapeAxis(
        _ value: Float,
        exponent: Float,
        anti: Float,
        range: Float
    ) -> Float {
        let absVal = abs(value)
        guard absVal > 1e-5 else { return 0.0 }

        let sign: Float = value >= 0 ? 1.0 : -1.0
        let clamped = min(absVal, 1.0)
        let curved = powf(clamped, exponent)
        return sign * (anti + curved * range)
    }
}
