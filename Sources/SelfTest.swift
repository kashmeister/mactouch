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

    // Momentum: the release speed leaves out the lift-off jump, and a finger that stopped gets none.
    let flick = (0..<8).map { (t: 100 + Double($0) * 0.01, dx: 0.0, dy: 10.0) } + [(t: 100.08, dx: 0.0, dy: -30.0)]
    let v = releaseVelocity(flick, at: 100.09)
    expect(v.map { abs($0.x) < 1e-6 && abs($0.y - 1000) < 1e-6 } == true, "release speed 1000 pt/s, without the lift-off jump: \(String(describing: v))")
    expect(releaseVelocity(flick, at: 100.2) == nil, "no momentum after the finger stopped")

    // Contact collections: Finger always; a wrongly labelled one with Tip Switch, X and Y; never a pen,
    // the device as a whole, or mouse emulation.
    func contact(_ page: UInt32, _ usage: UInt32, _ inputs: [(UInt32, UInt32)]) -> Bool {
        isContactCollection(HIDCollection(usage: HIDUsage(page, usage), inputs: Set(inputs.map { HIDUsage($0.0, $0.1) })))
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
    func why(_ page: UInt32, _ usage: UInt32, _ inputs: [(UInt32, UInt32)]) -> String {
        contactRejection(HIDCollection(usage: HIDUsage(page, usage), inputs: Set(inputs.map { HIDUsage($0.0, $0.1) }))) ?? "a contact"
    }
    for (page, usage, inputs, says) in [(UInt32(0x01), UInt32(0x02), tipXY, "Mouse"), (0x01, 0x01, tipXY, "Pointer"),
                                        (0x01, 0x42, tipXY + [(0x0D, 0x44)], "Barrel Switch"), (0x01, 0x42, tipXY + [(0x0D, 0x30)], "Tip Pressure"),
                                        (0x0D, 0x20, pen, "Digitizer page")] {
        let got = why(page, usage, inputs)
        expect(got.contains(says), "\(HIDUsage(page, usage)) turned down for its \(says): \(got)")
    }

    // The walk: a collection's inputs are the fields directly in it.
    func walk(_ els: [(Int, Int?, HIDElementInfo.Kind, UInt32, UInt32)]) -> Set<Int> {
        let collections = hidCollections(els.map { HIDElementInfo(cookie: $0.0, parent: $0.1, kind: $0.2, usage: HIDUsage($0.3, $0.4)) })
        return Set(collections.filter { isContactCollection($0.value) }.keys)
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

    // A field sent more than once reads as its first copy. ELAN 04f3:5512 (issue #4): X 0...2624 and
    // Y 0...1856, two 16-bit copies, Report Size given as 32. Values in range, the first element of a
    // usage range (Report Count 2, one field) and Report Count 1 stay as macOS gives them.
    let le = { (v: UInt64, n: Int) in (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64($0))) } }
    func first(_ v: Int, _ n: Int, size: Int, count: Int = 2, lo: Int = 0, hi: Int) -> Int {
        firstCopy(v, bytes: le(UInt64(truncatingIfNeeded: v), n), size: size, count: count, lo: lo, hi: hi)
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
    let gap = (v: 0x0105, bytes: le(0x0105, 2))
    expect(outOfRangeValue(gap.v, bytes: gap.bytes, size: 16, count: 2, lo: 0, hi: 200, layout: .unknown) == 5, "no descriptor: the range decides")
    expect(outOfRangeValue(gap.v, bytes: gap.bytes, size: 16, count: 2, lo: 0, hi: 200, layout: .ownField) == 261, "a field of its own is never unpacked")
    expect(outOfRangeValue(86443303, bytes: le(86443303, 4), size: 32, count: 2, lo: 0, hi: 2624, layout: .copies) == 1319, "declared copies: the first")
    expect(outOfRangeValue(86443303, bytes: le(86443303, 4), size: 32, count: 2, lo: 0, hi: 2624, layout: .both) == 1319, "declared both ways: the range decides")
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
    // The CX158 keeps the configure order it is known to work with; only the CX156A, which refuses a
    // configuration right after being unconfigured, is configured directly.
    for (name, directly) in [("CX158", false), ("CX156A", true)] {
        let r = knownControllers.first { $0.name == name }?.raw
        expect(r?.configureDirectly == directly, "\(name): configured \(directly ? "directly" : "after unconfiguring")")
    }
    let mouseSiblings = Set(siblingModes(of: USBID(0x0416, 0xC169)))
    expect(mouseSiblings == [USBID(0xEEEF, 0x2828), USBID(0x0416, 0xC168)], "0416:c169 shares a display with both digitizer modes: \(mouseSiblings)")

    print(failures == 0 ? "self-test passed (\(checks) checks)" : "self-test: \(failures) of \(checks) checks failed")
    exit(failures == 0 ? 0 : 1)
}
