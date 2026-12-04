import Foundation

/// Tracks stillness windows to estimate and remove gyroscope zero-rate bias drift.
public struct AutoCalibrator: Sendable {
    public private(set) var estimatedBias: Vec3 = .zero
    private var consecutiveStillFrames: Int = 0

    private let stillnessThresholdRadPerSec: Float
    private let requiredStillFrames: Int
    private let smoothingAlpha: Float

    public init(
        stillnessThresholdRadPerSec: Float = 0.04,
        requiredStillFrames: Int = 10,
        smoothingAlpha: Float = 0.05
    ) {
        self.stillnessThresholdRadPerSec = stillnessThresholdRadPerSec
        self.requiredStillFrames = requiredStillFrames
        self.smoothingAlpha = smoothingAlpha
    }

    public mutating func reset() {
        estimatedBias = .zero
        consecutiveStillFrames = 0
    }

    public mutating func recalibrateNow(using sample: IMUSample) {
        estimatedBias = sample.rotationRate
        consecutiveStillFrames = 0
    }

    public mutating func process(sample: IMUSample, autoCalibrationEnabled: Bool) -> Vec3 {
        let rate = sample.rotationRate
        let speedSq = rate.x * rate.x + rate.y * rate.y + rate.z * rate.z
        let thresholdSq = stillnessThresholdRadPerSec * stillnessThresholdRadPerSec

        if autoCalibrationEnabled && speedSq < thresholdSq {
            consecutiveStillFrames += 1
            if consecutiveStillFrames >= requiredStillFrames {
                let oneMinusAlpha = 1.0 - smoothingAlpha
                estimatedBias = Vec3(
                    x: estimatedBias.x * oneMinusAlpha + rate.x * smoothingAlpha,
                    y: estimatedBias.y * oneMinusAlpha + rate.y * smoothingAlpha,
                    z: estimatedBias.z * oneMinusAlpha + rate.z * smoothingAlpha
                )
            }
        } else {
            consecutiveStillFrames = 0
        }

        return Vec3(
            x: rate.x - estimatedBias.x,
            y: rate.y - estimatedBias.y,
            z: rate.z - estimatedBias.z
        )
    }
}
