import XCTest
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import PlyxInputEngine

final class TouchControllerTests: XCTestCase {
    // iPhone 15 Pro landscape (points) with notch/home-bar insets.
    private let phone = TouchControllerLayout(size: CGSize(width: 852, height: 393), safeInsets: TouchInsets(top: 0, left: 59, bottom: 21, right: 59))

    private func center(_ kind: TouchControlKind, in layout: TouchControllerLayout? = nil) -> CGPoint {
        (layout ?? phone).element(kind)!.center
    }

    func testLayoutFitsOnScreenWithoutOverlaps() {
        for size in [CGSize(width: 852, height: 393), CGSize(width: 667, height: 375), CGSize(width: 1194, height: 834)] {
            let layout = TouchControllerLayout(size: size, safeInsets: TouchInsets(top: 0, left: 44, bottom: 21, right: 44))
            let bounds = CGRect(origin: .zero, size: size)
            for el in layout.elements {
                XCTAssertTrue(bounds.contains(el.frame), "\(el.kind) off screen at \(size)")
            }
            let drawn = layout.elements
            for i in drawn.indices {
                for j in drawn.indices where j > i {
                    XCTAssertFalse(drawn[i].frame.intersects(drawn[j].frame), "\(drawn[i].kind) overlaps \(drawn[j].kind) at \(size)")
                }
            }
        }
    }

    func testButtonPressAndRelease() {
        var s = TouchControllerState(layout: phone)
        XCTAssertEqual(s.began(1, at: center(.button(.a)), time: 0), .button(.a))
        XCTAssertEqual(s.snapshot().pressedButtons, [.a])
        s.ended(1, time: 0.1)
        XCTAssertEqual(s.snapshot(), RawControllerSnapshot())
    }

    func testSlideAcrossFaceButtons() {
        var s = TouchControllerState(layout: phone)
        s.began(1, at: center(.button(.a)), time: 0)
        s.moved(1, to: center(.button(.b)))
        XCTAssertEqual(s.snapshot().pressedButtons, [.b])
        // Between buttons: nothing held, then back onto A.
        let a = center(.button(.a)), b = center(.button(.b))
        s.moved(1, to: CGPoint(x: b.x + phone.unit * 3, y: b.y))
        XCTAssertEqual(s.snapshot().pressedButtons, [])
        s.moved(1, to: a)
        XCTAssertEqual(s.snapshot().pressedButtons, [.a])
    }

    func testTriggersAreFullPull() {
        var s = TouchControllerState(layout: phone)
        s.began(1, at: center(.trigger(.left)), time: 0)
        s.began(2, at: center(.trigger(.right)), time: 0)
        let snap = s.snapshot()
        XCTAssertEqual(snap.leftTrigger, 1)
        XCTAssertEqual(snap.rightTrigger, 1)
        XCTAssertEqual(snap.pressedButtons, [.leftTriggerDigital, .rightTriggerDigital])
    }

    func testDpadEightWayAndSlide() {
        var s = TouchControllerState(layout: phone)
        let el = phone.element(.dpad)!
        let r = el.frame.width * 0.4
        s.began(1, at: CGPoint(x: el.center.x, y: el.center.y - r), time: 0)
        XCTAssertEqual(s.snapshot().pressedButtons, [.dpadUp])
        s.moved(1, to: CGPoint(x: el.center.x + r * 0.7, y: el.center.y - r * 0.7))
        XCTAssertEqual(s.snapshot().pressedButtons, [.dpadUp, .dpadRight])
        s.moved(1, to: CGPoint(x: el.center.x - r, y: el.center.y))
        XCTAssertEqual(s.snapshot().pressedButtons, [.dpadLeft])
        s.moved(1, to: el.center)
        XCTAssertEqual(s.snapshot().pressedButtons, [])
    }

    func testFloatingStickCentresOnThumbAndClamps() {
        var s = TouchControllerState(layout: phone)
        let start = center(.stick(.left))
        XCTAssertEqual(phone.hit(start), .stick(.left))
        s.began(1, at: start, time: 0)
        XCTAssertEqual(s.snapshot().leftStick, .zero, "stick starts centred under the thumb")
        let r = phone.stickRadius
        s.moved(1, to: CGPoint(x: start.x + r / 2, y: start.y))
        XCTAssertEqual(s.snapshot().leftStick.x, 0.5, accuracy: 1e-4)
        s.moved(1, to: CGPoint(x: start.x, y: start.y - r * 3))  // screen-up = stick-up, clamped
        XCTAssertEqual(s.snapshot().leftStick.y, 1, accuracy: 1e-4)
        XCTAssertEqual(s.snapshot().leftStick.x, 0, accuracy: 1e-4)
        let knob = s.activeSticks[.left]!.knob
        XCTAssertEqual(knob.y, start.y - r, accuracy: 1e-3)
    }

    func testDoubleTapStickClicksWhileHeld() {
        var s = TouchControllerState(layout: phone)
        let p = center(.stick(.right))
        XCTAssertEqual(phone.hit(p), .stick(.right))
        s.began(1, at: p, time: 0)
        s.ended(1, time: 0.1)
        s.began(2, at: p, time: 0.25)
        XCTAssertEqual(s.snapshot().pressedButtons, [.rightThumbstickButton])
        s.ended(2, time: 0.6)
        XCTAssertEqual(s.snapshot().pressedButtons, [])
        // A slow second tap is just a stick touch.
        s.began(3, at: p, time: 1.0)
        s.ended(3, time: 1.1)
        s.began(4, at: p, time: 1.6)
        XCTAssertEqual(s.snapshot().pressedButtons, [])
    }

