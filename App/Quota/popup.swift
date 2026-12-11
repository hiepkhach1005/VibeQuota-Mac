//
//  popup.swift
//  Quota (VibeQuota)
//
//  The VibeQuota details (Windows: the hover) inside a module popup: the same segments and layout,
//  one tool under the other so it fits the narrow popup, a Refresh button on top.
//

import Cocoa
import Kit

final class QuotaPopup: PopupWrapper {
    private let core: QuotaCore
    private var details: NSView?
    var refreshAction: (() -> Void)?
    
    init(_ core: QuotaCore) {
        self.core = core
        // the popup window takes its width from this view once, so measure the details now
        let width = max(Constants.Popup.width, core.details_view(vertical: true, size: 12, compact: true).frame.width + 4)
        super.init(.quota, frame: NSRect(x: 0, y: 0, width: width, height: 0))
        self.orientation = .vertical
        self.alignment = .leading
        self.spacing = Constants.Popup.margins
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func loadContent() {
        let bar = NSStackView()
        bar.orientation = .horizontal
        let button = NSButton(title: "Refresh", target: self, action: #selector(self.refresh))
        button.bezelStyle = .rounded
        button.controlSize = .small
        bar.addArrangedSubview(button)
        self.addArrangedSubview(bar)
        self.render()
    }
    
    override func unloadContent() {
        self.details = nil
    }
    
    // the logs are read only while the popup is open (the app calls these on every show / hide)
    override func appear() {
        self.core.details_open = true
    }
    
    override func disappear() {
        self.core.details_open = false
    }
    
    @objc private func refresh() {
        self.refreshAction?()
    }
    
    /// New numbers / reset confirmations: redraw only while the popup is loaded (cheap otherwise).
    func dataChanged() {
        guard self.contentLoaded else { return }
        self.render()
    }
    
    private func render() {
        let view = self.core.details_view(vertical: true, size: 12, compact: true)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: view.frame.width).isActive = true
        view.heightAnchor.constraint(equalToConstant: view.frame.height).isActive = true
        if let old = self.details {
            self.removeArrangedSubview(old)
            old.removeFromSuperview()
        }
        self.addArrangedSubview(view)
        self.details = view
        self.resizeToFitContent()
    }
}
