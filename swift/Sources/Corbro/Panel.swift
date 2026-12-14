import AppKit
import WebKit
import UserNotifications

final class PanelWindow: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

final class RootView: NSView {
    static let cornerRadius: CGFloat = 16
    var onLayout: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        updateBorder()
    }
    required init?(coder: NSCoder) { fatalError() }

    func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
            // The panel itself is clear (for the rounded corners), so pages need an opaque base to draw on.
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateBorder() }
    override func layout() { super.layout(); onLayout?() }
}

/// Hot-corner panel: a borderless non-activating NSPanel holding a sidebar of spaces and, per space,
/// tabs of WKWebViews that share a persistent WKWebsiteDataStore (the "profile").
final class PanelController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate,
                             WKScriptMessageHandler, WKDownloadDelegate, UNUserNotificationCenterDelegate {
    static let trigger: CGFloat = 6
    static let hideDelay: TimeInterval = 0.35
    static let edgeMargin: CGFloat = 10
    static let tabHeight: CGFloat = 30
    static let colors = ["#4f6bff", "#e5484d", "#30a46c", "#f5a524", "#a855f7", "#06b6d4", "#ec4899", "#84cc16"]

    var config = ConfigStore.load()
    let panel: PanelWindow
    let root = RootView()
    let sidebar = SidebarView()
    let content = NSView()
    let web = NSView()
    let tabStrip = TabStripView()
    let addressBar = AddressBarView()
    let modalView = ModalView()
    lazy var settingsView = SettingsView(panel: self)
    lazy var styleEditor = StyleEditorView(panel: self)
    let emptyLabel = NSTextField(labelWithString: "No spaces yet. Press + to add one.")
    let spacesStack = NSStackView()
    let bottomStack = NSStackView()
    var pinButton: SpaceButton!
    var onApply: (() -> Void)?
    var grayIcons: [String: NSImage] = [:]
    var sizeConstraints: [(w: NSLayoutConstraint, h: NSLayoutConstraint)] = []
    var modalBusy = false
    var modalQueue: [() -> Void] = []

    var states: [String: SpaceState] = [:]
    var buttons: [String: SpaceButton] = [:]
    var icons: [String: NSImage] = [:]
    var hostIcons: [String: NSImage] = [:]
    var unread = Set<String>()
    var downloadTargets: [ObjectIdentifier: URL] = [:]
    var nextTab = 1

    var shown = false, pinned = false, armed = true, dialogOpen = false
    var outsideSince: Date?
    var rest = NSRect.zero
    var shownScreen: NSScreen?
    var timer: Timer?

    override init() {
        panel = PanelWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                            styleMask: [.borderless, .resizable, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        super.init()
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 360, height: 280)
        panel.delegate = self
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentView = root
        panel.onCancel = { [weak self] in self?.cancelPressed() }

        root.addSubview(sidebar)
        root.addSubview(content)
        root.onLayout = { [weak self] in self?.layoutPanel() }
        content.addSubview(web)
        content.addSubview(tabStrip)
        content.addSubview(addressBar)
        content.addSubview(emptyLabel)
        content.addSubview(modalView)
        addressBar.onBack = { [weak self] in self?.goBack() }
        addressBar.onForward = { [weak self] in self?.goForward() }
        addressBar.onReload = { [weak self] in self?.reloadActive() }
        addressBar.onSubmit = { [weak self] in self?.navigate($0) }
        addressBar.onCopy = { [weak self] in self?.copyLink() }
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        tabStrip.onNew = { [weak self] in self?.newTab() }
        sidebar.onDrop = { [weak self] id, p in self?.dropSpace(id, at: p) }
        sidebar.onResize = { [weak self] w in self?.setSidebarWidth(w, persist: false) }
        sidebar.onResizeEnd = { [weak self] in self?.save() }

        for s in [spacesStack, bottomStack] {
            s.orientation = .vertical
            s.spacing = 2
            s.alignment = .centerX
            s.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(s)
        }
        NSLayoutConstraint.activate([
            spacesStack.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 8),
            spacesStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            spacesStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            bottomStack.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -8),
            bottomStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            bottomStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
        ])

        rebuildSidebar()
        config.services.forEach { loadIcon(for: $0) }
        // Every awake space loads at launch so background spaces can raise notifications.
        config.services.filter { $0.hibernated != true }.forEach { ensureSpace($0.id) }
        syncVisibility()

        timer = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer!, forMode: .common)

        if Bundle.main.bundleIdentifier != nil {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
    }

    // MARK: Geometry

    func screenAt(_ p: NSPoint) -> NSScreen {
        NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    func panelRect(on screen: NSScreen) -> NSRect {
        let vf = screen.visibleFrame
        let w = min(config.width ?? 900, vf.width), h = min(config.height ?? 600, vf.height)
        return NSRect(x: config.isRight ? vf.maxX - w : vf.minX,
                      y: config.isBottom ? vf.minY : vf.maxY - h, width: w, height: h)
    }

    func inCorner(_ p: NSPoint, _ screen: NSScreen) -> Bool {
        let f = screen.frame, t = Self.trigger
        let nearX = config.isRight ? p.x >= f.maxX - t : p.x <= f.minX + t
        let nearY = config.isBottom ? p.y <= f.minY + t : p.y >= f.maxY - t
        return nearX && nearY
    }

    func layoutPanel() {
        let b = root.bounds, sw = config.sidebarWidth
        sidebar.isRight = config.isRight
        sidebar.needsDisplay = true
        sidebar.frame = NSRect(x: config.isRight ? 0 : b.width - sw, y: 0, width: sw, height: b.height)
        content.frame = NSRect(x: config.isRight ? sw : 0, y: 0, width: b.width - sw, height: b.height)
        let cb = content.bounds
        let strip = (activeState?.tabs.count ?? 0) > 1
        let bar = config.showAddressBar && activeTab != nil
        tabStrip.isHidden = !strip
        addressBar.isHidden = !bar
        var top = cb.height
        if strip { top -= Self.tabHeight; tabStrip.frame = NSRect(x: 0, y: top, width: cb.width, height: Self.tabHeight) }
        if bar { top -= Self.tabHeight; addressBar.frame = NSRect(x: 0, y: top, width: cb.width, height: Self.tabHeight) }
        web.frame = NSRect(x: 0, y: 0, width: cb.width, height: top)
        emptyLabel.sizeToFit()
        emptyLabel.frame.origin = NSPoint(x: (cb.width - emptyLabel.frame.width) / 2, y: (cb.height - emptyLabel.frame.height) / 2)
        panel.invalidateShadow()
    }

    // MARK: Show / hide

    func show() {
        guard !shown else { return }
        let screen = screenAt(NSEvent.mouseLocation)
        shownScreen = screen
        rest = panelRect(on: screen)
        shown = true
        outsideSince = nil
        if let a = config.active { unread.remove(a) }
        refreshButtons()
        let start = rest.offsetBy(dx: config.isRight ? 30 : -30, dy: config.isBottom ? -30 : 30)
        panel.setFrame(start, display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().setFrame(rest, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        guard shown, !modalBusy else { return }
        styleEditor.close()
        settingsView.close()
        shown = false
        armed = false // the cursor must leave the corner before it can reopen
        let end = rest.offsetBy(dx: config.isRight ? 30 : -30, dy: config.isBottom ? -30 : 30)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            panel.animator().setFrame(end, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.shown else { return }
            self.panel.orderOut(nil)
        })
    }

    func toggle() { shown ? hide() : show() }

    func poll() {
        let p = NSEvent.mouseLocation
        if !shown {
            if !inCorner(p, screenAt(p)) { armed = true } else if armed { show() }
            return
        }
        // A button held down means a drag (e.g. a file from Finder) is in flight: never hide under it.
        if pinned || dialogOpen || modalBusy || NSEvent.pressedMouseButtons != 0 { outsideSince = nil; return }
        let inside = inCorner(p, shownScreen ?? screenAt(p))
            || rest.insetBy(dx: -Self.edgeMargin, dy: -Self.edgeMargin).contains(p)
        if inside { outsideSince = nil; return }
        let since = outsideSince ?? Date()
        outsideSince = since
        if Date().timeIntervalSince(since) > Self.hideDelay { outsideSince = nil; hide() }
    }

    func windowDidResize(_ n: Notification) {
        if shown, panel.inLiveResize { rest = panel.frame }
    }

    func windowDidEndLiveResize(_ n: Notification) {
        config.width = panel.frame.width
        config.height = panel.frame.height
        save()
    }

    func save() { ConfigStore.save(config) }

    func setCorner(_ corner: String) {
        config.corner = corner
        save()
        if shown { let s = shownScreen ?? screenAt(NSEvent.mouseLocation); rest = panelRect(on: s); panel.setFrame(rest, display: true) }
        root.needsLayout = true
    }

    static let sidebarRange = 36.0...120.0

    func setSidebarWidth(_ w: Double, persist: Bool = true) {
        config.sidebarWidth = min(max(w.rounded(), Self.sidebarRange.lowerBound), Self.sidebarRange.upperBound)
        if persist { save() }
        applySidebarSize()
        root.needsLayout = true
    }

    /// Space buttons and their icons scale with the sidebar width.
    var buttonSide: CGFloat { max(24, config.sidebarWidth - 12) }
    var iconSide: CGFloat { max(16, (buttonSide * 0.5).rounded()) }

    func applySidebarSize() {
        let side = buttonSide
        for c in sizeConstraints { c.w.constant = side; c.h.constant = max(30, side) }
        grayIcons.removeAll()
        refreshButtons()
    }

    // MARK: Spaces and tabs

    var activeState: SpaceState? { config.active.flatMap { states[$0] } }
    var activeTab: Tab? { activeState.flatMap { s in s.tabs.first { $0.id == s.active } } }

    func locate(_ wv: WKWebView?) -> (spaceId: String, tab: Tab)? {
        guard let wv else { return nil }
        for (id, st) in states { if let t = st.tabs.first(where: { $0.webView === wv }) { return (id, t) } }
        return nil
    }

    func makeConfiguration(_ space: Space) -> WKWebViewConfiguration {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = WKWebsiteDataStore(forIdentifier: dataStoreID(space.profileId))
        cfg.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        cfg.preferences.isElementFullscreenEnabled = true
        cfg.userContentController.add(self, name: "corbroNotify")
        installScripts(cfg.userContentController, space: space)
        return cfg
    }

    @discardableResult
    func addTab(to spaceId: String, url: URL?, configuration: WKWebViewConfiguration? = nil, home: Bool = false) -> Tab? {
        guard let space = config.services.first(where: { $0.id == spaceId }) else { return nil }
        let wv = WKWebView(frame: web.bounds, configuration: configuration ?? makeConfiguration(space))
        wv.autoresizingMask = [.width, .height]
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.pageZoom = space.zoom ?? 1
        let tab = Tab(id: nextTab, webView: wv, isHome: home)
        nextTab += 1
        tab.observers = [
            wv.observe(\.title) { [weak self, weak tab] w, _ in tab?.title = w.title ?? ""; self?.refreshTabs() },
            wv.observe(\.url) { [weak self, weak tab] w, _ in
                if let h = w.url?.host { self?.loadTabIcon(tab, host: h) }
                self?.refreshAddressBar(for: tab)
            },
            wv.observe(\.canGoBack) { [weak self, weak tab] _, _ in self?.refreshAddressBar(for: tab) },
            wv.observe(\.canGoForward) { [weak self, weak tab] _, _ in self?.refreshAddressBar(for: tab) },
        ]
        web.addSubview(wv)
        let st = states[spaceId] ?? SpaceState()
        st.tabs.append(tab)
        st.active = tab.id
        states[spaceId] = st
        if let url { wv.load(URLRequest(url: url)) }
        if spaceId == config.active { syncVisibility() }
        return tab
    }

    func ensureSpace(_ id: String) {
        guard states[id] == nil, let s = config.services.first(where: { $0.id == id }) else { return }
        addTab(to: id, url: URL(string: s.url), home: true)
    }

    func closeTab(_ id: Int) {
        guard let spaceId = config.active, let st = states[spaceId], let i = st.tabs.firstIndex(where: { $0.id == id }),
              !st.tabs[i].isHome else { return }
        let t = st.tabs.remove(at: i)
        t.webView.removeFromSuperview()
        if st.active == id { st.active = st.tabs[min(i, st.tabs.count - 1)].id }
        syncVisibility()
    }

    /// Cmd+W: closes the tab, or hides the panel when only the home tab is left.
    func closeActiveTab() {
        if modalBusy { return }
        if styleEditor.superview != nil { styleEditor.close(); return }
        if settingsView.superview != nil { settingsView.close(); return }
        if let t = activeTab, !t.isHome { closeTab(t.id) } else { hide() }
    }

    func newTab() {
        guard let id = config.active, let s = config.services.first(where: { $0.id == id }) else { return }
        addTab(to: id, url: URL(string: s.url))
    }

    func selectTab(_ id: Int) {
        activeState?.active = id
        syncVisibility()
    }

    func refreshTabs() {
        guard let st = activeState else { return }
        tabStrip.update(st.tabs, active: st.active, onSelect: { [weak self] in self?.selectTab($0) },
                        onClose: { [weak self] in self?.closeTab($0) })
        root.needsLayout = true
    }

    func syncVisibility() {
        let sleeping = activeState == nil && !config.services.isEmpty
        emptyLabel.stringValue = config.services.isEmpty ? "No spaces yet. Press + to add one." : "This space is hibernating. Click its icon to wake it."
        emptyLabel.isHidden = !config.services.isEmpty && !sleeping
        for (id, st) in states {
            for t in st.tabs {
                let visible = id == config.active && t.id == st.active
                t.webView.isHidden = !visible
                // Hidden web views still win AppKit's drag-destination lookup, so the visible one goes on top.
                if visible { web.addSubview(t.webView, positioned: .above, relativeTo: nil) }
            }
        }
        refreshTabs()
        refreshButtons()
        refreshAddressBar()
    }

    func refreshAddressBar(for tab: Tab? = nil) {
        guard let t = activeTab, tab == nil || tab === t else { return }
        addressBar.update(url: t.webView.url?.absoluteString ?? "", canBack: t.webView.canGoBack, canForward: t.webView.canGoForward)
    }

    func navigate(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let wv = activeTab?.webView else { return }
        let url: URL?
        if t.contains("://") { url = URL(string: t) }
        else if t.contains("."), !t.contains(" ") { url = URL(string: "https://" + t) }
        else { url = URL(string: "https://www.google.com/search?q=" + (t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t)) }
        if let url { wv.load(URLRequest(url: url)) }
        panel.makeFirstResponder(wv)
    }

    func copyLink() {
        guard let url = activeTab?.webView.url?.absoluteString else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }

    func cancelPressed() {
        if styleEditor.superview != nil { styleEditor.close() } else if settingsView.superview != nil { settingsView.close() }
    }

    func hibernate(_ id: String) {
        guard let i = config.services.firstIndex(where: { $0.id == id }), config.services[i].hibernated != true else { return }
        teardown(id)
        config.services[i].hibernated = true
        if config.active == id { config.active = config.services.first { $0.hibernated != true }?.id ?? id }
        unread.remove(id)
        save()
        rebuildSidebar()
        syncVisibility()
    }

    func wake(_ id: String) {
        guard let i = config.services.firstIndex(where: { $0.id == id }), config.services[i].hibernated == true else { return }
        config.services[i].hibernated = nil
        rebuildSidebar()
    }

    func select(_ id: String) {
        wake(id)
        config.active = id
        unread.remove(id)
        ensureSpace(id)
        syncVisibility()
        save()
    }

    func selectSpace(at index: Int) {
        if config.services.indices.contains(index) { select(config.services[index].id) }
    }

    func teardown(_ id: String) {
        states.removeValue(forKey: id)?.tabs.forEach { $0.webView.removeFromSuperview() }
    }

    func loadTabIcon(_ tab: Tab?, host: String) {
        if let img = hostIcons[host] { tab?.icon = img; refreshTabs(); return }
        guard let url = URL(string: "https://www.google.com/s2/favicons?domain=\(host)&sz=32") else { return }
        URLSession.shared.dataTask(with: url) { [weak self, weak tab] d, _, _ in
            guard let d, let img = NSImage(data: d) else { return }
            DispatchQueue.main.async { self?.hostIcons[host] = img; tab?.icon = img; self?.refreshTabs() }
        }.resume()
    }

    // MARK: Sidebar

    func rebuildSidebar() {
        (spacesStack.arrangedSubviews + bottomStack.arrangedSubviews).forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        sizeConstraints.removeAll()
        func make() -> SpaceButton {
            let b = SpaceButton(frame: .zero)
            b.translatesAutoresizingMaskIntoConstraints = false
            let w = b.widthAnchor.constraint(equalToConstant: buttonSide)
            let h = b.heightAnchor.constraint(equalToConstant: max(30, buttonSide))
            NSLayoutConstraint.activate([w, h])
            sizeConstraints.append((w, h))
            return b
        }
        for s in config.services {
            let b = make()
            b.target = self
            b.action = #selector(spaceClicked(_:))
            b.identifier = NSUserInterfaceItemIdentifier(s.id)
            b.draggable = true
            let m = NSMenu()
            // A hibernating space wakes by being opened, so it only offers the actions that make sense asleep.
            let awake: [(String, Selector)] = s.hibernated == true ? [] :
                [("Reload", #selector(reloadSpace(_:))), ("Hibernate", #selector(hibernateSpace(_:)))]
            let items = awake + [("Copy Link", #selector(copySpaceLink(_:))), ("Custom CSS…", #selector(editSpaceCSS(_:))),
                                 ("Edit…", #selector(editSpaceMenu(_:))),
                                 ("Remove…", #selector(removeSpace(_:)))]
            for (title, sel) in items {
                let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
                item.target = self
                item.representedObject = s.id
                m.addItem(item)
            }
            b.menu = m
            buttons[s.id] = b
            spacesStack.addArrangedSubview(b)
        }
        func tool(_ symbol: String, _ tip: String, _ sel: Selector) -> SpaceButton {
            let b = make()
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.contentTintColor = .secondaryLabelColor
            b.toolTip = tip
            b.target = self
            b.action = sel
            return b
        }
        pinButton = tool("pin", "Keep open", #selector(togglePin))
        bottomStack.addArrangedSubview(tool("plus", "New space", #selector(addSpace)))
        bottomStack.addArrangedSubview(pinButton)
        bottomStack.addArrangedSubview(tool("slider.horizontal.3", "Settings", #selector(settingsClicked)))
        refreshButtons()
    }

    func refreshButtons() {
        for s in config.services {
            guard let b = buttons[s.id] else { continue }
            icons[s.id]?.size = NSSize(width: iconSide, height: iconSide)
            if let img = icons[s.id] {
                b.image = img
                b.title = ""
            } else {
                b.image = nil
                b.attributedTitle = NSAttributedString(string: Self.initials(s.name), attributes: [
                    .font: NSFont.systemFont(ofSize: max(10, iconSide * 0.6), weight: .semibold),
                    .foregroundColor: NSColor.secondaryLabelColor])
            }
            let asleep = s.hibernated == true
            b.alphaValue = asleep ? 0.5 : 1
            if asleep, let img = icons[s.id] {
                if grayIcons[s.id] == nil { grayIcons[s.id] = Self.grayscale(img) }
                b.image = grayIcons[s.id]
            }
            b.isActive = s.id == config.active
            b.toolTip = s.name
            if let p = config.profiles.first(where: { $0.id == s.profileId }) {
                b.profileDot.isHidden = false
                b.profileDot.layer?.backgroundColor = NSColor(hex: p.color).cgColor
                b.toolTip = "\(s.name) (\(p.name))"
            }
            b.unreadDot.isHidden = !unread.contains(s.id)
        }
        pinButton?.contentTintColor = pinned ? .controlAccentColor : .secondaryLabelColor
    }

    static func grayscale(_ img: NSImage) -> NSImage {
        guard let tiff = img.tiffRepresentation, let ci = CIImage(data: tiff), let f = CIFilter(name: "CIColorControls") else { return img }
        f.setValue(ci, forKey: kCIInputImageKey)
        f.setValue(0, forKey: kCIInputSaturationKey)
        guard let out = f.outputImage else { return img }
        let r = NSImage(size: img.size)
        r.addRepresentation(NSCIImageRep(ciImage: out))
        return r
    }

    static func initials(_ n: String) -> String {
        let w = n.split(separator: " ")
        return (w.count > 1 ? "\(w[0].prefix(1))\(w[1].prefix(1))" : String(n.prefix(2))).uppercased()
    }

    func loadIcon(for s: Space) {
        guard let spec = s.icon else { return }
        func apply(_ data: Data?) {
            guard let data, let img = NSImage(data: data) else { return }
            DispatchQueue.main.async { self.icons[s.id] = img; self.grayIcons[s.id] = nil; self.refreshButtons() }
        }
        if spec.hasPrefix("data:"), let comma = spec.firstIndex(of: ",") {
            apply(Data(base64Encoded: String(spec[spec.index(after: comma)...])))
        } else if let url = URL(string: spec) {
            URLSession.shared.dataTask(with: url) { d, _, _ in apply(d) }.resume()
        }
    }

    func dropSpace(_ id: String, at p: NSPoint) {
        guard let from = config.services.firstIndex(where: { $0.id == id }) else { return }
        let ids = config.services.map(\.id).filter { $0 != id }
        // Buttons above the cursor (greater y) stay in front of the dropped one.
        let before = ids.filter { other in
            guard let b = buttons[other] else { return false }
            return sidebar.convert(b.bounds, from: b).midY > p.y
        }.count
        let item = config.services.remove(at: from)
        config.services.insert(item, at: min(before, config.services.count))
        save()
        rebuildSidebar()
    }

    @objc func spaceClicked(_ b: NSButton) { if let id = b.identifier?.rawValue { select(id) } }
    @objc func togglePin() { pinned.toggle(); refreshButtons() }
    @objc func settingsClicked() {
        if settingsView.superview != nil { settingsView.close() } else { showSettings() }
    }
    func showSettings() {
        if !shown { show() }
        settingsView.present()
    }
    @objc func reloadSpace(_ m: NSMenuItem) {
        (states[m.representedObject as? String ?? ""]?.tabs ?? []).forEach { $0.webView.reload() }
    }
    @objc func copySpaceLink(_ m: NSMenuItem) {
        guard let id = m.representedObject as? String else { return }
        let st = states[id]
        let url = st?.tabs.first { $0.id == st?.active }?.webView.url?.absoluteString ?? config.services.first { $0.id == id }?.url
        guard let url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }
    @objc func hibernateSpace(_ m: NSMenuItem) {
        if let id = m.representedObject as? String { hibernate(id) }
    }
    func reloadActive() { activeTab?.webView.reload() }
    func goBack() { activeTab?.webView.goBack() }
    func goForward() { activeTab?.webView.goForward() }

    func zoom(by delta: Double?) {
        guard let id = config.active, let i = config.services.firstIndex(where: { $0.id == id }) else { return }
        let z = delta.map { min(3, max(0.5, (config.services[i].zoom ?? 1) + $0)) } ?? 1
        config.services[i].zoom = z
        states[id]?.tabs.forEach { $0.webView.pageZoom = z }
        save()
    }

    // MARK: In-panel dialogs

    /// Shows a card over the web area and returns the index of the clicked button (0 = default).
    @MainActor
    func modal(title: String, message: String = "", accessory: NSView? = nil, buttons: [String],
               destructive: Bool = false, focus: NSView? = nil) async -> Int {
        await withCheckedContinuation { (cont: CheckedContinuation<Int, Never>) in
            let present = { [self] in
                modalBusy = true
                if !shown { show() }
                modalView.present(title: title, message: message, accessory: accessory, buttons: buttons, destructive: destructive) { [self] idx in
                    modalBusy = false
                    panel.makeFirstResponder(activeTab?.webView)
                    cont.resume(returning: idx)
                    if !modalQueue.isEmpty { modalQueue.removeFirst()() }
                }
                panel.makeKey()
                if let focus { panel.makeFirstResponder(focus) }
            }
            if modalBusy { modalQueue.append(present) } else { present() }
        }
    }

    func field(_ placeholder: String, _ value: String = "") -> NSTextField {
        let f = NSTextField(string: value)
        f.placeholderString = placeholder
        f.widthAnchor.constraint(equalToConstant: ModalView.innerWidth).isActive = true
        return f
    }

    func form(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        return stack
    }

    func popup(_ titles: [String], selected: Int) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.addItems(withTitles: titles)
        p.selectItem(at: selected)
        p.widthAnchor.constraint(equalToConstant: ModalView.innerWidth).isActive = true
        return p
    }

    func normalizedURL(_ raw: String) -> (String, URL)? {
        var r = raw.trimmingCharacters(in: .whitespaces)
        guard !r.isEmpty else { return nil }
        if !r.contains("://") { r = "https://" + r }
        guard let u = URL(string: r), u.host != nil else { return nil }
        return (r, u)
    }

    func faviconURL(_ host: String) -> String { "https://www.google.com/s2/favicons?domain=\(host)&sz=64" }

    @objc func addSpace() { Task { @MainActor in await addSpaceFlow() } }

    @MainActor
    func addSpaceFlow() async {
        let name = field("Name"), url = field("https://…")
        let profile = popup(config.profiles.map(\.name) + ["New profile"], selected: config.profiles.count)
        let r = await modal(title: "New space", message: "Spaces that share a profile share logins.",
                            accessory: form([name, url, profile]), buttons: ["Add", "Cancel"], focus: name)
        guard r == 0, let (raw, u) = normalizedURL(url.stringValue), let host = u.host else { return }
        let ts = String(Int(Date().timeIntervalSince1970 * 1000))
        let title = name.stringValue.isEmpty ? host : name.stringValue
        let idx = profile.indexOfSelectedItem
        let pid: String
        if idx < config.profiles.count {
            pid = config.profiles[idx].id
        } else {
            pid = "p" + ts
            config.profiles.append(Profile(id: pid, name: title, color: Self.colors[config.profiles.count % Self.colors.count]))
        }
        let space = Space(id: "c" + ts, name: title, url: raw, profileId: pid, icon: faviconURL(host), zoom: nil)
        config.services.append(space)
        loadIcon(for: space)
        rebuildSidebar()
        select(space.id)
    }

    @objc func editSpaceMenu(_ m: NSMenuItem) {
        guard let id = m.representedObject as? String else { return }
        Task { @MainActor in await editSpaceFlow(id) }
    }

    @MainActor
    func editSpaceFlow(_ id: String) async {
        guard let i = config.services.firstIndex(where: { $0.id == id }) else { return }
        let s = config.services[i]
        let name = field("Name", s.name), url = field("https://…", s.url)
        let profile = popup(config.profiles.map(\.name), selected: config.profiles.firstIndex { $0.id == s.profileId } ?? 0)
        let r = await modal(title: "Edit \(s.name)", message: "Changing the profile signs this space in with a different set of logins.",
                            accessory: form([name, url, profile]), buttons: ["Save", "Cancel"], focus: name)
        guard r == 0, let (raw, u) = normalizedURL(url.stringValue),
              let i = config.services.firstIndex(where: { $0.id == id }) else { return }
        let newProfile = config.profiles[profile.indexOfSelectedItem].id
        let reload = raw != s.url || newProfile != s.profileId
        config.services[i].name = name.stringValue.isEmpty ? (u.host ?? s.name) : name.stringValue
        config.services[i].url = raw
        config.services[i].profileId = newProfile
        save()
        if reload { teardown(id); if config.services[i].hibernated != true { ensureSpace(id) } }
        rebuildSidebar()
        syncVisibility()
    }

    @objc func removeSpace(_ m: NSMenuItem) {
        guard let id = m.representedObject as? String else { return }
        Task { @MainActor in await removeSpaceFlow(id) }
    }

    @MainActor
    func removeSpaceFlow(_ id: String) async {
        guard let s = config.services.first(where: { $0.id == id }) else { return }
        let r = await modal(title: "Remove \(s.name)?",
                            message: "Its tabs are closed. The profile's logins are deleted when no other space uses it.",
                            buttons: ["Remove", "Cancel"], destructive: true)
        guard r == 0 else { return }
        teardown(id)
        config.services.removeAll { $0.id == id }
        config.snippets.removeAll { $0.scope == "space" && $0.target == id }
        if !profileInUse(s.profileId) { removeProfile(s.profileId) }
        if config.active == id { config.active = config.services.first { $0.hibernated != true }?.id ?? config.services.first?.id }
        if let a = config.active, config.services.first(where: { $0.id == a })?.hibernated != true { ensureSpace(a) }
        save()
        rebuildSidebar()
        syncVisibility()
    }

    func profileInUse(_ id: String) -> Bool { config.services.contains { $0.profileId == id } }

    func removeProfile(_ id: String) {
        config.profiles.removeAll { $0.id == id }
        config.snippets.removeAll { $0.scope == "profile" && $0.target == id }
        let uuid = dataStoreID(id)
        Task { try? await WKWebsiteDataStore.remove(forIdentifier: uuid) }
        save()
    }

    // MARK: Web delegates

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // Popups (OAuth, target=_blank) become tabs that share the opener's configuration, so window.opener works.
        guard let spaceId = locate(webView)?.spaceId else { return nil }
        return addTab(to: spaceId, url: nil, configuration: configuration)?.webView
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let t = locate(webView)?.tab { closeTab(t.id) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return .download }
        if action.navigationType == .linkActivated, let url = action.request.url, let host = url.host,
           host != webView.url?.host, NSEvent.modifierFlags.contains(.command) {
            NSWorkspace.shared.open(url)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if let http = response.response as? HTTPURLResponse,
           http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true { return .download }
        return response.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = parameters.allowsMultipleSelection
        p.canChooseDirectories = parameters.allowsDirectories
        p.level = panel.level + 1
        dialogOpen = true
        defer { dialogOpen = false }
        return p.runModal() == .OK ? p.urls : nil
    }

    func frameTitle(_ frame: WKFrameInfo) -> String { frame.request.url?.host ?? "Web page" }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await modal(title: frameTitle(frame), message: message, buttons: ["OK"])
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await modal(title: frameTitle(frame), message: message, buttons: ["OK", "Cancel"]) == 0
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        let f = field("", defaultText ?? "")
        return await modal(title: frameTitle(frame), message: prompt, accessory: f, buttons: ["OK", "Cancel"], focus: f) == 0 ? f.stringValue : nil
    }

    // MARK: Downloads

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let base = (suggestedFilename as NSString).deletingPathExtension, ext = (suggestedFilename as NSString).pathExtension
        var dest = dir.appendingPathComponent(suggestedFilename), n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent("\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        downloadTargets[ObjectIdentifier(download)] = dest
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let dest = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) else { return }
        notify(title: "Download finished", subtitle: nil, body: dest.lastPathComponent, userInfo: ["file": dest.path])
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadTargets.removeValue(forKey: ObjectIdentifier(download))
        notify(title: "Download failed", subtitle: nil, body: error.localizedDescription, userInfo: [:])
    }

    // MARK: Notifications

    // The web Notification API is not exposed to WKWebView hosts, so shim it and forward to UserNotifications.
    static let notificationShim = """
    (() => {
      const post = (m) => window.webkit.messageHandlers.corbroNotify.postMessage(m);
      class N extends EventTarget {
        static get permission() { return 'granted'; }
        static requestPermission(cb) { cb && cb('granted'); return Promise.resolve('granted'); }
        constructor(title, o = {}) { super(); this.title = title; Object.assign(this, o); post({ title: String(title), body: String(o.body || '') }); }
        close() {}
      }
      Object.defineProperty(window, 'Notification', { value: N, configurable: true, writable: true });
    })();
    """

    func notify(title: String, subtitle: String?, body: String, userInfo: [String: Any]) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let n = UNMutableNotificationContent()
        n.title = title
        if let subtitle { n.subtitle = subtitle }
        n.body = body
        n.sound = nil // the web app plays its own sound
        n.userInfo = userInfo
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil))
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let id = locate(message.webView)?.spaceId,
              let space = config.services.first(where: { $0.id == id }) else { return }
        if !shown || config.active != id { unread.insert(id); refreshButtons() }
        notify(title: body["title"] as? String ?? space.name, subtitle: space.name,
               body: body["body"] as? String ?? "", userInfo: ["space": id])
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner]
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let info = r.notification.request.content.userInfo
        await MainActor.run {
            if let id = info["space"] as? String { self.select(id); self.show() }
            if let path = info["file"] as? String { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        }
    }
}

extension NSColor {
    convenience init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&v)
        self.init(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}
