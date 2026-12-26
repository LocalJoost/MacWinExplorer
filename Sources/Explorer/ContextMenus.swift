import AppKit

extension TabController {
    @objc func undo(_ sender: Any?) { undoFileOp(sender) }
    @objc func redo(_ sender: Any?) { redoFileOp(sender) }

    // MARK: - Right-click on Recycle Bin (Navigation Pane & items)

    func trashNavMenu() -> NSMenu {
        let m = NSMenu.make()
        m.add("Open", "arrow.up.forward.square") { [weak self] in self?.navigate(to: .trash) }
        m.add("Open in new tab", "plus.square.on.square") { [weak self] in self?.host?.addTab(.trash, activate: false) }
        m.add("Open in new window", "macwindow.badge.plus") { (NSApp.delegate as? AppDelegate)?.newWindow(.trash) }
        m.sep()
        m.add("Empty Recycle Bin", "trash.slash", color: NSColor(hex: 0xC4402B), enabled: TrashService.shared.canEmpty) { [weak self] in
            self?.emptyRecycleBin(nil)
        }
        m.sep()
        m.add("Properties", "wrench.and.screwdriver") { PropertiesWindow.show([TrashService.shared.homeTrashURL]) }
        return m
    }

    func trashItemMenu(_ sel: [FileItem]) -> NSMenu {
        let m = NSMenu.make()
        let urls = sel.map(\.url)
        m.add("Restore", "arrow.uturn.backward.circle") { [weak self] in self?.restoreURLs(urls) }
        m.sep()
        m.add("Cut", "scissors") { [weak self] in self?.cut(nil) }
        m.add("Copy", "doc.on.doc") { [weak self] in self?.copy(nil) }
        m.add("Copy as path", "link") {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(sel.map { "\"\($0.path)\"" }.joined(separator: "\n"), forType: .string)
        }
        m.sep()
        m.add("Delete permanently", "trash.slash", color: NSColor(hex: 0xC4402B)) { [weak self] in
            self?.deleteURLsPermanently(urls)
        }
        m.sep()
        m.add("Properties", "wrench.and.screwdriver") { PropertiesWindow.show(urls) }
        return m
    }

    // MARK: - Right-click on items

