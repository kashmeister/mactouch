import AppKit
import IOKit.hid

// MARK: touchscreens

// MacTouch reads three kinds of touchscreen, told apart when they attach:
//   multi-touch   a HID digitizer reporting each contact in its own Finger collection (0x0D/0x22) with
//                 Tip Switch (0x0D/0x42), X (0x01/0x30) and Y (0x01/0x31), e.g. the Wisecoco's ILITEK
//                 (a few controllers put a contact in another collection, listed in KnownDevices.swift);
//                 or a driverless multi-touch interface read over USB (RawUSB.swift)
//   single touch  an absolute mouse: absolute X/Y plus button 1 (0x09/0x01), which macOS drives as a
//                 pointer on whichever display the cursor is on, e.g. the CX158 in mouse mode. MacTouch
//                 takes such a device from macOS while it drives it (see updateSeize).
// HID values arrive one by one; all values of a report are delivered in one run loop pass, so the
// gesture engine (commit) runs once per report.

/// What a device is to MacTouch.
enum TouchKind {
    case multiTouch, singleTouch, notTouch
    var label: String {
        switch self {
        case .multiTouch: "multi-touch"
        case .singleTouch: "single touch"
        case .notTouch: "not a touchscreen"
        }
    }
}

/// How a touchscreen's profile says to use it. Stored in the profile as the raw value.
enum ScreenMode: String {
    case auto      // as detected
    case multi     // a digitizer, used as such
    case single    // a digitizer, but only its first contact is used
    case ignore    // not a touchscreen: leave the device alone
}

final class TouchDevice {
    let id: USBID, serial: String, name: String, location: Int, kind: TouchKind
    let raw: RawDigitizer?
    var services: [IOHIDDevice]   // a controller can show up as several HID services
    var seized: IOHIDDevice?      // a single-touch screen MacTouch holds exclusively while driving it
    var seizeFailed = false
    var profile: String?
    var display: CGDirectDisplayID?   // its profile's display, while connected
    var slots: [Int: Slot] = [:]
    var lastReport = 0.0, touching = false
    var layouts: [UInt64: [InputUsage: FieldLayout]] = [:]   // each service's descriptor, read once (inputLayout)
    var noted = Set<ServiceUsage>()   // fields whose out-of-range values have been logged

    init(_ d: IOHIDDevice) {
        func int(_ k: String) -> Int { (IOHIDDeviceGetProperty(d, k as CFString) as? NSNumber)?.intValue ?? 0 }
        func str(_ k: String) -> String { (IOHIDDeviceGetProperty(d, k as CFString) as? String ?? "").trimmingCharacters(in: .whitespaces) }
        id = USBID(int(kIOHIDVendorIDKey), int(kIOHIDProductIDKey))
        serial = str(kIOHIDSerialNumberKey); location = int(kIOHIDLocationIDKey)
        name = str(kIOHIDProductKey).isEmpty ? id.description : str(kIOHIDProductKey)
        kind = TouchDevice.classify(d, vendor: id.vid)
        services = [d]; raw = nil
    }

    init(raw r: RawDigitizer) {
        id = r.interface.id; kind = .multiTouch; services = []; raw = r
        serial = usbString(r.service, "kUSBSerialNumberString")
        let product = usbString(r.service, "kUSBProductString")
        name = product.isEmpty ? knownController(for: id)?.name ?? id.description : product
        location = usbProp(r.service, "locationID") ?? 0
    }

    static func classify(_ d: IOHIDDevice, vendor: Int) -> TouchKind {
        if vendor == 0x05AC { return .notTouch }   // Apple trackpads and mice
        let els = IOHIDDeviceCopyMatchingElements(d, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] ?? []
        func collection(_ page: UInt32, _ usage: UInt32) -> Bool {
            els.contains { IOHIDElementGetType($0) == kIOHIDElementTypeCollection && IOHIDElementGetUsagePage($0) == page && IOHIDElementGetUsage($0) == usage }
        }
        func absolute(_ usage: UInt32) -> Bool {
            els.contains { IOHIDElementGetUsagePage($0) == 0x01 && IOHIDElementGetUsage($0) == usage && !IOHIDElementIsRelative($0) }
        }
        if collection(0x0D, 0x22) { return .multiTouch }                        // Finger
        if collection(0x0D, 0x20) || collection(0x0D, 0x02) { return .notTouch }   // Stylus, Pen
        let button = els.contains { IOHIDElementGetUsagePage($0) == 0x09 }
        return absolute(0x30) && absolute(0x31) && button ? .singleTouch : .notTouch
    }

