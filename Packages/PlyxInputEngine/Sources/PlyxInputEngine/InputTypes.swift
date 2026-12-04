import Foundation

public struct Vec2: Codable, Equatable, Sendable {
    public var x: Float
    public var y: Float

    public static let zero = Vec2(x: 0, y: 0)

    public init(x: Float, y: Float) {
        self.x = x
        self.y = y
    }

    public var magnitude: Float {
        sqrtf(x * x + y * y)
    }
}

public struct Vec3: Codable, Equatable, Sendable {
    public var x: Float
    public var y: Float
    public var z: Float

    public static let zero = Vec3(x: 0, y: 0, z: 0)

    public init(x: Float, y: Float, z: Float) {
        self.x = x
        self.y = y
        self.z = z
    }
}

public enum DeviceOrientationMode: String, Codable, CaseIterable, Sendable {
    case landscapeLeft   // USB-C on right (home bar bottom, Dynamic Island left)
    case landscapeRight  // USB-C on left (e.g. GameSir X5 Lite)
}

public enum GyroCoordinateSpace: String, Codable, CaseIterable, Identifiable, Sendable {
    case playerSpace
    case localYaw
    case localRoll

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .playerSpace: return "Player Space"
        case .localYaw: return "Local Yaw"
        case .localRoll: return "Local Roll"
        }
    }
}

public enum GyroOutputMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case rightStick
    case nativeDS4Motion
    case relativeMouse

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rightStick: return "Right Stick"
        case .nativeDS4Motion: return "DS4 Motion"
        case .relativeMouse: return "Mouse"
        }
    }
}

public enum GamepadButton: String, Codable, CaseIterable, Identifiable, Sendable {
    case a, b, x, y
    case dpadUp, dpadDown, dpadLeft, dpadRight
    case leftShoulder, rightShoulder
    case leftThumbstickButton, rightThumbstickButton
    case menu, options, home
    case leftTriggerDigital, rightTriggerDigital

    public var id: String { rawValue }
}

public enum TriggerSide: String, Codable, CaseIterable, Sendable {
    case left
    case right
}

/// Legacy activation model, kept only to decode profiles saved before button bindings existed.
public enum GyroActivationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case softPullTrigger
    case holdButton
    case toggleButton
    case alwaysOnWithRatchet

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .softPullTrigger: return "Soft-Pull Trigger"
        case .holdButton: return "Hold Button"
        case .toggleButton: return "Toggle Button"
        case .alwaysOnWithRatchet: return "Always-On + Ratchet"
        }
    }
}

public enum AntiDeadzoneShape: String, Codable, CaseIterable, Identifiable, Sendable {
    case circular
    case axial

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .circular: return "Circular"
        case .axial: return "Axial (Square)"
        }
    }
}

public struct TwoStageTriggerConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var trigger: TriggerSide
    public var softPullThreshold: Float
    public var fullPullThreshold: Float
    public var hysteresis: Float
    public var suppressTriggerInSoftZone: Bool
    public var hapticsEnabled: Bool

    public init(
        enabled: Bool = true,
        trigger: TriggerSide = .left,
        softPullThreshold: Float = 0.15,
        fullPullThreshold: Float = 0.85,
        hysteresis: Float = 0.03,
        suppressTriggerInSoftZone: Bool = true,
        hapticsEnabled: Bool = true
    ) {
        self.enabled = enabled
        self.trigger = trigger
        self.softPullThreshold = softPullThreshold
        self.fullPullThreshold = fullPullThreshold
        self.hysteresis = hysteresis
        self.suppressTriggerInSoftZone = suppressTriggerInSoftZone
        self.hapticsEnabled = hapticsEnabled
    }
}

public enum TriggerStage: String, Codable, Equatable, Sendable {
    case idle
    case softPull
    case fullPull
}

public enum DetentHapticEvent: Equatable, Sendable {
    case softPullEntered
    case fullPullEntered
    case releasedToIdle
}

public struct SignalShapingConfig: Codable, Equatable, Sendable {
    public var sensitivityX: Float
    public var sensitivityY: Float
    public var invertX: Bool
    public var invertY: Bool
    public var antiDeadzone: Float
    public var antiDeadzoneShape: AntiDeadzoneShape
    public var outerDeadzone: Float
    public var responseCurveExponent: Float
    public var steadyAimThreshold: Float
    public var steadyAimSmoothing: Float
    public var stickDeadzone: Float
    public var mousePixelsPerRadian: Float

