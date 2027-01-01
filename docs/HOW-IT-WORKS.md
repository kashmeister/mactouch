# How MacTouch works

The details behind the [README](../README.md): how each kind of touch controller is read, the exact
gesture rules, and the reasons for them. Design choices and rejected alternatives are in
[DECISIONS.md](DECISIONS.md).

- [Why it exists](#why-it-exists)
- [Overview](#overview)
- [Touch controllers](#touch-controllers)
- [Gestures](#gestures)
- [Touchscreens and profiles](#touchscreens-and-profiles)
- [Sleep, wake and the lock screen](#sleep-wake-and-the-lock-screen)
- [Accessibility Keyboard](#accessibility-keyboard)
- [Calibration](#calibration)
- [Music](#music)
- [Whiteboard and Draw on Screen](#whiteboard-and-draw-on-screen)

## Why it exists

macOS has no touchscreen support. A HID multi-touch digitizer is claimed by the generic HID driver,
but touches go nowhere: the pointer does not move and nothing clicks. Screens that emulate a mouse
do move the pointer, but on the wrong display whenever there is more than one. Other drivers fix the
first case (see [Alternatives](../README.md#alternatives)); MacTouch handles all three in about
5,600 lines of Swift (4,900 without its self-test), with per-app behaviour, two-finger scrolling,
calibration and per-screen settings.

## Overview

MacTouch reads each touch screen's contacts, maps them onto that screen's display, turning them with
the display's rotation and applying the screen's calibration, and posts mouse, scroll and gesture
events with CGEvent.

Only one screen drives the gestures at a time: the one whose touch starts while nothing else is
touched.

Reading HID controllers needs Input Monitoring; posting events, and filtering a single-touch
screen's own events, needs Accessibility.

## Touch controllers

MacTouch handles four kinds of touch controller and tells them apart when they connect:

| Kind | What macOS does with it | Example |
|---|---|---|
| HID multi-touch digitizer, the kind Windows drives without a driver | Claims it with its generic HID driver, but nothing happens on touch | Wisecoco 3840 × 1100 bar display: ILITEK controller, USB `222a:0001`, 10 contacts |
| Single-touch screen that presents an absolute-position mouse | Drives it, but puts each touch on whichever display the cursor is on | CX158 portable monitor in mouse mode, USB `0416:c169` |
| Multi-touch interface macOS attaches no driver to | Nothing: the controller refuses the request for its HID descriptor | CX158 in digitizer mode, USB `eeef:2828`, 10 contacts |
| Multi-touch digitizer that falls back to mouse mode once macOS's HID driver reads it | Drives it as a mouse after about 5 s, on whichever display the cursor is on | CX156A portable monitor ("MTouch"): digitizer mode USB `0416:c168`, mouse mode `0416:c169`, 10 contacts |

### HID digitizers

Digitizers are opened with IOHIDManager, without seizing them; MacTouch reads the finger slots of
each report: tip switch, X and Y. As Windows does when a digitizer attaches, MacTouch reads its
Contact Count Maximum feature and sets its Input Mode feature to multi-touch, where it has them;
some controllers send only mouse reports until then. It does so again when the screen's display
connects or the displays wake, as a panel can reset its controller when it powers down.

The usual layout is a Finger collection (usage page `0x0D`, usage `0x22`) holding tip switch and
X/Y. MacTouch also reads a contact from any collection with Tip Switch, X and Y directly in it that
is not on the Digitizer page, not a Pointer or Mouse, and not a pen (a pen-only field or Tip
Pressure, without a Contact Identifier). The Iiyama ProLite T2250MTS (Quanta controller, USB
`0408:3000`) needs this: it reports its second contact outside the usual Finger collection.

The log (**Open Log** in the menu) says once per screen when MacTouch reads contacts from a
collection other than Finger, when a collection with Tip Switch, X and Y is not read as a contact
(and why, for example a pen), and when a field sends a value outside its declared range, with the
raw bytes and how the report descriptor lays the field out.

The Hotlotus controller, USB `0712:0010`, in the UPERFECT 15.6" portable touch display (PDS-565),
is a digitizer that emulates a mouse until the host reads its Contact Count Maximum. MacTouch does
that when it connects, and again when its display connects or wakes.

### Single-touch screens

A screen that presents an absolute-position mouse would otherwise move the pointer itself, on
whichever display the cursor is on. While MacTouch drives one (paired, display connected, not
paused) it takes the device from macOS for itself (an exclusive HID open), reads it the same way,
and posts its own events on the paired display. When MacTouch stops driving it, or quits, macOS
handles it again. Should taking it fail, an event tap drops the clicks macOS makes from it instead.

Single-touch screens are left to macOS until they are paired. New ones start with One-Finger Scroll
on, as one finger is all they have to scroll with.

### Interfaces without a driver

These are opened directly with IOUSBHost, which needs no driver or entitlement for an interface
nobody has claimed, and their reports are decoded with the layout listed for the controller in
`Sources/KnownDevices.swift`. [CONTRIBUTING.md](../CONTRIBUTING.md) explains how to work out a new
layout with `MacTouch --capture`.

For a controller that changes mode once macOS's HID driver reads it, like the CX158 and the CX156A,
MacTouch also takes the whole USB device from macOS the moment it appears and configures it without
interface drivers, so that driver never gets to it. Configuring the device again removes any
drivers already on the interfaces; a device that refuses is unconfigured and configured again. The
configuration is tried first because the CX156A refuses one right after being unconfigured.

Report layouts:

| Controller | Layout |
|---|---|
| CX158 | Report ID 1, ten 5-byte contact slots (finger-down bit, contact ID, X 0–32767, Y 0–20479), then the contact count |
| CX156A | The same layout, with X 0–1920 and Y 0–1080 |

### CX158 and CX156A modes

The CX158 is the model name the panel reports; it is sold under several brands, for example the
UPERFECT 14" OLED 3K portable monitor. Its controller picks a mode each time it powers up. It stays
in digitizer mode (multi-touch) only if macOS's own HID driver never gets its touch interface;
otherwise it switches to mouse mode within a second, and only removing power changes that.
MacTouch takes the USB device from macOS within a few milliseconds of it appearing and sets it up
without drivers for its interfaces, which kept digitizer mode on 4 of 5 power-ups in testing;
MacTouch restarts keep it too. Software cannot power-cycle it: macOS does not give up the monitor's
USB hub.

When touch on the CX158 keeps dropping out, many USB transaction errors in the kernel log mean a
bad USB 2.0 link: the monitor's built-in hub keeps being reset and takes the touch controller with
it. On the reference setup, moving the cable to the Mac's other USB-C port stopped the errors, and
the controller then came up in digitizer mode, which MacTouch reads directly.

The CX156A's controller always powers up in digitizer mode, and stays there as long as MacTouch
takes the device before macOS's HID driver reads it.

## Gestures

The gesture table is in the [README](../README.md#gestures). The rules behind it:

### Taps

A tap clicks on lift, where the finger rested (the median of its positions), so a hold can still
become a right click. As a finger lifts, many panels report one last position 10 pt or more away; a
move counts only once the next report confirms it, so that jump never turns a tap into a drag.

### Double taps and selecting text

A touch that lands within 0.75 s (or the system's double-click speed, if slower) and 60 pt of a tap
continues it: lifted, it is a double or triple click; moved, it selects by word or by line, so text
can be selected without turning one-finger scroll off. It may wobble 20 pt before it counts as
moving, and it never turns into a hold.

More than 15 pt from the tap, it continues it only if it lands on the same thing (by
Accessibility): a quick second try after a near miss, on the button next to it, is a click of its
own, not a double click.

### Window buttons and title bars

Within 20 pt of a window's close, minimise and zoom buttons every touch is a single click, and the
next one does not continue it: a retry after a miss would otherwise double-click the title bar,
which zooms the window and moves its buttons out from under the finger. Elsewhere on a title bar,
and in full-screen windows, a double tap still zooms or double-clicks.

Moved in a title bar, a touch that continues a tap drags the window instead of selecting: panels
drop a resting finger for a moment, which splits one press into a tap and a second touch.

### Where one finger drags instead of scrolling

With one-finger scroll, some places need an immediate drag instead of a scroll. MacTouch looks up
the window under the finger at touch-down:

- the desktop drags at once, so icons can be selected and moved;
- the top 44 pt of a normal window (title bar or toolbar) drags at once, so windows move. A press
  there must move 20 pt before it drags (10 pt elsewhere), so a finger rolling on a missed window
  button does not nudge the window;
- within 12 pt of a window's side or bottom edge, or just above its top edge, the drag resizes the
  window. Touches scatter by about that much, so MacTouch moves the press onto the edge and keeps
  the finger's offset while you drag;
- in drag apps one finger always drags. The default is `AssistiveControl`, the macOS Accessibility
  Keyboard. Add apps whose sliders move the wrong way under scrolling, such as `eqMac`.

On the desktop a hold right-clicks too, unless **Long Press ▸ Hold Left Button** is on: the ring
shows there whether or not one-finger scroll is on, so moving while it shows drags as usual. In
title bars, drag apps and at window edges a press only ever drags.

### Holds and long press

With one-finger scroll, a ring appears under the finger when the hold registers (0.6 s by default)
and fills over the next 0.5 s. Move while it shows to drag; when it is full, the right click fires.
Its colour is set under **Hold Ring Color** in the menu; the default is a warm gauge orange.

**Long Press ▸ Hold Left Button** makes a hold press the left button instead of right-clicking, and
keeps it down until the finger lifts, for web apps that act on a held button, such as Home
Assistant dashboard cards. A move before the hold still scrolls or drags as usual. No ring shows,
as there is no right click to wait for, and the web app adds its own hold time on top: Home
Assistant's 0.5 s makes about 1.1 s in all with the default long press. A long press then never
right-clicks: use a two-finger tap (**Two-Finger Tap Right-Clicks**) for that, which single-touch
screens lack.

### Pointer return

Touch and the mouse or trackpad act as two pointers. A touch takes the pointer to the finger, and as
the gesture ends it goes back to where the mouse or trackpad left it, so there is no need to bring
it back from the touch screen. If the mouse left it on the touch screen's own display, it stays with
the touch. Moving the mouse during a touch keeps the pointer where it is, and on a Mac used by touch
alone (no mouse or trackpad has moved the pointer since MacTouch started) it stays at the last
touch. Hover effects end when the pointer leaves: a menu on a web page that opens on hover closes
again. Turn it off under **Return Pointer After Touch** in the menu.

A drag that begins as the pointer arrives from another display presses the button only 150 ms after
the pointer got there, as a mouse would: window drags pressed sooner often left the window where it
was. The window then catches up with the finger. A finger lifted before then taps if it moved little
(a quick double-tap drag double-clicks) and clicks nothing if it moved farther; the log says which.

### Scrolling and momentum

Scrolls carry a trackpad's phases (began, changed, ended, then momentum), so apps treat them as
trackpad scrolls: lists stretch at their ends and spring back. A scroll goes to the window where it
started, as on a trackpad, so it and its momentum stay with that window after the pointer has gone
back.

Lifted while scrolling, the scroll keeps going and slows down, as on iOS; a touch stops it without
clicking. By default it keeps 99.8% of its speed every millisecond (UIScrollView's normal rate);
**Scroll Momentum ▸ Shorter** keeps 99.5%.

### Pinch

Two fingers zoom when their spread has changed more than their centre has moved, both counted from
touch-down; otherwise moving them scrolls. Pinch posts the same magnify gesture event as a trackpad,
which Safari, Preview, Maps and most native apps understand. The event fields are private, the
technique used by [Mac Mouse Fix](https://github.com/noah-nuebling/mac-mouse-fix). In apps listed
as zoom-key apps, pinch sends ⌘+ / ⌘− instead.

With **Pan and Zoom Together** enabled, a scroll can also zoom when the spread changes by more
than 15 pt, and a pinch can also scroll when the centre travels more than 10 pt. The second
motion must exceed its threshold on two consecutive reports. Both phases end together without
momentum. This applies only to gesture zoom. Apps decide how to use the two event streams.

### Smooth Scroll and Zoom

Some panels report out of step with the display, such as the ELAN `04f3:5512` at about 89 Hz
against a 60 or 120 Hz display: each report's move lands in whichever frame it falls in, so a scroll
or zoom moves in uneven steps. **Smooth Scroll and Zoom** makes them follow the fingers a little
behind instead, interpolated between reports and sampled a whole number of times per display frame,
at least twice (240 times a second on a 60 or 120 Hz display, twice the refresh above that).

The delay is a quarter more than the screen's report interval, measured while you touch it:

| Report rate | Delay |
|---|---|
| 89 Hz | 14 ms |
| 75 Hz | 17 ms |
| 60 Hz | 21 ms |

It stays between 8 and 25 ms, is 12 ms until the interval is known, and sampling adds up to 4 ms.
That latency is why it is off by default: a screen that reports in step with its display gains
nothing from it. As the fingers lift, the scroll or zoom follows them to where they lifted over the
next few samples, then ends (and a scroll's momentum starts).

### Multi-finger swipes

Swipes send ⌃← / ⌃→ for Spaces, with the modifier key presses a keyboard makes, and launch Mission
Control directly for Mission Control and App Exposé, the approach used by
[macTouchScreen](https://github.com/hasanbahadirkoca/macTouchScreen). Switching Spaces needs the
"Move left/right a space" shortcuts enabled in System Settings → Keyboard → Keyboard Shortcuts →
Mission Control, and at least two Spaces.

## Touchscreens and profiles

Each touch screen MacTouch meets gets a profile, keyed by its USB IDs (and serial number), holding
what belongs to that screen: its display, calibration, axis fixes, One-Finger Scroll, Smooth Scroll
and Zoom, Long Press (time and action) and mode. Everything else is global. A screen that
reconnects goes straight back to its profile; nothing needs setting up again.

A new touch screen is paired with its display once. MacTouch shows an orange target on each
external display that has no touch screen yet, at a different spot on each; the first touch picks
the display whose target it lands nearest. A digitizer with only one such display is paired without
asking. Esc puts it off (**Touchscreens ▸ name ▸ Pair with Display…** asks again), and **Not a
Touchscreen** tells MacTouch to leave a device alone, for example a KVM's virtual mouse.

A controller that shows up under different USB IDs in different modes, such as the CX158, gets one
profile per mode; the second one takes the first one's display.

## Sleep, wake and the lock screen

Posted events do not count as user activity, so MacTouch also declares activity on every
touch-down. That keeps the display awake while you use it and wakes it from display sleep. A touch
on a sleeping display only wakes it; it does not click.

Touch also works on the lock screen. With the Accessibility Keyboard turned on, you can wake the Mac
and type your password by touch, without a mouse or keyboard attached. Turn off the keyboard's fade
first; see [Troubleshooting](../README.md#troubleshooting).

## Accessibility Keyboard

- **Show Keyboard** turns the macOS Accessibility Keyboard on or off: the switch in System Settings
  ▸ Accessibility ▸ Keyboard, set through the private UniversalAccess function System Settings uses.
  The item is greyed out on a macOS without it.
- **Off While No Touchscreen Is Connected** turns the keyboard off once no touch screen has been
  connected for 10 s (not counting time with the displays asleep or the screen locked), and back
  on, minimized again if it was and where it was, when one connects. Only a keyboard MacTouch turned
  off comes back; once you switch it yourself, it is left alone until a touch screen connects.
- **Keep Keyboard Position** puts the keyboard back where it was after display sleep, wake and
  unlock. Some displays drop off the bus while they sleep; macOS then moves windows to a stand-in
  display, and the keyboard comes back centred. MacTouch remembers where the keyboard's panels sit
  while the display is settled and moves them back a few seconds after it returns.
- **Auto Keyboard** expands the minimized keyboard when a tap puts the focus in a text field, and
  minimizes it again after you leave.

A faded keyboard reappears on pointer movement from real hardware, and MacTouch's events are
synthetic, so touch cannot bring it back. On the lock screen a faded keyboard disappears completely.

## Calibration

Fingers land slightly below the point they aim at, and the touch layer may not line up exactly with
the picture. **Calibrate Touch…** shows a red cross at 18 positions: 9 inset from the edges, then 9
at the edges and corners.

MacTouch fits a straight line per axis from the inset taps. Touch panels read inward near their
edges, often by 10 pt or more, so it also measures that from the edge taps and corrects touches
within 10% of each edge, which keeps menu bar items and window buttons in the corners within reach.
The calibration is kept in the touch panel's own axes, so it stays right when the display is
rotated.

It is stored per screen as `--cal=ax,bx,ay,by[,x0,x1,y0,y1]`: `touched = a × target + b`, in
fractions of the touch panel's own axes (before rotation), so it holds in every rotation, optionally
with the touched values 2% from each edge.

On the reference display, calibration moved the mean error from about 17 pt, mostly downward, to
about 10 pt with no bias. What is left is finger and controller scatter, about ±1 mm. A full affine
fit did no better than one line per axis.

## Music

**Music…** in the menu opens a full-screen instrument on the touch display. While it is open,
touches bypass mouse emulation and every finger plays on its own. The bar above the instrument
switches between four instruments and holds their settings:

| Instrument | How to play | Settings in the bar |
|---|---|---|
| **Piano** | Chords and both hands; slide across keys to play each one | ◀ ▶ octave shift, 1–6 octaves, Dynamics, sound (Grand Piano, Electric Piano, Harpsichord, Vibraphone, Organ, Strings, Choir), Sustain |
| **Drums** | 16 pads: kick, snare, clap, rim, hi-hats, crash, toms, ride, ride bell, tambourine, cowbell, shaker | Dynamics |
| **Strum** | Omnichord-style: tap a chord (12 roots in circle-of-fifths order × major, minor, 7th), then swipe across the strum plate; every string you cross sounds | Sound (Harp, Nylon Guitar, Steel Guitar, Music Box, Kalimba) |
| **Theremin** | Left–right is pitch over three octaves (C3–C6), up–down is volume; each finger is its own voice | Wave (Sine, Triangle, Saw), Snap to notes |

Notes play at a fixed volume. The glass cannot sense pressure, so with **Dynamics** on, the front of
a key or pad, lower on the screen, plays louder instead.

On the right of the bar:

| Control | Effect |
|---|---|
| Loop slots ○1–○4 | Tap an empty slot to arm it (●), then play: recording starts on your first note. Tap again to loop it (▶) and play over it. Tap to stop (‖) or restart. **Hold 0.7 s to clear.** |
| ♩ Metronome | Tap to cycle off, 80, 100, 120, 140 bpm |
| Save MIDI | Save every loop as a track of a MIDI file in `~/Music/MacTouch` |
| Done, or Esc | Close |

The first loop sets the cycle; with the metronome on, it starts on the nearest beat and is rounded
to whole beats. Later loops line up with the cycle they were started in and last a whole number of
cycles, so all loops stay in step. Loops record piano, drums and strum, not the theremin.

Keys and pads you play light up in the hold ring colour; notes from loops light up paler. The sounds
are the General MIDI set that ships with macOS. Piano, strum and drums also go out on a MIDI source
named **MacTouch Piano** (channels 1, 2 and 10), so GarageBand, Logic or any synth can play them
with better instruments.

## Whiteboard and Draw on Screen

**Whiteboard…** opens a full-screen board; **Draw on Screen…** puts a transparent layer over
everything. Each finger draws its own line. The bar has seven pen colours (Orange follows the hold
ring colour), line thickness, an eraser that removes the lines it touches, Undo, Clear (hold 0.7 s),
and Done.

- The whiteboard can be dark or light and is saved with **Save PNG** to `~/Pictures/MacTouch`, and
  copied to the clipboard.
- On screen, **Drawing / Using Mac** switches touches between drawing and working the Mac as usual,
  with the drawing left in place. The bar floats at the top centre and always responds to touch.
- To feel quicker, the line runs a little ahead of your finger, to where it is predicted to be 8 ms
  later, but not while the finger slows down or turns; the guess is corrected on the next touch
  report. Change it with `--ink-predict=` (milliseconds, 0 turns it off).
