import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// On-screen (touch) controller, modelled on Steam Link's: Xbox-style
// asymmetric layout, floating sticks that re-centre under the thumb, slide
// between face buttons and around the D-pad, double-tap a stick to click it.
// This file is the pure model (layout + multi-touch state machine) so it can
// be unit tested; the app draws it and feeds it UITouches.

public enum TouchStickSide: String, Sendable, CaseIterable {
    case left
    case right
}

public enum TouchControlKind: Equatable, Sendable {
    case button(GamepadButton)
    case trigger(TriggerSide)
    case dpad
    /// Floating-stick region. The element's frame is the stick's resting base.
    case stick(TouchStickSide)
    /// Hides the controller (handled by the view, not sent to the game).
    case hide
}

public enum TouchControlShape: Equatable, Sendable {
    case circle
    case pill
    case cross
}

/// Controls that move together in the layout editor.
public enum TouchControlGroup: String, Codable, CaseIterable, Sendable {
    case leftShoulder, rightShoulder, leftStick, rightStick, dpad, faceButtons, centerButtons

    public var displayName: String {
        switch self {
        case .leftShoulder: return "LT / LB"
        case .rightShoulder: return "RT / RB"
        case .leftStick: return "Left Stick"
        case .rightStick: return "Right Stick"
        case .dpad: return "D-Pad"
        case .faceButtons: return "A B X Y"
        case .centerButtons: return "View / Guide / Menu"
        }
    }
}

/// User placement of the on-screen controls, saved in settings. Offsets are
/// fractions of the screen size so a layout carries across devices.
public struct TouchLayoutCustomization: Codable, Equatable, Sendable {
    public var offsets: [String: Vec2]
    /// Size multiplier for every control.
    public var scale: Double

    public static let standard = TouchLayoutCustomization()
    public static let scaleRange: ClosedRange<Double> = 0.75...1.4

    public init(offsets: [String: Vec2] = [:], scale: Double = 1) {
        self.offsets = offsets
        self.scale = scale
    }

    public func offset(for group: TouchControlGroup) -> Vec2 {
        offsets[group.rawValue] ?? .zero
    }

    public var isStandard: Bool {
        abs(scale - 1) < 0.001 && offsets.values.allSatisfy { $0 == .zero }
    }
}

public struct TouchControlElement: Equatable, Sendable {
    public var kind: TouchControlKind
    public var frame: CGRect
    public var shape: TouchControlShape
    public var label: String

    public var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    public var group: TouchControlGroup {
        switch kind {
        case .trigger(.left), .button(.leftShoulder): return .leftShoulder
        case .trigger(.right), .button(.rightShoulder): return .rightShoulder
        case .stick(.left): return .leftStick
        case .stick(.right): return .rightStick
        case .dpad: return .dpad
        case .button(.a), .button(.b), .button(.x), .button(.y): return .faceButtons
        default: return .centerButtons
        }
    }
}

public struct TouchControllerLayout: Equatable, Sendable {
    public var size: CGSize
    /// Diameter of a face button; everything else scales from it.
    public var unit: CGFloat
    public var stickRadius: CGFloat
    public var elements: [TouchControlElement]
    public var customization: TouchLayoutCustomization
    public var safeInsets: TouchInsets

    public init(size: CGSize, safeInsets: TouchInsets = .zero, customization: TouchLayoutCustomization = .standard) {
        self.size = size
        self.customization = customization
        self.safeInsets = safeInsets
        let w = size.width, h = size.height
        let scale = CGFloat(min(max(customization.scale, TouchLayoutCustomization.scaleRange.lowerBound), TouchLayoutCustomization.scaleRange.upperBound))
        // Default positions use the standard size; the scale grows controls in place.
        let u0 = min(max(h * 0.135, 44), 66)
        let u = u0 * scale
        unit = u
        stickRadius = u * 1.15
        let r0 = u0 * 1.15
        let m = u0 * 0.55
        let left = safeInsets.left + m
        let right = w - safeInsets.right - m
        let top = safeInsets.top + m * 0.5
        let bottom = h - safeInsets.bottom - m

        var els: [TouchControlElement] = []
        func circle(_ kind: TouchControlKind, _ c: CGPoint, _ d: CGFloat, _ label: String) {
            els.append(TouchControlElement(kind: kind, frame: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d), shape: .circle, label: label))
        }
        func pill(_ kind: TouchControlKind, _ c: CGPoint, _ label: String) {
            let pw = u * 1.75, ph = u * 0.8
            els.append(TouchControlElement(kind: kind, frame: CGRect(x: c.x - pw / 2, y: c.y - ph / 2, width: pw, height: ph), shape: .pill, label: label))
        }

