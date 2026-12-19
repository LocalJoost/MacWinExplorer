import AppKit

// MARK: - Log

struct Commit {
    let hash: String
    let parents: [String]
    let author: String
    let email: String
    let date: Date?
    let refs: [String]
    let subject: String
    var lanes = GraphRow()
}

struct GraphRow {
    var before: [String?] = []
    var after: [String?] = []
    var node = 0
}

enum GraphBuilder {
    static func build(_ commits: inout [Commit]) {
        var lanes: [String?] = []
        for i in commits.indices {
            let c = commits[i]
            var row = GraphRow()
            row.before = lanes
            var idx = lanes.firstIndex(where: { $0 == c.hash })
            if idx == nil {
                if let free = lanes.firstIndex(where: { $0 == nil }) { idx = free } else { lanes.append(nil); idx = lanes.count - 1 }
                row.before = lanes
            }
            let n = idx!
            row.node = n
            for j in lanes.indices where j != n && lanes[j] == c.hash { lanes[j] = nil }
            lanes[n] = c.parents.first
            for p in c.parents.dropFirst() where !lanes.contains(where: { $0 == p }) {
                if let free = lanes.firstIndex(where: { $0 == nil }) { lanes[free] = p } else { lanes.append(p) }
            }
            while let last = lanes.last, last == nil { lanes.removeLast() }
            row.after = lanes
            commits[i].lanes = row
        }
    }
}

final class GraphCell: NSView {
    var row = GraphRow()
    var commitHash = ""
    var parents: [String] = []
    static let colors: [NSColor] = [NSColor(hex: 0x1F77B4), NSColor(hex: 0xD62728), NSColor(hex: 0x2CA02C), NSColor(hex: 0x9467BD),
                                    NSColor(hex: 0xFF7F0E), NSColor(hex: 0x17BECF), NSColor(hex: 0x8C564B), NSColor(hex: 0xE377C2)]
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let w: CGFloat = 12
        let h = bounds.height, mid = h / 2
        func x(_ i: Int) -> CGFloat { 8 + CGFloat(i) * w }
        func col(_ i: Int) -> NSColor { Self.colors[i % Self.colors.count] }
        // top half
        for (i, l) in row.before.enumerated() where l != nil {
            let p = NSBezierPath(); p.lineWidth = 1.6
            p.move(to: NSPoint(x: x(i), y: 0))
            if l == commitHash { p.line(to: NSPoint(x: x(row.node), y: mid)) }
            else if let j = (i < row.after.count && row.after[i] == l) ? i : row.after.firstIndex(where: { $0 == l }) { p.curve(to: NSPoint(x: x(j), y: h), controlPoint1: NSPoint(x: x(i), y: mid), controlPoint2: NSPoint(x: x(j), y: mid)) }
            else { continue }
            col(i).setStroke(); p.stroke()
        }
        // bottom half: node to parents
        for p in parents {
            guard let j = row.after.firstIndex(where: { $0 == p }) else { continue }
            let path = NSBezierPath(); path.lineWidth = 1.6
            path.move(to: NSPoint(x: x(row.node), y: mid))
            path.curve(to: NSPoint(x: x(j), y: h), controlPoint1: NSPoint(x: x(row.node), y: h), controlPoint2: NSPoint(x: x(j), y: mid))
            col(j).setStroke(); path.stroke()
        }
        let r: CGFloat = 4
        let dot = NSBezierPath(ovalIn: NSRect(x: x(row.node) - r, y: mid - r, width: r * 2, height: r * 2))
        (parents.count > 1 ? NSColor.white : col(row.node)).setFill(); dot.fill()
        col(row.node).setStroke(); dot.lineWidth = 1.5; dot.stroke()
    }
}

