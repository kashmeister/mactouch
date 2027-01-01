import AppKit
import ApplicationServices
import IOKit.pwr_mgt

// MARK: gesture state

enum Two { case undecided, scroll, zoom, combined }

// Require two consecutive samples above the second threshold to reject lift-off jumps.
struct SecondaryMotion {
    var pending = false
    mutating func confirmed(_ kind: Two, spread: Double, centre: Double, enabled: Bool) -> Bool {
        let crossed = enabled && ((kind == .scroll && spread > pinchTol) ||
                                  (kind == .zoom && centre > moveTol))
        defer { pending = crossed }
        return pending && crossed
    }
}
var secondaryMotion = SecondaryMotion()

func finishCombined(at c: CGPoint) {
    endScroll()
    scrollSamples = [] // a pinch ending off-centre must not fling the canvas
    endZoom(at: c)
}
enum Mode {
    case idle
    case pending(CGPoint, Int)      // one finger down, not yet tap/move/hold (start, timer seq)
    case held(CGPoint)              // one-finger scroll: held still; move = drag, lift = right click
    case dragging
    case scroll1                    // one-finger scroll: scrolling with one finger
    case two(CGPoint, Double, Two)  // last centroid, start time, gesture kind
    case swipe(CGPoint, CGPoint, Bool)   // 3+ fingers: origin, last centroid, action fired
    case done                       // gesture consumed; wait for all fingers up
}

let heldRightClickSecs = 0.5   // one-finger scroll: holding still this long after the hold right-clicks
let moveTol = 10.0, tapMaxSecs = 0.35, dblDist = 60.0, followTol = 20.0, pinchTol = 15.0, zoomKeyStep = log(1.25)
// A touch-down this soon after a tap, and this close to it, continues it: a double or triple tap, or,
// if it moves, a double- or triple-click drag (select by word or by line). Fingers land less precisely
// and come back more slowly than a mouse button, so the window is 0.75 s, or the system's double-click
// speed if that is slower.
func dblSecs() -> Double { max(0.75, NSEvent.doubleClickInterval) }
// A second try after a near miss also lands soon and close by, but on something else: that is a new
// click, not a double click (which a button may ignore and a file would open). Beyond a finger's
// wobble, a touch continues the last tap only if both land on the same element.
let tapWobble = 15.0
// A timeout set on the system-wide element is the whole process's (AXUIElement.h): 50 ms, so a touch
// never waits on a busy app. Reads that may wait longer raise it while they run (axTimeout).
let axTouchTimeout: Float = 0.05
let axSystem: AXUIElement = { let e = AXUIElementCreateSystemWide(); AXUIElementSetMessagingTimeout(e, axTouchTimeout); return e }()
func axTimeout(_ seconds: Float) { AXUIElementSetMessagingTimeout(axSystem, seconds) }
func element(at p: CGPoint) -> AXUIElement? {
    var e: AXUIElement?
    return AXUIElementCopyElementAtPosition(axSystem, Float(p.x), Float(p.y), &e) == .success ? e : nil
}
func continuesTap(_ p: CGPoint) -> Bool {
    let d = dist(p, lastTapPt)
    guard now() - lastTapTime < dblSecs(), d < dblDist else { return false }
    if d <= tapWobble || !AXIsProcessTrusted() { return true }
    guard let was = element(at: lastTapPt), let here = element(at: p) else { return true }
    if CFEqual(was, here) { return true }
    log("touch near the last tap, on something else: a new click")
    return false
}
// Except at a window's close, minimise and zoom buttons. A miss there lands on the title bar, and a
// retry within reach of it on the title bar or the button. As a double click on the title bar, it
// zooms or minimises the window, which moves the buttons from under the finger; on the button, a
// double or triple click seems not to count as a press (in one log a Preview window's close button
// took x2 and x3 taps, and closed only on a slower single one). Near the buttons each touch is a
// single click of its own, and the next touch does not continue it. Elsewhere on a title bar a
// double tap still zooms.
func pressClickCount(previous: Int64, nearButtons: Bool, lastNearButtons: Bool, continues: @autoclosure () -> Bool) -> Int64 {
    if nearButtons || lastNearButtons { return 1 }
    return continues() ? min(previous + 1, 3) : 1
}
// How far a touch moves before it drags or scrolls. A second tap may wobble more; so may a press in a
// title bar, where a finger rolling on a missed window button would otherwise nudge the window, and
// the button, away from it.
func pressMoveTol(clicks: Int64, titlebar: Bool) -> Double { clicks > 1 || titlebar ? followTol : moveTol }
// What a pending touch does once it moves: at a window edge, resize; after a tap, select by word or
// line (a double- or triple-click drag); with one-finger scroll outside drag apps, scroll; else drag.
// A title bar has nothing to select, and there a double-click drag does not move the window. Panels
// drop a resting finger for a moment (the CX158 for 50 to 90 ms, as it starts to slide), which splits
// one press-and-drag into a tap and a touch that continues it; in a title bar that touch moves the
// window with a single-click drag.
enum PressMove { case resize, select, scroll, drag }
func pressMove(edge: Bool, clicks: Int64, titlebar: Bool, oneFingerScroll: Bool, dragApp: Bool) -> PressMove {
    if edge { return .resize }
    if clicks > 1 && !titlebar { return .select }
    return oneFingerScroll && !dragApp ? .scroll : .drag
}
var slots: [Int: Slot] = [:]   // keyed by contact collection cookie (contactRejection, Touchscreens.swift)
var mode = Mode.idle, dirty = false, pressSeq = 0, lastN = 0
var lastPt = CGPoint.zero, twoStart = CGPoint.zero
var lastTapTime = 0.0, lastTapPt = CGPoint.zero, clicks: Int64 = 1
var pressClicks: Int64 = 1, dragClicks: Int64 = 1   // click count of this touch, and of the drag it made
var pressInTitlebar = false, pressNearButtons = false, lastTapNearButtons = false
var accX = 0.0, accY = 0.0
// As a finger lifts, its last report often jumps 10 pt or more, which would turn a tap into a drag
// (in a title bar, a small window move that slides the close button away). A move therefore counts
// only once the next report still has the finger down and moved. A tap clicks where the touch rested:
// the median of its reports.
var unconfirmedMove = false, restingPts: [CGPoint] = []
func confirmedMove(_ moved: Bool) -> Bool {
    defer { unconfirmedMove = moved }
    return moved && unconfirmedMove
}
var pinchStart = 0.0, pinchLast = 0.0, zoomKeyAcc = 0.0
var inDragApp = false, canHold = true, zoomHere = "gesture"   // decided per gesture from the window under the finger(s)
var edgeSnap: CGPoint?, dragOffset = CGPoint.zero   // window-edge resize: press point on the edge, finger offset
func shifted(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + dragOffset.x, y: p.y + dragOffset.y) }
let src = CGEventSource(stateID: .hidSystemState)

