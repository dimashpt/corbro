import AppKit

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// In-panel replacement for NSAlert: a dimmed layer over the web area with a centred card.
final class ModalView: NSView {
    let card = NSVisualEffectView()
    let stack = NSStackView()
    var handler: ((Int) -> Void)?
    static let innerWidth: CGFloat = 304

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        isHidden = true
        card.material = .popover
        card.blendingMode = .withinWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 14
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 16, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.innerWidth + 36),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
    }
    override func mouseDown(with event: NSEvent) {}

    func present(title: String, message: String, accessory: NSView?, buttons: [String], destructive: Bool, handler: @escaping (Int) -> Void) {
        self.handler = handler
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let t = NSTextField(wrappingLabelWithString: title)
        t.font = .boldSystemFont(ofSize: 13)
        t.widthAnchor.constraint(equalToConstant: Self.innerWidth).isActive = true
        stack.addArrangedSubview(t)
        if !message.isEmpty {
            let m = NSTextField(wrappingLabelWithString: message)
            m.font = .systemFont(ofSize: 12)
            m.textColor = .secondaryLabelColor
            m.widthAnchor.constraint(equalToConstant: Self.innerWidth).isActive = true
            stack.addArrangedSubview(m)
        }
        if let accessory { stack.addArrangedSubview(accessory) }
        let row = NSStackView()
        row.spacing = 8
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        row.addArrangedSubview(spacer)
        for (i, title) in buttons.enumerated().reversed() {
            let b = NSButton(title: title, target: self, action: #selector(clicked(_:)))
            b.tag = i
            b.bezelStyle = .rounded
            if i == 0 { b.keyEquivalent = "\r"; b.hasDestructiveAction = destructive }
            if i == buttons.count - 1, buttons.count > 1 { b.keyEquivalent = "\u{1b}" }
            row.addArrangedSubview(b)
        }
        row.widthAnchor.constraint(equalToConstant: Self.innerWidth).isActive = true
        stack.addArrangedSubview(row)
        isHidden = false
        needsDisplay = true
    }

    @objc func clicked(_ b: NSButton) {
        let h = handler
        handler = nil
        isHidden = true
        h?(b.tag)
    }
}

/// Back / forward / reload, the current address and a copy-link button.
final class AddressBarView: NSView, NSTextFieldDelegate {
    let back = NSButton(), forward = NSButton(), reload = NSButton(), copy = NSButton()
    let field = NSTextField()
    var onBack: (() -> Void)?, onForward: (() -> Void)?, onReload: (() -> Void)?
    var onSubmit: ((String) -> Void)?, onCopy: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        func setup(_ b: NSButton, _ symbol: String, _ tip: String, _ sel: Selector) {
            b.isBordered = false
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.contentTintColor = .secondaryLabelColor
            b.toolTip = tip
            b.target = self
            b.action = sel
            addSubview(b)
        }
        setup(back, "chevron.left", "Back", #selector(backClicked))
        setup(forward, "chevron.right", "Forward", #selector(forwardClicked))
        setup(reload, "arrow.clockwise", "Reload", #selector(reloadClicked))
        setup(copy, "link", "Copy link", #selector(copyClicked))
        field.font = .systemFont(ofSize: 12)
        field.bezelStyle = .roundedBezel
        field.placeholderString = "Search or enter address"
        field.lineBreakMode = .byTruncatingTail
        field.delegate = self
        field.target = self
        field.action = #selector(submit)
        addSubview(field)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func backClicked() { onBack?() }
    @objc func forwardClicked() { onForward?() }
    @objc func reloadClicked() { onReload?() }
    @objc func submit() { onSubmit?(field.stringValue); window?.makeFirstResponder(nil) }
    @objc func copyClicked() {
        onCopy?()
        copy.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.copy.image = NSImage(systemSymbolName: "link", accessibilityDescription: "Copy link")
        }
    }

    func update(url: String, canBack: Bool, canForward: Bool) {
        back.isEnabled = canBack
        forward.isEnabled = canForward
        if field.currentEditor() == nil { field.stringValue = url }
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        for (i, b) in [back, forward, reload].enumerated() { b.frame = NSRect(x: 6 + CGFloat(i) * 26, y: (h - 24) / 2, width: 24, height: 24) }
        copy.frame = NSRect(x: bounds.maxX - 30, y: (h - 24) / 2, width: 24, height: 24)
        field.frame = NSRect(x: 88, y: (h - 22) / 2, width: max(0, copy.frame.minX - 94), height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

final class ColorDot: NSButton {
    var hex = ""
    var isPicked = false
    override func draw(_ dirtyRect: NSRect) {
        NSColor(hex: hex).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4)).fill()
        if isPicked {
            NSColor.labelColor.setStroke()
            let p = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
            p.lineWidth = 1.5
            p.stroke()
        }
    }
}