final class MessageCell: NSView {
    var refs: [String] = []
    var text = ""
    var headBranch: String?
    var remotes: [String] = []
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 2
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        for ref in refs {
            var name = ref
            var bg = NSColor(hex: 0x7ED07E)
            if ref.hasPrefix("HEAD -> ") { name = String(ref.dropFirst(8)); bg = NSColor(hex: 0xFF8A80) }
            else if ref == "HEAD" { bg = NSColor(hex: 0xFF8A80) }
            else if ref.hasPrefix("tag: ") { name = String(ref.dropFirst(5)); bg = NSColor(hex: 0xF7E26B) }
            else if let first = ref.split(separator: "/").first, remotes.contains(String(first)) { bg = NSColor(hex: 0xF4C28A) }
            let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
            let sz = (name as NSString).size(withAttributes: a)
            let r = NSRect(x: x, y: (bounds.height - sz.height - 2) / 2, width: sz.width + 8, height: sz.height + 2)
            bg.setFill(); NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            NSColor.black.withAlphaComponent(0.25).setStroke(); NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).stroke()
            (name as NSString).draw(at: NSPoint(x: r.minX + 4, y: r.minY + 1), withAttributes: a)
            x = r.maxX + 4
        }
        let a: [NSAttributedString.Key: Any] = [.font: Theme.font, .foregroundColor: NSColor.labelColor,
                                                .paragraphStyle: { let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail; return p }()]
        let h = (text as NSString).size(withAttributes: a).height
        (text as NSString).draw(in: NSRect(x: x + 2, y: (bounds.height - h) / 2, width: max(0, bounds.width - x - 4), height: h), withAttributes: a)
    }
}

