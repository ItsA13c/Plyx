import CMoonlightCommon
import Foundation
import PlyxInputEngine

/// Strongly-typed controller packet payload ready for `LiSendMultiControllerEvent`.
public struct MoonlightControllerPacket: Equatable, Sendable {
    public var buttonFlags: Int32
    public var leftTrigger: UInt8
    public var rightTrigger: UInt8
    public var leftStickX: Int16
    public var leftStickY: Int16
    public var rightStickX: Int16
    public var rightStickY: Int16

    public init(
        buttonFlags: Int32 = 0,
        leftTrigger: UInt8 = 0,
        rightTrigger: UInt8 = 0,
        leftStickX: Int16 = 0,
        leftStickY: Int16 = 0,
        rightStickX: Int16 = 0,
        rightStickY: Int16 = 0
    ) {
        self.buttonFlags = buttonFlags
        self.leftTrigger = leftTrigger
        self.rightTrigger = rightTrigger
        self.leftStickX = leftStickX
        self.leftStickY = leftStickY
        self.rightStickX = rightStickX
        self.rightStickY = rightStickY
    }
}

/// Relative mouse delta payload ready for `LiSendMouseMoveEvent`.
public struct MoonlightMouseDeltaPacket: Equatable, Sendable {
    public var dx: Int16
    public var dy: Int16

    public init(dx: Int16 = 0, dy: Int16 = 0) {
        self.dx = dx
        self.dy = dy
    }

    public var isZero: Bool {
        dx == 0 && dy == 0
    }
}

/// Complete Moonlight input frame translated from `ProcessedInputState` and `GyroOutputMode`.
public struct MoonlightMappedInput: Equatable, Sendable {
    public var controller: MoonlightControllerPacket
    public var ds4Motion: DS4MotionPacket?
    public var mouseDelta: MoonlightMouseDeltaPacket?

    public init(
        controller: MoonlightControllerPacket,
        ds4Motion: DS4MotionPacket? = nil,
        mouseDelta: MoonlightMouseDeltaPacket? = nil
    ) {
        self.controller = controller
        self.ds4Motion = ds4Motion
        self.mouseDelta = mouseDelta
    }
}

/// Pure-Swift mapper from `PlyxInputEngine.ProcessedInputState` to `moonlight-common-c` payloads.
public enum MoonlightInputMapper {
    public static func map(
        _ state: ProcessedInputState,
        outputMode: GyroOutputMode
    ) -> MoonlightMappedInput {
        let controller = controllerPacket(from: state)

        let ds4Motion: DS4MotionPacket?
        let mouseDelta: MoonlightMouseDeltaPacket?

        switch outputMode {
        case .rightStick:
            ds4Motion = nil
            mouseDelta = nil
        case .nativeDS4Motion:
            ds4Motion = state.ds4Motion
            mouseDelta = nil
        case .relativeMouse:
            ds4Motion = nil
            let delta = mouseDeltaPacket(from: state.mouseDelta)
            mouseDelta = delta.isZero ? nil : delta
        }

        return MoonlightMappedInput(
            controller: controller,
            ds4Motion: ds4Motion,
            mouseDelta: mouseDelta
        )
    }

    public static func controllerPacket(from state: ProcessedInputState) -> MoonlightControllerPacket {
        let ltValue: Float = state.pressedButtons.contains(.leftTriggerDigital)
            ? max(state.leftTrigger, 1.0)
            : state.leftTrigger
        let rtValue: Float = state.pressedButtons.contains(.rightTriggerDigital)
            ? max(state.rightTrigger, 1.0)
            : state.rightTrigger

        return MoonlightControllerPacket(
            buttonFlags: buttonFlags(for: state.pressedButtons),
            leftTrigger: triggerByte(from: ltValue),
            rightTrigger: triggerByte(from: rtValue),
            leftStickX: stickAxis(from: state.leftStick.x),
            leftStickY: stickAxis(from: state.leftStick.y),
            rightStickX: stickAxis(from: state.rightStick.x),
            rightStickY: stickAxis(from: state.rightStick.y)
        )
    }

    public static func buttonFlags(for buttons: Set<GamepadButton>) -> Int32 {
        var flags: Int32 = 0
        for button in buttons {
            switch button {
            case .a: flags |= Int32(A_FLAG)
            case .b: flags |= Int32(B_FLAG)
            case .x: flags |= Int32(X_FLAG)
            case .y: flags |= Int32(Y_FLAG)
            case .dpadUp: flags |= Int32(UP_FLAG)
            case .dpadDown: flags |= Int32(DOWN_FLAG)
            case .dpadLeft: flags |= Int32(LEFT_FLAG)
            case .dpadRight: flags |= Int32(RIGHT_FLAG)
            case .leftShoulder: flags |= Int32(LB_FLAG)
            case .rightShoulder: flags |= Int32(RB_FLAG)
            case .leftThumbstickButton: flags |= Int32(LS_CLK_FLAG)
            case .rightThumbstickButton: flags |= Int32(RS_CLK_FLAG)
            case .menu: flags |= Int32(PLAY_FLAG)
            case .options: flags |= Int32(BACK_FLAG)
            case .home: flags |= Int32(SPECIAL_FLAG)
            case .leftTriggerDigital, .rightTriggerDigital:
                break
            }
        }
        return flags
    }

    public static func triggerByte(from value: Float) -> UInt8 {
        let clean = value.isFinite ? min(max(value, 0.0), 1.0) : 0.0
        return UInt8(clamping: Int(roundf(clean * 255.0)))
    }

    public static func stickAxis(from value: Float) -> Int16 {
        let clean = value.isFinite ? min(max(value, -1.0), 1.0) : 0.0
        if clean >= 0 {
            return Int16(clamping: Int(roundf(clean * Float(Int16.max))))
        } else {
            return Int16(clamping: Int(roundf(clean * 32768.0)))
        }
    }

    public static func mouseDeltaPacket(from delta: Vec2) -> MoonlightMouseDeltaPacket {
        let cleanX = delta.x.isFinite ? delta.x : 0.0
        // MouseDeltaTranslator uses +Y = pitch up; OS relative mouse uses +dy = cursor down.
        let cleanY = delta.y.isFinite ? -delta.y : 0.0
        let dx = Int16(clamping: Int(roundf(cleanX)))
        let dy = Int16(clamping: Int(roundf(cleanY)))
        return MoonlightMouseDeltaPacket(dx: dx, dy: dy)
    }
}
