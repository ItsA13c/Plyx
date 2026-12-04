import CMoonlightCommon
import Foundation
import Security

/// HTTP/HTTPS control-plane client for Sunshine, Apollo, and NVIDIA GameStream hosts.
public final class MoonlightHTTPClient: Sendable {
    private let certificateStore: MoonlightCertificateStore
    private let session: URLSession
    private let delegate: SessionDelegate
    private let stateLock = NSLock()
    private let cachedHTTPSPorts: BoxedMap<Int>

    public init(certificateStore: MoonlightCertificateStore, timeoutInterval: TimeInterval = 15) {
        self.certificateStore = certificateStore
        self.delegate = SessionDelegate(certificateStore: certificateStore)
        self.cachedHTTPSPorts = BoxedMap<Int>()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeoutInterval
        // Must exceed the 300s PIN-entry wait used by Stage 1 /pair?phrase=getservercert.
        configuration.timeoutIntervalForResource = max(timeoutInterval * 2, 360)
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    public convenience init(timeoutInterval: TimeInterval = 15) throws {
        try self.init(certificateStore: MoonlightCertificateStore(), timeoutInterval: timeoutInterval)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Host Operations

    /// Queries `/serverinfo` over HTTP to inspect host capabilities, pairing state, and HTTPS port.
    public func fetchServerInfo(host: MoonlightHost) async throws -> MoonlightServerInfo {
        let url = try buildURL(
            scheme: "http",
            host: host.address,
            port: host.port > 0 ? host.port : 47989,
            path: "/serverinfo",
            queryItems: baseQueryItems()
        )
        let data = try await performGET(url: url)
        let info = try Self.parseServerInfoXML(data)
        cachedHTTPSPorts.set(info.httpsPort, forKey: host.address)
        return info
    }

    /// Queries `/applist` over HTTPS with client certificate authentication.
    public func fetchAppList(host: MoonlightHost) async throws -> [MoonlightApp] {
        let httpsPort = resolveHTTPSPort(for: host)
        let url = try buildURL(
            scheme: "https",
            host: host.address,
            port: httpsPort,
            path: "/applist",
            queryItems: baseQueryItems()
        )
        let data = try await performGET(url: url)
        return try Self.parseAppListXML(data)
    }

    /// Downloads box art (`AssetType=2&AssetIdx=0`) for `appId` over HTTPS.
    public func fetchAppAsset(host: MoonlightHost, appId: Int) async throws -> Data {
        let httpsPort = resolveHTTPSPort(for: host)
        var items = baseQueryItems()
        items.append(contentsOf: [
            URLQueryItem(name: "appid", value: String(appId)),
            URLQueryItem(name: "AssetType", value: "2"),
            URLQueryItem(name: "AssetIdx", value: "0")
        ])
        let url = try buildURL(
            scheme: "https",
            host: host.address,
            port: httpsPort,
            path: "/appasset",
            queryItems: items
        )
        return try await performGET(url: url)
    }

    /// Launches or resumes `appId` on `host` over HTTPS and returns the RTSP URL and remote-input AES key/IV.
    public func launchApp(
        host: MoonlightHost,
        appId: Int,
        settings: MoonlightStreamSettings,
        resume: Bool = false
    ) async throws -> MoonlightLaunchResult {
        let httpsPort = resolveHTTPSPort(for: host)
        let aesKey = MoonlightCertificateStore.randomBytes(count: 16)
        let rikeyId = UInt32.random(in: 1...UInt32(Int32.max))
        let aesIV = withUnsafeBytes(of: rikeyId.bigEndian) { Data($0) } + Data(repeating: 0, count: 12)

        let items = Self.buildLaunchQueryItems(
            baseItems: baseQueryItems(),
            appId: appId,
            settings: settings,
            aesKey: aesKey,
            rikeyId: rikeyId
        )

        let url = try buildURL(
            scheme: "https",
            host: host.address,
            port: httpsPort,
            path: resume ? "/resume" : "/launch",
            queryItems: items
        )
        let data = try await performGET(url: url, timeoutInterval: 60)
        let sessionURL = try Self.parseLaunchSessionURL(data)

        return MoonlightLaunchResult(
            rtspSessionURL: sessionURL,
            aesKey: aesKey,
            aesIV: aesIV,
            rikeyId: rikeyId
        )
    }

    /// Builds the `/launch` and `/resume` query parameter list, including `localAudioPlayMode`, `gcmap`,
    /// and `moonlight-common-c`'s `LiGetLaunchUrlQueryParameters()` (`corever=1`).
    public static func buildLaunchQueryItems(
        baseItems: [URLQueryItem],
        appId: Int,
        settings: MoonlightStreamSettings,
        aesKey: Data,
        rikeyId: UInt32
    ) -> [URLQueryItem] {
        var items = baseItems
        items.append(contentsOf: [
            URLQueryItem(name: "appid", value: String(appId)),
            URLQueryItem(name: "mode", value: "\(settings.width)x\(settings.height)x\(settings.fps)"),
            URLQueryItem(name: "additionalStates", value: "1"),
            URLQueryItem(name: "sops", value: "0"),
            URLQueryItem(name: "rikey", value: MoonlightCertificateStore.hexString(from: aesKey)),
            URLQueryItem(name: "rikeyid", value: String(rikeyId)),
            URLQueryItem(name: "localAudioPlayMode", value: "0"),
            URLQueryItem(name: "surroundAudioInfo", value: "196610"),
            URLQueryItem(name: "remoteControllersBitmap", value: "1"),
            URLQueryItem(name: "gcmap", value: "1"),
            URLQueryItem(name: "hdrMode", value: settings.enableHDR ? "1" : "0")
        ])

        if let rawExt = LiGetLaunchUrlQueryParameters() {
            let extString = String(cString: rawExt)
            for pair in extString.split(separator: "&") where !pair.isEmpty {
                let parts = pair.split(separator: "=", maxSplits: 1)
                let name = String(parts[0])
                let value = parts.count > 1 ? String(parts[1]) : ""
                if !items.contains(where: { $0.name == name }) {
                    items.append(URLQueryItem(name: name, value: value))
                }
            }
        }

        return items
    }

    /// Cancels the active streaming session on `host` via HTTPS `/cancel`.
    public func cancelSession(host: MoonlightHost) async throws {
        let httpsPort = resolveHTTPSPort(for: host)
        let url = try buildURL(
            scheme: "https",
            host: host.address,
            port: httpsPort,
            path: "/cancel",
            queryItems: baseQueryItems()
        )
        let data = try await performGET(url: url)
        let root = try Self.parseSimpleXMLRoot(data)
        if let statusCode = root.statusCode, statusCode != 200 {
            throw MoonlightError.httpError(statusCode)
        }
    }

    // MARK: - Internal Transport Helpers

    func performGET(
        url: URL,
        pinnedServerCertificatePEM: Data? = nil,
        timeoutInterval: TimeInterval? = nil
    ) async throws -> Data {
        if let pinnedServerCertificatePEM,
           let host = url.host,
           let der = try? MoonlightCertificateStore.decodePEM(pinnedServerCertificatePEM) {
            delegate.setPinnedCertificateDER(der, forHost: host)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let timeoutInterval {
            request.timeoutInterval = timeoutInterval
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .timedOut, .notConnectedToInternet:
                throw MoonlightError.hostUnreachable
            default:
                throw MoonlightError.httpError(urlError.errorCode)
            }
        } catch {
            throw MoonlightError.hostUnreachable
        }

        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            throw MoonlightError.httpError(httpResponse.statusCode)
        }
        return data
    }

    func resolveHTTPSPort(for host: MoonlightHost) -> Int {
        if let cached = cachedHTTPSPorts.get(forKey: host.address), cached > 0 {
            return cached
        }
        // Standard Sunshine/GameStream HTTPS port is always HTTP port - 5 (47989 -> 47984).
        if host.port > 5 {
            return host.port - 5
        }
        return 47984
    }

    func buildURL(
        scheme: String,
        host: String,
        port: Int,
        path: String,
        queryItems: [URLQueryItem]
    ) throws -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = path
        components.queryItems = queryItems
        guard let url = components.url else {
            throw MoonlightError.invalidURL
        }
        return url
    }