    var label: String { "\(name) \(id)" }
    /// A single-touch screen whose controller also has a multi-touch mode MacTouch can read (the CX158).
    var couldBeMultiTouch: Bool { kind == .singleTouch && knownController(for: id)?.raw.map { $0.id != id } == true }
    var mode: ScreenMode { profile.map(profileMode) ?? .auto }

    /// What MacTouch uses it as.
    var role: TouchKind {
        if kind == .notTouch || mode == .ignore { return .notTouch }
        // A touchscreen's mouse-emulation interface beside its digitizer is left alone.
        let digitizerBeside = allDevices().contains {
            $0 !== self && $0.kind == .multiTouch && $0.id.vid == id.vid && $0.location == location && location != 0
        }
        return kind == .singleTouch && digitizerBeside ? .notTouch : kind
    }

    /// Whether MacTouch uses its input now. A digitizer always is (unpaired, it touches the main display);
    /// an absolute mouse only while paired with a connected display, or being paired.
    var driven: Bool {
        switch role {
        case .multiTouch: true
        case .singleTouch: pairing.device === self || (display != nil && profile != nil && !cfg.paused)
        case .notTouch: false
        }
    }
}

func usbString(_ s: io_service_t, _ key: String) -> String {
    (IORegistryEntrySearchCFProperty(s, kIOServicePlane, key as CFString, nil,
                                     IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? String ?? "")
        .trimmingCharacters(in: .whitespaces)
}

// MARK: registry

/// Every device MacTouch has seen, by HID service (several can map to one device) or raw reader.
var devices: [ObjectIdentifier: TouchDevice] = [:]
var activeDevice: TouchDevice?   // the one whose touch drives the gestures

func allDevices() -> [TouchDevice] {
    var seen = Set<ObjectIdentifier>()
    return devices.values.filter { seen.insert(ObjectIdentifier($0)).inserted }
}
func touchDevices() -> [TouchDevice] { allDevices().filter { $0.role != .notTouch }.sorted { $0.label < $1.label } }
func isConnected(_ t: TouchDevice) -> Bool { devices.values.contains { $0 === t } }

/// The profile that best matches a device: same vendor, then the same product (or any), then the same
/// serial (or any).
func findProfile(_ t: TouchDevice) -> String? {
    screens.compactMap { key, p -> (String, Int)? in
        guard p["vid"] as? Int == t.id.vid else { return nil }
        let pid = p["pid"] as? Int ?? 0, serial = p["serial"] as? String ?? ""
        guard pid == 0 || pid == t.id.pid, serial.isEmpty || t.serial.isEmpty || serial == t.serial else { return nil }
        return (key, (pid == t.id.pid ? 2 : 0) + (!serial.isEmpty && serial == t.serial ? 4 : 0))
    }.max { $0.1 < $1.1 }?.0
}

/// Gives a new touchscreen its profile: the one it matches, or a new one. A controller with several
/// modes (a known controller) gets one profile per mode, and a new one takes the display of the other.
func register(_ t: TouchDevice) {
    if let id = findProfile(t) {
        t.profile = id
        if profileName(id) == "Touch screen" && !checkOnly { setProfile(id, "name", t.name) }   // migrated from 3.0
    } else if checkOnly {
        return
    } else {
        t.profile = newProfile(for: t)
    }
    if t.kind == .multiTouch && t.mode != .ignore && !checkOnly { enableMultiTouchMode(t) }   // Not a Touchscreen: send it nothing
    refreshDisplays()
    log("attached \(t.label): \(t.role == .notTouch ? "not used" : t.role.label), profile \(t.profile ?? "-")"
        + (t.display.map { " on \(displayName($0))" } ?? ""))
    if !checkOnly && t.role != .notTouch && (screens[t.profile!]?["display"] as? String ?? "").isEmpty { pairing.request(t) }
}

func newProfile(for t: TouchDevice) -> String {
    var key = t.id.description, n = 2
    while screens[key] != nil { key = "\(t.id)-\(n)"; n += 1 }
    let known = knownController(for: t.id)
    // The display of a paired profile for another mode of the same controller, if there is one.
    let siblings = Set(siblingModes(of: t.id))
    let display = screens.values.lazy.filter { p in
        siblings.contains(USBID(p["vid"] as? Int ?? 0, p["pid"] as? Int ?? 0)) && !(p["display"] as? String ?? "").isEmpty
    }.first?["display"] as? String ?? ""
    let name = known == nil ? t.name : "\(t.name) (\(t.kind == .singleTouch ? "mouse mode" : "digitizer mode"))"
    setProfile(key, ["name": name, "mode": ScreenMode.auto.rawValue, "vid": t.id.vid, "pid": t.id.pid, "serial": t.serial,
                     "display": display, "oneFingerScroll": t.kind == .singleTouch])   // one finger is all it has to scroll with
    log("new touchscreen \(t.label): \(t.kind.label), profile \(key)")
    return key
}

/// Windows switches a digitizer to multi-touch when it attaches: it reads Contact Count Maximum
/// (0x0D/0x55), then sets Input Mode (0x0D/0x52) = 2, with Surface Switch and Button Switch
/// (0x0D/0x57, 0x58) on. Some controllers stay in mouse emulation without that, so MacTouch does the
/// same where those features exist. A device MacTouch takes from macOS is reconfigured on rawQueue
/// as it attaches, so its HID service, if one appears first, is left alone.
func enableMultiTouchMode(_ t: TouchDevice) {
    guard let d = t.services.first, !rawInterfaces.contains(where: { $0.id == t.id && $0.takeDevice }) else { return }
    let els = IOHIDDeviceCopyMatchingElements(d, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] ?? []
    readContactCountMaximum(t, d, els)
    for e in els where IOHIDElementGetType(e) == kIOHIDElementTypeFeature && IOHIDElementGetUsagePage(e) == 0x0D {
        let value: CFIndex
        switch IOHIDElementGetUsage(e) {
        case 0x52: value = 2
        case 0x57, 0x58: value = 1
        default: continue
        }
        let r = IOHIDDeviceSetValue(d, e, IOHIDValueCreateWithIntegerValue(nil, e, mach_absolute_time(), value))
        log("\(t.label): set feature \(hex(IOHIDElementGetUsage(e))) = \(value)" + (r == kIOReturnSuccess ? "" : " failed (\(hex(UInt32(bitPattern: r))))"))
    }
}

/// A screen set to Not a Touchscreen was left in whatever mode it came up in; set back to another
/// mode while connected, it is switched to multi-touch then.
func stoppedIgnoring(profile id: String) {
    for t in allDevices() where t.profile == id && t.kind == .multiTouch { enableMultiTouchMode(t) }
}

/// Reading the feature is all some controllers wait for: the Hotlotus 0712:0010 (UPERFECT portable
/// displays) sends only mouse reports until the host asks how many contacts it has, as Windows and
/// Linux do when a digitizer attaches. Each report that declares it (a pen beside the touch screen
/// can add a second) is read once. A read sets nothing on the device; a controller that refuses it
/// is logged and used as before.
func readContactCountMaximum(_ t: TouchDevice, _ d: IOHIDDevice, _ els: [IOHIDElement]) {
    let features = els.filter { IOHIDElementGetType($0) == kIOHIDElementTypeFeature }
    let largest = (IOHIDDeviceGetProperty(d, kIOHIDMaxFeatureReportSizeKey as CFString) as? NSNumber)?.intValue ?? 0
    let ids = Set(features.filter { IOHIDElementGetUsagePage($0) == 0x0D && IOHIDElementGetUsage($0) == 0x55 }.map(IOHIDElementGetReportID))
    for id in ids.sorted() {
        let bits = features.filter { IOHIDElementGetReportID($0) == id }
            .reduce(0) { $0 + Int(IOHIDElementGetReportSize($1)) * Int(IOHIDElementGetReportCount($1)) }
        var report = [UInt8](repeating: 0, count: featureReportLength(id: id, bits: bits, largest: largest)), n = report.count
        let r = IOHIDDeviceGetReport(d, kIOHIDReportTypeFeature, CFIndex(id), &report, &n)
        log("\(t.label): read feature report \(id) (contact count maximum)" + (r == kIOReturnSuccess
            ? ": " + hexBytes(report.prefix(min(n, 16)))
            : " failed (\(hex(UInt32(bitPattern: r)))); using the screen as before"))
    }
}

/// How many bytes to ask for in a GET_REPORT of a feature report: the device's largest feature report,
/// or this report's fields in whole bytes (plus its ID byte) if that is more. Without the largest
/// size, at least 64. The fields only give a lower bound, as macOS lists no elements for padding and
/// other constant fields. Too short a request can fail, while a device answers a longer one with its
/// own report.
func featureReportLength(id: UInt32, bits: Int, largest: Int) -> Int {
    let fields = bits > 0 ? (bits + 7) / 8 + (id != 0 ? 1 : 0) : 0
    return largest > 0 ? max(largest, fields) : max(fields, 64)
}

/// Matches each device to its profile's display (if connected) and takes or releases single-touch
/// screens accordingly. Runs every 2 s and on display changes: a display can arrive after its
/// touchscreen, and the notice of it can be missed.
func refreshDisplays() {
    pruneDeadServices()
    for t in devices.values {
        let spec = t.profile.flatMap { screens[$0]?["display"] as? String } ?? ""
        t.display = spec == "main" ? CGMainDisplayID() : spec.isEmpty ? nil : display(for: spec)
    }
    if !pairing.active, let t = pairing.waiting.first(where: isConnected) { pairing.request(t) }
    updateSeizes()
}

/// Makes t the screen whose touches drive the gestures, with its profile's settings.
func activate(_ t: TouchDevice) {
    activeDevice = t
    guard activeProfile != t.profile else { return }
    activeProfile = t.profile
    cfg = loadConfig(); cachedDisplay = nil
    log("touch on \(t.label) (\(t.role.label)\(t.profile.map { ", profile \($0)" } ?? ""))")
    migrateCalibration(t)
}

/// A calibration from 3.1.0 or older is in display fractions; it is rewritten once into panel
/// fractions, in the rotation its display has now (the one it was most likely made in).
func migrateCalibration(_ t: TouchDevice) {
    guard let id = t.profile, let p = screens[id], p["calPanel"] as? Bool != true, let d = t.display else { return }
    for key in ["cal", "previousCal"] {
        if let c = validCal(p[key]) { setProfile(id, key, transform(on: d).calibrationToPanel(c)) }
    }
    setProfile(id, "calPanel", true)
    cfg = loadConfig()
    log("\(t.label): calibration rewritten for any rotation (made at \(Int(CGDisplayRotation(d)))°): \(cfg.cal)")
}

/// No gesture is in progress, so another screen may take over.
func engineIdle() -> Bool {
    if case .idle = mode, lastN == 0, !calibrator.active { return true }
    return false
}

/// One screen drives the gestures at a time: the one whose touch started while nothing was touched.
func deliver(_ t: TouchDevice) {
    if pairing.active && pairing.device !== t { return }
    if activeDevice !== t { guard engineIdle() else { return }; activate(t) }
    slots = t.slots
    if !dirty { dirty = true; DispatchQueue.main.async { commit() } }
}

func gone(_ t: TouchDevice) {
    pairing.waiting.removeAll { $0 === t }
    if pairing.device === t { pairing.close() }
    if activeDevice === t { endGesture(); slots.removeAll(); lastN = 0; activeDevice = nil }
    if t.kind != .notTouch { log("detached \(t.label)") }
    DispatchQueue.main.async { refreshStatusIcon() }
}

// MARK: HID devices

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
var hidOpen = false

/// Touchscreens, absolute and ordinary mice (sorted out on attach), and every profile's device.
func configureMatching() {
    var matching: [[String: Any]] = [[kIOHIDDeviceUsagePageKey: 0x0D, kIOHIDDeviceUsageKey: 0x04],   // touch screen
                                     [kIOHIDDeviceUsagePageKey: 0x01, kIOHIDDeviceUsageKey: 0x02],   // mouse
                                     [kIOHIDDeviceUsagePageKey: 0x01, kIOHIDDeviceUsageKey: 0x01],   // pointer
                                     [kIOHIDVendorIDKey: cfg.vid]]
    // A raw interface's own profile is left out: its vendor would only match its other (keyboard)
    // interfaces. A mouse mode of the same vendor (the CX158's 0416:c169 beside the CX156A's 0416:c168)
    // still matches by vendor.
    for p in screens.values {
        guard let v = p["vid"] as? Int, !rawInterfaces.contains(where: { $0.id == USBID(v, p["pid"] as? Int ?? 0) }) else { continue }
        matching.append([kIOHIDVendorIDKey: v])
    }
    IOHIDManagerSetDeviceMatchingMultiple(mgr, matching as CFArray)
}

func attached(_ d: IOHIDDevice) {
    pruneDeadServices()
    let t = TouchDevice(d)
    // A further HID service of a controller already known: its values count as the first one's.
    if t.kind != .notTouch, t.location != 0, let same = allDevices().first(where: {
        $0.raw == nil && $0.id == t.id && $0.location == t.location && $0.kind == t.kind && $0.serial == t.serial }) {
        devices[ObjectIdentifier(d)] = same
        same.services.append(d)
        return
    }
    devices[ObjectIdentifier(d)] = t
    if t.kind != .notTouch { register(t) }
}

func detached(_ d: IOHIDDevice) {
    guard let t = devices.removeValue(forKey: ObjectIdentifier(d)) else { return }
    t.services.removeAll { CFEqual($0, d) }
    guard t.services.isEmpty else { return }   // another of its services remains
    if let s = t.seized { release(t, s) }
    gone(t)
}

/// macOS does not always send a removal notice for every HID service of a controller that drops off
/// the bus or changes mode. Services that have left the registry are dropped here, so a replugged
/// screen starts afresh instead of carrying a dead service along.
func pruneDeadServices() {
    func alive(_ d: IOHIDDevice) -> Bool { IORegistryEntryInPlane(IOHIDDeviceGetService(d), kIOServicePlane) != 0 }
    for t in allDevices() where t.raw == nil {
        if let s = t.seized, !alive(s) { release(t, s) }
        let dead = t.services.filter { !alive($0) }
        guard !dead.isEmpty else { continue }
        for d in dead { devices[ObjectIdentifier(d)] = nil }
        t.services.removeAll { !alive($0) }
        if t.services.isEmpty {
            for (k, v) in devices where v === t { devices[k] = nil }
            gone(t)
        }
    }
}

/// The first copy of a field declared with Report Count > 1 under one usage. The ELAN 04f3:5512 sends
/// X and Y twice each that way; macOS hands over both copies as one value with the Report Size of all
/// of them (32 bits for two 16-bit copies), which as an integer is far out of range and put every
/// touch in a corner. Copies are packed from the lowest bit up.
/// macOS also gives Report Count > 1 to every element of a usage range (Usage Minimum X, Usage
/// Maximum Y, Report Count 2: X and Y each say 2, as user space builds both from the range's first
/// element), whose value is one ordinary field. The report
/// descriptor tells the two apart (inputLayouts), and a range field is never passed here. Without it to
/// go by, a value is unpacked only when it is outside the logical range, a copy is wide enough for that
/// range, and the first copy is inside it. Anything else is left as the integer macOS gave.
func firstCopy(_ integer: Int, bytes: [UInt8], size: Int, count: Int, lo: Int, hi: Int) -> Int {
    guard count > 1, integer < lo || integer > hi else { return integer }
    let bits = size / count, signed = lo < 0
    guard (1...62).contains(bits), bits <= bytes.count * 8 / count else { return integer }
    let span = 1 << (signed ? bits - 1 : bits)   // what one copy can hold
    guard hi < span, lo >= (signed ? -span : 0) else { return integer }
    let mask: UInt64 = (1 << UInt64(bits)) - 1
    var raw = bytes.prefix((bits + 7) / 8).enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) } & mask
    if signed, raw >> UInt64(bits - 1) & 1 == 1 { raw |= ~mask }   // negative: extend the sign
    let first = Int(truncatingIfNeeded: raw)
    return first < lo || first > hi ? integer : first
}

