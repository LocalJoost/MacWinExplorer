import AppKit

// MARK: - Small modal forms

enum FormField {
    case text(String, String, String)                       // key, label, default
    case combo(String, String, [String], String)            // editable combo
    case popup(String, String, [String], String)
    case check(String, String, Bool)
    case multiline(String, String, String)
    case note(String)
}

enum Form {
    static func run(title: String, message: String? = nil, fields: [FormField], ok: String = "OK", width: CGFloat = 420) -> [String: Any]? {
        let a = NSAlert()
        a.messageText = title
        if let message { a.informativeText = message }
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Cancel")
        var controls: [String: NSView] = [:]
        var rows: [[NSView]] = []
        var firstField: NSView?
        for f in fields {
            switch f {
            case .text(let k, let l, let d):
                let t = NSTextField(string: d)
                t.widthAnchor.constraint(equalToConstant: width - 140).isActive = true
                controls[k] = t
                firstField = firstField ?? t
                rows.append([NSTextField(labelWithString: l), t])
            case .combo(let k, let l, let opts, let d):
                let c = NSComboBox()
                c.addItems(withObjectValues: opts)
                c.stringValue = d
                c.numberOfVisibleItems = 15
                c.completes = true
                c.widthAnchor.constraint(equalToConstant: width - 140).isActive = true
                controls[k] = c
                firstField = firstField ?? c
                rows.append([NSTextField(labelWithString: l), c])
            case .popup(let k, let l, let opts, let d):
                let p = NSPopUpButton()
                p.addItems(withTitles: opts)
                if opts.contains(d) { p.selectItem(withTitle: d) }
                controls[k] = p
                rows.append([NSTextField(labelWithString: l), p])
            case .check(let k, let l, let d):
                let c = NSButton(checkboxWithTitle: l, target: nil, action: nil)
                c.state = d ? .on : .off
                controls[k] = c
                rows.append([NSGridCell.emptyContentView, c])
            case .multiline(let k, let l, let d):
                let sv = NSTextView.scrollableTextView()
                let tv = sv.documentView as! NSTextView
                tv.string = d
                tv.font = Theme.mono
                tv.isRichText = false
                tv.isAutomaticQuoteSubstitutionEnabled = false
                sv.borderType = .bezelBorder
                sv.widthAnchor.constraint(equalToConstant: width - 140).isActive = true
                sv.heightAnchor.constraint(equalToConstant: 80).isActive = true
                controls[k] = tv
                rows.append([NSTextField(labelWithString: l), sv])
            case .note(let s):
                let l = NSTextField(wrappingLabelWithString: s)
                l.textColor = .secondaryLabelColor
                l.preferredMaxLayoutWidth = width - 140
                rows.append([NSGridCell.emptyContentView, l])
            }
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.translatesAutoresizingMaskIntoConstraints = true
        grid.frame.size = grid.fittingSize
        grid.frame.size.width = max(grid.frame.size.width, width)
        a.accessoryView = grid
        a.window.initialFirstResponder = firstField
        a.layout()
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        var out: [String: Any] = [:]
        for (k, v) in controls {
            switch v {
            case let c as NSComboBox: out[k] = c.stringValue.trimmingCharacters(in: .whitespaces)
            case let t as NSTextField: out[k] = t.stringValue.trimmingCharacters(in: .whitespaces)
            case let p as NSPopUpButton: out[k] = p.titleOfSelectedItem ?? ""
            case let b as NSButton: out[k] = b.state == .on
            case let t as NSTextView: out[k] = t.string
            default: break
            }
        }
        return out
    }

    static func confirm(_ title: String, _ message: String, ok: String = "OK", destructive: Bool = false) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.alertStyle = destructive ? .warning : .informational
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Cancel")
        if destructive { a.buttons[0].hasDestructiveAction = true }
        return a.runModal() == .alertFirstButtonReturn
    }

    static func info(_ title: String, _ message: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = message; a.runModal()
    }
}

// MARK: - Window bookkeeping

class GitWindowController: NSWindowController, NSWindowDelegate {
    static var open: [GitWindowController] = []
    func present() {
        GitWindowController.open.append(self)
        window?.delegate = self
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        GitWindowController.open.removeAll { $0 === self }
    }
    static func makeWindow(_ title: String, size: NSSize, resizable: Bool = true) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { style.insert(.resizable) }
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        return w
    }
}

// MARK: - Git command progress (like TortoiseGit's progress dialog)