// MARK: event output

// The self-test records events here instead of posting them.
enum PostedEvent: Equatable { case mouse(CGEventType), scroll(Int32, Int32, ScrollPhase, MomentumPhase), magnify(Double, Int64) }
var recordedEvents: [PostedEvent]?
func recorded(_ e: PostedEvent) -> Bool {
    guard recordedEvents != nil else { return false }
    recordedEvents!.append(e); return true
}

func post(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton = .left, clickState: Int64 = 1) {
    if recorded(.mouse(type)) { return }
    guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
    if type != .mouseMoved { e.setIntegerValueField(.mouseEventClickState, value: clickState) }
    e.post(tap: .cghidEventTap)
}

var lastTouchTap = 0.0
func tap(_ p: CGPoint) {
    lastTouchTap = now()
    autoKeyboardTapped()
    recordTap(at: p)
    post(.mouseMoved, p)
    post(.leftMouseDown, p, clickState: clicks)
    post(.leftMouseUp, p, clickState: clicks)
    log("tap x\(clicks) at \(Int(p.x)),\(Int(p.y))")
}

/// What the next touch-down compares itself with: this tap's place, time, click count, and whether it
/// was at the window buttons.
func recordTap(at p: CGPoint) {
    clicks = pressClicks
    lastTapTime = now(); lastTapPt = p; lastTapNearButtons = pressNearButtons
}

func rightClick(_ p: CGPoint, _ why: String) {
    post(.mouseMoved, p)
    post(.rightMouseDown, p, .right)
    post(.rightMouseUp, p, .right)
    log("right click (\(why)) at \(Int(p.x)),\(Int(p.y))")
}

/// Starts a drag, unless the pointer has only just come from another display (see pointerSettled):
/// then the touch stays pending, and the drag presses at the settle deadline, or on the first report
/// after it if that comes sooner. It still starts where the finger landed, so the window catches up.
func startDrag(_ from: CGPoint, _ to: CGPoint, clicks n: Int64 = 1) {
    let since = pointerArrivedAt.map { now() - $0 }
    guard pointerSettled(since: since) else { awaitSettle(from, clicks: n, after: pointerSettle - (since ?? 0)); return }
    settleWait = nil
    dragClicks = n; lastTapTime = 0   // a tap after this drag starts afresh
    post(.mouseMoved, from)   // the press point, again, now that the display has taken the pointer
    post(.leftMouseDown, from, clickState: n); post(.leftMouseDragged, to, clickState: n)
    let jumped = since.map { ", \(Int($0 * 1000)) ms after the pointer came from another display" } ?? ""
    mode = .dragging; log("drag start\(n > 1 ? " (\(n == 2 ? "double" : "triple")-tap drag: select)" : "") at \(Int(from.x)),\(Int(from.y))\(jumped)")
}

// What a one-finger hold does once the long-press time has passed: press the left button (Hold Left
// Button), show the ring first (with one-finger scroll, and on the desktop, so that moving after the
// hold still drags), or right-click at once.
enum HoldAction { case leftButton, ring, rightClick }
func holdAction(leftButton: Bool, ring: Bool) -> HoldAction {
    leftButton ? .leftButton : ring ? .ring : .rightClick
}

// With Hold Left Button, a long press presses the left button instead of right-clicking, and the lift
// releases it: web apps such as Home Assistant dashboards act on a held primary button. Moving drags.
func holdLeftButton(_ p: CGPoint) {
    dragClicks = 1; lastTapTime = 0   // a tap after this starts afresh
    post(.leftMouseDown, p)
    mode = .dragging; log("hold at \(Int(p.x)),\(Int(p.y)): left button down until the lift")
}

// Posted events don't count as user activity, so a touch alone would never wake a sleeping display
// or reset the idle timer. Declaring activity does both.
var activityID: IOPMAssertionID = 0
func declareUserActivity() {
    _ = IOPMAssertionDeclareUserActivity("MacTouch touch" as CFString, kIOPMUserActiveLocal, &activityID)
}

func endGesture() {   // release anything held, e.g. when pausing or the controller goes away
    if case .dragging = mode { post(.leftMouseUp, shifted(lastPt), clickState: dragClicks) }
    if case .two(let c, _, .combined) = mode { finishCombined(at: c) }
    if case .two(let c, _, .zoom) = mode, zoomHere == "gesture" { endZoom(at: c) }   // never left mid-zoom
    if let c = zoomEnding { endZoom(at: c) }   // nor waiting for a lifted one to catch up
    mode = .idle
    endScroll(); stopMomentum()
    holdRing.hide()
    returnPointer(after: 0)
}

// MARK: pointer return

// Touch and mouse act like two pointers: a touch takes the pointer to the finger, and once the gesture
// is over the pointer goes back to where the mouse or trackpad left it, if that is on another display.
// Only once a mouse or trackpad has moved it: on a screen used by touch alone the pointer stays at the
// last touch. Touching the mouse during a touch hands the pointer over for good. The return waits
// 50 ms, so an app busy with the click still finds the pointer where it clicked. A momentum scroll
// does not hold it: it stays with the window it began in (see scroll).
var pointerHome: CGPoint?, handMovedPointer = false, returnSeq = 0
let returnDelay = 0.05