/// How a report descriptor lays out a usage's input fields. Through IOHIDElement, a usage sent several
/// times (Usage X, Report Count 2) and each usage of a usage range (Usage Minimum X, Usage Maximum Y,
/// Report Count 2) look the same: Report Count 2, a Report Size, a value as long as that size, and
/// neighbours with the next cookie and usage. Only the first packs copies into one value, and only
/// the descriptor says which it is (issue #4).
enum FieldLayout: String {
    case copies     // one usage, several fields: macOS packs them into one value
    case ownField   // a field of its own: a usage range, or a usage listed for each field
    case both       // declared both ways in one report: no telling which element is which
    case unknown    // no descriptor, or the usage is not in it
}

struct InputUsage: Hashable { let report: UInt32, page: UInt32, usage: UInt32 }
struct ServiceUsage: Hashable { let service: UInt64, usage: InputUsage }

/// The layout of each input usage a report descriptor declares as variable data (padding and arrays
/// are left out), per report ID. A main item's usages take its fields in order, a usage range one
/// field per usage, and the last usage listed also takes the fields left over (HID 1.11, 6.2.2.8):
/// copies if that makes more than one. A usage's page is the Usage Page when it is declared, unless
/// the usage is 4 bytes long and carries its own, as Apple's parser reads it.
/// Time and memory are bounded whatever the descriptor: after `limit` usages recorded (the same one
/// again counts too), or as many local usages or Pushes piled up, it stops, and the usages it has not
/// reached read .unknown (the range decides, as before). A touchscreen declares a few dozen.
func inputLayouts(_ d: [UInt8], limit: Int = 4096) -> [InputUsage: FieldLayout] {
    var layouts: [InputUsage: FieldLayout] = [:], recorded = 0
    var page = 0, report = 0, count = 0, pushed: [(Int, Int, Int)] = []
    var usages: [ClosedRange<Int>] = [], rangeMin: Int?, rangeMax: Int?   // locals: page << 16 | usage
    func set(_ u: Int, _ l: FieldLayout) {
        let k = InputUsage(report: UInt32(report), page: UInt32(u >> 16), usage: UInt32(u & 0xFFFF))
        guard recorded < limit else { return }
        recorded += 1
        layouts[k] = layouts[k].map { $0 == l ? l : .both } ?? l
    }
    func assignFields() {
        var field = 0, left = 256   // usages noted per main item: a range can span billions
        for (k, u) in usages.enumerated() {
            if k == usages.count - 1, u.count == 1 { set(u.lowerBound, count - field > 1 ? .copies : .ownField); break }
            for x in u.prefix(left) { set(x, .ownField) }
            left = max(left - u.count, 0)
            field = min(field + u.count, count)   // past the Report Count no field is left, and no sum overflows
        }
    }
    var i = 0
    while i < d.count, recorded < limit, usages.count < limit, pushed.count < limit {
        let prefix = d[i]
        if prefix == 0xFE { i += 3 + (i + 1 < d.count ? Int(d[i + 1]) : 0); continue }   // long item
        let n = [0, 1, 2, 4][Int(prefix & 3)]
        guard i + n < d.count else { break }
        let v = d[(i + 1)..<(i + 1 + n)].reversed().reduce(0) { $0 << 8 | Int($1) }
        let usage = n == 4 ? v : page << 16 | v
        i += 1 + n
        switch prefix & 0xFC {
        case 0x04: page = v                                 // Usage Page
        case 0x84: report = v                               // Report ID
        case 0x94: count = v                                // Report Count
        case 0xA4: pushed.append((page, report, count))     // Push
        case 0xB4: if let p = pushed.popLast() { (page, report, count) = p }   // Pop
        case 0x08: usages.append(usage...usage)             // Usage
        case 0x18: rangeMin = usage                         // Usage Minimum
        case 0x28: rangeMax = usage                         // Usage Maximum
        case 0x80, 0x90, 0xB0, 0xA0, 0xC0:                  // a main item ends its local items
            // Input, Data, Variable. macOS also makes elements of Constant Variable inputs with usages;
            // left out here, they read .unknown, and the range decides as before.
            if prefix & 0xFC == 0x80, v & 3 == 2, count > 0 { assignFields() }
            usages = []; rangeMin = nil; rangeMax = nil
        default: break
        }
        if let a = rangeMin, let b = rangeMax { usages.append(min(a, b)...max(a, b)); rangeMin = nil; rangeMax = nil }
    }
    return layouts
}

