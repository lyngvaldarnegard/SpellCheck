import AppKit
import SpellCheckCore

/// FixKey-style compact dark prompt picker: a search field on top (focused,
/// filters as you type) and a scrollable list of prompts with icons below.
/// ↑/↓ move the selection, Enter runs the selected prompt, clicking a row runs
/// it, Escape closes the picker without touching the text.
@MainActor
final class PromptPickerWindowController: NSObject, NSWindowDelegate {

    static let panelWidth: CGFloat = 340
    static let panelHeight: CGFloat = 352

    private let panel: NSPanel
    private let content = NSView()
    private let searchField = NSSearchField()
    private let closeButton = NSButton()
    private let tableView = PickerTableView()
    private let emptyLabel = NSTextField(labelWithString: "No prompts match your search")
    private var prompts: [Prompt] = []
    private var filtered: [Prompt] = []
    private var selectedIndex = 0

    /// Called with the chosen prompt. The picker closes itself first.
    var onChoose: ((Prompt) -> Void)?
    /// Called when the picker is dismissed without a choice (Escape, X button).
    var onCancel: (() -> Void)?
    /// Called when the user clicks outside the picker. The click itself goes
    /// to wherever the user clicked, so the target app is NOT refocused and
    /// nothing is edited — the picker just goes away.
    var onDismiss: (() -> Void)?

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?

    init(prompts: [Prompt]) {
        self.prompts = prompts
        panel = PickerPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight),
            styleMask: [.borderless, NSWindow.StyleMask(rawValue: 128) /* NSNonactivatingPanelStyleMask */],
            backing: .buffered,
            defer: false
        )
        super.init()
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.delegate = self
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.appearance = NSAppearance(named: .darkAqua)

        buildContent()
        filter(searchText: "")
    }

    private func buildContent() {
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1).cgColor
        content.layer?.cornerRadius = 12

        searchField.placeholderString = "Search prompts"
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.delegate = self
        (searchField.cell as? NSSearchFieldCell)?.sendsSearchStringImmediately = true
        content.addSubview(searchField)

        // X button (top-right): closes the picker without touching the text.
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeButton.contentTintColor = NSColor.secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(cancelButtonClicked(_:))
        content.addSubview(closeButton)

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        content.addSubview(scrollView)

        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.rowHeight = 36
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.headerView = nil
        tableView.allowsEmptySelection = true
        tableView.usesAutomaticRowHeights = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("prompt"))
        // panel is 340pt wide with 12pt margins on each side
        column.width = 316
        column.resizingMask = []
        tableView.addTableColumn(column)
        tableView.delegate = self
        tableView.dataSource = self
        tableView.onSingleClick = { [weak self] row in self?.choose(row: row) }
        scrollView.documentView = tableView

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.textColor = NSColor.secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 13, weight: .medium)
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        content.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),

            closeButton.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            closeButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 24),

            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])

        panel.contentView = content
    }

    // MARK: Presentation

    func show() {
        filter(searchText: "")
        searchField.stringValue = ""
        positionPanel()
        makeKeyAndFocus()
        installOutsideClickMonitors()
    }

    /// The picker must own the keyboard the moment it appears, without the
    /// user clicking into it first. A borderless panel cannot become key on
    /// its own (hence the `PickerPanel` subclass), and keyboard input only
    /// reaches an app that is active — so SpellCheck activates itself, makes
    /// the panel key and hands first-responder status to the search field's
    /// field editor. The target app/selection were captured before the
    /// picker opened, so this focus change cannot lose them.
    private func makeKeyAndFocus() {
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
        // App activation can be asynchronous — re-assert key window and
        // first responder on the next runloop tick.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.panel.isKeyWindow {
                NSApp.activate(ignoringOtherApps: true)
                self.panel.makeKeyAndOrderFront(nil)
            }
            self.panel.makeFirstResponder(self.searchField)
        }
    }

    var isPanelKeyWindow: Bool { panel.isKeyWindow }

    var panelCanBecomeKeyForTesting: Bool { panel.canBecomeKey }

    // Internal hooks used by the AppKit focus tests (see PromptPickerAndIconTests).
    func closeForTestingInternal() { close() }
    func sendEventForTesting(_ event: NSEvent) { panel.sendEvent(event) }
    func moveSelectionForTestingInternal(_ delta: Int) { moveSelection(delta) }
    func selectedPromptNameForTestingInternal() -> String? {
        filtered.indices.contains(selectedIndex) ? filtered[selectedIndex].name : nil
    }
    func searchForTestingInternal(_ text: String) {
        searchField.stringValue = text
        filter(searchText: text)
    }

    var firstResponderIsSearchField: Bool {
        guard let editor = panel.firstResponder as? NSTextView else { return false }
        return editor.delegate === searchField
    }

    private func positionPanel() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let x = visible.midX - Self.panelWidth / 2
        let y = visible.midY + visible.height * 0.18
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func close(then completion: (() -> Void)? = nil) {
        removeOutsideClickMonitors()
        panel.orderOut(nil)
        completion?()
    }

    private func cancel() {
        close(then: onCancel)
    }

    // MARK: Outside-click dismissal (transient popup behavior)

    /// The picker behaves like FixKey's transient popup: clicking anywhere
    /// outside it dismisses it without running a prompt or touching the text.
    /// The click is NOT swallowed — it goes on to whatever the user clicked
    /// (which also means focus follows the user's click, so the original app
    /// is not forcibly refocused).
    private func installOutsideClickMonitors() {
        removeOutsideClickMonitors()
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            self?.dismissIfClickedOutside()
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            self?.dismissIfClickedOutside()
            return event
        }
    }

    private func removeOutsideClickMonitors() {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
    }

    private func dismissIfClickedOutside() {
        guard isPanelVisible, !panel.frame.contains(NSEvent.mouseLocation) else { return }
        close(then: onDismiss)
    }

    private var isPanelVisible: Bool { panel.isVisible }

    /// Testing hook: dismisses as an outside click would.
    func dismissFromOutsideClickForTesting() {
        close(then: onDismiss)
    }

    /// Testing hook: whether a screen-space point lies outside the panel.
    func isPointOutsidePanelForTesting(_ point: NSPoint) -> Bool {
        !panel.frame.contains(point)
    }

    /// Testing hook: the panel's screen frame.
    var panelFrameForTesting: NSRect { panel.frame }

    // MARK: Selection

    @objc private func cancelButtonClicked(_ sender: Any?) {
        cancel()
    }

    private func filter(searchText: String) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            filtered = prompts
        } else {
            filtered = prompts.filter {
                $0.name.lowercased().contains(query) || $0.prompt.lowercased().contains(query)
            }
        }
        selectedIndex = 0
        emptyLabel.isHidden = !filtered.isEmpty
        emptyLabel.stringValue = prompts.isEmpty
            ? "No prompts yet — create some in the Prompt Editor"
            : "No prompts match your search"
        tableView.reloadData()
        if !filtered.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !filtered.isEmpty else { return }
        let previous = selectedIndex
        selectedIndex = min(max(selectedIndex + delta, 0), filtered.count - 1)
        tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
        tableView.reloadData(forRowIndexes: IndexSet([previous, selectedIndex]), columnIndexes: IndexSet(integer: 0))
        tableView.scrollRowToVisible(selectedIndex)
    }

    private func runSelected() {
        guard filtered.indices.contains(selectedIndex) else { return }
        choose(row: selectedIndex)
    }

    private func choose(row: Int) {
        guard filtered.indices.contains(row) else { return }
        let prompt = filtered[row]
        close(then: { [weak self] in self?.onChoose?(prompt) })
    }

    func windowWillClose(_ notification: Notification) {
        onCancel?()
    }
}
// MARK: - Table plumbing