final class GitProgressWindow: GitWindowController {
    private let root: URL
    private var steps: [[String]]
    private let text = NSTextView()
    private let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let closeBtn = NSButton(title: "Abort", target: nil, action: nil)
    private let extra = NSStackView()
    private var proc: Process?
    private var committed = NSMutableAttributedString()
    private var currentRaw = ""
    private var start = Date()
    private var renderScheduled = false
    private var successButtons: [(String, () -> Void)]
    private var onFinish: (() -> Void)?
    private var finished = false

    static func run(_ title: String, root: URL, steps: [[String]], successButtons: [(String, () -> Void)] = [], onFinish: (() -> Void)? = nil) {
        let start = {
            let w = GitProgressWindow(title: title, root: root, steps: steps, successButtons: successButtons)
            w.onFinish = onFinish
            w.present()
            w.next()
        }
        // Hosts that need a browser sign-in: offer Git Credential Manager instead of a useless password prompt.
        if let host = GitSignIn.hostNeedingSignIn(steps: steps, root: root) {
            GitSignIn.ask(host: host, proceed: start)
        } else {
            start()
        }
    }

    private init(title: String, root: URL, steps: [[String]], successButtons: [(String, () -> Void)]) {
        self.root = root
        self.steps = steps
        self.successButtons = successButtons
        super.init(window: GitWindowController.makeWindow("\(root.lastPathComponent) - \(title) - Git Command Progress", size: NSSize(width: 720, height: 420)))
        let v = NSView()
        let sv = NSScrollView()
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        text.isEditable = false
        text.font = Theme.mono
        text.textContainerInset = NSSize(width: 6, height: 6)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        sv.documentView = text
        spinner.style = .spinning
        spinner.controlSize = .small
        closeBtn.target = self
        closeBtn.action = #selector(closeOrAbort)
        closeBtn.keyEquivalent = "\r"
        extra.spacing = 8
        for x in [sv, status, spinner, closeBtn, extra] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            sv.topAnchor.constraint(equalTo: v.topAnchor, constant: 12),
            sv.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
            sv.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            sv.bottomAnchor.constraint(equalTo: closeBtn.topAnchor, constant: -12),
            spinner.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 14),
            spinner.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 8),
            status.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
            extra.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -8),
            extra.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            closeBtn.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -12),
            closeBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
        ])
        window?.contentView = v
        spinner.startAnimation(nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func appendLine(_ s: String, color: NSColor = .labelColor, bold: Bool = false) {
        committed.append(NSAttributedString(string: s + "\n", attributes: [.font: bold ? NSFont.monospacedSystemFont(ofSize: 12, weight: .bold) : Theme.mono, .foregroundColor: color]))
        render()
    }

    /// Applies carriage-return semantics (progress lines overwrite themselves).
    private static func applyCR(_ s: String) -> String {
        s.components(separatedBy: "\n").map { line -> String in
            let parts = line.components(separatedBy: "\r").filter { !$0.isEmpty }
            return parts.last ?? ""
        }.joined(separator: "\n")
    }

    private func render() {
        let full = NSMutableAttributedString(attributedString: committed)
        if !currentRaw.isEmpty {
            full.append(NSAttributedString(string: Self.applyCR(currentRaw), attributes: [.font: Theme.mono, .foregroundColor: NSColor.labelColor]))
        }
        text.textStorage?.setAttributedString(full)
        text.scrollToEndOfDocument(nil)
    }

    private func next() {
        guard !steps.isEmpty else { finish(ok: true); return }
        var args = steps.removeFirst()
        // "#Label" as first element: show the label instead of the raw command.
        let label = args.first?.hasPrefix("#") == true ? String(args.removeFirst().dropFirst()) : nil
        // A step starting with an absolute path runs that program instead of git.
        let exe = args.first?.hasPrefix("/") == true ? args.removeFirst() : Git.path
        let shown = exe == Git.path ? "git" : (exe as NSString).lastPathComponent
        appendLine(label ?? (shown + " " + args.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")), color: .systemBlue, bold: true)
        status.stringValue = "Running..."
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.currentDirectoryURL = root
        var env = Git.environment()
        if let me = Bundle.main.executablePath { env["SUDO_ASKPASS"] = me }   // brew uses sudo -A for .pkg casks
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        currentRaw = ""
        start = Date()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { h.readabilityHandler = nil; return }
            let s = String(decoding: d, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.currentRaw += s
                if !self.renderScheduled {
                    self.renderScheduled = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { self.renderScheduled = false; self.render() }
                }
            }
        }
        p.terminationHandler = { [weak self] proc in
            // Drain anything left in the pipe before reporting.
            let rest = pipe.fileHandleForReading.readDataToEndOfFile()
            pipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self else { return }
                if !rest.isEmpty { self.currentRaw += String(decoding: rest, as: UTF8.self) }
                let out = Self.applyCR(self.currentRaw)
                self.currentRaw = ""
                if !out.isEmpty { self.committed.append(NSAttributedString(string: out.hasSuffix("\n") ? out : out + "\n", attributes: [.font: Theme.mono, .foregroundColor: NSColor.labelColor])) }
                if proc.terminationStatus == 0 { self.next() } else { self.finish(ok: false, code: proc.terminationStatus) }
            }
        }
        do { try p.run(); proc = p } catch { appendLine(error.localizedDescription, color: .systemRed); finish(ok: false, code: -1) }
    }

    private func finish(ok: Bool, code: Int32 = 0) {
        finished = true
        proc = nil
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let when = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        appendLine("")
        if ok {
            appendLine("Success (\(ms) ms @ \(when))", color: .systemGreen, bold: true)
            status.stringValue = "Success"
            for (t, a) in successButtons {
                let b = ActionButton(title: t) { [weak self] in self?.close(); a() }
                extra.addArrangedSubview(b)
            }
        } else {
            appendLine("git did not exit cleanly (exit code \(code)) (\(ms) ms @ \(when))", color: .systemRed, bold: true)
            status.stringValue = "Failed"
            let out = committed.string
            if out.contains("Authentication failed") || out.contains("Password authentication is not supported") || out.contains("could not read Username") {
                if !FileManager.default.isExecutableFile(atPath: "/usr/local/share/gcm-core/git-credential-manager") {
                    extra.addArrangedSubview(ActionButton(title: "Install Git Credential Manager...") { [weak self] in
                        self?.close()
                        GitUI.installGCM()
                    })
                }
                extra.addArrangedSubview(ActionButton(title: "Create GitHub token...") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/settings/tokens/new?scopes=repo&description=Explorer%20for%20Mac")!)
                })
            }
        }
        closeBtn.title = "Close"
        GitStatusCenter.notifyChanged(root)
        onFinish?()
    }

    @objc private func closeOrAbort() {
        if !finished, let p = proc {
            p.terminate()
            appendLine("Aborted by user.", color: .systemOrange)
            return
        }
        close()
    }
}

