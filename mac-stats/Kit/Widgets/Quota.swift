//
//  Quota.swift
//  Kit
//
//  VibeQuota: Claude / Codex usage limits as a two-row widget in the style of Stats' two-row widgets:
//  one row per tool, [icon] 5H nn%  W nn%. Its look (colours, font, sizes, what is shown) is set in the
//  widget's own settings, like the other Stats widgets.
//

import Cocoa

public struct QuotaWidgetRow {
    public var icon: NSImage?
    public var single: String?            // one label across the row ("API key") instead of the cells
    public var cells: [(String, NSColor)] // 5H tag, 5H %, W tag, W %
    public var used: [Double?]            // 5H, Week used % (nil = unknown), for the colours

    public init(icon: NSImage?, single: String? = nil, cells: [(String, NSColor)] = [], used: [Double?] = []) {
        self.icon = icon
        self.single = single
        self.cells = cells
        self.used = used
    }
}

private let QuotaColors: [KeyValue_t] = [
    KeyValue_t(key: "macos", value: "macOS (plain, orange / red when low)"),
    KeyValue_t(key: "traffic", value: "Green / yellow / orange / red"),
    KeyValue_t(key: "stats", value: "Blue / orange / red (like Stats)"),
    KeyValue_t(key: "accent", value: "Accent colour"),
    KeyValue_t(key: "mono", value: "Monochrome")
]
private let QuotaFonts: [KeyValue_t] = [
    KeyValue_t(key: "system", value: "SF Pro"),
    KeyValue_t(key: "rounded", value: "SF Pro Rounded"),
    KeyValue_t(key: "mono", value: "SF Mono")
]
private let QuotaWeights: [KeyValue_t] = [
    KeyValue_t(key: "light", value: "Light"),
    KeyValue_t(key: "regular", value: "Regular"),
    KeyValue_t(key: "medium", value: "Medium"),
    KeyValue_t(key: "semibold", value: "Semibold"),
    KeyValue_t(key: "bold", value: "Bold")
]
private let QuotaValueSizes: [KeyValue_t] = ["10", "11", "12", "13", "14"].map { KeyValue_t(key: $0, value: "\($0) pt") }
private let QuotaTagSizes: [KeyValue_t] = ["8", "9", "10", "11", "12"].map { KeyValue_t(key: $0, value: "\($0) pt") }

public class QuotaWidget: WidgetWrapper {
    private var rows: [QuotaWidgetRow] = []

    // settings (stored per widget, like the other Stats widgets)
    private var colorState: String = "macos"
    private var fontState: String = "system"
    private var valueSizeState: Int = 12
    private var valueWeightState: String = "regular"
    private var tagSizeState: Int = 10
    private var tagWeightState: String = "light"
    private var iconState: Bool = true
    private var tagsState: Bool = true
    private var fiveHourState: Bool = true
    private var weekState: Bool = true

    // fonts built once per settings change, not on every draw
    private var valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private var tagFont = NSFont.systemFont(ofSize: 10, weight: .light)

