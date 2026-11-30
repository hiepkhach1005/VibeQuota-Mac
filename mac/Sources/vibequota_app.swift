// Port of `class App` in windows/vibequota.py for macOS. Same data and refresh logic (refresh, update_ui,
// sync_sources, check_update, switch_account …). Mac look: the details are a native menu opened by a click,
// in the style of VibeToken (system fonts, progress bars, tables in submenus); no spending limits.
// Change shared behaviour on both sides (docs/SPEC.md).
import AppKit
import UserNotifications

// MARK: - the widget in the menu bar (Python: the tk labels in build_rows)

final class WidgetView: NSView {
    struct Row { var icon: NSImage?; var cells: [(String, NSColor)]; var single: Bool }
    var rows: [Row] = []
    var font = NSFont.systemFont(ofSize: 10)
    var empty: String?

    weak var app: App?
    // Mac: a click opens the details (Windows: hover shows them); right-click / Control-click: the menu
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { app?.popup_menu(self) } else { app?.toggle_tip() }
    }
    override func rightMouseDown(with event: NSEvent) { app?.popup_menu(self) }

    // Mac layout in the style of the Stats app: everything on one line, each tool is
    // [icon] then blocks with a small tag on top ("5H", "W") and the % below.
    static let tagFont = NSFont.systemFont(ofSize: 7, weight: .light)
    static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let iconSize: CGFloat = 14
    static let gap: CGFloat = 5       // between blocks of one tool
    static let toolGap: CGFloat = 9   // between tools

    func w(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }

    /// Blocks of one row: (tag, value, colour of value, tag colour). A single row ("API key") is one block without tag.
    func blocks(_ r: Row) -> [(String, String, NSColor, NSColor)] {
        if r.single { return [("", r.cells[0].0, r.cells[0].1, r.cells[0].1)] }
        var out: [(String, String, NSColor, NSColor)] = []
        var i = 0
        while i + 1 < r.cells.count {
            out.append((r.cells[i].0, r.cells[i + 1].0, r.cells[i + 1].1, r.cells[i].1))
            i += 2
        }
        return out
    }

    func blockWidth(_ tag: String, _ value: String, single: Bool) -> CGFloat {
        let v = single ? w(value, Self.valueFont) : max(w(value, Self.valueFont), w("100%", Self.valueFont))
        return max(w(tag, Self.tagFont), v)
    }

    /// Returns the total width (second value kept for the old call sites).
    func layout() -> (CGFloat, [CGFloat]) {
        if let empty { return (w(empty, font) + 10, []) }
        var x: CGFloat = 4
        for (i, r) in rows.enumerated() {
            if i > 0 { x += Self.toolGap }
            x += Self.iconSize + Self.gap
            for (j, b) in blocks(r).enumerated() {
                if j > 0 { x += Self.gap }
                x += blockWidth(b.0, b.1, single: r.single)
            }
        }
        return (x + 4, [])
    }

    override func draw(_ dirty: NSRect) {
        if let empty {
            let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: DIM]
            let h = (empty as NSString).size(withAttributes: a).height
            (empty as NSString).draw(at: NSPoint(x: 5, y: (bounds.height - h) / 2), withAttributes: a)
            return
        }
        // same vertical metrics as Stats' Mini widget (22 pt box: tag baseline 12, value baseline 1)
        let base = floor((bounds.height - 22) / 2)
        var x: CGFloat = 4
        for (i, r) in rows.enumerated() {
            if i > 0 { x += Self.toolGap }
            r.icon?.draw(in: NSRect(x: x, y: (bounds.height - Self.iconSize) / 2, width: Self.iconSize, height: Self.iconSize),
                         from: .zero, operation: .sourceOver, fraction: 1)
            x += Self.iconSize + Self.gap
            for (j, b) in blocks(r).enumerated() {
                if j > 0 { x += Self.gap }
                let bw = blockWidth(b.0, b.1, single: r.single)
                if r.single {
                    let a: [NSAttributedString.Key: Any] = [.font: Self.valueFont, .foregroundColor: b.2]
                    NSAttributedString(string: b.1, attributes: a).draw(with: NSRect(x: x, y: base + 7, width: bw, height: 13))
                } else {
                    NSAttributedString(string: b.0, attributes: [.font: Self.tagFont, .foregroundColor: b.3])
                        .draw(with: NSRect(x: x, y: base + 13, width: bw, height: 7))
                    NSAttributedString(string: b.1, attributes: [.font: Self.valueFont, .foregroundColor: b.2])
                        .draw(with: NSRect(x: x, y: base + 2, width: bw, height: 13))
                }
                x += bw
            }
        }
    }
}

