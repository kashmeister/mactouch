# Design decisions

Why MacTouch does things the way it does, what was tried or proposed instead, and what has to stay
true. Read the entry for an area before changing it: most of these were settled with hardware
logs, and the alternatives look reasonable until a real screen shows why not.

Each entry has:

- **Decision**: what MacTouch does, with the issue, pull request or commits.
- **Context**: the problem and the evidence.
- **Rejected**: the alternatives, and why.
- **Guardrails**: what must stay true, and the self-test checks that hold it.
- **Revisit if**: what would reopen it.

Add an entry when a change rejects a plausible alternative, adds a device-specific rule, or trades
code size, latency or safety. Newest first within each area.

## Size

### The core stays small; options earn their lines

- **Decision**: every feature is weighed against its lines. Behaviour a few screens need is off by
  default (Smooth Scroll and Zoom, Hold Left Button) and kept to one place in the code. Device
  quirks are described by rules or by an entry in `KnownDevices.swift`, not by branches through
  the engine. After the December 2026 round: about 5,600 lines with the self-test, 4,900 without.
- **Context**: the README compares source sizes with other drivers. A small core is easier to
  review and to trust with Accessibility and Input Monitoring permissions.
- **Rejected**: features added for one report without a second screen or user to confirm them.
- **Guardrails**: a pull request says what it adds to the line count. Single-use wrappers, caches
  that save microseconds and test seams in production code get removed during review.
- **Revisit if**: never as a rule; weigh each feature on its own.

## Title bars and window buttons

### A press the panel splits still drags the window (7283259)

- **Decision**: in a title bar, a touch that continues a tap and then moves drags the window with
  a single click instead of selecting (`pressMove`). Hit-tests look through windows at or above
  the cursor level, and through a Window Server window named "Cursor" (`passesThrough`).
- **Context**: on a CX158, title-bar drags failed when the pointer started on another display.
  The log showed `tap x1` at the press point, then 50 to 90 ms later a new touch at the same spot
  that continued the tap, so the drag became a double-click drag ("double-tap drag: select"),
  which does not move a window. The panel had dropped the resting finger for a moment. Also, right
  after MacTouch moves the pointer to another display, WindowServer can list the pointer itself as
  a 23 × 22 pt "Cursor" window, so the first contact was looked up as "down in Window Server" and
  not as a title bar.
- **Rejected**: debouncing lifts for every screen, which delays every tap; a CX158-only rule, as
  any panel can drop a contact for a moment.
- **Guardrails**: a double tap still zooms in a title bar and still selects words in text, because
  only a moved continuation changes. The Accessibility Keyboard's windows sit at the
  assistive-technology level, below the cursor's, and still receive touches. Self-test: "A press
  split by a dropped contact", "The pointer is not a window to land on".
- **Revisit if**: a title bar holds something selectable, or macOS stops listing the cursor as a
  window.

### Drags wait for a pointer arriving from another display (f9daa19, ae7e61b)

- **Decision**: when the pointer jumps from another display, a drag presses 150 ms later, when a
  one-shot timer fires, instead of at once. A lift before then is a tap if it moved 30 pt or
  less. A long press cannot fire while the press waits.
- **Context**: Return Pointer After Touch puts the pointer back on the mouse's display after each
  touch, so the next touch moves it across displays in one jump. Drags pressed right after that
  jump often failed to move the window; with the pointer already on the touch screen they were
  reliable. A mouse never presses that soon after reaching another display.
- **Rejected**: turning off Return Pointer After Touch for drags, which would leave the pointer on
  the touch screen; waiting for the next report to press, as a controller that stops reporting
  while the finger rests left the drag waiting until the hold fired. Taps do not wait.
- **Guardrails**: no wait when the pointer is already on the touched display. Self-test: "A drag
  presses at once…", "Lifting while a drag waits…", "The wait's timer presses for its own touch
  only".
- **Revisit if**: a macOS release delivers the pointer move before the press without waiting.

