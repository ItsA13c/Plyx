import SwiftUI
import UIKit
import PlyxInputEngine

/// Steam Link-style on-screen controller drawn over the stream. Touches on a
/// control (or in a stick zone) are captured; anything else falls through to
/// the views underneath (trackpad mouse, keyboard catcher).
struct TouchControllerOverlay: UIViewRepresentable {
    let isEnabled: Bool
    let opacity: Double
    let onState: (RawControllerSnapshot?) -> Void
    let onHide: () -> Void

    func makeUIView(context: Context) -> TouchControllerView {
        let view = TouchControllerView()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: TouchControllerView, context: Context) {
        view.onState = onState
        view.onHide = onHide
        view.baseOpacity = CGFloat(opacity)
        view.isControllerEnabled = isEnabled
    }

    static func dismantleUIView(_ view: TouchControllerView, coordinator: ()) {
        view.isControllerEnabled = false
    }
}

final class TouchControllerView: UIView {
    var onState: ((RawControllerSnapshot?) -> Void)?
    var onHide: (() -> Void)?
    var baseOpacity: CGFloat = 0.6 { didSet { if oldValue != baseOpacity { applyFade() } } }
    var isControllerEnabled: Bool = false {
        didSet {
            guard oldValue != isControllerEnabled else { return }
            isHidden = !isControllerEnabled
            if !isControllerEnabled { releaseAll() } else { applyFade() }
        }
    }

    private var model = TouchControllerState(layout: TouchControllerLayout(size: .zero))
    private var touchIDs: [ObjectIdentifier: Int] = [:]
    private var nextTouchID = 0
    private var lastSent: RawControllerSnapshot?
    private var fadeWork: DispatchWorkItem?
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    /// Dim to this fraction of `baseOpacity` after a few idle seconds (Steam Link fades its controls).
    private let idleFraction: CGFloat = 0.45
    private let idleDelay: TimeInterval = 3

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        contentMode = .redraw
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let insets = safeAreaInsets
        let layout = TouchControllerLayout(
            size: bounds.size,
            safeInsets: TouchInsets(top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right)
        )
        if layout != model.layout {
            releaseAll()
            model = TouchControllerState(layout: layout)
            setNeedsDisplay()
        }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    // MARK: Touch routing

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard isControllerEnabled else { return false }
        return model.layout.hit(point) != nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        var pressed = false
        for touch in touches {
            let id = nextTouchID
            nextTouchID += 1
            if model.began(id, at: touch.location(in: self), time: touch.timestamp) != nil {
                touchIDs[ObjectIdentifier(touch)] = id
                pressed = true
            }
        }
        if pressed {
            haptic.impactOccurred(intensity: 0.6)
            haptic.prepare()
        }
        changed()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let before = model.snapshot().pressedButtons
        for touch in touches {
            guard let id = touchIDs[ObjectIdentifier(touch)] else { continue }
            model.moved(id, to: touch.location(in: self))
        }
        // A tick when sliding onto a new face button / D-pad direction.
        if !model.snapshot().pressedButtons.subtracting(before).isEmpty {
            haptic.impactOccurred(intensity: 0.45)
        }
        changed()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        endTouches(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        endTouches(touches)
    }

    private func endTouches(_ touches: Set<UITouch>) {
        var hide = false
        for touch in touches {
            guard let id = touchIDs.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            if model.ended(id, time: touch.timestamp) { hide = true }
        }
        changed()
        if hide { onHide?() }
    }

    private func releaseAll() {
        touchIDs.removeAll()
        model.cancelAll()
        if lastSent != nil {
            lastSent = nil
            onState?(nil)
        }
        setNeedsDisplay()
    }

    private func changed() {
        let snap = model.snapshot()
        // nil = idle, so a connected pad's sticks aren't fought by a neutral touch state.
        let next: RawControllerSnapshot? = model.isTouching ? snap : nil
        if next != lastSent {
            lastSent = next
            onState?(next)
        }
        applyFade()
        setNeedsDisplay()
    }

