// Mac only: the VibeQuota data and actions without menu-bar UI (Python: the non-tk half of `class App`).
// Used by the standalone menu-bar App (vibequota_app.swift) and by the Quota module of the Stats-based
// build (mac-stats/Stats/Quota). Same refresh / cache / reset / switch logic as before; only the owner of
// the widget, the details window and the timer differs.
import AppKit
import UserNotifications

/// Mac: Claude first, then Codex, in the widget and the details (Windows keeps SOURCE_KEYS order).
let MAC_ORDER = ["claude", "codex"]

/// One widget row: icon, then either one label ("API key") or the 5H / W cells.
struct QuotaRow {
    var key: String
    var icon: NSImage?
    var single: String?
    var cells: [(String, NSColor)]  // 5H tag, 5H %, W tag, W %
    var dimmed: Bool
    var used: [Double?] = []        // 5H, Week used % (nil = unknown): lets a widget pick its own colours
}

final class QuotaCore {
    var sources: [String] = []
    var data: [String: J] = [:]
    var cfg: J = DEFAULT_FONT
    var hidden: [String] = []
    var reset_ui = HoverUI()
    var dimmed = false
    private var _busy = false
    private var _pending_details = false  // details opened while a % refresh was running: refresh again after it

    /// Mac: the details are open. Only then are the local logs read (tokens, cost, tools) and the extra Codex
    /// accounts fetched; a closed details view needs only the 5H / Week % from the servers.
    var details_open = false {
        didSet { if details_open && !oldValue { refresh_details() } }
    }

    /// Main thread: rows, numbers or details changed.
    var onChange: (() -> Void)?
    /// Main thread: the details should close (before a modal alert).
    var onHideDetails: (() -> Void)?

    init() {
        // only show tools that are used on this machine (signed in, or API key)
        sources = MAC_ORDER.filter { auth_kind($0) != nil }
        let cached = readJSON(CACHE) ?? [:]
        for k in sources {
            guard var c = cached[k] as? J else { continue }
            c["error"] = "cached from \(c.s("updated") ?? "?")"
            c["apikey"] = auth_kind(k) == "apikey"  // the sign-in may have changed since the cache was written
            if c["stats"] != nil { c["stats_note"] = "as of \(c.s("stats_at") ?? "?") · updating…" }
            data[k] = c
        }
        if !extra_codex_files().isEmpty, let ce = cached["codex_extra"] as? J { data["codex_extra"] = ce }
        var c = DEFAULT_FONT
        for (k, v) in readJSON(SETTINGS) ?? [:] { c[k] = v }
        cfg = c
        hidden = (cfg["hover_hidden"] as? [Any] ?? []).compactMap { $0 as? String }
    }

    var refresh_every: Int { (cfg["refresh"] as? NSNumber)?.intValue ?? 60 }
    var show_remaining: Bool { cfg.b("remaining") ?? false }

    private var icons: [String: NSImage] = [:]

    /// The tool's icon, loaded once per file (light / dark Codex icon follows the appearance).
    func icon(_ key: String) -> NSImage? {
        let name = key == "codex" ? "icon_codex_\(LIGHT ? "light" : "dark").png" : "icon_claude.png"
        if let i = icons[name] { return i }
        let i = asset(name)
        icons[name] = i
        return i
    }