/// NSButton with a closure.
final class ActionButton: NSButton {
    private var handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        target = self
        action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}

/// A plain read-only text window (reflog, about, ...).
final class TextWindow: GitWindowController {
    static func show(_ title: String, _ content: String) {
        let w = TextWindow(window: GitWindowController.makeWindow(title, size: NSSize(width: 760, height: 480)))
        let sv = NSTextView.scrollableTextView()
        let tv = sv.documentView as! NSTextView
        tv.isEditable = false
        tv.font = Theme.mono
        tv.string = content
        tv.textContainerInset = NSSize(width: 8, height: 8)
        w.window?.contentView = sv
        w.present()
    }
}

// MARK: - Actions

enum GitUI {
    static func commit(_ root: URL, pathspecs: [String]) { CommitWindow.show(root: root, pathspecs: pathspecs) }

    static func checkForModifications(_ root: URL, pathspecs: [String]) {
        ChangeListWindow.show(root: root, pathspecs: pathspecs, mode: .status, done: nil)
    }
    static func revert(_ root: URL, pathspecs: [String], done: @escaping () -> Void) {
        ChangeListWindow.show(root: root, pathspecs: pathspecs, mode: .revert, done: done)
    }
    static func add(_ root: URL, pathspecs: [String], done: @escaping () -> Void) {
        ChangeListWindow.show(root: root, pathspecs: pathspecs, mode: .add, done: done)
    }
    static func resolve(_ root: URL, pathspecs: [String], done: @escaping () -> Void) {
        ChangeListWindow.show(root: root, pathspecs: pathspecs, mode: .resolve, done: done)
    }

    static func remoteDefaults(_ root: URL) -> (remotes: [String], remote: String, branch: String, remoteBranch: String)? {
        let remotes = Git.remotes(root)
        let branch = Git.currentBranch(root) ?? "HEAD"
        let up = Git.upstream(root)
        let remote = up?.remote ?? (remotes.contains("origin") ? "origin" : remotes.first ?? "")
        return (remotes, remote, branch, up?.branch ?? branch)
    }

    private static func noRemote() {
        Form.info("No remote configured", "This repository has no remotes. Add one with:\n\ngit remote add origin <url>")
    }

