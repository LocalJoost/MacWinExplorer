import AppKit

// MARK: - Change list (commit / revert / add / status)

final class ChangeListView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let root: URL
    var entries: [ChangeEntry] = [] { didSet { table.reloadData(); onChange?() } }
    var onChange: (() -> Void)?
    var showCheckboxes = true
    private let table = NSTableView()

    init(root: URL) {
        self.root = root
        super.init(frame: .zero)
        let sv = NSScrollView()
        sv.documentView = table
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        sv.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sv)
        NSLayoutConstraint.activate([
            sv.topAnchor.constraint(equalTo: topAnchor), sv.bottomAnchor.constraint(equalTo: bottomAnchor),
            sv.leadingAnchor.constraint(equalTo: leadingAnchor), sv.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        for (id, title, w) in [("check", "", 24.0), ("path", "Path", 380.0), ("ext", "Extension", 70.0), ("status", "Status", 90.0), ("add", "Lines added", 80.0), ("del", "Lines removed", 90.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = w
            if id == "check" { c.maxWidth = 24; c.minWidth = 24 }
            table.addTableColumn(c)
        }
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.rowHeight = 20
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(diffClicked)
        table.menu = NSMenu()
        table.menu?.delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func setCheckboxColumnVisible(_ v: Bool) {
        showCheckboxes = v
        table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("check"))?.isHidden = !v
    }

    var checked: [ChangeEntry] { entries.filter(\.checked) }
    func setAll(_ on: Bool) { for i in entries.indices { entries[i].checked = on } }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = entries[row]
        let id = tableColumn?.identifier.rawValue ?? ""
        if id == "check" {
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggled(_:)))
            b.tag = row
            b.state = e.checked ? .on : .off
            return b
        }
        let l = NSTextField(labelWithString: "")
        l.font = Theme.font
        l.lineBreakMode = .byTruncatingMiddle
        switch id {
        case "path":
            l.stringValue = e.origPath.map { "\($0) → \(e.path)" } ?? e.path
            l.textColor = color(e.status)
        case "ext": l.stringValue = (e.path as NSString).pathExtension.isEmpty ? "" : "." + (e.path as NSString).pathExtension
        case "status": l.stringValue = e.statusText; l.textColor = color(e.status)
        case "add": l.stringValue = e.added.map(String.init) ?? ""; l.alignment = .right
        case "del": l.stringValue = e.removed.map(String.init) ?? ""; l.alignment = .right
        default: break
        }
        return l
    }

    private func color(_ s: GitStatus) -> NSColor {
        switch s {
        case .modified: return NSColor(hex: 0x1F5FBF)
        case .added: return NSColor(hex: 0x8E2BBD)
        case .deleted: return NSColor(hex: 0xA0522D)
        case .conflicted: return .systemRed
        default: return .labelColor
        }
    }

    @objc private func toggled(_ b: NSButton) {
        guard b.tag < entries.count else { return }
        var sel = table.selectedRowIndexes
        if !sel.contains(b.tag) { sel = [b.tag] }
        for i in sel where i < entries.count { entries[i].checked = b.state == .on }
    }

    @objc private func diffClicked() {
        let row = table.clickedRow
        guard row >= 0, row < entries.count else { return }
        diff(entries[row])
    }

    func diff(_ e: ChangeEntry) {
        if e.status == .deleted || e.code.first == "D" {
            DiffWindow.show(root: root, rel: e.path, leftRev: "HEAD", rightRev: nil, rightIsWorking: false, rightEmpty: true)
        } else {
            DiffWindow.show(root: root, rel: e.path, leftRev: e.status == .unversioned || e.status == .added ? nil : "HEAD", leftPath: e.origPath, rightRev: nil, rightIsWorking: true)
        }
    }

    var selectedEntries: [ChangeEntry] { table.selectedRowIndexes.compactMap { $0 < entries.count ? entries[$0] : nil } }
}

