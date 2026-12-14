import Foundation
import Observation
import GameController
import CoreMotion
import SwiftUI
import UIKit
import PlyxInputEngine

public enum ControllerNavEvent: Equatable, Sendable {
    case left
    case right
    case up
    case down
    case confirm
    case back
    case filterPrev
    case filterNext
    case secondaryAction
    case tertiaryAction
    case menu
}

public enum HomeButtonRoutingStatus: Equatable, Sendable {
    case noController
    case deferredToApp
    case claimedBySystem
    case unavailable

    var summaryText: String {
        switch self {
        case .noController: return "No controller connected"
        case .deferredToApp: return "Routed to Plyx"
        case .claimedBySystem: return "Intercepted by iOS shortcut"
        case .unavailable: return "System gesture hint applied"
        }
    }
}

@Observable
@MainActor
final class HardwareInputManager {
    private(set) var connectedControllerName: String?
    private(set) var isControllerConnected: Bool = false
    private(set) var isMotionActive: Bool = false
    private(set) var currentOrientation: DeviceOrientationMode = .landscapeRight
    private(set) var isGyroActive: Bool = false
    private(set) var homeButtonRoutingStatus: HomeButtonRoutingStatus = .noController

    private(set) var rawSnapshot: RawControllerSnapshot = .neutral
    private(set) var latestIMU: IMUSample = .still
    private(set) var processedState: ProcessedInputState = .neutral

    /// Simulator / touch-testing overrides for testing without a physical controller
    var simulatedLeftTrigger: Float?
    var simulatedRightStick: Vec2?
    var simulatedGyro2D: Vec2?

    /// On-screen controller state while any of its controls is touched (nil = idle).
    /// Merged into the physical controller every tick.
    @ObservationIgnored var touchControllerSnapshot: RawControllerSnapshot?
    /// The on-screen controller is on screen, so the stream should see a gamepad.
    @ObservationIgnored var isTouchControllerShown: Bool = false

    /// When true, controller inputs are routed exclusively to the active stream (plus the HUD chord).
    var isStreamingActive: Bool = false

    /// When true (e.g. In-Stream Tuning HUD open), routes controller inputs to UI navigation
    /// instead of forwarding them to the game stream.
    var isOverlayMenuActive: Bool = false

    /// True while the stream's software keyboard is up: B hides it instead of reaching the game.
    var isStreamKeyboardActive: Bool = false
    var onStreamKeyboardDismiss: (() -> Void)?
    /// Keeps B away from the game until it's released after hiding the keyboard.
    @ObservationIgnored private var suppressBUntilRelease = false

    /// Becomes true when a hardware controller is connected or a gamepad nav event is received,
    /// enabling visible focus highlights on interactive menu controls.
    private(set) var isControllerNavigating: Bool = false

    var onNavEvent: ((ControllerNavEvent) -> Void)?
    var onProcessedInput: ((ProcessedInputState, Bool) -> Void)?
    var onToggleStreamHUD: (() -> Void)?

    private struct NavHandlerEntry {
        let id: UUID
        let handler: (ControllerNavEvent) -> Bool
    }

    private var navHandlerStack: [NavHandlerEntry] = []

    func pushNavHandler(_ handler: @escaping (ControllerNavEvent) -> Bool) -> UUID {
        let id = UUID()
        navHandlerStack.append(NavHandlerEntry(id: id, handler: handler))
        return id
    }

    func popNavHandler(id: UUID) {
        navHandlerStack.removeAll { $0.id == id }
    }

    private func dispatchNavEvent(_ event: ControllerNavEvent) {
        isControllerNavigating = true
        for entry in navHandlerStack.reversed() {
            if entry.handler(event) {
                return
            }
        }
        onNavEvent?(event)
    }