final class LogWindow: GitWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private let root: URL
    private let path: String?
    private var all: [Commit] = []
    private var shown: [Commit] = []
    private var remotes: [String] = []
    private let table = NSTableView()
    private let details = NSTextView()
    private let files = NSTableView()
    private var fileEntries: [(status: String, path: String, old: String?)] = []
    private let filter = NSSearchField()
    private let allBranches = NSButton(checkboxWithTitle: "All Branches", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let iso = ISO8601DateFormatter()

    static func show(root: URL, path: String?) { LogWindow(root: root, path: path).present() }

    private init(root: URL, path: String?) {
        self.root = root
        self.path = path
        super.init(window: GitWindowController.makeWindow("\(path.map { root.lastPathComponent + "/" + $0 } ?? root.lastPathComponent) - Log Messages - TortoiseGit", size: NSSize(width: 1100, height: 760)))
        let v = NSView()
        filter.placeholderString = "Filter messages, authors, hashes"
        filter.delegate = self
        allBranches.target = self
        allBranches.action = #selector(reload)
        let refresh = ActionButton(title: "Refresh") { [weak self] in self?.reload() }
        let top = NSStackView(views: [filter, allBranches, refresh])
        filter.widthAnchor.constraint(equalToConstant: 320).isActive = true

        for (id, title, w) in [("graph", "Graph", 90.0), ("msg", "Message", 520.0), ("author", "Author", 150.0), ("date", "Date", 150.0), ("hash", "SHA-1", 80.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title; c.width = w
            table.addTableColumn(c)
        }
        table.style = .fullWidth
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 4, height: 0)
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.menu = NSMenu()
        table.menu?.delegate = self
        let tScroll = NSScrollView(); tScroll.documentView = table; tScroll.hasVerticalScroller = true; tScroll.borderType = .bezelBorder

        details.isEditable = false
        details.font = Theme.mono
        details.textContainerInset = NSSize(width: 6, height: 6)
        details.autoresizingMask = [.width]
        let dScroll = NSScrollView(); dScroll.documentView = details; dScroll.hasVerticalScroller = true; dScroll.borderType = .bezelBorder

        for (id, title, w) in [("path", "Path", 600.0), ("action", "Action", 120.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title; c.width = w
            files.addTableColumn(c)
        }
        files.style = .fullWidth
        files.rowHeight = 20
        files.usesAlternatingRowBackgroundColors = true
        files.dataSource = self
        files.delegate = self
        files.target = self
        files.doubleAction = #selector(fileDoubleClicked)
        let fScroll = NSScrollView(); fScroll.documentView = files; fScroll.hasVerticalScroller = true; fScroll.borderType = .bezelBorder

        let split = NSSplitView()
        split.isVertical = false
        split.dividerStyle = .thin
        split.addArrangedSubview(tScroll)
        split.addArrangedSubview(dScroll)
        split.addArrangedSubview(fScroll)
        let close = ActionButton(title: "Close") { [weak self] in self?.close() }
        close.keyEquivalent = "\u{1b}"
        let bottom = NSStackView(views: [status, NSView(), close])
        for x in [top, split, bottom] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: v.topAnchor, constant: 10),
            top.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
            split.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            split.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
            split.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            split.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -8),
            bottom.leadingAnchor.constraint(equalTo: split.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: split.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -10),
            tScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
            dScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90),
            fScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90),
        ])
        window?.contentView = v
        v.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let h = split.bounds.height
            split.setPosition(h * 0.5, ofDividerAt: 0)
            split.setPosition(h * 0.75, ofDividerAt: 1)
        }
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func reload() {
        status.stringValue = "Loading..."
        var args = ["log", "--date-order", "-n", "3000", "--format=%H%x1f%P%x1f%an%x1f%ae%x1f%aI%x1f%D%x1f%s%x1e"]
        if allBranches.state == .on { args.append("--all") }
        if let path { args += ["--", path] }
        let root = self.root
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Git.run(args, in: root)
            let remotes = Git.remotes(root)
            let iso = ISO8601DateFormatter()
            var commits: [Commit] = []
            for rec in r.out.components(separatedBy: "\u{1e}") {
                let f = rec.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\u{1f}")
                guard f.count >= 7 else { continue }
                let refs = f[5].isEmpty ? [] : f[5].components(separatedBy: ", ")
                commits.append(Commit(hash: f[0], parents: f[1].split(separator: " ").map(String.init), author: f[2], email: f[3],
                                      date: iso.date(from: f[4]), refs: refs, subject: f[6]))
            }
            GraphBuilder.build(&commits)
            DispatchQueue.main.async {
                self.remotes = remotes
                self.all = commits
                self.applyFilter()
                self.status.stringValue = r.ok ? "Showing \(commits.count) revision(s)" : r.message
                if !commits.isEmpty { self.table.selectRowIndexes([0], byExtendingSelection: false) }
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) { applyFilter() }

    private func applyFilter() {
        let q = filter.stringValue.lowercased()
        shown = q.isEmpty ? all : all.filter { $0.subject.lowercased().contains(q) || $0.author.lowercased().contains(q) || $0.hash.hasPrefix(q) || $0.refs.joined().lowercased().contains(q) }
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === table ? shown.count : fileEntries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = tableColumn?.identifier.rawValue ?? ""
        if tableView === files {
            let e = fileEntries[row]
            let l = NSTextField(labelWithString: id == "path" ? (e.old.map { "\($0) → \(e.path)" } ?? e.path) : actionName(e.status))
            l.font = Theme.font
            l.lineBreakMode = .byTruncatingMiddle
            return l
        }
        let c = shown[row]
        switch id {
        case "graph":
            let g = GraphCell()
            g.row = c.lanes; g.commitHash = c.hash; g.parents = c.parents
            return g
        case "msg":
            let m = MessageCell()
            m.refs = c.refs; m.text = c.subject; m.remotes = remotes
            return m
        default:
            let l = NSTextField(labelWithString: "")
            l.font = id == "hash" ? Theme.mono : Theme.font
            l.lineBreakMode = .byTruncatingTail
            switch id {
            case "author": l.stringValue = c.author
            case "date": l.stringValue = c.date.map { Fmt.date.string(from: $0) } ?? ""
            case "hash": l.stringValue = String(c.hash.prefix(8))
            default: break
            }
            return l
        }
    }

    private func actionName(_ s: String) -> String {
        switch s.first {
        case "M": return "Modified"
        case "A": return "Added"
        case "D": return "Deleted"
        case "R": return "Renamed"
        case "C": return "Copied"
        case "T": return "Type changed"
        default: return s
        }
    }

    func tableViewSelectionDidChange(_ n: Notification) {
        guard (n.object as? NSTableView) === table else { return }
        let row = table.selectedRow
        guard row >= 0, row < shown.count else { details.string = ""; fileEntries = []; files.reloadData(); return }
        let c = shown[row]
        let root = self.root
        DispatchQueue.global(qos: .userInitiated).async {
            let body = Git.run(["show", "-s", "--format=SHA-1: %H%nAuthor: %an <%ae>%nDate: %ad%nCommitter: %cn <%ce>%nParents: %P%n%n%B", "--date=local", c.hash], in: root).out
            let args = c.parents.isEmpty ? ["show", "--format=", "--name-status", "-M", "-z", c.hash]
                                         : ["diff", "--name-status", "-M", "-z", c.parents[0], c.hash]
            let r = Git.run(args, in: root)
            var entries: [(String, String, String?)] = []
            let toks = r.out.components(separatedBy: "\0")
            var i = 0
            while i < toks.count {
                let s = toks[i]; i += 1
                guard !s.isEmpty, i < toks.count else { continue }
                if s.hasPrefix("R") || s.hasPrefix("C") {
                    guard i + 1 < toks.count else { break }
                    entries.append((s, toks[i + 1], toks[i])); i += 2
                } else {
                    entries.append((s, toks[i], nil)); i += 1
                }
            }
            DispatchQueue.main.async {
                guard self.table.selectedRow == row else { return }
                self.details.string = body
                self.fileEntries = entries.map { (status: $0.0, path: $0.1, old: $0.2) }
                self.files.reloadData()
            }
        }
    }

    @objc private func fileDoubleClicked() {
        let r = files.clickedRow, cr = table.selectedRow
        guard r >= 0, r < fileEntries.count, cr >= 0 else { return }
        let c = shown[cr], e = fileEntries[r]
        let parent = c.parents.first
        DiffWindow.show(root: root, rel: e.path, leftRev: e.status.hasPrefix("A") ? nil : parent, leftPath: e.old,
                        rightRev: e.status.hasPrefix("D") ? nil : c.hash, rightIsWorking: false, rightEmpty: e.status.hasPrefix("D"))
    }

    // Commit context menu
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let row = table.clickedRow
        guard row >= 0, row < shown.count else { return }
        let c = shown[row]
        let short = String(c.hash.prefix(8))
        let root = self.root
        let reload: () -> Void = { [weak self] in self?.reload() }
        let branch = Git.currentBranch(root) ?? "HEAD"
        menu.add("Switch/Checkout to this...", "arrow.triangle.branch") {
            if Form.confirm("Checkout", "Check out \(short)? This puts the repository in 'detached HEAD' state.") {
                GitProgressWindow.run("Checkout", root: root, steps: [["checkout", c.hash]], onFinish: reload)
            }
        }
        menu.add("Create Branch at this version...", "plus.diamond") { GitUI.createBranch(root, at: c.hash, done: reload) }
        menu.add("Create Tag at this version...", "tag") { GitUI.createTag(root, at: c.hash, done: reload) }
        menu.sep()
        menu.add("Reset \"\(branch)\" to this...", "arrow.counterclockwise") {
            guard let r = Form.run(title: "Reset", message: "Reset \"\(branch)\" to \(short)", fields: [
                .popup("type", "Reset Type:", ["Soft: Leave working tree and index untouched", "Mixed: Leave working tree untouched, reset index", "Hard: Reset working tree and index (discard all local changes)"], "Mixed: Leave working tree untouched, reset index"),
            ]) else { return }
            let t = (r["type"] as? String ?? "Mixed").hasPrefix("Soft") ? "--soft" : ((r["type"] as? String ?? "").hasPrefix("Hard") ? "--hard" : "--mixed")
            if t == "--hard" && !Form.confirm("Hard reset", "All local changes will be lost. Continue?", ok: "Reset", destructive: true) { return }
            GitProgressWindow.run("Reset", root: root, steps: [["reset", t, c.hash]], onFinish: reload)
        }
        menu.add("Revert change by this commit", "arrow.uturn.backward") {
            if Form.confirm("Revert", "Create a new commit that reverts \(short)?") {
                GitProgressWindow.run("Revert", root: root, steps: [["revert", "--no-edit", c.hash]], onFinish: reload)
            }
        }
        menu.add("Cherry Pick this commit...", "cherries") {
            if Form.confirm("Cherry Pick", "Apply \(short) on top of \"\(branch)\"?") {
                GitProgressWindow.run("Cherry Pick", root: root, steps: [["cherry-pick", c.hash]], onFinish: reload)
            }
        }
        menu.sep()
        menu.add("Compare with working tree", "rectangle.split.2x1") {
            TextWindow.show("Diff \(short) ↔ working tree", Git.run(["diff", c.hash], in: root).out)
        }
        menu.add("Show changes as unified diff", "doc.plaintext") {
            TextWindow.show("\(short) - \(c.subject)", Git.run(["show", "--stat", "-p", c.hash], in: root).out)
        }
        menu.sep()
        menu.add("Copy SHA-1 to clipboard", "doc.on.doc") {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c.hash, forType: .string)
        }
        menu.add("Copy message to clipboard", "doc.on.doc") {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Git.run(["show", "-s", "--format=%B", c.hash], in: root).out, forType: .string)
        }
    }
}

