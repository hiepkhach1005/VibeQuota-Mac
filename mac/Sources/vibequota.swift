// Port of windows/vibequota.py for macOS: same functions, same names, same order, same data (plain dicts,
// so last_quota.json / settings.json / limit_alerts.json have the same shape on both systems).
// The UI (class App) is in vibequota_app.swift; Mac-only plumbing in platform_mac.swift.
// Change one side -> change the other (see docs/SPEC.md).
import AppKit
import ServiceManagement

let CODEX_HOME = usage_stats.codex_home()  // $CODEX_HOME or ~/.codex
let CLAUDE_DIR = usage_stats.claude_dir()  // $CLAUDE_CONFIG_DIR or ~/.claude
// Claude Code keeps .claude.json inside CLAUDE_CONFIG_DIR when that is set, else next to ~/.claude
let CLAUDE_JSON = (ENV["CLAUDE_CONFIG_DIR"]?.isEmpty == false) ? CLAUDE_DIR.appendingPathComponent(".claude.json")
    : HOME.appendingPathComponent(".claude.json")
let SOURCE_KEYS = ["codex", "claude"]  // Python: the order of SOURCES
let SOURCES: [String: URL] = ["codex": CODEX_HOME.appendingPathComponent("auth.json"),
                              "claude": CLAUDE_DIR.appendingPathComponent(".credentials.json")]

let CODEX_LOCKED = CODEX_HOME.appendingPathComponent("auth.json.vibequota-locked")  // auth.json moved aside while over the limit

/// "plan" (subscription sign-in: limits available), "apikey" (only local log stats) or nil (not used here).
/// Codex with auth_mode other than "chatgpt", or no sign-in token, counts as an API key.
/// While VibeQuota has locked Codex the sign-in lives in CODEX_LOCKED, so that file decides.
func auth_kind(_ key: String) -> String? {
    var src = SOURCES[key]!
    if key == "codex" && !exists(src) && exists(CODEX_LOCKED) { src = CODEX_LOCKED }
    var has_key = (key == "codex" ? ["OPENAI_API_KEY", "CODEX_API_KEY"] : ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"])
        .contains { !(ENV[$0] ?? "").isEmpty }
    if let d = readJSON(src) {
        if key == "codex" {
            let mode = d["auth_mode"]
            if (mode == nil || mode is NSNull || d.s("auth_mode") == "chatgpt") && d.d("tokens").truthy("access_token") {
                return "plan"
            }
            has_key = has_key || d.truthy("OPENAI_API_KEY")
        } else if d.d("claudeAiOauth").truthy("accessToken") {
            return "plan"
        }
    }
    if key == "claude" && keychain_claude()?.truthy("accessToken") == true { return "plan" }  // Mac: Keychain
    if key == "claude" && !has_key { has_key = claude_api_key_configured() }
    return has_key ? "apikey" : nil
}

/// Claude Code with an API key: `primaryApiKey` in ~/.claude.json, or an API key / helper in its settings.
func claude_api_key_configured() -> Bool {
    if readJSON(CLAUDE_JSON)?.truthy("primaryApiKey") == true { return true }
    guard let s = readJSON(CLAUDE_DIR.appendingPathComponent("settings.json")) else { return false }
    let env = s.d("env")
    return s.truthy("apiKeyHelper") || env.truthy("ANTHROPIC_API_KEY") || env.truthy("ANTHROPIC_AUTH_TOKEN")
}

var LIGHT: Bool { light_theme() }
// Mac: system colours, so light / dark menu bars follow macOS (Windows picks hex colours per theme)
var FG: NSColor { .labelColor }
var DIM: NSColor { .secondaryLabelColor }
let APP = "VibeQuota"
let VERSION = "1.0.10"  // keep in step with the release tag and windows/vibequota.py: the updater compares them
let REPO = "hiepkhach1005/VibeQuota"
let UPDATE_EVERY_MS = 6 * 3600 * 1000
let MAC_ASSET = "VibeQuota-mac.zip"  // Windows: VibeQuota.exe in the same release

func is_newer(_ tag: String, _ current: String) -> Bool {
    func parts(_ v: String) -> [Int] {
        let core = v.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: "-").first ?? ""
        return core.split(separator: ".").compactMap { Int($0) }
    }
    return parts(tag).lexicographicallyPrecedes(parts(current)) == false && parts(tag) != parts(current)
}

/// (tag, download URL of VibeQuota-mac.zip) of the newest published release. Public API, no sign-in.
func latest_release() throws -> (String, String?) {
    let rel = try get_json("https://api.github.com/repos/\(REPO)/releases/latest",
                           ["Accept": "application/vnd.github+json", "User-Agent": "vibequota"], timeout: 20)
    let url = rel.a("assets").compactMap { $0 as? J }
        .first { ($0.s("name") ?? "").lowercased() == MAC_ASSET.lowercased() }?.s("browser_download_url")
    return (rel.s("tag_name") ?? "", url)
}

/// Download the new app zip, unpack it next to ours and swap the bundles. (Windows renames the running exe.)
func install_update(_ url: String) throws {
    let app = Bundle.main.bundleURL
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vibequota-update-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let zip = tmp.appendingPathComponent(MAC_ASSET)
    try http(url, headers: ["User-Agent": "vibequota"], timeout: 120).write(to: zip)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    p.arguments = ["-x", "-k", zip.path, tmp.path]
    try p.run(); p.waitUntilExit()
    let new = tmp.appendingPathComponent("\(APP).app")
    guard p.terminationStatus == 0, exists(new.appendingPathComponent("Contents/MacOS/\(APP)")) else {
        throw RuntimeError("downloaded file is not a valid app")  // an error page or a cut-off download
    }
    let old = app.deletingLastPathComponent().appendingPathComponent("\(APP).old.app")
    try? FileManager.default.removeItem(at: old)
    try os_replace(app, old)
    do { try FileManager.default.moveItem(at: new, to: app) } catch {
        try? os_replace(old, app)  // put the running version back
        throw error
    }
}

/// The previous version, kept after a self-update until it has exited.
func remove_old_exe() {
    let old = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("\(APP).old.app")
    try? FileManager.default.removeItem(at: old)
}

