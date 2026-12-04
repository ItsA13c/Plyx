import Foundation
import PlyxInputEngine

/// A game entry discovered from GeForce NOW's public catalog or authenticated library GraphQL feed.
public struct GFNCatalogEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var storefronts: [String]
    public var steamAppId: Int?
    public var isInUserLibrary: Bool
    public var heroImageURL: URL?

    public init(
        id: String,
        title: String,
        storefronts: [String] = [],
        steamAppId: Int? = nil,
        isInUserLibrary: Bool = false,
        heroImageURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.storefronts = storefronts
        self.steamAppId = steamAppId
        self.isInUserLibrary = isInUserLibrary
        self.heroImageURL = heroImageURL
    }
}

/// WebRTC video codec preference for GeForce NOW WebKit streams.
public enum GFNVideoCodecPreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case preferHardware
    case h264Only

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .preferHardware: return "Prefer H.264 / HEVC"
        case .h264Only: return "H.264 Only"
        }
    }
}

/// Live WebRTC video stream telemetry reported by `GFNWebViewController`.
public struct GFNStreamStats: Equatable, Sendable {
    public var fps: Double
    public var width: Int
    public var height: Int
    public var codec: String
    public var decoderImpl: String
    public var droppedFrames: Int
    public var rttMs: Int

    public init(
        fps: Double = 0,
        width: Int = 0,
        height: Int = 0,
        codec: String = "",
        decoderImpl: String = "",
        droppedFrames: Int = 0,
        rttMs: Int = 0
    ) {
        self.fps = fps
        self.width = width
        self.height = height
        self.codec = codec
        self.decoderImpl = decoderImpl
        self.droppedFrames = droppedFrames
        self.rttMs = rttMs
    }
}

/// Quantized W3C gamepad state used to deduplicate unchanged `evaluateJavaScript` IPC pushes.
public struct GFNGamepadPayload: Equatable, Sendable {
    public var lx: Int
    public var ly: Int
    public var rx: Int
    public var ry: Int
    public var lt: Int
    public var rt: Int
    public var mask: UInt32
    public var connected: Bool
    public var dx: Int
    public var dy: Int
}

/// Converts `PlyxInputEngine` button sets, analog triggers, and motion outputs into
/// the W3C Standard 17-button Gamepad layout and JS bridge invocation strings.
public enum GFNButtonBitmask: Sendable {
    /// Returns the W3C Standard Gamepad button index (0...16) for a `GamepadButton`.
    public static func bitIndex(for button: GamepadButton) -> Int {
        switch button {
        case .a: return 0
        case .b: return 1
        case .x: return 2
        case .y: return 3
        case .leftShoulder: return 4
        case .rightShoulder: return 5
        case .leftTriggerDigital: return 6
        case .rightTriggerDigital: return 7
        case .options: return 8
        case .menu: return 9
        case .leftThumbstickButton: return 10
        case .rightThumbstickButton: return 11
        case .dpadUp: return 12
        case .dpadDown: return 13
        case .dpadLeft: return 14
        case .dpadRight: return 15
        case .home: return 16
        }
    }

    /// Encodes `buttons` plus analog trigger press states into a `UInt32` W3C 17-button bitmask.
    public static func bitmask(
        for buttons: Set<GamepadButton>,
        leftTrigger: Float = 0,
        rightTrigger: Float = 0,
        triggerThreshold: Float = 0.1
    ) -> UInt32 {
        var mask: UInt32 = 0
        for button in buttons {
            mask |= (UInt32(1) << bitIndex(for: button))
        }
        if leftTrigger > triggerThreshold {
            mask |= (UInt32(1) << 6)
        }
        if rightTrigger > triggerThreshold {
            mask |= (UInt32(1) << 7)
        }
        return mask
    }

    /// Returns a quantized representation matching `jsUpdateCall` precision for IPC deduplication.
    public static func quantizedPayload(
        for state: ProcessedInputState,
        connected: Bool,
        includeMouseDelta: Bool = true
    ) -> GFNGamepadPayload {
        let lx = clampUnit(state.leftStick.x)
        let ly = clampUnit(-state.leftStick.y)
        let rx = clampUnit(state.rightStick.x)
        let ry = clampUnit(-state.rightStick.y)
        let lt = clampTrigger(state.leftTrigger)
        let rt = clampTrigger(state.rightTrigger)
        let mask = bitmask(
            for: state.pressedButtons,
            leftTrigger: lt,
            rightTrigger: rt
        )
        let dx = includeMouseDelta ? quantize(sanitizeFinite(state.mouseDelta.x)) : 0
        let dy = includeMouseDelta ? quantize(sanitizeFinite(state.mouseDelta.y)) : 0
        return GFNGamepadPayload(
            lx: quantize(lx),
            ly: quantize(ly),
            rx: quantize(rx),
            ry: quantize(ry),
            lt: quantize(lt),
            rt: quantize(rt),
            mask: mask,
            connected: connected,
            dx: dx,
            dy: dy
        )
    }

    /// Generates a zero-allocation JS call string `window.__plyxSetGamepadState(...)`
    /// and (when `mouseDelta != .zero`) `window.__plyxInjectMouseDelta(dx, dy)`.
    public static func jsUpdateCall(
        for state: ProcessedInputState,
        connected: Bool,
        includeMouseDelta: Bool = true
    ) -> String {
        // W3C Gamepad API uses Y-up = -1.0, Y-down = +1.0 (inverted vs Apple GCController Y-up = +1.0).
        let lx = clampUnit(state.leftStick.x)
        let ly = clampUnit(-state.leftStick.y)
        let rx = clampUnit(state.rightStick.x)
        let ry = clampUnit(-state.rightStick.y)
        let lt = clampTrigger(state.leftTrigger)
        let rt = clampTrigger(state.rightTrigger)
        let mask = bitmask(
            for: state.pressedButtons,
            leftTrigger: lt,
            rightTrigger: rt
        )

        var js = "window.__plyxSetGamepadState(\(formatNumber(lx)),\(formatNumber(ly)),\(formatNumber(rx)),\(formatNumber(ry)),\(formatNumber(lt)),\(formatNumber(rt)),\(mask),\(connected ? "true" : "false"));"

        if includeMouseDelta, state.mouseDelta != .zero {
            let dx = sanitizeFinite(state.mouseDelta.x)
            let dy = sanitizeFinite(state.mouseDelta.y)
            if dx != 0 || dy != 0 {
                js += "window.__plyxInjectMouseDelta(\(formatNumber(dx)),\(formatNumber(dy)));"
            }
        }

        return js
    }

    private static func quantize(_ value: Float) -> Int {
        let rounded = (value * 10_000.0).rounded()
        return abs(rounded) < 0.1 ? 0 : Int(rounded)
    }

    private static func clampUnit(_ value: Float) -> Float {
        let clean = sanitizeFinite(value)
        return min(max(clean, -1.0), 1.0)
    }

    private static func clampTrigger(_ value: Float) -> Float {
        let clean = sanitizeFinite(value)
        return min(max(clean, 0.0), 1.0)
    }

    private static func sanitizeFinite(_ value: Float) -> Float {
        value.isFinite ? value : 0.0
    }

    private static func formatNumber(_ value: Float) -> String {
        let rounded = (value * 10_000.0).rounded() / 10_000.0
        if abs(rounded) < 1e-5 {
            return "0"
        }
        if rounded == rounded.rounded(), abs(rounded) < 1_000_000 {
            return String(Int(rounded))
        }
        return String(rounded)
    }
}