### A retry near the window buttons is a single click (e363022)

- **Decision**: within 20 pt of the close, minimise and zoom buttons every touch is a single
  click, and the next touch does not continue it. A title-bar press must move 20 pt before it
  drags. Full-screen windows are left out, as their buttons are hidden.
- **Context**: after a near miss on the close button, a quick retry continued the tap as a double
  click on the title bar, which zooms the window and moves its buttons out from under the finger.
  Fingers roll 15 pt or so on a press, which moved the window slightly.
- **Rejected**: enlarging the buttons' hit area, which would steal touches from the title bar.
- **Guardrails**: elsewhere in a title bar a double tap still zooms. Self-test: "Window buttons",
  "A finger rolling 15 pt in a title bar does not move the window", and a recorded log of taps on
  and around a Preview window's close button.
- **Revisit if**: macOS moves or resizes the window buttons.

### Under one-finger scroll, only the top of a window drags it

- **Decision**: under one-finger scroll, only the top 44 pt of a window (title bar or toolbar)
  drags at once; a finger elsewhere in the window scrolls, including on the background of
  fixed-size windows such as About This Mac.
- **Context**: a mouse drags About This Mac anywhere on its background.
- **Rejected**: dragging fixed-size windows by any bare background. It needs Accessibility calls
  on the most common touch (one on a window's content), and apps that expose little to
  Accessibility, such as many Java, Qt and Wine apps, would have their content read as bare
  background and their scrolls turned into window drags.
- **Guardrails**: under one-finger scroll, a finger on window content below the top 44 pt
  scrolls, whatever the window.
- **Revisit if**: users ask for it with more than one app, and it can be done without an
  Accessibility call per touch.

### Accessibility timeouts: 50 ms for touches, 1 s for the keyboard (fc5f80b)

- **Decision**: Accessibility calls made during a touch time out after 50 ms. Reading and
  restoring the Accessibility Keyboard's panels raises the timeout to 1 s while they run.
- **Context**: setting the messaging timeout on the system-wide element sets it for the whole
  process (AXUIElement.h), so the 50 ms meant for hit-tests also capped the keyboard's reads
  after wake or unlock, when AssistiveControl can be slow to answer.
- **Rejected**: a separate element with its own timeout per call site, which every Accessibility
  helper would then have to take.
- **Guardrails**: both changes happen on the main thread, so no touch sees the 1 s timeout. A
  keyboard button whose frame cannot be read is not clicked.
- **Revisit if**: touches stall on a slow app, or keyboard restores fail at 1 s.

## Gestures

### Pan and Zoom Together

- **Decision**: opt in to a second motion after the usual pinch or scroll decision. Require two
  consecutive reports above the other threshold. End both phases on lift without momentum.
- **Context**: keeping the first decision for the whole gesture prevents moving a canvas while
  changing its scale.
- **Rejected**: enabling it by default would add scrolling to off-centre pinches such as those in
  #5. Some apps also map scroll events to zoom.
- **Guardrails**: keep the initial classifier, gesture-only zoom and the Zoom-Key Apps exception.
  Self-test covers both orders, single-report jumps and ending both phases with smoothing on and off.
- **Revisit if**: the second motion triggers too easily on noisy panels.

### Smooth Scroll and Zoom is opt-in (#5, 7eb7370, 0c33d2d, 640fea9)

- **Decision**: per screen and off by default. When on, scrolls and zooms follow the fingers a
  quarter more than the screen's median report interval behind (8 to 25 ms; 12 ms until 8
  intervals are known), interpolated between reports and sampled a whole number of times per
  display frame. The delay is fixed when a gesture begins.
- **Context**: the ELAN `04f3:5512` reports at about 89 Hz against a 60 or 120 Hz display, so each
  report's move lands in whichever frame it falls in and scrolls step unevenly.