    private let engine = UnifiedInputEngine()
    private let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.plyx.coremotion"
        q.qualityOfService = .userInteractive
        q.maxConcurrentOperationCount = 1
        return q
    }()

    private let imuLock = NSLock()
    private var bufferedIMU: IMUSample = .still

    private var displayLink: CADisplayLink?
    private var previousButtons: Set<GamepadButton> = []
    private var lastNavDirection: ControllerNavEvent?
    private var navDirectionHoldStart: TimeInterval = 0
    private var lastNavRepeatTime: TimeInterval = 0
    private var hudChordHoldStart: TimeInterval?
    private var hudChordDidFire: Bool = false
    private var homeButtonHeldFromHandler: Bool = false
    private var homeButtonLatchUntil: TimeInterval = 0
    @ObservationIgnored private var homeSettingsManagerBox: AnyObject?
    @ObservationIgnored private var homeSettingsObserveTask: Task<Void, Never>?

    private let softDetentHaptic = UIImpactFeedbackGenerator(style: .light)
    private let fullDetentHaptic = UIImpactFeedbackGenerator(style: .heavy)
    private let releaseDetentHaptic = UIImpactFeedbackGenerator(style: .soft)
    private let rumbleFallbackHaptic = UIImpactFeedbackGenerator(style: .medium)
    private var lastRumbleHapticTime: TimeInterval = 0

    var engineConfig: InputEngineConfig {
        get { engine.config }
        set { engine.config = newValue }
    }

    init() {
        setupControllerObservers()
        refreshConnectedController()
    }

    func start() {
        softDetentHaptic.prepare()
        fullDetentHaptic.prepare()
        releaseDetentHaptic.prepare()
        startMotionUpdates()
        startDisplayLink()
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        motionManager.stopDeviceMotionUpdates()
        isMotionActive = false
    }

    func recalibrateZeroDrift() {
        let sample = readBufferedIMU()
        engine.recalibrateNow(using: sample)
    }

    func resetEngineState() {
        engine.resetState()
        homeButtonHeldFromHandler = false
        homeButtonLatchUntil = 0
        if isGyroActive {
            isGyroActive = false
        }
    }

    /// Triggers a brief synthetic Xbox/Guide button press pulse (used as an accessible fallback in the stream HUD).
    func sendSyntheticGuidePulse() {
        homeButtonLatchUntil = max(homeButtonLatchUntil, CACurrentMediaTime() + 0.12)
    }

    /// Opens the iOS Game Controller Home Button settings page on iOS 27+ (or app settings fallback).
    func openHomeButtonSettings() {
#if !PLYX_NO_IOS27_SDK
        if #available(iOS 27.0, *), !GCController.controllers().isEmpty {
            let manager = ensureHomeButtonSettingsManager()
            do {
                try manager.openControllerHomeButtonSettings(for: .customizeInAppAction)
                return
            } catch {}
        }