        // Shoulders: trigger on top, bumper under it, in each top corner.
        let ltC = CGPoint(x: left + u0 * 0.875, y: top + u0 * 0.4)
        let lbC = CGPoint(x: ltC.x, y: ltC.y + u * 0.95)
        let rtC = CGPoint(x: right - u0 * 0.875, y: ltC.y)
        let rbC = CGPoint(x: rtC.x, y: lbC.y)
        pill(.trigger(.left), ltC, "LT")
        pill(.button(.leftShoulder), lbC, "LB")
        pill(.trigger(.right), rtC, "RT")
        pill(.button(.rightShoulder), rbC, "RB")

        // Left stick upper-left, D-pad lower-left (Xbox layout); mirrored on the right.
        let lStick = CGPoint(x: left + r0 + u0 * 0.2, y: max(ltC.y + u0 * 1.55 + r0, h * 0.52))
        let dpadD = u * 2.5
        let dpadC = CGPoint(x: lStick.x + r0 + u0 * 0.1 + u0 * 1.25, y: bottom - u0 * 1.25 + u0 * 0.15)
        let faceC = CGPoint(x: right - u0 * 1.55, y: lStick.y - u0 * 0.1)
        let rStick = CGPoint(x: faceC.x - r0 * 1.6, y: bottom - r0 + u0 * 0.2)

        let sr = stickRadius
        els.append(TouchControlElement(kind: .stick(.left), frame: CGRect(x: lStick.x - sr, y: lStick.y - sr, width: sr * 2, height: sr * 2), shape: .circle, label: "L"))
        els.append(TouchControlElement(kind: .stick(.right), frame: CGRect(x: rStick.x - sr, y: rStick.y - sr, width: sr * 2, height: sr * 2), shape: .circle, label: "R"))
        els.append(TouchControlElement(kind: .dpad, frame: CGRect(x: dpadC.x - dpadD / 2, y: dpadC.y - dpadD / 2, width: dpadD, height: dpadD), shape: .cross, label: ""))

        let off = u * 1.05
        circle(.button(.y), CGPoint(x: faceC.x, y: faceC.y - off), u, "Y")
        circle(.button(.a), CGPoint(x: faceC.x, y: faceC.y + off), u, "A")
        circle(.button(.x), CGPoint(x: faceC.x - off, y: faceC.y), u, "X")
        circle(.button(.b), CGPoint(x: faceC.x + off, y: faceC.y), u, "B")

        // View / Guide / Menu across the top centre, hide toggle under Guide.
        let midY = top + u0 * 0.4
        let small = u * 0.72
        circle(.button(.options), CGPoint(x: w / 2 - u * 1.1, y: midY), small, "View")
        circle(.button(.home), CGPoint(x: w / 2, y: midY), small, "Guide")
        circle(.button(.menu), CGPoint(x: w / 2 + u * 1.1, y: midY), small, "Menu")
        circle(.hide, CGPoint(x: w / 2, y: midY + u * 0.85), u * 0.55, "Hide")

