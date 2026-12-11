//
//  Quota.swift
//  Quota (VibeQuota)
//
//  Claude Code / Codex usage limits as a module of the system monitor. The data and actions are VibeQuota's own
//  (QuotaCore in quota_core.swift); this file only connects them to the app: a reader that drives the
//  refresh on the module timer, the two-row menu bar widget, the popup and the settings pane.
//

import Cocoa
import Kit

/// The module calls read() on its own timer while the module is enabled; the fetch itself runs on a
/// background queue inside QuotaCore, so the menu bar never waits for the network.
final class QuotaReader: Reader<Int> {
    weak var core: QuotaCore?
    
    override func setup() {
        self.setInterval(self.core?.refresh_every ?? 60)
    }
    
    override func read() {
        self.core?.refresh()
    }
}

final class Quota: Module {
    let core: QuotaCore
    private let popupView: QuotaPopup
    private let settingsView: QuotaSettings
    private var reader: QuotaReader?
    
    init() {
        let core = QuotaCore()
        self.core = core
        self.popupView = QuotaPopup(core)
        self.settingsView = QuotaSettings(core)
        
        super.init(moduleType: .quota, popup: self.popupView, settings: self.settingsView)
        guard self.available else { return }
        
        self.core.onChange = { [weak self] in self?.render() }
        
        let reader = QuotaReader(.quota)
        reader.core = core
        self.reader = reader
        self.settingsView.intervalChanged = { [weak self] value in
            self?.reader?.setInterval(value)
            self?.core.refresh()
        }
        self.settingsView.displayChanged = { [weak self] in self?.render() }
        self.popupView.refreshAction = { [weak self] in self?.core.click_refresh() }
        self.setReaders([reader])
        
        self.render()  // cached numbers right away, so a restart never shows --%
    }
    
    private func render() {
        let rows: [QuotaWidgetRow] = self.core.rows().map { r in
            if let single = r.single {
                return QuotaWidgetRow(icon: r.icon, single: single)
            }
            // while a manual refresh runs the numbers are dimmed: no used % means the widget draws them grey
            return QuotaWidgetRow(icon: r.icon, cells: r.cells, used: r.dimmed ? [nil, nil] : r.used)
        }
        self.menuBar.widgets.filter { $0.isActive }.forEach { (w: SWidget) in
            if let widget = w.item as? QuotaWidget {
                widget.setRows(rows)
            }
        }
        self.popupView.dataChanged()
    }
}