#endif
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// Forwards Moonlight host rumble to iPhone Taptic Engine fallback (throttled for smooth tactile pulse)
    /// when a telescopic controller lacks physical rumble motors.
    func triggerHostRumble(lowFrequencyMotor: UInt16, highFrequencyMotor: UInt16, tapticFallbackEnabled: Bool = true) {
        guard tapticFallbackEnabled else { return }
        let peak = max(lowFrequencyMotor, highFrequencyMotor)
        guard peak > 1200 else { return }
        let now = CACurrentMediaTime()
        guard now - lastRumbleHapticTime >= 0.06 else { return }
        lastRumbleHapticTime = now
        let intensity = min(1.0, max(0.25, CGFloat(peak) / CGFloat(UInt16.max)))
        rumbleFallbackHaptic.impactOccurred(intensity: intensity)
    }

    private func setupControllerObservers() {
        let notifications: [Notification.Name] = [
            .GCControllerDidConnect,
            .GCControllerDidDisconnect,
            .GCControllerDidBecomeCurrent,
            .GCControllerUserCustomizationsDidChange,
            UIApplication.didBecomeActiveNotification
        ]
        for name in notifications {
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshConnectedController()
                }
            }
        }
        GCController.startWirelessControllerDiscovery(completionHandler: nil)
    }

    private func refreshConnectedController() {
        for controller in GCController.controllers() {
            configureController(controller)
        }

        let controller = activeExtendedController()
        if let controller, controller.extendedGamepad != nil {
            isControllerConnected = true
            isControllerNavigating = true
            connectedControllerName = controller.vendorName ?? "Extended Controller"
            refreshHomeButtonSettings()
        } else {
            isControllerConnected = false
            connectedControllerName = nil
            homeButtonHeldFromHandler = false
            homeButtonLatchUntil = 0
            homeButtonRoutingStatus = .noController
            homeSettingsObserveTask?.cancel()
            homeSettingsObserveTask = nil
        }
    }

    private func configureController(_ controller: GCController) {
        controller.handlerQueue = .main

        // Request iOS to deliver Home / Xbox / Guide, Share, and Options presses directly to the app
        // instead of holding/intercepting them for system overlays or screenshot gestures.
        let profile = controller.physicalInputProfile
        if let homeElement = profile.buttons[GCInputButtonHome] {
            homeElement.preferredSystemGestureState = .disabled
            attachHomeButtonHandler(homeElement)
        }
        if let shareElement = profile.buttons[GCInputButtonShare] {
            shareElement.preferredSystemGestureState = .disabled
        }
        if let optionsElement = profile.buttons[GCInputButtonOptions] {
            optionsElement.preferredSystemGestureState = .disabled
        }

        if let gamepad = controller.extendedGamepad {
            gamepad.valueChangedHandler = { _, _ in }
            if let buttonHome = gamepad.buttonHome {
                buttonHome.preferredSystemGestureState = .disabled
                attachHomeButtonHandler(buttonHome)
            }
            gamepad.buttonOptions?.preferredSystemGestureState = .disabled
        }
    }

    private func attachHomeButtonHandler(_ button: GCControllerButtonInput) {
        button.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.homeButtonHeldFromHandler = pressed
                if pressed {
                    self.homeButtonLatchUntil = max(self.homeButtonLatchUntil, CACurrentMediaTime() + 0.08)
                }
            }
        }
    }

#if !PLYX_NO_IOS27_SDK
    @available(iOS 27.0, *)
    private func ensureHomeButtonSettingsManager() -> GCControllerHomeButtonSettingsManager {
        if let existing = homeSettingsManagerBox as? GCControllerHomeButtonSettingsManager {
            return existing
        }
        let manager = GCControllerHomeButtonSettingsManager()
        homeSettingsManagerBox = manager
        return manager
    }
#endif

    private func refreshHomeButtonSettings() {
        guard !GCController.controllers().isEmpty else {
            homeButtonRoutingStatus = .noController
            return
        }
#if !PLYX_NO_IOS27_SDK
        if #available(iOS 27.0, *) {
            let manager = ensureHomeButtonSettingsManager()
            do {
                let status = try manager.controllerHomeButtonInAppAction
                switch status.action {
                case .defer:
                    homeButtonRoutingStatus = .deferredToApp
                case .systemDefault:
                    homeButtonRoutingStatus = .claimedBySystem
                case .unavailable:
                    homeButtonRoutingStatus = .unavailable
                @unknown default:
                    homeButtonRoutingStatus = .unavailable
                }
            } catch {
                homeButtonRoutingStatus = .unavailable
            }

            if homeSettingsObserveTask == nil {
                homeSettingsObserveTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    let mgr = self.ensureHomeButtonSettingsManager()
                    for await _ in mgr.settingsUpdates {
                        if Task.isCancelled { break }
                        self.refreshHomeButtonSettings()
                    }
                }
            }
        } else {
            homeButtonRoutingStatus = .unavailable
        }
#else
        homeButtonRoutingStatus = .unavailable
