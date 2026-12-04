import Foundation
import PlyxInputEngine

public struct InputProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    /// Only the Standard profile is built in. It can be edited and reset, never deleted.
    public var isBuiltIn: Bool
    public var config: InputEngineConfig
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        summary: String = "",
        isBuiltIn: Bool = false,
        config: InputEngineConfig = .standard,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.isBuiltIn = isBuiltIn
        self.config = config
        self.updatedAt = Date(timeIntervalSince1970: floor(updatedAt.timeIntervalSince1970))
    }

    public static let standardID = "standard"

    /// The stock plain controller: every input passes straight through, gyro off.
    public static var stockStandard: InputProfile {
        InputProfile(
            id: standardID,
            name: "Standard",
            summary: "Plain controller. Every input passes straight through; gyro off.",
            isBuiltIn: true,
            config: .standard,
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    public var isStandard: Bool { id == Self.standardID }

    /// Short human description of what differs from a plain controller.
    public var changeSummary: String {
        var parts: [String] = []
        let remaps = config.bindings.overrides.filter { !$0.value.isGyroAction }.count
        if remaps > 0 { parts.append("\(remaps) remap\(remaps == 1 ? "" : "s")") }
        if !config.sticks.isStandard { parts.append("sticks changed") }
        if config.gyroEnabled {
            var gyroOn: [String] = []
            if config.twoStageTrigger.enabled {
                gyroOn.append("\(config.twoStageTrigger.trigger == .left ? "LT" : "RT") soft-pull")
            }
            for (control, target) in config.bindings.overrides.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                switch target {
                case .gyroHold: gyroOn.append("hold \(control.shortName)")
                case .gyroToggle: gyroOn.append("toggle \(control.shortName)")
                default: break
                }
            }
            parts.append(gyroOn.isEmpty ? "gyro always on" : "gyro on " + gyroOn.joined(separator: ", "))
        }
        return parts.isEmpty ? "Plain controller" : parts.joined(separator: " · ")
    }
}

/// How a game picks its controls.
public enum GameProfileAssignment: Equatable, Sendable {
    /// Points at a shared profile in the library (e.g. "FPS"). Edits to that profile apply here too.
    case linked(profileID: String)
    /// A profile that belongs to this game only.
    case own(InputProfile)
}
