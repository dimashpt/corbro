import AppKit
import Carbon
import ServiceManagement

/// Settings page drawn over the panel's web area (no separate window).
final class SettingsView: NSView, NSTextFieldDelegate {
    unowned let panel: PanelController
    let card = NSVisualEffectView()
    let divider = NSBox()
    let titleLabel = NSTextField(labelWithString: "Settings")
    let closeButton = NSButton()
    let scroll = NSScrollView()
    let doc = FlippedView()
    let stack = NSStackView()
    let profilesStack = NSStackView()
    let cornerPopup = NSPopUpButton(), appearancePopup = NSPopUpButton()
    let trayCheck = NSButton(checkboxWithTitle: "Show menu bar icon", target: nil, action: nil)
    let addressCheck = NSButton(checkboxWithTitle: "Show address bar", target: nil, action: nil)
    let loginCheck = NSButton(checkboxWithTitle: "Open at login", target: nil, action: nil)
    let shortcutLabel = NSTextField(labelWithString: "")
    let recordButton = NSButton()
    var monitor: Any?
    static let corners = ["top-left", "top-right", "bottom-left", "bottom-right"]
    static let appearances = ["system", "light", "dark"]

    init(panel: PanelController) {
        self.panel = panel
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        card.material = .popover
        card.blendingMode = .withinWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 14
        card.layer?.masksToBounds = true
        addSubview(card)
        divider.boxType = .separator
        card.addSubview(divider)
        titleLabel.font = .boldSystemFont(ofSize: 14)
        card.addSubview(titleLabel)
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close settings")
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        card.addSubview(closeButton)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 20, right: 16)
        doc.addSubview(stack)
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        card.addSubview(scroll)

