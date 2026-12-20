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

// MARK: version and problem reports

/// The version build.sh writes into the bundle; a bare executable has none.
let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unbundled"
let osVersion: String = {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
}()
/// The Mac's model identifier, such as Mac14,2.
let macModel: String = {
    var n = 0
    guard sysctlbyname("hw.model", nil, &n, nil, 0) == 0, n > 0 else { return "unknown Mac" }
    var b = [CChar](repeating: 0, count: n)
    return sysctlbyname("hw.model", &b, &n, nil, 0) == 0 ? String(cString: b) : "unknown Mac"
}()
/// What --version prints, and the first line of --check and of a problem report.
let versionLine = "MacTouch \(appVersion), \(osVersion), \(macModel)"

/// A problem report to paste into an issue: the version line, --check's output and the log's last
/// lines, with the home folder written as ~ so that the report does not name the user, and each
/// display's serial number as serial-1, serial-2... (still telling displays apart, see spec(of:)).
func problemReport(check: String, log: String, lines: Int = 200, home: String = NSHomeDirectory()) -> String {
    var all = log.split(separator: "\n", omittingEmptySubsequences: false)
    while all.last?.isEmpty == true { all.removeLast() }
    let last = all.suffix(lines).joined(separator: "\n")
    let text = """
    \(versionLine)

    $ MacTouch --check
    \(check.trimmingCharacters(in: .newlines))

    $ tail -n \(lines) ~/Library/Logs/MacTouch.log
    \(last)
    """
    // The home folder only where a path continues or ends, not inside a longer name.
    var out = home.count > 1
        ? text.replacingOccurrences(of: NSRegularExpression.escapedPattern(for: home) + "(?![\\w.-])",
                                    with: "~", options: .regularExpression)
        : text
    let serial = try! NSRegularExpression(pattern: "\\b(0x[0-9a-f]+:0x[0-9a-f]+):(0x[0-9a-f]+)\\b")
    var labels: [String: String] = [:]
    for m in serial.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
        let s = String(out[Range(m.range(at: 2), in: out)!])
        let label = labels[s] ?? "serial-\(labels.count + 1)"
        labels[s] = label
        out.replaceSubrange(Range(m.range(at: 2), in: out)!, with: label)
    }
    return out
}

/// The bug report form, with the fields MacTouch knows filled in.
func bugFormURL() -> URL {
    var c = URLComponents(string: repoURL + "/issues/new")!
    c.queryItems = [URLQueryItem(name: "template", value: "bug.yml"),
                    URLQueryItem(name: "version", value: appVersion),
                    URLQueryItem(name: "macos", value: "\(osVersion), \(macModel)")]
    return c.url!
}

/// The end of a file, read from its last `bytes` only: the log grows for as long as MacTouch is used.
func fileTail(_ path: String, bytes: UInt64 = 256 << 10) -> String? {
    guard let h = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? h.close() }
    let end = h.seekToEndOfFile()
    h.seek(toFileOffset: end > bytes ? end - bytes : 0)
    return String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
}

/// --check's output from a second run of this executable, so that it shows what the menu bar app
/// sees, with its permissions. --check takes no device and sends none a request. At most 10 s.
func checkOutput() -> String {
    guard let exe = Bundle.main.executableURL else { return "(MacTouch's executable not found)" }
    let p = Process(), pipe = Pipe()
    p.executableURL = exe
    p.arguments = ["--check"]
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return "(--check did not run: \(error.localizedDescription))" }
    let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: stop)
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    stop.cancel()
    return String(decoding: out, as: UTF8.self)
}

/// A notification banner, through AppleScript (MacTouch has no notification entitlement).
func notify(_ title: String, _ body: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run", title, body]
    try? p.run()
}