        // Apply the user's placement, then keep every group fully on screen.
        let bounds = CGRect(origin: .zero, size: size)
        for group in TouchControlGroup.allCases {
            let idx = els.indices.filter { els[$0].group == group }
            guard !idx.isEmpty else { continue }
            let o = customization.offset(for: group)
            var dx = CGFloat(o.x) * w, dy = CGFloat(o.y) * h
            let box = idx.map { els[$0].frame }.reduce(CGRect.null) { $0.union($1) }.offsetBy(dx: dx, dy: dy)
            if box.minX < bounds.minX { dx += bounds.minX - box.minX }
            if box.maxX > bounds.maxX { dx -= box.maxX - bounds.maxX }
            if box.minY < bounds.minY { dy += bounds.minY - box.minY }
            if box.maxY > bounds.maxY { dy -= box.maxY - bounds.maxY }
            for i in idx { els[i].frame = els[i].frame.offsetBy(dx: dx, dy: dy) }
        }
        elements = els
    }

    public func element(_ kind: TouchControlKind) -> TouchControlElement? {
        elements.first { $0.kind == kind }
    }

    /// The control a new touch at `point` grabs, or nil (the touch falls through,
    /// e.g. to the trackpad). Buttons win; otherwise a touch near a stick's
    /// resting spot spawns that (floating) stick under the thumb.
    public func hit(_ point: CGPoint) -> TouchControlKind? {
        var best: (TouchControlKind, CGFloat)?
        for el in elements {
            if case .stick = el.kind { continue }
            let slop = el.kind == .dpad ? unit * 0.1 : unit * 0.18
            let r = el.frame.insetBy(dx: -slop, dy: -slop)
            guard r.contains(point) else { continue }
            if el.shape == .circle {
                let rad = r.width / 2
                guard hypot(point.x - el.center.x, point.y - el.center.y) <= rad else { continue }
            }
            let d = hypot(point.x - el.center.x, point.y - el.center.y)
            if best == nil || d < best!.1 { best = (el.kind, d) }
        }
        if let best { return best.0 }
        var nearest: (TouchControlKind, CGFloat)?
        for el in elements {
            guard case .stick = el.kind else { continue }
            let d = hypot(point.x - el.center.x, point.y - el.center.y)
            if d <= stickRadius * 2.5, nearest == nil || d < nearest!.1 { nearest = (el.kind, d) }
        }
        return nearest?.0
    }

    /// Group under a point, for the layout editor (stick bases count).
    public func group(at point: CGPoint) -> TouchControlGroup? {
        var best: (TouchControlGroup, CGFloat)?
        for el in elements {
            let r = el.frame.insetBy(dx: -unit * 0.2, dy: -unit * 0.2)
            guard r.contains(point) else { continue }
            let d = hypot(point.x - el.center.x, point.y - el.center.y)
            if best == nil || d < best!.1 { best = (el.group, d) }
        }
        return best?.0
    }

    /// Customization with `group` dragged by (dx, dy) points, stored as the
    /// position the group actually ends up at (on-screen clamping included).
    public func moving(_ group: TouchControlGroup, by dx: CGFloat, _ dy: CGFloat) -> TouchLayoutCustomization {
        guard size.width > 0, size.height > 0 else { return customization }
        var c = customization
        c.offsets[group.rawValue] = nil
        let home = TouchControllerLayout(size: size, safeInsets: safeInsets, customization: c).frame(of: group)
        let now = frame(of: group)
        let o = Vec2(x: Float((now.minX + dx - home.minX) / size.width), y: Float((now.minY + dy - home.minY) / size.height))
        c.offsets[group.rawValue] = o
        // Re-measure so a drag past the edge saves where the group really stopped.
        let landed = TouchControllerLayout(size: size, safeInsets: safeInsets, customization: c).frame(of: group)
        c.offsets[group.rawValue] = Vec2(x: Float((landed.minX - home.minX) / size.width), y: Float((landed.minY - home.minY) / size.height))
        return c
    }

    /// Bounding box of a group, for the editor's highlight.
    public func frame(of group: TouchControlGroup) -> CGRect {
        elements.filter { $0.group == group }.map(\.frame).reduce(CGRect.null) { $0.union($1) }
    }

    /// Face button under a sliding finger (no slop, so sliding is deliberate).
    func faceButton(at point: CGPoint) -> GamepadButton? {
        for el in elements {
            guard case .button(let b) = el.kind, [.a, .b, .x, .y].contains(b) else { continue }
            if hypot(point.x - el.center.x, point.y - el.center.y) <= el.frame.width * 0.62 { return b }
        }
        return nil
    }
}

public struct TouchInsets: Equatable, Sendable {
    public var top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat
    public static let zero = TouchInsets(top: 0, left: 0, bottom: 0, right: 0)
    public init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
        self.top = top; self.left = left; self.bottom = bottom; self.right = right
    }
}