// MARK: - Diff (side by side, TortoiseGitMerge-ish)

final class DiffWindow: GitWindowController, NSTableViewDataSource, NSTableViewDelegate {
    enum Kind { case same, changed, removed, added }
    struct Row { var l: Int?; var lt: String?; var r: Int?; var rt: String?; var kind: Kind }
    private var rows: [Row] = []
    private let table = NSTableView()
    private let stats = NSTextField(labelWithString: "")
    private var diffStarts: [Int] = []

    static func showWorkingTree(root: URL, rel: String) {
        let st = GitStatusCenter.shared.cached(root)?.status(for: root.appendingPathComponent(rel), isDir: false)
        show(root: root, rel: rel, leftRev: st == .unversioned || st == .added ? nil : "HEAD", rightRev: nil, rightIsWorking: st != .deleted, rightEmpty: st == .deleted)
    }

    static func showPrevious(root: URL, rel: String) {
        let revs = Git.lines(Git.run(["log", "-n", "2", "--format=%H", "--", rel], in: root).out)
        let st = GitStatusCenter.shared.cached(root)?.status(for: root.appendingPathComponent(rel), isDir: false) ?? .normal
        // If the file has local changes, "previous" is HEAD's version; otherwise the version before the last commit.
        let left = st >= .added ? revs.first : (revs.count > 1 ? revs[1] : nil)
        show(root: root, rel: rel, leftRev: left, rightRev: nil, rightIsWorking: true)
    }

