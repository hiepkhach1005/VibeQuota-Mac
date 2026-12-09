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

    override var isFlipped: Bool { true }
    weak var app: App?
    // Mac: a click opens the details (Windows: hover shows them); right-click / Control-click: the menu
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { app?.popup_menu(self) } else { app?.toggle_tip() }
    }
    override func rightMouseDown(with event: NSEvent) { app?.popup_menu(self) }

    func w(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }

    /// Column layout: icon | 5H | number (fits "100%") | W | number. Returns the total width.
    func layout() -> (CGFloat, [CGFloat]) {
        let iconW: CGFloat = rows.count > 1 ? 12 : 16
        let x1 = 4 + iconW + 4
        let c1 = rows.filter { !$0.single }.map { w($0.cells[0].0) }.max() ?? w("5H")
        let x2 = x1 + c1 + 3
        let x3 = x2 + w("100%") + 5
        let x4 = x3 + w("W") + 3
        var total = x4 + w("100%") + 4
        for r in rows where r.single { total = max(total, x1 + w(r.cells[0].0) + 4) }
        if let empty { total = w(empty) + 10 }
        return (total, [x1, x2, x3, x4])
    }

    override func draw(_ dirty: NSRect) {
        let (_, xs) = layout()
        if let empty {
            let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: DIM]
            let h = (empty as NSString).size(withAttributes: a).height
            (empty as NSString).draw(at: NSPoint(x: 5, y: (bounds.height - h) / 2), withAttributes: a)
            return
        }
        let rowH = bounds.height / CGFloat(max(rows.count, 1))
        let iconW: CGFloat = rows.count > 1 ? 12 : 16
        for (i, r) in rows.enumerated() {
            let y0 = CGFloat(i) * rowH
            r.icon?.draw(in: NSRect(x: 4, y: y0 + (rowH - iconW) / 2, width: iconW, height: iconW),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            for (j, (text, c)) in r.cells.enumerated() {
                let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: c]
                let h = (text as NSString).size(withAttributes: a).height
                (text as NSString).draw(at: NSPoint(x: xs[j], y: y0 + (rowH - h) / 2), withAttributes: a)
            }
        }
    }
}

// MARK: - the details (Windows: the hover, one tk.Text per column)

