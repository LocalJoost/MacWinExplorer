import AppKit

// When git/ssh call us as an askpass helper, show a password prompt and exit.
let env = ProcessInfo.processInfo.environment
if env["EXPLORER_ASKPASS"] == "1" {
    let prompt = CommandLine.arguments.dropFirst().joined(separator: " ")
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.activate(ignoringOtherApps: true)
    let a = NSAlert()
    let isSudo = env["SUDO_ASKPASS"] != nil && (prompt.isEmpty || prompt.lowercased().hasPrefix("password:") || prompt.lowercased().contains("sudo"))
    a.messageText = isSudo ? "Administrator password required" : "Git authentication"
    a.informativeText = isSudo ? "An installer needs administrator rights. Enter your Mac password:" : (prompt.isEmpty ? "Enter password:" : prompt)
    // Hosts that never accept account passwords: ask for a token instead.
    let tokenHosts = ["github.com", "gitlab.com", "bitbucket.org", "dev.azure.com", "visualstudio.com"]
    if !isSudo, prompt.lowercased().hasPrefix("password for 'https://"), let host = tokenHosts.first(where: { prompt.lowercased().contains($0) }) {
        a.messageText = "Personal access token"
        a.informativeText = "Paste your personal access token for \(host):"
    }
    let lower = prompt.lowercased()
    let secret = !(lower.contains("username") || lower.contains("(yes/no") || lower.contains("yes/no/"))
    let field: NSTextField = secret ? NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24)) : NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    a.accessoryView = field
    a.addButton(withTitle: "OK")
    a.addButton(withTitle: "Cancel")
    a.window.initialFirstResponder = field
    let r = a.runModal()
    if r == .alertFirstButtonReturn {
        print(field.stringValue)
        exit(0)
    }
    exit(1)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var windows: [ExplorerWindowController] = []
    private var gitMenu = NSMenu(title: "Git")

    var activeTab: TabController? {
        (NSApp.keyWindow as? ExplorerWindow)?.explorer?.activeTab ?? (NSApp.mainWindow as? ExplorerWindow)?.explorer?.activeTab ?? windows.last?.activeTab
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = GitStatusCenter.shared
        _ = TrashService.shared
        buildMenu()
        let cliPaths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
        if !cliPaths.isEmpty { self.application(NSApp, open: cliPaths.map { URL(fileURLWithPath: $0) }) }
        DispatchQueue.main.async {
            if self.windows.isEmpty { self.newWindow(.home) }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        for u in urls {
            if u.isDirectoryOnDisk && !NSWorkspace.shared.isFilePackage(atPath: u.path) {
                newWindow(.folder(u))
            } else {
                newWindow(.folder(u.deletingLastPathComponent()), select: u)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newWindow(.home) }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @discardableResult
    func newWindow(_ loc: Location, select: URL? = nil) -> ExplorerWindowController {
        let w = ExplorerWindowController(location: loc)
        if let prev = windows.last?.window {
            w.window?.setFrame(prev.frame.offsetBy(dx: 26, dy: -26), display: false)
        }
        windows.append(w)
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        if let select { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { w.activeTab?.browser?.select([select.standardizedFileURL], scroll: true) } }
        return w
    }

    func windowClosed(_ w: ExplorerWindowController) {
        windows.removeAll { $0 === w }
    }

    @objc func newWindowAction(_ sender: Any?) {
        newWindow(activeTab?.location ?? .home)
    }

    @objc func showAbout(_ sender: Any?) {
        let urlString = "https://github.com/LocalJoost/MacWinExplorer"
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let credits = NSAttributedString(
            string: urlString,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .paragraphStyle: style,
                .link: URL(string: urlString)!,
            ]
        )
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    // MARK: Menu

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Explorer", action: #selector(showAbout(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let svc = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        svc.submenu = NSMenu()
        NSApp.servicesMenu = svc.submenu
        appMenu.addItem(svc)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Explorer", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let ho = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        ho.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Explorer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        func item(_ m: NSMenu, _ t: String, _ a: Selector?, _ k: String = "", _ mods: NSEvent.ModifierFlags = [.command], tag: Int = 0) {
            let i = m.addItem(withTitle: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            i.tag = tag
        }

        let file = NSMenu(title: "File")
        item(file, "New Window", #selector(newWindowAction(_:)), "n")
        item(file, "New Tab", #selector(ExplorerWindowController.newTab(_:)), "t")
        item(file, "New Folder", #selector(TabController.newFolder(_:)), "n", [.command, .shift])
        file.addItem(.separator())
        item(file, "Eject", #selector(TabController.ejectSelected(_:)), "")
        item(file, "Empty Recycle Bin...", #selector(TabController.emptyRecycleBin(_:)), "\u{8}", [.command, .shift])
        file.addItem(.separator())
        item(file, "Open in Terminal", #selector(TabController.openTerminalHere(_:)), "")
        item(file, "Properties", #selector(TabController.showProperties(_:)), "i")
        file.addItem(.separator())
        item(file, "Close Tab", #selector(ExplorerWindowController.closeActiveTab(_:)), "w")
        item(file, "Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift])
        addTop(main, file)

        let edit = NSMenu(title: "Edit")
        item(edit, "Undo", #selector(TabController.undo(_:)), "z")
        item(edit, "Redo", #selector(TabController.redo(_:)), "z", [.command, .shift])
        edit.addItem(.separator())
        item(edit, "Cut", #selector(NSText.cut(_:)), "x")
        item(edit, "Copy", #selector(NSText.copy(_:)), "c")
        item(edit, "Paste", #selector(NSText.paste(_:)), "v")
        item(edit, "Copy as path", #selector(TabController.copyAsPath(_:)), "c", [.command, .shift])
        item(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        item(edit, "Invert Selection", #selector(TabController.invertSelection(_:)), "")
        edit.addItem(.separator())
        item(edit, "Rename", #selector(TabController.renameSelected(_:)), "")
        item(edit, "Delete", #selector(TabController.delete(_:)), "\u{8}")
        item(edit, "Delete Permanently", #selector(TabController.deletePermanently(_:)), "\u{8}", [.command, .option])
        edit.addItem(.separator())
        item(edit, "Search", #selector(TabController.focusSearch(_:)), "f")
        item(edit, "Edit Address", #selector(TabController.focusAddress(_:)), "l")
        addTop(main, edit)

        let view = NSMenu(title: "View")
        for (i, m) in ViewMode.allCases.enumerated() {
            item(view, m.title, #selector(TabController.setViewModeFromMenu(_:)), "\(i + 1)", [.command, .shift], tag: m.rawValue)
        }
        view.addItem(.separator())
        item(view, "Compact View", #selector(TabController.toggleCompact(_:)))
        item(view, "Navigation Pane", #selector(TabController.toggleNavPane(_:)))
        item(view, "Preview Pane", #selector(TabController.togglePreviewPane(_:)), "p", [.option])
        item(view, "Details Pane", #selector(TabController.toggleDetailsPane(_:)), "p", [.option, .shift])
        view.addItem(.separator())
        item(view, "File Name Extensions", #selector(TabController.toggleExtensions(_:)))
        item(view, "Hidden Items", #selector(TabController.toggleHidden(_:)), ".", [.command, .shift])
        item(view, "Git Status Overlays", #selector(TabController.toggleOverlays(_:)))
        item(view, "Mac Window Buttons", #selector(TabController.toggleMacWindowButtons(_:)))
        view.addItem(.separator())
        item(view, "Refresh", #selector(TabController.refresh(_:)), "r")
        item(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        addTop(main, view)

        let go = NSMenu(title: "Go")
        item(go, "Back", #selector(TabController.goBack(_:)), "[")
        item(go, "Forward", #selector(TabController.goForward(_:)), "]")
        item(go, "Up", #selector(TabController.goUp(_:)), String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)))
        go.addItem(.separator())
        item(go, "Home", #selector(TabController.goHome(_:)), "h", [.command, .shift])
        item(go, "This PC", #selector(TabController.goThisPC(_:)), "c", [.command, .option])
        item(go, "Recycle Bin", #selector(TabController.goTrash(_:)), "")
        let h = FileManager.default.homeDirectoryForCurrentUser
        for (n, k) in [("Desktop", "d"), ("Documents", "o"), ("Downloads", "l"), ("Pictures", ""), ("Music", ""), ("Movies", "")] {
            let i = go.addItem(withTitle: n, action: #selector(TabController.goFolder(_:)), keyEquivalent: k)
            i.keyEquivalentModifierMask = [.command, .shift]
            i.representedObject = h.appendingPathComponent(n).path
        }
        addTop(main, go)

        gitMenu.delegate = self
        gitMenu.autoenablesItems = false
        addTop(main, gitMenu)

        let win = NSMenu(title: "Window")
        item(win, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        item(win, "Zoom", #selector(NSWindow.performZoom(_:)))
        win.addItem(.separator())
        item(win, "Next Tab", #selector(ExplorerWindowController.nextTab(_:)), "}", [.command, .shift])
        item(win, "Previous Tab", #selector(ExplorerWindowController.previousTab(_:)), "{", [.command, .shift])
        win.addItem(.separator())
        item(win, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        addTop(main, win)
        NSApp.windowsMenu = win

        NSApp.mainMenu = main
    }

    private func addTop(_ main: NSMenu, _ m: NSMenu) {
        let i = NSMenuItem(title: m.title, action: nil, keyEquivalent: "")
        i.submenu = m
        main.addItem(i)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === gitMenu else { return }
        menu.removeAllItems()
        guard let tab = activeTab, let dir = tab.location.folderURL else {
            menu.add("Open a folder to use Git", enabled: false, nil)
            return
        }
        let sel = tab.selectedItems
        GitMenu.add(to: menu, urls: sel.isEmpty ? [dir] : sel.map(\.url), background: sel.isEmpty, tab: tab)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