// MARK: - the details (Windows: the hover, one tk.Text per column)

/// Mac colour for a percentage, by what is LEFT: ≥50 green, 30–50 yellow, 10–30 orange, <10 red.
func rem_color(_ remaining: Double?) -> NSColor {
    guard let r = remaining else { return .secondaryLabelColor }
    return r >= 50 ? .systemGreen : r >= 30 ? .systemYellow : r >= 10 ? .systemOrange : .systemRed
}

/// Draws one details column from popup_segments in the macOS system font (SF Pro). The Windows layout is a grid of
/// fixed character columns; here each piece of text is placed at the same column: numbers (and right-aligned
/// headers) end at their column, text starts at its column, so the layout is the same with a proportional font.
final class DetailsColumn: NSView {
    struct Item { var rect: NSRect; var text: String; var attrs: [NSAttributedString.Key: Any]; var tag: String }
    var items: [Item] = []
    var onTag: ((String) -> Void)?
    override var isFlipped: Bool { true }
    static let RIGHT_HEADS: Set<String> = ["Used", "Left", "Today", "7 days", "30 days", "Year", "All time"]
    static let PAD = NSSize(width: 18, height: 14)

    static func numeric(_ s: String) -> Bool {
        s == "–" || s == "-" || s.range(of: #"^[\$+−-]?[0-9][0-9,.]*[%KMB]?$"#, options: .regularExpression) != nil
    }

    init(_ segs: [Seg], attrs: (String) -> [NSAttributedString.Key: Any]) {
        super.init(frame: .zero)
        // split into lines
        var lines: [[Seg]] = [[]]
        for (t, tag) in segs {
            let parts = t.components(separatedBy: "\n")
            for (i, p) in parts.enumerated() {
                if i > 0 { lines.append([]) }
                if !p.isEmpty { lines[lines.count - 1].append((p, tag)) }
            }
        }
        if lines.last?.isEmpty == true { lines.removeLast() }
        let cw = ("0" as NSString).size(withAttributes: attrs("")).width  // one character column
        let lh: CGFloat = 18
        func width(_ t: String, _ a: [NSAttributedString.Key: Any]) -> CGFloat { (t as NSString).size(withAttributes: a).width }

        // pass 1: place every line on the grid; remember plain text lines that may need wrapping
        typealias Placed = (items: [Item], wrap: Bool, h: CGFloat)
        var placed: [Placed] = []
        for line in lines {
            var out: [Item] = []
            if line.contains(where: { $0.1 == "title" }) {  // title line: flows (bigger font)
                var x: CGFloat = 0
                for (t, tag) in line {
                    let a = attrs(tag); let w = width(t, a)
                    out.append(Item(rect: NSRect(x: x, y: 0, width: w, height: lh), text: t, attrs: a, tag: tag)); x += w
                }
                placed.append((out, false, 24)); continue
            }
            if line.count == 1 && line[0].1 != "head" && line[0].1 != "" || (line.count == 1 && line[0].0.hasPrefix("Cost leaves")) {
                // a text line (notes, errors, Top tools): flows and wraps, it is not part of a table
                let (t, tag) = line[0]
                let a = attrs(tag)
                let lead = t.prefix { $0 == " " }.count
                let text = String(t.dropFirst(lead)).replacingOccurrences(of: "  ", with: "    ")  // wider gaps in SF Pro
                out.append(Item(rect: NSRect(x: CGFloat(lead) * cw, y: 0, width: width(text, a), height: lh), text: text, attrs: a, tag: tag))
                placed.append((out, true, lh)); continue
            }
            var col = 0
            var pctIndex = 0
            for (t, tag) in line {
                var a = attrs(tag)
                if tag.hasPrefix("pct_") {  // first % on a row is Used, the second Left: colour by what is left
                    let v = Double(t.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")) ?? 0
                    a[.foregroundColor] = rem_color(pctIndex == 0 ? 100 - v : v)
                    if pctIndex == 0, line.filter({ $0.1.hasPrefix("pct_") }).count == 2 {
                        let left = line.filter { $0.1.hasPrefix("pct_") }[1].0
                        a[.foregroundColor] = rem_color(Double(left.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")))
                    }
                    pctIndex += 1
                }
                // groups separated by two or more spaces keep their start / end column
                let chars = Array(t)
                var i = 0
                while i < chars.count {
                    if chars[i] == " " { i += 1; continue }
                    var j = i
                    while j < chars.count && !(chars[j] == " " && (j + 1 >= chars.count || chars[j + 1] == " ")) { j += 1 }
                    let g = String(chars[i..<j])
                    let toks = g.split(separator: " ").map(String.init)
                    if toks.count > 1 && toks.allSatisfy(DetailsColumn.numeric) {  // numbers 1 space apart: each on its own
                        var k = i
                        for tok in toks {
                            let end = col + k + tok.count
                            let w = width(tok, a)
                            out.append(Item(rect: NSRect(x: CGFloat(end) * cw - w, y: 0, width: w, height: lh), text: tok, attrs: a, tag: tag))
                            k += tok.count + 1
                        }
                    } else {
                        let w = width(g, a)
                        let right = DetailsColumn.numeric(g) || DetailsColumn.RIGHT_HEADS.contains(g)
                        let x = right ? CGFloat(col + j) * cw - w : CGFloat(col + i) * cw
                        out.append(Item(rect: NSRect(x: x, y: 0, width: w, height: lh), text: g, attrs: a, tag: tag))
                    }
                    i = j
                }
                col += chars.count
            }
            placed.append((out, false, lh))
        }
        // column width: the widest table line (lines of several pieces)
        var maxW: CGFloat = 300
        for p in placed where !p.wrap { maxW = max(maxW, p.items.map { $0.rect.maxX }.max() ?? 0) }
        // pass 2: wrap long single-text lines (Top tools, errors) to that width; stack lines
        var y = DetailsColumn.PAD.height
        for p in placed {
            if p.wrap, let it = p.items.first, it.rect.maxX > maxW {
                let sep = it.text.contains("    ") ? "    " : " "
                var cur = ""
                var rows: [String] = []
                for w in it.text.components(separatedBy: sep) {
                    let cand = cur.isEmpty ? w : cur + sep + w
                    if !cur.isEmpty && it.rect.minX + width(cand, it.attrs) > maxW { rows.append(cur); cur = w } else { cur = cand }
                }
                if !cur.isEmpty { rows.append(cur) }
                for r in rows {
                    var n = it; n.text = r
                    n.rect = NSRect(x: it.rect.minX + DetailsColumn.PAD.width, y: y, width: width(r, it.attrs), height: lh)
                    items.append(n); y += lh
                }
                continue
            }
            for var it in p.items { it.rect.origin.x += DetailsColumn.PAD.width; it.rect.origin.y = y + (p.h - lh); items.append(it) }
            y += p.h
        }
        frame = NSRect(x: 0, y: 0, width: ceil(maxW + DetailsColumn.PAD.width * 2), height: ceil(y + DetailsColumn.PAD.height))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ r: NSRect) {
        for it in items { (it.text as NSString).draw(at: it.rect.origin, withAttributes: it.attrs) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let it = items.first(where: { $0.attrs[.init("vqtag")] != nil && $0.rect.insetBy(dx: -3, dy: -2).contains(p) }) { onTag?(it.tag) }
    }
    override func resetCursorRects() {
        for it in items where it.attrs[.init("vqtag")] != nil { addCursorRect(it.rect, cursor: .pointingHand) }
    }
}

// MARK: - App

/// Mac: Claude first, then Codex, in the widget and the details (Windows keeps SOURCE_KEYS order).
let MAC_ORDER = ["claude", "codex"]

final class App: NSObject {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let view = WidgetView()
    var sources: [String] = []
    var data: [String: J] = [:]
    var cfg: J = DEFAULT_FONT
    var hidden: [String] = []
    var _busy = false
    var _timer: Timer?
    var dimmed = false
    let menu = NSMenu()
    var reset_ui = HoverUI()
    var tip: NSPopover?
    var settings_dlg: NSWindow?

    override init() {
        super.init()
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
        set_autostart(cfg.b("autostart") ?? true)
        hidden = (cfg["hover_hidden"] as? [Any] ?? []).compactMap { $0 as? String }
        view.app = self
        item.button?.addSubview(view)
        build_menu()
        build_rows()
        if sources.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.notify("No Codex or Claude Code sign-in (or API key) found. Sign in, then open VibeQuota to refresh.")
            }
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(themeChanged),
            name: .init("AppleInterfaceThemeChangedNotification"), object: nil)
        schedule_update_check(30_000)
        show_numbers()  // cached numbers right away, so a restart never shows --%
        refresh()
    }

    @objc func themeChanged() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.show_numbers() } }

    func icon(_ key: String) -> NSImage? {
        asset(key == "codex" ? "icon_codex_\(LIGHT ? "light" : "dark").png" : "icon_claude.png")
    }

    /// Mac: the system font at a size that fits two rows in the menu bar; not configurable.
    func widget_font() -> NSFont { NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold) }

