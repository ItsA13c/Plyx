import Foundation
import Network

/// Discovers Sunshine / Apollo / GameStream hosts on the local network via mDNS (`_nvstream._tcp`).
public final class MoonlightHostDiscovery: @unchecked Sendable {
    public var onHostsUpdated: (([MoonlightHost]) -> Void)?

    private let queue = DispatchQueue(label: "com.plyx.moonlight.discovery")
    private var browser: NWBrowser?
    private var probeConnections: [NWEndpoint: NWConnection] = [:]
    private var hostsByEndpoint: [NWEndpoint: MoonlightHost] = [:]
    private var isRunning = false

    public init() {}

    deinit {
        stop()
    }

    /// Starts browsing for `_nvstream._tcp` services on `local.` and resolving each host's IPv4 address.
    public func start() {
        queue.async { [weak self] in
            guard let self, !self.isRunning else { return }
            self.isRunning = true

            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = false
            let browser = NWBrowser(for: .bonjour(type: "_nvstream._tcp", domain: "local."), using: parameters)
            self.browser = browser

            browser.browseResultsChangedHandler = { [weak self] results, _ in
                self?.handleBrowseResults(results)
            }

            browser.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    self?.stopInternal()
                }
            }

            browser.start(queue: self.queue)
        }
    }

    /// Stops browsing and cancels any active endpoint resolution probes.
    public func stop() {
        queue.async { [weak self] in
            self?.stopInternal()
        }
    }

    // MARK: - Internal Resolution (on `queue`)

    private func stopInternal() {
        isRunning = false
        browser?.cancel()
        browser = nil
        for connection in probeConnections.values {
            connection.cancel()
        }
        probeConnections.removeAll()
        hostsByEndpoint.removeAll()
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        guard isRunning else { return }

        let activeEndpoints = Set(results.map(\.endpoint))
        var changed = false

        // Remove hosts that disappeared from mDNS
        for existingEndpoint in Array(hostsByEndpoint.keys) where !activeEndpoints.contains(existingEndpoint) {
            hostsByEndpoint.removeValue(forKey: existingEndpoint)
            changed = true
        }
        for existingEndpoint in Array(probeConnections.keys) where !activeEndpoints.contains(existingEndpoint) {
            probeConnections[existingEndpoint]?.cancel()
            probeConnections.removeValue(forKey: existingEndpoint)
        }

        // Resolve newly discovered endpoints
        for result in results {
            let endpoint = result.endpoint
            if hostsByEndpoint[endpoint] != nil || probeConnections[endpoint] != nil {
                continue
            }
            resolveEndpoint(endpoint)
        }

        if changed {
            emitHosts()
        }
    }

    private func resolveEndpoint(_ endpoint: NWEndpoint) {
        let displayName: String
        switch endpoint {
        case .service(let name, _, _, _):
            displayName = name
        case .hostPort(let host, _):
            displayName = Self.formatHost(host)
        default:
            displayName = "GameStream Host"
        }

        let parameters = NWParameters.tcp
        if let ipOptions = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ipOptions.version = .v4
        }

        let connection = NWConnection(to: endpoint, using: parameters)
        probeConnections[endpoint] = connection

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let remoteEndpoint = connection.currentPath?.remoteEndpoint,
                   case .hostPort(let nwHost, let nwPort) = remoteEndpoint {
                    let ipAddress = Self.formatHost(nwHost)
                    let port = nwPort.rawValue > 0 ? Int(nwPort.rawValue) : 47989
                    let stableID = "\(displayName)@\(ipAddress):\(port)"
                    let host = MoonlightHost(
                        id: stableID,
                        name: displayName,
                        address: ipAddress,
                        port: port,
                        isPaired: false
                    )
                    self.hostsByEndpoint[endpoint] = host
                    self.emitHosts()
                }
                connection.cancel()
                self.probeConnections.removeValue(forKey: endpoint)

            case .failed, .cancelled:
                self.probeConnections.removeValue(forKey: endpoint)

            default:
                break
            }
        }

        connection.start(queue: queue)
    }

    private func emitHosts() {
        let sortedHosts = hostsByEndpoint.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        onHostsUpdated?(sortedHosts)
    }

    private static func formatHost(_ host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let address):
            let bytes = [UInt8](address.rawValue)
            if bytes.count == 4 {
                return "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])"
            }
            return stripInterfaceScope("\(address)")
        case .ipv6(let address):
            return stripInterfaceScope("\(address)")
        case .name(let name, _):
            return name
        @unknown default:
            return "\(host)"
        }
    }

    private static func stripInterfaceScope(_ raw: String) -> String {
        if let percentIndex = raw.firstIndex(of: "%") {
            return String(raw[..<percentIndex])
        }
        return raw
    }
}
