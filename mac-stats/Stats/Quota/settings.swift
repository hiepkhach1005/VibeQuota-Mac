//
//  settings.swift
//  Quota (VibeQuota)
//
//  VibeQuota's settings (Windows: open_settings) as a Stats settings pane. Same keys in the same
//  settings.json, so the standalone app and this module agree.
//

import Cocoa
import Kit

final class QuotaSettings: NSStackView, Settings_v {
    private let core: QuotaCore
    var intervalChanged: ((Int) -> Void)?
    var displayChanged: (() -> Void)?
    
    private var checks: [ObjectIdentifier: String] = [:]
    
    init(_ core: QuotaCore) {
        self.core = core
        super.init(frame: .zero)
        self.orientation = .vertical
        self.spacing = Constants.Settings.margin
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func load(widgets: [widget_t]) {
        self.subviews.forEach { $0.removeFromSuperview() }
        self.checks = [:]
        
        let shows = [KeyValue_t(key: "used", value: "Used %"), KeyValue_t(key: "remaining", value: "Remaining %")]
        let every = REFRESH_CHOICES.map { KeyValue_t(key: "\($0.0)", value: $0.1) }
        self.addArrangedSubview(PreferencesSection([
            PreferencesRow("Menu bar shows", component: self.selectView(
                action: #selector(self.changeShows), items: shows,
                selected: self.core.show_remaining ? "remaining" : "used"
            )),
            PreferencesRow("Refresh every", component: self.selectView(
                action: #selector(self.changeInterval), items: every,
                selected: "\(self.core.refresh_every)"
            ))
        ]))
        
        var details: [PreferencesRow] = []
        for (key, text) in [("local", "This machine (local logs)"), ("server", "Account (server)"),
                            ("models", "Top models"), ("tools", "Top tools")] {
            details.append(PreferencesRow(text, component: self.toggle(key)))
        }
        self.addArrangedSubview(PreferencesSection(title: "Details show", details))
        
        for (table, title, labels) in [("local", "This machine rows", HOVER_ROWS), ("server", "Account (server) rows", HOVER_SERVER_ROWS)] {
            self.addArrangedSubview(PreferencesSection(title: title, labels.map { l in
                PreferencesRow(l, component: self.toggle("\(table):\(l)"))
            }))
        }
    }
    
    private func toggle(_ key: String) -> NSView {
        let s = self.switchView(action: #selector(self.toggleShown), state: !self.core.hidden.contains(key))
        self.checks[ObjectIdentifier(s)] = key
        return s
    }
    
    @objc private func changeShows(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.core.cfg["remaining"] = key == "remaining"
        self.core.save_settings()
        self.displayChanged?()
    }
    
    @objc private func changeInterval(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let value = Int(key) else { return }
        self.core.cfg["refresh"] = value
        self.core.save_settings()
        self.intervalChanged?(value)
    }
    
    @objc private func toggleShown(_ sender: NSControl) {
        guard let s = sender as? NSSwitch, let key = self.checks[ObjectIdentifier(s)] else { return }
        var hidden = Set(self.core.hidden)
        if s.state == .on { hidden.remove(key) } else { hidden.insert(key) }
        self.core.hidden = hidden.sorted()
        self.core.save_settings()
        self.displayChanged?()
    }
}