    func baseQueryItems() -> [URLQueryItem] {
        [
            URLQueryItem(name: "uniqueid", value: certificateStore.uniqueID),
            URLQueryItem(name: "uuid", value: UUID().uuidString.lowercased())
        ]
    }

    // MARK: - Pure Static XML Parsers (100% Offline Testable)

    /// Parses a GameStream / Sunshine `/serverinfo` XML payload.
    public static func parseServerInfoXML(_ data: Data) throws -> MoonlightServerInfo {
        let parsed = try parseSimpleXMLRoot(data)
        if let statusCode = parsed.statusCode, statusCode != 200 {
            throw MoonlightError.httpError(statusCode)
        }

        let fields = parsed.elements
        guard let hostname = fields["hostname"], !hostname.isEmpty,
              let uniqueID = fields["uniqueid"], !uniqueID.isEmpty,
              let appVersion = fields["appversion"], !appVersion.isEmpty else {
            throw MoonlightError.xmlParseFailed
        }

        let gfeVersion = fields["GfeVersion"] ?? ""
        let httpsPort = fields["HttpsPort"].flatMap(Int.init) ?? 47984
        let pairStatus = fields["PairStatus"] == "1" || fields["PairStatus"]?.lowercased() == "true"
        let currentGame = fields["currentgame"].flatMap(Int.init) ?? 0
        let state = fields["state"] ?? ""
        let serverCodecModeSupport = fields["ServerCodecModeSupport"].flatMap(Int.init) ?? 0
        let isSunshine = appVersion.hasSuffix(".-1")
            || state.uppercased().contains("SUNSHINE")
            || gfeVersion.isEmpty

        return MoonlightServerInfo(
            hostname: hostname,
            uniqueID: uniqueID,
            appVersion: appVersion,
            gfeVersion: gfeVersion,
            httpsPort: httpsPort,
            pairStatus: pairStatus,
            currentGame: currentGame,
            isSunshine: isSunshine,
            serverCodecModeSupport: serverCodecModeSupport
        )
    }