// A touch on a display the pointer is not on moves it there in one jump, and with the pointer returned
// after every touch, that is every touch. On a CX158 left of a MacBook, a window drag that pressed
// the button right after the jump often did not move the window, while with the pointer left on the
// touchscreen beforehand drags were reliable. A mouse never presses that soon after reaching another
// display: the display takes the pointer (its menu bar and Space become active) first. So a drag's
// press waits until pointerSettle after the jump; the drag then starts where the finger landed and the
// window catches up. Taps are not held back: clicks after the jump worked.
var pointerArrivedAt: Double?   // time of this touch's jump from another display, nil if none
let pointerSettle = 0.15
func pointerSettled(since: Double?) -> Bool { since.map { $0 >= pointerSettle } ?? true }

// A drag waiting for the pointer to settle. The controller may stop reporting while the finger rests,
// so a timer presses at the deadline rather than the next report.
// Each touch-down and lift ends the wait; the timer also checks it is still its touch, with one finger
// down (reports taken by pairing or calibration meanwhile can lift it unseen).
var settleWait: (from: CGPoint, clicks: Int64)?
func awaitSettle(_ from: CGPoint, clicks n: Int64, after delay: Double) {
    guard settleWait == nil else { return }   // already waiting: one timer per touch
    let seq = pressSeq
    settleWait = (from, n)
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        guard let w = settleWait, pressSeq == seq, lastN == 1 else { return }
        settleWait = nil   // so that startDrag, should the timer be a hair early, waits again
        switch mode {
        case .pending, .held: startDrag(w.from, shifted(lastPt), clicks: w.clicks)
        default: break
        }
    }
}

/// A finger that lifts while its drag waits for the pointer: a short move is still a tap (a double-tap
/// drag a double click), a longer one clicks nowhere, as a quick flick does.
func liftBeforeSettle(travel: Double, clicks n: Int64) -> (tap: Bool, what: String) {
    let drag = n > 1 ? "\(n == 2 ? "double" : "triple")-tap drag" : "drag"
    return travel > 3 * moveTol ? (false, "\(drag) of \(Int(travel)) pt not made")
                                : (true, "\(drag) of \(Int(travel)) pt made a tap x\(n)")
}

/// A long press counts only for a touch still at rest: not one whose drag is waiting to press.
func holdMayFire(canHold: Bool, clicks: Int64, dragWaiting: Bool) -> Bool { canHold && clicks == 1 && !dragWaiting }

func touchTakesPointer() {   // touch-down
    returnSeq += 1   // a touch before the last one's return keeps its home
    let at = CGEvent(source: nil)?.location
    let fromAfar = at.map { !CGDisplayBounds(targetDisplay()).contains($0) } ?? false
    pointerArrivedAt = fromAfar ? now() : nil; settleWait = nil
    guard cfg.returnPointer, handMovedPointer else { pointerHome = nil; return }
    // A pointer already on the touched display was put there to be used with it: it stays with the touch.
    if pointerHome == nil, fromAfar { pointerHome = at }
}

func returnPointer(after delay: Double = returnDelay) {
    guard pointerHome != nil else { return }
    returnSeq += 1
    let seq = returnSeq
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        guard seq == returnSeq, let home = pointerHome else { return }
        pointerHome = nil
        if let at = CGEvent(source: nil)?.location, dist(at, home) < 1 { return }
        post(.mouseMoved, home); log("pointer back to \(Int(home.x)),\(Int(home.y))")
    }
}

func handMoved() {   // a mouse or trackpad moved the pointer: from now on it is the mouse's
    handMovedPointer = true
    if pointerHome != nil { pointerHome = nil; log("pointer taken by the mouse") }
}

// Hold cue for one-finger scroll: once a hold registers, a ring under the finger fills over
// heldRightClickSecs. Moving while it shows drags; when it is full, the right click fires.
// "#RRGGBB" or "accent" (the system accent colour).
func color(_ spec: String) -> NSColor {
    if spec == "accent" { return .controlAccentColor }
    guard let v = UInt32(spec.dropFirst(), radix: 16) else { return .orange }
    return NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255,
                   blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

final class HoldRing {
    let size: CGFloat = 120   // wider than a fingertip, so the ring stays visible around it
    var window: NSWindow?
    let track = CAShapeLayer(), progress = CAShapeLayer()

    func show(at p: CGPoint, duration: Double) {
        let w = window ?? make()
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0   // CG is top-down, Cocoa bottom-up
        w.setFrame(NSRect(x: p.x - size / 2, y: primaryHeight - p.y - size / 2, width: size, height: size), display: false)
        progress.strokeColor = color(cfg.ringColor).cgColor
        let fill = CABasicAnimation(keyPath: "strokeEnd")
        fill.fromValue = 0; fill.toValue = 1; fill.duration = duration
        progress.removeAllAnimations()
        progress.strokeEnd = 1
        progress.add(fill, forKey: "fill")
        w.orderFrontRegardless()
    }

    func hide() { window?.orderOut(nil) }

    private func make() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size, height: size), styleMask: .borderless,
                         backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false; w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let v = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        v.wantsLayer = true
        let path = CGMutablePath()   // from 12 o'clock, clockwise
        path.addArc(center: CGPoint(x: size / 2, y: size / 2), radius: size / 2 - 10,
                    startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for (layer, color, width) in [(track, NSColor(white: 0, alpha: 0.35), 9.0), (progress, NSColor.white, 5.0)] {
            layer.path = path
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = width
            layer.lineCap = .round
            layer.contentsScale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
            v.layer?.addSublayer(layer)
        }
        w.contentView = v
        window = w
        return w
    }
}
let holdRing = HoldRing()

// Scrolls carry a trackpad's phases: began, changed and ended while fingers are down, then begin,
// continue and end for the momentum. macOS sends every event of such a scroll, momentum included, to
// the window where it began, so a momentum scroll keeps going there after the pointer has gone back
// to the mouse. (A scroll event's location would route it too, but moves the pointer there.) The
// momentum has to begin while the pointer is still at the touch.
enum ScrollPhase: Int64 { case none = 0, began = 1, changed = 2, ended = 4 }
enum MomentumPhase: Int64 { case none = 0, begin = 1, `continue` = 2, end = 3 }
var scrollPhaseOpen = false

