import AppKit

/// Builds the TortoiseGit-style context menu entries.
enum GitMenu {
    static let green = NSColor(hex: 0x1E9E3E)
    static let blue = NSColor(hex: 0x2B6CC4)
    static let red = NSColor(hex: 0xC4402B)

    static func add(to m: NSMenu, urls: [URL], background: Bool, tab: TabController?) {
        guard let first = urls.first else { return }
        let refresh: () -> Void = { [weak tab] in tab?.refresh(nil) }

        guard let root = Git.repoRoot(for: first) else {
            let dir = background ? first : (urls.count == 1 && first.isDirectoryOnDisk ? first : first.deletingLastPathComponent())
            m.add("Git Clone...", "square.and.arrow.down.on.square", color: blue) { GitUI.clone(into: dir, done: refresh) }
            m.add("Git Create repository here...", "plus.rectangle.on.folder", color: green) { GitUI.initRepo(dir, done: refresh) }
            let t = m.sub("TortoiseGit", "tortoise.fill", color: green)
            if !FileManager.default.isExecutableFile(atPath: GitUI.gcmPath) { t.add("Install Git Credential Manager...", "key") { GitUI.installGCM() } }
            t.add("Settings", "gearshape") { GitUI.settings(root: nil) }
            t.add("About", "info.circle") { GitUI.about() }
            return
        }

        let st = GitStatusCenter.shared.cached(root)
        let isDirs = urls.map { $0.isDirectoryOnDisk }
        let statuses = zip(urls, isDirs).map { st?.status(for: $0.0, isDir: $0.1) ?? .normal }
        let rels = urls.map { Git.rel($0, root: root) }
        let specs = rels.map { $0 == "." ? "." : $0 }
        let branch = Git.currentBranch(root) ?? "detached HEAD"
        let single = urls.count == 1 ? urls[0] : nil
        let singleFile = single != nil && !isDirs[0] ? single : nil
        let anyUnversioned = statuses.contains(.unversioned) || isDirs.contains(true)
        let anyVersioned = statuses.contains { $0 != .unversioned && $0 != .ignored }
        let anyModified = statuses.contains { $0 >= .added } || isDirs.contains(true)
        let hasStash = FileManager.default.fileExists(atPath: Git.gitDir(root).appendingPathComponent("logs/refs/stash").path)
            || FileManager.default.fileExists(atPath: Git.gitDir(root).appendingPathComponent("refs/stash").path)
        let conflicts = statuses.contains(.conflicted) || st?.overall == .conflicted

        m.add("Git Sync...", "arrow.triangle.2.circlepath", color: green) { GitUI.sync(root) }
        m.add("Git Commit -> \"\(branch)\"...", "checkmark.circle.fill", color: green) { GitUI.commit(root, pathspecs: specs) }
        let t = m.sub("TortoiseGit", "tortoise.fill", color: green)

        t.add("Pull...", "arrow.down.circle", color: blue) { GitUI.pull(root) }
        t.add("Fetch...", "arrow.down.to.line.circle", color: blue) { GitUI.fetch(root) }
        t.add("Push...", "arrow.up.circle", color: blue) { GitUI.push(root) }
        t.sep()
        if let f = singleFile {
            let rel = Git.rel(f, root: root)
            let s = statuses[0]
            t.add("Diff", "rectangle.split.2x1", enabled: s >= .added) { DiffWindow.showWorkingTree(root: root, rel: rel) }
            t.add("Diff with previous version", "rectangle.split.2x1", enabled: s != .unversioned && s != .ignored) { DiffWindow.showPrevious(root: root, rel: rel) }
            t.sep()
        } else if anyModified {
            t.add("Diff", "rectangle.split.2x1") { GitUI.checkForModifications(root, pathspecs: specs) }
            t.sep()
        }
        t.add("Show log", "list.bullet.rectangle", color: blue) { LogWindow.show(root: root, path: specs == ["."] ? nil : specs.first) }
        t.add("Show Reflog", "clock.arrow.circlepath") { GitUI.reflog(root) }
        t.add("Check for modifications", "magnifyingglass.circle") { GitUI.checkForModifications(root, pathspecs: specs) }
        t.sep()
        t.add("Stash Save", "tray.and.arrow.down") { GitUI.stashSave(root, done: refresh) }
        t.add("Stash Pop", "tray.and.arrow.up", enabled: hasStash) { GitUI.stashPop(root, done: refresh) }
        t.add("Stash List", "tray.full", enabled: hasStash) { GitUI.stashList(root, done: refresh) }
        t.sep()
        t.add("Resolve...", "exclamationmark.triangle", color: NSColor(hex: 0xF29B11), enabled: conflicts) { GitUI.resolve(root, pathspecs: specs, done: refresh) }
        t.add("Revert...", "arrow.uturn.backward.circle", color: red, enabled: anyModified) { GitUI.revert(root, pathspecs: specs, done: refresh) }
        t.add("Clean up...", "sparkles") { GitUI.cleanup(root, path: specs.first ?? ".", done: refresh) }
        t.sep()
        t.add("Switch/Checkout...", "arrow.triangle.branch") { GitUI.switchCheckout(root, done: refresh) }
        t.add("Merge...", "arrow.triangle.merge") { GitUI.merge(root, done: refresh) }
        if Git.isMergeInProgress(root) {
            t.add("Abort Merge", "xmark.octagon", color: red) { GitProgressWindow.run("Abort Merge", root: root, steps: [["merge", "--abort"]], onFinish: refresh) }
        }
        t.add("Create Branch...", "plus.diamond") { GitUI.createBranch(root, at: nil, done: refresh) }
        t.add("Create Tag...", "tag") { GitUI.createTag(root, at: nil, done: refresh) }
        t.sep()
        if let f = singleFile, statuses[0] != .unversioned {
            t.add("Blame", "person.text.rectangle") { BlameWindow.show(root: root, rel: Git.rel(f, root: root)) }
            t.sep()
        }
        t.add("Add...", "plus.circle", color: blue, enabled: anyUnversioned) { GitUI.add(root, pathspecs: specs, done: refresh) }
        if anyVersioned && !background && !rels.contains(".") {
            t.add("Delete", "trash") { GitUI.gitRemove(root, rels: rels, keepLocal: false, done: refresh) }
            t.add("Delete (keep local)", "trash.slash") { GitUI.gitRemove(root, rels: rels, keepLocal: true, done: refresh) }
            if let s = single, !rels.contains(".") {
                t.add("Rename...", "pencil") { GitUI.gitRename(root, url: s, done: refresh) }
            }
        }
        if !background, statuses.contains(where: { $0 == .unversioned }) || isDirs.contains(true) {
            let ig = t.sub("Add to ignore list", "eye.slash")
            let names = rels.filter { $0 != "." }
            if !names.isEmpty {
                ig.add(names.count == 1 ? (names[0] as NSString).lastPathComponent : "\(names.count) items") { GitUI.ignore(root, patterns: names.map { "/" + $0 }, done: refresh) }
                let exts = Set(names.compactMap { n -> String? in let e = (n as NSString).pathExtension; return e.isEmpty ? nil : "*." + e })
                for e in exts.sorted() { ig.add(e) { GitUI.ignore(root, patterns: [e], done: refresh) } }
            }
        }
        t.sep()
        t.add("Open in GitHub Desktop", "arrow.up.forward.app", enabled: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.github.GitHubClient") != nil) {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.github.GitHubClient") {
                NSWorkspace.shared.open([root], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
        }
        t.sep()
        if !FileManager.default.isExecutableFile(atPath: GitUI.gcmPath) { t.add("Install Git Credential Manager...", "key") { GitUI.installGCM() } }
        t.add("Settings", "gearshape") { GitUI.settings(root: root) }
        t.add("About", "info.circle") { GitUI.about() }
    }
}