/// The HID service a device reference opens: the same for the HID manager's reference and the one
/// MacTouch seizes, new when the controller reconnects.
func serviceID(_ d: IOHIDDevice) -> UInt64 {
    var id: UInt64 = 0
    IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(d), &id)
    return id
}

/// How e's descriptor declares it, worked out on its first value out of range (first is then true)
/// and kept on the element. The descriptor is read once per service.
func inputLayout(of e: IOHIDElement, on t: TouchDevice) -> (layout: FieldLayout, first: Bool) {
    let key = "MacTouchInputLayout" as CFString
    if let s = IOHIDElementGetProperty(e, key) as? String, let l = FieldLayout(rawValue: s) { return (l, false) }
    let d = IOHIDElementGetDevice(e), service = serviceID(d)
    let layouts = t.layouts[service] ?? inputLayouts((IOHIDDeviceGetProperty(d, kIOHIDReportDescriptorKey as CFString) as? Data).map { [UInt8]($0) } ?? [])
    t.layouts[service] = layouts
    let l = layouts[InputUsage(report: IOHIDElementGetReportID(e), page: IOHIDElementGetUsagePage(e), usage: IOHIDElementGetUsage(e))] ?? .unknown
    IOHIDElementSetProperty(e, key, l.rawValue as CFString)
    return (l, true)
}