func scroll(_ dx: Double, _ dy: Double, _ phase: ScrollPhase = .none, momentum: MomentumPhase = .none) {
    let dir = cfg.invertScroll ? -1.0 : 1.0
    accX += dx * cfg.scrollScale * dir; accY += dy * cfg.scrollScale * dir
    let ix = Int32(accX.rounded(.towardZero)), iy = Int32(accY.rounded(.towardZero))
    let marker = phase == .began || phase == .ended || momentum == .begin || momentum == .end   // sent even without movement
    if ix == 0 && iy == 0 && !marker { return }
    accX -= Double(ix); accY -= Double(iy)
    if recorded(.scroll(ix, iy, phase, momentum)) { return }
    guard let e = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: iy, wheel2: ix, wheel3: 0) else { return }
    e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
    e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
    e.post(tap: .cghidEventTap)
}

func beginScroll(at t: Double = now()) {
    scroll(0, 0, .began); scrollPhaseOpen = true
    scrollPath.begin(at: t, smooth: cfg.smoothGestures, interval: activeDevice?.reportTimes.interval)
}
func endScroll() {   // at once: the gesture turned into something else, or was cut short
    guard scrollPhaseOpen else { return }
    scrollEnding = false
    if scrollPath.active { postScrollStep(scrollPath.flush()) }   // catch up with the fingers first
    scroll(0, 0, .ended); scrollPhaseOpen = false
}
/// The fingers lifted: the scroll ends and its momentum starts. A smoothed scroll first follows the
/// fingers to where they lifted, over the next few samples rather than in one large step.
func liftScroll() {
    if scrollPath.active && !scrollPath.caughtUp { scrollEnding = true; followFingers(); return }
    finishScroll()
}
func finishScroll() { endScroll(); startMomentum() }

// MARK: smooth scroll and zoom

// Some panels report out of step with the display (the ELAN 04f3:5512 at about 89 Hz), so posting each
// report's move as it comes gives frames with one report's travel and frames with two. With Smooth
// Scroll and Zoom, a gesture follows the fingers' path a little behind them, sampled at a steady rate.
// Off by default: it adds latency, and while off nothing here runs (a path is only active once begun
// with smooth set). After tvlgiao's proposal in issues #4 and #5.

/// The intervals between a screen's reports while a finger is down, the last 16 of them. Gaps beyond
/// 4 to 40 ms are no report rate: reports merged by a busy main thread, or a finger resting on a panel
/// that only reports changes. Times are taken as commit runs, the same clock the paths use: HID values
/// carry their own time stamps, but reports read over USB (RawUSB.swift) do not.
struct ReportTimes {
    private(set) var intervals: [Double] = []
    private var last: Double?
    mutating func report(at t: Double, touching: Bool) {
        guard touching else { last = nil; return }   // a lift: the next touch starts afresh
        if let l = last {
            // Within 4 ms: the same frame's next report, on a panel that sends one report per contact
            // (hybrid mode). The frame started at the first.
            if t - l < reportGaps.lowerBound { return }
            if reportGaps.contains(t - l) {
                intervals.append(t - l)
                if intervals.count > 16 { intervals.removeFirst() }
            }
        }
        last = t
    }
    var interval: Double? { reportInterval(intervals) }
}
let reportGaps = 0.004...0.040

/// A screen's report interval: the median of its recent intervals, once there are 8 to go by.
func reportInterval(_ intervals: [Double]) -> Double? {
    let v = intervals.filter { reportGaps.contains($0) }.suffix(16).sorted(), n = v.count
    guard n >= 8 else { return nil }
    return n % 2 == 1 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2
}

/// How far behind the fingers a smoothed gesture follows. The path between two reports is only known
/// once the second arrives, so the delay must span a report interval, with a margin for jitter: a
/// quarter more. 14 ms at 89 Hz, 21 ms at 60 Hz; 12 ms until the interval is known. Fixed for each
/// gesture when it begins, so the delay never jumps during one.
func followDelay(interval: Double?) -> Double {
    guard let i = interval else { return 0.012 }
    return min(max(1.25 * i, 0.008), 0.025)
}

/// Samples per second: a whole number per display frame (an unknown refresh counts as 60), as many as
/// fit in 240 a second but at least two. A timer drifts against the display: with one sample per frame
/// some frames get none and some two, and with a ratio that is not whole the steps per frame alternate,
/// the very unevenness smoothing removes.
func followRate(refresh: Double) -> Double {
    let r = refresh > 0 ? refresh : 60
    return r * max(2, (240 / r).rounded(.down))
}

/// Where a path was at time t, interpolated between its points and held at its ends.
func pathPosition(_ path: [(t: Double, x: Double, y: Double)], at t: Double) -> CGPoint? {
    guard let last = path.last else { return nil }
    if t >= last.t { return CGPoint(x: last.x, y: last.y) }
    guard let i = path.lastIndex(where: { $0.t <= t }) else { return CGPoint(x: path[0].x, y: path[0].y) }
    let a = path[i], b = path[i + 1], f = (t - a.t) / max(b.t - a.t, 1e-9)
    return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
}

/// A smoothed gesture's travel since it began, as reported, and how much of it has been posted. Each
/// step posts the travel up to where the path was a delay ago, so the moves posted add up to the
/// path's position at that time: never past the last report, and all of it once flushed.
struct FollowedPath {
    private(set) var points: [(t: Double, x: Double, y: Double)] = []
    private(set) var sent = CGPoint.zero
    private(set) var caughtUp = true
    private(set) var delay = 0.012, interval = 0.0096
    var active: Bool { !points.isEmpty }

    /// Starts following from here, if smooth, a delay behind the fingers that suits the screen's report
    /// interval (nil: not yet known). Not smooth, the path stays inactive and posts nothing.
    mutating func begin(at t: Double, smooth: Bool, interval i: Double? = nil) {
        points = smooth ? [(t, 0, 0)] : []; sent = .zero; caughtUp = true
        delay = followDelay(interval: i); interval = i ?? delay / 1.25
    }

    /// Adds a report's move; returns whether there is travel to post, so the timer must run.
    @discardableResult
    mutating func add(_ dx: Double, _ dy: Double, at t: Double) -> Bool {
        guard let last = points.last else { return false }
        let t = max(t, last.t)
        // A finger held still once all is posted: the path is just where it rests, from now.
        if dx == 0 && dy == 0 && caughtUp { points = [(t, last.x, last.y)]; return false }
        // Some panels send nothing while a finger rests. The finger was still there until a report
        // interval ago: without that, the first move after the pause would be spread over the whole
        // pause, most of it already past the delay, and posted almost at once.
        if t - last.t > 2 * interval { points.append((t - interval, last.x, last.y)) }
        points.append((t, last.x + dx, last.y + dy)); caughtUp = false
        return true
    }