    static func pull(_ root: URL) {
        guard let d = remoteDefaults(root), !d.remotes.isEmpty else { noRemote(); return }
        let remoteBranches = Git.remoteBranches(root).compactMap { b -> String? in
            b.hasPrefix(d.remote + "/") ? String(b.dropFirst(d.remote.count + 1)) : nil
        }
        guard let r = Form.run(title: "Pull", message: "Pull into \"\(d.branch)\"", fields: [
            .popup("remote", "Remote:", d.remotes, d.remote),
            .combo("branch", "Remote Branch:", remoteBranches, d.remoteBranch),
            .check("rebase", "Launch Rebase After Fetch (--rebase)", false),
            .check("ffonly", "Fast Forward Only (--ff-only)", false),
            .check("tags", "Fetch tags", true),
            .check("prune", "Prune", false),
        ], ok: "Pull") else { return }
        var args = ["pull", "--progress", "-v"]
        if r["rebase"] as? Bool == true { args.append("--rebase") } else { args.append("--no-rebase") }
        if r["ffonly"] as? Bool == true { args.append("--ff-only") }
        if r["tags"] as? Bool == false { args.append("--no-tags") }
        if r["prune"] as? Bool == true { args.append("--prune") }
        args.append(r["remote"] as? String ?? d.remote)
        if let b = r["branch"] as? String, !b.isEmpty { args.append(b) }
        GitProgressWindow.run("Pull", root: root, steps: [args], successButtons: [("Show Log", { LogWindow.show(root: root, path: nil) })])
    }

    static func fetch(_ root: URL) {
        guard let d = remoteDefaults(root), !d.remotes.isEmpty else { noRemote(); return }
        guard let r = Form.run(title: "Fetch", fields: [
            .popup("remote", "Remote:", ["- All -"] + d.remotes, d.remote),
            .check("prune", "Prune (--prune)", true),
            .check("tags", "Fetch all tags", true),
        ], ok: "Fetch") else { return }
        var args = ["fetch", "--progress", "-v"]
        if r["prune"] as? Bool == true { args.append("--prune") }
        if r["tags"] as? Bool == true { args.append("--tags") }
        let remote = r["remote"] as? String ?? d.remote
        if remote == "- All -" { args.append("--all") } else { args.append(remote) }
        GitProgressWindow.run("Fetch", root: root, steps: [args])
    }