/// ~/Library/Application Support/VibeQuota (Windows: %APPDATA%\VibeQuota)
let SETTINGS = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent(APP).appendingPathComponent("settings.json")
let DATA_DIR = SETTINGS.deletingLastPathComponent()
let CACHE = DATA_DIR.appendingPathComponent("last_quota.json")  // last good quota per tool, shown at start-up
let DEFAULT_FONT: J = ["family": "System", "size": 9, "bold": false, "italic": false,  // Windows: Tahoma 10
                       "refresh": 60,  // seconds; Claude quota is fetched less often, see CLAUDE_EVERY
                       "autostart": true, "autoupdate": true, "remaining": false,
                       // hover rows / blocks turned off in Settings; by default the server table shows only lines added and tokens
                       "hover_hidden": ["server:Messages", "server:Lines removed", "server:Threads", "server:Input",
                                        "server:Output", "server:Cache read"]]
// What the Settings window can hide in the hover, chosen apart for each table: saved as "local:<row>" / "server:<row>"
let HOVER_ROWS = ["Messages", "Lines added", "Lines removed", "Sessions", "Requests", "Tool calls", "Input", "Output",
                  "Cache read", "Cache write", "Total tokens", "Cost"]
let HOVER_SERVER_ROWS = ["Messages", "Lines added", "Lines removed", "Threads", "Input", "Output", "Cache read",
                         "Total tokens"]  // what Codex Analytics reports
let HOVER_BLOCKS = [("local", "This machine (local logs) table"), ("server", "Account (server) table"),
                    ("models", "Model (today / 7 days)"), ("tools", "Top tools (7 days)")]
// Spending limits (Windows: DEFAULT_LIMIT, enforce_limit, lock_codex / claude_hook …) are not on the Mac.
let TOOL_NAME = ["codex": "Codex", "claude": "Claude Code"]

/// Start at login (Windows: the HKCU Run key). Only the built app; `swift run`-style dev builds are skipped.
func set_autostart(_ on: Bool) {
    guard Bundle.main.bundlePath.hasSuffix(".app"), !EMBEDDED_IN_STATS else { return }
    guard #available(macOS 13.0, *) else { return }  // mac-stats builds for older macOS too
    let s = SMAppService.mainApp
    if on && s.status != .enabled { try? s.register() }
    if !on && s.status == .enabled { try? s.unregister() }
}
let REFRESH_CHOICES = [(60, "1 min"), (120, "2 min"), (300, "5 min"), (600, "10 min"), (900, "15 min"), (1800, "30 min")]
let FONT_CHOICES = ["System", "System Mono", "Menlo", "Monaco", "Helvetica Neue", "Avenir Next"]  // Windows: Tahoma, Segoe UI…
let SIZE_CHOICES = [8, 9, 10, 11, 12]

// MARK: - HTTP (Python: urllib)

struct HTTPError: Error, CustomStringConvertible {
    let code: Int, headers: [AnyHashable: Any], body: Data
    var description: String { "HTTP Error \(code)" }
}
struct URLError_: Error, CustomStringConvertible { let reason: String; var description: String { reason } }
struct RuntimeError: Error, CustomStringConvertible { let msg: String; init(_ m: String) { msg = m }; var description: String { msg } }
struct FileNotFoundError: Error, CustomStringConvertible { let path: String; var description: String { "No such file: \(path)" } }
struct KeyError: Error, CustomStringConvertible { let key: String; var description: String { "'\(key)'" } }
struct ValueError: Error, CustomStringConvertible { let msg: String; var description: String { msg } }

/// f"{type(e).__name__}: {e}"
func errname(_ e: Error) -> String { "\(type(of: e)): \(e)".replacingOccurrences(of: "URLError_", with: "URLError") }

func run(_ exe: String, _ args: [String]) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit()
}

/// Blocking request (called on worker threads only). Raises HTTPError for 4xx/5xx, URLError_ when offline.
func http(_ url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
          timeout: TimeInterval = 15) throws -> Data {
    guard let u = URL(string: url) else { throw ValueError(msg: "bad URL") }
    var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    req.httpMethod = method
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    req.httpBody = body
    let sem = DispatchSemaphore(value: 0)
    var out: Result<(Data, HTTPURLResponse), Error> = .failure(URLError_(reason: "no answer"))
    URLSession.shared.dataTask(with: req) { data, resp, err in
        if let err { out = .failure(URLError_(reason: err.localizedDescription)) }
        else if let r = resp as? HTTPURLResponse { out = .success((data ?? Data(), r)) }
        sem.signal()
    }.resume()
    sem.wait()
    let (data, r) = try out.get()
    if r.statusCode >= 400 { throw HTTPError(code: r.statusCode, headers: r.allHeaderFields, body: data) }
    return data
}

func get_json(_ url: String, _ headers: [String: String], timeout: TimeInterval = 15) throws -> J {
    let data = try http(url, headers: headers, timeout: timeout)
    guard let j = (try? JSONSerialization.jsonObject(with: data)) as? J else { throw ValueError(msg: "not JSON") }
    return j
}

/// Epoch seconds/ms or ISO string -> local 'dd/mm HH:MM'.
func fmt_time(_ ts: Any?) -> String {
    if let s = ts as? String {
        if s.isEmpty { return "-" }
        return parse_iso(s).map { F_DM_HM.string(from: $0) } ?? s
    }
    if let n = ts as? NSNumber, n.doubleValue != 0 {
        let v = n.doubleValue
        return F_DM_HM.string(from: Date(timeIntervalSince1970: v > 1e11 ? v / 1000 : v))
    }
    return "-"
}

/// Claude only reports usage-limit resets to its own clients, so send its user agent (as Token Watch does).
func claude_cli_version() -> String {
    let dir = HOME.appendingPathComponent(".vscode/extensions")
    let vers = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        .filter { $0.hasPrefix("anthropic.claude-code-") }
        .compactMap { name -> [Int]? in
            let parts = name.split(separator: "-")
            guard parts.count > 2 else { return nil }
            let v = parts[2].split(separator: ".").map { Int($0) }
            return v.contains(nil) ? nil : v.map { $0! }
        }
    guard let best = vers.max(by: { $0.lexicographicallyPrecedes($1) }) else { return "2.1.0" }
    return best.map(String.init).joined(separator: ".")
}