    /// The move to post at time t, and whether that catches up with the last report.
    mutating func step(at t: Double) -> (move: CGPoint, done: Bool) {
        guard !points.isEmpty else { return (.zero, true) }
        let q = t - delay
        if let i = points.lastIndex(where: { $0.t <= q }), i > 0 { points.removeFirst(i) }   // passed for good
        caughtUp = q >= points[points.count - 1].t
        return (advance(to: pathPosition(points, at: q)!), caughtUp)
    }

    /// The rest of the travel, at once; the path ends.
    mutating func flush() -> CGPoint {
        defer { points = []; caughtUp = true }
        guard let l = points.last else { return .zero }
        return advance(to: CGPoint(x: l.x, y: l.y))
    }

    private mutating func advance(to p: CGPoint) -> CGPoint {
        defer { sent = p }
        return CGPoint(x: p.x - sent.x, y: p.y - sent.y)
    }
}

// A scroll's path is the fingers' travel in points; a zoom's is the log of their spread in x, so that
// a given ratio zooms as much wherever along the pinch it happens. Once the fingers lift, a smoothed
// gesture still has a delay's travel to post: the timer posts it, then ends the gesture.
var scrollPath = FollowedPath(), zoomPath = FollowedPath(), zoomCentre = CGPoint.zero
var scrollEnding = false, zoomEnding: CGPoint?   // lifted, waiting for the path to catch up
var followTimer: Timer?   // runs only while a smoothed gesture has travel left to post

func followFingers() {
    guard followTimer == nil, recordedEvents == nil else { return }   // the self-test steps it itself
    let rate = followRate(refresh: CGDisplayCopyDisplayMode(targetDisplay())?.refreshRate ?? 0)
    let timer = Timer(timeInterval: 1 / rate, repeats: true) { _ in followTick() }
    RunLoop.main.add(timer, forMode: .common)
    followTimer = timer
}

func followTick(at t: Double = now()) {
    let s = scrollPath.step(at: t), z = zoomPath.step(at: t)
    postScrollStep(s.move); postZoomStep(z.move.x)
    if s.done && scrollEnding { finishScroll() }
    if z.done, let c = zoomEnding { endZoom(at: c) }
    if s.done && z.done { followTimer?.invalidate(); followTimer = nil }
}

func postScrollStep(_ m: CGPoint) { if m != .zero { scroll(m.x, m.y, .changed) } }
func postZoomStep(_ l: Double) { if l != 0 { magnify((exp(l) - 1) * cfg.zoomScale, phase: 2, at: zoomCentre) } }

func beginZoom(at c: CGPoint, time t: Double = now()) {
    magnify(0, phase: 1, at: c)
    zoomPath.begin(at: t, smooth: cfg.smoothGestures, interval: activeDevice?.reportTimes.interval); zoomCentre = c
}
func endZoom(at c: CGPoint) {   // at once
    zoomEnding = nil
    if zoomPath.active { postZoomStep(zoomPath.flush().x) }   // catch up with the fingers first
    magnify(0, phase: 4, at: c)
}
/// The fingers lifted from a zoom: as liftScroll.
func liftZoom(at c: CGPoint) {
    if zoomPath.active && !zoomPath.caughtUp { zoomEnding = c; followFingers(); return }
    endZoom(at: c)
}

// MARK: scroll momentum

// As on iOS, a scroll keeps going after the lift at the finger's speed, slowing by cfg.momentum every
// millisecond (0.998 is UIScrollView's normal rate), and a touch stops it.
var scrollSamples: [(t: Double, dx: Double, dy: Double)] = []   // this scroll's last 100 ms of moves
var momentum: (v: CGPoint, last: Double, timer: Timer)?, caughtMomentum = false

func fingerScroll(_ dx: Double, _ dy: Double, at t: Double = now()) {
    scrollSamples.removeAll { t - $0.t > 0.1 }
    scrollSamples.append((t, dx, dy))
    if scrollPath.active {   // Smooth Scroll and Zoom: the timer posts it
        if scrollPath.add(dx, dy, at: t) { followFingers() }
        return
    }
    scroll(dx, dy, .changed)
}

/// The finger's speed as it lifted, in points per second: its moves over the last 100 ms, leaving out
/// the last one (as a finger lifts its last report often jumps). Nil if it was not moving by then.
func releaseVelocity(_ s: [(t: Double, dx: Double, dy: Double)], at t: Double) -> CGPoint? {
    guard s.count >= 3, let last = s.last, t - last.t < 0.06 else { return nil }
    let moves = s.dropLast(), span = moves.last!.t - s.first!.t
    guard span > 0.005 else { return nil }
    let counted = moves.dropFirst()   // the first move's time only marks the start of the span
    return CGPoint(x: counted.reduce(0) { $0 + $1.dx } / span, y: counted.reduce(0) { $0 + $1.dy } / span)
}

func startMomentum() {
    defer { scrollSamples = [] }
    guard cfg.momentum > 0, let v0 = releaseVelocity(scrollSamples, at: now()) else { return }
    let speed = hypot(v0.x, v0.y), cap = min(1, 6000 / max(speed, 1))
    guard speed > 150 else { return }   // a slow release just stops
    let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in momentumTick() }
    RunLoop.main.add(timer, forMode: .common)
    momentum = (CGPoint(x: v0.x * cap, y: v0.y * cap), now(), timer)
    scroll(0, 0, momentum: .begin)
    log("momentum at \(Int(speed * cap)) pt/s")
}

func momentumTick() {
    guard var m = momentum else { return }
    let t = now(), dt = t - m.last, k = pow(cfg.momentum, dt * 1000)
    m.v = CGPoint(x: m.v.x * k, y: m.v.y * k); m.last = t
    guard hypot(m.v.x, m.v.y) > 15, cfg.momentum > 0 else { stopMomentum(); return }
    momentum = m
    scroll(m.v.x * dt, m.v.y * dt, momentum: .continue)
}