/// Mac colour for a percentage, by what is LEFT: ≥30 label colour, 10–30 orange, <10 red.
func rem_color(_ remaining: Double?) -> NSColor {
    guard let r = remaining else { return .secondaryLabelColor }
    // macOS style (like the battery): plain text while there is room, orange when low, red when nearly out
    return r >= 30 ? .labelColor : r >= 10 ? .systemOrange : .systemRed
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

    /// lineHeight / titleHeight / pad: the standalone popover keeps 18 / 24 / PAD; the Stats popup passes
    /// a compact grid (about 1.25 × the font size per line, as AppKit lays out SF Pro).
    init(_ segs: [Seg], attrs: (String) -> [NSAttributedString.Key: Any],
         lineHeight: CGFloat = 18, titleHeight: CGFloat = 24, pad: NSSize = DetailsColumn.PAD, blankHeight: CGFloat? = nil) {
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
        let lh: CGFloat = lineHeight
        func width(_ t: String, _ a: [NSAttributedString.Key: Any]) -> CGFloat { (t as NSString).size(withAttributes: a).width }

        // pass 1: place every line on the grid; remember plain text lines that may need wrapping
        typealias Placed = (items: [Item], wrap: Bool, h: CGFloat)
        var placed: [Placed] = []
        for line in lines {
            var out: [Item] = []
            if line.isEmpty { placed.append((out, false, blankHeight ?? lh)); continue }  // spacer between blocks
            if line.contains(where: { $0.1 == "title" }) {  // title line: flows (bigger font)
                var x: CGFloat = 0
                for (t, tag) in line {
                    let a = attrs(tag); let w = width(t, a)
                    out.append(Item(rect: NSRect(x: x, y: 0, width: w, height: lh), text: t, attrs: a, tag: tag)); x += w
                }
                placed.append((out, false, titleHeight)); continue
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
        var y = pad.height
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
                    n.rect = NSRect(x: it.rect.minX + pad.width, y: y, width: width(r, it.attrs), height: lh)
                    items.append(n); y += lh
                }
                continue
            }
            for var it in p.items { it.rect.origin.x += pad.width; it.rect.origin.y = y + (p.h - lh); items.append(it) }
            y += p.h
        }
        frame = NSRect(x: 0, y: 0, width: ceil(maxW + pad.width * 2), height: ceil(y + pad.height))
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

/// The standalone menu-bar app: a status item with the two-row widget, a popover for the details,
/// the right-click menu and the Settings window. Data and actions live in QuotaCore.
final class App: NSObject {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let view = WidgetView()
    let core = QuotaCore()
    var _timer: Timer?
    let menu = NSMenu()
    var tip: NSPopover?
    var settings_dlg: NSWindow?

    override init() {
        super.init()
        set_autostart(core.cfg.b("autostart") ?? true)
        view.app = self
        item.button?.addSubview(view)
        core.onChange = { [weak self] in self?.changed() }
        core.onHideDetails = { [weak self] in self?.hide_tip() }
        build_menu()
        build_rows()
        if core.sources.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.core.notify("No Codex or Claude Code sign-in (or API key) found. Sign in, then open VibeQuota to refresh.")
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

    /// Same font as the two-row widgets of the Stats app.
    func widget_font() -> NSFont { NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular) }

    /// One row (icon, 5H, W) per tool; rebuilt when a sign-in / API key appears or goes.
    func build_rows() {
        view.font = widget_font()
        view.empty = core.sources.isEmpty ? "No Codex / Claude sign-in" : nil
        view.rows = core.sources.map { WidgetView.Row(icon: core.icon($0), cells: [("5H", DIM), ("--%", DIM), ("W", DIM), ("--%", DIM)], single: false) }
        fit()
    }

    func fit() {
        let (w, _) = view.layout()
        item.length = ceil(w)
        view.frame = NSRect(x: 0, y: 0, width: ceil(w), height: NSStatusBar.system.thickness)
        view.needsDisplay = true
    }

    func changed() {
        if view.rows.count != core.sources.count { build_rows() }
        show_numbers()
        rerender_tip()  // new numbers while the details are open
    }

    func show_numbers() {
        view.font = widget_font()
        view.rows = core.rows().map { r in
            var cells: [(String, NSColor)] = r.single.map { [($0, DIM)] } ?? r.cells
            if r.dimmed { cells = cells.map { ($0.0, DIM) } }
            return WidgetView.Row(icon: r.icon, cells: cells, single: r.single != nil)
        }
        fit()
    }

    func refresh(force: Bool = false) {
        core.refresh(force: force) { [weak self] in
            guard let self else { return }
            self._timer?.invalidate()
            self._timer = Timer.scheduledTimer(withTimeInterval: self.core.next_delay() + 0.05, repeats: false) { [weak self] _ in self?.refresh() }
        }
    }

    // ---- self-update from GitHub releases -------------------------------------------------------
    func schedule_update_check(_ delay_ms: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay_ms)) { [weak self] in self?.check_update(manual: false) }
    }

    @objc func check_update_manual() { check_update(manual: true) }

    /// Look for a newer release; install it when auto update is on (or the user asked).
    func check_update(manual: Bool) {
        if EMBEDDED_IN_STATS { return }  // the Stats-based app is built from source; it never swaps itself
        if !manual {
            schedule_update_check(UPDATE_EVERY_MS)
            if core.cfg.b("autoupdate") == false { return }
        }
        DispatchQueue.global().async {
            let tag: String, url: String?
            do { (tag, url) = try latest_release() } catch {  // offline, rate limited, no release yet
                if manual { self.core.notify("Could not check for updates: \(type(of: error))") }
                return
            }
            if !is_newer(tag, VERSION) {
                if manual { self.core.notify("VibeQuota v\(VERSION) is the latest version.") }
                return
            }
            guard Bundle.main.bundlePath.hasSuffix(".app"), let url else {
                self.core.notify("VibeQuota \(tag) is available on GitHub.")
                return
            }
            self.core.notify("Updating to VibeQuota \(tag)…")
            do { try install_update(url) } catch {
                self.core.notify("Update to \(tag) failed: \(errname(error))")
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

    @objc func quit() { exit(0) }

    @objc func menu_refresh() { core.click_refresh() }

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

    func show_tip() {
        guard let button = item.button else { return }
        let content = core.details_view()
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
            core.details_open = true  // read the logs now; closed details only need the %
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

    /// Redraw open details in place.
    func rerender_tip() { if let t = tip, t.isShown { show_tip() } }

    func hide_tip() {
        core.details_open = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        tip?.close()
        tip = nil
    }

    /// Make ~/.codex/<name> the active Codex sign-in (the current one is kept as auth_<user>.json).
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
        let showp = popup(["Used %", "Remaining %"], self.core.cfg.b("remaining") == true ? "Remaining %" : "Used %")
        let every = (self.core.cfg["refresh"] as? NSNumber)?.intValue ?? 60
        let ref = popup(REFRESH_CHOICES.map { $0.1 }, REFRESH_CHOICES.first { $0.0 == every }?.1 ?? "1 min")
        let auto = check("Open at login", self.core.cfg.b("autostart") ?? true)
        let upd = check("Update automatically", self.core.cfg.b("autoupdate") ?? true)
        let grid = NSGridView(views: [[label("Menu bar shows:"), showp], [label("Refresh every:"), ref]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        var shown: [String: NSButton] = [:]
        var det: [NSView] = []
        for (key, text) in [("local", "This machine (local logs)"), ("server", "Account (server)"),
                            ("models", "Top models"), ("tools", "Top tools")] {
            let b = check(text, !self.core.hidden.contains(key)); shown[key] = b; det.append(b)
        }
        var cols: [NSView] = []
        for (table, title, labels) in [("local", "This machine rows", HOVER_ROWS), ("server", "Account (server) rows", HOVER_SERVER_ROWS)] {
            var col: [NSView] = [label(title)]
            for l in labels { let k = "\(table):\(l)"; let b = check(l, !self.core.hidden.contains(k)); b.controlSize = .small; b.font = .systemFont(ofSize: 11); shown[k] = b; col.append(b) }
            cols.append(vstack(col, spacing: 2))
        }
        let ok = button("OK") { [weak self, weak dlg] in
            guard let self else { return }
            let old = (self.core.cfg["refresh"] as? NSNumber)?.intValue ?? 60
            self.core.cfg["remaining"] = showp.titleOfSelectedItem == "Remaining %"
            let new_every = REFRESH_CHOICES.first { $0.1 == ref.titleOfSelectedItem }?.0 ?? 60
            self.core.cfg["refresh"] = new_every
            if (auto.state == .on) != (self.core.cfg.b("autostart") ?? true) { set_autostart(auto.state == .on) }
            self.core.cfg["autostart"] = auto.state == .on
            self.core.cfg["autoupdate"] = upd.state == .on
            self.core.hidden = shown.filter { $0.value.state == .off }.map { $0.key }.sorted()
            self.core.save_settings()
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
