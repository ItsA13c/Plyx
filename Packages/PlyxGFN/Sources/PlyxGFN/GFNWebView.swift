#if canImport(UIKit)
import Foundation
import GameController
import PlyxInputEngine
import SwiftUI
import UIKit
import WebKit

/// `WKWebView` subclass that prevents iOS UIKit / `UIFocusSystem` from turning physical `GCController`
/// presses into synthetic DOM keyboard/focus events during active GeForce NOW streaming.
private final class PlyxGFNWebView: WKWebView {
    var suppressControllerKeyEvents: Bool = false

    private var shouldSwallowPresses: Bool {
        suppressControllerKeyEvents
            && GCKeyboard.coalesced == nil
            && !GCController.controllers().isEmpty
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if shouldSwallowPresses { return }
        super.pressesBegan(presses, with: event)
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if shouldSwallowPresses { return }
        super.pressesChanged(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if shouldSwallowPresses { return }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if shouldSwallowPresses { return }
        super.pressesCancelled(presses, with: event)
    }
}

/// Manages the GeForce NOW `WKWebView`, persistent cookie session, injected bridges,
/// high-frequency input forwarding, and passive library discovery.
@MainActor
public final class GFNWebViewController: NSObject, WKNavigationDelegate, WKScriptMessageHandler, ObservableObject {
    public static let homeURL = URL(string: "https://play.geforcenow.com")!
    private static let libraryMessageHandlerName = "plyxGFNLibrary"
    private static let statsMessageHandlerName = "plyxGFNStats"

    @Published public private(set) var currentURL: URL?
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var streamStats: GFNStreamStats = GFNStreamStats()

    public let webView: WKWebView
    private let plyxWebView: PlyxGFNWebView

    public var onLibraryEntriesDiscovered: (([GFNCatalogEntry]) -> Void)?
    public var onURLChanged: ((URL?) -> Void)?
    public var onLoadingChanged: ((Bool) -> Void)?

    private var pendingAutoClickPlay: Bool = false
    private var isInputEvalInFlight: Bool = false
    private var queuedInputJS: String?
    private var lastSentGamepadPayload: GFNGamepadPayload?
    private var currentBrowserProfile: GFNBrowserProfile
    private var currentDisplayPreset: GFNDisplayPreset
    private var currentFillScreen: Bool = false
    private var currentCodecPreference: GFNVideoCodecPreference = .auto
    private var lastPointerLockAllowed: Bool?

    public init(
        browserProfile: GFNBrowserProfile = .desktopChrome,
        displayPreset: GFNDisplayPreset = .p1080,
        customUserAgent: String? = nil
    ) {
        self.currentDisplayPreset = displayPreset
        let effectiveProfile: GFNBrowserProfile = (displayPreset.requiresDesktopSpoof && browserProfile == .iOSStandalonePWA)
            ? .desktopChrome
            : browserProfile
        self.currentBrowserProfile = effectiveProfile

        let contentController = WKUserContentController()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences.preferredContentMode = effectiveProfile.prefersDesktopContentMode ? .desktop : .mobile

        let webView = PlyxGFNWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = customUserAgent ?? effectiveProfile.userAgent
        webView.isOpaque = true
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        self.plyxWebView = webView
        self.webView = webView

        super.init()

        installUserScripts(for: displayPreset, profile: effectiveProfile)
        contentController.add(WeakScriptMessageHandler(delegate: self), name: Self.libraryMessageHandlerName)
        contentController.add(WeakScriptMessageHandler(delegate: self), name: Self.statsMessageHandlerName)
        webView.navigationDelegate = self
    }

