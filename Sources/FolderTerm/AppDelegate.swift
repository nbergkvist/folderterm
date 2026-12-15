import AppKit
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    var main: MainWindowController!
    private var hotKey: GlobalHotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        ShellIntegration.install()
        NSApp.mainMenu = buildMenu()
        main = MainWindowController()
        main.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)

        // ⇧⌘Space: hide/show from anywhere.
        hotKey = GlobalHotKey(keyCode: kVK_Space, modifiers: cmdKey | shiftKey) { [weak self] in
            self?.toggleVisibility()
        }
        if hotKey == nil {
            let a = NSAlert()
            a.messageText = "⇧⌘Space is already in use"
            a.informativeText = "Another app or a macOS shortcut owns ⇧⌘Space, so FolderTerm's hide/show hotkey is off. Free it in System Settings → Keyboard → Keyboard Shortcuts and relaunch FolderTerm."
            a.runModal()
        }
    }

    @objc func toggleVisibility() {
        let visible = main.window?.isVisible == true && !NSApp.isHidden
        if NSApp.isActive && visible {
            NSApp.hide(nil)
        } else {
            NSApp.unhide(nil)
            main.showWindow(nil)
            main.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        main.showWindow(nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        main.saveEverything()
    }

    // Also save when the session is ending (logout / restart) in case we are killed quickly afterwards.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        main.saveEverything()
        return .terminateNow
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Menu

    private func buildMenu() -> NSMenu {
        let bar = NSMenu()

        func menu(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            top.submenu = m
            bar.addItem(top)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.tag = tag
            return i
        }
        let mwc = MainWindowController.self
        _ = mwc

        menu("FolderTerm", [
            item("About FolderTerm", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Hide FolderTerm", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Settings…", #selector(showSettings), ","),
            item("Notify About New Review Requests", #selector(toggleReviewNotifications)),
            .separator(),
            item("Quit FolderTerm", #selector(NSApplication.terminate(_:)), "q"),
        ])

        menu("Shell", [
            item("New Tab", #selector(newTab), "t"),
            item("New Folder…", #selector(newFolder), "n"),
            item("Go to Project or Tab…", #selector(showQuickSwitcher), "p"),
            .separator(),
            item("Rename Tab…", #selector(renameTab), "r", [.command, .shift]),
            item("Start/Stop Dev Server", #selector(toggleDevServer), "r", [.command, .option]),
            item("Close Tab", #selector(closeTab), "w"),
            item("Close Project…", #selector(closeFolder), "w", [.command, .shift]),
        ])

        let findItems: [NSMenuItem] = [
            item("Find…", #selector(NSResponder.performTextFinderAction(_:)), "f", tag: NSTextFinder.Action.showFindInterface.rawValue),
            item("Find Next", #selector(NSResponder.performTextFinderAction(_:)), "g", tag: NSTextFinder.Action.nextMatch.rawValue),
            item("Find Previous", #selector(NSResponder.performTextFinderAction(_:)), "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue),
        ]
        menu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
        ] + findItems + [
            .separator(),
            item("Clear Buffer", #selector(clearBuffer), "k"),
        ])

        menu("View", [
            item("Bigger", #selector(biggerFont), "+"),
            item("Bigger", #selector(biggerFont), "="),
            item("Smaller", #selector(smallerFont), "-"),
            item("Actual Size", #selector(resetFont), "0"),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        // hide the duplicate "=" variant
        if let v = bar.items.last?.submenu { v.items[1].isHidden = true; v.items[1].allowsKeyEquivalentWhenHidden = true }

        menu("Devices", [
            item("Shut Down All iOS Simulators", #selector(shutDownIOSSimulators), "i", [.command, .option]),
            item("Stop All Android Emulators", #selector(stopAndroidEmulators), "a", [.command, .option]),
            .separator(),
            item("Close All Simulators & Emulators", #selector(closeAllDevices), "k", [.command, .option]),
        ])

        var windowItems: [NSMenuItem] = [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Show Main Window", #selector(showMain), "1", [.command, .shift]),
            item("Hide/Show FolderTerm (⇧⌘Space)", #selector(toggleVisibility)),
            .separator(),
            item("Next Tab", #selector(nextTab), "]", [.command, .shift]),
            item("Previous Tab", #selector(previousTab), "[", [.command, .shift]),
            item("Next Tab", #selector(nextTab), "\t", [.control]),
            item("Previous Tab", #selector(previousTab), "\t", [.control, .shift]),
            item("Next Folder", #selector(nextFolder), String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .option]),
            item("Previous Folder", #selector(previousFolder), String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .option]),
            .separator(),
        ]
        for n in 1...9 {
            windowItems.append(item(n == 9 ? "Last Tab" : "Tab \(n)", #selector(selectTabByNumber(_:)), "\(n)", tag: n))
        }
        windowItems.append(.separator())
        for n in 1...9 {
            windowItems.append(item("Folder \(n)", #selector(selectFolderByNumber(_:)), "\(n)", [.command, .control], tag: n))
        }
        menu("Window", windowItems)
        // Ctrl-Tab variants work but don't need to clutter the menu.
        if let w = bar.items.last?.submenu {
            for i in w.items where i.keyEquivalent == "\t" { i.isHidden = true; i.allowsKeyEquivalentWhenHidden = true }
            NSApp.windowsMenu = w
        }
        return bar
    }

    // Forwarders (menu items target the first responder chain; the app delegate is at the end of it).
    @objc func newTab() { main.newTab() }
    @objc func newFolder() { main.newFolder() }
    @objc func renameTab() { main.renameCurrentTab() }
    @objc func closeTab() { main.closeCurrentTab() }
    @objc func closeFolder() { main.closeCurrentFolder() }
    @objc func clearBuffer() { main.clearBuffer() }
    @objc func biggerFont() { main.biggerFont() }
    @objc func smallerFont() { main.smallerFont() }
    @objc func resetFont() { main.resetFont() }
    @objc func nextTab() { main.nextTab() }
    @objc func previousTab() { main.previousTab() }
    @objc func nextFolder() { main.nextFolder() }
    @objc func previousFolder() { main.previousFolder() }
    @objc func selectTabByNumber(_ s: NSMenuItem) { main.selectTabByNumber(s) }
    @objc func selectFolderByNumber(_ s: NSMenuItem) { main.selectFolderByNumber(s) }
    @objc func showMain() { main.showWindow(nil) }
    @objc func toggleDevServer() { main.toggleDevServer() }
    @objc func shutDownIOSSimulators() { main.shutDownIOSSimulators() }
    @objc func stopAndroidEmulators() { main.stopAndroidEmulators() }
    @objc func closeAllDevices() { main.closeAllDevices() }
    @objc func toggleReviewNotifications() { main.toggleReviewNotifications() }
    @objc func showSettings() { main.showSettings() }
    @objc func showQuickSwitcher() { main.showQuickSwitcher() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleReviewNotifications) {
            item.state = main?.notifyReviewRequests == true ? .on : .off
        }
        return true
    }
}