extension ChangeListView: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        var sel = selectedEntries
        if table.clickedRow >= 0, !table.selectedRowIndexes.contains(table.clickedRow) { sel = [entries[table.clickedRow]] }
        guard let first = sel.first else { return }
        menu.add("Compare with base", "rectangle.split.2x1") { [weak self] in self?.diff(first) }
        menu.add("Open", "arrow.up.forward.square") { [weak self] in
            guard let self else { return }
            for e in sel { NSWorkspace.shared.open(self.root.appendingPathComponent(e.path)) }
        }
        menu.add("Show in Explorer", "folder") { [weak self] in
            guard let self else { return }
            let u = self.root.appendingPathComponent(first.path)
            (NSApp.delegate as? AppDelegate)?.newWindow(.folder(u.deletingLastPathComponent()), select: u)
        }
        menu.add("Copy paths", "link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(sel.map(\.path).joined(separator: "\n"), forType: .string)
        }
        menu.sep()
        menu.add("Check", "checkmark.square") { [weak self] in self?.setChecked(sel, true) }
        menu.add("Uncheck", "square") { [weak self] in self?.setChecked(sel, false) }
    }
    private func setChecked(_ sel: [ChangeEntry], _ on: Bool) {
        let paths = Set(sel.map(\.path))
        for i in entries.indices where paths.contains(entries[i].path) { entries[i].checked = on }
    }
}

// MARK: - Commit dialog

final class CommitWindow: GitWindowController, NSTextViewDelegate {
    private let root: URL
    private let pathspecs: [String]
    private let message = NSTextView()
    private let list: ChangeListView
    private let amend = NSButton(checkboxWithTitle: "Amend Last Commit", target: nil, action: nil)
    private let showUnversioned = NSButton(checkboxWithTitle: "Show Unversioned Files", target: nil, action: nil)
    private let selectAll = NSButton(checkboxWithTitle: "Select/Deselect All", target: nil, action: nil)
    private let countLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private var savedMessage = ""

    static func show(root: URL, pathspecs: [String]) {
        CommitWindow(root: root, pathspecs: pathspecs).present()
    }