- **Rejected**: on by default, as screens that report in step with their display gain nothing and
  would pay the latency; a fixed 12 ms delay, which stepped at 60 Hz and with jitter at 89 Hz;
  HID value time stamps, which reports read over USB do not have, so times come from the engine's
  own clock; CVDisplayLink, deprecated on current macOS, so a `Timer` at the computed rate is used.
- **Guardrails**: off means no path, timer or delay at all. At the lift the scroll follows the
  fingers to where they lifted before its momentum starts. Self-test: "Smooth Scroll and Zoom",
  "The follow delay", the 89 Hz and 60 Hz jitter cases.
- **Revisit if**: a screen at the display's own rate shows uneven steps, or macOS offers a frame
  clock without deprecation warnings.

### Pinch or scroll is decided by spread against centre travel (#5, ac4930a, 9dfe285, 726e859)

- **Decision**: once either the spread or the centre of two fingers has moved 10 pt, it is a zoom
  if the spread changed more, otherwise a scroll. A zoom needs a 15 pt spread change and the next
  report to agree, and its first step at most doubles the size.
- **Context**: a pinch that holds one finger still moves the centre half as much as the spread, so
  with the old fixed thresholds most such pinches scrolled.
- **Rejected**: lower fixed thresholds, which turned two-finger taps and unsteady scrolls into
  zooms.
- **Guardrails**: a scroll starts on the same report as before. A finger's lift-off jump does not
  turn a two-finger tap into a zoom. Self-test: "Two fingers: spread and centre travel…".
- **Revisit if**: two-finger taps start zooming on a new panel.

### Hold Left Button is an option; Right Click stays the default (#2, 0e088af)

- **Decision**: Long Press ▸ Hold Left Button (per screen) makes a hold press the left button
  until the lift. Off by default.
- **Context**: web apps such as Home Assistant act on a held primary button, which a hold that
  right-clicks cannot reach.
- **Rejected**: replacing the right click, which is how most users right-click on a touchscreen.
- **Guardrails**: existing profiles keep right-clicking; two-finger tap still right-clicks.
  Self-test: "Hold Left Button: off unless chosen".
- **Revisit if**: a third hold action is requested; it would become a choice, not another toggle.

## Digitizers

### Contact collections are recognised by rule, not by device (#3, 522c1f8, 71dfc3c)

- **Decision**: contacts are read from every Finger collection, and from any collection with Tip
  Switch, X and Y directly in it, except one on the Digitizer page, a Pointer or Mouse, or a pen
  (a field only a pen has, or Tip Pressure, without a Contact Identifier). A Contact Identifier
  always makes a collection a finger. Azimuth is not a pen field. The log says once per screen
  which collections were read that way, and why any were passed over.
- **Context**: the Iiyama ProLite T2250MTS (Quanta `0408:3000`) reports its second contact in a
  collection labelled `0x01/0x42`. The pull request added a table entry for it; any controller can
  mislabel a contact the same way.
- **Rejected**: a per-device table; limiting the rule to collections inside the same application
  collection, as no Quanta descriptor is on record to show it would still match.
- **Guardrails**: pens and mouse emulation are never read as fingers. Device classification is
  unchanged. Self-test: "Contact collections", "The log says which test turned a collection
  down", a Stylus with a Contact Identifier.
- **Revisit if**: a pen with a Contact Identifier turns up, or a finger collection is rejected.

### The report descriptor tells packed copies from a usage range (#4, a476bcd, af62694, 35e1c50)

- **Decision**: when a field macOS gives with Report Count above 1 sends a value outside its
  logical range, MacTouch parses the device's report descriptor once for that element and reads
  the first copy only if the descriptor sends the usage more than once. Without a descriptor, or
  when it declares both, a range check decides. Values in range are never unpacked. The log says
  once per usage what was done, with the raw bytes.
- **Context**: the ELAN `04f3:5512` sends X and Y twice in one field. In user space every element
  of a usage range also reports a count above 1 (IOHIDFamily: `fillElementStruct`,
  `IOHIDDeviceClass.m initElements`), so element properties alone cannot tell the two apart; an
  early fix read the X of a usage range as 39 instead of 1319.