    public init(
        sensitivityX: Float = 1.8,
        sensitivityY: Float = 1.6,
        invertX: Bool = false,
        invertY: Bool = false,
        antiDeadzone: Float = 0.14,
        antiDeadzoneShape: AntiDeadzoneShape = .circular,
        outerDeadzone: Float = 0.98,
        responseCurveExponent: Float = 1.0,
        steadyAimThreshold: Float = 0.18,
        steadyAimSmoothing: Float = 0.35,
        stickDeadzone: Float = 0.05,
        mousePixelsPerRadian: Float = 420.0
    ) {
        self.sensitivityX = sensitivityX
        self.sensitivityY = sensitivityY
        self.invertX = invertX
        self.invertY = invertY
        self.antiDeadzone = antiDeadzone
        self.antiDeadzoneShape = antiDeadzoneShape
        self.outerDeadzone = outerDeadzone
        self.responseCurveExponent = responseCurveExponent
        self.steadyAimThreshold = steadyAimThreshold
        self.steadyAimSmoothing = steadyAimSmoothing
        self.stickDeadzone = stickDeadzone
        self.mousePixelsPerRadian = mousePixelsPerRadian
    }
}

public struct InputEngineConfig: Codable, Equatable, Sendable {
    /// Master gyro switch. Off = a plain controller.
    public var gyroEnabled: Bool
    public var outputMode: GyroOutputMode
    public var coordinateSpace: GyroCoordinateSpace
    /// Button remaps, including gyro hold/toggle/ratchet actions.
    public var bindings: ControllerBindings
    public var sticks: StickMappingConfig
    /// When `enabled`, a soft pull of `trigger` turns gyro on (and full pull fires).
    public var twoStageTrigger: TwoStageTriggerConfig
    public var shaping: SignalShapingConfig
    public var autoCalibrationEnabled: Bool

    public init(
        gyroEnabled: Bool = false,
        outputMode: GyroOutputMode = .rightStick,
        coordinateSpace: GyroCoordinateSpace = .playerSpace,
        bindings: ControllerBindings = .standard,
        sticks: StickMappingConfig = StickMappingConfig(),
        twoStageTrigger: TwoStageTriggerConfig = TwoStageTriggerConfig(enabled: false),
        shaping: SignalShapingConfig = SignalShapingConfig(),
        autoCalibrationEnabled: Bool = true
    ) {
        self.gyroEnabled = gyroEnabled
        self.outputMode = outputMode
        self.coordinateSpace = coordinateSpace
        self.bindings = bindings
        self.sticks = sticks
        self.twoStageTrigger = twoStageTrigger
        self.shaping = shaping
        self.autoCalibrationEnabled = autoCalibrationEnabled
    }

    /// A plain controller: everything passes through, gyro off.
    public static let standard = InputEngineConfig()

    /// Soft-pull gyro is only live when gyro itself is on.
    public var isSoftPullGyroActive: Bool { gyroEnabled && twoStageTrigger.enabled }

    private enum CodingKeys: String, CodingKey {
        case gyroEnabled, outputMode, coordinateSpace, bindings, sticks
        case twoStageTrigger, shaping, autoCalibrationEnabled
        // Legacy (pre-bindings) keys
        case activationMode, activationButton
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        outputMode = try c.decodeIfPresent(GyroOutputMode.self, forKey: .outputMode) ?? .rightStick
        coordinateSpace = try c.decodeIfPresent(GyroCoordinateSpace.self, forKey: .coordinateSpace) ?? .playerSpace
        bindings = try c.decodeIfPresent(ControllerBindings.self, forKey: .bindings) ?? .standard
        sticks = try c.decodeIfPresent(StickMappingConfig.self, forKey: .sticks) ?? StickMappingConfig()
        twoStageTrigger = try c.decodeIfPresent(TwoStageTriggerConfig.self, forKey: .twoStageTrigger) ?? TwoStageTriggerConfig(enabled: false)
        shaping = try c.decodeIfPresent(SignalShapingConfig.self, forKey: .shaping) ?? SignalShapingConfig()
        autoCalibrationEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoCalibrationEnabled) ?? true

        if let enabled = try c.decodeIfPresent(Bool.self, forKey: .gyroEnabled) {
            gyroEnabled = enabled
        } else if let legacyMode = try c.decodeIfPresent(GyroActivationMode.self, forKey: .activationMode) {
            // Migrate the old single activation-mode model into bindings.
            gyroEnabled = true
            let legacyButton = try c.decodeIfPresent(GamepadButton.self, forKey: .activationButton) ?? .leftShoulder
            let control = PhysicalControl(gamepadButton: legacyButton) ?? .leftShoulder
            switch legacyMode {
            case .softPullTrigger:
                twoStageTrigger.enabled = true
            case .holdButton:
                twoStageTrigger.enabled = false
                bindings.set(.gyroHold, for: control)
            case .toggleButton:
                twoStageTrigger.enabled = false
                bindings.set(.gyroToggle, for: control)
            case .alwaysOnWithRatchet:
                twoStageTrigger.enabled = false
                bindings.set(.gyroOffWhileHeld, for: control)
            }
        } else {
            gyroEnabled = false
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gyroEnabled, forKey: .gyroEnabled)
        try c.encode(outputMode, forKey: .outputMode)
        try c.encode(coordinateSpace, forKey: .coordinateSpace)
        try c.encode(bindings, forKey: .bindings)
        try c.encode(sticks, forKey: .sticks)
        try c.encode(twoStageTrigger, forKey: .twoStageTrigger)
        try c.encode(shaping, forKey: .shaping)
        try c.encode(autoCalibrationEnabled, forKey: .autoCalibrationEnabled)
    }
}