func codex_auth() throws -> J {
    let f = CODEX_HOME.appendingPathComponent("auth.json")
    guard exists(f) else { throw FileNotFoundError(path: f.path) }
    guard let d = readJSON(f) else { throw ValueError(msg: "auth.json is not JSON") }
    guard let t = d["tokens"] as? J else { throw KeyError(key: "tokens") }
    return t
}

func codex_headers(_ t: J) -> [String: String] {
    ["Authorization": "Bearer \(t.s("access_token") ?? "")", "ChatGPT-Account-Id": t.s("account_id") ?? "",
     "Accept": "application/json", "originator": "codex_cli_rs", "User-Agent": "vibequota"]
}

func codex_account() -> String {
    guard let t = try? codex_auth(), let c = jwt_claims(t.s("id_token")) else { return "?" }
    return c.s("email") ?? "?"
}

func claude_account() -> String {
    readJSON(CLAUDE_JSON)?.d("oauthAccount").s("emailAddress") ?? "?"
}

// Shown even when the quota call fails: comes from local files only.
let HEADER: [String: () -> (String, String)] = ["codex": { ("Codex", codex_account()) },
                                                "claude": { ("Claude Code", claude_account()) }]

/// Codex reset credits sorted by expiry, as [title, count, expires, id].
private func codex_reset_credits(_ t: J) -> [J] {
    guard let cr = try? get_json("https://chatgpt.com/backend-api/wham/rate-limit-reset-credits", codex_headers(t)) else { return [] }
    return cr.a("credits").compactMap { $0 as? J }.filter { $0.s("status") == "available" }
        .sorted { "\($0["expires_at"] ?? "")" < "\($1["expires_at"] ?? "")" }
}

func fetch_codex() throws -> J {
    let t = try codex_auth()
    let d = try get_json("https://chatgpt.com/backend-api/wham/usage", codex_headers(t))
    let rl = d.d("rate_limit")
    let p = rl.d("primary_window"), s = rl.d("secondary_window")
    var r: J = ["h5": p["used_percent"] ?? NSNull(), "week": s["used_percent"] ?? NSNull(), "plan": d["plan_type"] ?? NSNull(),
                "limits": [["5H", p["used_percent"] ?? NSNull(), fmt_time(p["reset_at"])],
                           ["Week", s["used_percent"] ?? NSNull(), fmt_time(s["reset_at"])]],
                "notes": rl.truthy("limit_reached") ? ["LIMIT REACHED"] : [], "resets": [Any](), "analytics": NSNull()]
    if d.d("rate_limit_reset_credits").truthy("available_count") {
        let avail = codex_reset_credits(t)
        // 4th item: the credit id that the [Use] button spends (nil: nothing to spend from here)
        var resets: [[Any]] = avail.map { [$0.s("title").flatMap { $0.isEmpty ? nil : $0 } ?? "Reset", 1,
                                           fmt_time($0["expires_at"]), $0["id"] ?? NSNull()] }
        if resets.isEmpty { resets = [["Reset", d.d("rate_limit_reset_credits")["available_count"]!, "-", NSNull()]] }
        r["resets"] = resets
    }
    r["analytics"] = codex_analytics(t) ?? NSNull()
    return r
}

/// When the usage API fails (offline, expired token, 429): 5H / Week from the rate_limits that Codex wrote with
/// its last request on this machine. A window whose reset time has passed reads 0%. Not live.
@discardableResult
func codex_limits_from_log(_ r: inout J, _ api_error0: String) -> Bool {
    guard let (ts, rl) = usage_stats.codex_rate_limits() else { return false }
    var api_error = api_error0
    if api_error.hasPrefix("from local log") {  // kept from an earlier refresh: keep the API's reason
        api_error = api_error.components(separatedBy: " · API: ").last ?? api_error
    }
    let now = Date().timeIntervalSince1970
    var vals: [(String, Double?, String)] = []
    for (key, label) in [("primary", "5H"), ("secondary", "Week")] {
        let w = rl.d(key)
        var pct = w.n("used_percent")
        let reset = w.n("resets_at")
        if pct != nil, let reset, reset < now { pct = 0 }  // that window has reset since the log was written
        vals.append((label, pct, reset.map { fmt_time(NSNumber(value: $0)) } ?? "-"))
    }
    r["h5"] = vals[0].1 ?? NSNull()
    r["week"] = vals[1].1 ?? NSNull()
    r["limits"] = vals.compactMap { v in v.1.map { [v.0, $0, v.2] as [Any] } }
    if !r.truthy("plan") { r["plan"] = rl["plan_type"] ?? NSNull() }
    r["error"] = "from local log at \(F_DM_HM.string(from: Date(timeIntervalSince1970: ts))) · API: \(api_error)"
    return true
}

/// What a JSON file shaped like Codex's auth.json holds, whatever it is called: "plan" for a ChatGPT sign-in,
/// "apikey" for {"OPENAI_API_KEY": "sk-..."}, else nil. Big files are not sign-ins.
func codex_auth_type(_ p: URL) -> String? {
    guard let size = (try? FileManager.default.attributesOfItem(atPath: p.path))?[.size] as? Int, size <= 256 * 1024,
          let d = readJSON(p) else { return nil }
    let t = d.d("tokens")
    if t.truthy("access_token") && (t.truthy("id_token") || t.truthy("refresh_token")) { return "plan" }
    if let k = d.s("OPENAI_API_KEY"), !k.trimmingCharacters(in: .whitespaces).isEmpty { return "apikey" }
    return nil
}

func is_codex_auth(_ p: URL) -> Bool { codex_auth_type(p) != nil }

/// Last 4 characters of the key in an API-key auth file: enough to tell keys apart, never the key.
func api_key_tail(_ p: URL) -> String {
    let k = (readJSON(p)?.s("OPENAI_API_KEY") ?? "").trimmingCharacters(in: .whitespaces)
    let w = k.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
    return String(String.UnicodeScalarView(w).suffix(4))
}

/// Other saved Codex sign-ins: any *.json directly in ~/.codex whose content looks like auth.json. Only read.
func extra_codex_files() -> [URL] {
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: CODEX_HOME.path)) ?? []).sorted()
    return names.filter { $0.hasSuffix(".json") && $0.lowercased() != "auth.json" }
        .map { CODEX_HOME.appendingPathComponent($0) }
        .filter { var dir: ObjCBool = false; return FileManager.default.fileExists(atPath: $0.path, isDirectory: &dir) && !dir.boolValue && is_codex_auth($0) }
}