- **Rejected**: unpacking by Report Count alone (breaks usage ranges); the range check alone
  (misreads a range field whose value happens to fit a copy); keeping a parsed-layout cache per
  service, as the result is already stored on the element and a parse takes microseconds.
- **Guardrails**: the parser is bounded whatever the descriptor: at most 4096 usages recorded and
  256 per main item, with no overflow on hostile sizes. Self-test: "Copies or a usage range",
  "Hostile descriptors", "At 4096 usages the parser stops".
- **Revisit if**: a descriptor declares a usage both ways and the range check reads it wrong.

### Contact Count Maximum is read from every digitizer (#6, c9a20ea, 9fba53d, 7dcb19b, 02f24a3)

- **Decision**: on attach, and again when its display reconnects and 3 s and 8 s after a wake,
  MacTouch reads a digitizer's Contact Count Maximum feature report, then sets Input Mode, Surface
  Switch and Button Switch, in Windows's order. The read does not block: a 500 ms timeout, and a
  1 s backstop that sends the writes if that timeout never fires. A request during a run runs once
  after it. Devices MacTouch takes from macOS, and screens set to Not a Touchscreen, get no
  feature requests at all.
- **Context**: the Hotlotus `0712:0010` emulates a mouse until the host reads its Contact Count
  Maximum, as Windows does. A panel can reset its controller when its display sleeps.
- **Rejected**: a device-specific entry, as the read is what Windows does for every digitizer; a
  synchronous read, which held up MacTouch until USB gave up on a silent controller.
- **Guardrails**: `IOHIDDeviceGetReportWithCallback` takes its timeout in **milliseconds**, so
  `0.5` would mean none. The request object keeps the device and buffer alive through an unplug.
  Self-test: "Feature report lengths", "A digitizer is switched to multi-touch again when its
  display comes back".
- **Revisit if**: a digitizer misbehaves after the read, or Windows changes its order.

## USB controllers MacTouch takes from macOS

### One configure order for every taken device (4786e67)

- **Decision**: a taken device is configured again directly; only if it refuses is it
  unconfigured and configured again.
- **Context**: the CX156A refuses a configuration right after being unconfigured. The CX158 was
  tested with the same order, at launch and after a cold replug: it took the direct
  configuration and touch worked.
- **Rejected**: a per-controller choice of order in `KnownDevices.swift`, which would only add a
  setting for contributors to get wrong.
- **Guardrails**: the fallback stays, logged, for a device that refuses.
- **Revisit if**: a controller refuses both orders.

### The CX156A is read over raw USB, taken before macOS's HID driver (#1)

- **Decision**: like the CX158, the CX156A is taken from macOS the moment it appears, configured
  without interface drivers and read over IOUSBHost with its layout in `KnownDevices.swift`. Its
  mouse mode shares `0416:c169` with the CX158, so profiles and `--check` consider both.
- **Context**: the controller switches to mouse mode for good once macOS's HID driver reads it.
- **Rejected**: driving it through IOHIDManager, which is always too late.
- **Guardrails**: a raw interface's own profile is left out of vendor matching, so mouse-mode
  profiles match as before. Self-test: report layouts against recorded samples, and every
  driverless interface belongs to one entry.
- **Revisit if**: macOS gives a way to keep its HID driver off a device without taking it.

## Process

### How changes are merged

- **Decision**: contributors' commits are kept as they were written, merged with `--no-ff`, with
  follow-up fixes on top. Every commit builds without warnings and passes `--self-test`. Each
  change gets an independent review, and new self-test checks are shown to fail when the change
  is reverted (mutation testing).
- **Context**: credit stays with contributors, and `git bisect` works on every commit.
- **Rejected**: squashing contributions into one commit.
- **Revisit if**: never as a rule.
