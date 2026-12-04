import XCTest
@testable import PlyxInputEngine

final class UnifiedInputEngineTests: XCTestCase {

    // MARK: - Orientation & Coordinate Space Tests

    func testLandscapeLeftAndRightProduceConsistentYawAndPitch() {
        var config = InputEngineConfig()
        config.outputMode = .rightStick
        config.coordinateSpace = .localYaw
        config.gyroEnabled = true
        config.autoCalibrationEnabled = false

        let engine = UnifiedInputEngine(config: config)

        // Turning phone RIGHT:
        // - In landscapeLeft (+X points Up, +Y points Left): turning right is -X rotationRate
        // - In landscapeRight (+X points Down, +Y points Right): turning right is +X rotationRate
        let yawRightLeft = IMUSample(
            rotationRate: Vec3(x: -0.5, y: 0, z: 0),
            gravity: Vec3(x: -1, y: 0, z: 0),
            orientation: .landscapeLeft
        )
        let yawRightRight = IMUSample(
            rotationRate: Vec3(x: 0.5, y: 0, z: 0),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )

        let stateLeftYaw = engine.process(controller: .neutral, imu: yawRightLeft)
        let stateRightYaw = engine.process(controller: .neutral, imu: yawRightRight)

        XCTAssertEqual(stateLeftYaw.rawGyro2D.x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(stateLeftYaw.rawGyro2D.y, 0.0, accuracy: 1e-5)
        XCTAssertEqual(stateRightYaw.rawGyro2D.x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(stateRightYaw.rawGyro2D.y, 0.0, accuracy: 1e-5)

        // Pitching phone UP:
        // - In landscapeLeft (+Y points Left): pitching up is -Y rotationRate
        // - In landscapeRight (+Y points Right): pitching up is +Y rotationRate
        let pitchUpLeft = IMUSample(
            rotationRate: Vec3(x: 0, y: -0.4, z: 0),
            gravity: Vec3(x: -1, y: 0, z: 0),
            orientation: .landscapeLeft
        )
        let pitchUpRight = IMUSample(
            rotationRate: Vec3(x: 0, y: 0.4, z: 0),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )

        let stateLeftPitch = engine.process(controller: .neutral, imu: pitchUpLeft)
        let stateRightPitch = engine.process(controller: .neutral, imu: pitchUpRight)

        XCTAssertEqual(stateLeftPitch.rawGyro2D.x, 0.0, accuracy: 1e-5)
        XCTAssertEqual(stateLeftPitch.rawGyro2D.y, 0.4, accuracy: 1e-5)
        XCTAssertEqual(stateRightPitch.rawGyro2D.x, 0.0, accuracy: 1e-5)
        XCTAssertEqual(stateRightPitch.rawGyro2D.y, 0.4, accuracy: 1e-5)
    }

    func testPlayerSpaceWorldYawIsGravityCompensatedAndIgnoresRoll() {
        var config = InputEngineConfig()
        config.coordinateSpace = .playerSpace
        config.gyroEnabled = true
        config.autoCalibrationEnabled = false

        let engine = UnifiedInputEngine(config: config)

        // Phone tilted 45 degrees backward in lap (landscapeRight):
        // gravity points along (+0.7071, 0, -0.7071).
        let invSqrt2 = Float(1.0 / sqrt(2.0))
        let tiltedGravity = Vec3(x: invSqrt2, y: 0, z: -invSqrt2)

        // Pure world-up yaw (turning right around gravity axis at 1.0 rad/s)
        let worldTurnSample = IMUSample(
            rotationRate: Vec3(x: invSqrt2, y: 0, z: -invSqrt2),
            gravity: tiltedGravity,
            orientation: .landscapeRight
        )
        let worldTurnState = engine.process(controller: .neutral, imu: worldTurnSample)
        XCTAssertEqual(worldTurnState.rawGyro2D.x, 1.0, accuracy: 1e-4)
        XCTAssertEqual(worldTurnState.rawGyro2D.y, 0.0, accuracy: 1e-5)

        // Pure steering-wheel roll while upright should produce zero yaw in Player Space
        let uprightRollSample = IMUSample(
            rotationRate: Vec3(x: 0, y: 0, z: -1.2),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )
        let rollState = engine.process(controller: .neutral, imu: uprightRollSample)
        XCTAssertEqual(rollState.rawGyro2D.x, 0.0, accuracy: 1e-5)
    }

    func testLocalYawVsLocalRollCoordinateSpaces() {
        var config = InputEngineConfig()
        config.gyroEnabled = true
        config.autoCalibrationEnabled = false

        // Test localYaw ignores Z roll and reads device yaw
        config.coordinateSpace = .localYaw
        let yawEngine = UnifiedInputEngine(config: config)
        let rollInput = IMUSample(
            rotationRate: Vec3(x: 0.3, y: 0.2, z: -0.9),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )
        let yawState = yawEngine.process(controller: .neutral, imu: rollInput)
        XCTAssertEqual(yawState.rawGyro2D.x, 0.3, accuracy: 1e-5)
        XCTAssertEqual(yawState.rawGyro2D.y, 0.2, accuracy: 1e-5)

        // Test localRoll maps clockwise roll (-Z) to +X and ignores device yaw
        config.coordinateSpace = .localRoll
        let rollEngine = UnifiedInputEngine(config: config)
        let rollState = rollEngine.process(controller: .neutral, imu: rollInput)
        XCTAssertEqual(rollState.rawGyro2D.x, 0.9, accuracy: 1e-5)
        XCTAssertEqual(rollState.rawGyro2D.y, 0.2, accuracy: 1e-5)
    }

    // MARK: - Two-Stage Trigger Processor & Haptic Detents

    func testTwoStageTriggerSuppressionHysteresisAndDetents() {
        var config = InputEngineConfig()
        config.gyroEnabled = true
        config.twoStageTrigger = TwoStageTriggerConfig(
            enabled: true,
            trigger: .left,
            softPullThreshold: 0.15,
            fullPullThreshold: 0.85,
            hysteresis: 0.03,
            suppressTriggerInSoftZone: true,
            hapticsEnabled: true
        )
        let engine = UnifiedInputEngine(config: config)

        // 1. Idle
        let s1 = engine.process(controller: RawControllerSnapshot(leftTrigger: 0.10), imu: .still)
        XCTAssertEqual(s1.triggerStage, .idle)
        XCTAssertEqual(s1.leftTrigger, 0.0, accuracy: 1e-5)
        XCTAssertFalse(s1.gyroActive)
        XCTAssertNil(s1.detentEvent)

        // 2. Cross soft-pull threshold -> enters .softPull, emits detent, suppresses LT to 0.0
        let s2 = engine.process(controller: RawControllerSnapshot(leftTrigger: 0.20), imu: .still)
        XCTAssertEqual(s2.triggerStage, .softPull)
        XCTAssertEqual(s2.leftTrigger, 0.0, accuracy: 1e-5)
        XCTAssertTrue(s2.gyroActive)
        XCTAssertEqual(s2.detentEvent, .softPullEntered)

        // 3. Jitter slightly below 0.15 (0.13 >= 0.15 - 0.03 = 0.12) stays in .softPull, no detent
        let s3 = engine.process(controller: RawControllerSnapshot(leftTrigger: 0.13), imu: .still)
        XCTAssertEqual(s3.triggerStage, .softPull)
        XCTAssertEqual(s3.leftTrigger, 0.0, accuracy: 1e-5)
        XCTAssertTrue(s3.gyroActive)
        XCTAssertNil(s3.detentEvent)

        // 4. Cross full-pull threshold -> enters .fullPull, emits detent, LT jumps to 1.0
        let s4 = engine.process(controller: RawControllerSnapshot(leftTrigger: 0.86), imu: .still)
        XCTAssertEqual(s4.triggerStage, .fullPull)
        XCTAssertEqual(s4.leftTrigger, 1.0, accuracy: 1e-5)
        XCTAssertTrue(s4.gyroActive)
        XCTAssertEqual(s4.detentEvent, .fullPullEntered)

        // 5. Jitter slightly below 0.85 (0.83 >= 0.85 - 0.03 = 0.82) stays in .fullPull, no detent
        let s5 = engine.process(controller: RawControllerSnapshot(leftTrigger: 0.83), imu: .still)
        XCTAssertEqual(s5.triggerStage, .fullPull)
        XCTAssertEqual(s5.leftTrigger, 1.0, accuracy: 1e-5)
        XCTAssertNil(s5.detentEvent)

        // 6. Release below 0.82 into soft-pull zone -> returns to .softPull, LT suppressed again
        let s6 = engine.process(controller: RawControllerSnapshot(leftTrigger: 0.50), imu: .still)
        XCTAssertEqual(s6.triggerStage, .softPull)
        XCTAssertEqual(s6.leftTrigger, 0.0, accuracy: 1e-5)
        XCTAssertEqual(s6.detentEvent, .softPullEntered)

        // 7. Release below 0.12 -> returns to .idle, emits .releasedToIdle
        let s7 = engine.process(controller: RawControllerSnapshot(leftTrigger: 0.10), imu: .still)
        XCTAssertEqual(s7.triggerStage, .idle)
        XCTAssertEqual(s7.leftTrigger, 0.0, accuracy: 1e-5)
        XCTAssertFalse(s7.gyroActive)
        XCTAssertEqual(s7.detentEvent, .releasedToIdle)
    }

    func testTwoStageTriggerPassThroughAndDisabledHaptics() {
        var config = InputEngineConfig()
        config.gyroEnabled = true
        config.twoStageTrigger = TwoStageTriggerConfig(
            enabled: true,
            trigger: .right,
            softPullThreshold: 0.20,
            fullPullThreshold: 0.80,
            suppressTriggerInSoftZone: false,
            hapticsEnabled: false
        )
        let engine = UnifiedInputEngine(config: config)

        let state = engine.process(
            controller: RawControllerSnapshot(leftTrigger: 0.3, rightTrigger: 0.45),
            imu: .still
        )
        XCTAssertEqual(state.triggerStage, .softPull)
        XCTAssertTrue(state.gyroActive)
        XCTAssertEqual(state.rightTrigger, 0.45, accuracy: 1e-5)
        XCTAssertEqual(state.leftTrigger, 0.3, accuracy: 1e-5)
        XCTAssertNil(state.detentEvent)
    }

    // MARK: - Activation Gate Modes

    func testAllFourActivationModes() {
        let movingIMU = IMUSample(
            rotationRate: Vec3(x: 0.5, y: 0, z: 0),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )

        // 1. soft-pull gyro without suppression
        var softConfig = InputEngineConfig()
        softConfig.gyroEnabled = true
        softConfig.twoStageTrigger = TwoStageTriggerConfig(enabled: true, trigger: .left, softPullThreshold: 0.25, suppressTriggerInSoftZone: false)
        let softEngine = UnifiedInputEngine(config: softConfig)
        XCTAssertFalse(softEngine.process(controller: RawControllerSnapshot(leftTrigger: 0.24), imu: movingIMU).gyroActive)
        XCTAssertTrue(softEngine.process(controller: RawControllerSnapshot(leftTrigger: 0.25), imu: movingIMU).gyroActive)

        // 2. holdButton
        var holdConfig = InputEngineConfig()
        holdConfig.gyroEnabled = true
        holdConfig.bindings.set(.gyroHold, for: .rightShoulder)
        let holdEngine = UnifiedInputEngine(config: holdConfig)
        XCTAssertFalse(holdEngine.process(controller: .neutral, imu: movingIMU).gyroActive)
        XCTAssertTrue(holdEngine.process(controller: RawControllerSnapshot(pressedButtons: [.rightShoulder]), imu: movingIMU).gyroActive)
        XCTAssertFalse(holdEngine.process(controller: .neutral, imu: movingIMU).gyroActive)

        // 3. toggleButton (rising edge only)
        var toggleConfig = InputEngineConfig()
        toggleConfig.gyroEnabled = true
        toggleConfig.bindings.set(.gyroToggle, for: .leftThumbstickButton)
        let toggleEngine = UnifiedInputEngine(config: toggleConfig)
        XCTAssertFalse(toggleEngine.process(controller: .neutral, imu: movingIMU).gyroActive)
        // Press & hold for 2 frames -> turns ON once, stays ON
        XCTAssertTrue(toggleEngine.process(controller: RawControllerSnapshot(pressedButtons: [.leftThumbstickButton]), imu: movingIMU).gyroActive)
        XCTAssertTrue(toggleEngine.process(controller: RawControllerSnapshot(pressedButtons: [.leftThumbstickButton]), imu: movingIMU).gyroActive)
        // Release -> stays ON
        XCTAssertTrue(toggleEngine.process(controller: .neutral, imu: movingIMU).gyroActive)
        // Press again -> turns OFF
        XCTAssertFalse(toggleEngine.process(controller: RawControllerSnapshot(pressedButtons: [.leftThumbstickButton]), imu: movingIMU).gyroActive)
        // Toggle back ON, then resetState() turns it OFF
        _ = toggleEngine.process(controller: .neutral, imu: movingIMU)
        XCTAssertTrue(toggleEngine.process(controller: RawControllerSnapshot(pressedButtons: [.leftThumbstickButton]), imu: movingIMU).gyroActive)
        toggleEngine.resetState()
        XCTAssertFalse(toggleEngine.process(controller: .neutral, imu: movingIMU).gyroActive)

        // 4. alwaysOnWithRatchet
        var ratchetConfig = InputEngineConfig()
        ratchetConfig.gyroEnabled = true
        ratchetConfig.bindings.set(.gyroOffWhileHeld, for: .leftShoulder)
        let ratchetEngine = UnifiedInputEngine(config: ratchetConfig)
        XCTAssertTrue(ratchetEngine.process(controller: .neutral, imu: movingIMU).gyroActive)
        XCTAssertFalse(ratchetEngine.process(controller: RawControllerSnapshot(pressedButtons: [.leftShoulder]), imu: movingIMU).gyroActive)
    }

    // MARK: - Anti-Deadzone, Steady-Aim & Right Stick Mixer

    func testCircularAndAxialAntiDeadzone() {
        var circularConfig = InputEngineConfig()
        circularConfig.gyroEnabled = true
        circularConfig.autoCalibrationEnabled = false
        circularConfig.shaping = SignalShapingConfig(
            sensitivityX: 1.0,
            sensitivityY: 1.0,
            antiDeadzone: 0.20,
            antiDeadzoneShape: .circular,
            outerDeadzone: 0.95,
            responseCurveExponent: 1.0,
            steadyAimThreshold: 0.0,
            steadyAimSmoothing: 0.0
        )

        let circularEngine = UnifiedInputEngine(config: circularConfig)
        let diagonalIMU = IMUSample(
            rotationRate: Vec3(x: 0.1, y: 0.1, z: 0),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )
        let circularState = circularEngine.process(controller: .neutral, imu: diagonalIMU)

        // Angle preserved (45 deg -> x == y) and magnitude >= 0.20
        XCTAssertEqual(circularState.shapedGyroStickDelta.x, circularState.shapedGyroStickDelta.y, accuracy: 1e-5)
        XCTAssertGreaterThanOrEqual(circularState.shapedGyroStickDelta.magnitude, 0.20)
        XCTAssertLessThanOrEqual(circularState.shapedGyroStickDelta.magnitude, 0.95)

        // Axial shape: boosts non-zero axes independently while leaving zero axis at 0
        var axialConfig = circularConfig
        axialConfig.shaping.antiDeadzoneShape = .axial
        let axialEngine = UnifiedInputEngine(config: axialConfig)
        let xOnlyIMU = IMUSample(
            rotationRate: Vec3(x: 0.05, y: 0, z: 0),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )
        let xOnlyState = axialEngine.process(controller: .neutral, imu: xOnlyIMU)
        XCTAssertGreaterThanOrEqual(xOnlyState.shapedGyroStickDelta.x, 0.20)
        XCTAssertEqual(xOnlyState.shapedGyroStickDelta.y, 0.0, accuracy: 1e-5)

        let diagAxialState = axialEngine.process(controller: .neutral, imu: diagonalIMU)
        XCTAssertGreaterThanOrEqual(diagAxialState.shapedGyroStickDelta.x, 0.20)
        XCTAssertGreaterThanOrEqual(diagAxialState.shapedGyroStickDelta.y, 0.20)
    }

    func testAdditiveRightStickDeadzoneAndClamping() {
        var config = InputEngineConfig()
        config.gyroEnabled = true
        config.autoCalibrationEnabled = false
        config.shaping = SignalShapingConfig(
            sensitivityX: 1.0,
            sensitivityY: 1.0,
            antiDeadzone: 0.10,
            antiDeadzoneShape: .circular,
            outerDeadzone: 0.98,
            steadyAimThreshold: 0.0,
            steadyAimSmoothing: 0.0,
            stickDeadzone: 0.10
        )

        let engine = UnifiedInputEngine(config: config)

        // Small physical stick inside deadzone contributes 0
        let tinyStick = RawControllerSnapshot(rightStick: Vec2(x: 0.05, y: 0.05))
        let stillState = engine.process(controller: tinyStick, imu: .still)
        XCTAssertEqual(stillState.rightStick, .zero)

        // Large physical stick + large gyro delta clamps radially to magnitude 1.0
        let heavyStick = RawControllerSnapshot(rightStick: Vec2(x: 0.9, y: 0.8))
        let fastGyro = IMUSample(
            rotationRate: Vec3(x: 1.5, y: 1.5, z: 0),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )
        let clampedState = engine.process(controller: heavyStick, imu: fastGyro)
        XCTAssertEqual(clampedState.rightStick.magnitude, 1.0, accuracy: 1e-4)
        XCTAssertLessThanOrEqual(abs(clampedState.rightStick.x), 1.0)
        XCTAssertLessThanOrEqual(abs(clampedState.rightStick.y), 1.0)
    }

    func testSteadyAimSmoothingReducesTremorWithoutLaggingFastFlicks() {
        var config = InputEngineConfig()
        config.gyroEnabled = true
        config.autoCalibrationEnabled = false
        config.shaping = SignalShapingConfig(
            sensitivityX: 1.0,
            sensitivityY: 1.0,
            antiDeadzone: 0.0,
            outerDeadzone: 1.0,
            steadyAimThreshold: 0.20,
            steadyAimSmoothing: 0.80
        )
        let engine = UnifiedInputEngine(config: config)

        // Micro-tremor step below steadyAimThreshold (0.05 < 0.20) is smoothed down
        let microIMU = IMUSample(
            rotationRate: Vec3(x: 0.05, y: 0, z: 0),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )
        let microState = engine.process(controller: .neutral, imu: microIMU)
        XCTAssertLessThan(microState.shapedGyroStickDelta.x, 0.05)

        // Fast flick above steadyAimThreshold (0.60 >= 0.20) has zero smoothing lag
        let flickIMU = IMUSample(
            rotationRate: Vec3(x: 0.60, y: 0, z: 0),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )
        let flickState = engine.process(controller: .neutral, imu: flickIMU)
        XCTAssertEqual(flickState.shapedGyroStickDelta.x, 0.60, accuracy: 1e-5)
    }

    // MARK: - Calibration

    func testAutoCalibrationAndManualRecalibrate() {
        var config = InputEngineConfig()
        config.gyroEnabled = true
        config.autoCalibrationEnabled = true

        let engine = UnifiedInputEngine(config: config)
        let biasRate = Vec3(x: 0.02, y: -0.015, z: 0.01) // magnitude ~0.0269 < 0.04
        let driftingSample = IMUSample(
            rotationRate: biasRate,
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )

        var lastState: ProcessedInputState = .neutral
        for _ in 0..<120 {
            lastState = engine.process(controller: .neutral, imu: driftingSample)
        }

        XCTAssertEqual(lastState.estimatedBias.x, biasRate.x, accuracy: 0.002)
        XCTAssertEqual(lastState.estimatedBias.y, biasRate.y, accuracy: 0.002)
        XCTAssertLessThan(abs(lastState.rawGyro2D.x), 0.002)
        XCTAssertLessThan(abs(lastState.rawGyro2D.y), 0.002)

        // Manual recalibration with larger bias immediately zeroes out sample
        engine.resetCalibration()
        XCTAssertEqual(engine.process(controller: .neutral, imu: driftingSample).estimatedBias, .zero)

        let largeBias = IMUSample(
            rotationRate: Vec3(x: 0.15, y: -0.08, z: 0.05),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight
        )
        engine.recalibrateNow(using: largeBias)
        let recalibratedState = engine.process(controller: .neutral, imu: largeBias)
        XCTAssertEqual(recalibratedState.rawGyro2D.x, 0.0, accuracy: 1e-5)
        XCTAssertEqual(recalibratedState.rawGyro2D.y, 0.0, accuracy: 1e-5)
    }

    // MARK: - Mouse Delta & DS4 Motion Translators

    func testMouseSubPixelAccumulation() {
        var config = InputEngineConfig()
        config.outputMode = .relativeMouse
        config.gyroEnabled = true
        config.autoCalibrationEnabled = false
        config.shaping = SignalShapingConfig(
            sensitivityX: 1.0,
            sensitivityY: 1.0,
            steadyAimThreshold: 0.0,
            steadyAimSmoothing: 0.0,
            mousePixelsPerRadian: 100.0
        )

        let engine = UnifiedInputEngine(config: config)
        // 0.45 rad/s * 0.01s * 100 px/rad * 1.0 = 0.45 px/frame
        let slowSample = IMUSample(
            rotationRate: Vec3(x: 0.45, y: 0.0, z: 0),
            gravity: Vec3(x: 1, y: 0, z: 0),
            orientation: .landscapeRight,
            deltaTime: 0.01
        )

        let f1 = engine.process(controller: .neutral, imu: slowSample) // accum 0.45 -> 0
        let f2 = engine.process(controller: .neutral, imu: slowSample) // accum 0.90 -> 0
        let f3 = engine.process(controller: .neutral, imu: slowSample) // accum 1.35 -> 1 (rem 0.35)
        let f4 = engine.process(controller: .neutral, imu: slowSample) // accum 0.80 -> 0
        let f5 = engine.process(controller: .neutral, imu: slowSample) // accum 1.25 -> 1 (rem 0.25)

        XCTAssertEqual(f1.mouseDelta.x, 0)
        XCTAssertEqual(f2.mouseDelta.x, 0)
        XCTAssertEqual(f3.mouseDelta.x, 1)
        XCTAssertEqual(f4.mouseDelta.x, 0)
        XCTAssertEqual(f5.mouseDelta.x, 1)
    }

    func testDS4MotionPacketUnits() {
        var config = InputEngineConfig()
        config.outputMode = .nativeDS4Motion
        config.gyroEnabled = true
        config.autoCalibrationEnabled = false

        let engine = UnifiedInputEngine(config: config)
        // pi rad/s yaw right -> 180 deg/s; 1G userAccel along right (+Y in landscapeRight) -> 9.80665 m/s^2
        let sample = IMUSample(
            rotationRate: Vec3(x: Float.pi, y: 0, z: 0),
            gravity: Vec3(x: 1, y: 0, z: 0),
            userAcceleration: Vec3(x: 0, y: 1.0, z: 0),
            orientation: .landscapeRight
        )

        let state = engine.process(controller: .neutral, imu: sample)
        XCTAssertEqual(state.ds4Motion.gyroDegPerSec.y, 180.0, accuracy: 0.01)
        XCTAssertEqual(state.ds4Motion.accelMetersPerSecSq.x, 9.80665, accuracy: 0.001)
    }
}
