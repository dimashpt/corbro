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
    var stack = NSStackView()
    var pages: [NSStackView] = []
    let tabs = NSSegmentedControl()
    static let tabTitles = ["General", "Profiles", "Code", "About"]
    let profilesStack = NSStackView()
    let snippetsStack = NSStackView()
    let cssCheck = NSButton(checkboxWithTitle: "Custom CSS enabled", target: nil, action: nil)
    let jsCheck = NSButton(checkboxWithTitle: "Custom JavaScript enabled", target: nil, action: nil)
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

        tabs.segmentCount = Self.tabTitles.count
        for (i, t) in Self.tabTitles.enumerated() { tabs.setLabel(t, forSegment: i) }
        tabs.segmentStyle = .rounded
        tabs.trackingMode = .selectOne
        tabs.selectedSegment = 0
        tabs.target = self; tabs.action = #selector(tabChanged)
        card.addSubview(tabs)

        pages = Self.tabTitles.map { _ in
            let s = NSStackView()
            s.orientation = .vertical
            s.alignment = .leading
            s.spacing = 12
            s.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 20, right: 16)
            return s
        }
        stack = pages[0]
        doc.addSubview(stack)
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        card.addSubview(scroll)

        func row(_ page: NSStackView, _ title: String, _ control: NSView) {
            let l = NSTextField(labelWithString: title)
            l.widthAnchor.constraint(equalToConstant: 110).isActive = true
            let r = NSStackView(views: [l, control])
            r.alignment = .centerY
            page.addArrangedSubview(r)
        }
        func header(_ text: String) -> NSTextField {
            let h = NSTextField(labelWithString: text)
            h.font = .boldSystemFont(ofSize: 13)
            return h
        }

        // General
        let general = pages[0]
        cornerPopup.addItems(withTitles: ["Top left", "Top right", "Bottom left", "Bottom right"])
        cornerPopup.target = self; cornerPopup.action = #selector(cornerChanged)
        row(general, "Hot corner", cornerPopup)
        appearancePopup.addItems(withTitles: ["System", "Light", "Dark"])
        appearancePopup.target = self; appearancePopup.action = #selector(appearanceChanged)
        row(general, "Appearance", appearancePopup)
        for (b, sel) in [(addressCheck, #selector(addressChanged)), (trayCheck, #selector(trayChanged)),
                         (loginCheck, #selector(loginChanged))] {
            b.target = self; b.action = sel
            row(general, "", b)
        }
        recordButton.title = "Record"
        recordButton.target = self; recordButton.action = #selector(record)
        let clear = NSButton(title: "Clear", target: self, action: #selector(clearShortcut))
        let sc = NSStackView(views: [shortcutLabel, recordButton, clear])
        sc.spacing = 8
        row(general, "Global shortcut", sc)
        general.addArrangedSubview(NSButton(title: "Test notification", target: self, action: #selector(testNotification)))

        // Profiles
        let prof = pages[1]
        prof.addArrangedSubview(header("Profiles"))
        let note = NSTextField(wrappingLabelWithString: "A profile keeps its own logins and cookies. Spaces that share a profile share their sessions.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 380
        prof.addArrangedSubview(note)
        profilesStack.orientation = .vertical
        profilesStack.alignment = .leading
        profilesStack.spacing = 12
        prof.addArrangedSubview(profilesStack)

        // Code
        let code = pages[2]
        code.addArrangedSubview(header("Custom CSS & JavaScript"))
        cssCheck.target = self; cssCheck.action = #selector(cssToggled)
        code.addArrangedSubview(cssCheck)
        jsCheck.target = self; jsCheck.action = #selector(jsToggled)
        code.addArrangedSubview(jsCheck)
        snippetsStack.orientation = .vertical
        snippetsStack.alignment = .leading
        snippetsStack.spacing = 8
        code.addArrangedSubview(snippetsStack)
        code.addArrangedSubview(NSButton(title: "Add snippet…", target: self, action: #selector(addSnippet)))

        // About
        let about = pages[3]
        about.alignment = .centerX
        about.spacing = 6
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.widthAnchor.constraint(equalToConstant: 72).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 72).isActive = true
        about.addArrangedSubview(icon)
        let name = NSTextField(labelWithString: "Corbro")
        name.font = .boldSystemFont(ofSize: 20)
        about.addArrangedSubview(name)
        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        let v = NSTextField(labelWithString: "Version \(ver) (\(build))")
        v.textColor = .secondaryLabelColor
        about.addArrangedSubview(v)
        let tag = NSTextField(labelWithString: "Hot-corner browser panel for your web apps")
        tag.font = .systemFont(ofSize: 11)
        tag.textColor = .secondaryLabelColor
        about.addArrangedSubview(tag)
        about.setCustomSpacing(14, after: tag)
        let sys = ProcessInfo.processInfo.operatingSystemVersionString
        for (k, val) in [("Engine", "WebKit (WKWebView)"), ("macOS", sys), ("Bundle ID", Bundle.main.bundleIdentifier ?? "-")] {
            let l = NSTextField(labelWithString: "\(k): \(val)")
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            about.addArrangedSubview(l)
        }
        about.setCustomSpacing(14, after: about.arrangedSubviews.last!)
        let repo = NSButton(title: "github.com/dimashpt/corbro", target: self, action: #selector(openRepo))
        repo.isBordered = false
        repo.attributedTitle = NSAttributedString(string: "github.com/dimashpt/corbro", attributes: [
            .foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue])
        about.addArrangedSubview(repo)
        let folder = NSButton(title: "Show config in Finder", target: self, action: #selector(showConfig))
        let quit = NSButton(title: "Quit Corbro", target: NSApp, action: #selector(NSApplication.terminate(_:)))
        let btns = NSStackView(views: [folder, quit])
        btns.spacing = 8
        about.addArrangedSubview(btns)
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
        let hh: CGFloat = 38, th: CGFloat = 36
        let cw = min(440, bounds.width - 24)
        let content = stack.fittingSize.height
        let ch = min(460, bounds.height - 24)
        card.frame = NSRect(x: (bounds.width - cw) / 2, y: (bounds.height - ch) / 2, width: cw, height: ch)
        titleLabel.sizeToFit()
        titleLabel.frame.origin = NSPoint(x: 16, y: ch - hh + (hh - titleLabel.frame.height) / 2)
        closeButton.frame = NSRect(x: cw - 34, y: ch - hh + 7, width: 24, height: 24)
        divider.frame = NSRect(x: 0, y: ch - hh, width: cw, height: 1)
        tabs.frame = NSRect(x: 16, y: ch - hh - th + 4, width: cw - 32, height: 24)
        scroll.frame = NSRect(x: 0, y: 0, width: cw, height: ch - hh - th)
        let w = scroll.contentSize.width
        stack.frame = NSRect(x: 0, y: 0, width: w, height: content)
        doc.frame = NSRect(x: 0, y: 0, width: w, height: max(content, scroll.contentSize.height))
    }

    @objc func tabChanged() {
        stack.removeFromSuperview()
        stack = pages[max(0, tabs.selectedSegment)]
        doc.addSubview(stack)
        scroll.contentView.scroll(to: .zero)
        needsLayout = true
    }
    @objc func openRepo() { NSWorkspace.shared.open(URL(string: "https://github.com/dimashpt/corbro")!) }
    @objc func showConfig() { NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.url]) }

    // MARK: Presenting

    func present() {
        syncControls()
        refreshProfiles()
        refreshSnippets()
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
        cssCheck.state = c.stylesDisabled ? .off : .on
        jsCheck.state = c.scriptsDisabled ? .off : .on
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

    // MARK: Custom CSS

    @objc func cssToggled() {
        panel.config.stylesDisabled = cssCheck.state == .off
        panel.save(); panel.refreshStyles()
    }

    @objc func jsToggled() {
        panel.config.scriptsDisabled = jsCheck.state == .off
        panel.save(); panel.refreshStyles()
        if panel.config.snippets.contains(where: \.isJS) { panel.offerReload(scopes: [("global", nil)]) }
    }

    @objc func addSnippet() { panel.showStyleEditor(nil) }

    func refreshSnippets() {
        snippetsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for sn in panel.config.snippets {
            let on = NSButton(checkboxWithTitle: sn.name, target: self, action: #selector(snippetToggled(_:)))
            on.state = sn.enabled ? .on : .off
            on.identifier = NSUserInterfaceItemIdentifier(sn.id)
            on.lineBreakMode = .byTruncatingTail
            let edit = NSButton(title: "Edit", target: self, action: #selector(editSnippet(_:)))
            edit.identifier = NSUserInterfaceItemIdentifier(sn.id)
            let top = NSStackView(views: [on, edit])
            top.spacing = 8
            let scope = NSTextField(labelWithString: panel.scopeTitle(sn) + (sn.urlFilter.map { " · \($0)" } ?? ""))
            scope.font = .systemFont(ofSize: 11)
            scope.textColor = .secondaryLabelColor
            scope.lineBreakMode = .byTruncatingTail
            let block = NSStackView(views: [top, scope])
            block.orientation = .vertical
            block.alignment = .leading
            block.spacing = 2
            snippetsStack.addArrangedSubview(block)
        }
        if panel.config.snippets.isEmpty {
            let none = NSTextField(labelWithString: "No snippets yet.")
            none.textColor = .secondaryLabelColor
            snippetsStack.addArrangedSubview(none)
        }
        needsLayout = true
    }

    @objc func snippetToggled(_ b: NSButton) {
        guard let id = b.identifier?.rawValue, let i = panel.config.snippets.firstIndex(where: { $0.id == id }) else { return }
        panel.config.snippets[i].enabled = b.state == .on
        panel.save(); panel.refreshStyles()
        let sn = panel.config.snippets[i]
        if sn.isJS { panel.offerReload(scopes: [(sn.scope, sn.target)]) }
    }

    @objc func editSnippet(_ b: NSButton) {
        guard let id = b.identifier?.rawValue, let sn = panel.config.snippets.first(where: { $0.id == id }) else { return }
        panel.showStyleEditor(sn)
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