        func row(_ title: String, _ control: NSView) {
            let l = NSTextField(labelWithString: title)
            l.widthAnchor.constraint(equalToConstant: 110).isActive = true
            let r = NSStackView(views: [l, control])
            r.alignment = .centerY
            stack.addArrangedSubview(r)
        }
        cornerPopup.addItems(withTitles: ["Top left", "Top right", "Bottom left", "Bottom right"])
        cornerPopup.target = self; cornerPopup.action = #selector(cornerChanged)
        row("Hot corner", cornerPopup)
        appearancePopup.addItems(withTitles: ["System", "Light", "Dark"])
        appearancePopup.target = self; appearancePopup.action = #selector(appearanceChanged)
        row("Appearance", appearancePopup)
        for (b, sel) in [(addressCheck, #selector(addressChanged)), (trayCheck, #selector(trayChanged)),
                         (loginCheck, #selector(loginChanged))] {
            b.target = self; b.action = sel
            row("", b)
        }

        recordButton.title = "Record"
        recordButton.target = self; recordButton.action = #selector(record)
        let clear = NSButton(title: "Clear", target: self, action: #selector(clearShortcut))
        let sc = NSStackView(views: [shortcutLabel, recordButton, clear])
        sc.spacing = 8
        row("Global shortcut", sc)

        let header = NSTextField(labelWithString: "Profiles")
        header.font = .boldSystemFont(ofSize: 13)
        stack.addArrangedSubview(header)
        profilesStack.orientation = .vertical
        profilesStack.alignment = .leading
        profilesStack.spacing = 12
        stack.addArrangedSubview(profilesStack)

        let test = NSButton(title: "Test notification", target: self, action: #selector(testNotification))
        let quit = NSButton(title: "Quit Corbro", target: NSApp, action: #selector(NSApplication.terminate(_:)))
        let buttons = NSStackView(views: [test, quit])
        buttons.spacing = 8
        stack.addArrangedSubview(buttons)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
    }

    // Clicking the dimmed area outside the card closes the dialog.
    override func mouseDown(with event: NSEvent) {
        if !card.frame.contains(convert(event.locationInWindow, from: nil)) { close() }
    }

    override func layout() {
        super.layout()
        let hh: CGFloat = 38
        let cw = min(440, bounds.width - 24)
        let content = stack.fittingSize.height
        let ch = min(content + hh, bounds.height - 24)
        card.frame = NSRect(x: (bounds.width - cw) / 2, y: (bounds.height - ch) / 2, width: cw, height: ch)
        titleLabel.sizeToFit()
        titleLabel.frame.origin = NSPoint(x: 16, y: ch - hh + (hh - titleLabel.frame.height) / 2)
        closeButton.frame = NSRect(x: cw - 34, y: ch - hh + 7, width: 24, height: 24)
        divider.frame = NSRect(x: 0, y: ch - hh, width: cw, height: 1)
        scroll.frame = NSRect(x: 0, y: 0, width: cw, height: ch - hh)
        let w = scroll.contentSize.width
        stack.frame = NSRect(x: 0, y: 0, width: w, height: content)
        doc.frame = NSRect(x: 0, y: 0, width: w, height: max(content, scroll.contentSize.height))
    }

    // MARK: Presenting

    func present() {
        syncControls()
        refreshProfiles()
        guard let content = panel.content as NSView? else { return }
        frame = content.bounds
        if superview == nil { content.addSubview(self, positioned: .below, relativeTo: panel.modalView) }
        needsLayout = true
    }

    func close() {
        stopRecording()
        removeFromSuperview()
        panel.panel.makeFirstResponder(panel.activeTab?.webView)
    }

    @objc func closeClicked() { close() }

    func syncControls() {
        let c = panel.config
        cornerPopup.selectItem(at: Self.corners.firstIndex(of: c.corner) ?? 3)
        appearancePopup.selectItem(at: Self.appearances.firstIndex(of: c.appearance) ?? 0)
        trayCheck.state = c.showTray ? .on : .off
        addressCheck.state = c.showAddressBar ? .on : .off
        loginCheck.state = SMAppService.mainApp.status == .enabled ? .on : .off
        refreshShortcut()
    }

    // MARK: Actions

    @objc func cornerChanged() { panel.setCorner(Self.corners[cornerPopup.indexOfSelectedItem]) }
    @objc func appearanceChanged() {
        panel.config.appearance = Self.appearances[appearancePopup.indexOfSelectedItem]
        panel.save(); panel.onApply?()
    }
    @objc func addressChanged() {
        panel.config.showAddressBar = addressCheck.state == .on
        panel.save(); panel.refreshAddressBar(); panel.root.needsLayout = true
    }
    @objc func trayChanged() {
        panel.config.showTray = trayCheck.state == .on
        panel.save(); panel.onApply?()
    }
    @objc func loginChanged() {
        let s = SMAppService.mainApp
        do { if loginCheck.state == .on { try s.register() } else { try s.unregister() } }
        catch { loginCheck.state = loginCheck.state == .on ? .off : .on }
    }
    @objc func testNotification() {
        panel.notify(title: "Corbro", subtitle: nil, body: "Notifications are working.", userInfo: [:])
    }

    // MARK: Shortcut

    func refreshShortcut() {
        shortcutLabel.stringValue = panel.config.hotkey?.label ?? "None"
        recordButton.title = "Record"
    }

    @objc func record() {
        if monitor != nil { stopRecording(); return }
        recordButton.title = "Press keys…"
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if e.keyCode == 53 { self.stopRecording(); return nil } // Esc
            let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard f.contains(.control) || f.contains(.option) || f.contains(.command) else { NSSound.beep(); return nil }
            var mods: UInt32 = 0, label = ""
            if f.contains(.control) { mods |= UInt32(controlKey); label += "⌃" }
            if f.contains(.option) { mods |= UInt32(optionKey); label += "⌥" }
            if f.contains(.shift) { mods |= UInt32(shiftKey); label += "⇧" }
            if f.contains(.command) { mods |= UInt32(cmdKey); label += "⌘" }
            label += e.keyCode == 49 ? "Space" : (e.charactersIgnoringModifiers ?? "?").uppercased()
            self.panel.config.hotkey = HotKey(keyCode: UInt32(e.keyCode), modifiers: mods, label: label)
            self.panel.save()
            self.stopRecording()
            self.panel.onApply?()
            return nil
        }
    }

    func stopRecording() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        refreshShortcut()
    }

    @objc func clearShortcut() {
        stopRecording()
        panel.config.hotkey = nil
        panel.save(); panel.onApply?(); refreshShortcut()
    }

    // MARK: Profiles

    func refreshProfiles() {
        profilesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for p in panel.config.profiles {
            let name = NSTextField(string: p.name)
            name.identifier = NSUserInterfaceItemIdentifier(p.id)
            name.delegate = self
            name.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
            let del = NSButton(title: "Delete", target: self, action: #selector(deleteProfile(_:)))
            del.identifier = NSUserInterfaceItemIdentifier(p.id)
            del.isEnabled = !panel.profileInUse(p.id)
            del.toolTip = del.isEnabled ? "Deletes this profile's logins" : "A space still uses this profile"
            let top = NSStackView(views: [name, del])
            top.spacing = 8
            let dots = NSStackView(views: PanelController.colors.map { hex in
                let d = ColorDot()
                d.isBordered = false
                d.title = ""
                d.hex = hex
                d.isPicked = hex.lowercased() == p.color.lowercased()
                d.identifier = NSUserInterfaceItemIdentifier(p.id)
                d.target = self; d.action = #selector(pickColor(_:))
                d.widthAnchor.constraint(equalToConstant: 20).isActive = true
                d.heightAnchor.constraint(equalToConstant: 20).isActive = true
                return d
            })
            dots.spacing = 2
            let block = NSStackView(views: [top, dots])
            block.orientation = .vertical
            block.alignment = .leading
            block.spacing = 4
            profilesStack.addArrangedSubview(block)
        }
        if panel.config.profiles.isEmpty { profilesStack.addArrangedSubview(NSTextField(labelWithString: "No profiles yet.")) }
        needsLayout = true
    }

    @objc func pickColor(_ d: ColorDot) {
        guard let id = d.identifier?.rawValue, let i = panel.config.profiles.firstIndex(where: { $0.id == id }) else { return }
        panel.config.profiles[i].color = d.hex
        panel.save(); panel.refreshButtons(); refreshProfiles()
    }

    func controlTextDidEndEditing(_ n: Notification) {
        guard let f = n.object as? NSTextField, let id = f.identifier?.rawValue,
              let i = panel.config.profiles.firstIndex(where: { $0.id == id }) else { return }
        let v = f.stringValue.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { f.stringValue = panel.config.profiles[i].name; return }
        panel.config.profiles[i].name = v
        panel.save(); panel.refreshButtons()
    }

    @objc func deleteProfile(_ b: NSButton) {
        guard let id = b.identifier?.rawValue, !panel.profileInUse(id) else { return }
        panel.removeProfile(id)
        refreshProfiles()
    }
}
