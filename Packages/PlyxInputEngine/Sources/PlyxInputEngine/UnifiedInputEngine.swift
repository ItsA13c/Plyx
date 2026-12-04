import Foundation

/// Pure-Swift unified controller + gyroscope processing pipeline.
public final class UnifiedInputEngine {
    public var config: InputEngineConfig

    private var calibrator = AutoCalibrator()
    private var triggerProcessor = TwoStageTriggerProcessor()
    private var activationGate = GyroActivationGate()
    private var signalShaper = SignalShaper()
    private var mouseTranslator = MouseDeltaTranslator()

    public init(config: InputEngineConfig = InputEngineConfig()) {
        self.config = config
    }

    public func resetCalibration() {
        calibrator.reset()
    }

    public func recalibrateNow(using sample: IMUSample) {
        calibrator.recalibrateNow(using: sample)
    }

    /// Two-stage trigger processing only runs when soft-pull gyro is live; otherwise triggers pass through.
    private var effectiveTwoStageConfig: TwoStageTriggerConfig {
        var trigger = config.twoStageTrigger
        trigger.enabled = config.isSoftPullGyroActive
        return trigger
    }

    public func resetState() {
        triggerProcessor.reset()
        activationGate.reset()
        signalShaper.reset()
        mouseTranslator.reset()
    }

    public func process(controller physical: RawControllerSnapshot, imu: IMUSample) -> ProcessedInputState {
        var controller = physical
        let mappedSticks = config.sticks.apply(left: physical.leftStick, right: physical.rightStick)
        controller.leftStick = mappedSticks.left
        controller.rightStick = mappedSticks.right

        let calibratedRate = calibrator.process(
            sample: imu,
            autoCalibrationEnabled: config.autoCalibrationEnabled
        )

        let rawGyro2D = CoordinateSpaceMapper.map(
            calibratedRate: calibratedRate,
            gravity: imu.gravity,
            orientation: imu.orientation,
            space: config.coordinateSpace
        )

        let triggerResult = triggerProcessor.process(
            leftTriggerRaw: controller.leftTrigger,
            rightTriggerRaw: controller.rightTrigger,
            config: effectiveTwoStageConfig
        )

        let gyroActive = activationGate.evaluate(
            controller: controller,
            triggerStage: triggerResult.stage,
            config: config
        )

        let remapped = ButtonRemapper.apply(
            bindings: config.bindings,
            raw: controller,
            leftTrigger: triggerResult.leftTrigger,
            rightTrigger: triggerResult.rightTrigger
        )

        let smoothedGyro = signalShaper.smooth(
            rawGyro2D: rawGyro2D,
            gyroActive: gyroActive,
            config: config.shaping
        )

        let shapedGyroStickDelta: Vec2
        let rightStick: Vec2
        let mouseDelta: Vec2
        let ds4Motion: DS4MotionPacket

        switch config.outputMode {
        case .rightStick:
            shapedGyroStickDelta = gyroActive
                ? signalShaper.shapeForStick(smoothedGyro: smoothedGyro, config: config.shaping)
                : .zero
            rightStick = RightStickMixer.mix(
                physicalRightStick: controller.rightStick,
                gyroStickDelta: shapedGyroStickDelta,
                shaping: config.shaping
            )
            mouseTranslator.reset()
            mouseDelta = .zero
            ds4Motion = .zero

        case .relativeMouse:
            shapedGyroStickDelta = .zero
            rightStick = RightStickMixer.applyDeadzone(
                to: controller.rightStick,
                deadzone: config.shaping.stickDeadzone
            )
            mouseDelta = mouseTranslator.translate(
                smoothedGyro: smoothedGyro,
                deltaTime: imu.deltaTime,
                gyroActive: gyroActive,
                shaping: config.shaping
            )
            ds4Motion = .zero

        case .nativeDS4Motion:
            shapedGyroStickDelta = .zero
            rightStick = RightStickMixer.applyDeadzone(
                to: controller.rightStick,
                deadzone: config.shaping.stickDeadzone
            )
            mouseTranslator.reset()
            mouseDelta = .zero
            ds4Motion = DS4MotionPacker.pack(
                calibratedRate: calibratedRate,
                userAccelerationG: imu.userAcceleration,
                orientation: imu.orientation,
                gyroActive: gyroActive
            )
        }

        return ProcessedInputState(
            leftStick: controller.leftStick,
            rightStick: rightStick,
            leftTrigger: remapped.leftTrigger,
            rightTrigger: remapped.rightTrigger,
            pressedButtons: remapped.buttons,
            gyroActive: gyroActive,
            triggerStage: triggerResult.stage,
            detentEvent: triggerResult.detentEvent,
            rawGyro2D: rawGyro2D,
            shapedGyroStickDelta: shapedGyroStickDelta,
            mouseDelta: mouseDelta,
            ds4Motion: ds4Motion,
            estimatedBias: calibrator.estimatedBias,
            timestamp: controller.timestamp
        )
    }
}
