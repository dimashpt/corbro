import AppKit
import WebKit

/// Custom CSS and JavaScript: snippets are resolved per space (global, then profile, then space).
/// CSS is injected as a constructable stylesheet, which strict page CSPs do not block the way an inline
/// <style> would be. JavaScript runs once per page load, each snippet in its own user script so a
/// broken one cannot stop the others.
extension PanelController {
    static let matcherSource = """
      const re = (g) => new RegExp('^' + g.split('*').map((s) => s.replace(/[.+?^${}()|[\\]\\\\]/g, '\\\\$&')).join('.*') + '$', 'i');
      const matches = (f) => !f || f.split(',').some((p) => {
        p = p.trim();
        return p && re(p).test(p.includes('/') ? location.href : location.hostname);
      });
    """

    static let styleTemplate = """
    (() => {
    __MATCHER__
      const apply = (rules) => {
        const mine = [];
        for (const r of rules) {
          if (!matches(r.filter)) continue;
          try { const s = new CSSStyleSheet(); s.replaceSync(r.css); s.__corbro = true; mine.push(s); } catch (e) {}
        }
        document.adoptedStyleSheets = [...document.adoptedStyleSheets.filter((s) => !s.__corbro), ...mine];
      };
      window.__corbroApply = apply;
      apply(__RULES__);
    })();
    """

    static let scriptTemplate = """
    (() => {
    __MATCHER__
      if (!matches(__FILTER__)) return;
      try {
        (function () {
    __CODE__
        })();
      } catch (e) { console.error('[Corbro] snippet failed:', __NAME__, e); }
    })();
    """

