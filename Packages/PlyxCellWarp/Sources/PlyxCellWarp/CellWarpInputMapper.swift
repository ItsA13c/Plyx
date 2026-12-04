import CellWarpFFI
import Foundation
import PlyxInputEngine

/// `ProcessedInputState` → CellWarp's 16-bit controller snapshot.
///
/// CellWarp's host feeds a Linux virtual Xbox pad (evdev convention: stick
/// +Y = down), while `GCController` / PlyxInputEngine use +Y = up, so Y is
/// inverted here. Gyro reaches the host through the mixed right stick
/// (Right-Stick output mode); mouse / DS4-motion modes fall back to that.
public enum CellWarpInputMapper {
    public enum Button {
        public static let south: UInt16 = 1 << 0  // A
        public static let east: UInt16 = 1 << 1   // B
        public static let west: UInt16 = 1 << 2   // X
        public static let north: UInt16 = 1 << 3  // Y
        public static let lb: UInt16 = 1 << 4
        public static let rb: UInt16 = 1 << 5
        public static let select: UInt16 = 1 << 6
        public static let start: UInt16 = 1 << 7
        public static let home: UInt16 = 1 << 8
        public static let l3: UInt16 = 1 << 9
        public static let r3: UInt16 = 1 << 10
        public static let dpadUp: UInt16 = 1 << 11
        public static let dpadDown: UInt16 = 1 << 12
        public static let dpadLeft: UInt16 = 1 << 13
        public static let dpadRight: UInt16 = 1 << 14
    }

    public static func map(_ state: ProcessedInputState) -> CwInputState {
        let lt = state.pressedButtons.contains(.leftTriggerDigital) ? max(state.leftTrigger, 1) : state.leftTrigger
        let rt = state.pressedButtons.contains(.rightTriggerDigital) ? max(state.rightTrigger, 1) : state.rightTrigger
        return CwInputState(
            buttons: buttons(state.pressedButtons),
            lt: trigger(lt),
            rt: trigger(rt),
            lx: axis(state.leftStick.x),
            ly: axis(-state.leftStick.y),
            rx: axis(state.rightStick.x),
            ry: axis(-state.rightStick.y)
        )
    }

    public static func buttons(_ pressed: Set<GamepadButton>) -> UInt16 {
        var bits: UInt16 = 0
        for button in pressed {
            switch button {
            case .a: bits |= Button.south
            case .b: bits |= Button.east
            case .x: bits |= Button.west
            case .y: bits |= Button.north
            case .dpadUp: bits |= Button.dpadUp
            case .dpadDown: bits |= Button.dpadDown
            case .dpadLeft: bits |= Button.dpadLeft
            case .dpadRight: bits |= Button.dpadRight
            case .leftShoulder: bits |= Button.lb
            case .rightShoulder: bits |= Button.rb
            case .leftThumbstickButton: bits |= Button.l3
            case .rightThumbstickButton: bits |= Button.r3
            case .menu: bits |= Button.start
            case .options: bits |= Button.select
            case .home: bits |= Button.home
            case .leftTriggerDigital, .rightTriggerDigital: break
            }
        }
        return bits
    }

    static func trigger(_ value: Float) -> UInt8 {
        let v = value.isFinite ? min(max(value, 0), 1) : 0
        return UInt8(clamping: Int((v * 255).rounded()))
    }

    static func axis(_ value: Float) -> Int16 {
        let v = value.isFinite ? min(max(value, -1), 1) : 0
        return v >= 0 ? Int16(clamping: Int((v * 32767).rounded())) : Int16(clamping: Int((v * 32768).rounded()))
    }
}

/// Monotonic microsecond clock shared by input, video receive and decode timestamps.
enum CellWarpClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func nowMicros() -> UInt64 {
        mach_absolute_time() * UInt64(timebase.numer) / UInt64(timebase.denom) / 1000
    }

    static func nowMicros32() -> UInt32 {
        UInt32(truncatingIfNeeded: nowMicros())
    }
}