    /// One row (icon, 5H, W) per tool in self.sources; rebuilt when a sign-in / API key appears or goes.
    func build_rows() {
        view.font = widget_font()
        view.empty = sources.isEmpty ? "No Codex / Claude sign-in" : nil
        view.rows = sources.map { WidgetView.Row(icon: icon($0), cells: [("5H", DIM), ("--%", DIM), ("W", DIM), ("--%", DIM)], single: false) }
        fit()
    }

    func fit() {
        let (w, _) = view.layout()
        item.length = ceil(w)
        view.frame = NSRect(x: 0, y: 0, width: ceil(w), height: NSStatusBar.system.thickness)
        view.needsDisplay = true
    }

    /// Re-check which tools are signed in / have a key (cheap file reads). Changed: rebuild the rows.
    @discardableResult
    func sync_sources() -> Bool {
        let now = MAC_ORDER.filter { auth_kind($0) != nil }
        if now == sources { return false }
        for k in Set(sources).subtracting(now) { data[k] = nil }
        sources = now
        build_rows()
        show_numbers()
        return true
    }

    // ---- self-update from GitHub releases -------------------------------------------------------
    func schedule_update_check(_ delay_ms: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay_ms)) { [weak self] in self?.check_update(manual: false) }
    }

    @objc func check_update_manual() { check_update(manual: true) }

    /// Look for a newer release; install it when auto update is on (or the user asked).
    func check_update(manual: Bool) {
        if EMBEDDED_IN_STATS {  // the Stats-based app is built from source; it must not swap itself for VibeQuota-mac.zip
            if manual { notify("Updates for this build come from the VibeQuota repo (mac-stats).") }
            return
        }
        if !manual {
            schedule_update_check(UPDATE_EVERY_MS)
            if cfg.b("autoupdate") == false { return }
        }
        DispatchQueue.global().async {
            let tag: String, url: String?
            do { (tag, url) = try latest_release() } catch {  // offline, rate limited, no release yet
                if manual { self.notify("Could not check for updates: \(type(of: error))") }
                return
            }
            if !is_newer(tag, VERSION) {
                if manual { self.notify("VibeQuota v\(VERSION) is the latest version.") }
                return
            }
            guard Bundle.main.bundlePath.hasSuffix(".app"), let url else {
                self.notify("VibeQuota \(tag) is available on GitHub.")
                return
            }
            self.notify("Updating to VibeQuota \(tag)…")
            do { try install_update(url) } catch {
                self.notify("Update to \(tag) failed: \(errname(error))")
                return
            }
            on_main { self.restart_after_update() }
        }
    }

    func restart_after_update() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", Bundle.main.bundlePath, "--args", "--after-update"]
        try? p.run()
        quit()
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

    @objc func quit() { exit(0) }

    @objc func menu_refresh() { click_refresh() }

    /// force (user asked): also fetch what is not due yet; a 429 cool-down still applies.
    func refresh(force: Bool = false) {
        if _busy { return }  // a refresh is running: let that one finish
        _busy = true
        sync_sources()  // signed in / out, or a key added, since the last refresh: show or hide that row
        let srcs = sources, prevs = data
        DispatchQueue.global(qos: .utility).async {
            var new: [String: J] = [:]
            var extra: J? = nil
            for k in srcs {
                let prev = prevs[k]
                // local tokens / tools / cost from session logs
                let local: J = ["stats": usage_stats.stats(k), "stats_at": F_DM_HM.string(from: Date()), "stats_note": NSNull()]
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
                        codex_limits_from_log(&d, err)  // API failed: 5H / Week from the last local request
                    }
                }
                new[k] = d
            }
            if !extra_codex_files().isEmpty {  // extra Codex sign-ins: own section, only when such files exist
                extra = ["accounts": fetch_codex_extra(), "updated": now_dmhms()]
            }
            on_main { self.update_ui(new, extra) }
        }
    }

    func click_refresh() {
        dimmed = true  // dim the numbers until the new ones arrive, so the refresh is visible
        show_numbers()
        refresh(force: true)
    }

    func show_numbers() {
        view.font = widget_font()
        for (i, key) in sources.enumerated() where i < view.rows.count {
            let d = data[key] ?? [:]
            var r = view.rows[i]
            r.icon = icon(key)
            if d.truthy("apikey") {  // one label across the row instead of 5H / W
                r.single = true
                r.cells = [("API key", DIM)]
            } else {
                r.single = false
                let remaining = cfg.b("remaining") ?? false
                func txt(_ v: Double?) -> String { v == nil ? "--%" : f0(remaining ? 100 - v! : v!) + "%" }
                let h5 = d.n("h5"), wk = d.n("week")
                // Mac: tags in white, each % coloured by what is left
                r.cells = [("5H", FG), (txt(h5), rem_color(h5.map { 100 - $0 })), ("W", FG), (txt(wk), rem_color(wk.map { 100 - $0 }))]
            }
            if dimmed { r.cells = r.cells.map { ($0.0, DIM) } }
            view.rows[i] = r
        }
        fit()
    }

    func update_ui(_ new: [String: J], _ extra: J?) {
        _busy = false
        dimmed = false
        for (k, v) in new where sources.contains(k) { data[k] = v }
        data["codex_extra"] = extra
        show_numbers()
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
        _timer?.invalidate()
        let every = Double((cfg["refresh"] as? NSNumber)?.intValue ?? 60)
        var delay = every
        throttle.lock.lock(); let left = (throttle.NEXT_FETCH["claude"] ?? 0) - Date().timeIntervalSince1970; throttle.lock.unlock()
        if every < CLAUDE_EVERY.0 && 0 < left && left < every { delay = left }  // Claude falls due before the next tick
        _timer = Timer.scheduledTimer(withTimeInterval: delay + 0.05, repeats: false) { [weak self] _ in self?.refresh() }
        rerender_tip()  // new numbers while the details are open
    }

    // MARK: - right-click menu (Windows: the widget / tray menu, without the spending limits)

    func build_menu() {
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.addItem(action("Refresh", #selector(menu_refresh), key: "r"))
        menu.addItem(.separator())
        menu.addItem(action("Settings…", #selector(open_settings), key: ","))
        menu.addItem(.separator())
        let v = NSMenuItem(title: "VibeQuota v\(VERSION)", action: nil, keyEquivalent: ""); v.isEnabled = false
        menu.addItem(v)
        menu.addItem(action("Check for Updates", #selector(check_update_manual)))
        menu.addItem(.separator())
        menu.addItem(action("Quit VibeQuota", #selector(quit), key: "q"))
    }

    func popup_menu(_ v: NSView) {
        hide_tip()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.height + 4), in: v)
    }

    // MARK: - the details: same layout as the Windows hover, opened by a click, macOS fonts and colours

    func toggle_tip() {
        if let t = tip, t.isShown { hide_tip(); return }
        show_tip()  // Mac: a click only opens the details (no refresh; use the menu or wait for the timer)
    }

    /// Text styles for the segment tags (Windows: tag_configure in show_tip), in macOS fonts and system colours.
    func tag_attrs(_ tag: String) -> [NSAttributedString.Key: Any] {
        let body = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)  // SF Pro (digits line up)
        let bold = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        var a: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: NSColor.labelColor]
        let kind = tag.split(separator: ":").first.map(String.init) ?? ""
        switch kind {
        case "title": a[.font] = NSFont.systemFont(ofSize: 15, weight: .semibold)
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

    func tip_view() -> NSView {
        var columns: [[Seg]] = []
        for k in sources {  // all tools side by side in one popup
            let d = data[k]
            var ui = reset_ui; ui.hidden = hidden
            columns.append(popup_segments(k, d, d?["stats"] as? J, ui))
        }
        if sources.isEmpty {
            columns.append([("VibeQuota", "title"), ("\n", ""),
                            ("Neither Codex nor Claude Code is signed in on this machine,", "dim"), ("\n", ""),
                            ("and no API key was found.", "dim"), ("\n\n", ""),
                            ("Sign in to the Codex CLI / app, or to Claude Code (or set an API key),", ""),
                            ("\n", ""), ("then click here to refresh.", "")])
        }
        if let extra = data["codex_extra"], let accts = extra["accounts"] as? [J], !accts.isEmpty {
            columns.append(codex_extra_segments(accts, extra.s("updated")))
        }
        let content = NSView()  // transparent: the popover's own glass material shows through
        var x: CGFloat = 0, maxH: CGFloat = 0
        var views: [NSView] = []
        for (i, segs) in columns.enumerated() {
            if i > 0 {
                let b = NSBox(); b.boxType = .separator
                b.frame = NSRect(x: x, y: 14, width: 1, height: 0)
                views.append(b); x += 1
            }
            let col = DetailsColumn(segs, attrs: { [unowned self] in self.tag_attrs($0) })
            col.frame.origin.x = x
            col.onTag = { [weak self] tag in
                if tag.hasPrefix("switch:") { self?.switch_account(String(tag.dropFirst(7))) } else { self?.reset_click(tag) }
            }
            views.append(col)
            x += col.frame.width
            maxH = max(maxH, col.frame.height)
        }
        for v in views {
            if v is NSBox { v.frame.size.height = maxH - 28 } else { v.frame.size.height = maxH }
            content.addSubview(v)
        }
        content.frame = NSRect(x: 0, y: 0, width: x, height: maxH)
        return content
    }

    func show_tip() {
        guard let button = item.button else { return }
        let content = tip_view()
        let p = tip ?? {
            // we close it ourselves (watch_clicks): an accessory app's transient popover misses clicks in other apps
            let p = NSPopover(); p.behavior = .applicationDefined; p.animates = false
            p.contentViewController = NSViewController()
            return p
        }()
        p.contentViewController!.view = content
        p.contentSize = content.frame.size
        if !p.isShown {
            p.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            watch_clicks()
        }
        tip = p
    }

    var monitors: [Any] = []

    /// Close the details on a click anywhere else (other apps, desktop, menu bar) or on Esc.
    func watch_clicks() {
        guard monitors.isEmpty else { return }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
                                                     handler: { [weak self] _ in
            // the menu bar may deliver our own widget's click as a global one: the widget toggles it itself
            guard let self, let b = self.item.button, let w = b.window else { return }
            if !w.convertToScreen(b.convert(b.bounds, to: nil)).contains(NSEvent.mouseLocation) { self.hide_tip() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown], handler: { [weak self] e in
            guard let self, let t = self.tip else { return e }
            if e.type == .keyDown { if e.keyCode == 53 { self.hide_tip(); return nil }; return e }  // Esc
            let inside = e.window === t.contentViewController?.view.window
            let onWidget = e.window === self.item.button?.window  // the widget toggles it itself
            if !inside && !onWidget { self.hide_tip() }
            return e
        }) { monitors.append(l) }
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
                    self.rerender_tip()
                }
            }
        }
        rerender_tip()
    }

    /// Redraw open details in place.
    func rerender_tip() { if let t = tip, t.isShown { show_tip() } }

    func hide_tip() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        tip?.close()
        tip = nil
    }

    /// Make ~/.codex/<name> the active Codex sign-in (the current one is kept as auth_<user>.json).
    func switch_account(_ name: String) {
        let acct = ((data["codex_extra"]?["accounts"] as? [J]) ?? []).first { $0.s("file") == name } ?? [:]
        hide_tip()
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

    // ---- helpers ----
    func action(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }
    // MARK: - Settings (Windows: open_settings; no font or spending-limit options on the Mac)

    func check(_ t: String, _ on: Bool) -> NSButton { let b = NSButton(checkboxWithTitle: t, target: nil, action: nil); b.state = on ? .on : .off; return b }
    func label(_ t: String, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: t); if bold { l.font = .boldSystemFont(ofSize: NSFont.systemFontSize) }; return l
    }
    func vstack(_ v: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let s = NSStackView(views: v); s.orientation = .vertical; s.alignment = .leading; s.spacing = spacing; return s
    }
    func hstack(_ v: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let s = NSStackView(views: v); s.orientation = .horizontal; s.spacing = spacing; s.alignment = .top; return s
    }
    func popup(_ items: [String], _ sel: String) -> NSPopUpButton {
        let p = NSPopUpButton(frame: .zero, pullsDown: false); p.addItems(withTitles: items); p.selectItem(withTitle: sel); return p
    }
    func button(_ t: String, _ f: @escaping () -> Void) -> NSButton {
        let b = BlockButton(title: t, target: nil, action: nil); b.block = f; b.target = b; b.action = #selector(BlockButton.fire); return b
    }

    @objc func open_settings() {
        if let d = settings_dlg, d.isVisible { NSApp.activate(ignoringOtherApps: true); d.makeKeyAndOrderFront(nil); return }
        let dlg = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        dlg.title = "VibeQuota Settings"
        dlg.isReleasedWhenClosed = false
        settings_dlg = dlg
        let showp = popup(["Used %", "Remaining %"], cfg.b("remaining") == true ? "Remaining %" : "Used %")
        let every = (cfg["refresh"] as? NSNumber)?.intValue ?? 60
        let ref = popup(REFRESH_CHOICES.map { $0.1 }, REFRESH_CHOICES.first { $0.0 == every }?.1 ?? "1 min")
        let auto = check("Open at login", cfg.b("autostart") ?? true)
        let upd = check("Update automatically", cfg.b("autoupdate") ?? true)
        let grid = NSGridView(views: [[label("Menu bar shows:"), showp], [label("Refresh every:"), ref]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        var shown: [String: NSButton] = [:]
        var det: [NSView] = []
        for (key, text) in [("local", "This machine (local logs)"), ("server", "Account (server)"),
                            ("models", "Top models"), ("tools", "Top tools")] {
            let b = check(text, !hidden.contains(key)); shown[key] = b; det.append(b)
        }
        var cols: [NSView] = []
        for (table, title, labels) in [("local", "This machine rows", HOVER_ROWS), ("server", "Account (server) rows", HOVER_SERVER_ROWS)] {
            var col: [NSView] = [label(title)]
            for l in labels { let k = "\(table):\(l)"; let b = check(l, !hidden.contains(k)); b.controlSize = .small; b.font = .systemFont(ofSize: 11); shown[k] = b; col.append(b) }
            cols.append(vstack(col, spacing: 2))
        }
        let ok = button("OK") { [weak self, weak dlg] in
            guard let self else { return }
            let old = (self.cfg["refresh"] as? NSNumber)?.intValue ?? 60
            self.cfg["remaining"] = showp.titleOfSelectedItem == "Remaining %"
            let new_every = REFRESH_CHOICES.first { $0.1 == ref.titleOfSelectedItem }?.0 ?? 60
            self.cfg["refresh"] = new_every
            if (auto.state == .on) != (self.cfg.b("autostart") ?? true) { set_autostart(auto.state == .on) }
            self.cfg["autostart"] = auto.state == .on
            self.cfg["autoupdate"] = upd.state == .on
            self.hidden = shown.filter { $0.value.state == .off }.map { $0.key }.sorted()
            self.save_settings()
            self.show_numbers()
            if new_every != old { self.refresh() }
            dlg?.close()
        }
        ok.keyEquivalent = "\r"
        let cancel = button("Cancel") { [weak dlg] in dlg?.close() }
        cancel.keyEquivalent = "\u{1b}"
        let sep = NSBox(); sep.boxType = .separator
        let root = vstack([grid, auto, upd, sep, label("Details show", bold: true), vstack(det, spacing: 4),
                           hstack(cols, spacing: 28), hstack([cancel, ok])], spacing: 10)
        sep.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        root.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        dlg.contentView = root
        dlg.setContentSize(root.fittingSize)
        dlg.center()
        NSApp.activate(ignoringOtherApps: true)
        dlg.makeKeyAndOrderFront(nil)
    }
}

final class BlockButton: NSButton {
    var block: (() -> Void)?
    @objc func fire() { block?() }
}