    func literal(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: s, options: .fragmentsAllowed)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Enabled snippets of one kind that apply to the space, least specific first.
    func snippets(for space: Space, js: Bool) -> [Snippet] {
        if js ? config.scriptsDisabled : config.stylesDisabled { return [] }
        let on = config.snippets.filter {
            $0.enabled && $0.isJS == js && !$0.css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return on.filter { $0.scope == "global" }
            + on.filter { $0.scope == "profile" && $0.target == space.profileId }
            + on.filter { $0.scope == "space" && $0.target == space.id }
    }

    func rulesJSON(for space: Space) -> String {
        let rules = snippets(for: space, js: false).map { ["css": $0.css, "filter": $0.urlFilter ?? ""] }
        let data = (try? JSONSerialization.data(withJSONObject: rules)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    func scriptSource(_ s: Snippet) -> String {
        Self.scriptTemplate
            .replacingOccurrences(of: "__MATCHER__", with: Self.matcherSource)
            .replacingOccurrences(of: "__FILTER__", with: literal(s.urlFilter ?? ""))
            .replacingOccurrences(of: "__NAME__", with: literal(s.name))
            .replacingOccurrences(of: "__CODE__", with: s.css)
    }

    func installScripts(_ ucc: WKUserContentController, space: Space) {
        ucc.removeAllUserScripts()
        ucc.addUserScript(WKUserScript(source: Self.notificationShim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let style = Self.styleTemplate
            .replacingOccurrences(of: "__MATCHER__", with: Self.matcherSource)
            .replacingOccurrences(of: "__RULES__", with: rulesJSON(for: space))
        ucc.addUserScript(WKUserScript(source: style, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        for sn in snippets(for: space, js: true) {
            ucc.addUserScript(WKUserScript(source: scriptSource(sn), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
    }

    /// Applies the current snippets to every open page. CSS updates in place; JavaScript only runs on load.
    func refreshStyles() {
        for (id, st) in states {
            guard let space = config.services.first(where: { $0.id == id }), let first = st.tabs.first else { continue }
            installScripts(first.webView.configuration.userContentController, space: space)
            let json = rulesJSON(for: space)
            for t in st.tabs { t.webView.evaluateJavaScript("window.__corbroApply && window.__corbroApply(\(json))") }
        }
    }

    /// JavaScript cannot be un-run, so after a JS change offer to reload the open spaces it applies to.
    func offerReload(scopes: [(scope: String, target: String?)]) {
        let ids = states.keys.filter { id in
            guard let sp = config.services.first(where: { $0.id == id }) else { return false }
            return scopes.contains { s in
                switch s.scope {
                case "profile": return sp.profileId == s.target
                case "space": return sp.id == s.target
                default: return true
                }
            }
        }
        guard !ids.isEmpty else { return }
        Task { @MainActor in
            let r = await modal(title: "Reload to apply?",
                                message: "JavaScript runs when a page loads. Reload \(ids.count) open space\(ids.count == 1 ? "" : "s") now?",
                                buttons: ["Reload", "Later"])
            if r == 0 { for id in ids { states[id]?.tabs.forEach { $0.webView.reload() } } }
        }
    }

    func scopeTitle(_ s: Snippet) -> String {
        let kind = s.isJS ? "JS · " : ""
        switch s.scope {
        case "profile": return kind + "Profile: " + (config.profiles.first { $0.id == s.target }?.name ?? "?")
        case "space": return kind + "Space: " + (config.services.first { $0.id == s.target }?.name ?? "?")
        default: return kind + "All spaces"
        }
    }

    func showStyleEditor(_ snippet: Snippet?, preset: (scope: String, target: String?)? = nil) {
        if !shown { show() }
        styleEditor.present(snippet: snippet, preset: preset)
    }

    @objc func editSpaceCSS(_ m: NSMenuItem) {
        guard let id = m.representedObject as? String else { return }
        let existing = config.snippets.first { $0.scope == "space" && $0.target == id }
        showStyleEditor(existing, preset: ("space", id))
    }
}

/// Editor card for one snippet: name, scope, optional URL filter and the CSS itself.
final class StyleEditorView: NSView {
    unowned let panel: PanelController
    let card = NSVisualEffectView()
    let titleLabel = NSTextField(labelWithString: "Custom code")
    let langPopup = NSPopUpButton()
    let jsNote = NSTextField(wrappingLabelWithString: "JavaScript runs inside the page with full access to what you see and type. Only use code you trust.")
    static let cssSample = "/* Example: hide an element */\n"
    static let jsSample = "// Runs in the page once it has loaded.\n"
    let nameField = NSTextField()
    let scopePopup = NSPopUpButton(), targetPopup = NSPopUpButton()
    let filterField = NSTextField()
    let scroll = NSTextView.scrollableTextView()
    var textView: NSTextView { scroll.documentView as! NSTextView }
    let deleteButton = NSButton(), cancelButton = NSButton(), saveButton = NSButton()
    var editing: Snippet?
    var targets: [String] = []
    let stack = NSStackView()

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

        titleLabel.font = .boldSystemFont(ofSize: 14)
        nameField.placeholderString = "Snippet name"
        filterField.placeholderString = "Optional, e.g. *.google.com, web.whatsapp.com"
        scopePopup.addItems(withTitles: ["All spaces", "Profile", "Space"])
        scopePopup.target = self; scopePopup.action = #selector(scopeChanged)
        langPopup.addItems(withTitles: ["CSS", "JavaScript"])
        langPopup.target = self; langPopup.action = #selector(langChanged)
        jsNote.font = .systemFont(ofSize: 11)
        jsNote.textColor = .systemOrange
        jsNote.isHidden = true

        let tv = textView
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        scroll.borderType = .bezelBorder
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true

        func row(_ label: String, _ views: [NSView]) -> NSStackView {
            let l = NSTextField(labelWithString: label)
            l.widthAnchor.constraint(equalToConstant: 70).isActive = true
            let r = NSStackView(views: [l] + views)
            r.alignment = .centerY
            r.spacing = 8
            return r
        }
        nameField.setContentHuggingPriority(.init(1), for: .horizontal)
        filterField.setContentHuggingPriority(.init(1), for: .horizontal)
        targetPopup.setContentHuggingPriority(.init(1), for: .horizontal)

        deleteButton.title = "Delete"
        deleteButton.target = self; deleteButton.action = #selector(deleteClicked)
        cancelButton.title = "Cancel"
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self; cancelButton.action = #selector(close)
        saveButton.title = "Save"
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "s"
        saveButton.keyEquivalentModifierMask = .command
        saveButton.target = self; saveButton.action = #selector(saveClicked)
        for b in [deleteButton, cancelButton] { b.bezelStyle = .rounded }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [deleteButton, spacer, cancelButton, saveButton])
        buttons.spacing = 8

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let views: [NSView] = [titleLabel, row("Name", [nameField]), row("Language", [langPopup]),
                               row("Applies to", [scopePopup, targetPopup]), row("URL filter", [filterField]),
                               jsNote, scroll, buttons]
        views.forEach { stack.addArrangedSubview($0) }
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor), stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor), stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
        // Rows and the CSS box span the card; the stack otherwise leaves them at their natural width.
        for v in views.dropFirst() { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
    }
    override func mouseDown(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let w = min(540, bounds.width - 24), h = min(520, bounds.height - 24)
        card.frame = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    // MARK: Presenting

    func present(snippet: Snippet?, preset: (scope: String, target: String?)?) {
        editing = snippet
        titleLabel.stringValue = snippet == nil ? "New snippet" : "Edit snippet"
        langPopup.selectItem(at: snippet?.isJS == true ? 1 : 0)
        jsNote.isHidden = snippet?.isJS != true
        nameField.stringValue = snippet?.name ?? ""
        filterField.stringValue = snippet?.urlFilter ?? ""
        textView.string = snippet?.css ?? Self.cssSample
        deleteButton.isHidden = snippet == nil
        let scope = snippet?.scope ?? preset?.scope ?? "global"
        scopePopup.selectItem(at: ["global", "profile", "space"].firstIndex(of: scope) ?? 0)
        fillTargets(selected: snippet?.target ?? preset?.target)
        guard let content = panel.content as NSView? else { return }
        frame = content.bounds
        if superview == nil { content.addSubview(self, positioned: .below, relativeTo: panel.modalView) }
        needsLayout = true
        layoutSubtreeIfNeeded()
        panel.panel.makeFirstResponder(snippet == nil ? nameField : textView)
    }

    @objc func close() {
        removeFromSuperview()
        panel.panel.makeFirstResponder(panel.activeTab?.webView)
    }

    @objc func scopeChanged() { fillTargets(selected: nil) }

    @objc func langChanged() {
        let js = langPopup.indexOfSelectedItem == 1
        jsNote.isHidden = !js
        // Swap the placeholder comment only while it is still untouched.
        let current = textView.string
        if current.isEmpty || current == Self.cssSample || current == Self.jsSample {
            textView.string = js ? Self.jsSample : Self.cssSample
        }
    }

    func fillTargets(selected: String?) {
        targetPopup.removeAllItems()
        switch scopePopup.indexOfSelectedItem {
        case 1:
            targets = panel.config.profiles.map(\.id)
            targetPopup.addItems(withTitles: panel.config.profiles.map(\.name))
        case 2:
            targets = panel.config.services.map(\.id)
            targetPopup.addItems(withTitles: panel.config.services.map { s in
                s.name + (panel.config.profiles.first { $0.id == s.profileId }.map { " (\($0.name))" } ?? "")
            })
        default:
            targets = []
        }
        targetPopup.isHidden = targets.isEmpty
        if let selected, let i = targets.firstIndex(of: selected) { targetPopup.selectItem(at: i) }
    }

    // MARK: Actions

    @objc func saveClicked() {
        let scope = ["global", "profile", "space"][scopePopup.indexOfSelectedItem]
        let target = scope == "global" ? nil : targets[safe: targetPopup.indexOfSelectedItem]
        if scope != "global", target == nil { NSSound.beep(); return }
        let filter = filterField.stringValue.trimmingCharacters(in: .whitespaces)
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        var s = editing ?? Snippet(id: "s" + String(Int(Date().timeIntervalSince1970 * 1000)), name: "", css: "")
        s.name = name.isEmpty ? "Untitled" : name
        s.css = textView.string
        s.scope = scope
        s.target = target
        s.urlFilter = filter.isEmpty ? nil : filter
        s.lang = langPopup.indexOfSelectedItem == 1 ? "js" : nil
        if let i = panel.config.snippets.firstIndex(where: { $0.id == s.id }) { panel.config.snippets[i] = s }
        else { panel.config.snippets.append(s) }
        var scopes = [(scope: s.scope, target: s.target)]
        if let e = editing { scopes.append((e.scope, e.target)) }
        finish(reloadScopes: s.isJS || editing?.isJS == true ? scopes : [])
    }

    @objc func deleteClicked() {
        guard let e = editing else { return }
        panel.config.snippets.removeAll { $0.id == e.id }
        finish(reloadScopes: e.isJS ? [(e.scope, e.target)] : [])
    }

    func finish(reloadScopes: [(scope: String, target: String?)]) {
        panel.save()
        panel.refreshStyles()
        panel.settingsView.refreshSnippets()
        close()
        if !reloadScopes.isEmpty { panel.offerReload(scopes: reloadScopes) }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