#endif
    }

    private func activeExtendedController() -> GCController? {
        if let current = GCController.current, current.extendedGamepad != nil {
            return current
        }
        return GCController.controllers().first(where: { $0.extendedGamepad != nil })
    }

    private func startMotionUpdates() {
        guard motionManager.isDeviceMotionAvailable else {
            isMotionActive = false
            return
        }
        motionManager.deviceMotionUpdateInterval = 1.0 / 120.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let sample = IMUSample(
                rotationRate: Vec3(
                    x: Float(motion.rotationRate.x),
                    y: Float(motion.rotationRate.y),
                    z: Float(motion.rotationRate.z)
                ),
                gravity: Vec3(
                    x: Float(motion.gravity.x),
                    y: Float(motion.gravity.y),
                    z: Float(motion.gravity.z)
                ),
                userAcceleration: Vec3(
                    x: Float(motion.userAcceleration.x),
                    y: Float(motion.userAcceleration.y),
                    z: Float(motion.userAcceleration.z)
                ),
                orientation: .landscapeRight,
                deltaTime: 1.0 / 120.0
            )
            self.imuLock.lock()
            self.bufferedIMU = sample
            self.imuLock.unlock()
        }
        isMotionActive = true
    }

    private func readBufferedIMU() -> IMUSample {
        imuLock.lock()
        var sample = bufferedIMU
        imuLock.unlock()
        sample.orientation = currentOrientation
        return sample
    }

    private func startDisplayLink() {
        displayLink?.invalidate()
        let link = CADisplayLink(target: DisplayLinkProxy { [weak self] dt in
            MainActor.assumeIsolated {
                self?.tick(deltaTime: dt)
            }
        }, selector: #selector(DisplayLinkProxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func detectOrientation() -> DeviceOrientationMode {
        let interfaceOrientation = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.interfaceOrientation
        if interfaceOrientation == .landscapeLeft {
            return .landscapeLeft
        }
        return .landscapeRight
    }

    private func tick(deltaTime: Float) {
        let nextOrientation = detectOrientation()
        if currentOrientation != nextOrientation {
            currentOrientation = nextOrientation
        }

        var snapshot = capturePhysicalController()
        if let touch = touchControllerSnapshot {
            snapshot = snapshot.merged(with: touch)
        }
        if let simLT = simulatedLeftTrigger {
            snapshot.leftTrigger = simLT
        }
        if let simRS = simulatedRightStick {
            snapshot.rightStick = simRS
        }
        filterKeyboardDismissButton(&snapshot)

        var imu = readBufferedIMU()
        imu.deltaTime = max(1.0 / 240.0, min(deltaTime, 1.0 / 30.0))
        if let simGyro = simulatedGyro2D {
            // Map simulated 2D tilt onto rotation rate matching landscapeRight Player Space
            imu.rotationRate = Vec3(x: -simGyro.y * 2.5, y: 0, z: -simGyro.x * 2.5)
            imu.gravity = Vec3(x: 0, y: 0, z: -1)
        }

        rawSnapshot = snapshot
        latestIMU = imu

        let result = engine.process(controller: snapshot, imu: imu)
        processedState = result
        if isGyroActive != result.gyroActive {
            isGyroActive = result.gyroActive
        }

        if let detent = result.detentEvent {
            triggerDetentHaptic(detent)
        }

        if isStreamingActive {
            checkStreamHUDChord(from: snapshot)
            if isOverlayMenuActive {
                emitNavigationEvents(from: snapshot)
            } else {
                previousButtons = snapshot.pressedButtons
                lastNavDirection = nil
                onProcessedInput?(result, isControllerConnected || isTouchControllerShown || simulatedLeftTrigger != nil || simulatedGyro2D != nil)
            }
        } else {
            emitNavigationEvents(from: snapshot)
        }
    }

    private func filterKeyboardDismissButton(_ snapshot: inout RawControllerSnapshot) {
        guard snapshot.pressedButtons.contains(.b) else {
            suppressBUntilRelease = false
            return
        }
        if isStreamingActive && isStreamKeyboardActive && !isOverlayMenuActive && !suppressBUntilRelease {
            suppressBUntilRelease = true
            onStreamKeyboardDismiss?()
        }
        if suppressBUntilRelease {
            snapshot.pressedButtons.remove(.b)
        }
    }

    private func checkStreamHUDChord(from snapshot: RawControllerSnapshot) {
        let chordHeld = snapshot.pressedButtons.contains(.menu) && snapshot.pressedButtons.contains(.options)
        if chordHeld {
            if let start = hudChordHoldStart {
                if !hudChordDidFire && (snapshot.timestamp - start) >= 0.6 {
                    hudChordDidFire = true
                    onToggleStreamHUD?()
                }
            } else {
                hudChordHoldStart = snapshot.timestamp
                hudChordDidFire = false
            }
        } else {
            hudChordHoldStart = nil
            hudChordDidFire = false
        }
    }

    private func capturePhysicalController() -> RawControllerSnapshot {
        let now = CACurrentMediaTime()
        guard let controller = activeExtendedController(),
              let gamepad = controller.extendedGamepad else {
            var pressed = Set<GamepadButton>()
            if homeButtonHeldFromHandler || now < homeButtonLatchUntil {
                pressed.insert(.home)
            }
            return RawControllerSnapshot(pressedButtons: pressed, timestamp: now)
        }

        var pressed = Set<GamepadButton>()
        if gamepad.buttonA.isPressed { pressed.insert(.a) }
        if gamepad.buttonB.isPressed { pressed.insert(.b) }
        if gamepad.buttonX.isPressed { pressed.insert(.x) }
        if gamepad.buttonY.isPressed { pressed.insert(.y) }
        if gamepad.dpad.up.isPressed { pressed.insert(.dpadUp) }
        if gamepad.dpad.down.isPressed { pressed.insert(.dpadDown) }
        if gamepad.dpad.left.isPressed { pressed.insert(.dpadLeft) }
        if gamepad.dpad.right.isPressed { pressed.insert(.dpadRight) }
        if gamepad.leftShoulder.isPressed { pressed.insert(.leftShoulder) }
        if gamepad.rightShoulder.isPressed { pressed.insert(.rightShoulder) }
        if gamepad.leftThumbstickButton?.isPressed == true { pressed.insert(.leftThumbstickButton) }
        if gamepad.rightThumbstickButton?.isPressed == true { pressed.insert(.rightThumbstickButton) }
        if gamepad.buttonMenu.isPressed { pressed.insert(.menu) }
        if gamepad.buttonOptions?.isPressed == true { pressed.insert(.options) }
        if gamepad.buttonHome?.isPressed == true
            || controller.physicalInputProfile.buttons[GCInputButtonHome]?.isPressed == true
            || homeButtonHeldFromHandler
            || now < homeButtonLatchUntil {
            pressed.insert(.home)
        }
        if gamepad.leftTrigger.isPressed { pressed.insert(.leftTriggerDigital) }
        if gamepad.rightTrigger.isPressed { pressed.insert(.rightTriggerDigital) }

        return RawControllerSnapshot(
            leftStick: Vec2(x: gamepad.leftThumbstick.xAxis.value, y: gamepad.leftThumbstick.yAxis.value),
            rightStick: Vec2(x: gamepad.rightThumbstick.xAxis.value, y: gamepad.rightThumbstick.yAxis.value),
            leftTrigger: gamepad.leftTrigger.value,
            rightTrigger: gamepad.rightTrigger.value,
            pressedButtons: pressed,
            timestamp: now
        )
    }

    private func triggerDetentHaptic(_ event: DetentHapticEvent) {
        switch event {
        case .softPullEntered:
            softDetentHaptic.impactOccurred(intensity: 0.75)
            softDetentHaptic.prepare()
        case .fullPullEntered:
            fullDetentHaptic.impactOccurred(intensity: 1.0)
            fullDetentHaptic.prepare()
        case .releasedToIdle:
            releaseDetentHaptic.impactOccurred(intensity: 0.45)
            releaseDetentHaptic.prepare()
        }
    }

    private func emitNavigationEvents(from snapshot: RawControllerSnapshot) {
        let rising = snapshot.pressedButtons.subtracting(previousButtons)
        previousButtons = snapshot.pressedButtons

        if rising.contains(.a) { dispatchNavEvent(.confirm) }
        if rising.contains(.b) { dispatchNavEvent(.back) }
        if rising.contains(.leftShoulder) { dispatchNavEvent(.filterPrev) }
        if rising.contains(.rightShoulder) { dispatchNavEvent(.filterNext) }
        if rising.contains(.y) { dispatchNavEvent(.secondaryAction) }
        if rising.contains(.x) { dispatchNavEvent(.tertiaryAction) }
        if rising.contains(.menu) { dispatchNavEvent(.menu) }

        // Unified 4-way directional input (D-Pad + Left Stick) with console-style hold-to-repeat
        let activeDirection: ControllerNavEvent?
        if snapshot.pressedButtons.contains(.dpadLeft) {
            activeDirection = .left
        } else if snapshot.pressedButtons.contains(.dpadRight) {
            activeDirection = .right
        } else if snapshot.pressedButtons.contains(.dpadUp) {
            activeDirection = .up
        } else if snapshot.pressedButtons.contains(.dpadDown) {
            activeDirection = .down
        } else {
            let sx = snapshot.leftStick.x
            let sy = snapshot.leftStick.y
            let threshold: Float = 0.58
            if abs(sx) >= abs(sy) {
                if sx > threshold { activeDirection = .right }
                else if sx < -threshold { activeDirection = .left }
                else { activeDirection = nil }
            } else {
                if sy > threshold { activeDirection = .up }
                else if sy < -threshold { activeDirection = .down }
                else { activeDirection = nil }
            }
        }

        let now = snapshot.timestamp
        if let dir = activeDirection {
            if dir != lastNavDirection {
                lastNavDirection = dir
                navDirectionHoldStart = now
                lastNavRepeatTime = now
                dispatchNavEvent(dir)
            } else if (now - navDirectionHoldStart) >= 0.34, (now - lastNavRepeatTime) >= 0.14 {
                lastNavRepeatTime = now
                dispatchNavEvent(dir)
            }
        } else {
            lastNavDirection = nil
        }
    }
}

