import Foundation

/// A physical input on a standard extended gamepad that can be rebound.
public enum PhysicalControl: String, Codable, CaseIterable, Identifiable, CodingKeyRepresentable, Sendable {
    case a, b, x, y
    case dpadUp, dpadDown, dpadLeft, dpadRight
    case leftShoulder, rightShoulder
    case leftTrigger, rightTrigger
    case leftThumbstickButton, rightThumbstickButton
    case menu, options, home

    public var id: String { rawValue }

    /// Short glyph-style label ("LB", "D↑").
    public var shortName: String {
        switch self {
        case .a: return "A"
        case .b: return "B"
        case .x: return "X"
        case .y: return "Y"
        case .dpadUp: return "D↑"
        case .dpadDown: return "D↓"
        case .dpadLeft: return "D←"
        case .dpadRight: return "D→"
        case .leftShoulder: return "LB"
        case .rightShoulder: return "RB"
        case .leftTrigger: return "LT"
        case .rightTrigger: return "RT"
        case .leftThumbstickButton: return "L3"
        case .rightThumbstickButton: return "R3"
        case .menu: return "Menu"
        case .options: return "View"
        case .home: return "Guide"
        }
    }

    public var displayName: String {
        switch self {
        case .a, .b, .x, .y: return shortName
        case .dpadUp: return "D-pad Up"
        case .dpadDown: return "D-pad Down"
        case .dpadLeft: return "D-pad Left"
        case .dpadRight: return "D-pad Right"
        case .leftShoulder: return "LB"
        case .rightShoulder: return "RB"
        case .leftTrigger: return "LT"
        case .rightTrigger: return "RT"
        case .leftThumbstickButton: return "L3"
        case .rightThumbstickButton: return "R3"
        case .menu: return "Menu"
        case .options: return "View"
        case .home: return "Guide"
        }
    }

    public var isTrigger: Bool { self == .leftTrigger || self == .rightTrigger }

    /// The output gamepad button for a digital control (`nil` for analog triggers).
    public var gamepadButton: GamepadButton? {
        switch self {
        case .a: return .a
        case .b: return .b
        case .x: return .x
        case .y: return .y
        case .dpadUp: return .dpadUp
        case .dpadDown: return .dpadDown
        case .dpadLeft: return .dpadLeft
        case .dpadRight: return .dpadRight
        case .leftShoulder: return .leftShoulder
        case .rightShoulder: return .rightShoulder
        case .leftThumbstickButton: return .leftThumbstickButton
        case .rightThumbstickButton: return .rightThumbstickButton
        case .menu: return .menu
        case .options: return .options
        case .home: return .home
        case .leftTrigger, .rightTrigger: return nil
        }
    }

    public init?(gamepadButton: GamepadButton) {
        switch gamepadButton {
        case .leftTriggerDigital: self = .leftTrigger
        case .rightTriggerDigital: self = .rightTrigger
        default:
            guard let match = PhysicalControl.allCases.first(where: { $0.gamepadButton == gamepadButton }) else {
                return nil
            }
            self = match
        }
    }

    /// Analog value (0...1) of this control in a raw snapshot.
    public func value(in snapshot: RawControllerSnapshot) -> Float {
        switch self {
        case .leftTrigger: return min(max(snapshot.leftTrigger, 0), 1)
        case .rightTrigger: return min(max(snapshot.rightTrigger, 0), 1)
        default:
            guard let button = gamepadButton else { return 0 }
            return snapshot.pressedButtons.contains(button) ? 1 : 0
        }
    }

    public func isPressed(in snapshot: RawControllerSnapshot) -> Bool {
        value(in: snapshot) >= ControllerBindings.digitalThreshold
    }
}

/// What a physical control does.
public enum BindingTarget: Hashable, Sendable, Codable {
    /// Acts as this controller input (identity when it is the same control).
    case control(PhysicalControl)
    /// Disabled.
    case none
    /// Gyro aims only while held.
    case gyroHold
    /// Each press turns gyro on or off.
    case gyroToggle
    /// Gyro pauses while held (ratchet to recenter wrists).
    case gyroOffWhileHeld

    public var isGyroAction: Bool {
        switch self {
        case .gyroHold, .gyroToggle, .gyroOffWhileHeld: return true
        case .control, .none: return false
        }
    }

    public var displayName: String {
        switch self {
        case .control(let control): return control.displayName
        case .none: return "Nothing"
        case .gyroHold: return "Gyro (hold)"
        case .gyroToggle: return "Gyro (toggle)"
        case .gyroOffWhileHeld: return "Gyro off while held"
        }
    }

    /// Every target in display order: controller inputs first, then Nothing, then gyro actions.
    public static var allTargets: [BindingTarget] {
        PhysicalControl.allCases.map { .control($0) } + [.none, .gyroHold, .gyroToggle, .gyroOffWhileHeld]
    }