/// What MacTouch reads from a value outside its logical range, of a field macOS gives with Report
/// Count > 1: a field of its own as macOS gives it, copies (or a field the descriptor does not settle)
/// as their first copy if that is in range.
func outOfRangeValue(_ integer: Int, bytes: [UInt8], size: Int, count: Int, lo: Int, hi: Int, layout: FieldLayout) -> Int {
    layout == .ownField ? integer : firstCopy(integer, bytes: bytes, size: size, count: count, lo: lo, hi: hi)
}

/// The fields MacTouch reads, by name, for log lines about them.
func fieldName(page: UInt32, usage: UInt32) -> String? {
    switch (page, usage) {
    case (0x01, 0x30): return "X"
    case (0x01, 0x31): return "Y"
    case (0x0D, 0x42): return "Tip Switch"
    case (0x09, 0x01): return "button 1"
    default: return nil
    }
}

/// The log line for a field macOS gives with Report Count > 1 sending a value out of range: what
/// MacTouch made of it and why, so a wrong guess can be reported (issue #4).
func outOfRangeNote(_ field: String, raw: Int, bytes: [UInt8], used: Int, size: Int, count: Int, lo: Int, hi: Int, layout: FieldLayout) -> String {
    // At most the low 8 bytes, where the first copies are: a vendor field can be hundreds of bytes.
    let rawHex = (bytes.count > 8 ? "0x…" : "0x") + bytes.prefix(8).reversed().map { String(format: "%02x", $0) }.joined()
    let why: String
    switch layout {
    case .copies: why = "the descriptor sends it \(count) times"
    case .ownField: why = "the descriptor gives it a field of its own, as in a usage range"
    case .both: why = "the descriptor declares it both ways, so going by the range"
    case .unknown: why = "no descriptor to say, so going by the range"
    }
    let what = used != raw
        ? "\(field) arrives as \(count) packed copies (raw \(rawHex), report size \(size), range \(lo)...\(hi); \(why)); using the first, \(used)"
        : "\(field) sent \(raw) (raw \(rawHex)), outside its range \(lo)...\(hi) (report count \(count), report size \(size); \(why)); left as is"
    return what + ". If touches land in the wrong place, open an issue with this line and `MacTouch --probe --raw` output"
}

/// A value outside its logical range from a field macOS gives with Report Count > 1 (see firstCopy):
/// read by its descriptor's layout, and logged once per usage of each HID service.
func readOutOfRange(_ t: TouchDevice, _ e: IOHIDElement, _ value: IOHIDValue, _ n: Int, count: Int, lo: Int, hi: Int) -> Int {
    let bytes = [UInt8](UnsafeBufferPointer(start: IOHIDValueGetBytePtr(value), count: IOHIDValueGetLength(value)))
    let size = Int(IOHIDElementGetReportSize(e)), (layout, first) = inputLayout(of: e, on: t)
    let v = outOfRangeValue(n, bytes: bytes, size: size, count: count, lo: lo, hi: hi, layout: layout)
    let page = IOHIDElementGetUsagePage(e), usage = IOHIDElementGetUsage(e)
    if first, let field = fieldName(page: page, usage: usage),   // checked on each element's first only
       t.noted.insert(ServiceUsage(service: serviceID(IOHIDElementGetDevice(e)), usage: InputUsage(report: IOHIDElementGetReportID(e), page: page, usage: usage))).inserted {
        log("\(t.label): " + outOfRangeNote(field, raw: n, bytes: bytes, used: v, size: size, count: count, lo: lo, hi: hi, layout: layout))
    }
    return v
}

