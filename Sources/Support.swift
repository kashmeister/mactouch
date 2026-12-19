import Foundation

// MARK: helpers

let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f }()
func log(_ s: String) { print(stamp.string(from: Date()) + " " + s) }
func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(2) }
func hex(_ v: UInt32) -> String { "0x" + String(v, radix: 16) }
/// Bytes as two-digit hex separated by spaces, as captures and raw reports are logged.
func hexBytes<S: Sequence>(_ b: S) -> String where S.Element == UInt8 { b.map { String(format: "%02x", $0) }.joined(separator: " ") }
func now() -> Double { ProcessInfo.processInfo.systemUptime }
func dist(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }
/// Per-axis median: where a touch rested, unmoved by a stray report as the finger lands or lifts.
func median(_ ps: [CGPoint]) -> CGPoint {
    func m(_ v: [Double]) -> Double { let s = v.sorted(), n = s.count; return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2 }
    return ps.isEmpty ? .zero : CGPoint(x: m(ps.map { Double($0.x) }), y: m(ps.map { Double($0.y) }))
}
extension String {
    func ifEmpty(_ s: String) -> String { isEmpty ? s : self }
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
let logPath = NSHomeDirectory() + "/Library/Logs/MacTouch.log"

/// Opened by hand or as a login item, MacTouch's output goes to /dev/null: send it to the log the
/// menu's Open Log shows instead. (install.sh's and Homebrew's launch agents send it there already.)
func logToFileIfDetached() {
    var st = stat()
    guard isatty(1) == 0, fstat(1, &st) == 0, st.st_mode & S_IFMT == S_IFCHR else { return }
    freopen(logPath, "a", stdout); freopen(logPath, "a", stderr)
    setvbuf(stdout, nil, _IOLBF, 0)
}
let repoURL = "https://github.com/kashmeister/mactouch"

/// A notification banner, through AppleScript (MacTouch has no notification entitlement).
func notify(_ title: String, _ body: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run", title, body]
    try? p.run()
}