    // Encoded as a flat string token: "a", "leftTrigger", "none", "gyro.hold", ...
    private var token: String {
        switch self {
        case .control(let control): return control.rawValue
        case .none: return "none"
        case .gyroHold: return "gyro.hold"
        case .gyroToggle: return "gyro.toggle"
        case .gyroOffWhileHeld: return "gyro.offWhileHeld"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "none": self = .none
        case "gyro.hold": self = .gyroHold
        case "gyro.toggle": self = .gyroToggle
        case "gyro.offWhileHeld": self = .gyroOffWhileHeld
        default:
            guard let control = PhysicalControl(rawValue: raw) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown binding \(raw)"))
            }
            self = .control(control)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(token)
    }
}

/// Button remap table. Only changed controls are stored; anything missing passes straight through.
public struct ControllerBindings: Codable, Equatable, Sendable {
    public static let digitalThreshold: Float = 0.5

    public private(set) var overrides: [PhysicalControl: BindingTarget]

    public init(overrides: [PhysicalControl: BindingTarget] = [:]) {
        self.overrides = overrides.filter { $0.value != .control($0.key) }
    }

    public static let standard = ControllerBindings()

    public func target(for control: PhysicalControl) -> BindingTarget {
        overrides[control] ?? .control(control)
    }

    public mutating func set(_ target: BindingTarget, for control: PhysicalControl) {
        if target == .control(control) {
            overrides.removeValue(forKey: control)
        } else {
            overrides[control] = target
        }
    }

    public func isChanged(_ control: PhysicalControl) -> Bool {
        overrides[control] != nil
    }

    public var changedCount: Int { overrides.count }

    public func controls(boundTo target: BindingTarget) -> [PhysicalControl] {
        PhysicalControl.allCases.filter { self.target(for: $0) == target }
    }

    public var hasGyroActions: Bool {
        overrides.values.contains { $0.isGyroAction }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent([PhysicalControl: BindingTarget].self, forKey: .overrides) ?? [:]
        self.init(overrides: raw)
    }
}

/// Stick-level remapping applied before deadzones and gyro mixing.
public struct StickMappingConfig: Codable, Equatable, Sendable {
    public var swapSticks: Bool
    public var invertLeftX: Bool
    public var invertLeftY: Bool
    public var invertRightX: Bool
    public var invertRightY: Bool

    public init(
        swapSticks: Bool = false,
        invertLeftX: Bool = false,
        invertLeftY: Bool = false,
        invertRightX: Bool = false,
        invertRightY: Bool = false
    ) {
        self.swapSticks = swapSticks
        self.invertLeftX = invertLeftX
        self.invertLeftY = invertLeftY
        self.invertRightX = invertRightX
        self.invertRightY = invertRightY
    }

    public var isStandard: Bool { self == StickMappingConfig() }

    func apply(left: Vec2, right: Vec2) -> (left: Vec2, right: Vec2) {
        var l = swapSticks ? right : left
        var r = swapSticks ? left : right
        if invertLeftX { l.x = -l.x }
        if invertLeftY { l.y = -l.y }
        if invertRightX { r.x = -r.x }
        if invertRightY { r.y = -r.y }
        return (l, r)
    }
}

/// Applies `ControllerBindings` to produce output buttons and analog triggers.
public enum ButtonRemapper {
    /// - Parameters:
    ///   - raw: physical snapshot (buttons + raw triggers)
    ///   - leftTrigger/rightTrigger: trigger values after two-stage processing (suppression applied)
    public static func apply(
        bindings: ControllerBindings,
        raw: RawControllerSnapshot,
        leftTrigger: Float,
        rightTrigger: Float
    ) -> (buttons: Set<GamepadButton>, leftTrigger: Float, rightTrigger: Float) {
        var buttons = Set<GamepadButton>()
        var outLT: Float = 0
        var outRT: Float = 0

        for control in PhysicalControl.allCases {
            guard case let .control(destination) = bindings.target(for: control) else { continue }

            let value: Float
            switch control {
            case .leftTrigger: value = leftTrigger
            case .rightTrigger: value = rightTrigger
            default: value = control.value(in: raw)
            }
            guard value > 0 else { continue }

            switch destination {
            case .leftTrigger: outLT = max(outLT, value)
            case .rightTrigger: outRT = max(outRT, value)
            default:
                if value >= digitalThresholdFor(control), let button = destination.gamepadButton {
                    buttons.insert(button)
                }
            }
        }
        return (buttons, outLT, outRT)
    }

    private static func digitalThresholdFor(_ control: PhysicalControl) -> Float {
        control.isTrigger ? ControllerBindings.digitalThreshold : 1
    }
}
