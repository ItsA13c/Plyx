import SwiftUI
import UIKit
import PlyxMoonlight

/// Full-screen laptop-style multi-touch trackpad overlay for Moonlight streams:
/// - 1-finger drag: relative mouse cursor movement (`LiSendMouseMoveEvent`)
/// - 1-finger tap: left click (plus tap-and-drag hold & double-tap)
/// - 2-finger tap: right click
/// - 2-finger drag: smooth vertical & horizontal scroll (`LiSendHighResScrollEvent`)
/// - 3-finger tap: middle click
struct MoonlightTrackpadOverlay: UIViewRepresentable {
    let isEnabled: Bool
    let sensitivity: Double
    let onMouseMove: (Int16, Int16) -> Void
    let onMouseButton: (MoonlightMouseButton, Bool) -> Void
    let onMouseScroll: (Int16, Int16) -> Void

    func makeUIView(context: Context) -> MoonlightTrackpadSurfaceView {
        let view = MoonlightTrackpadSurfaceView()
        view.isTrackpadEnabled = isEnabled
        view.sensitivity = sensitivity
        view.onMouseMove = onMouseMove
        view.onMouseButton = onMouseButton
        view.onMouseScroll = onMouseScroll
        return view
    }

    func updateUIView(_ uiView: MoonlightTrackpadSurfaceView, context: Context) {
        uiView.isTrackpadEnabled = isEnabled
        uiView.sensitivity = sensitivity
        uiView.onMouseMove = onMouseMove
        uiView.onMouseButton = onMouseButton
        uiView.onMouseScroll = onMouseScroll
    }
}

final class MoonlightTrackpadSurfaceView: UIView {
    var isTrackpadEnabled: Bool = true {
        didSet {
            isUserInteractionEnabled = isTrackpadEnabled
            if !isTrackpadEnabled {
                cancelActiveGesture()
            }
        }
    }
    var sensitivity: Double = 1.8
    var onMouseMove: ((Int16, Int16) -> Void)?
    var onMouseButton: ((MoonlightMouseButton, Bool) -> Void)?
    var onMouseScroll: ((Int16, Int16) -> Void)?

    private struct TouchState {
        let startPoint: CGPoint
        var lastPoint: CGPoint
    }

    private var activeTouches: [ObjectIdentifier: TouchState] = [:]
    private var peakTouchCount: Int = 0
    private var gestureStartTime: TimeInterval = 0
    private var maxGestureTravel: CGFloat = 0
    private var didScrollInGesture: Bool = false
    private var pendingTapDragEligible: Bool = false
    private var isLeftDragActive: Bool = false
    private var lastTapTime: TimeInterval = 0
    private var lastTapPoint: CGPoint = .zero
    private var lastLiftedPoint: CGPoint = .zero

    private var moveRemainderX: CGFloat = 0
    private var moveRemainderY: CGFloat = 0
    private var scrollRemainderX: CGFloat = 0
    private var scrollRemainderY: CGFloat = 0

