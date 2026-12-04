import AppKit
import SwiftUI
import SpellCheckCore
import SpellCheckEngine

/// Menu-bar item showing the current status and offering the action menu.
@MainActor
final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    var settings: AppSettings
    weak var appDelegate: AppDelegate?

    private var statusMenu: NSMenu!
    /// Two-finger click (right click) popover with the compact stats (issue #36).
    private var statsPopover: NSPopover?
    /// SpellCheck is an LSUIElement app: it never deactivates when the user
    /// clicks in another app, so a .transient popover alone never closes.
    /// This global monitor closes the popover on any click outside it.
    private var outsideClickMonitor: Any?

    init(settings: AppSettings) {
        self.settings = settings
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        applyIcon()
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggleMenu(_:))
        // Both click types reach the same action; right click opens the stats
        // popover instead of the menu.
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        buildMenu()
    }

    /// Applies new settings: swaps the menu-bar icon and rebuilds the menu
    /// (hot key label and custom prompts may have changed).
    func apply(_ newSettings: AppSettings) {
        settings = newSettings
        applyIcon()
        buildMenu()
    }

    private func applyIcon() {
        let style = MenuBarIconStyle.from(settingsValue: settings.menuBarIconStyle)
        if let image = style.templateImage {
            statusItem.button?.image = image
            statusItem.button?.title = ""
        } else {
            statusItem.button?.image = nil
            statusItem.button?.title = "⌨"
        }
    }

    /// Testing hooks: the current icon image and tooltip.
    var statusIconForTesting: NSImage? { statusItem.button?.image }
    var toolTipForTesting: String? { statusItem.button?.toolTip }

    /// The menu-bar icon is just the icon: no status glyphs, no tooltips, no
    /// flashing (the old title logic was dead code in the packaged app, since
    /// the installed template image always replaced it, and the user asked for
    /// no status reporting here anyway). The cursor spinner is the sole
    /// working indicator; real errors still surface as alert windows.
    func handle(_ event: EngineEvent) {
        // Intentionally no visual status.
    }

    @objc private func toggleMenu(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseDown {
            toggleStatsPopover()
            return
        }
        statusMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: statusItem.button)
    }

    /// Two-finger click on the icon: temporarily show the compact stats
    /// (top fastest whitelisted models, diagram scaled to the shown rows)
    /// in a popover instead of opening Settings. Any click elsewhere closes it.
    private func toggleStatsPopover() {
        if let popover = statsPopover, popover.isShown {
            closeStatsPopover()
            return
        }
        let rows = appDelegate?.statsRows() ?? []
        // The last-used model is always included in the stats (green check marker).
        let lastUsedModel = appDelegate?.lastAnsweringModel()
        let shownCount = TopStats.shownRows(rows, maxRows: 5, pinnedModel: lastUsedModel).count
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: TopStatsView(rows: rows, maxRows: 5, pinnedModel: lastUsedModel)
                .frame(width: 420)
        )
        popover.contentSize = NSSize(width: 420, height: min(CGFloat(shownCount) * 58 + 40, 360))
        if let button = statusItem.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        statsPopover = popover
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                guard let self, let popover = self.statsPopover, popover.isShown else { return }
                // Clicks inside the popover's own window are its business.
                if event.window != nil, event.window === popover.contentViewController?.view.window { return }
                // Clicks on the status-bar icon are handled by the button's
                // own action (toggle) — don't close here, or it would reopen.
                if let button = self.statusItem.button, let buttonWindow = button.window {
                    let screenRect = buttonWindow.convertToScreen(button.frame)
                    if screenRect.contains(event.locationInWindow) { return }
                }
                self.closeStatsPopover()
            }
        }
    }

    private func closeStatsPopover() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if let popover = statsPopover, popover.isShown {
            popover.performClose(nil)
        }
        statsPopover = nil
    }

    private func buildMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let pickerItem = NSMenuItem(
            title: "Open Prompt Picker  \(settings.hotKey.description)",
            action: #selector(openPromptPicker),
            keyEquivalent: ""
        )
        pickerItem.target = self
        menu.addItem(pickerItem)
        menu.addItem(.separator())

        let editorItem = NSMenuItem(title: "Prompt Editor…", action: #selector(openPromptEditor), keyEquivalent: "")
        editorItem.target = self
        menu.addItem(editorItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updatesItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        updatesItem.target = self
        menu.addItem(updatesItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit SpellCheck", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusMenu = menu
        statusItem.menu = nil // we pop up manually so the button highlights
    }

    @objc private func openPromptPicker() {
        appDelegate?.openPromptPicker()
    }

    @objc private func openPromptEditor() {
        appDelegate?.openPromptEditor()
    }

    @objc private func openSettings() {
        appDelegate?.openSettings()
    }

    @objc private func checkForUpdates() {
        appDelegate?.checkForUpdates()
    }

    @objc private func quit() {
        appDelegate?.quit()
    }
}

extension StatusBarController: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        statsPopover = nil
    }
}