    /// Parses a GameStream / Sunshine `/applist` XML payload.
    public static func parseAppListXML(_ data: Data) throws -> [MoonlightApp] {
        guard !data.isEmpty else {
            throw MoonlightError.xmlParseFailed
        }
        let delegate = AppListXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), delegate.sawRoot else {
            throw MoonlightError.xmlParseFailed
        }
        if let statusCode = delegate.statusCode, statusCode != 200 {
            throw MoonlightError.httpError(statusCode)
        }
        return delegate.apps
    }

    /// Parses `<sessionUrl0>` from a GameStream / Sunshine `/launch` or `/resume` XML payload.
    public static func parseLaunchSessionURL(_ data: Data) throws -> String {
        let parsed = try parseSimpleXMLRoot(data)
        if let statusCode = parsed.statusCode, statusCode != 200 {
            throw MoonlightError.httpError(statusCode)
        }
        guard let sessionURL = parsed.elements["sessionUrl0"], !sessionURL.isEmpty else {
            throw MoonlightError.xmlParseFailed
        }
        return sessionURL
    }

    static func parseSimpleXMLRoot(_ data: Data) throws -> SimpleXMLRoot {
        guard !data.isEmpty else {
            throw MoonlightError.xmlParseFailed
        }
        let delegate = SimpleXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), delegate.sawRoot else {
            throw MoonlightError.xmlParseFailed
        }
        return SimpleXMLRoot(statusCode: delegate.statusCode, elements: delegate.elements)
    }
}

