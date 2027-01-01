<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/logo-dark.svg">
    <img src="docs/media/logo-light.svg" alt="MacTouch" width="290">
  </picture>
</h1>

A touchscreen driver for macOS. Touch screen monitors that work on Windows without a driver do
nothing on a Mac, or move the pointer on the wrong display; MacTouch, a menu bar app, makes them
work: tap, drag, right click, one- and two-finger scrolling with momentum, pinch to zoom and
multi-finger swipes, with a built-in calibration wizard. It detects what kind of touch screen is
connected, pairs each one with its display once, and remembers its settings.

```sh
brew install kashmeister/tap/mactouch
brew services start mactouch
```

How it reads each controller, and the exact gesture rules:
[How MacTouch works](docs/HOW-IT-WORKS.md).

## Hardware

Screens known to work include the Wisecoco 3840 × 1100 bar display, the CX158 and CX156A portable
monitors and the Iiyama ProLite T2250MTS. The [hardware list](docs/HARDWARE.md) has every screen
reported so far, with its USB ID and status; add yours with a
[screen report](https://github.com/kashmeister/mactouch/issues/new?template=screen-report.yml).
A CX158 in mouse mode is single touch: tap, drag, hold and one-finger scroll.

The CX158 comes up in either mode; the CX156A always powers up in digitizer mode, and stays there
as long as MacTouch takes it before macOS's HID driver reads it. Details per kind:
[Touch controllers](docs/HOW-IT-WORKS.md#touch-controllers).

Other screens:

- **Works without setup, usually:** any USB touch screen that follows the Windows HID standard (a
  HID digitizer with Finger collections, usage page `0x0D`, usage `0x22`, holding tip switch and
  X/Y), or that presents an absolute-position mouse (X/Y not relative, plus a button).
- **Needs an entry in `Sources/KnownDevices.swift`:** a multi-touch interface macOS has no driver
  for. [CONTRIBUTING.md](CONTRIBUTING.md) explains how to work one out with `MacTouch --capture`,
  and how to report a screen that works.

To check a monitor, run `MacTouch --check` (see [Usage](#usage)): it lists the displays, the touch
screens it found and what it does with each. `hidutil list` shows USB IDs and usage pages (13 is a
digitizer).

## Install

### Requirements

- macOS 13 or later on Apple silicon or Intel; tested on macOS 26
- Apple's Command Line Tools, to build it: `xcode-select --install`. Not the full Xcode app.
  Homebrew installs them when it is set up, so with Homebrew there is nothing more to install.
- A touch screen of one of the kinds under [Hardware](#hardware)

### With Homebrew (recommended)

There is no notarized download, as the project has no paid Apple Developer account. Instead,
[Homebrew](https://brew.sh) builds MacTouch from source on your own Mac in one step:

```sh
brew install kashmeister/tap/mactouch
brew services start mactouch
```

This builds `MacTouch.app` and starts it now and at every login. A build made on your own Mac is
not quarantined, so Gatekeeper does not block it. Upgrade with `brew upgrade mactouch`; the
permissions below survive upgrades. `mactouch --check` and the other
[commands](#command-line) are on the path as `mactouch`.

### From a clone (for development)

```sh
git clone https://github.com/kashmeister/mactouch.git
cd mactouch
./install.sh --one-finger-scroll
```

This builds `MacTouch.app` for the Mac's own processor, copies it to `~/Applications` and starts it
at login; `git pull` and `./install.sh` again update it. Options given to `install.sh` are saved as
settings (see [Configuration](#configuration)). Use Homebrew or a clone, not both.

To build for another Mac: `./build.sh --arch=x86_64` (Intel), `--arch=arm64` (Apple silicon) or
`--arch=universal` (both, at twice the size). The result is `build/MacTouch.app`; once copied over,
it can start itself at login with **Start at Login** in its menu.

### Permissions

Enable **MacTouch** in System Settings → Privacy & Security under both **Input Monitoring** (to read
the touch screens) and **Accessibility** (to post events, and filter a single-touch screen's own).
If it is not listed, add it with **+**: `$(brew --prefix)/opt/mactouch/MacTouch.app` for Homebrew,
or `~/Applications/MacTouch.app`.

- MacTouch restarts itself every 20 s until Input Monitoring is granted, and picks up Accessibility
  within 2 s.
- The grants are tied to the signing identifier `local.mactouch`, so they survive rebuilds.
- Ready: the menu bar icon is a pointing hand and the menu says **Touch active: … on …**, one line
  per touch screen. A crossed-out hand means a permission or the touch screen is missing; the first
  lines of the menu say which.

A new touch screen is paired with its display once: touch the orange target on its display. Its
settings are kept in a [profile](docs/HOW-IT-WORKS.md#touchscreens-and-profiles), and everything can
be changed later from the menu bar.

## Usage

<p align="center">
  <img src="docs/media/piano-loop.gif" width="420"
       alt="A finger slides along an on-screen piano on a touch screen; the key under it lights up">
  <br>
  <sub>Touch tracking in Music mode, one of MacTouch's extras: the key under the finger lights as it
  slides. MacTouch itself is a touchscreen driver.</sub>
</p>

### Gestures

| Gesture | Default | With one-finger scroll |
|---|---|---|
| Tap, double-tap | Click, double click | same |
| Tap, then touch again and move | Select by word (a double-click drag); after a double tap, by line or paragraph | same |
| One finger, move | Drag | Scroll |
| One finger, hold 0.6 s | Right click | Hold then move: drag. Hold then lift, or keep holding still another 0.5 s: right click |
| One finger, hold 0.6 s, with **Long Press ▸ Hold Left Button** | Left button down until the lift; move to drag | same |
| Two fingers, move | Scroll | same |
| Lift while scrolling | The scroll keeps going and slows down, as on iOS; a touch stops it without clicking | same |
| Two fingers, pinch | Zoom | same |
| Two fingers, tap | Right click if enabled | same |
| Three or four fingers, swipe left/right | Switch Space | same |
| Three or four fingers, swipe up/down | Mission Control / App Exposé | same |
| One finger at a window edge, move | Resize the window | same |

- With one-finger scroll, the desktop, title bars, window edges and drag apps drag at once instead
  of scrolling.
- After a touch, the pointer goes back to where the mouse or trackpad left it.
- A touch wakes a sleeping display without clicking. Touch works on the lock screen too: with the
  Accessibility Keyboard on, you can type your password by touch (turn off the keyboard's fade
  first; see [Troubleshooting](#troubleshooting)).

The exact rules (tap tolerances, window buttons, title bars, holds, momentum, pinch, Smooth Scroll
and Zoom): [Gestures](docs/HOW-IT-WORKS.md#gestures).

### Menu bar

| Item | Effect |
|---|---|
| Status lines | One per touch screen: active and on which display, waiting to be paired, or what is missing |
| Pause Touch | Ignore the touch screens until unpaused |
| Return Pointer After Touch | Put the pointer back where the mouse or trackpad left it, so touch and mouse feel like two pointers (on by default); [details](docs/HOW-IT-WORKS.md#pointer-return) |
| One-Finger Scroll | iPad-style scrolling. Per screen: with several connected, the item names the screen touched last |
| Two-Finger Tap Right-Clicks | Two-finger tap as a right click (multi-touch screens only) |
| Invert Scrolling | Reverse both scroll gestures |
| Accessibility Keyboard ▸ Show Keyboard | Turn the macOS Accessibility Keyboard on or off |
| Accessibility Keyboard ▸ Off While No Touchscreen Is Connected | Turn the keyboard off while no touch screen is connected, and back on when one connects; [details](docs/HOW-IT-WORKS.md#accessibility-keyboard) |
| Accessibility Keyboard ▸ Keep Keyboard Position | Put the keyboard back where it was after display sleep, wake and unlock |
| Accessibility Keyboard ▸ Auto Keyboard | Expand the minimized keyboard when a tap focuses a text field, and minimize it after you leave |
| Pinch | Trackpad zoom, ⌘+ / ⌘− keys, or off (multi-touch screens only) |
| Long Press | Hold time, and what a hold does: Right Click, or Hold Left Button. Per screen |
| Scroll Speed | Scroll speed |
| Scroll Momentum | How a scroll carries on after the lift: Default, Shorter, or Off |
| Pan and Zoom Together | Allow a two-finger scroll and pinch in the same gesture. Off by default. Requires gesture zoom and an app that handles both events |
| Smooth Scroll and Zoom | For screens that report out of step with the display, such as ~89 Hz panels; adds 8 to 25 ms of latency, so off by default. Per screen; [details](docs/HOW-IT-WORKS.md#smooth-scroll-and-zoom) |
| Hold Ring Color | Colour of the hold cue ring |
| Multi-Finger Swipes | Three or four fingers, four only, or off (multi-touch screens only) |
| Resize Windows at Edges | Drags that start at a window edge resize it |
| Drag Apps, Zoom-Key Apps | Apps with special handling. **Add …** adds the app that was in front when the menu opened; click an app to remove it |
| Music… | Piano, drums, strum, theremin and loops; [details](docs/HOW-IT-WORKS.md#music) |
| Whiteboard…, Draw on Screen… | Draw with your fingers on a board or over the screen; [details](docs/HOW-IT-WORKS.md#whiteboard-and-draw-on-screen) |
| Calibrate Touch… | Run the calibration wizard on the screen touched last |
| Undo Calibration | Switch back to the calibration before the last change; choose it again to redo |
| Reset Calibration | Go back to an uncalibrated mapping; Undo restores the calibration |
| Touchscreens | One submenu per known screen, connected or not: its kind and display; Pair with Display…; Calibrate Touch…, Undo and Reset Calibration; One-Finger Scroll; Smooth Scroll and Zoom; Mode (Automatic, Multi-Touch, Single Touch, Not a Touchscreen); Forget This Touchscreen |
| Start at Login | Start at every login through a login item in the app (System Settings ▸ General ▸ Login Items). Shown as set up, and greyed out, when `install.sh` or `brew services` starts MacTouch instead |
| Open Log | Open `~/Library/Logs/MacTouch.log` |
| Report a Problem… | Put the version, `--check` output and the log's last 200 lines on the clipboard (home folder as `~`), and open the bug report form to paste them into |
| Quit MacTouch | Quit until the next login |

### Calibration

**Calibrate Touch…** shows a red cross at 18 positions on the screen touched last (or
**Touchscreens ▸ name ▸ Calibrate Touch…** for a given one). Tap the centre of each; Esc cancels.
MacTouch saves the result in that screen's profile, shows the average error before and after, and
keeps it right when the display is rotated. Since 3.2 a tap counts where the finger rested rather
than where it first touched, so calibrate again after upgrading from an older version.
[How it is fitted](docs/HOW-IT-WORKS.md#calibration).

### Command line

The app's executable is `~/Applications/MacTouch.app/Contents/MacOS/MacTouch`.

| Command | Effect |
|---|---|
| `MacTouch --version` | Print the version, the macOS version and the Mac model |
| `MacTouch --check` | Print displays, touch screens and what MacTouch does with each, profiles, permissions and settings, then exit |
| `MacTouch --save [options]` | Store settings and exit; restart MacTouch to apply them |
| `MacTouch --reset` | Forget all settings and exit |
| `MacTouch --probe [--raw]` | Log contacts without posting events (`--raw`: also every HID value and every raw report) |
| `MacTouch --help` | List the commands and settings options |
| `MacTouch --self-test` | Check the coordinate maths and the known controllers' report layouts |
| `MacTouch --capture=VID:PID[:INTERFACE]` | Take a USB device from macOS and print its descriptors and reports, for adding a controller (see [CONTRIBUTING.md](CONTRIBUTING.md)) |
| `launchctl kickstart -k gui/$(id -u)/local.mactouch` | Restart MacTouch |
| `tail -f ~/Library/Logs/MacTouch.log` | Follow the log; taps, drags, scrolls and zooms are logged |
| `./uninstall.sh` | Stop and remove MacTouch |

## Alternatives

- [Touch Up](https://github.com/shueber/Touch-Up), from the RWTH Aachen HCI group: an open-source
  driver app with a settings window and notarized releases. A good choice for screens MacTouch has
  not been tested with.
- [macTouchScreen](https://github.com/hasanbahadirkoca/macTouchScreen) (app name TouchRemap): a menu
  bar app built for the same ILITEK controller in an ARZOPA portable monitor.
- [MacXeneonEdgeTouchDriver](https://github.com/ajvwhite/MacXeneonEdgeTouchDriver): a launch agent
  for the Corsair Xeneon Edge, which reports a single contact.
- [UPDD](https://touch-base.com/download-macos) by Touch-Base: the commercial driver many monitor
  makers ship.

MacTouch also replaces [cx158-touch-warp](https://github.com/kashmeister/cx158-touch-warp), which
only moved CX158 touches onto the right display; `install.sh` stops and removes it.

| | MacTouch | Touch Up | macTouchScreen | MacXeneonEdgeTouchDriver | UPDD |
|---|:-:|:-:|:-:|:-:|:-:|
| Free and open source (MIT) | ✅ | ✅ | ✅ | ✅ | ❌ paid license |
| Any HID multi-touch screen | ✅ | ✅ | ✅ | ❌ Xeneon Edge only | ✅ |
| Single-touch (absolute mouse) screens | ✅ | ❌ | ❌ | ✅ | ✅ |
| Multi-touch interfaces macOS has no driver for | ✅ known layouts (CX158, CX156A) | ❌ | ❌ | ❌ | ❓ |
| Several touch screens, settings per screen | ✅ profiles, paired by touch | ❌ | ❌ | ❌ | ✅ |
| Multi-touch | ✅ | ✅ | ✅ | ❌ | ✅ |
| Tap, double-tap, drag | ✅ | ✅ | ✅ | ✅ | ✅ |
| One-finger scroll, hold to drag | ✅ | ✅ | ❌ one finger drags | ✅ | ✅ |
| Two-finger scroll | ✅ | ❌ two-finger drag | ✅ with momentum | ❌ | ✅ |
| Right click | ✅ long press; optional two-finger tap | ✅ two-finger tap | ✅ long press or two-finger tap | ❌ | ✅ |
| Pinch to zoom | ✅ trackpad zoom or ⌘+/⌘− | ✅ | ➖ ⌘+/⌘− only, off by default | ❌ | ✅ |
| Three- and four-finger swipes | ✅ Spaces, Mission Control | ❌ | ✅ Spaces, Mission Control | ❌ | ❓ |
| Follows display rotation | ✅ automatic | ✅ | ➖ manual swap/flip | ❌ landscape only | ✅ |
| Targets one display among several | ✅ paired by touch, by vendor and model | ✅ | ✅ by USB-C port or by touch | ✅ | ✅ |
| Calibration | ✅ built-in wizard | ❌ | ❌ | ❌ | ✅ |
| Per-app behaviour | ✅ drag apps, zoom-key apps | ❌ | ❌ | ❌ | ❓ |
| Title bars drag at once with one-finger scroll on | ✅ | ❌ | ➖ no one-finger scroll | ❌ | ❓ |
| Settings UI | ✅ menu bar | ✅ window | ✅ menu bar and window | ❌ JSON file | ✅ |
| Prebuilt download | ➖ no, but a one-command Homebrew install builds it on your Mac (no Xcode) | ✅ notarized | ➖ not notarized | ❌ build from source | ✅ |
| Permissions survive updates | ✅ | ✅ signed app | ❌ re-add after updates | ❓ | ✅ signed app |
| Source size | ~5,600 lines of Swift with tests | ~4,200 lines | ~2,500 lines with tests | ~28,000 lines with tests | closed |

✅ supported · ➖ partly · ❌ not supported · ❓ not verified. Compiled from each project's source and
README in October 2026; UPDD from Touch-Base's documentation, not tested here. Corrections welcome.

## Troubleshooting

To report a problem, choose **Report a Problem…** in the menu: it copies what a bug report
needs and opens the form.

**Touch does nothing.** Read the status lines in the menu. Check the USB cable: touch needs a data
connection, not just video. Enable any missing permission. A single-touch screen that is not paired
yet stays with macOS; pair it from **Touchscreens**.

**Touch keeps dropping out (CX158).** Check the kernel log for USB errors:
`log show --last 5m --predicate 'process == "kernel" AND eventMessage CONTAINS "transaction error"'`.
Many errors mean a bad USB 2.0 link. Try the Mac's other USB-C port, a different cable, or powering
the monitor separately. [Why](docs/HOW-IT-WORKS.md#cx158-and-cx156a-modes).

**The CX158 works with one finger only.** If the menu says single touch, unplug the monitor for
about 15 seconds and plug it back in. [Why](docs/HOW-IT-WORKS.md#cx158-and-cx156a-modes).

**Touches land mirrored or rotated.** MacTouch follows the display rotation set in System Settings →
Displays. 0° and 180° are tested; for 90° or 270°, or a panel mounted differently, use `--swap`,
`--flip-x` or `--flip-y`.

**Touches are offset.** Run **Calibrate Touch…**.

**Part of the screen is dead, or touches there jump to the nearest edge or keep dropping out.**
Unplug the monitor, wait 15 s and plug it back in without touching the screen, then calibrate again.
A capacitive panel measures its untouched state when it powers up; a hand or cable on it at that
moment leaves that area misread until the next power-up, calibration taps included. If it persists,
`MacTouch --probe --raw` shows the raw positions.

**A second finger is missed, or touches land in the wrong place (digitizers).** Open the log
(**Open Log**): it says how each screen's contacts are read and which values are out of range
([details](docs/HOW-IT-WORKS.md#hid-digitizers)). Open an issue with those lines and the output of
`MacTouch --probe --raw`.

**Touches go to the wrong display.** Choose **Touchscreens ▸ name ▸ Pair with Display…** and touch
the screen. The status line names the display each screen uses; `--check` lists vendor and model.

**A swipe left or right does nothing.** Enable "Move left a space" and "Move right a space" in
System Settings → Keyboard → Keyboard Shortcuts → Mission Control, and make sure there are at least
two Spaces.

**A drag near the edge of a maximized window does not scroll.** Window edges resize. Start the drag
further in, or turn off **Resize Windows at Edges**.

**A slider or control moves the wrong way.** With one-finger scroll, that app receives scrolls.
Switch to the app, open the MacTouch menu and choose **Drag Apps → Add …**.

**The Accessibility Keyboard fades out and touch cannot bring it back.** In System Settings →
Accessibility → Keyboard, click ⓘ next to Accessibility Keyboard and turn off **Fade after
inactivity**, or choose **Panel Options…** from the keyboard's own options menu. On the lock screen
a faded keyboard disappears completely. [Why](docs/HOW-IT-WORKS.md#accessibility-keyboard).

**A permission is enabled but MacTouch says it is missing.** Privacy & Security can list several
entries from earlier builds, or from the older `touchbridge` version. Remove them all with **−**,
then add `~/Applications/MacTouch.app` once.

**`swiftc` fails with `redefinition of module 'SwiftBridging'`.** A stale
`/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap` from an older Command Line
Tools install conflicts with `bridging.modulemap`. Reinstall the Command Line Tools, or remove the
stale file.

## Configuration

Settings are stored in the defaults domain `local.mactouch`. Set them from the menu, with
`./install.sh [options]`, or with `MacTouch --save [options]`. Numbers may be decimal or `0x` hex;
switches take `=false` to turn them off.

| Option | Default | Meaning |
|---|---|---|
| `--vid=`, `--pid=` | `0x222a`, any | USB IDs of the touch controller whose profile `--save` changes |
| `--display=VENDOR:MODEL` | paired by touch | CoreGraphics vendor and model (optionally `:serial`) of its display, or `main` |
| `--flip-x`, `--flip-y`, `--swap` | off | Axis fixes applied after the display rotation |
| `--cal=ax,bx,ay,by[,x0,x1,y0,y1]` | none | Calibration, set by the wizard; [format](docs/HOW-IT-WORKS.md#calibration) |
| `--return-pointer` | on | After a touch, put the pointer back where the mouse or trackpad left it |
| `--one-finger-scroll` | off | iPad-style one-finger scrolling |
| `--two-finger-tap` | off | Two-finger tap right clicks |
| `--hold=` | `0.6` | Long-press time in seconds |
| `--hold-left-button` | off | A long press holds the left button down until the lift, instead of right-clicking |
| `--scroll-scale=`, `--invert-scroll` | `1.0`, off | Scroll speed and direction |
| `--momentum=` | `0.998` | Share of a scroll's speed kept every millisecond after the lift (UIScrollView's normal rate); `0` turns momentum off |
| `--pan-and-zoom` | off | Send scroll and magnify together when both motions are detected |
| `--smooth-gestures` | off | Smooth Scroll and Zoom: scrolls and zooms follow the fingers 8 to 25 ms behind, at a steady rate |
| `--zoom=` | `gesture` | Pinch as trackpad magnify (`gesture`), ⌘+/⌘− (`keys`) or `off` |
| `--zoom-scale=` | `1.0` | Pinch sensitivity |
| `--zoom-key-apps=` | none | Apps where pinch sends ⌘+/⌘− |
| `--drag-apps=` | `AssistiveControl` | Apps where one finger always drags |
| `--titlebar=` | `44` | Height in points of the drag zone at the top of each window; `0` turns it off |
| `--edge=` | `12` | Distance in points from a window edge within which a drag resizes; `0` turns it off |
| `--ring-color=` | `#FF6A00` | Hold cue ring colour, `#RRGGBB` or `accent` |
| `--ink-predict=` | `8` | How far ahead, in ms, whiteboard lines are drawn past the finger (0 to 50; 0 is off) |
| `--piano-octaves=` | `3` | Music piano size, 1 to 6 octaves |
| `--piano-sound=` | `0` | Music piano General MIDI program; the bar lists the built-in choices |
| `--auto-keyboard` | on | Expand the minimized Accessibility Keyboard for text fields focused by touch |
| `--keep-keyboard` | on | Restore the Accessibility Keyboard's position after display sleep |
| `--keyboard-follows-touch` | on | Turn the Accessibility Keyboard off while no touch screen is connected, and back on with one |
| `--swipes=` | `3` | Multi-finger swipes with three or four fingers (`3`), four only (`4`), or `off` |

App names are window owner names, usually the name shown in Activity Monitor.

`--vid`, `--pid`, `--display`, the axis fixes, `--cal`, `--one-finger-scroll`, `--hold`,
`--hold-left-button` and `--smooth-gestures` are screen settings: `--save` stores them in the
profile for `--vid`/`--pid` (made if missing), or in the only profile when no `--vid` is given.
Settings from 3.0 and older become the first screen's profile.

## Contributing

Support for more screens, reports of screens that work, and fixes are welcome. See
[CONTRIBUTING.md](CONTRIBUTING.md) for the code layout, testing, and adding a touch controller.

## Uninstall

```sh
brew services stop mactouch && brew uninstall mactouch   # Homebrew
./uninstall.sh                                            # from a clone
```

Then remove the MacTouch entries from Accessibility and Input Monitoring.

## License

MIT