    private func installUserScripts(for preset: GFNDisplayPreset, profile: GFNBrowserProfile) {
        let ucc = webView.configuration.userContentController
        ucc.removeAllUserScripts()

        var bridgeScripts: [String] = []
        if let displayJS = GFNUserScripts.displayOverrideJS(for: preset, profile: profile) {
            // Desktop macOS Chrome/Safari spoof: install BEFORE other scripts and omit iOS PWA standalone shim.
            bridgeScripts.append(displayJS)
        } else {
            // Native iPhone mode: emulate iOS Home Screen standalone PWA to clear the iOS Add-to-Home-Screen gate.
            bridgeScripts.append(GFNUserScripts.standalonePWAShimJS)
        }
        bridgeScripts.append(contentsOf: [
            GFNUserScripts.webRTCMonitorJS(codecPreference: currentCodecPreference),
            GFNUserScripts.controllerInputIsolationJS,
            GFNUserScripts.inputChannelFilterJS,
            GFNUserScripts.gamepadBridgeJS,
            GFNUserScripts.pointerLockBridgeJS,
            GFNUserScripts.libraryObserverJS,
            GFNUserScripts.fillScreenJS(enabled: currentFillScreen)
        ])
        for source in bridgeScripts {
            let script = WKUserScript(
                source: source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
            ucc.addUserScript(script)
        }
    }

    public func setFillScreen(_ enabled: Bool) {
        currentFillScreen = enabled
        installUserScripts(for: currentDisplayPreset, profile: currentBrowserProfile)
        let js = GFNUserScripts.fillScreenJS(enabled: enabled)
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    public func setCodecPreference(_ preference: GFNVideoCodecPreference) {
        currentCodecPreference = preference
        installUserScripts(for: currentDisplayPreset, profile: currentBrowserProfile)
        webView.evaluateJavaScript("window.__plyxSetCodecPreference && window.__plyxSetCodecPreference('\(preference.rawValue)');", completionHandler: nil)
    }

    public func applyBrowserProfile(
        _ profile: GFNBrowserProfile,
        displayPreset: GFNDisplayPreset? = nil,
        codecPreference: GFNVideoCodecPreference? = nil
    ) {
        if let displayPreset {
            currentDisplayPreset = displayPreset
        }
        if let codecPreference {
            currentCodecPreference = codecPreference
        }
        let effectiveProfile: GFNBrowserProfile = (currentDisplayPreset.requiresDesktopSpoof && profile == .iOSStandalonePWA)
            ? .desktopChrome
            : profile
        currentBrowserProfile = effectiveProfile
        installUserScripts(for: currentDisplayPreset, profile: effectiveProfile)
        webView.configuration.defaultWebpagePreferences.preferredContentMode = effectiveProfile.prefersDesktopContentMode ? .desktop : .mobile
        webView.customUserAgent = effectiveProfile.userAgent
    }

    public func loadHome() {
        plyxWebView.suppressControllerKeyEvents = false
        webView.scrollView.bounces = true
        lastPointerLockAllowed = nil
        lastSentGamepadPayload = nil
        queuedInputJS = nil
        pendingAutoClickPlay = false
        streamStats = GFNStreamStats()
        webView.load(URLRequest(url: Self.homeURL))
    }

    public func loadGame(_ config: GFNLaunchConfiguration) {
        plyxWebView.suppressControllerKeyEvents = true
        webView.scrollView.bounces = false
        lastPointerLockAllowed = nil
        lastSentGamepadPayload = nil
        queuedInputJS = nil
        streamStats = GFNStreamStats()
        currentDisplayPreset = config.displayPreset
        currentFillScreen = config.fillScreen
        currentCodecPreference = config.codecPreference

        let effectiveProfile: GFNBrowserProfile
        if config.displayPreset.requiresDesktopSpoof {
            let ua = config.customUserAgent ?? GFNUserScripts.desktopChromeUserAgent
            if ua.contains("iPhone") {
                effectiveProfile = .desktopChrome
                webView.customUserAgent = GFNUserScripts.desktopChromeUserAgent
            } else if ua.contains("CrOS") {
                effectiveProfile = .chromeOS
                webView.customUserAgent = ua
            } else if ua.contains("Chrome/") {
                effectiveProfile = .desktopChrome
                webView.customUserAgent = ua
            } else {
                effectiveProfile = .desktopSafari
                webView.customUserAgent = ua
            }
            webView.configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        } else {
            effectiveProfile = .iOSStandalonePWA
            webView.configuration.defaultWebpagePreferences.preferredContentMode = .mobile
            webView.customUserAgent = config.customUserAgent ?? GFNUserScripts.iOSPWAUserAgent
        }
        currentBrowserProfile = effectiveProfile
        installUserScripts(for: config.displayPreset, profile: effectiveProfile)

        pendingAutoClickPlay = config.autoClickPlay
        guard let url = config.deepLinkURL else { return }
        webView.load(URLRequest(url: url))
    }

    public func pushInput(
        _ state: ProcessedInputState,
        outputMode: GyroOutputMode,
        controllerConnected: Bool
    ) {
        let allowMouseLock = (outputMode == .relativeMouse)
        var prefix = ""
        let pointerLockChanged = (lastPointerLockAllowed != allowMouseLock)
        if pointerLockChanged {
            lastPointerLockAllowed = allowMouseLock
            let hasHardwareKB = (GCKeyboard.coalesced != nil)
            prefix = "window.__plyxAllowHardwareKeyboard=\(hasHardwareKB ? "true" : "false");window.__plyxSetPointerLockEnabled&&window.__plyxSetPointerLockEnabled(\(allowMouseLock ? "true" : "false"));"
        }

        let payload = GFNButtonBitmask.quantizedPayload(
            for: state,
            connected: controllerConnected,
            includeMouseDelta: allowMouseLock
        )
        let hasMouseMotion = (payload.dx != 0 || payload.dy != 0)
        if !pointerLockChanged, !hasMouseMotion, payload == lastSentGamepadPayload {
            return
        }
        lastSentGamepadPayload = payload

        let js = prefix + GFNButtonBitmask.jsUpdateCall(
            for: state,
            connected: controllerConnected,
            includeMouseDelta: allowMouseLock
        )

        if isInputEvalInFlight {
            queuedInputJS = js
            return
        }

        evaluateInputScript(js)
    }

    public func triggerAutoClickPlay() {
        webView.evaluateJavaScript("window.__plyxStartAutoClickPlay && window.__plyxStartAutoClickPlay(20000);", completionHandler: nil)
    }

    private func evaluateInputScript(_ script: String) {
        isInputEvalInFlight = true
        webView.evaluateJavaScript(script) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isInputEvalInFlight = false
                if let next = self.queuedInputJS {
                    self.queuedInputJS = nil
                    self.evaluateInputScript(next)
                }
            }
        }
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        currentURL = webView.url
        onLoadingChanged?(true)
        onURLChanged?(webView.url)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        currentURL = webView.url
        // A new document re-runs the user scripts with default bridge state; force pushInput to re-sync
        // the pointer-lock / hardware-keyboard / gamepad state into it.
        lastPointerLockAllowed = nil
        lastSentGamepadPayload = nil
        onLoadingChanged?(false)
        onURLChanged?(webView.url)

        if pendingAutoClickPlay {
            // Note: /games?game-id=... redirects via JS to /mall/#/deeplink?game-id=..., so only start
            // the MutationObserver watcher once we've landed inside /mall/ (not on the intermediate redirect page).
            let currentPath = webView.url?.path ?? ""
            if currentPath.contains("/mall") {
                pendingAutoClickPlay = false
                triggerAutoClickPlay()
            }
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        onLoadingChanged?(false)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        onLoadingChanged?(false)
    }

    // MARK: - WKScriptMessageHandler

    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        if message.name == Self.statsMessageHandlerName {
            if let dict = message.body as? [String: Any] {
                let fps = (dict["fps"] as? NSNumber)?.doubleValue ?? 0
                let width = (dict["width"] as? NSNumber)?.intValue ?? 0
                let height = (dict["height"] as? NSNumber)?.intValue ?? 0
                let codec = dict["codec"] as? String ?? ""
                let decoderImpl = dict["decoderImpl"] as? String ?? ""
                let dropped = (dict["droppedFrames"] as? NSNumber)?.intValue ?? 0
                let rttMs = (dict["rttMs"] as? NSNumber)?.intValue ?? 0
                let nextStats = GFNStreamStats(
                    fps: fps,
                    width: width,
                    height: height,
                    codec: codec,
                    decoderImpl: decoderImpl,
                    droppedFrames: dropped,
                    rttMs: rttMs
                )
                if streamStats != nextStats {
                    streamStats = nextStats
                }
            }
            return
        }
        guard message.name == Self.libraryMessageHandlerName else { return }
        let entries = GFNCatalogClient.parseGraphQLLibraryPayload(message.body)
        if !entries.isEmpty {
            onLibraryEntriesDiscovered?(entries)
        }
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

/// SwiftUI wrapper around `GFNWebViewController.webView`.
public struct GFNWebView: UIViewRepresentable {
    @ObservedObject public var controller: GFNWebViewController

    public init(controller: GFNWebViewController) {
        self.controller = controller
    }

    public func makeUIView(context: Context) -> WKWebView {
        controller.webView
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif
