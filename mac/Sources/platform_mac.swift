// Mac-only plumbing with no counterpart in windows/vibequota.py: JSON / file helpers that Python gets from
// its standard library, date parsing, text padding (Python f-string widths) and colour parsing.
import AppKit

typealias J = [String: Any]

let HOME = FileManager.default.homeDirectoryForCurrentUser
let ENV = ProcessInfo.processInfo.environment

func expand(_ p: String) -> URL { URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }

// MARK: - file / JSON helpers

func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

/// json.loads(p.read_text()) for a dict; nil when missing, unreadable or not an object. A BOM is fine.
func readJSON(_ u: URL) -> J? {
    guard var data = try? Data(contentsOf: u) else { return nil }
    if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) }
    return (try? JSONSerialization.jsonObject(with: data)) as? J
}

func readAnyJSON(_ u: URL) throws -> Any {
    var data = try Data(contentsOf: u)
    if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) }
    return try JSONSerialization.jsonObject(with: data)
}

/// Write JSON through a temp file and an atomic rename.
func writeJSON(_ obj: Any, _ u: URL, pretty: Bool = false) throws {
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    var opts: JSONSerialization.WritingOptions = [.withoutEscapingSlashes]
    if pretty { opts.formUnion([.prettyPrinted, .sortedKeys]) }
    var data = try JSONSerialization.data(withJSONObject: obj, options: opts)
    if pretty { data.append(0x0A) }
    let tmp = u.deletingLastPathComponent().appendingPathComponent(u.lastPathComponent + ".vibequota-tmp")
    try data.write(to: tmp)
    try os_replace(tmp, u)
}

/// os.replace: rename over the target, atomic on the same volume.
func os_replace(_ src: URL, _ dst: URL) throws {
    if rename(src.path, dst.path) != 0 {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                      userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno)) + ": " + dst.lastPathComponent])
    }
}

extension Dictionary where Key == String, Value == Any {
    func d(_ k: String) -> J { (self[k] as? J) ?? [:] }
    func s(_ k: String) -> String? { self[k] as? String }
    func n(_ k: String) -> Double? {
        guard let v = self[k], !(v is NSNull) else { return nil }
        if let num = v as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() { return num.doubleValue }
        return nil
    }
    func a(_ k: String) -> [Any] { (self[k] as? [Any]) ?? [] }
    func b(_ k: String) -> Bool? {
        if let num = self[k] as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() { return num.boolValue }
        return nil
    }
    /// Python truthiness of d.get(k)
    func truthy(_ k: String) -> Bool {
        guard let v = self[k], !(v is NSNull) else { return false }
        if let s = v as? String { return !s.isEmpty }
        if let n = v as? NSNumber { return n.doubleValue != 0 }
        if let a = v as? [Any] { return !a.isEmpty }
        if let o = v as? J { return !o.isEmpty }
        return true
    }
}

/// The claims of a JWT (base64url middle part), as json.loads(urlsafe_b64decode(...)).
func jwt_claims(_ token: String?) -> J? {
    guard let token else { return nil }
    let parts = token.split(separator: ".")
    guard parts.count > 1 else { return nil }
    var p = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while p.count % 4 != 0 { p += "=" }
    guard let data = Data(base64Encoded: p) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? J
}

// MARK: - dates

func df(_ f: String) -> DateFormatter {
    let x = DateFormatter(); x.locale = Locale(identifier: "en_US_POSIX"); x.dateFormat = f; return x
}
let F_DM_HM = df("dd/MM HH:mm"), F_DM_HMS = df("dd/MM HH:mm:ss"), F_HM = df("HH:mm"),
    F_DAY = df("yyyy-MM-dd"), F_MONTH = df("yyyy-MM"), F_STAMP = df("yyyyMMddHHmmss"),
    F_STAMP2 = df("yyyyMMdd_HHmmss"), F_FULL = df("yyyy-MM-dd HH:mm:ss")

/// datetime.now():%d/%m %H:%M:%S
func now_dmhms() -> String { F_DM_HMS.string(from: Date()) }

private let ISO_FRAC: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
}()
private let ISO_PLAIN: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
}()
private let ISO_FALLBACK = ["yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXXXX", "yyyy-MM-dd'T'HH:mm:ssXXXXX",
                            "yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss"].map(df)

/// datetime.fromisoformat(s.replace("Z", "+00:00")) as a Date; nil when unreadable.
func parse_iso(_ s: String) -> Date? {
    if let d = ISO_FRAC.date(from: s) ?? ISO_PLAIN.date(from: s) { return d }
    for f in ISO_FALLBACK { if let d = f.date(from: s) { return d } }
    return nil
}

// MARK: - text (Python format widths)

/// f"{s:<w}" (left) or f"{s:>w}" (right)
func pad(_ s: String, _ w: Int, right: Bool = false) -> String {
    let n = s.count
    if n >= w { return s }
    let sp = String(repeating: " ", count: w - n)
    return right ? sp + s : s + sp
}
func lp(_ s: String, _ w: Int) -> String { pad(s, w) }
func rp(_ s: String, _ w: Int) -> String { pad(s, w, right: true) }

/// s[:n]
func cut(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) : s }

/// f"{v:.0f}"
func f0(_ v: Double) -> String { String(format: "%.0f", v) }

/// f"{v:g}"
func fg(_ v: Double) -> String {
    v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : String(format: "%g", v)
}

private let GROUPED: NumberFormatter = {
    let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US")
    f.maximumFractionDigits = 0; f.roundingMode = .halfEven; return f
}()
private let GROUPED2: NumberFormatter = {
    let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US")
    f.minimumFractionDigits = 2; f.maximumFractionDigits = 2; return f
}()
/// f"{v:,.0f}"
func comma0(_ v: Double) -> String { GROUPED.string(from: NSNumber(value: v)) ?? f0(v) }
/// f"{v:,.2f}"
func comma2(_ v: Double) -> String { GROUPED2.string(from: NSNumber(value: v)) ?? String(format: "%.2f", v) }

// MARK: - colours

func hex(_ s: String) -> NSColor {
    var v: UInt64 = 0
    Scanner(string: s.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                   blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

/// Windows: light_theme() reads the registry. Mac: the menu bar's appearance.
/// True when these sources are compiled into the Stats-based app (mac-stats/): that app owns
/// login start-up and updates, so VibeQuota's own SMAppService and self-update stay off.
var EMBEDDED_IN_STATS = false

func light_theme() -> Bool {
    NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
}

/// Run on the main thread (Python: self.root.after(0, ...)).
func on_main(_ f: @escaping () -> Void) {
    if Thread.isMainThread { f() } else { DispatchQueue.main.async(execute: f) }
}

/// Bundled resource (Python: ASSETS / name).
func asset(_ name: String) -> NSImage? {
    if let u = Bundle.main.url(forResource: name, withExtension: nil) { return NSImage(contentsOf: u) }
    let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources").appendingPathComponent(name)
    return NSImage(contentsOf: dev)
}
