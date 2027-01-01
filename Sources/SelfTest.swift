import AppKit
import CoreGraphics
import Foundation

// MARK: --self-test

/// Checks the parts that need no hardware: the panel-to-display transforms, the calibration rewrite,
/// feature report lengths and every known controller's report layout against its recorded samples.
/// Exits 0 if all pass.
func runSelfTest() -> Never {
    var checks = 0, failures = 0
    func expect(_ ok: Bool, _ what: @autoclosure () -> String) {
        checks += 1
        if !ok { failures += 1; print("FAIL: " + what()) }
    }
    func near(_ a: CGPoint, _ b: CGPoint, _ tol: Double = 1e-9) -> Bool { abs(a.x - b.x) < tol && abs(a.y - b.y) < tol }

    let transforms = [0, 90, 180, 270].flatMap { r in [false, true].flatMap { s in [false, true].flatMap { fx in [false, true].map { fy in
        PanelTransform(rotation: r, swap: s, flipX: fx, flipY: fy) } } } }
    let points = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.9, y: 0.35), CGPoint(x: 0.5, y: 0.75)]

    // toPanel undoes toDisplay, for every rotation and axis fix.
    for t in transforms {
        for p in points { expect(near(t.toPanel(t.toDisplay(p)), p), "toPanel(toDisplay(\(p))) with \(t)") }
    }
    // The panel turns with the picture: where the panel's top-left corner ends up on the display.
    let corners = [0: CGPoint(x: 0, y: 0), 90: CGPoint(x: 1, y: 0), 180: CGPoint(x: 1, y: 1), 270: CGPoint(x: 0, y: 1)]
    for (r, c) in corners { expect(near(PanelTransform(rotation: r).toDisplay(.zero), c), "rotation \(r): panel top-left at \(c)") }

    // A calibration from 3.1.0 or older (display fractions) and its panel-fraction rewrite map every
    // touch to the same display point.
    let oldCal = [0.95, 0.03, 1.04, -0.02]
    for t in transforms {
        let newCal = t.calibrationToPanel(oldCal)
        for p in points {
            let before = applyCal(t.toDisplay(p), oldCal), after = t.toDisplay(applyCal(p, newCal))
            expect(near(before, after), "calibration rewrite at \(p) with \(t): \(before) vs \(after)")
        }
    }

    // Edge values: an edge reading maps to its target, the edge zones join the line, every axis keeps
    // rising, and edge values that would fold an axis back are dropped.
    let (a, b) = (0.87, 0.006), line = { (t: Double) in a * t + b }
    let edged = [a, b, a, b, line(calEdge) + 0.012, line(1 - calEdge) - 0.01, line(calEdge) + 0.008, line(1 - calEdge) - 0.015]
    for (axis, lo, hi) in [(\CGPoint.x, edged[4], edged[5]), (\CGPoint.y, edged[6], edged[7])] {
        func mapped(_ u: Double) -> Double { Double(applyCal(CGPoint(x: u, y: u), edged)[keyPath: axis]) }
        expect(abs(mapped(lo) - calEdge) < 1e-9 && abs(mapped(hi) - (1 - calEdge)) < 1e-9, "edge readings map to their targets")
        for t in [calInner, 1 - calInner, 0.5] { expect(abs(mapped(line(t)) - t) < 1e-9, "edge zone joins the line at \(t)") }
        let sweep = stride(from: 0.0, through: 1.0, by: 0.001).map(mapped)
        expect(zip(sweep, sweep.dropFirst()).allSatisfy { $0 <= $1 }, "calibrated axis keeps rising")
        expect(sweep.first == 0 && sweep.last == 1, "both edges reachable")
    }
    expect(validCal(edged)?.count == 8, "plausible edge values kept")
    expect(validCal(Array(edged.prefix(4)) + [line(0.2), edged[5], edged[6], edged[7]])?.count == 4, "folding edge value dropped")
    expect(validCal([a, b, a]) == nil, "three numbers are no calibration")

    // Taps: a move counts only when the next report confirms it, and a tap rests at its median.
    unconfirmedMove = false
    expect([true, true].map(confirmedMove) == [false, true], "a move confirmed by the next report counts")
    unconfirmedMove = false
    expect([true, false, true].map(confirmedMove) == [false, false, false], "a one-report jump is not a move")
    unconfirmedMove = false
    let rest = [CGPoint(x: 10, y: 20), CGPoint(x: 11, y: 21), CGPoint(x: 12, y: 19), CGPoint(x: 25, y: 33)]
    expect(near(median(rest), CGPoint(x: 11.5, y: 20.5)), "a tap rests at its median, not at a stray report")

    // Window buttons: a touch within reach of one is a single click, and the next touch does not
    // continue it. The buttons of a window at 0,33, as Preview's.
    let closeButton = CGRect(x: 18, y: 51, width: 16, height: 16)
    let buttons = [closeButton, closeButton.offsetBy(dx: 23, dy: 0), closeButton.offsetBy(dx: 46, dy: 0)]
    expect(nearWindowButton(CGPoint(x: 26, y: 59), buttons), "on the close button")
    expect(nearWindowButton(CGPoint(x: 29, y: 72), buttons), "a miss 5 pt below the close button is aimed at it")
    expect(nearWindowButton(CGPoint(x: 96, y: 45), buttons), "just past the zoom button")
    expect(!nearWindowButton(CGPoint(x: 200, y: 59), buttons), "the middle of the title bar is not near the buttons")
    expect(!nearWindowButton(CGPoint(x: 26, y: 120), buttons), "nor the content below them")
    expect(!nearWindowButton(CGPoint(x: 26, y: 59), []), "a window without buttons has none to be near")
    // A Studio log: taps on and around a Preview window's close button, each within 0.18 to 0.9 s and
    // 15 pt of the one before, went x1, x2, x3, x3... Now each is a single click.
    var count: Int64 = 1, lastNear = false
    for p in [(29, 72), (32, 67), (34, 55), (25, 61), (37, 60), (21, 64)].map({ CGPoint(x: $0.0, y: $0.1) }) {
        let nearNow = nearWindowButton(p, buttons)
        count = pressClickCount(previous: count, nearButtons: nearNow, lastNearButtons: lastNear, continues: true)
        lastNear = nearNow
        expect(count == 1, "a retry at the close button \(Int(p.x)),\(Int(p.y)) is a single click, not x\(count)")
    }
    expect(pressClickCount(previous: 1, nearButtons: false, lastNearButtons: true, continues: true) == 1,
           "a touch after a tap at the buttons is a click of its own, even off them")
    expect(pressClickCount(previous: 1, nearButtons: true, lastNearButtons: false, continues: true) == 1,
           "a retry onto the buttons after a miss further off is a click of its own")
    var asked = false
    _ = pressClickCount(previous: 1, nearButtons: true, lastNearButtons: false, continues: { asked = true; return true }())
    expect(!asked, "near the buttons the last tap is not looked up (that costs Accessibility calls and logs)")
    expect(pressClickCount(previous: 1, nearButtons: false, lastNearButtons: false, continues: true) == 2,
           "elsewhere a double tap is a double click (on a title bar: zoom)")
    expect(pressClickCount(previous: 3, nearButtons: false, lastNearButtons: false, continues: true) == 3, "a fourth tap stays a triple click")
    expect(pressClickCount(previous: 2, nearButtons: false, lastNearButtons: false, continues: false) == 1, "a touch that does not continue the last tap")
    // A drag presses at once when the pointer was already on the touched display; after a jump from
    // another display, only once the display has had pointerSettle to take it.
    expect(pointerSettled(since: nil), "pointer already on the touched display: the drag starts at once")
    expect(!pointerSettled(since: 0.02), "a drag 20 ms after the pointer came from another display waits")
    expect(!pointerSettled(since: 0.1), "100 ms after the jump it still waits")
    expect(pointerSettled(since: 0.15) && pointerSettled(since: 0.6), "from 150 ms after the jump it starts")
    // Lifting while a drag waits for the pointer: a short move still taps, a long one clicks nowhere,
    // and the log says which.
    let shortLift = liftBeforeSettle(travel: 18, clicks: 1), longLift = liftBeforeSettle(travel: 45, clicks: 1)
    expect(shortLift.tap && shortLift.what.contains("tap x1"), "a short drag lifted before the pointer settled is a tap: \(shortLift.what)")
    expect(!longLift.tap && longLift.what.contains("not made"), "a long one clicks nowhere: \(longLift.what)")
    let selectLift = liftBeforeSettle(travel: 18, clicks: 2)
    expect(selectLift.tap && selectLift.what.contains("double-tap drag") && selectLift.what.contains("tap x2"),
           "a quick double-tap drag says it became a double click: \(selectLift.what)")
    // A long press never fires for a touch whose drag is waiting to press.
    expect(holdMayFire(canHold: true, clicks: 1, dragWaiting: false), "a resting touch may hold")
    expect(!holdMayFire(canHold: true, clicks: 1, dragWaiting: true), "a touch that moved and waits to drag never right-clicks")
    expect(!holdMayFire(canHold: true, clicks: 2, dragWaiting: false), "a second tap never holds")
    expect(!holdMayFire(canHold: false, clicks: 1, dragWaiting: false), "nor a title-bar press")
    // A full-screen window's hidden buttons leave the top left of its content to double taps.
    expect(!nearWindowButton(CGPoint(x: 26, y: 59), buttons, fullScreen: true), "full screen: no window-button rule")

    // Wiring, with events recorded instead of posted, log lines silenced, and the settle timers run.
    func silently(_ f: () -> Void) {
        fflush(stdout); let saved = dup(1), null = open("/dev/null", O_WRONLY)
        dup2(null, 1); f(); fflush(stdout); dup2(saved, 1); close(saved); close(null)
    }
    cfg = Config()   // the defaults: --self-test runs before main.swift loads the settings
    func wait(_ s: Double) { silently { RunLoop.main.run(until: Date(timeIntervalSinceNow: s)) } }
    let landed = CGPoint(x: 500, y: 40), moved = CGPoint(x: 530, y: 40)
    let press: [PostedEvent] = [.mouse(.mouseMoved), .mouse(.leftMouseDown), .mouse(.leftMouseDragged)]
    // A touch-down, then a move into a drag `arrived` s after the pointer came from another display.
    func pressDrag(arrived: Double?) {
        recordedEvents = []; silently(touchTakesPointer); pressSeq += 1; mode = .pending(landed, pressSeq); lastN = 1
        pointerArrivedAt = arrived.map { now() - $0 }
        silently { startDrag(landed, moved) }
    }
    func dragging() -> Bool { if case .dragging = mode { return true }; return false }
    pressDrag(arrived: 0.05)
    expect(recordedEvents == [] && !dragging() && settleWait != nil, "50 ms after a jump the drag waits: \(recordedEvents ?? [])")
    pressDrag(arrived: 0.2)
    expect(recordedEvents == press && dragging() && settleWait == nil, "200 ms after a jump the drag presses at the press point: \(recordedEvents ?? [])")
    pressDrag(arrived: nil)
    expect(recordedEvents == press && dragging(), "no jump: the drag presses at once")
    // The wait's timer presses for its own touch only, with the finger still down.
    pressDrag(arrived: 0.14); silently { endGesture() }   // paused 10 ms before the press: the wait is left
    pressDrag(arrived: 0.05)   // the next touch waits 100 ms of its own
    wait(0.05)
    expect(recordedEvents == [] && !dragging(), "a wait left by a paused touch does not press for the next: \(recordedEvents ?? [])")
    wait(0.15)
    expect(recordedEvents == press && dragging(), "the next touch's drag presses at its own deadline: \(recordedEvents ?? [])")
    pressDrag(arrived: 0.14); pressSeq += 1; mode = .pending(landed, pressSeq)   // were a wait ever left to a new touch
    wait(0.05)
    expect(recordedEvents == [] && !dragging(), "an earlier touch's timer never presses for a later one: \(recordedEvents ?? [])")
    pressDrag(arrived: 0.14); lastN = 0   // lifted while pairing took the reports
    wait(0.05)
    expect(recordedEvents == [] && !dragging(), "no press for a finger that lifted unseen: \(recordedEvents ?? [])")
    pressDrag(arrived: 0.14); slots = [:]; lastPt = CGPoint(x: 545, y: 40)
    silently { commit() }   // lifted 45 pt on: no tap, and the wait ends
    wait(0.05)
    expect(recordedEvents == [] && settleWait == nil, "a finger lifted before the pointer settled ends the wait: \(recordedEvents ?? [])")
    pressNearButtons = true; pressClicks = 1; recordTap(at: landed)
    expect(lastTapNearButtons, "a tap at the window buttons is remembered as one")
    pressNearButtons = false; recordTap(at: moved)
    expect(!lastTapNearButtons, "and a tap elsewhere as not")
    recordedEvents = nil; mode = .idle; settleWait = nil; pointerArrivedAt = nil; lastTapTime = 0; clicks = 1; lastN = 0

    // A finger rolling 15 pt in a title bar does not move the window; elsewhere 15 pt is a move.
    expect(pressMoveTol(clicks: 1, titlebar: true) > 15, "a title bar press may wobble 15 pt")
    expect(pressMoveTol(clicks: 1, titlebar: false) < 15, "elsewhere a 15 pt move drags or scrolls")
    expect(pressMoveTol(clicks: 2, titlebar: false) == followTol, "a second tap may wobble as before")
    // A press split by a dropped contact (CX158 log: tap x1, then 50 to 90 ms later a touch at the same
    // spot that moves): in a title bar it drags the window with a single click; elsewhere a tap, then
    // touch and move, still selects by word or line.
    // A title bar is a drag app, so one-finger scroll never scrolls there.
    func moves(_ clicks: Int64, titlebar: Bool = false, edge: Bool = false, scroll: Bool = false) -> PressMove {
        pressMove(edge: edge, clicks: clicks, titlebar: titlebar, oneFingerScroll: scroll, dragApp: titlebar)
    }
    for scroll in [false, true] {
        expect(moves(2, titlebar: true, scroll: scroll) == .drag, "after a tap, moving in a title bar drags the window (one-finger scroll \(scroll))")
        expect(moves(3, titlebar: true, scroll: scroll) == .drag, "after a double tap, too (one-finger scroll \(scroll))")
        expect(moves(2, scroll: scroll) == .select, "elsewhere a tap, then touch and move, selects by word (one-finger scroll \(scroll))")
    }
    expect(moves(1) == .drag && moves(1, scroll: true) == .scroll, "a first touch that moves drags, or with one-finger scroll scrolls")
    expect(moves(2, edge: true) == .resize, "at a window edge a move resizes, after a tap too")
    // The pointer is not a window to land on: MacTouch moves it to the finger before it looks.
    let cx158 = CGRect(x: -1440, y: 0, width: 1440, height: 900), cursor = CGRect(x: -560, y: 236, width: 23, height: 22)
    func through(_ layer: Int, alpha: Double = 1, _ r: CGRect, owner: String = "Preview", name: String = "") -> Bool {
        passesThrough([kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha, kCGWindowOwnerName as String: owner,
                       kCGWindowName as String: name], frame: r, display: cx158)
    }
    expect(through(2147483630, cursor), "the Cursor window under the finger is passed through")
    expect(through(0, cursor, owner: "Window Server", name: "Cursor"), "and known by its name at any level")
    expect(!through(0, cursor, name: "Cursor"), "an app's own window called Cursor is not")
    expect(!through(0, CGRect(x: -900, y: 220, width: 700, height: 500)), "a normal window is not")
    expect(!through(101, CGRect(x: -1440, y: 30, width: 280, height: 300)), "nor a menu")
    expect(through(20, cx158), "a layer over the whole display is passed through")
    expect(through(0, alpha: 0, CGRect(x: -900, y: 220, width: 70, height: 50)), "an invisible window is passed through")

    // Momentum: the release speed leaves out the lift-off jump, and a finger that stopped gets none.
    let flick = (0..<8).map { (t: 100 + Double($0) * 0.01, dx: 0.0, dy: 10.0) } + [(t: 100.08, dx: 0.0, dy: -30.0)]
    let v = releaseVelocity(flick, at: 100.09)
    expect(v.map { abs($0.x) < 1e-6 && abs($0.y - 1000) < 1e-6 } == true, "release speed 1000 pt/s, without the lift-off jump: \(String(describing: v))")
    expect(releaseVelocity(flick, at: 100.2) == nil, "no momentum after the finger stopped")

    // Contact collections: Finger always; a wrongly labelled one with Tip Switch, X and Y; never a pen,
    // the device as a whole, or mouse emulation.
    func why(_ page: UInt32, _ usage: UInt32, _ inputs: [(UInt32, UInt32)]) -> String? {
        contactRejection(HIDCollection(usage: HIDUsage(page, usage), inputs: Set(inputs.map { HIDUsage($0.0, $0.1) })))
    }
    func contact(_ page: UInt32, _ usage: UInt32, _ inputs: [(UInt32, UInt32)]) -> Bool {
        why(page, usage, inputs) == nil
    }
    let tipXY: [(UInt32, UInt32)] = [(0x0D, 0x42), (0x01, 0x30), (0x01, 0x31)]
    let finger = tipXY + [(0x0D, 0x32), (0x0D, 0x51)]   // with In Range and Contact Identifier
    let pen = tipXY + [(0x0D, 0x32), (0x0D, 0x30), (0x0D, 0x44), (0x0D, 0x45), (0x0D, 0x3C)]
    expect(contact(0x0D, 0x22, finger), "a Finger collection holds a contact")
    expect(contact(0x0D, 0x22, [(0x01, 0x30), (0x01, 0x31)]), "a Finger collection without Tip Switch still holds one")
    expect(contact(0x01, 0x42, tipXY), "Quanta 0408:3000: its 0x01/0x42 collection with Tip Switch, X and Y holds a contact")
    expect(contact(0x01, 0x42, finger + [(0x0D, 0x30)]), "a wrongly labelled finger with Tip Pressure and Contact Identifier holds one")
    expect(!contact(0x01, 0x42, [(0x01, 0x30), (0x01, 0x31)]), "a wrongly labelled collection without Tip Switch holds none")
    expect(!contact(0x01, 0x42, [(0x0D, 0x42), (0x01, 0x30)]), "nor one without Y")
    expect(!contact(0x0D, 0x20, pen), "a Stylus collection holds no contact")
    expect(!contact(0x0D, 0x20, finger), "nor a Stylus with a Contact Identifier: the Digitizer page decides first")
    expect(!contact(0x0D, 0x21, tipXY), "nor a Puck")
    expect(!contact(0x0D, 0x02, tipXY), "nor a Pen device collection")
    expect(!contact(0x0D, 0x01, tipXY), "nor a Digitizer device collection")
    expect(!contact(0x0D, 0x04, [(0x0D, 0x54)]), "a Touch Screen collection of Finger collections is no contact itself")
    expect(!contact(0x0D, 0x04, tipXY), "nor is a Touch Screen's single-input report")
    expect(!contact(0x01, 0x02, [(0x09, 0x01), (0x09, 0x02), (0x01, 0x30), (0x01, 0x31)]), "mouse emulation holds no contact")
    expect(!contact(0x01, 0x02, tipXY), "nor a Mouse with Tip Switch")
    expect(!contact(0x01, 0x02, finger), "nor a Mouse with Tip Switch and Contact Identifier")
    expect(!contact(0x01, 0x01, tipXY), "nor a Pointer with Tip Switch")
    expect(!contact(0x01, 0x42, pen), "a wrongly labelled pen holds no contact")
    expect(!contact(0x01, 0x42, tipXY + [(0x0D, 0x44)]), "nor a collection with a Barrel Switch")
    expect(!contact(0x01, 0x42, tipXY + [(0x0D, 0x30)]), "nor one with Tip Pressure and no Contact Identifier")
    expect(contact(0x01, 0x42, tipXY + [(0x0D, 0x3F)]), "Azimuth is a finger's orientation too, no sign of a pen")
    expect(contact(0x01, 0x42, finger + [(0x0D, 0x44), (0x0D, 0x30)]), "with a Contact Identifier it is a finger, pen fields or not")
    expect(contact(0xFF00, 0x01, tipXY + [(0x0D, 0x32)]), "a vendor collection with Tip Switch, X, Y and In Range holds a contact")
    // The log says which test turned a collection down.
    for (page, usage, inputs, says) in [(UInt32(0x01), UInt32(0x02), tipXY, "Mouse"), (0x01, 0x01, tipXY, "Pointer"),
                                        (0x01, 0x42, tipXY + [(0x0D, 0x44)], "Barrel Switch"), (0x01, 0x42, tipXY + [(0x0D, 0x30)], "Tip Pressure"),
                                        (0x0D, 0x20, pen, "Digitizer page")] {
        let got = why(page, usage, inputs) ?? "a contact"
        expect(got.contains(says), "\(HIDUsage(page, usage)) turned down for its \(says): \(got)")
    }

    // The walk: a collection's inputs are the fields directly in it.
    func walk(_ els: [(Int, Int?, HIDElementInfo.Kind, UInt32, UInt32)]) -> Set<Int> {
        let collections = hidCollections(els.map { HIDElementInfo(cookie: $0.0, parent: $0.1, kind: $0.2, usage: HIDUsage($0.3, $0.4)) })
        return Set(collections.filter { contactRejection($0.value) == nil }.keys)
    }
    func fingerAt(_ c: Int, in parent: Int, usage: (UInt32, UInt32) = (0x0D, 0x22)) -> [(Int, Int?, HIDElementInfo.Kind, UInt32, UInt32)] {
        [(c, parent, .collection, usage.0, usage.1), (c + 1, c, .input, 0x0D, 0x42), (c + 2, c, .input, 0x0D, 0x51),
         (c + 3, c, .input, 0x01, 0x30), (c + 4, c, .input, 0x01, 0x31)]
    }
    let screen: [(Int, Int?, HIDElementInfo.Kind, UInt32, UInt32)] = [(1, nil, .collection, 0x0D, 0x04), (2, 1, .input, 0x0D, 0x54),
                                                                     (3, 1, .other, 0x0D, 0x55)]
    expect(walk(screen + fingerAt(10, in: 1) + fingerAt(20, in: 1)) == [10, 20], "two Finger collections, and not the Touch Screen around them")
    expect(walk(screen + fingerAt(10, in: 1) + fingerAt(20, in: 1, usage: (0x01, 0x42))) == [10, 20], "Quanta-like: a Finger and a 0x01/0x42 sibling")
    expect(walk([(1, nil, .collection, 0x01, 0x42), (2, nil, .input, 0x0D, 0x42), (3, nil, .input, 0x01, 0x30), (4, nil, .input, 0x01, 0x31)]).isEmpty,
           "fields outside a collection are no collection's")
    // A Finger holding Tip Switch, with X and Y in a physical collection inside it: the Finger is a
    // contact, the physical collection (no Tip Switch of its own) is not.
    let nested: [(Int, Int?, HIDElementInfo.Kind, UInt32, UInt32)] = [(10, 1, .collection, 0x0D, 0x22), (11, 10, .input, 0x0D, 0x42),
                                                                     (12, 10, .collection, 0x01, 0x00), (13, 12, .input, 0x01, 0x30),
                                                                     (14, 12, .input, 0x01, 0x31)]
    expect(walk(screen + nested) == [10], "direct children only: a physical collection in a Finger is not a contact of its own")
    expect(walk(screen + fingerAt(10, in: 1).map { ($0.0, $0.1, $0.2 == .input ? .other : $0.2, $0.3, $0.4) } + fingerAt(20, in: 1, usage: (0x01, 0x42))
                .map { ($0.0, $0.1, $0.2 == .input ? .other : $0.2, $0.3, $0.4) }) == [10], "feature and output fields are not inputs")

    // Feature report lengths: whole bytes, an ID byte only with an ID, at least the device's largest
    // feature report (macOS omits padding, so the fields can undercount), at least 64 when the device
    // gives no largest size.
    let lengths: [(UInt32, Int, Int, Int)] = [(2, 8, 1, 2), (0, 8, 1, 1), (3, 2048, 1, 257), (1, 12, 1, 3), (0, 13, 1, 2),
                                              (0, 0, 0, 64), (2, 8, 0, 64), (3, 2048, 0, 257), (9, 8, 4, 4), (5, 0, 4, 4),
                                              (2, 8, 258, 258), (3, 2048, 64, 257)]
    for (id, bits, largest, want) in lengths {
        let got = featureReportLength(id: id, bits: bits, largest: largest)
        expect(got == want, "feature report \(id) of \(bits) bits, largest \(largest): \(got) bytes, expected \(want)")
    }

    // A digitizer is switched to multi-touch again when its display comes back, not on its first
    // check (attaching did that), a new pairing, or a display that stays connected or goes.
    let paired = "uuid:A", d1: CGDirectDisplayID = 5, d2: CGDirectDisplayID = 6
    let returns: [(DisplayCheck?, DisplayCheck, Bool, String)] = [
        (nil, DisplayCheck(spec: paired, display: d1), false, "first check after attaching"),
        (DisplayCheck(spec: paired, display: nil), DisplayCheck(spec: paired, display: d1), true, "display reconnected"),
        (DisplayCheck(spec: paired, display: d1), DisplayCheck(spec: paired, display: d2), true, "reconnected between checks, new display ID"),
        (DisplayCheck(spec: paired, display: d1), DisplayCheck(spec: paired, display: d1), false, "display stays connected"),
        (DisplayCheck(spec: paired, display: d1), DisplayCheck(spec: paired, display: nil), false, "display disconnected"),
        (DisplayCheck(spec: paired, display: nil), DisplayCheck(spec: paired, display: nil), false, "display stays disconnected"),
        (DisplayCheck(spec: "", display: nil), DisplayCheck(spec: paired, display: d1), false, "screen just paired"),
        (DisplayCheck(spec: paired, display: d1), DisplayCheck(spec: "uuid:B", display: d2), false, "paired with another display"),
        (DisplayCheck(spec: "", display: nil), DisplayCheck(spec: "", display: nil), false, "unpaired"),
        (DisplayCheck(spec: "main", display: d1), DisplayCheck(spec: "main", display: d1), false, "the main display, unchanged"),
    ]
    for (before, after, want, what) in returns {
        expect(displayCameBack(from: before, to: after) == want, "display came back (\(what)): expected \(want)")
    }

    // Hold Left Button: off unless chosen, so a long press keeps right-clicking; kept per screen.
    expect(!Config().holdLeftButton, "a long press right-clicks by default")
    expect(profileKeys.contains("holdLeftButton") && options.contains { $0.key == "holdLeftButton" && $0.kind == .bool },
           "Hold Left Button is a per-screen switch")
    for ring in [false, true] {
        expect(holdAction(leftButton: true, ring: ring) == .leftButton, "Hold Left Button presses the left button (ring: \(ring))")
    }
    expect(holdAction(leftButton: false, ring: true) == .ring, "with one-finger scroll a hold shows the ring")
    expect(holdAction(leftButton: false, ring: false) == .rightClick, "otherwise a hold right-clicks at once")

    // Two fingers: spread and centre travel decide between pinch and scroll.
    expect(twoFingerKind(spread: 22, centre: 11, zoom: true) == .zoom, "one finger still, the other moving: pinch")
    expect(twoFingerKind(spread: 15, centre: 5, zoom: true) == .undecided, "a spread change up to pinchTol is not yet a pinch")
    expect(twoFingerKind(spread: 16, centre: 5, zoom: true) == .zoom, "past pinchTol it is")
    expect(twoFingerKind(spread: 3, centre: 12, zoom: true) == .scroll, "centre moved, spread kept: scroll")
    expect(twoFingerKind(spread: 22, centre: 11, zoom: false) == .scroll, "zoom off: the centre moving scrolls")
    // The same on tracks, one report per step, fingers starting 120 pt apart side by side; 3 pt per report
    // is a slow move at 90 Hz. Returns the kind and the report it was decided on.
    func twoFingers(zoom: Bool = true, reports: Int = 30, _ at: (Double) -> (CGPoint, CGPoint)) -> (Two, Int) {
        func centre(_ f: (CGPoint, CGPoint)) -> CGPoint { CGPoint(x: (f.0.x + f.1.x) / 2, y: (f.0.y + f.1.y) / 2) }
        let f0 = at(0)
        unconfirmedMove = false
        for i in 1...reports {
            let f = at(Double(i))
            let kind = confirmedTwoFingerKind(spread: abs(dist(f.0, f.1) - dist(f0.0, f0.1)), centre: dist(centre(f), centre(f0)), zoom: zoom)
            if kind != .undecided { return (kind, i) }
        }
        return (.undecided, reports)
    }
    func fingers(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> (CGPoint, CGPoint) {
        (CGPoint(x: 500 + ax, y: 400 + ay), CGPoint(x: 620 + bx, y: 400 + by))
    }
    let pinchOut = twoFingers { i in fingers(0, 0, 3 * i, 0) }
    expect(pinchOut.0 == .zoom && pinchOut.1 < 8, "one-finger pinch out zooms (it used to scroll on report 7): \(pinchOut)")
    expect(twoFingers { i in fingers(0, 0, -2.6 * i, 1.5 * i) }.0 == .zoom, "one-finger pinch in, at 30° to the fingers' line")
    expect(twoFingers { i in fingers(2 * i, 0, -2 * i, 0) }.0 == .zoom, "two-finger pinch in")
    expect(twoFingers(zoom: false) { i in fingers(0, 0, 3 * i, 0) } == (.scroll, 7), "zoom off: a pinch scrolls")
    // A scroll starts on the first report its centre passes moveTol (the 4th at 3 pt per report), as before.
    expect(twoFingers { i in fingers(0, 3 * i, 0, 3 * i) } == (.scroll, 4), "two-finger scroll down")
    expect(twoFingers { i in fingers(3 * i, 0, 3 * i, 0) } == (.scroll, 4), "two-finger scroll along the fingers' line")
    expect(twoFingers { i in fingers(0, 3 * i, 0.6 * i, 3 * i) } == (.scroll, 4), "scroll with the spread changing slightly")
    expect(twoFingers { i in fingers(0, 3 * i, i.truncatingRemainder(dividingBy: 2) * 3 - 1.5, 3 * i) } == (.scroll, 4), "scroll with jitter")
    expect(twoFingers { i in fingers(3 * i, 0, 3 * max(i - 1, 0), 0) } == (.scroll, 4), "scroll with one finger a report behind")
    // Along the fingers' line, a finger that starts ahead is a one-finger pinch until the other follows:
    // up to pinchTol ahead it is still a scroll, beyond it a pinch.
    expect(twoFingers { i in fingers(3 * i, 0, 3 * max(i - 5, 0), 0) } == (.scroll, 6), "scroll along the line, one finger 15 pt ahead")
    expect(twoFingers { i in fingers(3 * i, 0, 3 * max(i - 6, 0), 0) }.0 == .zoom, "one finger 18 pt ahead along the line: pinch")
    expect(twoFingers(reports: 5) { i in fingers(0, -3 * i, 0, 3 * i) }.0 == .undecided, "a slight twist decides nothing")
    // A zoom starts from the touch-down spread, its first step at most a doubling.
    expect(zoomAnchor(touchDown: 100, now: 118) == 100, "the zoom counts the travel before it was recognised")
    expect(zoomAnchor(touchDown: 100, now: 82) == 100, "pinching in too")
    expect(zoomAnchor(touchDown: 2, now: 40) == 20, "a spread near 0 at touch-down: the first step only doubles")
    // A two-finger tap: still, then one finger's lift-off jump on its last report.
    for jump in [18.0, 22.0] {
        expect(twoFingers(reports: 6) { i in fingers(0, 0, i == 6 ? jump : 0, 0) }.0 == .undecided, "two-finger tap with a \(Int(jump)) pt lift-off jump")
    }

    // Smooth Scroll and Zoom: off unless chosen, kept per screen; when off, a path never follows.
    expect(!Config().smoothGestures, "Smooth Scroll and Zoom is off by default")
    expect(profileKeys.contains("smoothGestures") && options.contains { $0.key == "smoothGestures" && $0.kind == .bool },
           "Smooth Scroll and Zoom is a per-screen switch")
    var off = FollowedPath()
    off.begin(at: 0, smooth: false)
    expect(!off.active && !off.add(5, 5, at: 0.01), "smoothing off: a scroll is posted as it comes, nothing waits for the timer")
    expect(off.step(at: 1) == (CGPoint.zero, true) && off.flush() == .zero, "smoothing off: the timer and the end post nothing")
    // The path: interpolated between reports, held at its ends.
    let track = [(t: 1.0, x: 0.0, y: 0.0), (t: 1.01, x: 10.0, y: -4.0), (t: 1.03, x: 10.0, y: 6.0)]
    expect(near(pathPosition(track, at: 1.005) ?? .zero, CGPoint(x: 5, y: -2), 1e-9), "halfway between two reports")
    expect(near(pathPosition(track, at: 1.02) ?? .zero, CGPoint(x: 10, y: 1), 1e-9), "between the next two")
    expect(pathPosition(track, at: 0.5) == .zero && pathPosition(track, at: 2) == CGPoint(x: 10, y: 6), "held before the first and after the last")
    expect(pathPosition([], at: 1) == nil, "no path, no position")
    let rates = [60.0, 75, 120, 144, 0].map { followRate(refresh: $0) }
    expect(rates == [240, 225, 240, 288, 240], "a whole number of samples per frame, at least two, up to 240 a second: \(rates)")
    // The follow delay: a quarter more than the screen's median report interval, 8 to 25 ms, 12 ms until
    // 8 intervals are known; gaps beyond 4 to 40 ms are no report rate.
    func every(_ hz: Double, _ n: Int = 16) -> [Double] { (0..<n).map { 1 / hz + ($0 % 2 == 0 ? 0.001 : -0.001) } }
    let delays = [89.0, 75, 60].map { followDelay(interval: reportInterval(every($0))) * 1000 }
    expect(abs(delays[0] - 14.04) < 0.01 && abs(delays[1] - 16.67) < 0.01 && abs(delays[2] - 20.83) < 0.01,
           "89, 75 and 60 Hz: follow 14, 17 and 21 ms behind: \(delays)")
    expect(reportInterval(every(89) + [0.002, 0.003, 0.05, 0.3, 0.0225]).map { abs($0 - 1 / 89.0) < 1e-9 } == true,
           "merged reports and pauses are no report rate")
    expect(followDelay(interval: reportInterval(every(250))) == 0.008 && followDelay(interval: reportInterval(every(30))) == 0.025,
           "the delay stays within 8 to 25 ms")
    expect(reportInterval(every(89, 7)) == nil && followDelay(interval: nil) == 0.012, "12 ms until 8 intervals are known")
    var times = ReportTimes()
    for (t, down) in [(0.0, true), (0.011, true), (0.022, true), (0.2, true), (0.211, false), (0.5, true), (0.511, true)] {
        times.report(at: t, touching: down)
    }
    expect(times.intervals.map { Int(($0 * 1000).rounded()) } == [11, 11, 11],
           "intervals while a finger is down, without the pause or the lift: \(times.intervals)")
    var retouch = ReportTimes()
    for (t, down) in [(0.0, true), (0.011, true), (0.022, false), (0.042, true), (0.053, true)] { retouch.report(at: t, touching: down) }
    expect(retouch.intervals.map { Int(($0 * 1000).rounded()) } == [11, 11], "a touch 20 ms after a lift is no interval: \(retouch.intervals)")
    var hybrid = ReportTimes()   // one report per contact: two fingers' reports 1 ms apart, every 11.2 ms
    for frame in 0..<12 { for c in 0..<2 { hybrid.report(at: Double(frame) * 0.0112 + Double(c) * 0.001, touching: true) } }
    expect(hybrid.interval.map { abs($0 - 0.0112) < 1e-9 } == true, "hybrid mode: the interval between frames, not contacts: \(String(describing: hybrid.interval))")
    // A steady 1000 pt/s scroll reported at 89 Hz with 0.5 ms of jitter, followed at 120 Hz before the
    // report interval is known: every step after the first follow delay is the same 8.3 pt, posted 12 ms
    // behind the finger, never past the last report, and the steps and the flush add up to the travel.
    var follow = FollowedPath(), reports = [(t: 10.0, y: 0.0)], posted = 0.0, steps: [Double] = []
    var started = true, ahead = false, behind = true
    follow.begin(at: 10, smooth: true)
    for i in 1...40 {
        let t = 10 + Double(i) / 89 + (i % 3 == 0 ? 0.0005 : i % 3 == 1 ? -0.0005 : 0)
        reports.append((t, 1000 * (t - 10)))
    }
    var r = 1
    for k in 1...55 {
        let t = 10 + Double(k) / 120
        while r < reports.count && reports[r].t <= t {
            started = follow.add(0, reports[r].y - reports[r - 1].y, at: reports[r].t) && started; r += 1
        }
        let s = follow.step(at: t)
        posted += s.move.y; steps.append(s.move.y)
        if posted > reports[r - 1].y + 1e-9 { ahead = true }
        if t > 10.02 && abs(posted - 1000 * (t - follow.delay - 10)) > 1e-6 { behind = false }
    }
    expect(started, "every move starts the timer")
    expect(!ahead, "a smoothed scroll never passes the last report")
    expect(behind, "a smoothed scroll follows the finger 12 ms behind, before the report interval is known")
    expect(steps[3...].allSatisfy { abs($0 - 1000.0 / 120) < 1e-6 }, "steady steps from uneven reports: \(steps.map { Int($0 * 100) })")
    let travel = reports[r - 1].y
    posted += follow.flush().y
    expect(abs(posted - travel) < 1e-9, "the steps and the flush add up to the travel: \(posted) of \(travel)")
    expect(!follow.active && follow.step(at: 11) == (CGPoint.zero, true), "after the flush the path is over")
    // At 60 Hz with 1.5 ms of jitter, a delay from the report interval keeps every step the same.
    var slow = FollowedPath(), last = (t: 0.0, y: 0.0), slowSteps: [Double] = [], i60 = 0
    slow.begin(at: 0, smooth: true, interval: reportInterval(every(60)))
    for k in 1...40 {
        let t = Double(k) / 240
        while i60 < 25, case let next = Double(i60 + 1) / 60 + (i60 % 2 == 0 ? 0.0015 : -0.0015), next <= t {
            slow.add(0, 1000 * next - last.y, at: next); last = (next, 1000 * next); i60 += 1
        }
        slowSteps.append(Double(slow.step(at: t).move.y))
    }
    expect(slowSteps[6...].allSatisfy { abs($0 - 1000.0 / 240) < 1e-6 }, "60 Hz reports, steady steps: \(slowSteps.map { Int($0 * 100) })")
    // A panel that sends nothing while a finger rests: the first move after a pause starts one report
    // interval before its report, not at the last report before the pause.
    var paused = FollowedPath()
    paused.begin(at: 0, smooth: true, interval: 0.010)
    paused.add(0, 0, at: 0.01); _ = paused.step(at: 0.1)
    paused.add(0, 10, at: 1)
    expect(near(paused.step(at: 1.0075).move, CGPoint(x: 0, y: 5), 1e-9), "after a pause the move is followed over one report interval")
    // Caught up with a finger held still: the timer can stop, and moving again restarts it.
    var still = FollowedPath()
    still.begin(at: 0, smooth: true)
    still.add(3, 0, at: 0.01)
    let early = still.step(at: 0.016), late = still.step(at: 0.025)
    expect(near(early.move, CGPoint(x: 1.2, y: 0), 1e-9) && !early.done, "4 ms after the touch-down point: 40% of the way to the report")
    expect(near(late.move, CGPoint(x: 1.8, y: 0), 1e-9) && late.done, "caught up 12 ms after the report")
    expect(!still.add(0, 0, at: 0.04) && still.points.count == 1, "held still: nothing to post, and the path does not grow")
    expect(still.add(0, 2, at: 0.05) && near(still.step(at: 0.056).move, CGPoint(x: 0, y: 0.8), 1e-9), "moving again starts from where it rested")
    // A pinch: steps in the log of the spread multiply up to the spread's ratio.
    var zoom = FollowedPath(), scale = 1.0, spread = 100.0
    zoom.begin(at: 0, smooth: true)
    for i in 1...20 {
        let d = 100 + 7 * Double(i)
        zoom.add(log(d / spread), 0, at: Double(i) / 89); spread = d
        scale *= exp(Double(zoom.step(at: Double(i) / 89 + 0.004).move.x))
    }
    scale *= exp(Double(zoom.flush().x))
    expect(abs(scale - 240.0 / 100) < 1e-9, "a smoothed pinch zooms by the spread's ratio: \(scale)")

    // The engine's own scroll and zoom calls, their events recorded instead of posted: 10 reports of
    // 5 pt at 89 Hz, then the lift (no momentum, which needs the real clock).
    cfg.momentum = 0
    func scrolled(smooth: Bool, ticks: Bool = true, end: () -> Void) -> [PostedEvent] {
        cfg.smoothGestures = smooth; recordedEvents = []; accX = 0; accY = 0
        beginScroll(at: 0)
        var k = 1
        for i in 1...10 {
            let t = Double(i) / 89
            while ticks && Double(k) / 240 < t { followTick(at: Double(k) / 240); k += 1 }
            fingerScroll(0, 5, at: t)
        }
        end()
        while ticks && scrollEnding && k < 100 { followTick(at: Double(k) / 240); k += 1 }
        defer { recordedEvents = nil }
        return recordedEvents ?? []
    }
    func changed(_ events: [PostedEvent]) -> [Int32] { events.compactMap { if case .scroll(0, let y, .changed, .none) = $0 { y } else { nil } } }
    let plain = scrolled(smooth: false) { liftScroll() }
    expect(plain == [.scroll(0, 0, .began, .none)] + Array(repeating: .scroll(0, 5, .changed, .none), count: 10) + [.scroll(0, 0, .ended, .none)],
           "smoothing off: each report's move posted as it comes, then the end: \(plain)")
    let lifted = scrolled(smooth: true) { liftScroll() }
    expect(lifted.first == .scroll(0, 0, .began, .none) && lifted.last == .scroll(0, 0, .ended, .none) && changed(lifted).reduce(0, +) == 50
           && changed(lifted).count == lifted.count - 2, "smoothed: began, all 50 pt, then ended: \(lifted)")
    expect(changed(lifted).allSatisfy { $0 <= 3 }, "after the lift the rest follows in steps no larger than before: \(changed(lifted))")
    let cut = scrolled(smooth: true, ticks: false) { endScroll() }
    expect(cut == [.scroll(0, 0, .began, .none), .scroll(0, 50, .changed, .none), .scroll(0, 0, .ended, .none)],
           "a scroll cut short (a second finger, pause, unplug) posts the rest at once, then ends: \(cut)")
    let touched = scrolled(smooth: true, ticks: false) { liftScroll(); _ = touchStopsScrolls() }
    expect(touched == cut && !scrollEnding, "a touch-down right after the lift ends the scroll at once: \(touched)")
    // Zoom: 100 to 160 pt spread, then the lift or endGesture.
    func zoomed(smooth: Bool, ticks: Bool = true, end: () -> Void) -> [PostedEvent] {
        cfg.smoothGestures = smooth; recordedEvents = []; zoomHere = "gesture"; pinchLast = 100
        beginZoom(at: .zero, time: 0)
        var k = 1
        for i in 1...6 {
            let t = Double(i) / 89
            while ticks && Double(k) / 240 < t { followTick(at: Double(k) / 240); k += 1 }
            pinch(100 + 10 * Double(i), at: .zero, time: t)
        }
        end()
        while ticks && zoomEnding != nil && k < 100 { followTick(at: Double(k) / 240); k += 1 }
        defer { recordedEvents = nil }
        return recordedEvents ?? []
    }
    func zoomOf(_ events: [PostedEvent]) -> Double {
        events.reduce(1.0) { if case .magnify(let m, 2) = $1 { $0 * (1 + m) } else { $0 } }
    }
    let plainZoom = zoomed(smooth: false) { liftZoom(at: .zero) }
    let zoomSteps: [PostedEvent] = (1...6).map { i in
        let d = 100 + 10 * Double(i), before = 90 + 10 * Double(i)
        return .magnify(d / before - 1, 2)
    }
    expect(plainZoom == [.magnify(0, 1)] + zoomSteps + [.magnify(0, 4)],
           "smoothing off: each report's zoom posted as it comes, then the end: \(plainZoom)")
    let liftedZoom = zoomed(smooth: true) { liftZoom(at: .zero) }
    expect(liftedZoom.first == .magnify(0, 1) && liftedZoom.last == .magnify(0, 4) && abs(zoomOf(liftedZoom) - 1.6) < 1e-9 && zoomEnding == nil,
           "smoothed zoom: began, all of the zoom, then ended: \(zoomOf(liftedZoom))")
    let cutZoom = zoomed(smooth: true, ticks: false) { mode = .two(.zero, 0, .zoom); endGesture() }
    expect(cutZoom.count == 3 && cutZoom.last == .magnify(0, 4) && abs(zoomOf(cutZoom) - 1.6) < 1e-9,
           "a zoom cut short by a pause or unplug posts the rest at once, then ends: \(cutZoom)")
    let touchedZoom = zoomed(smooth: true, ticks: false) { liftZoom(at: .zero); _ = touchStopsScrolls() }
    expect(touchedZoom == cutZoom && zoomEnding == nil, "a touch-down right after the lift ends the zoom at once: \(touchedZoom)")
    let liftedThenPaused = zoomed(smooth: true, ticks: false) { liftZoom(at: .zero); endGesture() }
    expect(liftedThenPaused.filter { $0 == .magnify(0, 4) }.count == 1 && liftedThenPaused.last == .magnify(0, 4) && zoomEnding == nil
           && abs(zoomOf(liftedThenPaused) - 1.6) < 1e-9, "a pause or unplug while a lifted zoom catches up ends it once, at once: \(liftedThenPaused)")

    expect(!Config().panAndZoom, "pan and zoom is opt-in")
    var secondary = SecondaryMotion()
    expect(!secondary.confirmed(.zoom, spread: 80, centre: 3, enabled: true), "centred pinch")
    expect(!secondary.confirmed(.zoom, spread: 80, centre: 30, enabled: true), "ignore one jump")
    expect(secondary.confirmed(.zoom, spread: 81, centre: 32, enabled: true), "add pan during zoom")
    expect(!secondary.confirmed(.scroll, spread: 4, centre: 90, enabled: true), "pure pan")
    expect(!secondary.confirmed(.scroll, spread: 30, centre: 91, enabled: true), "wait for pinch confirmation")
    expect(secondary.confirmed(.scroll, spread: 32, centre: 92, enabled: true), "add zoom during pan")
    expect(!secondary.confirmed(.scroll, spread: 40, centre: 92, enabled: false), "respect zoom off and keys")
    for smooth in [false,true] {
        cfg.smoothGestures = smooth; recordedEvents = []; accX = 0; accY = 0
        mode = .two(.zero, 0, .combined); pinchLast = 100
        beginScroll(at: 0); beginZoom(at: .zero, time: 0)
        fingerScroll(20, 30, at: 0.02); pinch(120, at: .zero, time: 0.02)
        endGesture()
        let both = recordedEvents ?? []
        expect(both.contains(.scroll(20,30,.changed,.none)) && abs(zoomOf(both)-1.2)<1e-9, "combined movement and scale")
        expect(both.filter{$0 == .magnify(0,4)}.count == 1 && both.filter{$0 == .scroll(0,0,.ended,.none)}.count == 1 && !scrollPhaseOpen, "both phases ended once")
        recordedEvents = nil
    }

    // A field sent more than once reads as its first copy. ELAN 04f3:5512 (issue #4): X 0...2624 and
    // Y 0...1856, two 16-bit copies, Report Size given as 32. Values in range, the first element of a
    // usage range (Report Count 2, one field) and Report Count 1 stay as macOS gives them.
    let le = { (v: UInt64, n: Int) in (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64($0))) } }
    func first(_ v: Int, _ n: Int, size: Int, count: Int = 2, lo: Int = 0, hi: Int, layout: FieldLayout = .unknown) -> Int {
        firstCopy(v, bytes: le(UInt64(truncatingIfNeeded: v), n), size: size, count: count, lo: lo, hi: hi, layout: layout)
    }
    expect(first(86443303, 4, size: 32, hi: 2624) == 1319, "ELAN X: 0x05270527 is 1319")
    expect(first(55706450, 4, size: 32, hi: 1856) == 850, "ELAN Y: 0x03520352 is 850")
    expect(first(0x0A400A40, 4, size: 32, hi: 2624) == 2624, "ELAN X at its maximum")
    expect(first(0x00020001, 4, size: 32, hi: 2624) == 1, "copies that differ: the first is in the low bits")
    expect(first(0xA40A40, 3, size: 24, hi: 4095) == 2624, "two 12-bit copies in three bytes")
    expect(first(0xFFBFFB, 3, size: 24, lo: -2048, hi: 2047) == -5, "a negative copy keeps its sign")
    expect(first(0x7FF7FF, 3, size: 24, lo: -2048, hi: 2047) == 2047, "the largest positive copy is not negative")
    expect(first(1319, 2, size: 16, hi: 2624) == 1319, "usage range X..Y: an X of 1319 is one field, not copies")
    expect(first(4095, 2, size: 12, hi: 4095) == 4095, "usage range, 12 bits: 4095 stays 4095")
    expect(first(4096, 2, size: 16, hi: 4095) == 4096, "usage range: a value just past the maximum is not split")
    expect(first(0x01FF, 2, size: 16, hi: 200) == 0x01FF, "a first copy out of range is not used")
    expect(first(0x540540, 3, size: 24, lo: -1, hi: 4095) == 0x540540, "a signed range a 12-bit copy cannot hold is not unpacked")
    expect(first(0x0A400A40, 4, size: 32, hi: 0x7FFFFFFF) == 0x0A400A40, "a value in range never changes")
    expect(first(5, 4, size: 32, lo: 10, hi: 0) == 5, "a range with minimum above maximum is left alone")
    expect(first(1319, 2, size: 16, count: 1, hi: 1000) == 1319, "Report Count 1: the value as macOS gives it")
    expect(first(42 << 16, 0, size: 32, hi: 2624) == 42 << 16, "no bytes: the value as macOS gives it")
    expect(first(86443303, 4, size: Int(UInt32.max), count: 2, hi: 2624) == 86443303, "an absurd Report Size does not trap")

    // Copies or a usage range: the report descriptor says which. Each layout is a Finger-like input
    // item on Generic Desktop, 16-bit fields, report ID 1 unless given.
    func layouts(_ items: [UInt8], report: UInt8 = 1) -> [InputUsage: FieldLayout] {
        inputLayouts([0x05, 0x01, 0x85, report, 0x75, 0x10, 0x26, 0x40, 0x0A] + items)
    }
    func layout(_ l: [InputUsage: FieldLayout], _ usage: UInt32, report: UInt32 = 1, page: UInt32 = 1) -> FieldLayout? {
        l[InputUsage(report: report, page: page, usage: usage)]
    }
    let elan = layouts([0x09, 0x30, 0x95, 0x02, 0x81, 0x02, 0x09, 0x31, 0x81, 0x02])   // X twice, then Y twice
    expect(layout(elan, 0x30) == .copies && layout(elan, 0x31) == .copies, "Usage X, Report Count 2: copies (ELAN 04f3:5512)")
    let range = layouts([0x19, 0x30, 0x29, 0x31, 0x95, 0x02, 0x81, 0x02])
    expect(layout(range, 0x30) == .ownField && layout(range, 0x31) == .ownField, "Usage Minimum X, Usage Maximum Y: a field each")
    let reversed = layouts([0x29, 0x31, 0x19, 0x30, 0x95, 0x02, 0x81, 0x02])
    expect(layout(reversed, 0x30) == .ownField && layout(reversed, 0x31) == .ownField, "Usage Maximum before Usage Minimum")
    let listed = layouts([0x09, 0x30, 0x09, 0x31, 0x95, 0x02, 0x81, 0x02])
    expect(layout(listed, 0x30) == .ownField && layout(listed, 0x31) == .ownField, "Usage X, Usage Y, Report Count 2: a field each")
    let leftOver = layouts([0x09, 0x30, 0x09, 0x31, 0x95, 0x03, 0x81, 0x02])
    expect(layout(leftOver, 0x30) == .ownField && layout(leftOver, 0x31) == .copies, "the last usage listed takes the fields left over")
    let rangeLast = layouts([0x09, 0x32, 0x19, 0x30, 0x29, 0x31, 0x95, 0x04, 0x81, 0x02])
    expect(layout(rangeLast, 0x31) == .ownField && layout(rangeLast, 0x32) == .ownField, "a usage range last: still a field per usage")
    let extended = layouts([0x0B, 0x30, 0x00, 0x01, 0x00, 0x05, 0x0D, 0x95, 0x02, 0x81, 0x02])
    expect(layout(extended, 0x30) == .copies, "a 4-byte usage carries its own page")
    let declaredPage = layouts([0x09, 0x30, 0x05, 0x0D, 0x95, 0x02, 0x81, 0x02])
    expect(layout(declaredPage, 0x30) == .copies, "a usage's page is the one when it is declared")
    let mixed = layouts([0x09, 0x30, 0x95, 0x02, 0x81, 0x02, 0x19, 0x30, 0x29, 0x31, 0x81, 0x02])
    expect(layout(mixed, 0x30) == .both, "declared both ways in one report: both")
    let twoReports = inputLayouts([0x05, 0x01, 0x75, 0x10, 0x85, 0x01, 0x09, 0x30, 0x95, 0x02, 0x81, 0x02,
                                   0x85, 0x02, 0x19, 0x30, 0x29, 0x31, 0x81, 0x02])
    expect(layout(twoReports, 0x30, report: 1) == .copies && layout(twoReports, 0x30, report: 2) == .ownField, "each report ID on its own")
    let pushed = layouts([0x95, 0x02, 0xA4, 0x05, 0x0D, 0x95, 0x01, 0xB4, 0x09, 0x30, 0x81, 0x02])
    expect(layout(pushed, 0x30) == .copies, "Pop restores the page and count Push saved")
    let notData = layouts([0x09, 0x30, 0x95, 0x02, 0x81, 0x03, 0x09, 0x31, 0x81, 0x00, 0x09, 0x30, 0xB1, 0x02])
    expect(notData.isEmpty, "padding, arrays and features declare no input fields")
    expect(layouts([0x09, 0x30, 0x95, 0x02, 0x81]).isEmpty && layouts([0xFE, 0x40]).isEmpty, "a cut-off descriptor does not trap")
    expect(inputLayouts([]).isEmpty, "no descriptor: no layouts")
    // Hostile descriptors: usage ranges of 2^48 usages (Usage Page 0xFFFFFFFF) whose sizes add up past
    // Int.max (with the parser's limit lifted, as the limit alone keeps the sum short of it), and a range
    // of 2^32 usages, are counted without trapping and noted 256 usages at most.
    let huge = inputLayouts([0x95, 0x02, 0x07, 0xFF, 0xFF, 0xFF, 0xFF] + Array(repeating: [0x1B, 0, 0, 0, 0, 0x29, 0xFF], count: 40000).joined()
                            + [0x0B, 0x30, 0x00, 0x01, 0x00, 0x81, 0x02], limit: 100_000)
    expect(huge.count == 257 && layout(huge, 0x30, report: 0) == .ownField, "ranges adding up past Int.max: no trap, and no fields left for X")
    expect(inputLayouts([0x95, 0x02, 0x1B, 0, 0, 0, 0, 0x2B, 0xFF, 0xFF, 0xFF, 0xFF, 0x81, 0x02]).count == 256, "a range of 2^32 usages: 256 noted")
    // At 4096 usages the parser stops; what it recorded before keeps its kind, the rest reads unknown.
    let many = inputLayouts([0x05, 0x01, 0x95, 0x01] + (0..<5000).flatMap { [0x0A, UInt8($0 & 0xFF), UInt8($0 >> 8), 0x81, 0x02] as [UInt8] })
    expect(many.count == 4096 && layout(many, 0, report: 0) == .ownField && layout(many, 4095, report: 0) == .ownField && layout(many, 4096, report: 0) == nil,
           "5000 usages: 4096 recorded, the rest unknown")
    let piled = inputLayouts([0x05, 0x01, 0x95, 0x02, 0x09, 0x30, 0x81, 0x02] + Array(repeating: [0x09, 0x31], count: 10000).joined() + [0x81, 0x02])
    expect(piled.count == 1 && layout(piled, 0x30, report: 0) == .copies, "10000 usages in one item: stopped there, X before it kept")
    let pushes = inputLayouts([0x05, 0x01, 0x95, 0x02, 0x09, 0x30, 0x81, 0x02] + Array(repeating: 0xA4, count: 10000) + [0x09, 0x31, 0x81, 0x02])
    expect(pushes.count == 1 && layout(pushes, 0x31, report: 0) == nil, "10000 Pushes: stopped there, no trap")
    // A range field of 0...200 in 16 bits sending 261 (0x0105) would unpack to 5 by the range alone;
    // with the descriptor saying it is a field of its own, it stays 261.
    expect(first(0x0105, 2, size: 16, hi: 200) == 5, "no descriptor: the range decides")
    expect(first(0x0105, 2, size: 16, hi: 200, layout: .ownField) == 261, "a field of its own is never unpacked")
    expect(first(86443303, 4, size: 32, hi: 2624, layout: .copies) == 1319, "declared copies: the first")
    expect(first(86443303, 4, size: 32, hi: 2624, layout: .both) == 1319, "declared both ways: the range decides")
    let unpacked = outOfRangeNote("X", raw: 86443303, bytes: le(86443303, 4), used: 1319, size: 32, count: 2, lo: 0, hi: 2624, layout: .copies)
    expect(unpacked.hasPrefix("X arrives as 2 packed copies (raw 0x05270527, report size 32, range 0...2624; the descriptor sends it 2 times); using the first, 1319."),
           "the log line for copies: \(unpacked)")
    let leftAlone = outOfRangeNote("Y", raw: 261, bytes: le(261, 2), used: 261, size: 16, count: 2, lo: 0, hi: 200, layout: .ownField)
    expect(leftAlone.hasPrefix("Y sent 261 (raw 0x0105), outside its range 0...200 (report count 2, report size 16;") && leftAlone.contains("left as is."),
           "the log line for a value left as is: \(leftAlone)")
    let long = outOfRangeNote("X", raw: -1, bytes: Array(1...64), used: -1, size: 512, count: 64, lo: 0, hi: 255, layout: .unknown)
    expect(long.contains("(raw 0x…0807060504030201)"), "a long value's raw bytes: the low 8 only")

    // Report layouts against their recorded samples.
    for k in knownControllers {
        guard let raw = k.raw else { continue }
        let l = raw.layout
        expect(!raw.samples.isEmpty, "\(k.name): has recorded samples")
        for (n, s) in raw.samples.enumerated() {
            guard let bytes = s.bytes(for: l) else { expect(false, "\(k.name) sample \(n + 1): start is longer than length"); continue }
            guard let got = l.contacts(in: bytes) else { expect(false, "\(k.name) sample \(n + 1): not read as a touch report"); continue }
            let want = s.contacts.mapValues { CGPoint(x: Double($0.x) / l.maxX, y: Double($0.y) / l.maxY) }
            expect(Set(got.keys) == Set(want.keys), "\(k.name) sample \(n + 1): contacts \(got.keys.sorted()), expected \(want.keys.sorted())")
            for (id, p) in want { if let g = got[id] { expect(near(g, p), "\(k.name) sample \(n + 1) contact \(id): \(g), expected \(p)") } }
        }
        var other = raw.samples.first?.bytes(for: l) ?? [0, 0, 0]
        other[0] = l.reportID &+ 1
        expect(l.contacts(in: other) == nil, "\(k.name): a report with another ID is not a touch report")
        expect(l.contacts(in: [l.reportID, 0x03, 0x01]) == nil, "\(k.name): a report too short for one contact is not a touch report")
        // A contact count larger than the records the report holds must not read the count byte as data.
        let tight = [l.reportID] + [UInt8](repeating: 0x55, count: l.firstContact + l.contactSize - 1) + [UInt8(l.maxContacts)]
        expect((l.contacts(in: tight)?.count ?? 0) <= 1, "\(k.name): records stop before the count byte")
    }

    // Each driverless interface belongs to one entry, which lists it among its modes; a shared mouse
    // mode leads to every controller that uses it.
    let rawIDs = knownControllers.compactMap { $0.raw?.id }
    expect(Set(rawIDs).count == rawIDs.count, "no two known controllers read the same interface: \(rawIDs)")
    for k in knownControllers { if let r = k.raw { expect(k.modes.contains(r.id), "\(k.name): its multi-touch interface \(r.id) is one of its modes") } }
    let mouseSiblings = Set(siblingModes(of: USBID(0x0416, 0xC169)))
    expect(mouseSiblings == [USBID(0xEEEF, 0x2828), USBID(0x0416, 0xC168)], "0416:c169 shares a display with both digitizer modes: \(mouseSiblings)")

    // A problem report: the version line first, --check without trailing blank lines, the log's last
    // 200 lines, and the home folder as ~ only where it is the whole folder name.
    let logLines = (1...300).map { "line \($0) /Users/ann/Library/Logs" }.joined(separator: "\n") + "\n\n"
    let report = problemReport(check: "displays:\n  2: in /Users/ann\n\n", log: logLines, home: "/Users/ann")
    let reportLines = report.components(separatedBy: "\n")
    expect(reportLines.first == versionLine, "a report starts with the version line")
    expect(report.contains("  2: in ~\n\n$ tail"), "--check in a report, its home folder as ~, no trailing blank lines")
    expect(reportLines.last == "line 300 ~/Library/Logs" && report.contains("\nline 101 ") && !report.contains("\nline 100 "),
           "a report ends with the log's last 200 lines: \(reportLines.last ?? "")")
    expect(problemReport(check: "/Users/ann2/x /Users/ann.b", log: "", home: "/Users/ann").contains("/Users/ann2/x /Users/ann.b"),
           "another user's folder whose name starts the same stays as it is")
    let masked = problemReport(check: "2: 0x1e6d:0x7717:0x669fe\nprofile display 0x614:0x4778:0x2",
                               log: "display 0x614:0x4778:0x2 not connected\nrid=0x1 0x52:0x2", home: "/Users/ann")
    expect(masked.contains("2: 0x1e6d:0x7717:serial-") && masked.contains("display 0x614:0x4778:serial-")
           && !masked.contains("669fe") && !masked.contains("0x4778:0x2") && masked.contains("0x52:0x2"),
           "display serial numbers are replaced, other hex is not: \(masked)")
    let serials = Set(masked.components(separatedBy: CharacterSet(charactersIn: " \n")).filter { $0.contains("serial-") })
    expect(serials.count == 2, "each display keeps its own serial label: \(serials)")
    if Bundle.main.bundleURL.pathExtension == "app" {
        let reps = Bundle.main.image(forResource: "MenuBarIcon")?.representations.map(\.pixelsWide) ?? []
        expect(Set(reps) == [18, 36] && menuBarIcon?.isTemplate == true && menuBarIcon?.size == NSSize(width: 18, height: 18),
               "the bundle's menu bar icon has 1x and 2x pixels and is a template: \(reps)")
        expect(Bundle.main.infoDictionary?["CFBundleIconFile"] as? String == "AppIcon"
               && Bundle.main.url(forResource: "AppIcon", withExtension: "icns") != nil, "the bundle has its app icon")
    }
    let form = URLComponents(url: bugFormURL(), resolvingAgainstBaseURL: false)
    let fields = Dictionary(uniqueKeysWithValues: (form?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    expect(form?.path == "/kashmeister/mactouch/issues/new" && fields["template"] == "bug.yml"
           && fields["version"] == appVersion && fields["macos"]?.hasPrefix("macOS ") == true,
           "the bug form opens with the version and macOS filled in: \(bugFormURL())")

    print(failures == 0 ? "self-test passed (\(checks) checks)" : "self-test: \(failures) of \(checks) checks failed")
    exit(failures == 0 ? 0 : 1)
}

// Failing checks name a mouse event's type by its raw value.
extension PostedEvent: CustomDebugStringConvertible {
    var debugDescription: String {
        switch self {
        case .mouse(let t): "mouse(\(t.rawValue))"
        case .scroll(let x, let y, let p, let m): "scroll(\(x), \(y), \(p), \(m))"
        case .magnify(let m, let p): "magnify(\(m), \(p))"
        }
    }
}