    func testMultiTouchIsIndependent() {
        var s = TouchControllerState(layout: phone)
        let p = center(.stick(.left))
        s.began(1, at: p, time: 0)
        s.moved(1, to: CGPoint(x: p.x - phone.stickRadius, y: p.y))
        s.began(2, at: center(.button(.x)), time: 0)
        s.began(3, at: center(.button(.rightShoulder)), time: 0)
        var snap = s.snapshot()
        XCTAssertEqual(snap.leftStick.x, -1, accuracy: 1e-4)
        XCTAssertEqual(snap.pressedButtons, [.x, .rightShoulder])
        s.ended(2, time: 0.2)
        snap = s.snapshot()
        XCTAssertEqual(snap.pressedButtons, [.rightShoulder])
        XCTAssertEqual(snap.leftStick.x, -1, accuracy: 1e-4)
    }

    func testMiddleOfScreenFallsThroughToTrackpad() {
        XCTAssertNil(phone.hit(CGPoint(x: 852 / 2, y: 393 * 0.6)))
    }

    func testHideTapIsReportedAndSendsNothing() {
        var s = TouchControllerState(layout: phone)
        XCTAssertEqual(s.began(1, at: center(.hide), time: 0), .hide)
        XCTAssertEqual(s.snapshot(), RawControllerSnapshot())
        XCTAssertTrue(s.ended(1, time: 0.1))
    }

    func testMergeWithPhysicalController() {
        let pad = RawControllerSnapshot(leftStick: Vec2(x: 0.2, y: 0), rightStick: Vec2(x: 0, y: 0.9), leftTrigger: 0.4, pressedButtons: [.a])
        let touch = RawControllerSnapshot(leftStick: Vec2(x: -0.8, y: 0), rightTrigger: 1, pressedButtons: [.b])
        let m = pad.merged(with: touch)
        XCTAssertEqual(m.pressedButtons, [.a, .b])
        XCTAssertEqual(m.leftStick, Vec2(x: -0.8, y: 0))
        XCTAssertEqual(m.rightStick, Vec2(x: 0, y: 0.9))
        XCTAssertEqual(m.leftTrigger, 0.4)
        XCTAssertEqual(m.rightTrigger, 1)
    }

    func testCustomPlacementMovesWholeGroupAndStaysOnScreen() {
        let base = phone
        let custom = base.moving(.faceButtons, by: -100, 40)
        let moved = TouchControllerLayout(size: base.size, safeInsets: base.safeInsets, customization: custom)
        let a0 = base.element(.button(.a))!.center, a1 = moved.element(.button(.a))!.center
        let y0 = base.element(.button(.y))!.center, y1 = moved.element(.button(.y))!.center
        XCTAssertEqual(a1.x - a0.x, -100, accuracy: 0.01)
        XCTAssertEqual(a1.y - a0.y, 40, accuracy: 0.01)
        XCTAssertEqual(y1.x - y0.x, -100, accuracy: 0.01)
        XCTAssertEqual(moved.element(.dpad), base.element(.dpad), "other groups stay put")
        XCTAssertEqual(moved.hit(a1), .button(.a))

        // Dragging far off screen pins the group to the edge and saves that spot.
        let pinned = moved.moving(.faceButtons, by: 5000, 5000)
        let p = TouchControllerLayout(size: base.size, safeInsets: base.safeInsets, customization: pinned)
        let box = p.frame(of: .faceButtons)
        XCTAssertEqual(box.maxX, base.size.width, accuracy: 0.01)
        XCTAssertEqual(box.maxY, base.size.height, accuracy: 0.01)
        let back = p.moving(.faceButtons, by: -50, 0)
        let b = TouchControllerLayout(size: base.size, safeInsets: base.safeInsets, customization: back).frame(of: .faceButtons)
        XCTAssertEqual(b.maxX, base.size.width - 50, accuracy: 0.01, "moves back immediately, no dead travel")
    }

    func testMovedStickSpawnsNearItsNewSpot() {
        let custom = phone.moving(.leftStick, by: 200, -40)
        let layout = TouchControllerLayout(size: phone.size, safeInsets: phone.safeInsets, customization: custom)
        let c = layout.element(.stick(.left))!.center
        XCTAssertEqual(layout.hit(CGPoint(x: c.x + 20, y: c.y)), .stick(.left))
        XCTAssertEqual(layout.group(at: c), .leftStick)
    }

    func testScaleGrowsControlsAndRoundTripsThroughJSON() throws {
        var custom = TouchLayoutCustomization.standard
        custom.scale = 1.3
        custom.offsets[TouchControlGroup.dpad.rawValue] = Vec2(x: 0.05, y: -0.1)
        let big = TouchControllerLayout(size: phone.size, safeInsets: phone.safeInsets, customization: custom)
        XCTAssertEqual(big.element(.button(.a))!.frame.width, phone.element(.button(.a))!.frame.width * 1.3, accuracy: 0.01)
        for el in big.elements {
            XCTAssertTrue(CGRect(origin: .zero, size: phone.size).contains(el.frame), "\(el.kind) off screen")
        }
        let decoded = try JSONDecoder().decode(TouchLayoutCustomization.self, from: JSONEncoder().encode(custom))
        XCTAssertEqual(decoded, custom)
        XCTAssertFalse(decoded.isStandard)
        XCTAssertTrue(TouchLayoutCustomization.standard.isStandard)
    }
}