let valueCB: IOHIDValueCallback = { _, _, _, value in
    let e = IOHIDValueGetElement(value)
    guard let t = devices[ObjectIdentifier(IOHIDElementGetDevice(e))], t.kind != .notTouch else { return }
    let page = IOHIDElementGetUsagePage(e), usage = IOHIDElementGetUsage(e)
    let n = IOHIDValueGetIntegerValue(value), count = Int(IOHIDElementGetReportCount(e))
    let lo = IOHIDElementGetLogicalMin(e), hi = IOHIDElementGetLogicalMax(e)
    let v = count > 1 && (n < lo || n > hi) ? readOutOfRange(t, e, value, n, count: count, lo: lo, hi: hi) : n   // in range: one field
    let parent = IOHIDElementGetParent(e)
    if logValues {
        let p = parent.map { "\(hex(IOHIDElementGetUsagePage($0)))/\(hex(IOHIDElementGetUsage($0)))#\(IOHIDElementGetCookie($0))" } ?? "-"
        let packed = v != n ? " (first of \(count) copies in \(n), report size \(IOHIDElementGetReportSize(e)))" : ""
        log("\(t.name) rid=\(IOHIDElementGetReportID(e)) page=\(hex(page)) usage=\(hex(usage)) v=\(v)\(packed) parent=\(p)")
    }
    t.lastReport = now()
    guard t.driven else { return }
    let axis = Axis(v: Double(v), lo: Double(lo), hi: Double(hi))
    let key: Int
    switch t.kind {
    case .multiTouch:   // one slot per contact collection: Finger, or another for some controllers (KnownDevices.swift)
        guard let parent, isContactCollection(page: IOHIDElementGetUsagePage(parent), usage: IOHIDElementGetUsage(parent), on: t.id) else { return }
        key = Int(IOHIDElementGetCookie(parent))
    case .singleTouch: key = 0
    case .notTouch: return
    }
    var s = t.slots[key] ?? Slot()
    switch (page, usage) {
    case (0x0D, 0x42) where t.kind == .multiTouch: s.tip = v != 0          // Tip Switch
    case (0x09, 0x01) where t.kind == .singleTouch: s.tip = v != 0; t.touching = s.tip   // button 1
    case (0x01, 0x30): s.x = axis
    case (0x01, 0x31): s.y = axis
    default: return
    }
    t.slots[key] = s
    deliver(t)
}

