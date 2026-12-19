import AppKit

/// Windows-style Properties dialog (General + Git tabs).
final class PropertiesWindow: GitWindowController {
    private let urls: [URL]
    private let nameField = NSTextField()
    private let readOnly = NSButton(checkboxWithTitle: "Read-only (locked)", target: nil, action: nil)
    private let hidden = NSButton(checkboxWithTitle: "Hidden", target: nil, action: nil)
    private let sizeLabel = NSTextField(labelWithString: "Calculating...")
    private let containsLabel = NSTextField(labelWithString: "")
    private var cancelled = false

    static func show(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        PropertiesWindow(urls: urls).present()
    }

    private init(urls: [URL]) {
        self.urls = urls
        let title = urls.count == 1 ? "\(FileItem.displayName(for: urls[0])) Properties" : "\(urls.count) items Properties"
        super.init(window: GitWindowController.makeWindow(title, size: NSSize(width: 420, height: 560), resizable: false))
        let tabs = NSTabView()
        let general = NSTabViewItem(identifier: "general")
        general.label = "General"
        general.view = buildGeneral()
        tabs.addTabViewItem(general)
        if urls.count == 1, let root = Git.repoRoot(for: urls[0]) {
            let g = NSTabViewItem(identifier: "git")
            g.label = "Git"
            g.view = buildGit(root: root)
            tabs.addTabViewItem(g)
        }
        let ok = ActionButton(title: "OK") { [weak self] in self?.apply(); self?.close() }
        ok.keyEquivalent = "\r"
        let cancel = ActionButton(title: "Cancel") { [weak self] in self?.close() }
        cancel.keyEquivalent = "\u{1b}"
        let apply = ActionButton(title: "Apply") { [weak self] in self?.apply() }
        let buttons = NSStackView(views: [NSView(), ok, cancel, apply])
        let v = NSView()
        for x in [tabs, buttons] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: v.topAnchor, constant: 10),
            tabs.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 10),
            tabs.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -10),
            tabs.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -10),
            buttons.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 10),
            buttons.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -10),
            buttons.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -12),
        ])
        window?.contentView = v
        computeSize()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func windowWillClose(_ notification: Notification) {
        cancelled = true
        super.windowWillClose(notification)
    }

    private func sep() -> NSView {
        let b = NSBox(); b.boxType = .separator; return b
    }

    private func row(_ k: String, _ v: NSView) -> [NSView] {
        let l = NSTextField(labelWithString: k)
        return [l, v]
    }
    private func val(_ s: String) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.isSelectable = true
        t.lineBreakMode = .byTruncatingMiddle
        t.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        return t
    }

    private func buildGeneral() -> NSView {
        let u = urls[0]
        let item = FileItem(url: u)
        let icon = NSImageView(image: urls.count == 1 ? (item.isFolder ? Icons.folder(32) : NSWorkspace.shared.icon(forFile: u.path)) : NSWorkspace.shared.icon(forFile: u.path))
        icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 32).isActive = true
        nameField.stringValue = urls.count == 1 ? item.name : "\(urls.count) items"
        nameField.isEditable = urls.count == 1
        nameField.widthAnchor.constraint(equalToConstant: 260).isActive = true
        var rows: [[NSView]] = [[icon, nameField], [sep(), NSGridCell.emptyContentView]]
        let fm = FileManager.default
        if urls.count == 1 {
            let attrs = (try? fm.attributesOfItem(atPath: u.path)) ?? [:]
            rows.append(row(item.isFolder ? "Type:" : "Type of file:", val(item.typeName + (item.ext.isEmpty || item.isFolder ? "" : " (.\(item.ext))"))))
            if !item.isFolder, let app = NSWorkspace.shared.urlForApplication(toOpen: u) {
                rows.append(row("Opens with:", val(fm.displayName(atPath: app.path))))
            }
            rows.append([sep(), NSGridCell.emptyContentView])
            rows.append(row("Location:", val(u.deletingLastPathComponent().path)))
            rows.append(row("Size:", sizeLabel))
            if item.isFolder { rows.append(row("Contains:", containsLabel)) }
            rows.append([sep(), NSGridCell.emptyContentView])
            if let d = attrs[.creationDate] as? Date { rows.append(row("Created:", val(Fmt.longDate.string(from: d)))) }
            if let d = attrs[.modificationDate] as? Date { rows.append(row("Modified:", val(Fmt.longDate.string(from: d)))) }
            if let d = try? u.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate { rows.append(row("Accessed:", val(Fmt.longDate.string(from: d)))) }
            rows.append([sep(), NSGridCell.emptyContentView])
            if let owner = attrs[.ownerAccountName] as? String, let perm = attrs[.posixPermissions] as? Int {
                rows.append(row("Owner:", val("\(owner) (\(String(perm, radix: 8)))")))
            }
            readOnly.state = (attrs[.immutable] as? Bool == true) ? .on : .off
            hidden.state = ((try? u.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true) ? .on : .off
            rows.append(row("Attributes:", readOnly))
            rows.append([NSGridCell.emptyContentView, hidden])
        } else {
            rows.append(row("Type:", val("Multiple types")))
            rows.append(row("Location:", val("All in \(u.deletingLastPathComponent().path)")))
            rows.append(row("Size:", sizeLabel))
            rows.append(row("Contains:", containsLabel))
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 10
        grid.columnSpacing = 14
        grid.column(at: 0).width = 90
        for i in 0..<grid.numberOfRows where rows[i].first is NSBox {
            grid.mergeCells(inHorizontalRange: NSRange(location: 0, length: 2), verticalRange: NSRange(location: i, length: 1))
        }
        let c = NSView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        c.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: c.topAnchor, constant: 14),
            grid.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 14),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: c.trailingAnchor, constant: -14),
        ])
        return c
    }

    private func buildGit(root: URL) -> NSView {
        let u = urls[0]
        let rel = Git.rel(u, root: root)
        let st = GitStatusCenter.shared.cached(root)?.status(for: u, isDir: u.isDirectoryOnDisk)
        let last = Git.run(["log", "-1", "--format=%H%n%an <%ae>%n%ad%n%s", "--date=local", "--", rel], in: root).out.components(separatedBy: "\n")
        var rows: [[NSView]] = [
            row("Repository:", val(root.path)),
            row("Branch:", val(Git.headDescription(root))),
            row("Status:", val(st?.label ?? "Unknown")),
            [sep(), NSGridCell.emptyContentView],
        ]
        if last.count >= 4 {
            rows += [row("Last commit:", val(String(last[0].prefix(12)))), row("Author:", val(last[1])), row("Date:", val(last[2])), row("Subject:", val(last[3]))]
        } else {
            rows.append(row("Last commit:", val("(none)")))
        }
        if let up = Git.upstream(root) { rows.append(row("Upstream:", val("\(up.remote)/\(up.branch)"))) }
        let remote = Git.run(["remote", "get-url", "origin"], in: root).out.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remote.isEmpty { rows.append(row("Remote URL:", val(remote))) }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 10
        grid.column(at: 0).width = 90
        for i in 0..<grid.numberOfRows where rows[i].first is NSBox {
            grid.mergeCells(inHorizontalRange: NSRange(location: 0, length: 2), verticalRange: NSRange(location: i, length: 1))
        }
        let logB = ActionButton(title: "Show log") { LogWindow.show(root: root, path: rel == "." ? nil : rel) }
        let c = NSView()
        for x in [grid, logB] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(x) }
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: c.topAnchor, constant: 14),
            grid.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 14),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: c.trailingAnchor, constant: -14),
            logB.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 16),
            logB.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
        ])
        return c
    }

    private func computeSize() {
        let urls = self.urls
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var bytes: Int64 = 0, alloc: Int64 = 0, files = 0, folders = 0
            var lastUpdate = Date()
            let keys: Set<URLResourceKey> = [.fileSizeKey, .totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
            func add(_ u: URL) {
                guard let v = try? u.resourceValues(forKeys: keys) else { return }
                if v.isDirectory == true && v.isSymbolicLink != true { folders += 1 } else { files += 1; bytes += Int64(v.fileSize ?? 0); alloc += Int64(v.totalFileAllocatedSize ?? 0) }
            }
            for u in urls {
                if u.isDirectoryOnDisk {
                    let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true })
                    while let x = e?.nextObject() as? URL {
                        if self?.cancelled ?? true { return }
                        add(x)
                        if Date().timeIntervalSince(lastUpdate) > 0.2 {
                            lastUpdate = Date()
                            let (b, a, f, d) = (bytes, alloc, files, folders)
                            DispatchQueue.main.async { self?.showSize(b, a, f, d, done: false) }
                        }
                    }
                } else { add(u) }
            }
            let (b, a, f, d) = (bytes, alloc, files, folders)
            DispatchQueue.main.async { self?.showSize(b, a, f, d, done: true) }
        }
    }

    private func showSize(_ b: Int64, _ a: Int64, _ f: Int, _ d: Int, done: Bool) {
        sizeLabel.stringValue = "\(Fmt.human(b)) (\(Fmt.bytes(b)))\nSize on disk: \(Fmt.human(a))" + (done ? "" : " …")
        sizeLabel.maximumNumberOfLines = 2
        containsLabel.stringValue = "\(f) Files, \(d) Folders"
    }

    private func apply() {
        guard urls.count == 1 else { return }
        var u = urls[0]
        let newName = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        if !newName.isEmpty && newName != u.lastPathComponent, let r = FileOps.shared.rename(u, to: newName, window: window) { u = r }
        try? FileManager.default.setAttributes([.immutable: readOnly.state == .on], ofItemAtPath: u.path)
        var rv = URLResourceValues()
        rv.isHidden = hidden.state == .on
        try? u.setResourceValues(rv)
    }
}