public struct RawControllerSnapshot: Equatable, Sendable {
    public var leftStick: Vec2
    public var rightStick: Vec2
    public var leftTrigger: Float
    public var rightTrigger: Float
    public var pressedButtons: Set<GamepadButton>
    public var timestamp: TimeInterval

    public static let neutral = RawControllerSnapshot()

    public init(
        leftStick: Vec2 = .zero,
        rightStick: Vec2 = .zero,
        leftTrigger: Float = 0,
        rightTrigger: Float = 0,
        pressedButtons: Set<GamepadButton> = [],
        timestamp: TimeInterval = 0
    ) {
        self.leftStick = leftStick
        self.rightStick = rightStick
        self.leftTrigger = leftTrigger
        self.rightTrigger = rightTrigger
        self.pressedButtons = pressedButtons
        self.timestamp = timestamp
    }
}

public struct IMUSample: Equatable, Sendable {
    /// Calibrated rotation rate in rad/s (CoreMotion device frame)
    public var rotationRate: Vec3
    /// Normalized gravity vector in device frame
    public var gravity: Vec3
    /// User acceleration in G (for DS4 motion forwarding)
    public var userAcceleration: Vec3
    public var orientation: DeviceOrientationMode
    public var deltaTime: Float

    public static let still = IMUSample(
        rotationRate: .zero,
        gravity: Vec3(x: 0, y: 0, z: -1),
        userAcceleration: .zero,
        orientation: .landscapeRight,
        deltaTime: 1.0 / 120.0
    )

    public init(
        rotationRate: Vec3,
        gravity: Vec3,
        userAcceleration: Vec3 = .zero,
        orientation: DeviceOrientationMode = .landscapeRight,
        deltaTime: Float = 1.0 / 120.0
    ) {
        self.rotationRate = rotationRate
        self.gravity = gravity
        self.userAcceleration = userAcceleration
        self.orientation = orientation
        self.deltaTime = deltaTime
    }
}

public struct DS4MotionPacket: Equatable, Sendable {
    /// Degrees per second mapped to DS4 convention (pitch, yaw, roll)
    public var gyroDegPerSec: Vec3
    /// Acceleration in m/s^2
    public var accelMetersPerSecSq: Vec3

    public static let zero = DS4MotionPacket(gyroDegPerSec: .zero, accelMetersPerSecSq: .zero)

    public init(gyroDegPerSec: Vec3, accelMetersPerSecSq: Vec3) {
        self.gyroDegPerSec = gyroDegPerSec
        self.accelMetersPerSecSq = accelMetersPerSecSq
    }
}

public struct ProcessedInputState: Equatable, Sendable {
    public var leftStick: Vec2
    public var rightStick: Vec2
    public var leftTrigger: Float
    public var rightTrigger: Float
    public var pressedButtons: Set<GamepadButton>

    public var gyroActive: Bool
    public var triggerStage: TriggerStage
    public var detentEvent: DetentHapticEvent?
    public var rawGyro2D: Vec2
    public var shapedGyroStickDelta: Vec2
    public var mouseDelta: Vec2
    public var ds4Motion: DS4MotionPacket
    public var estimatedBias: Vec3
    public var timestamp: TimeInterval

    public static let neutral = ProcessedInputState(
        leftStick: .zero,
        rightStick: .zero,
        leftTrigger: 0,
        rightTrigger: 0,
        pressedButtons: [],
        gyroActive: false,
        triggerStage: .idle,
        detentEvent: nil,
        rawGyro2D: .zero,
        shapedGyroStickDelta: .zero,
        mouseDelta: .zero,
        ds4Motion: .zero,
        estimatedBias: .zero,
        timestamp: 0
    )

    public init(
        leftStick: Vec2,
        rightStick: Vec2,
        leftTrigger: Float,
        rightTrigger: Float,
        pressedButtons: Set<GamepadButton>,
        gyroActive: Bool,
        triggerStage: TriggerStage,
        detentEvent: DetentHapticEvent?,
        rawGyro2D: Vec2,
        shapedGyroStickDelta: Vec2,
        mouseDelta: Vec2,
        ds4Motion: DS4MotionPacket,
        estimatedBias: Vec3,
        timestamp: TimeInterval
    ) {
        self.leftStick = leftStick
        self.rightStick = rightStick
        self.leftTrigger = leftTrigger
        self.rightTrigger = rightTrigger
        self.pressedButtons = pressedButtons
        self.gyroActive = gyroActive
        self.triggerStage = triggerStage
        self.detentEvent = detentEvent
        self.rawGyro2D = rawGyro2D
        self.shapedGyroStickDelta = shapedGyroStickDelta
        self.mouseDelta = mouseDelta
        self.ds4Motion = ds4Motion
        self.estimatedBias = estimatedBias
        self.timestamp = timestamp
    }
}