    /// Full opacity while touched, dims after a few idle seconds.
    private func applyFade() {
        fadeWork?.cancel()
        layer.removeAllAnimations()
        alpha = baseOpacity
        guard !model.isTouching else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.model.isTouching else { return }
            UIView.animate(withDuration: 0.6) { self.alpha = self.baseOpacity * self.idleFraction }
        }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + idleDelay, execute: work)
    }

    // MARK: Drawing

    private let outline = UIColor.white.withAlphaComponent(0.85)
    private let fill = UIColor.black.withAlphaComponent(0.35)
    private let pressedFill = UIColor.white.withAlphaComponent(0.55)

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let layout = model.layout
        let held = model.heldKinds
        let sticks = model.activeSticks

        for el in layout.elements {
            switch el.kind {
            case .stick(let side):
                drawStick(ctx, layout: layout, resting: el.center, active: sticks[side], label: el.label)
            case .dpad:
                drawDpad(ctx, el: el, held: model.heldDpadDirections)
            case .hide:
                drawCircle(ctx, el: el, pressed: held.contains(el.kind))
                drawSymbol("eye.slash", in: el.frame, pointSize: el.frame.width * 0.42)
            case .button(let b) where [.options, .menu, .home].contains(b):
                drawCircle(ctx, el: el, pressed: held.contains(el.kind))
                let symbol = b == .options ? "rectangle.on.rectangle" : (b == .menu ? "line.3.horizontal" : "gamecontroller.fill")
                drawSymbol(symbol, in: el.frame, pointSize: el.frame.width * 0.38)
            case .button(let b) where [.a, .b, .x, .y].contains(b):
                drawCircle(ctx, el: el, pressed: held.contains(el.kind))
                drawLabel(el.label, in: el.frame, size: el.frame.width * 0.42, color: faceColor(b))
            default:
                drawPill(ctx, el: el, pressed: held.contains(el.kind))
                drawLabel(el.label, in: el.frame, size: el.frame.height * 0.42, color: .white)
            }
        }
    }

    private func faceColor(_ b: GamepadButton) -> UIColor {
        switch b {
        case .a: return UIColor(red: 0.45, green: 0.85, blue: 0.40, alpha: 1)
        case .b: return UIColor(red: 0.95, green: 0.40, blue: 0.40, alpha: 1)
        case .x: return UIColor(red: 0.40, green: 0.62, blue: 1.00, alpha: 1)
        default: return UIColor(red: 1.00, green: 0.80, blue: 0.30, alpha: 1)
        }
    }

    private func drawCircle(_ ctx: CGContext, el: TouchControlElement, pressed: Bool) {
        let path = UIBezierPath(ovalIn: el.frame.insetBy(dx: 1, dy: 1))
        (pressed ? pressedFill : fill).setFill()
        path.fill()
        outline.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    private func drawPill(_ ctx: CGContext, el: TouchControlElement, pressed: Bool) {
        let path = UIBezierPath(roundedRect: el.frame.insetBy(dx: 1, dy: 1), cornerRadius: el.frame.height / 2)
        (pressed ? pressedFill : fill).setFill()
        path.fill()
        outline.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    private func drawStick(_ ctx: CGContext, layout: TouchControllerLayout, resting: CGPoint, active: TouchStickDisplay?, label: String) {
        let r = layout.stickRadius
        let base = active?.base ?? resting
        let ring = UIBezierPath(arcCenter: base, radius: r - 1, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        fill.setFill()
        ring.fill()
        outline.withAlphaComponent(active == nil ? 0.5 : 0.85).setStroke()
        ring.lineWidth = 1.5
        ring.stroke()

        let knobC = active?.knob ?? base
        let kr = r * 0.48
        let knob = UIBezierPath(arcCenter: knobC, radius: kr, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        (active?.clicked == true ? pressedFill : (active != nil ? UIColor.white.withAlphaComponent(0.35) : fill)).setFill()
        knob.fill()
        outline.setStroke()
        knob.lineWidth = 1.5
        knob.stroke()
        drawLabel(label, in: CGRect(x: knobC.x - kr, y: knobC.y - kr, width: kr * 2, height: kr * 2), size: kr * 0.7, color: .white)
    }

    private func drawDpad(_ ctx: CGContext, el: TouchControlElement, held: Set<GamepadButton>) {
        let f = el.frame.insetBy(dx: 1, dy: 1)
        let arm = f.width / 3
        let c = el.center
        let arms: [(GamepadButton, CGRect)] = [
            (.dpadUp, CGRect(x: c.x - arm / 2, y: f.minY, width: arm, height: arm * 1.15)),
            (.dpadDown, CGRect(x: c.x - arm / 2, y: f.maxY - arm * 1.15, width: arm, height: arm * 1.15)),
            (.dpadLeft, CGRect(x: f.minX, y: c.y - arm / 2, width: arm * 1.15, height: arm)),
            (.dpadRight, CGRect(x: f.maxX - arm * 1.15, y: c.y - arm / 2, width: arm * 1.15, height: arm))
        ]
        let cross = UIBezierPath(roundedRect: CGRect(x: c.x - arm / 2, y: f.minY, width: arm, height: f.height), cornerRadius: arm * 0.2)
        cross.append(UIBezierPath(roundedRect: CGRect(x: f.minX, y: c.y - arm / 2, width: f.width, height: arm), cornerRadius: arm * 0.2))
        fill.setFill()
        cross.fill()
        for (dir, r) in arms where held.contains(dir) {
            pressedFill.setFill()
            UIBezierPath(roundedRect: r, cornerRadius: arm * 0.2).fill()
        }
        // Outline the union of the two bars.
        let outlinePath = UIBezierPath()
        let a2 = arm / 2
        let pts = [
            CGPoint(x: c.x - a2, y: f.minY), CGPoint(x: c.x + a2, y: f.minY), CGPoint(x: c.x + a2, y: c.y - a2),
            CGPoint(x: f.maxX, y: c.y - a2), CGPoint(x: f.maxX, y: c.y + a2), CGPoint(x: c.x + a2, y: c.y + a2),
            CGPoint(x: c.x + a2, y: f.maxY), CGPoint(x: c.x - a2, y: f.maxY), CGPoint(x: c.x - a2, y: c.y + a2),
            CGPoint(x: f.minX, y: c.y + a2), CGPoint(x: f.minX, y: c.y - a2), CGPoint(x: c.x - a2, y: c.y - a2)
        ]
        outlinePath.move(to: pts[0])
        pts.dropFirst().forEach { outlinePath.addLine(to: $0) }
        outlinePath.close()
        outlinePath.lineJoinStyle = .round
        outlinePath.lineWidth = 1.5
        outline.setStroke()
        outlinePath.stroke()
    }

    private func drawLabel(_ text: String, in rect: CGRect, size: CGFloat, color: UIColor) {
        guard !text.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: size, weight: .bold),
            .foregroundColor: color
        ]
        let s = NSAttributedString(string: text, attributes: attrs)
        let b = s.size()
        s.draw(at: CGPoint(x: rect.midX - b.width / 2, y: rect.midY - b.height / 2))
    }

    private func drawSymbol(_ name: String, in rect: CGRect, pointSize: CGFloat) {
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        guard let image = UIImage(systemName: name, withConfiguration: config)?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else { return }
        let s = image.size
        image.draw(in: CGRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
    }
}

/// Small button that brings the on-screen controller back after "Hide".
struct TouchControllerShowButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gamecontroller")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 38, height: 38)
                .background(.black.opacity(0.35), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
        }
        .accessibilityLabel("Show on-screen controller")
    }
}