/// auth_work.json -> work, my-acc.json -> my-acc
func codex_file_label(_ name: String) -> String {
    let stem = (name as NSString).deletingPathExtension
    let s = stem.hasPrefix("auth_") ? String(stem.dropFirst(5)) : stem
    return s.isEmpty ? stem : s
}

/// 5H / Week for each extra Codex sign-in; one failing file never hides the others.
func fetch_codex_extra() -> [J] {
    let main = codex_account()
    let cur = CODEX_HOME.appendingPathComponent("auth.json")
    let main_key = codex_auth_type(cur) == "apikey" ? api_key_tail(cur) : nil  // same key as auth.json: skip
    var out: [J] = [], seen = Set<String>()
    for f in extra_codex_files() {
        var r: J = ["file": f.lastPathComponent, "label": codex_file_label(f.lastPathComponent), "email": "?",
                    "plan": NSNull(), "limits": [Any](), "error": NSNull(), "expired": false]
        if codex_auth_type(f) == "apikey" {  // no quota to fetch: listed so Codex can be switched back to the key
            let tail = api_key_tail(f)
            if seen.contains("apikey|" + tail) || (main_key != nil && !main_key!.isEmpty && tail == main_key) { continue }
            seen.insert("apikey|" + tail)
            r["apikey"] = true
            r["email"] = tail.isEmpty ? "API key" : "API key …\(tail)"
            out.append(r)
            continue
        }
        do {
            guard let t = readJSON(f)?["tokens"] as? J else { throw KeyError(key: "tokens") }
            if let e = jwt_claims(t.s("id_token"))?.s("email") { r["email"] = e }
            let email = r.s("email") ?? "?"
            if email != "?" && (email == main || seen.contains(email)) { continue }  // shown already
            seen.insert(email)
            let d = try get_json("https://chatgpt.com/backend-api/wham/usage", codex_headers(t))
            let rl = d.d("rate_limit")
            r["plan"] = d["plan_type"] ?? NSNull()
            r["limits"] = [("5H", rl.d("primary_window")), ("Week", rl.d("secondary_window"))]
                .compactMap { n, w in w.n("used_percent").map { [n, $0, fmt_time(w["reset_at"])] as [Any] } }
            let n = d.d("rate_limit_reset_credits").n("available_count") ?? 0
            var resets: [[Any]] = []
            if n > 0 {  // same as the main Codex column: list each available reset credit
                resets = codex_reset_credits(t).map { [$0.s("title").flatMap { $0.isEmpty ? nil : $0 } ?? "Reset", 1,
                                                       fmt_time($0["expires_at"])] }
                if resets.isEmpty { resets = [["Reset", Int(n), "-"]] }
            }
            r["resets"] = resets
        } catch let e as HTTPError {
            r["expired"] = e.code == 401  // can still be switched to: Codex renews the token or asks to sign in
            r["error"] = [401: "token expired (sign in again)", 429: "rate limited"][e.code] ?? "HTTP \(e.code)"
        } catch {
            r["error"] = errname(error)
        }
        out.append(r)
    }
    return out
}

/// auth.json -> auth_<current user>.json, then <name> (any sign-in file found in ~/.codex) -> auth.json.
/// Both backed up first; never overwrites a file. Returns the file name the old account was saved as.
func switch_codex_account(_ name: String) throws -> String {
    let codex = CODEX_HOME
    let cur = codex.appendingPathComponent("auth.json"), new = codex.appendingPathComponent(name)
    guard extra_codex_files().contains(where: { $0.lastPathComponent == name }) else { throw FileNotFoundError(path: name) }
    var base: String
    if exists(cur) && codex_auth_type(cur) == "apikey" {  // an API key: name it so it is clearly the key
        let tail = api_key_tail(cur)
        base = "apikey" + (tail.isEmpty ? "" : "_\(tail)")
    } else {
        let acc = codex_account()
        base = acc != "?" ? String(acc.split(separator: "@").first ?? "old")
            .replacingOccurrences(of: "[^\\w.-]", with: "_", options: .regularExpression) : "old"
    }
    var old = codex.appendingPathComponent("auth_\(base).json")
    var i = 2
    while exists(old) { old = codex.appendingPathComponent("auth_\(base)_\(i).json"); i += 1 }
    let bak = codex.appendingPathComponent("auth_backup").appendingPathComponent(F_STAMP2.string(from: Date()))
    let fm = FileManager.default
    try fm.createDirectory(at: bak, withIntermediateDirectories: true)
    if exists(cur) { try? fm.removeItem(at: bak.appendingPathComponent("auth.json")); try fm.copyItem(at: cur, to: bak.appendingPathComponent("auth.json")) }
    try? fm.removeItem(at: bak.appendingPathComponent(name))
    try fm.copyItem(at: new, to: bak.appendingPathComponent(name))
    if exists(cur) { try os_replace(cur, old) }
    do { try os_replace(new, cur) } catch {
        if exists(old) && !exists(cur) { try? os_replace(old, cur) }  // put the old sign-in back
        throw error
    }
    _analytics_cache.lock.lock(); _analytics_cache.at = 0; _analytics_cache.rows = nil; _analytics_cache.lock.unlock()
    return old.lastPathComponent
}

/// [label, pct, reset] from the data / cache; nil when pct is missing.
func lim3(_ x: Any) -> (String, Double, String)? {
    guard let a = x as? [Any], a.count >= 3, let pct = (a[1] as? NSNumber)?.doubleValue else { return nil }
    return ("\(a[0])", pct, "\(a[2])")
}

final class AnalyticsCache { var at: Double = 0; var rows: [[Any]]?; let lock = NSLock() }
let _analytics_cache = AnalyticsCache()

