import AppKit
import WebKit

final class Tab {
    let id: Int
    let webView: WKWebView
    let isHome: Bool
    var title = ""
    var icon: NSImage?
    var observers: [NSKeyValueObservation] = []
    init(id: Int, webView: WKWebView, isHome: Bool) { self.id = id; self.webView = webView; self.isHome = isHome }
}

final class SpaceState {
    var tabs: [Tab] = []
    var active = 0
}

final class TabItemView: NSView {
    let iconView = NSImageView()
    let label = NSTextField(labelWithString: "")
    let closeButton = NSButton()
    var tabId = 0
    var isActive = false
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?

    init(tab: Tab, active: Bool) {
        super.init(frame: .zero)
        tabId = tab.id
        isActive = active
        iconView.image = tab.icon
        label.stringValue = tab.title.isEmpty ? "New tab" : tab.title
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.textColor = active ? .labelColor : .secondaryLabelColor
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")
        closeButton.imageScaling = .scaleProportionallyDown
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.isHidden = tab.isHome
        [iconView, label, closeButton].forEach(addSubview)
        toolTip = tab.title
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func closeClicked() { onClose?(tabId) }
    override func mouseDown(with event: NSEvent) { onSelect?(tabId) }
    override func otherMouseDown(with event: NSEvent) { if !closeButton.isHidden { onClose?(tabId) } }

    override func layout() {
        super.layout()
        iconView.frame = NSRect(x: 10, y: (bounds.height - 14) / 2, width: 14, height: 14)
        closeButton.frame = NSRect(x: bounds.maxX - 24, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let right = closeButton.isHidden ? bounds.maxX - 8 : closeButton.frame.minX - 2
        label.frame = NSRect(x: 30, y: (bounds.height - 16) / 2, width: max(0, right - 30), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        (isActive ? NSColor.windowBackgroundColor : NSColor.underPageBackgroundColor).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

final class TabStripView: NSView {
    var items: [TabItemView] = []
    let plus = NSButton()
    var onNew: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        plus.isBordered = false
        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New tab")
        plus.contentTintColor = .secondaryLabelColor
        plus.target = self
        plus.action = #selector(newClicked)
        addSubview(plus)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func newClicked() { onNew?() }

    func update(_ tabs: [Tab], active: Int, onSelect: @escaping (Int) -> Void, onClose: @escaping (Int) -> Void) {
        items.forEach { $0.removeFromSuperview() }
        items = tabs.map { t in
            let v = TabItemView(tab: t, active: t.id == active)
            v.onSelect = onSelect
            v.onClose = onClose
            addSubview(v)
            return v
        }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let n = CGFloat(max(items.count, 1))
        let w = min(180, (bounds.width - 30) / n)
        for (i, it) in items.enumerated() { it.frame = NSRect(x: CGFloat(i) * w, y: 0, width: w, height: bounds.height) }
        plus.frame = NSRect(x: CGFloat(items.count) * w + 4, y: (bounds.height - 22) / 2, width: 22, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

final class SidebarView: NSView {
    static let handleWidth: CGFloat = 6
    var onDrop: ((String, NSPoint) -> Void)?
    var onResize: ((CGFloat) -> Void)?
    var onResizeEnd: (() -> Void)?
    var isRight = true { didSet { window?.invalidateCursorRects(for: self) } } // true when the sidebar sits on the left of the panel
    private var resizing = false

    /// The strip on the edge that faces the web area.
    var handleRect: NSRect {
        NSRect(x: isRight ? bounds.maxX - Self.handleWidth : 0, y: 0, width: Self.handleWidth, height: bounds.height)
    }

    override func resetCursorRects() { addCursorRect(handleRect, cursor: .resizeLeftRight) }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); window?.invalidateCursorRects(for: self) }

    override func mouseDown(with event: NSEvent) {
        resizing = handleRect.contains(convert(event.locationInWindow, from: nil))
    }
    override func mouseDragged(with event: NSEvent) {
        guard resizing, let sv = superview else { return }
        let x = sv.convert(event.locationInWindow, from: nil).x
        onResize?(isRight ? x : sv.bounds.width - x)
    }
    override func mouseUp(with event: NSEvent) {
        if resizing { onResizeEnd?() }
        resizing = false
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.string])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: isRight ? bounds.maxX - 1 : 0, y: 0, width: 1, height: bounds.height).fill()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .move }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .move }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let id = sender.draggingPasteboard.string(forType: .string) else { return false }
        onDrop?(id, convert(sender.draggingLocation, from: nil))
        return true
    }
}

final class SpaceButton: NSButton, NSDraggingSource {
    let profileDot = NSView(), unreadDot = NSView()
    var isActive = false { didSet { needsDisplay = true } }
    var draggable = false
    private var downEvent: NSEvent?
    private var dragging = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        imagePosition = .imageOnly
        for (dot, color) in [(profileDot, NSColor.systemBlue), (unreadDot, NSColor.systemRed)] {
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3
            dot.layer?.backgroundColor = color.cgColor
            dot.isHidden = true
            addSubview(dot)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        profileDot.frame = NSRect(x: bounds.maxX - 10, y: 4, width: 6, height: 6)
        unreadDot.frame = NSRect(x: bounds.maxX - 10, y: bounds.maxY - 10, width: 6, height: 6)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isActive {
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }

    // NSButton's own tracking loop swallows drags, so spaces handle the mouse themselves.
    override func mouseDown(with event: NSEvent) {
        guard draggable else { return super.mouseDown(with: event) }
        downEvent = event
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard draggable, !dragging, let down = downEvent, let id = identifier?.rawValue else { return }
        let a = down.locationInWindow, b = event.locationInWindow
        guard hypot(a.x - b.x, a.y - b.y) > 4 else { return }
        dragging = true
        let item = NSDraggingItem(pasteboardWriter: id as NSString)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            let img = NSImage(size: bounds.size)
            img.addRepresentation(rep)
            item.setDraggingFrame(bounds, contents: img)
        }
        beginDraggingSession(with: [item], event: down, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard draggable else { return super.mouseUp(with: event) }
        if !dragging, bounds.contains(convert(event.locationInWindow, from: nil)) { sendAction(action, to: target) }
        downEvent = nil
        dragging = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .move }
}