enum TouchControllerMode: String, CaseIterable, Identifiable {
    /// Shown while no hardware controller is connected (Steam Link's default).
    case auto
    case always
    case off

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .always: return "Always"
        case .off: return "Off"
        }
    }

    func next() -> TouchControllerMode {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

extension AppStore {
    /// Whether the stream should offer the on-screen controller right now.
    var touchControllerWanted: Bool {
        switch touchControllerMode {
        case .off: return false
        case .always: return true
        case .auto: return !inputManager.isControllerConnected
        }
    }
}

/// Drop-in stream layer: the on-screen controller plus the button that brings
/// it back after Hide. Feeds the input manager, which merges it with any pad.
struct StreamTouchControllerLayer: View {
    @Bindable var store: AppStore
    /// Stream is up and nothing (HUD, keyboard) is covering it.
    let isActive: Bool
    @Binding var isHidden: Bool

    private var shown: Bool { isActive && store.touchControllerWanted }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            TouchControllerOverlay(
                isEnabled: shown && !isHidden,
                opacity: store.touchControllerOpacity,
                onState: { store.inputManager.touchControllerSnapshot = $0 },
                onHide: { isHidden = true }
            )
            .ignoresSafeArea()

            if shown && isHidden {
                TouchControllerShowButton { isHidden = false }
                    .padding(.top, 12)
                    .padding(.trailing, 8)
            }
        }
        .onChange(of: shown && !isHidden, initial: true) { _, on in
            store.inputManager.isTouchControllerShown = on
            if !on { store.inputManager.touchControllerSnapshot = nil }
        }
        .onDisappear {
            store.inputManager.isTouchControllerShown = false
            store.inputManager.touchControllerSnapshot = nil
        }
    }
}