    func notify(_ text: String) {
        let c = UNMutableNotificationContent()
        c.title = APP; c.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    @discardableResult
    func save_settings() -> J {
        cfg["hover_hidden"] = hidden
        try? writeJSON(cfg, SETTINGS)
        return cfg
    }

    /// Re-check which tools are signed in / have a key (cheap file reads). True when the list changed.
    @discardableResult
    func sync_sources() -> Bool { apply_sources(MAC_ORDER.filter { auth_kind($0) != nil }) }

    /// Main thread: take the list of signed-in tools found by sync_sources / refresh. True when it changed.
    @discardableResult
    func apply_sources(_ now: [String]) -> Bool {
        if now == sources { return false }
        for k in Set(sources).subtracting(now) { data[k] = nil }
        sources = now
        return true
    }

    // MARK: - widget numbers (Python: show_numbers)

    func rows() -> [QuotaRow] {
        sources.map { key in
            let d = data[key] ?? [:]
            if d.truthy("apikey") {  // one label across the row instead of 5H / W
                return QuotaRow(key: key, icon: icon(key), single: "API key", cells: [], dimmed: dimmed)
            }
            let remaining = show_remaining
            func txt(_ v: Double?) -> String { v == nil ? "--%" : f0(remaining ? 100 - v! : v!) + "%" }
            let h5 = d.n("h5"), wk = d.n("week")
            // Mac: each % coloured by what is left
            return QuotaRow(key: key, icon: icon(key), single: nil,
                            cells: [("5H", FG), (txt(h5), rem_color(h5.map { 100 - $0 })),
                                    ("W", FG), (txt(wk), rem_color(wk.map { 100 - $0 }))],
                            dimmed: dimmed, used: [h5, wk])
        }
    }

    // MARK: - refresh (Python: refresh / update_ui)

    /// force (user asked): also fetch what is not due yet; a 429 cool-down still applies.
    /// Fetches on a background queue; `done` runs on the main thread after update_ui.
    func refresh(force: Bool = false, done: (() -> Void)? = nil) {
        on_main {
            if self._busy { done?(); return }  // a refresh is running: let that one finish
            self._busy = true
            let details = self.details_open
            DispatchQueue.global(qos: .utility).async {
                // sign-in check off the main thread: Claude's is a Keychain read through /usr/bin/security
                let now = MAC_ORDER.filter { auth_kind($0) != nil }
                var srcs: [String] = [], prevs: [String: J] = [:]
                DispatchQueue.main.sync {
                    if self.apply_sources(now) { self.onChange?() }  // signed in / out, or a key added: show or hide that row
                    srcs = self.sources; prevs = self.data
                }
                let (new, extra) = QuotaCore.fetch(srcs, prevs, force, details: details)
                on_main {
                    self.update_ui(new, details ? extra : prevs["codex_extra"])
                    done?()
                    if self._pending_details { self._pending_details = false; self.refresh_details() }
                }
            }
        }
    }

    /// The details were just opened: read the logs now (the % keep their own schedule, nothing is forced).
    func refresh_details() {
        on_main {
            if self._busy { self._pending_details = true; return }
            self.refresh()
        }
    }

    /// The blocking part of a refresh: quota from the servers; with details, also local stats from the logs
    /// and the extra Codex accounts. Without details the last stats are kept as they are.
    static func fetch(_ srcs: [String], _ prevs: [String: J], _ force: Bool, details: Bool = true) -> ([String: J], J?) {
        var new: [String: J] = [:]
        var extra: J? = nil
        for k in srcs {
            let prev = prevs[k]
            // local tokens / tools / cost from session logs (only for open details)
            let local: J = details
                ? ["stats": usage_stats.stats(k), "stats_at": F_DM_HM.string(from: Date()), "stats_note": NSNull()]
                : ["stats": prev?["stats"] ?? NSNull(), "stats_at": prev?["stats_at"] ?? NSNull(), "stats_note": prev?["stats_note"] ?? NSNull()]
            var d: J
            if auth_kind(k) == "apikey" {  // no subscription limits to fetch: local stats only
                d = ["apikey": true, "h5": NSNull(), "week": NSNull(), "plan": NSNull(), "limits": [Any](), "notes": [Any](),
                     "resets": [Any](), "analytics": NSNull(), "error": NSNull(), "updated": now_dmhms()]
            } else {
                d = safe(k, prev, force)
                d["apikey"] = false  // signed in: clear a flag left from an API-key setup
            }
            for (f, v) in local { d[f] = v }
            if k == "codex" {
                let err = d.s("error") ?? ""
                if !d.truthy("apikey") && !err.isEmpty && !err.hasPrefix("cached from") {
                    if !details { _ = usage_stats.stats(k) }  // the fallback needs the logs read (cached per file)
                    codex_limits_from_log(&d, err)  // API failed: 5H / Week from the last local request
                }
            }
            new[k] = d
        }
        if details && !extra_codex_files().isEmpty {  // extra Codex sign-ins: own section, only when such files exist
            extra = ["accounts": fetch_codex_extra(), "updated": now_dmhms()]
        }
        return (new, extra)
    }

    func update_ui(_ new: [String: J], _ extra: J?) {
        _busy = false
        dimmed = false
        for (k, v) in new where sources.contains(k) { data[k] = v }
        data["codex_extra"] = extra
        var cache = readJSON(CACHE) ?? [:]
        // everything shown in the details, so a restart can show it at once
        cache["codex_extra"] = extra ?? NSNull()
        for (k, d) in new {
            var entry = (cache[k] as? J) ?? [:]
            entry["apikey"] = d.truthy("apikey")  // always the current kind, even when this fetch failed
            if !d.truthy("error") {  // quota part only when this fetch worked: replaced, not merged with old fields
                entry = entry.filter { ["stats", "stats_at"].contains($0.key) }
                for (f, v) in d where !["stats", "stats_at", "stats_note", "error"].contains(f) { entry[f] = v }
            }
            if d.truthy("stats") && !d.truthy("stats_note") { entry["stats"] = d["stats"]; entry["stats_at"] = d["stats_at"] }
            cache[k] = entry
        }
        try? writeJSON(cache, CACHE)
        onChange?()
    }

    /// Seconds until the next refresh: the setting, or sooner when Claude falls due before that.
    func next_delay() -> Double {
        let every = Double(refresh_every)
        throttle.lock.lock(); let left = (throttle.NEXT_FETCH["claude"] ?? 0) - Date().timeIntervalSince1970; throttle.lock.unlock()
        if every < CLAUDE_EVERY.0 && 0 < left && left < every { return left }
        return every
    }

    func click_refresh() {
        dimmed = true  // dim the numbers until the new ones arrive, so the refresh is visible
        onChange?()
        refresh(force: true)
    }

    // MARK: - the details (Windows: the hover)

    /// Text styles for the segment tags (Windows: tag_configure in show_tip), in macOS fonts and system colours.
    func tag_attrs(_ tag: String, size: CGFloat = 12) -> [NSAttributedString.Key: Any] {
        let body = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)  // SF Pro (digits line up)
        let bold = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        var a: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: NSColor.labelColor]
        let kind = tag.split(separator: ":").first.map(String.init) ?? ""
        switch kind {
        case "title": a[.font] = NSFont.systemFont(ofSize: size + 3, weight: .semibold)
        case "head": a[.font] = bold; a[.foregroundColor] = NSColor.secondaryLabelColor
        case "dim": a[.foregroundColor] = NSColor.secondaryLabelColor
        case "err": a[.foregroundColor] = NSColor.systemRed
        case "cost": a[.font] = bold; a[.foregroundColor] = NSColor.systemGreen
        case "warn": a[.foregroundColor] = NSColor.systemOrange
        case "pct_ok", "pct_mid", "pct_hi": a[.font] = bold  // colour set by DetailsColumn from what is left
        case "switch", "use": a[.font] = bold; a[.foregroundColor] = NSColor.linkColor; a[.init("vqtag")] = tag
        case "yes": a[.font] = bold; a[.foregroundColor] = NSColor.systemGreen; a[.init("vqtag")] = tag
        case "no": a[.font] = bold; a[.foregroundColor] = NSColor.systemRed; a[.init("vqtag")] = tag
        default: break
        }
        return a
    }

    /// The details segments: one column per tool, then the extra Codex accounts.
    func detail_columns() -> [[Seg]] {
        var columns: [[Seg]] = []
        for k in sources {
            let d = data[k]
            var ui = reset_ui; ui.hidden = hidden
            columns.append(popup_segments(k, d, d?["stats"] as? J, ui))
        }
        if sources.isEmpty {
            columns.append([("VibeQuota", "title"), ("\n", ""),
                            ("Neither Codex nor Claude Code is signed in on this machine,", "dim"), ("\n", ""),
                            ("and no API key was found.", "dim"), ("\n\n", ""),
                            ("Sign in to the Codex CLI / app, or to Claude Code (or set an API key),", ""),
                            ("\n", ""), ("then refresh.", "")])
        }
        if let extra = data["codex_extra"], let accts = extra["accounts"] as? [J], !accts.isEmpty {
            columns.append(codex_extra_segments(accts, extra.s("updated")))
        }
        return columns
    }

    /// The details as one view: the columns side by side (horizontal) or one under another (vertical).
    /// compact: tighter lines and padding for the Stats popup (it has its own margins and header).
    func details_view(vertical: Bool = false, size: CGFloat = 12, compact: Bool = false) -> NSView {
        let content = NSView()  // transparent: the container's own background shows through
        var x: CGFloat = 0, maxH: CGFloat = 0, maxW: CGFloat = 0
        var cols: [DetailsColumn] = []
        for segs in detail_columns() {
            let col = compact
                ? DetailsColumn(segs, attrs: { [unowned self] in self.tag_attrs($0, size: size) },
                                lineHeight: ceil(size * 1.25), titleHeight: ceil(size * 1.25) + 5, pad: NSSize(width: 2, height: 2),
                                blankHeight: ceil(size * 0.6))
                : DetailsColumn(segs, attrs: { [unowned self] in self.tag_attrs($0, size: size) })
            col.onTag = { [weak self] tag in
                if tag.hasPrefix("switch:") { self?.switch_account(String(tag.dropFirst(7))) } else { self?.reset_click(tag) }
            }
            cols.append(col)
            maxH = max(maxH, col.frame.height); maxW = max(maxW, col.frame.width)
        }
        if vertical {
            let gap: CGFloat = compact ? 7 : 9
            let total = cols.reduce(0) { $0 + $1.frame.height } + CGFloat(max(cols.count - 1, 0)) * gap
            var y = total
            for (i, col) in cols.enumerated() {
                if i > 0 {
                    y -= gap
                    let b = NSBox(); b.boxType = .separator
                    b.frame = NSRect(x: 0, y: y + floor(gap / 2), width: maxW, height: 1)
                    content.addSubview(b)
                }
                y -= col.frame.height
                col.frame.origin = NSPoint(x: 0, y: y)
                content.addSubview(col)
            }
            content.frame = NSRect(x: 0, y: 0, width: maxW, height: total)
            return content
        }
        for (i, col) in cols.enumerated() {
            if i > 0 {
                let b = NSBox(); b.boxType = .separator
                b.frame = NSRect(x: x, y: 14, width: 1, height: maxH - 28)
                content.addSubview(b); x += 1
            }
            col.frame.origin.x = x
            col.frame.size.height = maxH
            content.addSubview(col)
            x += col.frame.width
        }
        content.frame = NSRect(x: 0, y: 0, width: x, height: maxH)
        return content
    }

    /// [Use] asks inside the details, [Yes] spends the reset in the background, [No] cancels.
    func reset_click(_ tag: String) {
        let parts = tag.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        let kind = parts[0], key = parts.count > 1 ? parts[1] : "", rid = parts.count > 2 ? parts[2] : ""
        if kind == "use" {
            reset_ui.confirm = (key, rid)
            reset_ui.msg[key] = nil
        } else if kind == "no" {
            reset_ui.confirm = nil
        } else if kind == "yes" && reset_ui.busy == nil {
            reset_ui.confirm = nil; reset_ui.busy = key
            DispatchQueue.global().async {
                var result: (String, String)
                do { try use_limit_reset(key, rid); result = ("Reset used. Limits are being refreshed.", "cost") }
                catch { result = ("Reset not used: \(error)", "err") }
                on_main {
                    self.reset_ui.busy = nil
                    self.reset_ui.msg[key] = result
                    if result.1 == "cost" {
                        throttle.lock.lock(); throttle.NEXT_FETCH["claude"] = nil; throttle.lock.unlock()  // must not hide the new numbers
                        self.click_refresh()
                    }
                    self.onChange?()
                }
            }
        }
        onChange?()
    }

    func switch_account(_ name: String) {
        let acct = ((data["codex_extra"]?["accounts"] as? [J]) ?? []).first { $0.s("file") == name } ?? [:]
        onHideDetails?()
        let email = acct.s("email") ?? name
        let expired = acct.truthy("expired")
            ? "\n\nThis account's token has expired: Codex may ask you to sign in again after switching." : ""
        let a = NSAlert()
        a.messageText = "Switch Codex to \(email)?"
        a.informativeText = "Close Codex (CLI / app / VS Code) first: a running Codex can write its old token back to auth.json. Reopen it after switching." + expired
        a.addButton(withTitle: "Switch"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        do {
            let saved = try switch_codex_account(name)
            notify("Codex now uses \(email). Previous account saved as \(saved).")
        } catch {
            let e = NSAlert(); e.messageText = "Switch failed, nothing changed"; e.informativeText = errname(error); e.runModal()
            return
        }
        data["codex"] = nil
        click_refresh()
    }
}