/// Messages, lines of code, threads and tokens of the whole account (every machine and cloud), as on the Codex
/// app's Settings > Analytics page. Daily data, so cached 10 min.
func codex_analytics(_ t: J) -> [[Any]]? {
    _analytics_cache.lock.lock()
    let (at, cached) = (_analytics_cache.at, _analytics_cache.rows)
    _analytics_cache.lock.unlock()
    if Date().timeIntervalSince1970 - at < 600 { return cached }
    let cal = Calendar.current
    let today = cal.startOfDay(for: Date())
    let base = "https://chatgpt.com/backend-api/wham/analytics/"
    var turns: [String: J] = [:], loc: [String: J] = [:]
    do {
        var end = today
        for _ in 0..<10 {  // the API allows at most 365 days per call: walk back until a range is empty
            let q = "start_date=\(F_DAY.string(from: cal.date(byAdding: .day, value: -364, to: end)!))&end_date=\(F_DAY.string(from: end))"
            let got_t = try get_json(base + "daily-workspace-usage-counts?" + q, codex_headers(t)).a("data").compactMap { $0 as? J }
            let got_l = try get_json(base + "code-attribution?" + q, codex_headers(t)).a("data").compactMap { $0 as? J }
            for r in got_t { if let d = r.s("date") { turns[d] = r.d("totals") } }
            for r in got_l { if let d = r.s("date") { loc[d] = r.d("code_attribution").d("lines_of_code") } }
            if got_t.isEmpty && got_l.isEmpty { break }
            end = cal.date(byAdding: .day, value: -365, to: end)!
        }
    } catch {
        return cached
    }
    // dates are YYYY-MM-DD strings, so string comparison works
    let firsts = [F_DAY.string(from: today), F_DAY.string(from: cal.date(byAdding: .day, value: -6, to: today)!),
                  F_DAY.string(from: cal.date(byAdding: .day, value: -29, to: today)!),
                  F_DAY.string(from: cal.date(from: cal.dateComponents([.year], from: today))!), ""]
    func series(_ src: [String: J], _ field: String) -> [Double] {
        firsts.map { f in src.filter { $0.key >= f }.values.reduce(0) { $0 + ($1.n(field) ?? 0) } }
    }
    let rows: [[Any]] = [["Messages", series(turns, "turns")],
                         ["Lines added", series(loc, "added")],
                         ["Lines removed", series(loc, "removed")],
                         ["Threads", series(turns, "threads")],  // summed per day: a thread used on two days counts twice
                         ["Input", series(turns, "uncached_text_input_tokens")], ["Output", series(turns, "text_output_tokens")],
                         ["Cache read", series(turns, "cached_text_input_tokens")], ["Total tokens", series(turns, "text_total_tokens")]]
    _analytics_cache.lock.lock(); _analytics_cache.at = Date().timeIntervalSince1970; _analytics_cache.rows = rows
    _analytics_cache.lock.unlock()
    return rows
}

let CLAUDE_LABELS = ["five_hour": "5H", "seven_day": "Week", "seven_day_opus": "Week Opus",
                     "seven_day_sonnet": "Week Sonnet"]