// MARK: - Supporting Types

struct SimpleXMLRoot {
    let statusCode: Int?
    let elements: [String: String]
}

private final class BoxedMap<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Value] = [:]

    func get(forKey key: String) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func set(_ value: Value, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = value
    }
}

private final class SessionDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let certificateStore: MoonlightCertificateStore
    private let lock = NSLock()
    private var pinnedCertDERByHost: [String: Data] = [:]

    init(certificateStore: MoonlightCertificateStore) {
        self.certificateStore = certificateStore
    }

    func setPinnedCertificateDER(_ der: Data, forHost host: String) {
        lock.lock()
        defer { lock.unlock() }
        pinnedCertDERByHost[host] = der
    }

    private func pinnedCertificateDER(forHost host: String) -> Data? {
        lock.lock()
        let cached = pinnedCertDERByHost[host]
        lock.unlock()
        if let cached {
            return cached
        }
        if let pem = certificateStore.pairedHostCertificate(for: host),
           let der = try? MoonlightCertificateStore.decodePEM(pem) {
            setPinnedCertificateDER(der, forHost: host)
            return der
        }
        return nil
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let authMethod = challenge.protectionSpace.authenticationMethod

        if authMethod == NSURLAuthenticationMethodServerTrust {
            guard let serverTrust = challenge.protectionSpace.serverTrust else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }

            let host = challenge.protectionSpace.host
            if let pinnedDER = pinnedCertificateDER(forHost: host) {
                let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate]
                guard let leaf = chain?.first else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                    return
                }
                let leafDER = SecCertificateCopyData(leaf) as Data
                guard leafDER == pinnedDER else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                    return
                }
            }

            completionHandler(.useCredential, URLCredential(trust: serverTrust))
            return
        }

        if authMethod == NSURLAuthenticationMethodClientCertificate {
            if let identity = try? certificateStore.createClientIdentity() {
                completionHandler(
                    .useCredential,
                    URLCredential(identity: identity, certificates: nil, persistence: .forSession)
                )
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }
}

private final class SimpleXMLDelegate: NSObject, XMLParserDelegate {
    var sawRoot = false
    var statusCode: Int?
    var elements: [String: String] = [:]

    private var currentElement: String?
    private var currentText = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        if elementName == "root" {
            sawRoot = true
            if let rawStatus = attributeDict["status_code"] {
                statusCode = Int(rawStatus)
            }
            currentElement = nil
        } else {
            currentElement = elementName
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentElement != nil {
            currentText.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == currentElement {
            elements[elementName] = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            currentElement = nil
            currentText = ""
        }
    }
}

private final class AppListXMLDelegate: NSObject, XMLParserDelegate {
    var sawRoot = false
    var statusCode: Int?
    var apps: [MoonlightApp] = []

    private var insideApp = false
    private var currentID: Int?
    private var currentTitle: String?
    private var currentIsHDR = false
    private var currentField: String?
    private var currentText = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        if elementName == "root" {
            sawRoot = true
            if let rawStatus = attributeDict["status_code"] {
                statusCode = Int(rawStatus)
            }
        } else if elementName == "App" {
            insideApp = true
            currentID = nil
            currentTitle = nil
            currentIsHDR = false
        } else if insideApp {
            currentField = elementName
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideApp, currentField != nil {
            currentText.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == "App" {
            if let id = currentID, let title = currentTitle, !title.isEmpty {
                apps.append(MoonlightApp(id: id, title: title, isHDRSupported: currentIsHDR))
            }
            insideApp = false
            currentField = nil
            currentText = ""
            return
        }

        if insideApp, elementName == currentField {
            let value = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "ID":
                currentID = Int(value)
            case "AppTitle":
                currentTitle = value
            case "IsHdrSupported":
                currentIsHDR = (value == "1" || value.lowercased() == "true")
            default:
                break
            }
            currentField = nil
            currentText = ""
        }
    }
}