    private var pendingReleaseWorkItems: [MoonlightMouseButton: DispatchWorkItem] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for item in pendingReleaseWorkItems.values {
            item.cancel()
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isTrackpadEnabled else { return }
        let now = CACurrentMediaTime()

        if activeTouches.isEmpty {
            gestureStartTime = now
            peakTouchCount = 0
            maxGestureTravel = 0
            didScrollInGesture = false
            pendingTapDragEligible = false
            moveRemainderX = 0
            moveRemainderY = 0
            scrollRemainderX = 0
            scrollRemainderY = 0
        }

        for touch in touches {
            let p = touch.location(in: self)
            activeTouches[ObjectIdentifier(touch)] = TouchState(startPoint: p, lastPoint: p)
        }
        peakTouchCount = max(peakTouchCount, activeTouches.count)

        if activeTouches.count == 1, peakTouchCount == 1, !isLeftDragActive,
           let firstPoint = activeTouches.values.first?.startPoint,
           (now - lastTapTime) <= 0.25,
           hypot(firstPoint.x - lastTapPoint.x, firstPoint.y - lastTapPoint.y) <= 28 {
            pendingTapDragEligible = true
        } else if activeTouches.count > 1 {
            pendingTapDragEligible = false
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isTrackpadEnabled else { return }

        var singleDX: CGFloat = 0
        var singleDY: CGFloat = 0
        var totalDX: CGFloat = 0
        var totalDY: CGFloat = 0
        var movedCount: CGFloat = 0

        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard var state = activeTouches[id] else { continue }
            let current = touch.location(in: self)
            let dx = current.x - state.lastPoint.x
            let dy = current.y - state.lastPoint.y
            let travel = hypot(current.x - state.startPoint.x, current.y - state.startPoint.y)
            maxGestureTravel = max(maxGestureTravel, travel)

            state.lastPoint = current
            activeTouches[id] = state

            totalDX += dx
            totalDY += dy
            movedCount += 1
            singleDX = dx
            singleDY = dy
        }

        guard movedCount > 0 else { return }

        if activeTouches.count == 1 && peakTouchCount == 1 {
            if pendingTapDragEligible && maxGestureTravel > 6 {
                pendingTapDragEligible = false
                isLeftDragActive = true
                flushPendingRelease(for: .left)
                onMouseButton?(.left, true)
            }

            let gain = CGFloat(max(0.3, sensitivity))
            moveRemainderX += singleDX * gain
            moveRemainderY += singleDY * gain

            let outX = trunc(moveRemainderX)
            let outY = trunc(moveRemainderY)
            if outX != 0 || outY != 0 {
                moveRemainderX -= outX
                moveRemainderY -= outY
                onMouseMove?(
                    Int16(clamping: Int(outX)),
                    Int16(clamping: Int(outY))
                )
            }
        } else if activeTouches.count == 2 {
            if isLeftDragActive {
                isLeftDragActive = false
                onMouseButton?(.left, false)
            }

            let avgDX = totalDX / movedCount
            let avgDY = totalDY / movedCount
            if didScrollInGesture || maxGestureTravel >= 6 {
                didScrollInGesture = true
                let scrollGain: CGFloat = 3.2
                scrollRemainderX += avgDX * scrollGain
                scrollRemainderY += avgDY * scrollGain

                let sx = trunc(scrollRemainderX)
                let sy = trunc(scrollRemainderY)
                if sx != 0 || sy != 0 {
                    scrollRemainderX -= sx
                    scrollRemainderY -= sy
                    onMouseScroll?(
                        Int16(clamping: Int(sy)),
                        Int16(clamping: Int(-sx))
                    )
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isTrackpadEnabled else {
            cancelActiveGesture()
            return
        }

        for touch in touches {
            let p = touch.location(in: self)
            if let state = activeTouches[ObjectIdentifier(touch)] {
                maxGestureTravel = max(maxGestureTravel, hypot(p.x - state.startPoint.x, p.y - state.startPoint.y))
            }
            lastLiftedPoint = p
            activeTouches.removeValue(forKey: ObjectIdentifier(touch))
        }

        guard activeTouches.isEmpty else { return }

        let now = CACurrentMediaTime()
        let elapsed = now - gestureStartTime

        if isLeftDragActive {
            isLeftDragActive = false
            onMouseButton?(.left, false)
            lastTapTime = 0
        } else if !didScrollInGesture && elapsed <= 0.35 {
            if peakTouchCount == 1 && maxGestureTravel <= 12 {
                sendClick(.left)
                lastTapTime = now
                lastTapPoint = lastLiftedPoint
            } else if peakTouchCount == 2 && maxGestureTravel <= 18 {
                sendClick(.right)
                lastTapTime = 0
            } else if peakTouchCount == 3 && maxGestureTravel <= 22 {
                sendClick(.middle)
                lastTapTime = 0
            }
        }

        pendingTapDragEligible = false
        maxGestureTravel = 0
        didScrollInGesture = false
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            activeTouches.removeValue(forKey: ObjectIdentifier(touch))
        }
        if activeTouches.isEmpty {
            cancelActiveGesture()
        }
    }

    private func sendClick(_ button: MoonlightMouseButton) {
        flushPendingRelease(for: button)
        onMouseButton?(button, true)
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingReleaseWorkItems.removeValue(forKey: button)
            self.onMouseButton?(button, false)
        }
        pendingReleaseWorkItems[button] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025, execute: workItem)
    }

    private func flushPendingRelease(for button: MoonlightMouseButton) {
        if let existing = pendingReleaseWorkItems.removeValue(forKey: button) {
            existing.cancel()
            onMouseButton?(button, false)
        }
    }

    private func cancelActiveGesture() {
        activeTouches.removeAll()
        if isLeftDragActive {
            isLeftDragActive = false
            onMouseButton?(.left, false)
        }
        pendingTapDragEligible = false
        didScrollInGesture = false
        maxGestureTravel = 0
        moveRemainderX = 0
        moveRemainderY = 0
        scrollRemainderX = 0
        scrollRemainderY = 0
    }
}
