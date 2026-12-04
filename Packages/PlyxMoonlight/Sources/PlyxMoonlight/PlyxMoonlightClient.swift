import Foundation
import PlyxInputEngine

/// Phase 1 scaffold for Moonlight / Sunshine native client (full moonlight-common-c integration in Phase 3).
public struct MoonlightHost: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var address: String
    public var port: Int
    public var isPaired: Bool

    public init(id: String = UUID().uuidString, name: String, address: String, port: Int = 47989, isPaired: Bool = false) {
        self.id = id
        self.name = name
        self.address = address
        self.port = port
        self.isPaired = isPaired
    }
}

public struct MoonlightStreamSettings: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var fps: Int
    public var bitrateKbps: Int
    public var enableHDR: Bool
    public var matchDeviceNativeDisplay: Bool

    public init(
        width: Int = 2556,
        height: Int = 1179,
        fps: Int = 120,
        bitrateKbps: Int = 45_000,
        enableHDR: Bool = true,
        matchDeviceNativeDisplay: Bool = true
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateKbps = bitrateKbps
        self.enableHDR = enableHDR
        self.matchDeviceNativeDisplay = matchDeviceNativeDisplay
    }
}