    public init(title: String, config: NSDictionary?, preview: Bool = false) {
        super.init(.quota, title: title, frame: CGRect(
            x: 0,
            y: Constants.Widget.margin.y,
            width: 80,
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))
        self.canDrawConcurrently = true

        if preview {
            let c = NSColor.textColor
            self.rows = [
                QuotaWidgetRow(icon: nil, cells: [("5H", c), ("42%", c), ("W", c), ("18%", c)], used: [42, 18]),
                QuotaWidgetRow(icon: nil, cells: [("5H", c), ("7%", c), ("W", c), ("75%", c)], used: [7, 75])
            ]
        } else {
            self.colorState = Store.shared.string(key: self.key("color"), defaultValue: self.colorState)
            self.fontState = Store.shared.string(key: self.key("font"), defaultValue: self.fontState)
            self.valueSizeState = Store.shared.int(key: self.key("valueSize"), defaultValue: self.valueSizeState)
            self.valueWeightState = Store.shared.string(key: self.key("valueWeight"), defaultValue: self.valueWeightState)
            self.tagSizeState = Store.shared.int(key: self.key("tagSize"), defaultValue: self.tagSizeState)
            self.tagWeightState = Store.shared.string(key: self.key("tagWeight"), defaultValue: self.tagWeightState)
            self.iconState = Store.shared.bool(key: self.key("icon"), defaultValue: self.iconState)
            self.tagsState = Store.shared.bool(key: self.key("tags"), defaultValue: self.tagsState)
            self.fiveHourState = Store.shared.bool(key: self.key("fiveHour"), defaultValue: self.fiveHourState)
            self.weekState = Store.shared.bool(key: self.key("week"), defaultValue: self.weekState)
        }
        self.buildFonts()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func key(_ name: String) -> String { "\(self.title)_\(self.type.rawValue)_\(name)" }

    private static func weight(_ key: String) -> NSFont.Weight {
        switch key {
        case "light": return .light
        case "medium": return .medium
        case "semibold": return .semibold
        case "bold": return .bold
        default: return .regular
        }
    }

    private func font(_ size: CGFloat, _ weight: NSFont.Weight, digits: Bool) -> NSFont {
        switch self.fontState {
        case "mono":
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        case "rounded":
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            var d = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
            if digits {
                d = d.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                                            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]])
            }
            return NSFont(descriptor: d, size: size) ?? base
        default:
            return digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        }
    }

    private func buildFonts() {
        self.valueFont = self.font(CGFloat(self.valueSizeState), Self.weight(self.valueWeightState), digits: true)
        self.tagFont = self.font(CGFloat(self.tagSizeState), Self.weight(self.tagWeightState), digits: false)
    }

    /// Colour of a %, from the used % (nil = unknown) and the chosen colour set.
    private func color(_ used: Double?) -> NSColor {
        guard let u = used else { return .secondaryLabelColor }
        let left = 100 - u
        switch self.colorState {
        case "traffic":
            return left >= 50 ? .systemGreen : left >= 30 ? .systemYellow : left >= 10 ? .systemOrange : .systemRed
        case "stats":
            return u < 60 ? .systemBlue : u < 80 ? .systemOrange : .systemRed
        case "accent":
            return .controlAccentColor
        case "mono":
            return .labelColor
        default:
            return left >= 30 ? .labelColor : left >= 10 ? .systemOrange : .systemRed
        }
    }

    private func w(_ s: String, _ f: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: f]).width)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        var rows: [QuotaWidgetRow] = []
        self.queue.sync { rows = self.rows }
        rows = Array(rows.prefix(2))

        guard !rows.isEmpty, self.fiveHourState || self.weekState else {
            self.setWidth(0)
            return
        }

        // blocks shown: (index of the tag cell, index into used[])
        var blocks: [(Int, Int)] = []
        if self.fiveHourState { blocks.append((0, 0)) }
        if self.weekState { blocks.append((2, 1)) }

        let text: (QuotaWidgetRow, Int) -> String = { r, j in r.cells.count > j ? r.cells[j].0 : "" }
        let iconSize = min(CGFloat(self.valueSizeState), self.frame.height / CGFloat(rows.count) + 1)
        let x0 = Constants.Widget.margin.x
        var x = x0 + (self.iconState ? iconSize + 3 : 0)
        let textStart = x
        // each % column as wide as its widest value now, so the next tag sits close to it
        var columns: [(tagX: CGFloat, tagW: CGFloat, valueX: CGFloat, valueW: CGFloat)] = []
        for (n, b) in blocks.enumerated() {
            if n > 0 { x += 4 }
            let tagW = self.tagsState ? (rows.map { self.w(text($0, b.0), self.tagFont) }.max() ?? 0) : 0
            let tagX = x
            x += tagW + (self.tagsState ? 2 : 0)
            let valueW = rows.map { self.w(text($0, b.0 + 1), self.valueFont) }.max() ?? 0
            columns.append((tagX, tagW, x, valueW))
            x += valueW
        }
        var width = x
        for r in rows {
            if let s = r.single { width = max(width, textStart + self.w(s, self.valueFont)) }
        }
        width += Constants.Widget.margin.x

        let rowHeight = self.frame.height / CGFloat(rows.count)
        let valueH = ceil(self.valueFont.ascender - self.valueFont.descender)
        let tagH = ceil(self.tagFont.ascender - self.tagFont.descender)

        for (i, r) in rows.enumerated() {
            // first row on top (AppKit's y grows upwards)
            let y0 = CGFloat(rows.count - 1 - i) * rowHeight
            // one baseline for the tag and the value, capitals centred in the row
            let baseline = y0 + (rowHeight - self.valueFont.capHeight) / 2

            if self.iconState, let icon = r.icon {
                icon.draw(in: NSRect(x: x0, y: y0 + (rowHeight - iconSize) / 2, width: iconSize, height: iconSize),
                          from: .zero, operation: .sourceOver, fraction: 1)
            }

            if let single = r.single {
                NSAttributedString(string: single, attributes: [.font: self.valueFont, .foregroundColor: NSColor.secondaryLabelColor])
                    .draw(with: NSRect(x: textStart, y: baseline, width: width - textStart, height: valueH))
                continue
            }

            for (n, b) in blocks.enumerated() {
                let col = columns[n]
                if self.tagsState {
                    NSAttributedString(string: text(r, b.0), attributes: [.font: self.tagFont, .foregroundColor: NSColor.labelColor])
                        .draw(with: NSRect(x: col.tagX, y: baseline, width: col.tagW, height: tagH))
                }
                let used = r.used.count > b.1 ? r.used[b.1] : nil
                NSAttributedString(string: text(r, b.0 + 1), attributes: [.font: self.valueFont, .foregroundColor: self.color(used)])
                    .draw(with: NSRect(x: col.valueX, y: baseline, width: col.valueW, height: valueH))
            }
        }

        self.setWidth(width)
    }

    public func setRows(_ newRows: [QuotaWidgetRow]) {
        self.queue.sync { self.rows = newRows }
        DispatchQueue.main.async(execute: {
            self.needsDisplay = true
        })
    }

    // MARK: - settings

    public override func settings() -> NSView {
        let view = SettingsContainerView()

        view.addArrangedSubview(PreferencesSection([
            PreferencesRow("Colors", component: self.selectView(
                action: #selector(self.changeColor), items: QuotaColors, selected: self.colorState
            )),
            PreferencesRow("Font", component: self.selectView(
                action: #selector(self.changeFont), items: QuotaFonts, selected: self.fontState
            ))
        ]))
        view.addArrangedSubview(PreferencesSection([
            PreferencesRow("Value size", component: self.selectView(
                action: #selector(self.changeValueSize), items: QuotaValueSizes, selected: "\(self.valueSizeState)"
            )),
            PreferencesRow("Value weight", component: self.selectView(
                action: #selector(self.changeValueWeight), items: QuotaWeights, selected: self.valueWeightState
            )),
            PreferencesRow("Label size", component: self.selectView(
                action: #selector(self.changeTagSize), items: QuotaTagSizes, selected: "\(self.tagSizeState)"
            )),
            PreferencesRow("Label weight", component: self.selectView(
                action: #selector(self.changeTagWeight), items: QuotaWeights, selected: self.tagWeightState
            ))
        ]))
        view.addArrangedSubview(PreferencesSection([
            PreferencesRow("Icons", component: self.switchView(action: #selector(self.toggleIcon), state: self.iconState)),
            PreferencesRow("Labels (5H, W)", component: self.switchView(action: #selector(self.toggleTags), state: self.tagsState)),
            PreferencesRow("5-hour limit", component: self.switchView(action: #selector(self.toggleFiveHour), state: self.fiveHourState)),
            PreferencesRow("Weekly limit", component: self.switchView(action: #selector(self.toggleWeek), state: self.weekState))
        ]))

        return view
    }

    private func changed() {
        self.buildFonts()
        self.display()
    }

    @objc private func changeColor(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.colorState = key
        Store.shared.set(key: self.key("color"), value: key)
        self.changed()
    }
    @objc private func changeFont(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.fontState = key
        Store.shared.set(key: self.key("font"), value: key)
        self.changed()
    }
    @objc private func changeValueSize(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let v = Int(key) else { return }
        self.valueSizeState = v
        Store.shared.set(key: self.key("valueSize"), value: v)
        self.changed()
    }
    @objc private func changeValueWeight(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.valueWeightState = key
        Store.shared.set(key: self.key("valueWeight"), value: key)
        self.changed()
    }
    @objc private func changeTagSize(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let v = Int(key) else { return }
        self.tagSizeState = v
        Store.shared.set(key: self.key("tagSize"), value: v)
        self.changed()
    }
    @objc private func changeTagWeight(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.tagWeightState = key
        Store.shared.set(key: self.key("tagWeight"), value: key)
        self.changed()
    }
    @objc private func toggleIcon(_ sender: NSControl) {
        self.iconState = controlState(sender)
        Store.shared.set(key: self.key("icon"), value: self.iconState)
        self.changed()
    }
    @objc private func toggleTags(_ sender: NSControl) {
        self.tagsState = controlState(sender)
        Store.shared.set(key: self.key("tags"), value: self.tagsState)
        self.changed()
    }
    @objc private func toggleFiveHour(_ sender: NSControl) {
        self.fiveHourState = controlState(sender)
        Store.shared.set(key: self.key("fiveHour"), value: self.fiveHourState)
        self.changed()
    }
    @objc private func toggleWeek(_ sender: NSControl) {
        self.weekState = controlState(sender)
        Store.shared.set(key: self.key("week"), value: self.weekState)
        self.changed()
    }
}