    func itemMenu(_ sel: [FileItem], fromNav: Bool = false, allowNavDelete: Bool = false) -> NSMenu {
        if location.isTrash && !fromNav { return trashItemMenu(sel) }
        let m = NSMenu.make()
        let single = sel.count == 1 ? sel[0] : nil
        let folders = sel.filter(\.isFolder)
        let ejectableVolume: URL? = {
            guard let f = single, VolumeOps.shared.isMountedVolume(f.url), VolumeOps.shared.isEjectable(f.url) else { return nil }
            return f.url
        }()

        m.add("Open", "arrow.up.forward.square") { [weak self] in
            if fromNav, let f = single { self?.navigate(to: .folder(f.url)) } else { self?.open(sel) }
        }
        if let f = single, f.isFolder {
            m.add("Open in new tab", "plus.square.on.square") { [weak self] in self?.open([f], newTab: true) }
            m.add("Open in new window", "macwindow.badge.plus") { [weak self] in self?.open([f], newWindow: true) }
        }
        if let vol = ejectableVolume {
            m.add("Eject", "eject", enabled: !VolumeOps.shared.isEjecting(vol)) { [weak self] in self?.ejectVolume(vol) }
        }
        if let f = single, !f.isFolder {
            let ow = m.sub("Open with", "square.grid.2x2")
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: f.url)
            let def = NSWorkspace.shared.urlForApplication(toOpen: f.url)
            for app in apps.prefix(20) {
                let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
                let i = ow.add(name + (app == def ? " (default)" : "")) {
                    Prefs.addRecent(f.url)
                    NSWorkspace.shared.open([f.url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                }
                let ic = NSWorkspace.shared.icon(forFile: app.path); ic.size = NSSize(width: 16, height: 16); i.image = ic
            }
            ow.sep()
            ow.add("Choose another app...") {
                let p = NSOpenPanel()
                p.directoryURL = URL(fileURLWithPath: "/Applications")
                p.allowedContentTypes = [.application]
                p.prompt = "Open"
                if p.runModal() == .OK, let app = p.url {
                    NSWorkspace.shared.open([f.url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                }
            }
        }
        if !folders.isEmpty && folders.count == sel.count {
            let allPinned = folders.allSatisfy { Prefs.isPinned($0.url) }
            m.add(allPinned ? "Unpin from Quick access" : "Pin to Quick access", allPinned ? "pin.slash" : "pin") {
                for f in folders where Prefs.isPinned(f.url) == allPinned { Prefs.togglePin(f.url) }
            }
        }
        m.sep()

        // TortoiseGit entries
        GitMenu.add(to: m, urls: sel.map(\.url), background: false, tab: self)
        m.sep()

        if !fromNav {
            m.add("Cut", "scissors") { [weak self] in self?.cut(nil) }
            m.add("Copy", "doc.on.doc") { [weak self] in self?.copy(nil) }
        } else if let f = single {
            m.add("Copy", "doc.on.doc") { FileOps.shared.setClipboard([f.url], cut: false) }
            m.add("Paste", "doc.on.clipboard", enabled: FileOps.shared.canPaste) { [weak self] in self?.pasteInto(f.url) }
        }
        if let f = single, f.isFolder, !fromNav {
            m.add("Paste", "doc.on.clipboard", enabled: FileOps.shared.canPaste) { [weak self] in self?.pasteInto(f.url) }
        }
        m.add("Copy as path", "link") {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(sel.map { "\"\($0.path)\"" }.joined(separator: "\n"), forType: .string)
        }
        let urls = sel.map(\.url)
        let canDelete = !urls.contains { VolumeOps.shared.isProtected($0) }
        if !fromNav {
            m.add("Create shortcut", "arrowshape.turn.up.right", enabled: single != nil) { [weak self] in
                if let s = single, let u = FileOps.shared.createShortcut(s.url) { self?.reload(selecting: [u], scroll: true) }
            }
            if canDelete {
                m.add("Delete", "trash") { [weak self] in self?.trashURLs(urls) }
                m.add("Delete permanently", "trash.slash", color: NSColor(hex: 0xC4402B)) { [weak self] in
                    self?.deleteURLsPermanently(urls)
                }
            }
            m.add("Rename", "character.cursor.ibeam", enabled: single != nil) { [weak self] in self?.renameSelected(nil) }
        } else if allowNavDelete, let f = single, canDelete {
            m.add("Delete", "trash") { [weak self] in self?.trashURLs([f.url]) }
            m.add("Delete permanently", "trash.slash", color: NSColor(hex: 0xC4402B)) { [weak self] in
                self?.deleteURLsPermanently([f.url])
            }
        }
        m.sep()
        m.add("Compress to ZIP file", "doc.zipper") { [weak self] in
            FileOps.shared.compress(sel.map(\.url)) { u in if let u { self?.reload(selecting: [u], scroll: true) } }
        }
        if let f = single, f.ext.lowercased() == "zip" {
            m.add("Extract All...", "arrow.up.bin") { [weak self] in
                FileOps.shared.extract(f.url) { u in if let u { self?.reload(selecting: [u], scroll: true) } }
            }
        }
        m.add("Share", "square.and.arrow.up") { [weak self] in
            guard let self, let v = self.view.window?.contentView else { return }
            let p = v.convert(self.view.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
            NSSharingServicePicker(items: sel.map(\.url)).show(relativeTo: NSRect(origin: p, size: NSSize(width: 1, height: 1)), of: v, preferredEdge: .maxY)
        }
        if let f = single, f.isFolder {
            m.add("Open in Terminal", "terminal") { openTerminal(at: f.url) }
            if let code = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") {
                m.add("Open with Code", "chevron.left.forwardslash.chevron.right") {
                    NSWorkspace.shared.open([f.url], withApplicationAt: code, configuration: NSWorkspace.OpenConfiguration())
                }
            }
        }
        if isSearch, let f = single {
            m.add("Open file location", "folder") { [weak self] in self?.navigate(to: .folder(f.url.deletingLastPathComponent()), select: f.url) }
        }
        m.sep()
        m.add("Properties", "wrench.and.screwdriver") { PropertiesWindow.show(sel.map(\.url)) }
        return m
    }

    // MARK: - Right-click on empty space

    func backgroundMenu() -> NSMenu {
        let m = NSMenu.make()
        let v = m.sub("View", "rectangle.grid.1x2")
        fillViewModes(v)
        let s = m.sub("Sort by", "arrow.up.arrow.down")
        fillSort(s)
        m.add("Refresh", "arrow.clockwise") { [weak self] in self?.refresh(nil) }
        if location.isTrash {
            m.sep()
            m.add("Empty Recycle Bin", "trash.slash", color: NSColor(hex: 0xC4402B), enabled: TrashService.shared.canEmpty) { [weak self] in
                self?.emptyRecycleBin(nil)
            }
            m.add("Restore all items", "arrow.uturn.backward.circle", enabled: !allItems.isEmpty && !trashPermissionDenied) { [weak self] in
                self?.restoreSelectedOrAll(nil)
            }
            m.sep()
            m.add("Properties", "wrench.and.screwdriver") { PropertiesWindow.show([TrashService.shared.homeTrashURL]) }
            return m
        }
        m.sep()
        m.add("Paste", "doc.on.clipboard", enabled: FileOps.shared.canPaste && currentFolder != nil) { [weak self] in self?.paste(nil) }
        if let u = FileOps.shared.undoName {
            m.add(u, "arrow.uturn.backward") { [weak self] in self?.undoFileOp(nil) }
        }
        m.sep()
        if let dir = location.folderURL {
            GitMenu.add(to: m, urls: [dir], background: true, tab: self)
            m.sep()
            m.add("Open in Terminal", "terminal") { openTerminal(at: dir) }
        }
        if currentFolder != nil {
            let n = m.sub("New", "plus.circle")
            fillNew(n)
        }
        m.sep()
        m.add("Properties", "wrench.and.screwdriver") { [weak self] in
            if let u = self?.location.folderURL { PropertiesWindow.show([u]) }
        }
        return m
    }

    // MARK: - Command bar menus

    func newMenu() -> NSMenu {
        let m = NSMenu.make()
        fillNew(m)
        return m
    }

    func fillNew(_ m: NSMenu) {
        let f = m.add("Folder") { [weak self] in self?.newFolder(nil) }
        f.image = Icons.folder(16)
        m.add("Shortcut", "arrowshape.turn.up.right") { [weak self] in
            let p = NSOpenPanel()
            p.canChooseDirectories = true
            p.prompt = "Create shortcut"
            guard let self, let dir = self.currentFolder, p.runModal() == .OK, let target = p.url else { return }
            let u = FileOps.shared.uniqueName(in: dir, base: target.lastPathComponent + " - Shortcut", ext: "") { " - Shortcut (\($0))" }
            try? FileManager.default.createSymbolicLink(at: u, withDestinationURL: target)
            self.reload(selecting: [u], scroll: true)
        }
        m.sep()
        m.add("Text Document", "doc.text") { [weak self] in self?.newFile(base: "New Text Document", ext: "txt", contents: Data()) }
        m.add("Markdown Document", "doc.richtext") { [weak self] in self?.newFile(base: "New Markdown Document", ext: "md", contents: Data()) }
        m.add("Rich Text Document", "doc.richtext") { [weak self] in
            self?.newFile(base: "New Rich Text Document", ext: "rtf", contents: Data("{\\rtf1\\ansi\\deff0 }".utf8))
        }
        m.add("Compressed (zipped) Folder", "doc.zipper") { [weak self] in
            var d = Data([0x50, 0x4B, 0x05, 0x06]); d.append(Data(count: 18))
            self?.newFile(base: "New Compressed (zipped) Folder", ext: "zip", contents: d)
        }
    }

    func sortMenu() -> NSMenu {
        let m = NSMenu.make()
        fillSort(m)
        return m
    }

    func fillSort(_ m: NSMenu) {
        let keys: [SortKey] = (isSearch || isTrash) ? [.name, .date, .type, .size, .folder] : [.name, .date, .type, .size]
        for k in keys {
            let title = (k == .folder && isTrash) ? "Original Location" : k.title
            m.add(title, state: Prefs.sortKey == k) { Prefs.sortKey = k }
        }
        m.sep()
        m.add("Ascending", "arrow.up", state: Prefs.sortAscending) { Prefs.sortAscending = true }
        m.add("Descending", "arrow.down", state: !Prefs.sortAscending) { Prefs.sortAscending = false }
    }

    func viewMenu() -> NSMenu {
        let m = NSMenu.make()
        fillViewModes(m)
        m.sep()
        m.add("Compact view", "rectangle.compress.vertical", state: Prefs.compact) { Prefs.compact.toggle() }
        let show = m.sub("Show", "eye")
        show.add("Navigation pane", "sidebar.left", state: Prefs.showNavPane) { Prefs.showNavPane.toggle() }
        show.add("Details pane", "sidebar.right", state: Prefs.rightPane == .details) { Prefs.rightPane = Prefs.rightPane == .details ? .none : .details }
        show.add("Preview pane", "eye", state: Prefs.rightPane == .preview) { Prefs.rightPane = Prefs.rightPane == .preview ? .none : .preview }
        show.sep()
        show.add("File name extensions", "textformat", state: Prefs.showExtensions) { Prefs.showExtensions.toggle() }
        show.add("Hidden items", "eye.slash", state: Prefs.showHidden) { Prefs.showHidden.toggle() }
        show.add("Git status overlays", "checkmark.circle", state: Prefs.showOverlays) { Prefs.showOverlays.toggle() }
        show.add("Mac window buttons", "circle.circle", state: Prefs.macWindowButtons) { Prefs.macWindowButtons.toggle() }
        return m
    }

    func fillViewModes(_ m: NSMenu) {
        let keys = ["Ctrl+Shift+1", "Ctrl+Shift+2", "Ctrl+Shift+3", "Ctrl+Shift+4", "Ctrl+Shift+5", "Ctrl+Shift+6", "Ctrl+Shift+7"]
        for (i, mode) in ViewMode.allCases.enumerated() {
            let item = m.add(mode.title, mode.symbol, state: Prefs.viewMode == mode) { [weak self] in self?.setViewMode(mode) }
            item.toolTip = keys[i]
        }
    }

    func filterMenu() -> NSMenu {
        let m = NSMenu.make()
        var exts: [String: Int] = [:]
        var hasFolders = false
        for it in allItems { if it.isFolder { hasFolders = true } else { exts[it.ext.lowercased(), default: 0] += 1 } }
        m.add("Clear filter", "xmark.circle", enabled: true) { [weak self] in self?.setFilter(nil) }
        m.sep()
        if hasFolders { m.add("File folder", state: currentFilter == "folder") { [weak self] in self?.setFilter("folder") } }
        for (e, n) in exts.sorted(by: { $0.key < $1.key }) {
            m.add(e.isEmpty ? "(no extension) (\(n))" : ".\(e) (\(n))", state: currentFilter == e) { [weak self] in self?.setFilter(e) }
        }
        return m
    }

    func moreMenu() -> NSMenu {
        let m = NSMenu.make()
        m.add(FileOps.shared.undoName ?? "Undo", "arrow.uturn.backward", enabled: FileOps.shared.undoName != nil) { [weak self] in self?.undoFileOp(nil) }
        m.add("Redo", "arrow.uturn.forward", enabled: FileOps.shared.redoName != nil) { [weak self] in self?.redoFileOp(nil) }
        m.sep()
        let pinTarget = selectedItems.first(where: \.isFolder)?.url ?? currentFolder
        m.add(pinTarget.map { Prefs.isPinned($0) } == true ? "Unpin from Quick access" : "Pin to Quick access", "pin", enabled: pinTarget != nil) {
            if let p = pinTarget { Prefs.togglePin(p) }
        }
        m.add("Copy as path", "link") { [weak self] in self?.copyAsPath(nil) }
        m.sep()
        m.add("Select all", "checklist") { [weak self] in self?.selectAll(nil) }
        m.add("Select none", "square") { [weak self] in self?.selectNone(nil) }
        m.add("Invert selection", "arrow.left.arrow.right.square") { [weak self] in self?.invertSelection(nil) }
        m.sep()
        m.add("Open in Terminal", "terminal", enabled: currentFolder != nil) { [weak self] in self?.openTerminalHere(nil) }
        m.add("Properties", "wrench.and.screwdriver") { [weak self] in self?.showProperties(nil) }
        return m
    }
}