    private init(root: URL, pathspecs: [String]) {
        self.root = root
        self.pathspecs = pathspecs.filter { $0 != "." }
        list = ChangeListView(root: root)
        super.init(window: GitWindowController.makeWindow("\(root.lastPathComponent) - Commit - TortoiseGit", size: NSSize(width: 820, height: 640)))
        let v = NSView()
        let branch = NSTextField(labelWithString: "Commit to: \(Git.headDescription(root))")
        branch.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let msgLabel = NSTextField(labelWithString: "Message:")
        let msgScroll = NSScrollView()
        msgScroll.documentView = message
        msgScroll.hasVerticalScroller = true
        msgScroll.borderType = .bezelBorder
        message.isRichText = false
        message.font = Theme.mono
        message.isAutomaticQuoteSubstitutionEnabled = false
        message.isAutomaticDashSubstitutionEnabled = false
        message.isContinuousSpellCheckingEnabled = true
        message.autoresizingMask = [.width]
        message.isVerticallyResizable = true
        message.textContainer?.widthTracksTextView = true
        message.delegate = self
        let changes = NSTextField(labelWithString: "Changes made (double-click on file for diff):")
        amend.target = self; amend.action = #selector(amendToggled)
        showUnversioned.target = self; showUnversioned.action = #selector(reload)
        selectAll.target = self; selectAll.action = #selector(selectAllToggled)
        selectAll.allowsMixedState = true
        list.onChange = { [weak self] in self?.updateCount() }
        let commitBtn = ActionButton(title: "Commit") { [weak self] in self?.doCommit(push: false) }
        commitBtn.keyEquivalent = "\r"
        commitBtn.keyEquivalentModifierMask = [.command]
        let commitPush = ActionButton(title: "Commit & Push") { [weak self] in self?.doCommit(push: true) }
        let cancel = ActionButton(title: "Cancel") { [weak self] in self?.close() }
        cancel.keyEquivalent = "\u{1b}"
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        let bottom = NSStackView(views: [showUnversioned, selectAll, countLabel, spinner, NSView(), commitBtn, commitPush, cancel])
        bottom.spacing = 10
        for x in [branch, msgLabel, msgScroll, amend, changes, list, bottom] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            branch.topAnchor.constraint(equalTo: v.topAnchor, constant: 14),
            branch.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 14),
            msgLabel.topAnchor.constraint(equalTo: branch.bottomAnchor, constant: 10),
            msgLabel.leadingAnchor.constraint(equalTo: branch.leadingAnchor),
            msgScroll.topAnchor.constraint(equalTo: msgLabel.bottomAnchor, constant: 4),
            msgScroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 14),
            msgScroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -14),
            msgScroll.heightAnchor.constraint(equalToConstant: 150),
            amend.topAnchor.constraint(equalTo: msgScroll.bottomAnchor, constant: 6),
            amend.leadingAnchor.constraint(equalTo: msgScroll.leadingAnchor),
            changes.topAnchor.constraint(equalTo: amend.bottomAnchor, constant: 10),
            changes.leadingAnchor.constraint(equalTo: msgScroll.leadingAnchor),
            list.topAnchor.constraint(equalTo: changes.bottomAnchor, constant: 4),
            list.leadingAnchor.constraint(equalTo: msgScroll.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: msgScroll.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -10),
            bottom.leadingAnchor.constraint(equalTo: msgScroll.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: msgScroll.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
        ])
        window?.contentView = v
        window?.initialFirstResponder = message
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func reload() {
        spinner.startAnimation(nil)
        let includeU = showUnversioned.state == .on
        let previouslyChecked = Set(list.entries.filter(\.checked).map(\.path))
        let hadEntries = !list.entries.isEmpty
        let previousPaths = Set(list.entries.map(\.path))
        let specs = pathspecs
        let root = self.root
        DispatchQueue.global(qos: .userInitiated).async {
            var e = GitChanges.load(root: root, pathspecs: specs, includeUntracked: true)
            let explicitlySelected = Set(specs)
            let previouslyKnown = previousPaths
            for i in e.indices {
                if hadEntries && previouslyKnown.contains(e[i].path) { e[i].checked = previouslyChecked.contains(e[i].path) }
                else { e[i].checked = e[i].status != .unversioned || explicitlySelected.contains(e[i].path) }
            }
            if !includeU { e.removeAll { $0.status == .unversioned && !explicitlySelected.contains($0.path) } }
            DispatchQueue.main.async {
                self.spinner.stopAnimation(nil)
                self.list.entries = e
            }
        }
    }

    private func updateCount() {
        let c = list.checked.count, t = list.entries.count
        countLabel.stringValue = "\(c) files selected, \(t) files total"
        selectAll.state = c == 0 ? .off : (c == t ? .on : .mixed)
    }

    @objc private func selectAllToggled() {
        list.setAll(selectAll.state != .off)
        if selectAll.state == .mixed { selectAll.state = .on; list.setAll(true) }
    }

    @objc private func amendToggled() {
        if amend.state == .on {
            savedMessage = message.string
            if message.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                message.string = Git.run(["log", "-1", "--format=%B"], in: root).out.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else if !savedMessage.isEmpty || true {
            message.string = savedMessage
        }
    }

    private func doCommit(push: Bool) {
        let msg = message.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let isAmend = amend.state == .on
        let files = list.checked
        if msg.isEmpty {
            Form.info("Commit", "The commit message is empty. Please enter a commit message.")
            return
        }
        if files.isEmpty && !isAmend {
            Form.info("Commit", "Nothing to commit. Select at least one file.")
            return
        }
        let msgFile = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-commit-\(UUID().uuidString).txt")
        try? msg.write(to: msgFile, atomically: true, encoding: .utf8)
        var steps: [[String]] = []
        let untracked = files.filter { $0.status == .unversioned }.map(\.path)
        if !untracked.isEmpty { steps.append(["add", "--"] + untracked) }
        var paths: [String] = []
        for f in files { paths.append(f.path); if let o = f.origPath { paths.append(o) } }
        var commit = ["commit", "-F", msgFile.path]
        if isAmend { commit.append("--amend") }
        if !paths.isEmpty { commit += ["--only", "--"] + paths }
        steps.append(commit)
        let root = self.root
        close()
        let buttons: [(String, () -> Void)] = push ? [] : [("Push", { GitUI.push(root) })]
        if push {
            let up = Git.upstream(root)
            var p = ["push", "--progress", "-v"]
            if let up { p += [up.remote, "HEAD:refs/heads/\(up.branch)"] }
            else if let b = Git.currentBranch(root), Git.remotes(root).contains("origin") { p += ["--set-upstream", "origin", b] }
            steps.append(p)
        }
        GitProgressWindow.run(isAmend ? "Commit (amend)" : "Commit", root: root, steps: steps, successButtons: buttons) {
            try? FileManager.default.removeItem(at: msgFile)
        }
    }
}

