import XCTest
@testable import PlyxInputEngine

final class BindingsTests: XCTestCase {
    private let movingIMU = IMUSample(rotationRate: Vec3(x: 0, y: 0, z: 2), gravity: Vec3(x: 0, y: 0, z: -1))

    func testStandardConfigIsPlainPassThroughWithGyroOff() {
        let engine = UnifiedInputEngine(config: .standard)
        let raw = RawControllerSnapshot(
            leftStick: Vec2(x: 0.5, y: -0.5),
            rightStick: .zero,
            leftTrigger: 0.3,
            rightTrigger: 0.9,
            pressedButtons: [.a, .leftShoulder, .dpadUp, .leftTriggerDigital]
        )
        let out = engine.process(controller: raw, imu: movingIMU)
        XCTAssertFalse(out.gyroActive)
        XCTAssertEqual(out.pressedButtons, [.a, .leftShoulder, .dpadUp])
        XCTAssertEqual(out.leftTrigger, 0.3, accuracy: 1e-6)
        XCTAssertEqual(out.rightTrigger, 0.9, accuracy: 1e-6)
        XCTAssertEqual(out.rightStick, .zero)
        XCTAssertEqual(out.leftStick, Vec2(x: 0.5, y: -0.5))
    }

    func testRemapSwapDisableAndCrossTriggerBindings() {
        var config = InputEngineConfig.standard
        config.bindings.set(.control(.y), for: .b)
        config.bindings.set(.control(.b), for: .y)
        config.bindings.set(.none, for: .leftThumbstickButton)
        config.bindings.set(.control(.rightTrigger), for: .leftShoulder)
        config.bindings.set(.control(.a), for: .leftTrigger)
        let engine = UnifiedInputEngine(config: config)

        let out = engine.process(
            controller: RawControllerSnapshot(leftTrigger: 0.7, pressedButtons: [.b, .leftThumbstickButton, .leftShoulder]),
            imu: .still
        )
        XCTAssertEqual(out.pressedButtons, [.y, .a])
        XCTAssertEqual(out.leftTrigger, 0)
        XCTAssertEqual(out.rightTrigger, 1)

        // Trigger bound to a button only presses past halfway.
        let light = engine.process(controller: RawControllerSnapshot(leftTrigger: 0.3), imu: .still)
        XCTAssertFalse(light.pressedButtons.contains(.a))
    }

    func testGyroDisabledIgnoresGyroBindingsButStillConsumesButton() {
        var config = InputEngineConfig.standard
        config.bindings.set(.gyroHold, for: .rightShoulder)
        let engine = UnifiedInputEngine(config: config)
        let out = engine.process(controller: RawControllerSnapshot(pressedButtons: [.rightShoulder]), imu: movingIMU)
        XCTAssertFalse(out.gyroActive)
        XCTAssertTrue(out.pressedButtons.isEmpty)
    }

    func testGyroOnRightTriggerSoftPull() {
        var config = InputEngineConfig.standard
        config.gyroEnabled = true
        config.twoStageTrigger = TwoStageTriggerConfig(enabled: true, trigger: .right, softPullThreshold: 0.15, fullPullThreshold: 0.85, suppressTriggerInSoftZone: false)
        let engine = UnifiedInputEngine(config: config)
        XCTAssertFalse(engine.process(controller: .neutral, imu: movingIMU).gyroActive)
        XCTAssertTrue(engine.process(controller: RawControllerSnapshot(rightTrigger: 0.4), imu: movingIMU).gyroActive)
    }

    func testSoftPullIgnoredWhenGyroOff() {
        var config = InputEngineConfig.standard
        config.twoStageTrigger = TwoStageTriggerConfig(enabled: true, trigger: .left, suppressTriggerInSoftZone: true)
        let engine = UnifiedInputEngine(config: config)
        let out = engine.process(controller: RawControllerSnapshot(leftTrigger: 0.4), imu: movingIMU)
        XCTAssertEqual(out.leftTrigger, 0.4, accuracy: 1e-6, "No suppression while gyro is off")
        XCTAssertFalse(out.gyroActive)
    }

    func testStickSwapAndInvert() {
        var config = InputEngineConfig.standard
        config.sticks = StickMappingConfig(swapSticks: true, invertLeftY: true)
        let engine = UnifiedInputEngine(config: config)
        let out = engine.process(
            controller: RawControllerSnapshot(leftStick: Vec2(x: 0.2, y: 0.3), rightStick: Vec2(x: 0.6, y: 0.8)),
            imu: .still
        )
        XCTAssertEqual(out.leftStick, Vec2(x: 0.6, y: -0.8))
        XCTAssertEqual(out.rightStick.x, 0.2 * (out.rightStick.magnitude / Vec2(x: 0.2, y: 0.3).magnitude), accuracy: 1e-4)
    }

    func testBindingsRoundTripAsReadableJSON() throws {
        var config = InputEngineConfig.standard
        config.gyroEnabled = true
        config.bindings.set(.gyroToggle, for: .rightThumbstickButton)
        config.bindings.set(.control(.x), for: .a)
        let data = try JSONEncoder().encode(config)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"rightThumbstickButton\":\"gyro.toggle\""), json)
        let decoded = try JSONDecoder().decode(InputEngineConfig.self, from: data)
        XCTAssertEqual(decoded, config)
    }

    func testLegacyActivationModesMigrateToBindings() throws {
        func decode(_ mode: String, button: String = "rightShoulder") throws -> InputEngineConfig {
            let json = """
            {"outputMode":"rightStick","coordinateSpace":"playerSpace","activationMode":"\(mode)","activationButton":"\(button)",
             "twoStageTrigger":{"enabled":true,"trigger":"left","softPullThreshold":0.15,"fullPullThreshold":0.85,"hysteresis":0.03,"suppressTriggerInSoftZone":true,"hapticsEnabled":true},
             "shaping":{"sensitivityX":1.8,"sensitivityY":1.6,"invertX":false,"invertY":false,"antiDeadzone":0.14,"antiDeadzoneShape":"circular","outerDeadzone":0.98,"responseCurveExponent":1,"steadyAimThreshold":0.18,"steadyAimSmoothing":0.35,"stickDeadzone":0.05,"mousePixelsPerRadian":420},
             "autoCalibrationEnabled":true}
            """
            return try JSONDecoder().decode(InputEngineConfig.self, from: Data(json.utf8))
        }

        let soft = try decode("softPullTrigger")
        XCTAssertTrue(soft.gyroEnabled)
        XCTAssertTrue(soft.twoStageTrigger.enabled)
        XCTAssertEqual(soft.bindings, .standard)

        let hold = try decode("holdButton")
        XCTAssertFalse(hold.twoStageTrigger.enabled)
        XCTAssertEqual(hold.bindings.target(for: .rightShoulder), .gyroHold)

        let toggle = try decode("toggleButton", button: "leftThumbstickButton")
        XCTAssertEqual(toggle.bindings.target(for: .leftThumbstickButton), .gyroToggle)

        let ratchet = try decode("alwaysOnWithRatchet", button: "leftShoulder")
        XCTAssertEqual(ratchet.bindings.target(for: .leftShoulder), .gyroOffWhileHeld)
        XCTAssertFalse(ratchet.twoStageTrigger.enabled)
    }
}