    static func push(_ root: URL) {
        guard let d = remoteDefaults(root), !d.remotes.isEmpty else { noRemote(); return }
        let locals = Git.localBranches(root)
        guard let r = Form.run(title: "Push", message: "Push to remote", fields: [
            .combo("local", "Local:", locals, d.branch),
            .popup("remote", "Destination:", d.remotes, d.remote),
            .text("remoteBranch", "Remote Branch:", d.remoteBranch),
            .check("all", "Push all branches", false),
            .check("tags", "Include Tags", false),
            .check("force", "Force: May discard known changes (--force-with-lease)", false),
            .check("upstream", "Set upstream/track remote branch", Git.upstream(root) == nil),
        ], ok: "Push") else { return }
        var args = ["push", "--progress", "-v"]
        if r["force"] as? Bool == true { args.append("--force-with-lease") }
        if r["upstream"] as? Bool == true { args.append("--set-upstream") }
        if r["tags"] as? Bool == true { args.append("--tags") }
        args.append(r["remote"] as? String ?? d.remote)
        if r["all"] as? Bool == true { args.append("--all") }
        else {
            let l = r["local"] as? String ?? d.branch
            let rb = (r["remoteBranch"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? l
            args.append("refs/heads/\(l):refs/heads/\(rb)")
        }
        GitProgressWindow.run("Push", root: root, steps: [args])
    }

    static func sync(_ root: URL) { SyncWindow.show(root: root) }

    static func reflog(_ root: URL) {
        let r = Git.run(["reflog", "-n", "500", "--date=iso"], in: root)
        TextWindow.show("\(root.lastPathComponent) - Reflog", r.ok ? r.out : r.message)
    }

    static func stashSave(_ root: URL, done: @escaping () -> Void) {
        guard let r = Form.run(title: "Stash", fields: [
            .text("msg", "Message:", ""),
            .check("untracked", "Include untracked", false),
            .check("keepIndex", "Keep index", false),
        ], ok: "OK") else { return }
        var args = ["stash", "push"]
        if r["untracked"] as? Bool == true { args.append("--include-untracked") }
        if r["keepIndex"] as? Bool == true { args.append("--keep-index") }
        if let m = r["msg"] as? String, !m.isEmpty { args += ["-m", m] }
        GitProgressWindow.run("Stash Save", root: root, steps: [args], onFinish: done)
    }

    static func stashPop(_ root: URL, done: @escaping () -> Void) {
        GitProgressWindow.run("Stash Pop", root: root, steps: [["stash", "pop"]], onFinish: done)
    }

    static func stashList(_ root: URL, done: @escaping () -> Void) {
        let list = Git.lines(Git.run(["stash", "list"], in: root).out)
        guard !list.isEmpty else { Form.info("Stash List", "No stashes."); return }
        guard let r = Form.run(title: "Stash List", fields: [
            .popup("stash", "Stash:", list, list[0]),
            .popup("action", "Action:", ["Apply", "Pop", "Drop", "Show diff"], "Apply"),
        ]) else { return }
        let s = (r["stash"] as? String ?? list[0]).components(separatedBy: ":").first ?? "stash@{0}"
        switch r["action"] as? String {
        case "Pop": GitProgressWindow.run("Stash Pop", root: root, steps: [["stash", "pop", s]], onFinish: done)
        case "Drop":
            if Form.confirm("Drop stash", "Permanently drop \(s)?", ok: "Drop", destructive: true) {
                GitProgressWindow.run("Stash Drop", root: root, steps: [["stash", "drop", s]], onFinish: done)
            }
        case "Show diff": TextWindow.show(s, Git.run(["stash", "show", "-p", "--include-untracked", s], in: root).out)
        default: GitProgressWindow.run("Stash Apply", root: root, steps: [["stash", "apply", s]], onFinish: done)
        }
    }

    static func cleanup(_ root: URL, path: String, done: @escaping () -> Void) {
        guard let r = Form.run(title: "Clean up", message: "Remove files that are not under version control from \"\(path == "." ? root.lastPathComponent : path)\".", fields: [
            .popup("what", "Remove:", ["Untracked files and directories", "Untracked and ignored files (-x)", "Only ignored files (-X)"], "Untracked files and directories"),
            .check("dry", "Dry run (only show what would be removed)", true),
        ], ok: "Clean") else { return }
        var args = ["clean", "-d", "-f"]
        switch r["what"] as? String ?? "" {
        case let s where s.contains("-x"): args.append("-x")
        case let s where s.contains("-X"): args.append("-X")
        default: break
        }
        if r["dry"] as? Bool == true { args.append("-n") }
        args += ["--", path]
        GitProgressWindow.run("Clean up", root: root, steps: [args], onFinish: done)
    }

    static func switchCheckout(_ root: URL, done: @escaping () -> Void) {
        let locals = Git.localBranches(root)
        let remotes = Git.remoteBranches(root)
        let tags = Git.tags(root)
        let cur = Git.currentBranch(root) ?? ""
        guard let r = Form.run(title: "Switch/Checkout", message: "Current branch: \(cur.isEmpty ? "(detached)" : cur)", fields: [
            .combo("target", "Switch to:", locals + remotes + tags, locals.first { $0 != cur } ?? ""),
            .check("create", "Create new branch", false),
            .text("newName", "New branch name:", ""),
            .check("track", "Track (when switching to a remote branch)", true),
            .check("force", "Force (discard local changes)", false),
        ], ok: "OK") else { return }
        let target = r["target"] as? String ?? ""
        guard !target.isEmpty else { return }
        var args = ["checkout"]
        if r["force"] as? Bool == true { args.append("--force") }
        if r["create"] as? Bool == true, let n = r["newName"] as? String, !n.isEmpty {
            args += ["-b", n]
            if remotes.contains(target), r["track"] as? Bool == true { args.append("--track") }
            args.append(target)
        } else if remotes.contains(target), let slash = target.firstIndex(of: "/") {
            let local = String(target[target.index(after: slash)...])
            if locals.contains(local) { args.append(local) } else { args += ["-b", local, "--track", target] }
        } else {
            args.append(target)
        }
        GitProgressWindow.run("Switch/Checkout", root: root, steps: [args], onFinish: done)
    }

    static func merge(_ root: URL, done: @escaping () -> Void) {
        let cur = Git.currentBranch(root) ?? "HEAD"
        let opts = Git.localBranches(root).filter { $0 != cur } + Git.remoteBranches(root) + Git.tags(root)
        guard let r = Form.run(title: "Merge", message: "Merge into \"\(cur)\"", fields: [
            .combo("from", "From:", opts, opts.first ?? ""),
            .check("squash", "Squash", false),
            .check("noff", "No Fast Forward (--no-ff)", false),
            .check("nocommit", "No Commit", false),
            .multiline("msg", "Message:", ""),
        ], ok: "Merge") else { return }
        guard let from = r["from"] as? String, !from.isEmpty else { return }
        var args = ["merge"]
        if r["squash"] as? Bool == true { args.append("--squash") }
        if r["noff"] as? Bool == true { args.append("--no-ff") }
        if r["nocommit"] as? Bool == true { args.append("--no-commit") }
        if let m = r["msg"] as? String, !m.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { args += ["-m", m] }
        args.append(from)
        GitProgressWindow.run("Merge", root: root, steps: [args], onFinish: done)
    }

    static func createBranch(_ root: URL, at rev: String?, done: @escaping () -> Void) {
        let base = rev ?? "HEAD"
        guard let r = Form.run(title: "Create Branch", fields: [
            .text("name", "Branch:", ""),
            .combo("base", "Base On:", ["HEAD"] + Git.localBranches(root) + Git.remoteBranches(root) + Git.tags(root), base),
            .check("track", "Track", false),
            .check("force", "Force", false),
            .check("switch", "Switch to new branch", true),
        ], ok: "OK") else { return }
        guard let name = r["name"] as? String, !name.isEmpty else { return }
        let b = (r["base"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? base
        var args = ["branch"]
        if r["track"] as? Bool == true { args.append("--track") }
        if r["force"] as? Bool == true { args.append("--force") }
        args += [name, b]
        var steps = [args]
        if r["switch"] as? Bool == true { steps.append(["checkout", name]) }
        GitProgressWindow.run("Create Branch", root: root, steps: steps, onFinish: done)
    }

    static func createTag(_ root: URL, at rev: String?, done: @escaping () -> Void) {
        guard let r = Form.run(title: "Create Tag", fields: [
            .text("name", "Tag:", ""),
            .combo("base", "Base On:", ["HEAD"] + Git.localBranches(root) + Git.remoteBranches(root), rev ?? "HEAD"),
            .multiline("msg", "Message:", ""),
            .check("force", "Force", false),
        ], ok: "OK") else { return }
        guard let name = r["name"] as? String, !name.isEmpty else { return }
        var args = ["tag"]
        if r["force"] as? Bool == true { args.append("-f") }
        if let m = r["msg"] as? String, !m.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { args += ["-a", "-m", m] }
        args += [name, (r["base"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "HEAD"]
        GitProgressWindow.run("Create Tag", root: root, steps: [args], onFinish: done)
    }

    static func gitRemove(_ root: URL, rels: [String], keepLocal: Bool, done: @escaping () -> Void) {
        let what = rels.count == 1 ? "\"\(rels[0])\"" : "\(rels.count) items"
        guard Form.confirm(keepLocal ? "Delete (keep local)" : "Delete",
                           keepLocal ? "Remove \(what) from version control but keep the local files?" : "Delete \(what) from the working tree and from version control?",
                           ok: "Delete", destructive: !keepLocal) else { return }
        var args = ["rm", "-r"]
        if keepLocal { args.append("--cached") }
        args.append("--")
        args += rels
        GitProgressWindow.run("Delete", root: root, steps: [args], onFinish: done)
    }

    static func gitRename(_ root: URL, url: URL, done: @escaping () -> Void) {
        guard let r = Form.run(title: "Rename", fields: [.text("name", "New name:", url.lastPathComponent)]),
              let name = r["name"] as? String, !name.isEmpty, name != url.lastPathComponent else { return }
        let dst = url.deletingLastPathComponent().appendingPathComponent(name)
        GitProgressWindow.run("Rename", root: root, steps: [["mv", "--", Git.rel(url, root: root), Git.rel(dst, root: root)]], onFinish: done)
    }

    static func ignore(_ root: URL, patterns: [String], done: @escaping () -> Void) {
        let gi = root.appendingPathComponent(".gitignore")
        var s = (try? String(contentsOf: gi, encoding: .utf8)) ?? ""
        if !s.isEmpty && !s.hasSuffix("\n") { s += "\n" }
        s += patterns.joined(separator: "\n") + "\n"
        do { try s.write(to: gi, atomically: true, encoding: .utf8) } catch { NSAlert(error: error).runModal() }
        GitStatusCenter.notifyChanged(root)
        done()
    }

    static func clone(into dir: URL, done: @escaping () -> Void) {
        let pbURL = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let guess = (pbURL.hasPrefix("http") || pbURL.hasPrefix("git@") || pbURL.hasSuffix(".git")) ? pbURL : ""
        guard let r = Form.run(title: "Git Clone", fields: [
            .text("url", "URL:", guess),
            .text("dir", "Directory:", dir.path),
            .check("recursive", "Recursive (submodules)", true),
            .text("branch", "Branch (optional):", ""),
            .text("depth", "Depth (optional):", ""),
        ], ok: "Clone", width: 520) else { return }
        guard let url = r["url"] as? String, !url.isEmpty else { return }
        var name = (url as NSString).lastPathComponent
        if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
        let parent = URL(fileURLWithPath: ((r["dir"] as? String) ?? dir.path) as String)
        var args = ["clone", "--progress", "-v"]
        if r["recursive"] as? Bool == true { args.append("--recursive") }
        if let b = r["branch"] as? String, !b.isEmpty { args += ["--branch", b] }
        if let d = r["depth"] as? String, Int(d) != nil { args += ["--depth", d] }
        args += [url, parent.appendingPathComponent(name).path]
        GitProgressWindow.run("Clone", root: parent, steps: [args], onFinish: done)
    }

    static func initRepo(_ dir: URL, done: @escaping () -> Void) {
        guard let r = Form.run(title: "Git Create repository here", message: dir.path, fields: [
            .check("bare", "Make it Bare (No working directory)", false),
            .text("branch", "Initial branch:", "main"),
        ]) else { return }
        var args = ["init"]
        if r["bare"] as? Bool == true { args.append("--bare") }
        if let b = r["branch"] as? String, !b.isEmpty { args += ["-b", b] }
        let res = Git.run(args, in: dir)
        Form.info(res.ok ? "Git Create repository" : "Error", res.ok ? "Empty Git repository created in\n\(dir.path)" : res.message)
        done()
    }

    static func settings(root: URL?) {
        let name = Git.config("user.name", in: root, global: true)
        let email = Git.config("user.email", in: root, global: true)
        var fields: [FormField] = [
            .note("Global settings (~/.gitconfig)"),
            .text("name", "Name:", name),
            .text("email", "Email:", email),
        ]
        if let root {
            fields += [
                .note("Repository settings for \(root.lastPathComponent) (leave empty to inherit)"),
                .text("rname", "Name:", Git.run(["config", "--local", "--get", "user.name"], in: root).out.trimmingCharacters(in: .whitespacesAndNewlines)),
                .text("remail", "Email:", Git.run(["config", "--local", "--get", "user.email"], in: root).out.trimmingCharacters(in: .whitespacesAndNewlines)),
            ]
        }
        guard let r = Form.run(title: "TortoiseGit Settings", fields: fields, ok: "Save") else { return }
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if let n = r["name"] as? String, n != name { Git.run(["config", "--global", "user.name", n], in: home) }
        if let e = r["email"] as? String, e != email { Git.run(["config", "--global", "user.email", e], in: home) }
        if let root {
            for (k, key) in [("rname", "user.name"), ("remail", "user.email")] {
                let v = r[k] as? String ?? ""
                if v.isEmpty { Git.run(["config", "--local", "--unset", key], in: root) } else { Git.run(["config", "--local", key, v], in: root) }
            }
        }
    }

    /// Installs Git Credential Manager via Homebrew (same browser sign-in TortoiseGit uses on Windows).
    static let gcmPath = "/usr/local/share/gcm-core/git-credential-manager"

    private static let fetchGCMScript = """
    set -e
    OUT="$1"
    case "$(uname -m)" in arm64) ARCH=arm64 ;; *) ARCH=x64 ;; esac
    URL=$(/usr/bin/curl -fsSL https://api.github.com/repos/git-ecosystem/git-credential-manager/releases/latest \\
      | grep -o "\\"browser_download_url\\": *\\"[^\\"]*gcm-osx-$ARCH-[0-9.]*\\.pkg\\"" | head -1 | sed 's/.*"\\(https[^"]*\\)"/\\1/')
    [ -n "$URL" ] || { echo "Could not find a macOS installer in the latest release."; exit 1; }
    echo "$URL"
    /usr/bin/curl -fsSL -o "$OUT" "$URL"
    /usr/sbin/pkgutil --check-signature "$OUT" | grep -q "Developer ID Installer: Microsoft Corporation" \\
      || { echo "The installer is not signed by Microsoft; not installing."; exit 1; }
    echo "Signed by Microsoft Corporation."
    """

    /// Downloads Microsoft's signed installer and installs it via the standard macOS administrator prompt.
    static func installGCM(confirm: Bool = true, then: (() -> Void)? = nil) {
        guard !confirm || Form.confirm("Install Git Credential Manager",
                                       "Explorer will download Git Credential Manager from Microsoft and install it. macOS will ask for your Mac password.",
                                       ok: "Install") else { return }
        let pkg = FileManager.default.temporaryDirectory.appendingPathComponent("gcm-\(UUID().uuidString).pkg").path
        let apple = "do shell script \"/usr/sbin/installer -pkg \" & quoted form of \"\(pkg)\" & \" -target /\" with administrator privileges with prompt \"Explorer wants to install Git Credential Manager.\""
        GitProgressWindow.run("Install Git Credential Manager", root: URL(fileURLWithPath: NSHomeDirectory()), steps: [
            ["#Downloading Git Credential Manager", "/bin/sh", "-c", fetchGCMScript, "sh", pkg],
            ["#Installing (macOS asks for your password)", "/usr/bin/osascript", "-e", apple],
            ["#Configuring git to use it", gcmPath, "configure"],
        ]) {
            try? FileManager.default.removeItem(atPath: pkg)
            if FileManager.default.isExecutableFile(atPath: gcmPath) { then?() }
        }
    }

    static func about() {
        let v = Git.run(["--version"], in: URL(fileURLWithPath: NSHomeDirectory())).out.trimmingCharacters(in: .whitespacesAndNewlines)
        Form.info("Explorer — Git integration", "TortoiseGit-style integration for Explorer for Mac.\n\nUsing \(v)\n\(Git.path)")
    }
}


/// Detects network operations against hosts that reject account passwords, when no browser sign-in is available.
enum GitSignIn {
    /// Hosts where Git Credential Manager can sign in through the browser and passwords don't work (reliably).
    static let browserHosts: [(suffix: String, name: String)] = [
        ("github.com", "GitHub"), ("gitlab.com", "GitLab"), ("bitbucket.org", "Bitbucket"),
        ("dev.azure.com", "Azure DevOps"), ("visualstudio.com", "Azure DevOps"),
    ]

    static func hostNeedingSignIn(steps: [[String]], root: URL) -> (host: String, name: String)? {
        guard !FileManager.default.isExecutableFile(atPath: GitUI.gcmPath) else { return nil }
        for urlString in remoteURLs(steps: steps, root: root) {
            guard let comps = URLComponents(string: urlString), comps.scheme?.lowercased() == "https",
                  let host = comps.host?.lowercased(),
                  let match = browserHosts.first(where: { host == $0.suffix || host.hasSuffix("." + $0.suffix) }) else { continue }
            if comps.password?.isEmpty == false { continue }          // credentials embedded in the URL
            if hasStoredCredential(host: host) { continue }           // e.g. a token already in the keychain
            return (host, match.name)
        }
        return nil
    }

    /// The remote URLs the given git steps will talk to.
    private static func remoteURLs(steps: [[String]], root: URL) -> [String] {
        var urls: [String] = []
        for step in steps {
            guard let cmd = step.first, ["clone", "pull", "fetch", "push"].contains(cmd) else { continue }
            let operands = step.dropFirst().filter { !$0.hasPrefix("-") }
            if cmd == "clone" {
                if operands.count >= 1 { urls.append(operands[operands.count >= 2 ? operands.count - 2 : 0]) }
                continue
            }
            let remotes = Git.remotes(root)
            var names: [String] = []
            if step.contains("--all") { names = remotes }
            else if let first = operands.first { names = [first] }
            else if let up = Git.upstream(root) { names = [up.remote] }
            else if remotes.contains("origin") { names = ["origin"] }
            for n in names {
                if remotes.contains(n) {
                    let u = Git.run(["remote", "get-url", "--push", n], in: root).out.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !u.isEmpty { urls.append(u) }
                } else {
                    urls.append(n)   // a URL given directly
                }
            }
        }
        return urls
    }

    /// Asks the configured credential helpers (keychain etc.) without ever prompting.
    private static func hasStoredCredential(host: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Git.path)
        p.arguments = ["credential", "fill"]
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env.removeValue(forKey: "GIT_ASKPASS")
        env.removeValue(forKey: "SSH_ASKPASS")
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        input.fileHandleForWriting.write(Data("protocol=https\nhost=\(host)\n\n".utf8))
        try? input.fileHandleForWriting.close()
        let out = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return p.terminationStatus == 0 && out.contains("password=")
    }

    static func ask(host: (host: String, name: String), proceed: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = "Sign in to \(host.name)"
        a.informativeText = "\(host.name) needs a browser sign-in. Install Git Credential Manager once and your browser opens to sign in, like TortoiseGit on Windows."
        a.addButton(withTitle: "Install and Continue")
        a.addButton(withTitle: "Use a Token Instead")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: GitUI.installGCM(confirm: false, then: proceed)
        case .alertSecondButtonReturn: proceed()
        default: break
        }
    }
}