// MARK: single-touch screens

// macOS moves the cursor for an absolute mouse before any event tap sees the events, so while MacTouch
// drives a single-touch screen it takes the device from macOS: a separate reference opened with
// kIOHIDOptionsTypeSeizeDevice, whose values MacTouch reads instead. (Seizing through a reference the
// HID manager has already opened silently does nothing.) It is let go when MacTouch stops driving the
// screen (paused, not paired, display gone, or MacTouch quits), and macOS handles it again.
func updateSeize(_ t: TouchDevice) {
    let want = t.kind == .singleTouch && t.role == .singleTouch && t.driven && !probe && !checkOnly && isConnected(t)
    if want, t.seized == nil {
        let svc = t.services.map(IOHIDDeviceGetService).first { IOObjectConformsTo($0, "IOHIDDevice") != 0 }
        guard let svc, let d = IOHIDDeviceCreate(kCFAllocatorDefault, svc) else { return }
        let r = IOHIDDeviceOpen(d, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        guard r == kIOReturnSuccess else {   // retried with every display check; logged once
            if !t.seizeFailed { log("\(t.label): could not take it from macOS yet (\(hex(UInt32(bitPattern: r)))); filtering its events meanwhile") }
            t.seizeFailed = true
            return
        }
        t.seizeFailed = false
        IOHIDDeviceRegisterInputValueCallback(d, valueCB, nil)
        IOHIDDeviceScheduleWithRunLoop(d, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        devices[ObjectIdentifier(d)] = t
        t.seized = d
        log("\(t.label): taken from macOS while MacTouch drives it")
    } else if !want, let d = t.seized {
        release(t, d)
        log("\(t.label): handed back to macOS")
    }
}
func updateSeizes() { for t in allDevices() where t.kind == .singleTouch { updateSeize(t) } }

func release(_ t: TouchDevice, _ d: IOHIDDevice) {
    IOHIDDeviceRegisterInputValueCallback(d, nil, nil)
    IOHIDDeviceUnscheduleFromRunLoop(d, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    IOHIDDeviceClose(d, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
    devices[ObjectIdentifier(d)] = nil
    t.seized = nil
}

// The fallback when seizing fails: pointer events macOS makes from a single-touch screen MacTouch drives
// are dropped. That is a hardware event (no posting process), not from a trackpad, while the screen
// is touched or within 80 ms of its last report. MacTouch's own events carry its pid and pass. It
// stops the clicks, but not macOS moving the cursor.
// The tap also notices a mouse or trackpad moving the pointer, for the pointer return (Gestures.swift).
var eventTap: CFMachPort?
let tapCB: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return Unmanaged.passUnretained(event) }
    let t = now()
    let fromTouch = event.getIntegerValueField(.mouseEventSubtype) == 0 && devices.values.contains {
        $0.kind == .singleTouch && $0.seized == nil && ($0.touching || t - $0.lastReport < 0.08) && $0.driven
    }
    if fromTouch { return nil }
    if [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains(type),
       event.getIntegerValueField(.mouseEventDeltaX) != 0 || event.getIntegerValueField(.mouseEventDeltaY) != 0 { handMoved() }
    return Unmanaged.passUnretained(event)
}
func startEventTap() {
    guard eventTap == nil, AXIsProcessTrusted() else { return }
    let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown,
                                .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged]
    let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
    guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                      eventsOfInterest: mask, callback: tapCB, userInfo: nil) else {
        log("event tap could not be created; single-touch screens stay with macOS"); return
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    eventTap = tap
    log("event tap active")
}