/// Stops the momentum scroll, if any; returns whether one was running.
@discardableResult
func stopMomentum() -> Bool {
    guard let m = momentum else { return false }
    m.timer.invalidate(); momentum = nil
    scroll(0, 0, momentum: .end)
    return true
}

// Trackpad-style magnify: NSEventTypeGesture (29) carrying kIOHIDEventTypeZoom (8). These CGEvent
// fields are private (110 = HID event type, 113 = magnification, 132 = phase), as used by Mac Mouse Fix.
let gestureType = unsafeBitCast(UInt32(29), to: CGEventType.self)
func field(_ n: UInt32) -> CGEventField { unsafeBitCast(n, to: CGEventField.self) }
func magnify(_ m: Double, phase: Int64, at p: CGPoint) {   // phase: 1 began, 2 changed, 4 ended
    if recorded(.magnify(m, phase)) { return }
    guard let e = CGEvent(source: nil) else { return }
    e.type = gestureType
    e.location = p
    e.setIntegerValueField(field(110), value: 8)
    e.setIntegerValueField(field(132), value: phase)
    e.setDoubleValueField(field(113), value: m)
    e.post(tap: .cghidEventTap)
}

// Presses a key like a keyboard does: modifier keys go down first and come up last, so the system
// never believes ⌃ or ⌘ stays held. (Approach from macTouchScreen.)
func keyCombo(_ code: CGKeyCode, _ flags: CGEventFlags) {
    func send(_ c: CGKeyCode, _ down: Bool, _ f: CGEventFlags) {
        guard let e = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: down) else { return }
        if c == 59 || c == 55 { e.type = .flagsChanged }
        e.flags = f
        e.post(tap: .cghidEventTap)
    }
    let mods: [(CGKeyCode, CGEventFlags)] = [(59, .maskControl), (55, .maskCommand)].filter { flags.contains($0.1) }
    var held: CGEventFlags = []
    for (m, f) in mods { held.insert(f); send(m, true, held) }
    send(code, true, flags); send(code, false, flags)
    for (m, f) in mods.reversed() { held.remove(f); send(m, false, held) }
}

func zoomKey(_ zoomIn: Bool) { keyCombo(zoomIn ? 24 : 27, .maskCommand) }   // Cmd+= / Cmd+-

// Launching Mission Control toggles it whatever the keyboard shortcuts are; argument "2" opens App
// Exposé for the frontmost app.
func missionControl(_ arguments: [String] = []) {
    let config = NSWorkspace.OpenConfiguration()
    config.arguments = arguments
    config.activates = false
    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"),
                                       configuration: config) { _, error in if let error { log("Mission Control: \(error)") } }
}

// Fires the swipe action once the fingers have travelled far enough; returns whether it fired.
// Directions follow the trackpad: fingers moving left show the Space to the right.
func swipeAction(_ dx: Double, _ dy: Double, at c: CGPoint) -> Bool {
    let b = CGDisplayBounds(targetDisplay())
    let needX = min(b.width * 0.1, 160), needY = min(b.height * 0.12, 120)
    let arrows: CGEventFlags = [.maskControl, .maskSecondaryFn]   // exactly the system shortcut's flags
    post(.mouseMoved, c)   // act on the touched display
    if abs(dx) > needX && abs(dx) > 1.5 * abs(dy) {
        keyCombo(dx < 0 ? 124 : 123, arrows); log("swipe \(dx < 0 ? "left: next" : "right: previous") Space")
    } else if abs(dy) > needY && abs(dy) > 1.5 * abs(dx) {
        if dy < 0 { missionControl(); log("swipe up: Mission Control") } else { missionControl(["2"]); log("swipe down: App Exposé") }
    } else { return false }
    return true
}

func pinch(_ d: Double, at c: CGPoint, time t: Double = now()) {
    defer { pinchLast = d }
    guard pinchLast > 0 else { return }
    switch zoomHere {
    case "keys":
        zoomKeyAcc += log(d / pinchLast) * cfg.zoomScale
        while zoomKeyAcc > zoomKeyStep { zoomKey(true); zoomKeyAcc -= zoomKeyStep }
        while zoomKeyAcc < -zoomKeyStep { zoomKey(false); zoomKeyAcc += zoomKeyStep }
    case "gesture":
        if zoomPath.active {   // Smooth Scroll and Zoom: the timer posts it
            zoomCentre = c
            if d > 0 && zoomPath.add(log(d / pinchLast), 0, at: t) { followFingers() }
            return
        }
        magnify((d / pinchLast - 1) * cfg.zoomScale, phase: 2, at: c)
    default: break
    }
}

/// Two fingers' moves since they landed decide what they do: a pinch changes their spread more than
/// it moves their centre, a scroll moves the centre with little change of spread. Most pinches hold one
/// finger still and move the other, which changes the spread twice as much as it moves the centre, so
/// a pinch wins whenever the spread has changed more, even after the centre passed moveTol. The spread
/// must pass pinchTol, more than moveTol because two fingers wobble independently: a smaller threshold
/// took two-finger taps and unsteady scrolls as pinches. A one-finger pinch reaches it with its centre
/// moved 7.5 pt.
func twoFingerKind(spread dd: Double, centre dc: Double, zoom: Bool) -> Two {
    if zoom && dd > pinchTol && dd > dc { return .zoom }
    return dc > moveTol ? .scroll : .undecided
}

/// As a finger lifts, its last report often jumps, which would make a two-finger tap a pinch: a pinch
/// counts only once the next report agrees (see confirmedMove). A scroll starts at once, as before.
func confirmedTwoFingerKind(spread dd: Double, centre dc: Double, zoom: Bool) -> Two {
    let kind = twoFingerKind(spread: dd, centre: dc, zoom: zoom)
    let confirmed = confirmedMove(kind == .zoom)
    return kind == .zoom && !confirmed ? .undecided : kind
}

/// The spread a zoom starts from: the spread at touch-down, so the fingers' travel before the pinch
/// was recognised counts, but its first step at most doubles the size. A ghost contact can land next
/// to a finger, and a spread near 0 would make the first step huge (or a burst of ⌘+). Pinching in is
/// bounded anyway: a step can never shrink by the whole size.
func zoomAnchor(touchDown: Double, now d: Double) -> Double { max(touchDown, d / 2) }

