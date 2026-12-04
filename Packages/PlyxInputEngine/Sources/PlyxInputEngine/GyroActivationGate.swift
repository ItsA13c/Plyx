import Foundation

/// Evaluates whether gyro output should be active for the current frame.
///
/// Rules, applied in order:
/// 1. Gyro disabled in the profile → always off.
/// 2. If nothing activates gyro (no hold/toggle binding, no soft-pull trigger) it is on by default.
///    Otherwise it is on while a hold binding is held, after a toggle press, or during a soft pull.
/// 3. Any "gyro off while held" binding that is held forces it off (ratchet).
public struct GyroActivationGate: Sendable {
    private var isToggleActive: Bool = false
    private var wasTogglePressed: Bool = false

    public init() {}

    public mutating func reset() {
        isToggleActive = false
        wasTogglePressed = false
    }

    public mutating func evaluate(
        controller: RawControllerSnapshot,
        triggerStage: TriggerStage,
        config: InputEngineConfig
    ) -> Bool {
        guard config.gyroEnabled else {
            reset()
            return false
        }

        let bindings = config.bindings
        let holdControls = bindings.controls(boundTo: .gyroHold)
        let toggleControls = bindings.controls(boundTo: .gyroToggle)
        let ratchetControls = bindings.controls(boundTo: .gyroOffWhileHeld)

        let togglePressed = toggleControls.contains { $0.isPressed(in: controller) }
        if togglePressed && !wasTogglePressed {
            isToggleActive.toggle()
        }
        wasTogglePressed = togglePressed
        if toggleControls.isEmpty { isToggleActive = false }

        let softPull = config.twoStageTrigger.enabled
        let hasActivator = !holdControls.isEmpty || !toggleControls.isEmpty || softPull

        var active: Bool
        if hasActivator {
            active = isToggleActive || holdControls.contains { $0.isPressed(in: controller) }
            if softPull && !active {
                if triggerStage != .idle {
                    active = true
                }
            }
        } else {
            active = true
        }

        if ratchetControls.contains(where: { $0.isPressed(in: controller) }) {
            active = false
        }
        return active
    }
}
