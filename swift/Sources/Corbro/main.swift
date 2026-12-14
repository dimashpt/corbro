import AppKit
import Carbon

var hotKeyAction: (() -> Void)?
var hotKeyRef: EventHotKeyRef?
var hotKeyHandlerInstalled = false

func registerHotKey(_ hk: HotKey?) {
    if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
    if !hotKeyHandlerInstalled {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in hotKeyAction?(); return noErr }, 1, &spec, nil, nil)
        hotKeyHandlerInstalled = true
    }
    guard let hk else { return }
    RegisterEventHotKey(hk.keyCode, hk.modifiers, EventHotKeyID(signature: 0x4352_4252, id: 1),
                        GetApplicationEventTarget(), 0, &hotKeyRef)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var panel: PanelController!
    var tray: NSStatusItem!

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = PanelController()
        panel.onApply = { [weak self] in self?.applyConfig() }
        buildMainMenu()
        buildTray()
        hotKeyAction = { [weak self] in self?.panel.toggle() }
        applyConfig()
    }

    func applyConfig() {
        let c = panel.config
        NSApp.appearance = c.appearance == "light" ? NSAppearance(named: .aqua) : c.appearance == "dark" ? NSAppearance(named: .darkAqua) : nil
        tray.isVisible = c.showTray
        registerHotKey(c.hotkey)
    }

    func buildMainMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String, AnyObject?)]) {
            let m = NSMenu(title: title)
            for (t, s, k, target) in items {
                let i = NSMenuItem(title: t, action: s, keyEquivalent: k)
                i.target = target
                if k == "Z" || k == "W" { i.keyEquivalentModifierMask = [.command, .shift] }
                m.addItem(i)
            }
            let host = NSMenuItem(); host.submenu = m; main.addItem(host)
        }
        add("Corbro", [("Settings…", #selector(openSettings), ",", self),
                       ("Quit Corbro", #selector(NSApplication.terminate(_:)), "q", nil)])
        add("Edit", [("Undo", Selector(("undo:")), "z", nil), ("Redo", Selector(("redo:")), "Z", nil),
                     ("Cut", #selector(NSText.cut(_:)), "x", nil), ("Copy", #selector(NSText.copy(_:)), "c", nil),
                     ("Paste", #selector(NSText.paste(_:)), "v", nil), ("Select All", #selector(NSText.selectAll(_:)), "a", nil)])
        add("View", [("Reload", #selector(reload), "r", self), ("Back", #selector(back), "[", self),
                     ("Forward", #selector(forward), "]", self), ("New Tab", #selector(newTab), "t", self),
                     ("Close Tab", #selector(closeTab), "w", self), ("Hide Panel", #selector(hidePanel), "W", self),
                     ("Zoom In", #selector(zoomIn), "=", self), ("Zoom Out", #selector(zoomOut), "-", self),
                     ("Actual Size", #selector(zoomReset), "0", self)])
        add("Spaces", (1...9).map { ("Space \($0)", #selector(selectSpace(_:)), String($0), self) })
        NSApp.mainMenu = main
    }

    @objc func openSettings() { panel.showSettings() }
    @objc func reload() { panel.reloadActive() }
    @objc func back() { panel.goBack() }
    @objc func forward() { panel.goForward() }
    @objc func newTab() { panel.newTab() }
    @objc func closeTab() { panel.closeActiveTab() }
    @objc func hidePanel() { panel.hide() }
    @objc func zoomIn() { panel.zoom(by: 0.1) }
    @objc func zoomOut() { panel.zoom(by: -0.1) }
    @objc func zoomReset() { panel.zoom(by: nil) }
    @objc func selectSpace(_ i: NSMenuItem) { panel.selectSpace(at: Int(i.keyEquivalent)! - 1) }
    @objc func togglePanel() { panel.toggle() }

    func buildTray() {
        tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        tray.button?.image = NSImage(systemSymbolName: "rectangle.bottomhalf.inset.filled", accessibilityDescription: "Corbro")
        let m = NSMenu()
        m.delegate = self
        tray.menu = m
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "Show / Hide", action: #selector(togglePanel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Corbro", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