/// What the view needs to draw a stick in use.
public struct TouchStickDisplay: Equatable, Sendable {
    public var base: CGPoint
    public var knob: CGPoint
    public var clicked: Bool
}

/// Multi-touch state machine. Touch ids are opaque (the view uses UITouch identity).
public struct TouchControllerState: Sendable {
    public var layout: TouchControllerLayout

    private enum Binding: Sendable {
        case button(GamepadButton)
        case face(GamepadButton?)
        case trigger(TriggerSide)
        case dpad(Set<GamepadButton>)
        case stick(TouchStickSide, base: CGPoint, knob: CGPoint, start: TimeInterval, travel: CGFloat, clicked: Bool)
        case hide
    }

    private var touches: [Int: Binding] = [:]
    private var lastStickTap: [TouchStickSide: (time: TimeInterval, point: CGPoint)] = [:]

    static let doubleTapWindow: TimeInterval = 0.3
    static let tapMaxDuration: TimeInterval = 0.25

    public init(layout: TouchControllerLayout) {
        self.layout = layout
    }

    public var isTouching: Bool { !touches.isEmpty }

    /// Returns the control the touch grabbed, or nil if it should fall through.
    @discardableResult
    public mutating func began(_ id: Int, at p: CGPoint, time: TimeInterval) -> TouchControlKind? {
        guard let kind = layout.hit(p) else { return nil }
        switch kind {
        case .button(let b) where [.a, .b, .x, .y].contains(b):
            touches[id] = .face(b)
        case .button(let b):
            touches[id] = .button(b)
        case .trigger(let side):
            touches[id] = .trigger(side)
        case .dpad:
            touches[id] = .dpad(dpadDirections(at: p))
        case .hide:
            touches[id] = .hide
        case .stick(let side):
            let base = clampedBase(p)
            var clicked = false
            if let tap = lastStickTap[side], time - tap.time <= Self.doubleTapWindow,
               hypot(p.x - tap.point.x, p.y - tap.point.y) <= layout.unit * 1.5 {
                clicked = true
                lastStickTap[side] = nil
            }
            touches[id] = .stick(side, base: base, knob: p, start: time, travel: 0, clicked: clicked)
        }
        return kind
    }

    public mutating func moved(_ id: Int, to p: CGPoint) {
        guard let binding = touches[id] else { return }
        switch binding {
        case .face:
            touches[id] = .face(layout.faceButton(at: p))
        case .dpad:
            touches[id] = .dpad(dpadDirections(at: p))
        case let .stick(side, base, _, start, travel, clicked):
            let moved = max(travel, hypot(p.x - base.x, p.y - base.y))
            touches[id] = .stick(side, base: base, knob: p, start: start, travel: moved, clicked: clicked)
        case .button, .trigger, .hide:
            break
        }
    }

    /// Returns true if the ended touch was a tap on the hide control.
    @discardableResult
    public mutating func ended(_ id: Int, time: TimeInterval) -> Bool {
        guard let binding = touches.removeValue(forKey: id) else { return false }
        switch binding {
        case let .stick(side, _, knob, start, travel, clicked):
            if !clicked, time - start <= Self.tapMaxDuration, travel <= layout.unit * 0.3 {
                lastStickTap[side] = (time, knob)
            } else {
                lastStickTap[side] = nil
            }
            return false
        case .hide:
            return true
        default:
            return false
        }
    }

    public mutating func cancelAll() {
        touches.removeAll()
        lastStickTap.removeAll()
    }

    /// Controller state the touches add up to (sticks in GameController
    /// convention: +y is up).
    public func snapshot(time: TimeInterval = 0) -> RawControllerSnapshot {
        var s = RawControllerSnapshot(timestamp: time)
        for binding in touches.values {
            switch binding {
            case .button(let b):
                s.pressedButtons.insert(b)
            case .face(let b):
                if let b { s.pressedButtons.insert(b) }
            case .trigger(.left):
                s.leftTrigger = 1
                s.pressedButtons.insert(.leftTriggerDigital)
            case .trigger(.right):
                s.rightTrigger = 1
                s.pressedButtons.insert(.rightTriggerDigital)
            case .dpad(let dirs):
                s.pressedButtons.formUnion(dirs)
            case let .stick(side, base, knob, _, _, clicked):
                let v = stickVector(base: base, knob: knob)
                if side == .left {
                    s.leftStick = v
                    if clicked { s.pressedButtons.insert(.leftThumbstickButton) }
                } else {
                    s.rightStick = v
                    if clicked { s.pressedButtons.insert(.rightThumbstickButton) }
                }
            case .hide:
                break
            }
        }
        return s
    }

