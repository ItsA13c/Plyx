import Foundation

/// Processes analog trigger values through configurable soft-pull and full-pull thresholds
/// with hysteresis, optional soft-zone suppression, and haptic detent events.
public struct TwoStageTriggerProcessor: Sendable {
    public private(set) var currentStage: TriggerStage = .idle

    public init() {}

    public mutating func reset() {
        currentStage = .idle
    }

    public mutating func process(
        leftTriggerRaw: Float,
        rightTriggerRaw: Float,
        config: TwoStageTriggerConfig
    ) -> (leftTrigger: Float, rightTrigger: Float, stage: TriggerStage, detentEvent: DetentHapticEvent?) {
        let clampedLeft = min(max(leftTriggerRaw, 0), 1)
        let clampedRight = min(max(rightTriggerRaw, 0), 1)

        guard config.enabled else {
            currentStage = .idle
            return (clampedLeft, clampedRight, .idle, nil)
        }

        let targetRaw = config.trigger == .left ? clampedLeft : clampedRight
        let soft = min(max(config.softPullThreshold, 0), 1)
        let full = min(max(config.fullPullThreshold, soft), 1)
        let hysteresis = max(config.hysteresis, 0)

        let softReleaseThreshold = max(0, soft - hysteresis)
        let fullReleaseThreshold = max(softReleaseThreshold, full - hysteresis)

        let previousStage = currentStage
        let nextStage: TriggerStage

        switch previousStage {
        case .idle:
            if targetRaw >= full {
                nextStage = .fullPull
            } else if targetRaw >= soft {
                nextStage = .softPull
            } else {
                nextStage = .idle
            }

        case .softPull:
            if targetRaw >= full {
                nextStage = .fullPull
            } else if targetRaw < softReleaseThreshold {
                nextStage = .idle
            } else {
                nextStage = .softPull
            }

        case .fullPull:
            if targetRaw < softReleaseThreshold {
                nextStage = .idle
            } else if targetRaw < fullReleaseThreshold {
                nextStage = .softPull
            } else {
                nextStage = .fullPull
            }
        }

        currentStage = nextStage

        let detentEvent: DetentHapticEvent?
        if config.hapticsEnabled && nextStage != previousStage {
            switch nextStage {
            case .idle:
                detentEvent = .releasedToIdle
            case .softPull:
                detentEvent = .softPullEntered
            case .fullPull:
                detentEvent = .fullPullEntered
            }
        } else {
            detentEvent = nil
        }

        let forwardedTarget: Float
        if config.suppressTriggerInSoftZone {
            switch nextStage {
            case .idle, .softPull:
                forwardedTarget = 0.0
            case .fullPull:
                forwardedTarget = 1.0
            }
        } else {
            forwardedTarget = targetRaw
        }

        let outLeft = config.trigger == .left ? forwardedTarget : clampedLeft
        let outRight = config.trigger == .right ? forwardedTarget : clampedRight

        return (outLeft, outRight, nextStage, detentEvent)
    }
}