func post_json(_ url: String, _ headers: [String: String], _ body: J) throws -> J {
    var h = headers; h["Content-Type"] = "application/json"
    let raw: Data
    do {
        raw = try http(url, method: "POST", headers: h, body: try JSONSerialization.data(withJSONObject: body), timeout: 25)
    } catch let e as HTTPError {
        let detail = String(decoding: e.body.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw RuntimeError("HTTP \(e.code)\(detail.isEmpty ? "" : ": " + detail)")
    }
    return ((try? JSONSerialization.jsonObject(with: raw.isEmpty ? Data("{}".utf8) : raw)) as? J) ?? [:]
}

private func claude_oauth() throws -> J {
    let f = CLAUDE_DIR.appendingPathComponent(".credentials.json")
    // macOS: Claude Code keeps its sign-in in the Keychain ("Claude Code-credentials"); the file is the fallback
    if let kc = keychain_claude(), kc.truthy("accessToken") { return kc }
    guard exists(f) else { throw FileNotFoundError(path: f.path) }
    guard let o = readJSON(f)?["claudeAiOauth"] as? J else { throw KeyError(key: "claudeAiOauth") }
    return o
}

/// Claude Code on macOS stores {"claudeAiOauth": {...}} in the login Keychain. Read-only, via `security`
/// (the item's ACL already trusts /usr/bin/security, so no prompt appears).
func keychain_claude() -> J? {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    return ((try? JSONSerialization.jsonObject(with: data)) as? J)?["claudeAiOauth"] as? J
}

private func claude_headers(_ o: J) -> [String: String] {
    ["Authorization": "Bearer \(o.s("accessToken") ?? "")", "anthropic-beta": "oauth-2025-04-20",
     "User-Agent": "claude-cli/\(claude_cli_version()) (external, cli)", "x-app": "cli"]
}

/// Spend one usage-limit reset, the same calls Token Watch makes. Throws with a short reason on failure.
func use_limit_reset(_ key: String, _ reset_id: String) throws {
    if key == "codex" {
        let t = try codex_auth()
        _ = try post_json("https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume", codex_headers(t),
                          ["credit_id": reset_id, "redeem_request_id": UUID().uuidString.lowercased()])
        return
    }
    var h = claude_headers(try claude_oauth()); h["Accept"] = "application/json"
    let org = (try get_json("https://api.anthropic.com/api/oauth/profile", h).d("organization").s("uuid") ?? "")
        .trimmingCharacters(in: .whitespaces)
    if org.isEmpty { throw RuntimeError("the Claude account is not in an organization") }
    let res = try post_json("https://api.anthropic.com/api/organizations/\(org.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? org)/reset_rate_limits",
                            h, ["program": "cedar_ember", "grant_id": reset_id, "request_id": UUID().uuidString.lowercased()])
    if res.s("result") != "reset" {
        throw RuntimeError("Claude did not apply it: \(res.s("result") ?? "unreadable answer, it may have been applied")"
                           + (res.truthy("reason") ? " (\(res["reason"]!))" : ""))
    }
}

func fetch_claude() throws -> J {
    let o = try claude_oauth()
    // Same request as Token Watch: cedar_ember=1 asks for the usage-limit resets, x-app/user-agent mark a CLI client
    var h = claude_headers(o); h["Content-Type"] = "application/json"
    let d = try get_json("https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1", h)
    var limits: [[Any]] = d.keys.sorted().compactMap { k in
        guard let v = d[k] as? J, let u = v.n("utilization") else { return nil }
        return [CLAUDE_LABELS[k] ?? k, u, fmt_time(v["resets_at"])]
    }
    // Python keeps the API's key order: put the known windows first, in their usual order
    let order = ["five_hour", "seven_day", "seven_day_opus", "seven_day_sonnet"].map { CLAUDE_LABELS[$0]! }
    limits.sort { (order.firstIndex(of: "\($0[0])") ?? 99) < (order.firstIndex(of: "\($1[0])") ?? 99) }
    var r: J = ["h5": d.d("five_hour")["utilization"] ?? NSNull(), "week": d.d("seven_day")["utilization"] ?? NSNull(),
                "plan": o["subscriptionType"] ?? NSNull(), "resets": [Any](), "analytics": NSNull()]
    var notes: [String] = []
    if d.truthy("limits") {  // the array describes the per-model limits itself; keep only 5H/Week from the old keys
        limits = limits.filter { ["5H", "Week"].contains("\($0[0])") }
    }
    var seen = Set(limits.map { "\($0[0])" })
    for (i, x) in d.a("limits").enumerated() {  // per-model / per-surface limits, labelled as Token Watch does
        guard let lim = x as? J, let pct = lim.n("percent") else { continue }
        let kind = (lim.s("kind") ?? "").trimmingCharacters(in: .whitespaces)
        let group = (lim.s("group") ?? "").trimmingCharacters(in: .whitespaces)
        let scope = lim.d("scope")
        let model = (scope.d("model").s("display_name").flatMap { $0.isEmpty ? nil : $0 } ?? scope.d("model").s("id") ?? "")
            .trimmingCharacters(in: .whitespaces)
        let surface = (scope.s("surface") ?? "").trimmingCharacters(in: .whitespaces)
        let label: String
        if kind == "session" { label = "5H" }
        else if kind == "weekly_all" { label = "Week" }
        else if group == "weekly" && (!model.isEmpty || !surface.isEmpty) {
            label = "\(model.isEmpty ? surface.capitalized : model)\(!model.isEmpty && !surface.isEmpty ? " (\(surface))" : "") · Week"
        } else { label = kind.isEmpty ? "Limit \(i + 1)" : kind }
        if !seen.contains(label) {
            seen.insert(label)
            limits.append([label, pct, fmt_time(lim["resets_at"])])
        }
    }
    r["limits"] = limits
    let extra = d.d("extra_usage")
    if extra.truthy("is_enabled") {
        notes.append("Extra usage: \(extra["used_credits"] ?? "None") / \(extra["monthly_limit"] ?? "None")")
    }
    let ce = d.d("cedar_ember")  // usage-limit resets
    let grants = ce.a("grants").compactMap { $0 as? J }.filter { !$0.truthy("paused") && ($0.n("resets_left") ?? 0) > 0 }
        .sorted { "\($0["ends_at"] ?? "")" < "\($1["ends_at"] ?? "")" }
    // 4th item: the grant id for [Use]; nil when Claude says it cannot be used right now
    r["resets"] = grants.map { g -> [Any] in
        [g.s("label").flatMap { $0.isEmpty ? nil : $0 } ?? "Reset", Int(g.n("resets_left") ?? 0), fmt_time(g["ends_at"]),
         g.b("usable_now") == true ? (g["id"] ?? NSNull()) : NSNull()]
    }
    if grants.isEmpty && ce.b("eligible") == false {
        notes.append("Limit resets: not eligible (\(ce.s("ineligible_reason") ?? "?"))")
    } else if grants.isEmpty {  // Claude sends cedar_ember = null when the account has no reset to offer
        notes.append("Limit resets: none available")
    }
    r["notes"] = notes
    return r
}

final class Throttle { var BACKOFF: [String: (Double, Int)] = [:]; var NEXT_FETCH: [String: Double] = [:]; let lock = NSLock() }
let throttle = Throttle()  // fn -> (skip-until, consecutive 429 count) / earliest automatic fetch, set after a success
let BACKOFF_STEPS: [Double] = [180, 360, 720, 900]  // seconds, per consecutive 429 (same as Token Watch)
let CLAUDE_EVERY: (Double, Double) = (180, 210)  // seconds, random in between: Claude rate-limits faster polling
let FETCHERS: [String: () throws -> J] = ["codex": fetch_codex, "claude": fetch_claude]

/// Seconds from a Retry-After header (number or HTTP date); 0 when missing, invalid or not in the future.
func retry_after(_ value: String?) -> Double {
    guard let value, !value.isEmpty else { return 0 }
    if let n = Int(value.trimmingCharacters(in: .whitespaces)) { return Double(max(0, n)) }
    let f = df("EEE, dd MMM yyyy HH:mm:ss zzz")
    guard let d = f.date(from: value) else { return 0 }
    return max(0, d.timeIntervalSinceNow)
}

func safe(_ fn: String, _ prev: J?, _ force: Bool = false) -> J {
    let now = Date().timeIntervalSince1970
    throttle.lock.lock()
    let next = throttle.NEXT_FETCH[fn] ?? 0
    let (until, n) = throttle.BACKOFF[fn] ?? (0, 0)
    throttle.lock.unlock()
    if let prev, !force && now < next { return prev }  // not due yet: keep the last numbers
    if let prev, now < until { return prev }  // still cooling down after a 429: keep showing the last numbers
    var msg: String
    do {
        var r = try FETCHERS[fn]!()
        r["updated"] = now_dmhms(); r["error"] = NSNull()
        throttle.lock.lock()
        throttle.BACKOFF[fn] = nil
        if fn == "claude" { throttle.NEXT_FETCH[fn] = now + Double.random(in: CLAUDE_EVERY.0...CLAUDE_EVERY.1) }
        throttle.lock.unlock()
        return r
    } catch let e as HTTPError {
        if e.code == 429 {  // Retry-After is often 0, then back off ourselves: 3, 6, 12, then 15 min max
            let ra = (e.headers.first { "\($0.key)".lowercased() == "retry-after" }?.value as? String)
            var wait = retry_after(ra)
            if wait == 0 { wait = BACKOFF_STEPS[min(n, BACKOFF_STEPS.count - 1)] }
            throttle.lock.lock(); throttle.BACKOFF[fn] = (now + wait, n + 1); throttle.lock.unlock()
            msg = "rate limited, retry after \(F_HM.string(from: Date(timeIntervalSince1970: now + wait)))"
        } else {
            msg = e.code == 401 ? "token expired: use the CLI once" : "HTTP \(e.code)"
        }
    } catch is FileNotFoundError {  // no auth / credentials: signed out (or moved aside by a block)
        msg = "not signed in"
    } catch let e as URLError_ {
        msg = "offline (\(e.reason))"
    } catch {
        msg = errname(error)
    }
    var r = prev ?? ["h5": NSNull(), "week": NSNull(), "plan": NSNull(), "limits": [Any](), "notes": [Any](),
                     "resets": [Any](), "analytics": NSNull(), "updated": NSNull()]
    r["error"] = msg
    return r
}

func human(_ v0: Double?) -> String {
    let v = v0 ?? 0
    if abs(v) < 100_000 { return comma0(v) }  // up to 5 digits: exact, e.g. 51,988
    for (div, unit) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where abs(v) >= div {
        return String(format: "%.1f", v / div) + unit
    }
    return comma0(v)
}

typealias Seg = (String, String)  // (text, tag), as in Python

func codex_extra_segments(_ accts: [J], _ updated: String?) -> [Seg] {
    var out: [Seg] = []
    func line(_ parts: Seg...) { out += parts; out.append(("\n", "")) }
    line(("Codex accounts", "title"))
    line(("", ""))
    for a in accts {
        let canSwitch = a.truthy("apikey") || a.truthy("expired") || (a.truthy("limits") && !a.truthy("error"))
        out += [(a.s("label").flatMap { $0.isEmpty ? nil : $0 } ?? codex_file_label(a.s("file") ?? ""), "head"),
                ("  \(a.s("email") ?? "?")", "dim"), (a.truthy("plan") ? "  \(a.s("plan") ?? "")" : "", "dim")]
        if canSwitch { out += [("  ", ""), ("[Switch]", "switch:" + (a.s("file") ?? ""))] }
        out.append(("\n", ""))
        if a.truthy("apikey") { line(("  No usage limits (API key)", "dim")) }
        if a.truthy("error") { line(("  ! " + (a.s("error") ?? ""), "err")) }
        let limits = a.a("limits").compactMap(lim3)
        if !limits.isEmpty {
            line(("  " + lp("Limit", 6) + rp("Used", 6) + rp("Left", 7) + "   " + lp("Resets at", 12), "dim"))
            for (label, pct, reset) in limits {
                line(("  " + lp(label, 6), ""), (rp(f0(pct), 5) + "%", "pct_" + level(pct)),
                     (rp(f0(100 - pct), 6) + "%", "pct_" + level(pct)), ("   " + lp(reset, 12), ""))
            }
        }
        if a.truthy("limits") || a.truthy("resets") {
            let resets = a.a("resets").compactMap { $0 as? [Any] }
            if !resets.isEmpty {
                line(("  " + lp("Limit resets", 26) + rp("Left", 5) + "   " + lp("Expires", 12), "dim"))
                for x in resets {
                    line(("  " + lp(cut("\(x[0])", 26), 26) + rp("\(x[1])", 5) + "   " + lp("\(x[2])", 12), ""))
                }
            } else if !a.truthy("error") {
                line(("  Limit resets: none", "dim"))
            }
        }
        line(("", ""))
    }
    if let updated { line(("Updated \(updated)", "dim")) }
    return out
}

/// The limit-reset state of the hover (which [Use] awaits confirmation, a running request, its result)
/// and the rows / blocks turned off in Settings. Python passes it as the `ui` dict.
struct HoverUI {
    var confirm: (String, String)?
    var busy: String?
    var msg: [String: (String, String)] = [:]
    var hidden: [String] = []
}

/// The hover text for one tool as (text, tag) pieces; tags style it (see App.tag_attrs).
func popup_segments(_ key: String, _ d: J?, _ st0: J?, _ ui: HoverUI = HoverUI()) -> [Seg] {
    var out: [Seg] = []
    func line(_ parts: Seg...) { out += parts; out.append(("\n", "")) }
    func lineA(_ parts: [Seg]) { out += parts; out.append(("\n", "")) }
    var st = st0
    let (name, account) = HEADER[key]!()
    let plan = d?.s("plan")
    line((name, "title"), (plan.map { "  \($0)" } ?? "", "dim"))
    if account != "?" { line((account, "dim")) }
    if let d, d.truthy("apikey") { line(("Usage limits not available (API key)", "dim")) }
    // (Windows: the spending-limit lines from d["guard"] go here; the Mac has no spending limits)
    if let err = d?.s("error"), !err.isEmpty, !err.hasPrefix("rate limited") {  // a 429 just retries later
        // start-up saved numbers, or 5H / Week read from the local log while the API fails: notes, not errors
        let cached = err.hasPrefix("cached from") || err.hasPrefix("from local log")
        var text = (cached ? "" : "! ") + err
        let width = 56  // the hover column fits its tables: a long error is wrapped, never widening it
        while !text.isEmpty {
            line((cut(text, width), cached ? "dim" : "err"))
            text = text.count > width ? "  " + String(text.dropFirst(width)) : ""
        }
    }
    line(("", ""))

    let limits = (d?.a("limits") ?? []).compactMap(lim3)
    if !limits.isEmpty {
        line((lp("Limit", 12) + rp("Used", 6) + rp("Left", 7) + "   " + lp("Resets at", 12), "head"))
        for (label, pct, reset) in limits {
            line((lp(label, 12), ""), (rp(f0(pct), 5) + "%", "pct_" + level(pct)),
                 (rp(f0(100 - pct), 6) + "%", "pct_" + level(pct)), ("   " + lp(reset, 12), ""))
        }
        for note in (d?.a("notes") ?? []).compactMap({ $0 as? String }) {
            line((note, note.contains("REACHED") ? "err" : "dim"))
        }
        line(("", ""))
    }
    let resets = (d?.a("resets") ?? []).compactMap { $0 as? [Any] }
    if let d, !resets.isEmpty {
        line((lp("Limit resets", 38) + rp("Left", 5) + "   " + lp("Expires", 12), "head"))
        let busy = ui.busy == key
        for x in resets where x.count >= 3 {  // 3 items in an old cache: no id, no button
            let rid = x.count > 3 ? x[3] as? String : nil
            var parts: [Seg] = [(lp(cut("\(x[0])", 38), 38) + rp("\(x[1])", 5) + "   " + lp("\(x[2])", 12), "")]
            if let rid, !busy, !d.truthy("apikey") { parts += [("  ", ""), ("[Use]", "use:\(key):\(rid)")] }
            lineA(parts)
            if let rid, let c = ui.confirm, c == (key, rid) {  // confirmation right under the row, inside the hover
                line(("  Use this reset now? It cannot be undone.  ", "warn"),
                     ("[Yes]", "yes:\(key):\(rid)"), ("  ", ""), ("[No]", "no:"))
            }
        }
        if busy { line(("  Using the reset…", "dim")) }
        if let (text0, tag) = ui.msg[key] {
            var text = text0
            while !text.isEmpty { line(("  " + cut(text, 54), tag)); text = String(text.dropFirst(54)) }
        }
        line(("", ""))
    }

    let cols = ["Today", "7 days", "30 days", "Year", "All time"]
    let periods = ["today", "7d", "30d", "year", "all"]
    // Two separate areas, never mixed: the account as the server reports it (Codex Analytics: every machine and
    // the cloud, but daily data that lags, so today can read 0), and this machine's logs (live, every refresh).
    var server: [(String, [String])] = (d?["analytics"] as? [Any] ?? []).compactMap {
        guard let row = $0 as? [Any], row.count == 2, let vals = row[1] as? [Any] else { return nil }
        return ("\(row[0])", vals.map { human(($0 as? NSNumber)?.doubleValue) })
    }
    var local: [(String, [String])] = []
    if let st {
        let rows: [(String, String, (Double?) -> String)] = [
            ("Messages", "messages", human), ("Lines added", "lines_added", human),
            ("Lines removed", "lines_removed", human), ("Sessions", "sessions", human),
            ("Requests", "requests", human), ("Tool calls", "tool_calls", human),
            ("Input", "input", human), ("Output", "output", human),
            ("Cache read", "cache_read", human), ("Cache write", "cache_write", human),
            ("Total tokens", "total", human), ("Cost", "cost_usd", { "$" + comma2($0 ?? 0) })]
        for (label, k, fmt) in rows {
            local.append((label, periods.map { fmt(st.d($0).n(k)) }))
        }
    }
    let hidden = Set(ui.hidden)  // rows / blocks turned off in Settings
    local = local.filter { !hidden.contains("local:" + $0.0) }
    server = server.filter { !hidden.contains("server:" + $0.0) }
    let header = lp("", 14) + cols.map { rp($0, 10) }.joined()
    if !hidden.contains("local") {
        line(("This machine (local logs, live)", "head"))
        if st != nil, let note = d?.s("stats_note"), !note.isEmpty { line((note, "dim")) }
        if st == nil {
            line(("Reading local session logs for tokens / cost…", "dim"))
            line(("(first start can take ~30 s)", "dim"))
        } else if !local.isEmpty {
            line((header, "head"))
            for (label, vals) in local {
                line((lp(label, 14), label != "Cost" ? "dim" : ""), (vals.map { rp($0, 10) }.joined(), label == "Cost" ? "cost" : ""))
            }
            if let unpriced = st!.d("all").n("unpriced"), unpriced > 0, !hidden.contains("local:Cost") {
                line(("Cost leaves out \(human(unpriced)) requests to models with no known price", "dim"))
            }
        }
        line(("", ""))
    }
    if !server.isEmpty && !hidden.contains("server") {  // below the live local table: the account totals lag
        line(("Account (server: all machines, updated with a delay)", "head"))
        line((header, "head"))
        for (label, vals) in server { line((lp(label, 14), "dim"), (vals.map { rp($0, 10) }.joined(), "")) }
        line(("", ""))
    }
    if hidden.contains("models"), var s = st { var w = s.d("7d"); w["top_models"] = [Any](); s["7d"] = w; st = s }
    if hidden.contains("tools"), var s = st { var w = s.d("7d"); w["top_tools"] = [Any](); s["7d"] = w; st = s }
    let top_models = (st?.d("7d").a("top_models") ?? []).compactMap { $0 as? J }
    if let st, !top_models.isEmpty {
        // Same rows as before (the 7-day top models), with today's tokens / cost beside them: no extra height.
        let today = st.d("today").d("models")
        line((lp("Model", 20), "head"), (rp("Today", 16), "head"), ("   ", ""), (rp("7 days", 16), "head"))
        for m in top_models {
            let mname = m.s("name") ?? "?"
            let t = today[mname] as? J
            line((lp(cut(mname, 20), 20), ""),
                 (rp(t != nil ? human(t!.n("tokens")) : "–", 7), "dim"),
                 (rp(t != nil ? "$" + comma2(t!.n("cost") ?? 0) : "", 9), t != nil ? "cost" : "dim"),
                 ("   ", ""),
                 (rp(human(m.n("tokens")), 7), "dim"), (rp("$" + comma2(m.n("cost") ?? 0), 9), "cost"))
        }
        line(("", ""))
    }
    let top_tools = (st?.d("7d").a("top_tools") ?? []).compactMap { $0 as? [Any] }
    if !top_tools.isEmpty {
        line(("Top tools (7 days)", "head"))
        line((top_tools.map { "\($0[0]) \(human(($0[1] as? NSNumber)?.doubleValue))" }.joined(separator: "  "), "dim"))
    }
    if let u = d?.s("updated"), !u.isEmpty {
        line(("", ""))
        line(("Updated \(u)", "dim"))
    }
    return out
}

func level(_ pct: Double) -> String { pct >= 90 ? "hi" : pct >= 70 ? "mid" : "ok" }

func color(_ pct: Double?) -> NSColor {
    guard let pct else { return DIM }
    return pct >= 90 ? .systemRed : pct >= 70 ? .systemOrange : .systemGreen
}

/// True if we are the only VibeQuota. Right after a self-update the old copy is still exiting: wait for it.
func single_instance() -> Bool {
    let me = ProcessInfo.processInfo.processIdentifier
    let tries = CommandLine.arguments.contains("--after-update") ? 40 : 1
    for i in 0..<tries {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me }
        if others.isEmpty { return true }
        if i < tries - 1 { Thread.sleep(forTimeInterval: 0.5) }
    }
    return false
}