    static func show(root: URL, rel: String, leftRev: String?, leftPath: String? = nil, rightRev: String?, rightIsWorking: Bool, rightEmpty: Bool = false) {
        let leftData = leftRev.flatMap { Git.show($0, leftPath ?? rel, root: root) } ?? Data()
        let rightData: Data
        if rightEmpty { rightData = Data() }
        else if rightIsWorking { rightData = FileManager.default.contents(atPath: root.appendingPathComponent(rel).path) ?? Data() }
        else { rightData = rightRev.flatMap { Git.show($0, rel, root: root) } ?? Data() }
        let lTitle = leftRev.map { "\(leftPath ?? rel) : \($0 == "HEAD" ? "HEAD" : String($0.prefix(8)))" } ?? "(none)"
        let rTitle = rightEmpty ? "(deleted)" : (rightIsWorking ? "\(rel) : Working Tree" : "\(rel) : \(String((rightRev ?? "").prefix(8)))")
        let w = DiffWindow(title: "\(rel) - TortoiseGitMerge", left: leftData, right: rightData, lTitle: lTitle, rTitle: rTitle)
        w.present()
    }

    private init(title: String, left: Data, right: Data, lTitle: String, rTitle: String) {
        super.init(window: GitWindowController.makeWindow(title, size: NSSize(width: 1200, height: 760)))
        let v = NSView()
        let binary = left.contains(0) || right.contains(0)
        if binary {
            rows = [Row(l: nil, lt: "Binary file (\(Fmt.human(Int64(left.count))))", r: nil, rt: "Binary file (\(Fmt.human(Int64(right.count))))", kind: left == right ? .same : .changed)]
        } else {
            compute(String(decoding: left, as: UTF8.self), String(decoding: right, as: UTF8.self))
        }
        for (id, t, w) in [("ln", "", 44.0), ("lt", lTitle, 540.0), ("rn", "", 44.0), ("rt", rTitle, 540.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = t; c.width = w
            if id.hasSuffix("n") { c.minWidth = 44; c.maxWidth = 60; c.resizingMask = [] }
            table.addTableColumn(c)
        }
        table.style = .plain
        table.rowHeight = 17
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        let sv = NSScrollView(); sv.documentView = table; sv.hasVerticalScroller = true; sv.hasHorizontalScroller = true; sv.borderType = .bezelBorder
        let prev = ActionButton(title: "▲ Previous difference") { [weak self] in self?.jump(-1) }
        let next = ActionButton(title: "▼ Next difference") { [weak self] in self?.jump(1) }
        let close = ActionButton(title: "Close") { [weak self] in self?.close() }
        close.keyEquivalent = "\u{1b}"
        let bar = NSStackView(views: [prev, next, stats, NSView(), close])
        for x in [bar, sv] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: v.topAnchor, constant: 8),
            bar.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 10),
            bar.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -10),
            sv.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            sv.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            sv.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            sv.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        window?.contentView = v
        DispatchQueue.main.async { if let f = self.diffStarts.first { self.table.scrollRowToVisible(min(self.rows.count - 1, f + 10)); self.table.scrollRowToVisible(max(0, f - 3)) } }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func compute(_ a: String, _ b: String) {
        func split(_ t: String) -> [String] {
            var x = t.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            if x.last == "" { x.removeLast() }
            return x
        }
        let L = split(a), R = split(b)
        let diff = R.difference(from: L)
        var removed = Set<Int>(), inserted = Set<Int>()
        for ch in diff {
            switch ch {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        var i = 0, j = 0
        var adds = 0, dels = 0
        while i < L.count || j < R.count {
            var remBlock: [Int] = [], insBlock: [Int] = []
            while i < L.count && removed.contains(i) { remBlock.append(i); i += 1 }
            while j < R.count && inserted.contains(j) { insBlock.append(j); j += 1 }
            if !remBlock.isEmpty || !insBlock.isEmpty {
                diffStarts.append(rows.count)
                dels += remBlock.count; adds += insBlock.count
                for k in 0..<max(remBlock.count, insBlock.count) {
                    let l = k < remBlock.count ? remBlock[k] : nil
                    let r = k < insBlock.count ? insBlock[k] : nil
                    let kind: Kind = (l != nil && r != nil) ? .changed : (l != nil ? .removed : .added)
                    rows.append(Row(l: l.map { $0 + 1 }, lt: l.map { L[$0] }, r: r.map { $0 + 1 }, rt: r.map { R[$0] }, kind: kind))
                }
                continue
            }
            if i < L.count && j < R.count {
                rows.append(Row(l: i + 1, lt: L[i], r: j + 1, rt: R[j], kind: .same))
                i += 1; j += 1
            } else if i < L.count {
                rows.append(Row(l: i + 1, lt: L[i], r: nil, rt: nil, kind: .removed)); i += 1
            } else if j < R.count {
                rows.append(Row(l: nil, lt: nil, r: j + 1, rt: R[j], kind: .added)); j += 1
            }
        }
        stats.stringValue = diffStarts.isEmpty ? "Files are identical" : "\(diffStarts.count) difference block(s): +\(adds) / -\(dels) lines"
    }

    private func jump(_ d: Int) {
        guard !diffStarts.isEmpty else { return }
        let cur = table.selectedRow >= 0 ? table.selectedRow : (d > 0 ? -1 : rows.count)
        let target = d > 0 ? diffStarts.first { $0 > cur } : diffStarts.last { $0 < cur }
        guard let t = target else { NSSound.beep(); return }
        table.selectRowIndexes([t], byExtendingSelection: false)
        table.scrollRowToVisible(min(rows.count - 1, t + 12))
        table.scrollRowToVisible(max(0, t - 4))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let r = rows[row]
        let id = tableColumn?.identifier.rawValue ?? ""
        let cell = DiffCell()
        let left = id.hasPrefix("l")
        let isNum = id.hasSuffix("n")
        let present = left ? r.lt != nil : r.rt != nil
        switch r.kind {
        case .same: cell.bg = .clear
        case .changed: cell.bg = left ? NSColor(hex: 0xFFE9A8, alpha: 0.85) : NSColor(hex: 0xFFE9A8, alpha: 0.85)
        case .removed: cell.bg = left ? NSColor(hex: 0xFFC9C9, alpha: 0.9) : NSColor(hex: 0xE6E6E6, alpha: 0.6)
        case .added: cell.bg = left ? NSColor(hex: 0xE6E6E6, alpha: 0.6) : NSColor(hex: 0xC9F2C9, alpha: 0.9)
        }
        if isNum {
            cell.text = (left ? r.l : r.r).map(String.init) ?? ""
            cell.alignRight = true
            cell.fg = .secondaryLabelColor
        } else {
            cell.text = present ? (left ? r.lt! : r.rt!).replacingOccurrences(of: "\t", with: "    ") : ""
            cell.fg = .black
            if r.kind == .same { cell.fg = .labelColor }
        }
        return cell
    }
}

final class DiffCell: NSView {
    var text = ""
    var bg: NSColor = .clear
    var fg: NSColor = .labelColor
    var alignRight = false
    override func draw(_ dirtyRect: NSRect) {
        bg.setFill(); bounds.fill()
        let a: [NSAttributedString.Key: Any] = [.font: Theme.mono, .foregroundColor: fg]
        let sz = (text as NSString).size(withAttributes: a)
        let x = alignRight ? bounds.width - sz.width - 6 : 4
        (text as NSString).draw(at: NSPoint(x: x, y: (bounds.height - sz.height) / 2), withAttributes: a)
    }
}

// MARK: - Blame

final class BlameWindow: GitWindowController, NSTableViewDataSource, NSTableViewDelegate {
    struct Line { let hash: String; let author: String; let date: Date?; let summary: String; let text: String }
    private var lines: [Line] = [] { didSet {
        shades = []
        var n = 0
        for (i, l) in lines.enumerated() { if i == 0 || lines[i - 1].hash != l.hash { n += 1 }; shades.append(n) }
    } }
    private var shades: [Int] = []
    private let table = NSTableView()
    private let root: URL

    static func show(root: URL, rel: String) { BlameWindow(root: root, rel: rel).present() }

    private init(root: URL, rel: String) {
        self.root = root
        super.init(window: GitWindowController.makeWindow("\(rel) - TortoiseGitBlame", size: NSSize(width: 1100, height: 760)))
        for (id, t, w) in [("hash", "Commit", 80.0), ("author", "Author", 130.0), ("date", "Date", 120.0), ("ln", "Line", 50.0), ("text", "", 700.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); c.title = t; c.width = w
            table.addTableColumn(c)
        }
        table.style = .plain
        table.rowHeight = 17
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.dataSource = self
        table.delegate = self
        let sv = NSScrollView(); sv.documentView = table; sv.hasVerticalScroller = true; sv.hasHorizontalScroller = true
        window?.contentView = sv
        Git.runAsync(["blame", "--line-porcelain", "--", rel], in: root) { [weak self] r in
            guard let self else { return }
            if !r.ok { Form.info("Blame", r.message); return }
            var out: [Line] = []
            var hash = "", author = "", time: Date?, summary = ""
            for l in r.out.components(separatedBy: "\n") {
                if l.hasPrefix("\t") {
                    out.append(Line(hash: hash, author: author, date: time, summary: summary, text: String(l.dropFirst())))
                } else if l.hasPrefix("author ") { author = String(l.dropFirst(7)) }
                else if l.hasPrefix("author-time ") { time = Double(l.dropFirst(12)).map { Date(timeIntervalSince1970: $0) } }
                else if l.hasPrefix("summary ") { summary = String(l.dropFirst(8)) }
                else if let first = l.split(separator: " ").first, first.count == 40 { hash = String(first) }
            }
            self.lines = out
            self.table.reloadData()
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let l = lines[row]
        let c = DiffCell()
        let firstOfBlock = row == 0 || lines[row - 1].hash != l.hash
        c.bg = shades[row] % 2 == 0 ? NSColor.labelColor.withAlphaComponent(0.04) : .clear
        c.fg = .labelColor
        switch tableColumn?.identifier.rawValue {
        case "hash": c.text = firstOfBlock ? (l.hash.hasPrefix("0000000") ? "(local)" : String(l.hash.prefix(8))) : ""
        case "author": c.text = firstOfBlock ? l.author : ""
        case "date": c.text = firstOfBlock ? (l.date.map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .none) } ?? "") : ""
        case "ln": c.text = "\(row + 1)"; c.alignRight = true; c.fg = .secondaryLabelColor
        default: c.text = l.text.replacingOccurrences(of: "\t", with: "    ")
        }
        c.toolTip = "\(l.hash.prefix(8)) \(l.author)\n\(l.summary)"
        return c
    }
}
