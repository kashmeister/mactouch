# Hardware compatibility

Touch screens MacTouch has been used with, and how they did. The kinds of controller are explained
in [Touch controllers](HOW-IT-WORKS.md#touch-controllers).

| Screen | Controller (VID:PID) | Kind | Status | Reported by |
|---|---|---|---|---|
| Wisecoco 3840 × 1100 bar display | ILITEK, `222a:0001`, 10 contacts | HID multi-touch digitizer | Works | maintainer |
| CX158 portable monitor (sold as the UPERFECT 14" OLED 3K, among others) | `eeef:2828` in digitizer mode (10 contacts), `0416:c169` in mouse mode | Multi-touch interface macOS attaches no driver to (MacTouch reads it over USB); single touch in mouse mode | Works | maintainer |
| CX156A portable monitor ("MTouch") | `0416:c168` in digitizer mode (10 contacts), `0416:c169` in mouse mode | Digitizer that falls back to mouse mode once macOS's HID driver reads it (MacTouch takes it over USB first) | Works | @bolzo ([#1](https://github.com/kashmeister/mactouch/pull/1)) |
| Iiyama ProLite T2250MTS | Quanta, `0408:3000` | HID multi-touch digitizer, second contact outside the Finger collection | Works: two-finger scrolling, pinch to zoom | @stoyanmar ([#3](https://github.com/kashmeister/mactouch/pull/3)) |
| Screen with an ELAN controller (make and model not given) | ELAN, `04f3:5512` | HID multi-touch digitizer, X and Y each sent twice in one field | Reported, untested | @tvlgiao ([#4](https://github.com/kashmeister/mactouch/issues/4)) |
| UPERFECT 15.6" portable touch display (PDS-565) | Hotlotus, `0712:0010` | HID multi-touch digitizer that emulates a mouse until its Contact Count Maximum is read | Reported, untested | @jeinselen ([#6](https://github.com/kashmeister/mactouch/issues/6)) |
| UPERFECT UP15605 | not reported | not reported | Tap and one-finger scroll work (3.4.0) | @Nisbo ([#2](https://github.com/kashmeister/mactouch/issues/2)) |

Status: **Works**, tested on that screen by the maintainer or the reporter; **reported, untested**,
`main` has support for it that nobody has tried on the screen yet.

Notes:

- Iiyama: the reporter confirmed that the general rule `main` reads the second contact by works on
  this screen ([#3](https://github.com/kashmeister/mactouch/pull/3#issuecomment-7885166050), on d16adb9).
- ELAN: touches landed in one corner until X and Y were read from the first copy; `main` does that,
  and the reporter's own patch did the same on 3.4.0.
- UPERFECT PDS-565: multi-touch works once the Contact Count Maximum is read by hand; `main` now
  reads it when the screen connects, not yet confirmed on this screen.

Is your screen missing, or does it do better or worse than listed? Open a
[screen report](https://github.com/kashmeister/mactouch/issues/new?template=screen-report.yml), even
if it just works: that is how a screen gets on this list.

### Simultaneous pan and zoom

On a USB panel identifying as wcidtest (`0712:0010`), a foreground AppKit test window received
overlapping scroll and magnify events with Pan and Zoom Together enabled in a development build.
Individual apps may handle these events differently.