// MARK: - Generic change list dialog (Revert / Add / Resolve / Check for modifications)

final class ChangeListWindow: GitWindowController {
    enum Mode { case status, revert, add, resolve }
    private let root: URL
    private let pathspecs: [String]
    private let mode: Mode
    private let list: ChangeListView
    private let done: (() -> Void)?

    static func show(root: URL, pathspecs: [String], mode: Mode, done: (() -> Void)?) {
        ChangeListWindow(root: root, pathspecs: pathspecs, mode: mode, done: done).present()
    }

    private init(root: URL, pathspecs: [String], mode: Mode, done: (() -> Void)?) {
        self.root = root
        self.pathspecs = pathspecs.filter { $0 != "." }
        self.mode = mode
        self.done = done
        list = ChangeListView(root: root)
        let title: String
        switch mode {
        case .status: title = "Working Tree Changes"
        case .revert: title = "Revert"
        case .add: title = "Add"
        case .resolve: title = "Resolve"
        }
        super.init(window: GitWindowController.makeWindow("\(root.lastPathComponent) - \(title) - TortoiseGit", size: NSSize(width: 780, height: 480)))
        let v = NSView()
        let hint: String
        switch mode {
        case .status: hint = "Changes in \(root.lastPathComponent) (branch \(Git.headDescription(root))). Double-click a file to see the diff."
        case .revert: hint = "Select the files you want to revert (local changes are lost):"
        case .add: hint = "Select the files you want to add:"
        case .resolve: hint = "Select the files to mark as resolved:"
        }
        let label = NSTextField(wrappingLabelWithString: hint)
        let ok = ActionButton(title: mode == .status ? "Refresh" : "OK") { [weak self] in self?.ok() }
        ok.keyEquivalent = "\r"
        let cancel = ActionButton(title: mode == .status ? "Close" : "Cancel") { [weak self] in self?.close() }
        cancel.keyEquivalent = "\u{1b}"
        var buttons: [NSView] = [NSView(), ok, cancel]
        if mode == .status {
            let commit = ActionButton(title: "Commit...") { [weak self] in
                guard let self else { return }
                self.close(); CommitWindow.show(root: self.root, pathspecs: self.pathspecs)
            }
            buttons.insert(commit, at: 1)
        }
        let bottom = NSStackView(views: buttons)
        for x in [label, list, bottom] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: v.topAnchor, constant: 14),
            label.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -14),
            list.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8),
            list.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: label.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -10),
            bottom.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: label.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
        ])
        list.setCheckboxColumnVisible(mode != .status)
        window?.contentView = v
        load()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func load() {
        let mode = self.mode
        let specs = pathspecs
        let root = self.root
        DispatchQueue.global(qos: .userInitiated).async {
            var e = GitChanges.load(root: root, pathspecs: specs, includeUntracked: mode == .add || mode == .status)
            switch mode {
            case .add: e = e.filter { $0.status == .unversioned }
            case .revert: e = e.filter { $0.status != .unversioned }
            case .resolve: e = e.filter { $0.status == .conflicted }
            case .status: break
            }
            for i in e.indices { e[i].checked = true }
            DispatchQueue.main.async { self.list.entries = e }
        }
    }

    private func ok() {
        let sel = list.checked
        switch mode {
        case .status: load(); return
        case .add:
            guard !sel.isEmpty else { close(); return }
            GitProgressWindow.run("Add", root: root, steps: [["add", "--"] + sel.map(\.path)], onFinish: done)
        case .resolve:
            guard !sel.isEmpty else { close(); return }
            GitProgressWindow.run("Resolve", root: root, steps: [["add", "--"] + sel.map(\.path)], onFinish: done)
        case .revert:
            guard !sel.isEmpty else { close(); return }
            let added = sel.filter { $0.status == .added }.map(\.path)
            var tracked: [String] = []
            for e in sel where e.status != .added { tracked.append(e.path); if let o = e.origPath { tracked.append(o) } }
            var steps: [[String]] = []
            if !added.isEmpty { steps.append(["rm", "--cached", "-r", "-q", "--"] + added) }
            if !tracked.isEmpty {
                let headExists = Git.run(["rev-parse", "--verify", "-q", "HEAD"], in: root).ok
                if headExists { steps.append(["restore", "--source=HEAD", "--staged", "--worktree", "--"] + tracked) }
                else { steps.append(["rm", "--cached", "-r", "-q", "--"] + tracked) }
            }
            GitProgressWindow.run("Revert", root: root, steps: steps, onFinish: done)
        }
        close()
    }
}