private final class DisplayLinkProxy: NSObject {
    let handler: (Float) -> Void
    init(handler: @escaping (Float) -> Void) {
        self.handler = handler
    }
    @objc func step(_ link: CADisplayLink) {
        let dt = Float(link.targetTimestamp - link.timestamp)
        handler(dt > 0 ? dt : 1.0 / 60.0)
    }
}

/// Attaches a LIFO controller navigation handler while this view is mounted.
/// The topmost active menu/sheet/drawer receives controller events first;
/// return `true` to consume an event or `false` to pass it down.
private struct ControllerNavModifier: ViewModifier {
    let inputManager: HardwareInputManager
    let isActive: Bool
    let handler: (ControllerNavEvent) -> Bool

    @State private var handlerID: UUID?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if isActive {
                    register()
                }
            }
            .onChange(of: isActive) { _, active in
                if active {
                    register()
                } else {
                    unregister()
                }
            }
            .onDisappear {
                unregister()
            }
    }

    private func register() {
        unregister()
        handlerID = inputManager.pushNavHandler { event in
            handler(event)
        }
    }

    private func unregister() {
        if let id = handlerID {
            inputManager.popNavHandler(id: id)
            handlerID = nil
        }
    }
}

extension View {
    func onControllerNav(
        _ inputManager: HardwareInputManager,
        isActive: Bool = true,
        perform handler: @escaping (ControllerNavEvent) -> Bool
    ) -> some View {
        modifier(ControllerNavModifier(inputManager: inputManager, isActive: isActive, handler: handler))
    }

    func controllerFocusRing(
        _ isFocused: Bool,
        accent: Color,
        cornerRadius: CGFloat = 12
    ) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(isFocused ? accent.opacity(0.95) : Color.clear, lineWidth: isFocused ? 2 : 0)
        )
    }

    func controllerCircleFocusRing(
        _ isFocused: Bool,
        accent: Color
    ) -> some View {
        overlay(
            Circle()
                .strokeBorder(isFocused ? accent.opacity(0.95) : Color.clear, lineWidth: isFocused ? 2 : 0)
        )
    }

    func controllerCapsuleFocusRing(
        _ isFocused: Bool,
        accent: Color
    ) -> some View {
        overlay(
            Capsule()
                .strokeBorder(isFocused ? accent.opacity(0.95) : Color.clear, lineWidth: isFocused ? 2 : 0)
        )
    }
}