/// A touch-down cannot wait for a lifted gesture to catch up: that ends now. Then the touch stops any
/// momentum scroll; returns whether it stopped one.
func touchStopsScrolls() -> Bool {
    if scrollEnding { finishScroll() }   // its momentum starts, for the touch to catch
    if let c = zoomEnding { endZoom(at: c) }
    return stopMomentum()
}

// MARK: gesture recognition, run once per HID report

func commit() {
    dirty = false
    var tipped = slots.sorted { $0.key < $1.key }.filter { $0.value.tip }
    if profileMode(activeProfile) == .single { tipped = Array(tipped.prefix(1)) }   // a screen set to single touch
    let fracs = tipped.map { frac($0.value) }
    let active = fracs.map(toScreen)
    let n = active.count
    activeDevice?.reportTimes.report(at: now(), touching: n > 0)
    defer {
        lastN = n; if n == 1 { lastPt = active[0] }
        if case .held = mode {} else { holdRing.hide() }
    }
    if pairing.active { pairing.feed(tipped.first?.value); return }
    if calibrator.active { calibrator.feed(tipped.map { panel($0.value) }); return }
    if piano.active {
        piano.feed(Dictionary(uniqueKeysWithValues: slots.filter { $0.value.tip }.map { ($0.key, toScreen(frac($0.value))) }))
        return
    }
    if sketch.active {   // a gesture is drawn if it starts while drawing, or on the drawing's bar
        if n > 0 && lastN == 0 { sketch.capturing = !sketch.overlay || sketch.drawing || sketch.onBar(active[0]) }
        if sketch.capturing || sketch.hasFingers {
            sketch.feed(Dictionary(uniqueKeysWithValues: slots.filter { $0.value.tip }.map { ($0.key, toScreen(frac($0.value))) }))
            if n == 0 { sketch.capturing = false }
            return
        }
    }
    if probe {
        if n != lastN || n > 0 { log("contacts=\(n) " + active.map { "\(Int($0.x)),\(Int($0.y))" }.joined(separator: " ")) }
        return
    }
    if cfg.paused { mode = .idle; return }
    if n > 0 && lastN == 0 {   // touch-down
        caughtMomentum = touchStopsScrolls()   // a tap that stops a scroll does nothing else, as on iOS
        let asleep = CGDisplayIsAsleep(targetDisplay()) != 0
        declareUserActivity()
        if asleep { mode = .done; log("touch woke the display"); return }   // wake only, like a phone
        touchTakesPointer()
    }
    switch n {
    case 0:
        switch mode {
        case .pending(let s, _) where settleWait != nil:
            let lift = liftBeforeSettle(travel: dist(lastPt, s), clicks: pressClicks)
            log("lifted before the pointer settled on the touched display: \(lift.what)")
            if lift.tap { tap(median(restingPts)) }
            settleWait = nil
        case .pending(let s, _):
            // An unconfirmed move far beyond the lift-off jump is a quick flick: better no click than one
            // where it started.
            if unconfirmedMove && dist(lastPt, s) > 3 * moveTol { log("flick too short to scroll or drag") }
            else if caughtMomentum { log("tap stopped the scroll") }
            else { tap(median(restingPts)) }
        case .held(let s): rightClick(s, "long press")
        case .dragging:
            post(.leftMouseUp, shifted(lastPt), clickState: dragClicks); log("drag end at \(Int(lastPt.x)),\(Int(lastPt.y))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { rememberKeyboard() }   // the keyboard may have moved
        case .swipe(_, _, let fired): if !fired { log("swipe end (too short)") }
        case .scroll1: log("scroll end (1 finger)"); liftScroll()
        case .two(let c, let t0, let kind):
            switch kind {
            case .combined: finishCombined(at: c); log("pan + zoom end")
            case .zoom: if zoomHere == "gesture" { liftZoom(at: c) }; log("zoom end")
            case .scroll: log("scroll end"); liftScroll()
            case .undecided: if cfg.twoFingerTap && now() - t0 < tapMaxSecs { rightClick(twoStart, "two-finger tap") }
            }
        default: break
        }
        mode = .idle
        returnPointer()
    case 1:
        let p = active[0]
        switch mode {
        case .idle:
            post(.mouseMoved, p)
            dragOffset = .zero; restingPts = [p]; unconfirmedMove = false
            edgeSnap = edgeGrab(p)
            let win = windowAt(p), app = win?.owner ?? ""
            let onTitlebar = win.map { $0.layer == 0 && p.y - $0.frame.minY < cfg.titlebar } ?? false
            let onDesktop = win == nil   // nothing to scroll there: select and move icons instead
            inDragApp = cfg.dragApps.contains(app) || onTitlebar || edgeSnap != nil || onDesktop
            canHold = !inDragApp || onDesktop   // in title bars, drag apps and at edges a press is only ever a drag
            if inDragApp { log("down \(onDesktop ? "on the desktop" : "in " + app)\(edgeSnap != nil ? " window edge" : onTitlebar ? " title bar" : ""): drag mode") }
            pressInTitlebar = onTitlebar && edgeSnap == nil
            let nearTop = win.map { $0.layer == 0 && p.y - $0.frame.minY < buttonBand } ?? false
            let buttons = nearTop && AXIsProcessTrusted() ? windowButtons(of: element(at: p)) : nil
            pressNearButtons = buttons.map { nearWindowButton(p, $0.frames, fullScreen: $0.fullScreen) } ?? false
            if pressNearButtons { log("down near \(app)'s window buttons: a single click") }
            pressClicks = pressClickCount(previous: clicks, nearButtons: pressNearButtons, lastNearButtons: lastTapNearButtons,
                                          continues: continuesTap(p))
            pressSeq += 1
            let seq = pressSeq
            mode = .pending(p, seq)
            DispatchQueue.main.asyncAfter(deadline: .now() + cfg.hold) {   // a second or third tap never holds
                guard case .pending(let s, let q) = mode, q == seq,
                      holdMayFire(canHold: canHold, clicks: pressClicks, dragWaiting: settleWait != nil) else { return }
                switch holdAction(leftButton: cfg.holdLeftButton, ring: cfg.oneFingerScroll || inDragApp) {
                case .leftButton: holdLeftButton(s)   // no ring: there is no right click to wait for
                case .ring:
                    mode = .held(s); log("hold at \(Int(s.x)),\(Int(s.y))")
                    holdRing.show(at: s, duration: heldRightClickSecs)
                    // Still holding without moving: right click now rather than waiting for the lift.
                    DispatchQueue.main.asyncAfter(deadline: .now() + heldRightClickSecs) {
                        guard case .held(let h) = mode, pressSeq == seq else { return }
                        holdRing.hide(); rightClick(h, "long press"); mode = .done
                    }
                case .rightClick: rightClick(s, "long press"); mode = .done
                }
            }
        case .pending(let s, _):
            let moved = dist(p, s) > pressMoveTol(clicks: pressClicks, titlebar: pressInTitlebar)
            if !moved && restingPts.count < 30 { restingPts.append(p) }   // the first quarter second or so is plenty
            if confirmedMove(moved) {
                switch pressMove(edge: edgeSnap != nil, clicks: pressClicks, titlebar: pressInTitlebar,
                                 oneFingerScroll: cfg.oneFingerScroll, dragApp: inDragApp) {
                case .resize:   // press on the edge, then keep the finger's offset
                    let snap = edgeSnap ?? s
                    dragOffset = CGPoint(x: snap.x - s.x, y: snap.y - s.y)
                    startDrag(snap, shifted(p))   // which moves the pointer onto the edge first
                case .select: startDrag(lastTapPt, p, clicks: pressClicks)
                case .scroll:
                    mode = .scroll1; accX = 0; accY = 0; scrollSamples = []
                    beginScroll(); fingerScroll(p.x - s.x, p.y - s.y); log("scroll start (1 finger)")
                case .drag:
                    if pressClicks > 1 { log("moving soon after a tap, in a title bar: a window drag, not a double-click drag") }
                    startDrag(s, p)
                }
            }
        case .held(let s):
            if confirmedMove(dist(p, s) > moveTol) { startDrag(s, p) }
        case .dragging:
            if p != lastPt { post(.leftMouseDragged, shifted(p), clickState: dragClicks) }
        case .scroll1:
            if lastN == 1 { fingerScroll(p.x - lastPt.x, p.y - lastPt.y) }
        default: break   // one finger left over from a two-finger gesture
        }
    default:
        let c = CGPoint(x: active.map(\.x).reduce(0, +) / Double(n), y: active.map(\.y).reduce(0, +) / Double(n))
        let d = dist(active[0], active[1])
        let minFingers = cfg.swipes == "4" ? 4 : 3
        if case .scroll1 = mode { endScroll() }   // a second finger: what follows is a new gesture
        if case .swipe(let origin, let last, var fired) = mode {
            // Finger count changed: shift the origin so the travel so far is kept, not the centroid jump.
            let o = n == lastN ? origin : CGPoint(x: origin.x + c.x - last.x, y: origin.y + c.y - last.y)
            if !fired && n >= minFingers { fired = swipeAction(c.x - o.x, c.y - o.y, at: c) }
            mode = .swipe(o, c, fired)
            return
        }
        if cfg.swipes != "off" && n >= 3 {
            var start = false
            switch mode {
            case .two(_, _, .undecided), .idle, .pending, .held, .scroll1, .dragging: start = true
            default: break
            }
            if start {
                if case .dragging = mode { post(.leftMouseUp, shifted(lastPt)) }
                mode = .swipe(c, c, false); log("swipe start (\(n) fingers)")
                return
            }
        }
        switch mode {
        case .two(let last, let t0, var kind):
            if n == lastN {   // finger count changed -> re-anchor instead of jumping
                if case .undecided = kind {
                    let dd = abs(d - pinchStart), dc = dist(c, twoStart), moved = { "spread \(Int(dd)) pt, centre \(Int(dc)) pt" }
                    switch confirmedTwoFingerKind(spread: dd, centre: dc, zoom: cfg.zoom != "off") {
                    case .combined: break // only a secondary motion can enter this state
                    case .zoom:
                        kind = .zoom; pinchLast = zoomAnchor(touchDown: pinchStart, now: d); zoomKeyAcc = 0
                        let app = windowAt(c)?.owner ?? ""
                        zoomHere = cfg.zoomKeyApps.contains(app) ? "keys" : cfg.zoom
                        if zoomHere == "gesture" { beginZoom(at: c) }
                        log("zoom start (\(zoomHere)) in \(app), \(moved())")
                    case .scroll:
                        if cfg.panAndZoom {
                            zoomHere = cfg.zoom
                            if !cfg.zoomKeyApps.isEmpty && cfg.zoomKeyApps.contains(windowAt(c)?.owner ?? "") { zoomHere = "keys" }
                        }
                        kind = .scroll; scrollSamples = []; beginScroll(); log("scroll start (\(n) fingers), \(moved())")
                    case .undecided: break
                    }
                }
                if cfg.panAndZoom && secondaryMotion.confirmed(kind, spread: abs(d - pinchStart), centre: dist(c, twoStart),
                                             enabled: n == 2 && zoomHere == "gesture" && d > 0) {
                    if kind == .scroll {
                        pinchLast = zoomAnchor(touchDown: pinchStart, now: d)
                        beginZoom(at: c)
                    } else {
                        scrollSamples = []
                        beginScroll()
                    }
                    log("pan + zoom start from \(kind)")
                    kind = .combined
                }
                switch kind {
                case .combined:
                    guard n == 2 else { mode = .two(c, t0, kind); return }
                    fingerScroll(c.x - last.x, c.y - last.y)
                    if d > 0 && d != pinchLast { pinch(d, at: c) }
                case .scroll: fingerScroll(c.x - last.x, c.y - last.y)
                case .zoom: pinch(d, at: c)
                case .undecided: break
                }
            } else {
                secondaryMotion = SecondaryMotion()
                twoStart = c; pinchStart = d; pinchLast = d; unconfirmedMove = false
            }
            mode = .two(c, t0, kind)
        case .done: break
        default:
            if case .dragging = mode { post(.leftMouseUp, shifted(lastPt)) }
            secondaryMotion = SecondaryMotion()
            twoStart = c; pinchStart = d; pinchLast = 0; accX = 0; accY = 0; unconfirmedMove = false
            post(.mouseMoved, c)
            mode = .two(c, now(), .undecided)
        }
    }
}