extension PromptPickerWindowController: NSSearchFieldDelegate {

    /// Live filtering while typing.
    func controlTextDidChange(_ obj: Notification) {
        filter(searchText: searchField.stringValue)
    }

    /// The search field's field editor routes keyboard commands here — this
    /// is the reliable way to intercept ↑/↓/Enter/Escape while editing text.
    func control(_ control: NSControl, textView view: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case NSSelectorFromString("moveUp:"):
            moveSelection(-1)
            return true
        case NSSelectorFromString("moveDown:"):
            moveSelection(1)
            return true
        case NSSelectorFromString("insertNewline:"):
            runSelected()
            return true
        case NSSelectorFromString("cancelOperation:"), NSSelectorFromString("cancel:"), NSSelectorFromString("complete:"):
            cancel()
            return true
        default:
            return false
        }
    }
}

extension PromptPickerWindowController: NSTableViewDataSource, NSTableViewDelegate {

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filtered.indices.contains(row) else { return nil }
        let prompt = filtered[row]
        let cell = PromptPickerRowView(prompt: prompt)
        cell.selected = tableView.selectedRowIndexes.contains(row)
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        selectedIndex = row
        return true
    }
}

/// One prompt row: icon (glyph, emoji or SF Symbol) in a rounded box, bold title, one-line preview.
final class PromptPickerRowView: NSView {

    private let titleLabel = NSTextField(labelWithString: "")
    private var iconView = NSView()
    private let iconBox = NSView()

    var selected: Bool = false {
        didSet { updateAppearance() }
    }

    init(prompt: Prompt) {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 36))
        wantsLayer = true

        iconBox.wantsLayer = true
        iconBox.layer?.cornerRadius = 7
        iconBox.layer?.backgroundColor = NSColor(white: 0.19, alpha: 1).cgColor
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconBox)

        iconView = PromptIconNSView.make(for: prompt.iconValue)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(iconView)

        titleLabel.stringValue = prompt.name
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            iconBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            iconBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconBox.widthAnchor.constraint(equalToConstant: 28),
            iconBox.heightAnchor.constraint(equalToConstant: 28),
            iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            iconView.widthAnchor.constraint(lessThanOrEqualTo: iconBox.widthAnchor),
            iconView.heightAnchor.constraint(lessThanOrEqualTo: iconBox.heightAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: iconBox.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Testing hook: the view drawing the icon inside the rounded box.
    var iconViewForTesting: NSView { iconView }

    private func updateAppearance() {
        layer?.backgroundColor = selected
            ? NSColor(red: 0.19, green: 0.83, blue: 0.34, alpha: 0.22).cgColor
            : NSColor(white: 0.15, alpha: 1).cgColor
        layer?.cornerRadius = 8
        titleLabel.textColor = selected ? .white : NSColor.labelColor
    }
}


/// A borderless panel that CAN become the key window — `NSPanel` refuses key
/// status for borderless windows, which is why keystrokes reached the
/// original text field instead of the picker in v0.2.2.
final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The picker's table: runs a prompt on a single row click.
final class PickerTableView: NSTableView {
    var onSingleClick: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        if row >= 0 {
            onSingleClick?(row)
        }
    }
}