// MARK: - Sync

final class SyncWindow: GitWindowController {
    private let root: URL
    private let remote = NSPopUpButton()
    private let remoteBranch = NSComboBox()
    private let local = NSComboBox()
    private let info = NSTextField(labelWithString: "")

    static func show(root: URL) { SyncWindow(root: root).present() }

    private init(root: URL) {
        self.root = root
        super.init(window: GitWindowController.makeWindow("\(root.lastPathComponent) - Git Synchronization - TortoiseGit", size: NSSize(width: 560, height: 220), resizable: false))
        let d = GitUI.remoteDefaults(root)
        remote.addItems(withTitles: d?.remotes ?? [])
        if let r = d?.remote { remote.selectItem(withTitle: r) }
        local.addItems(withObjectValues: Git.localBranches(root))
        local.stringValue = d?.branch ?? ""
        remoteBranch.stringValue = d?.remoteBranch ?? ""
        remoteBranch.addItems(withObjectValues: Git.remoteBranches(root))
        for c in [local, remoteBranch] { c.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Local Branch:"), local],
            [NSTextField(labelWithString: "Remote:"), remote],
            [NSTextField(labelWithString: "Remote Branch:"), remoteBranch],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        let pull = ActionButton(title: "Pull") { [weak self] in self?.run(["pull", "--progress", "-v", "--no-rebase"]) }
        let fetch = ActionButton(title: "Fetch") { [weak self] in self?.run(["fetch", "--progress", "-v"]) }
        let push = ActionButton(title: "Push") { [weak self] in self?.run(["push", "--progress", "-v"]) }
        let both = ActionButton(title: "Pull + Push") { [weak self] in
            guard let self else { return }
            let r = self.remote.titleOfSelectedItem ?? "origin"
            let rb = self.remoteBranch.stringValue.isEmpty ? self.local.stringValue : self.remoteBranch.stringValue.replacingOccurrences(of: r + "/", with: "")
            GitProgressWindow.run("Sync", root: self.root, steps: [["pull", "--progress", "-v", "--no-rebase", r, rb],
                                                                   ["push", "--progress", "-v", r, "refs/heads/\(self.local.stringValue):refs/heads/\(rb)"]])
        }
        let log = ActionButton(title: "Show Log") { LogWindow.show(root: root, path: nil) }
        let close = ActionButton(title: "Close") { [weak self] in self?.close() }
        close.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [pull, fetch, push, both, NSView(), log, close])
        info.textColor = .secondaryLabelColor
        let ab = Git.run(["rev-list", "--left-right", "--count", "HEAD...@{u}"], in: root)
        if ab.ok {
            let p = ab.out.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" })
            if p.count == 2 { info.stringValue = "\(p[0]) commit(s) ahead, \(p[1]) commit(s) behind the upstream branch (as of last fetch)." }
        } else { info.stringValue = "No upstream branch configured." }
        let v = NSStackView(views: [grid, info, buttons])
        v.orientation = .vertical
        v.alignment = .leading
        v.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        v.spacing = 12
        buttons.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -32).isActive = true
        window?.contentView = v
    }
    required init?(coder: NSCoder) { fatalError() }

    private func run(_ base: [String]) {
        guard let r = remote.titleOfSelectedItem, !r.isEmpty else { Form.info("Sync", "No remote configured."); return }
        var args = base + [r]
        let rb = remoteBranch.stringValue.replacingOccurrences(of: r + "/", with: "")
        let l = local.stringValue
        if base[0] == "pull" && !rb.isEmpty { args.append(rb) }
        if base[0] == "push" && !l.isEmpty { args.append("refs/heads/\(l):refs/heads/\(rb.isEmpty ? l : rb)") }
        GitProgressWindow.run(base[0].capitalized, root: root, steps: [args])
    }
}