    /// Sticks currently held, for drawing.
    public var activeSticks: [TouchStickSide: TouchStickDisplay] {
        var out: [TouchStickSide: TouchStickDisplay] = [:]
        for binding in touches.values {
            if case let .stick(side, base, knob, _, _, clicked) = binding {
                let v = stickVector(base: base, knob: knob)
                let r = layout.stickRadius
                out[side] = TouchStickDisplay(
                    base: base,
                    knob: CGPoint(x: base.x + CGFloat(v.x) * r, y: base.y - CGFloat(v.y) * r),
                    clicked: clicked
                )
            }
        }
        return out
    }

    func stickVector(base: CGPoint, knob: CGPoint) -> Vec2 {
        let r = layout.stickRadius
        var dx = (knob.x - base.x) / r
        var dy = -(knob.y - base.y) / r
        let mag = hypot(dx, dy)
        if mag > 1 { dx /= mag; dy /= mag }
        return Vec2(x: Float(dx), y: Float(dy))
    }

    /// Keeps a floating stick's base fully on screen.
    func clampedBase(_ p: CGPoint) -> CGPoint {
        let r = layout.stickRadius
        return CGPoint(
            x: min(max(p.x, r), layout.size.width - r),
            y: min(max(p.y, r), layout.size.height - r)
        )
    }

    /// 8-way D-pad: diagonals cover 45° wedges, small dead centre.
    func dpadDirections(at p: CGPoint) -> Set<GamepadButton> {
        guard let el = layout.element(.dpad) else { return [] }
        let dx = p.x - el.center.x
        let dy = el.center.y - p.y
        if hypot(dx, dy) < el.frame.width * 0.12 { return [] }
        let angle = atan2(dy, dx) * 180 / .pi  // 0 = right, 90 = up
        let sector = Int(((angle + 360 + 22.5).truncatingRemainder(dividingBy: 360)) / 45)
        switch sector {
        case 0: return [.dpadRight]
        case 1: return [.dpadRight, .dpadUp]
        case 2: return [.dpadUp]
        case 3: return [.dpadUp, .dpadLeft]
        case 4: return [.dpadLeft]
        case 5: return [.dpadLeft, .dpadDown]
        case 6: return [.dpadDown]
        default: return [.dpadDown, .dpadRight]
        }
    }

    /// Controls currently held, for drawing highlights.
    public var heldKinds: [TouchControlKind] {
        touches.values.compactMap { binding in
            switch binding {
            case .button(let b): return .button(b)
            case .face(let b): return b.map { .button($0) }
            case .trigger(let s): return .trigger(s)
            case .dpad: return nil
            case .stick(let s, _, _, _, _, _): return .stick(s)
            case .hide: return .hide
            }
        }
    }

    public var heldDpadDirections: Set<GamepadButton> {
        var out = Set<GamepadButton>()
        for case .dpad(let dirs) in touches.values { out.formUnion(dirs) }
        return out
    }
}

public extension RawControllerSnapshot {
    /// Combines a second input source (e.g. the on-screen controller) with
    /// this one: buttons union, sticks take the stronger deflection, triggers max.
    func merged(with other: RawControllerSnapshot) -> RawControllerSnapshot {
        var s = self
        s.pressedButtons.formUnion(other.pressedButtons)
        if other.leftStick.magnitude > s.leftStick.magnitude { s.leftStick = other.leftStick }
        if other.rightStick.magnitude > s.rightStick.magnitude { s.rightStick = other.rightStick }
        s.leftTrigger = max(s.leftTrigger, other.leftTrigger)
        s.rightTrigger = max(s.rightTrigger, other.rightTrigger)
        return s
    }
}
