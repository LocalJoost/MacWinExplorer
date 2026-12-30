import AppKit
import ExplorerCore

/// File operations with Explorer semantics (conflict prompts, "- Copy" names, undo).
final class FileOps {
    static let shared = FileOps()
    private let fm = FileManager.default

    // MARK: Undo

    struct UndoEntry { let name: String; let isTrashUndo: Bool; let undo: () -> Void; let redo: (() -> Void)? }
    private(set) var undoStack: [UndoEntry] = []
    private(set) var redoStack: [UndoEntry] = []

    func record(_ name: String, isTrashUndo: Bool = false, undo: @escaping () -> Void, redo: (() -> Void)? = nil) {
        undoStack.append(UndoEntry(name: name, isTrashUndo: isTrashUndo, undo: undo, redo: redo))
        if undoStack.count > 50 { undoStack.removeFirst() }
        redoStack.removeAll()
    }
    func clearTrashUndoEntries() {
        undoStack.removeAll { $0.isTrashUndo }
        redoStack.removeAll { $0.isTrashUndo }
    }
    var undoName: String? { undoStack.last?.name }
    var redoName: String? { redoStack.last?.name }
    func undo() {
        guard let e = undoStack.popLast() else { NSSound.beep(); return }
        e.undo()
        if e.redo != nil { redoStack.append(e) }
    }
    func redo() {
        guard let e = redoStack.popLast(), let r = e.redo else { NSSound.beep(); return }
        r()
        undoStack.append(e)
    }

    // MARK: Clipboard (cut is tracked by us; Finder-compatible URLs on the pasteboard)

    private(set) var cutURLs: Set<URL> = []
    private var cutChangeCount = -1

    func setClipboard(_ urls: [URL], cut: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls.map { $0 as NSURL })
        pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        cutURLs = cut ? Set(urls.map(\.standardizedFileURL)) : []
        cutChangeCount = pb.changeCount
        NotificationCenter.default.post(name: .clipboardChanged, object: nil)
    }

    func isCut(_ url: URL) -> Bool {
        guard !cutURLs.isEmpty else { return false }
        if NSPasteboard.general.changeCount != cutChangeCount { cutURLs = []; return false }
        return cutURLs.contains(url)
    }

    var clipboardURLs: [URL] { fileURLs(from: NSPasteboard.general) }
    var canPaste: Bool { NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) }

    func paste(into dir: URL, window: NSWindow?, completion: @escaping ([URL]) -> Void) {
        let urls = clipboardURLs
        guard !urls.isEmpty else { return }
        let wasCut = !cutURLs.isEmpty && NSPasteboard.general.changeCount == cutChangeCount
        if wasCut {
            move(urls, to: dir, window: window) { res in
                self.cutURLs = []
                NotificationCenter.default.post(name: .clipboardChanged, object: nil)
                completion(res)
            }
        } else {
            copy(urls, to: dir, window: window, completion: completion)
        }
    }

    // MARK: Naming helpers

    func uniqueName(in dir: URL, base: String, ext: String, firstSuffix: String = "", numbered: (Int) -> String) -> URL {
        func make(_ name: String) -> URL { dir.appendingPathComponent(ext.isEmpty ? name : name + "." + ext) }
        var u = make(base + firstSuffix)
        var n = 2
        while fm.fileExists(atPath: u.path) || (try? u.checkResourceIsReachable()) == true {
            u = make(base + numbered(n))
            n += 1
        }
        return u
    }

    private func copyName(for src: URL, in dir: URL) -> URL {
        let isDir = src.isDirectoryOnDisk && !NSWorkspace.shared.isFilePackage(atPath: src.path)
        let ext = isDir ? "" : src.pathExtension
        let base = isDir ? src.lastPathComponent : src.deletingPathExtension().lastPathComponent
        return uniqueName(in: dir, base: base, ext: ext, firstSuffix: " - Copy") { " - Copy (\($0))" }
    }

    private func keepBothName(for src: URL, in dir: URL) -> URL {
        let isDir = src.isDirectoryOnDisk && !NSWorkspace.shared.isFilePackage(atPath: src.path)
        let ext = isDir ? "" : src.pathExtension
        let base = isDir ? src.lastPathComponent : src.deletingPathExtension().lastPathComponent
        return uniqueName(in: dir, base: base, ext: ext, firstSuffix: " (2)") { " (\($0 + 1))" }
    }

    // MARK: Copy / Move

    enum ConflictChoice { case replace, skip, keepBoth, cancel }

    private func askConflict(count: Int, sample: String, dest: URL, window: NSWindow?) -> ConflictChoice {
        let a = NSAlert()
        a.messageText = "Replace or Skip Files"
        a.informativeText = count == 1
            ? "The destination \"\(dest.lastPathComponent)\" already has a file named \"\(sample)\"."
            : "The destination \"\(dest.lastPathComponent)\" already has \(count) items with the same names."
        a.addButton(withTitle: count == 1 ? "Replace the file in the destination" : "Replace the files in the destination")
        a.addButton(withTitle: count == 1 ? "Skip this file" : "Skip these files")
        a.addButton(withTitle: "Keep both")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: return .replace
        case .alertSecondButtonReturn: return .skip
        case .alertThirdButtonReturn: return .keepBoth
        default: return .cancel
        }
    }

    private struct Plan { var pairs: [(URL, URL)]; var replaced: [URL] }

    private func plan(_ urls: [URL], to dir: URL, isCopy: Bool, window: NSWindow?) -> Plan? {
        var pairs: [(URL, URL)] = []
        var conflicts: [(URL, URL)] = []
        for raw in urls {
            let src = raw.standardizedFileURL
            if src == dir.standardizedFileURL || src.isAncestor(of: dir) {
                let a = NSAlert()
                a.messageText = "The destination folder is a subfolder of the source folder."
                a.informativeText = src.lastPathComponent
                a.runModal()
                continue
            }
            let sameDir = src.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path
            if sameDir {
                if isCopy { pairs.append((src, copyName(for: src, in: dir))) }
                continue
            }
            let dst = dir.appendingPathComponent(src.lastPathComponent)
            if fm.fileExists(atPath: dst.path) { conflicts.append((src, dst)) } else { pairs.append((src, dst)) }
        }
        var replaced: [URL] = []
        if !conflicts.isEmpty {
            switch askConflict(count: conflicts.count, sample: conflicts[0].0.lastPathComponent, dest: dir, window: window) {
            case .cancel: return nil
            case .skip: break
            case .replace:
                pairs += conflicts
                replaced = conflicts.map(\.1)
            case .keepBoth:
                pairs += conflicts.map { ($0.0, keepBothName(for: $0.0, in: dir)) }
            }
        }
        return Plan(pairs: pairs, replaced: replaced)
    }

    func copy(_ urls: [URL], to dir: URL, window: NSWindow?, completion: @escaping ([URL]) -> Void = { _ in }) {
        guard let p = plan(urls, to: dir, isCopy: true, window: window), !p.pairs.isEmpty else { completion([]); return }
        execute(p, verb: "Copying", window: window, op: { src, dst, onCancel in
            try FileTransfer.copyItem(at: src, to: dst, fileManager: self.fm, registerCancel: onCancel)
        }) { done in
            if !done.isEmpty {
                self.record("Undo Copy", undo: { for (_, d) in done { try? self.fm.trashItem(at: d, resultingItemURL: nil) } })
            }
            completion(done.map(\.1))
        }
    }

    func move(_ urls: [URL], to dir: URL, window: NSWindow?, completion: @escaping ([URL]) -> Void = { _ in }) {
        guard let p = plan(urls, to: dir, isCopy: false, window: window), !p.pairs.isEmpty else { completion([]); return }
        execute(p, verb: "Moving", window: window, op: { src, dst, onCancel in
            try FileTransfer.moveItem(at: src, to: dst, fileManager: self.fm, registerCancel: onCancel)
        }) { done in
            if !done.isEmpty {
                self.record("Undo Move", undo: {
                    for (s, d) in done { try? self.fm.moveItem(at: d, to: s) }
                }, redo: {
                    for (s, d) in done { try? self.fm.moveItem(at: s, to: d) }
                })
            }
            completion(done.map(\.1))
        }
    }

    func restoreMoves(_ rawPairs: [(src: URL, dst: URL)], window: NSWindow?, completion: @escaping ([URL]) -> Void = { _ in }) {
        var pairs: [(URL, URL)] = []
        var conflicts: [(URL, URL)] = []
        for (rawSrc, rawDst) in rawPairs {
            let src = rawSrc.standardizedFileURL
            let dst = rawDst.standardizedFileURL
            if fm.fileExists(atPath: dst.path) { conflicts.append((src, dst)) } else { pairs.append((src, dst)) }
        }
        var replaced: [URL] = []
        if !conflicts.isEmpty {
            let sampleDest = conflicts[0].1.deletingLastPathComponent()
            switch askConflict(count: conflicts.count, sample: conflicts[0].1.lastPathComponent, dest: sampleDest, window: window) {
            case .cancel: completion([]); return
            case .skip: break
            case .replace:
                pairs += conflicts
                replaced = conflicts.map(\.1)
            case .keepBoth:
                pairs += conflicts.map { (src, dst) in
                    let isDir = src.isDirectoryOnDisk && !NSWorkspace.shared.isFilePackage(atPath: src.path)
                    let ext = isDir ? "" : dst.pathExtension
                    let base = isDir ? dst.lastPathComponent : dst.deletingPathExtension().lastPathComponent
                    let unique = uniqueName(in: dst.deletingLastPathComponent(), base: base, ext: ext, firstSuffix: " (2)") { " (\($0 + 1))" }
                    return (src, unique)
                }
            }
        }
        guard !pairs.isEmpty else { completion([]); return }
        let p = Plan(pairs: pairs, replaced: replaced)
        execute(p, verb: "Restoring", window: window, op: { src, dst, onCancel in
            try FileTransfer.moveItem(at: src, to: dst, fileManager: self.fm, registerCancel: onCancel)
        }) { done in
            completion(done.map(\.0))
        }
    }

    private func execute(_ plan: Plan, verb: String, window: NSWindow?, op: @escaping (URL, URL, @escaping (@escaping () -> Void) -> Void) throws -> Void, completion: @escaping ([(URL, URL)]) -> Void) {
        let progress = OperationProgress(title: "\(verb) \(Fmt.items(plan.pairs.count))", total: plan.pairs.count)
        let showTimer = DispatchWorkItem { progress.show() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: showTimer)
        DispatchQueue.global(qos: .userInitiated).async {
            var done: [(URL, URL)] = []
            var errors: [String] = []
            for r in plan.replaced {
                var res: NSURL?
                if (try? self.fm.trashItem(at: r, resultingItemURL: &res)) != nil, let t = res as URL? {
                    TrashService.shared.recordOrigin(trashed: t, original: r)
                }
            }
            for (i, (s, d)) in plan.pairs.enumerated() {
                if progress.cancelled { break }
                DispatchQueue.main.async { progress.update(i, name: s.lastPathComponent, dest: d.deletingLastPathComponent().lastPathComponent) }
                do {
                    try op(s, d) { cancelHandler in progress.setActiveCancel(cancelHandler) }
                    progress.setActiveCancel(nil)
                    done.append((s, d))
                } catch {
                    progress.setActiveCancel(nil)
                    if !progress.cancelled {
                        errors.append("\(s.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }
            DispatchQueue.main.async {
                showTimer.cancel()
                progress.close()
                if !errors.isEmpty {
                    let past: String
                    switch verb {
                    case "Copying": past = "copied"
                    case "Restoring": past = "restored"
                    default: past = "moved"
                    }
                    let a = NSAlert()
                    a.messageText = "Some items could not be \(past)"
                    a.informativeText = errors.prefix(10).joined(separator: "\n")
                    a.alertStyle = .warning
                    a.runModal()
                }
                completion(done)
            }
        }
    }

    // MARK: Delete

    func trash(_ urls: [URL], window: NSWindow?, completion: @escaping () -> Void = {}) {
        guard !urls.isEmpty else { completion(); return }
        var done: [(URL, URL)] = []
        var errors: [String] = []
        for u in urls {
            var res: NSURL?
            do {
                try fm.trashItem(at: u, resultingItemURL: &res)
                if let r = res as URL? {
                    done.append((u, r))
                    TrashService.shared.recordOrigin(trashed: r, original: u)
                }
            } catch { errors.append("\(u.lastPathComponent): \(error.localizedDescription)") }
        }
        if !done.isEmpty {
            record("Undo Delete", isTrashUndo: true, undo: {
                for (orig, t) in done {
                    if (try? self.fm.moveItem(at: t, to: orig)) != nil {
                        TrashService.shared.removeOrigins(for: [t])
                    }
                }
                TrashService.shared.refreshState(forceNotify: true)
            })
            TrashService.shared.refreshState(forceNotify: true)
        }
        if !errors.isEmpty {
            let a = NSAlert()
            a.messageText = "Could not move to Recycle Bin"
            a.informativeText = errors.joined(separator: "\n")
            a.runModal()
        }
        completion()
    }

    func deletePermanently(_ urls: [URL], window: NSWindow?, completion: @escaping () -> Void = {}) {
        guard !urls.isEmpty else { completion(); return }
        let a = NSAlert()
        a.alertStyle = .warning
        if urls.count == 1 {
            let u = urls[0]
            let isFolder = u.isDirectoryOnDisk && !NSWorkspace.shared.isFilePackage(atPath: u.path)
            a.messageText = isFolder ? "Delete Folder" : "Delete File"
            a.informativeText = isFolder
                ? "Are you sure you want to permanently delete the folder \"\(u.lastPathComponent)\" and all of its contents?\n\nYou can't undo this action."
                : "Are you sure you want to permanently delete \"\(u.lastPathComponent)\"?\n\nYou can't undo this action."
        } else {
            a.messageText = "Delete Multiple Items"
            a.informativeText = "Are you sure you want to permanently delete these \(urls.count) items?\n\nYou can't undo this action."
        }
        let delBtn = a.addButton(withTitle: "Delete")
        delBtn.hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }

        let progress = OperationProgress(title: "Deleting \(Fmt.items(urls.count))", total: urls.count)
        let showTimer = DispatchWorkItem { progress.show() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: showTimer)

        DispatchQueue.global(qos: .userInitiated).async {
            var removed: [URL] = []
            var errors: [String] = []
            for (i, u) in urls.enumerated() {
                if progress.cancelled { break }
                DispatchQueue.main.async { progress.update(i, name: u.lastPathComponent, dest: "") }
                do {
                    try self.fm.removeItem(at: u)
                    removed.append(u)
                } catch {
                    errors.append("\(u.lastPathComponent): \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                showTimer.cancel()
                progress.close()
                if !removed.isEmpty {
                    let anyInTrash = removed.contains { TrashService.shared.isInsideTrash($0) }
                    if anyInTrash {
                        TrashService.shared.removeOrigins(for: removed)
                        TrashService.shared.refreshState(forceNotify: true)
                    }
                }
                if !errors.isEmpty {
                    let e = NSAlert()
                    e.alertStyle = .warning
                    e.messageText = "Some items could not be deleted"
                    e.informativeText = errors.prefix(10).joined(separator: "\n")
                    e.runModal()
                }
                completion()
            }
        }
    }

    // MARK: Rename / create

    static let invalidChars = CharacterSet(charactersIn: "/:")

    @discardableResult
    func rename(_ url: URL, to newName: String, window: NSWindow?) -> URL? {
        if newName.rangeOfCharacter(from: Self.invalidChars) != nil {
            let a = NSAlert(); a.messageText = "A file name can't contain any of the following characters:\n / :"; a.runModal()
            return nil
        }
        let dst = url.deletingLastPathComponent().appendingPathComponent(newName)
        if dst.path == url.path { return url }
        let caseOnly = dst.path.lowercased() == url.path.lowercased()
        if !caseOnly && fm.fileExists(atPath: dst.path) {
            let a = NSAlert()
            a.messageText = "Rename"
            a.informativeText = "There is already a file with the same name in this location: \"\(newName)\"."
            a.runModal()
            return nil
        }
        do {
            try fm.moveItem(at: url, to: dst)
            record("Undo Rename", undo: { try? self.fm.moveItem(at: dst, to: url) }, redo: { try? self.fm.moveItem(at: url, to: dst) })
            return dst
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    func newFolder(in dir: URL) -> URL? {
        let u = uniqueName(in: dir, base: "New folder", ext: "") { " (\($0))" }
        do {
            try fm.createDirectory(at: u, withIntermediateDirectories: false)
            record("Undo New", undo: { try? self.fm.trashItem(at: u, resultingItemURL: nil) })
            return u
        } catch { NSAlert(error: error).runModal(); return nil }
    }

    func newFile(in dir: URL, base: String, ext: String, contents: Data) -> URL? {
        let u = uniqueName(in: dir, base: base, ext: ext) { " (\($0))" }
        guard fm.createFile(atPath: u.path, contents: contents) else {
            let a = NSAlert(); a.messageText = "Could not create \(u.lastPathComponent)"; a.runModal(); return nil
        }
        record("Undo New", undo: { try? self.fm.trashItem(at: u, resultingItemURL: nil) })
        return u
    }

    func createShortcut(_ url: URL) -> URL? {
        let dir = url.deletingLastPathComponent()
        let u = uniqueName(in: dir, base: url.lastPathComponent + " - Shortcut", ext: "") { " - Shortcut (\($0))" }
        do {
            try fm.createSymbolicLink(at: u, withDestinationURL: url)
            record("Undo New", undo: { try? self.fm.removeItem(at: u) })
            return u
        } catch { NSAlert(error: error).runModal(); return nil }
    }

    // MARK: ZIP

    func compress(_ urls: [URL], completion: @escaping (URL?) -> Void) {
        guard let first = urls.first else { return }
        let dir = first.deletingLastPathComponent()
        let base = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : dir.lastPathComponent
        let dest = uniqueName(in: dir, base: base, ext: "zip") { " (\($0))" }
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            p.currentDirectoryURL = dir
            p.arguments = ["-r", "-y", "-q", "-X", dest.path] + urls.map(\.lastPathComponent)
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
            DispatchQueue.main.async { completion(p.terminationStatus == 0 ? dest : nil) }
        }
    }

    func extract(_ zip: URL, completion: @escaping (URL?) -> Void) {
        let dir = zip.deletingLastPathComponent()
        let dest = uniqueName(in: dir, base: zip.deletingPathExtension().lastPathComponent, ext: "") { " (\($0))" }
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", zip.path, dest.path]
            try? p.run(); p.waitUntilExit()
            DispatchQueue.main.async { completion(p.terminationStatus == 0 ? dest : nil) }
        }
    }
}

/// Small progress window like Explorer's copy dialog.
final class OperationProgress {
    private var panel: NSPanel?
    private let bar = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")
    private let sub = NSTextField(labelWithString: "")
    private let title: String
    private let total: Int
    private let lock = NSLock()
    private var activeCancel: (() -> Void)?
    private(set) var cancelled = false

    init(title: String, total: Int) { self.title = title; self.total = total }

    func setActiveCancel(_ handler: (() -> Void)?) {
        lock.lock()
        activeCancel = handler
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled { handler?() }
    }

    func show() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 130), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        p.title = title
        p.isReleasedWhenClosed = false
        let v = NSView()
        label.stringValue = title
        label.font = NSFont.systemFont(ofSize: 14)
        sub.textColor = .secondaryLabelColor
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = Double(max(1, total))
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(doCancel))
        for x in [label, sub, bar, cancel] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: v.topAnchor, constant: 16),
            label.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -20),
            sub.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            sub.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            sub.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -20),
            bar.topAnchor.constraint(equalTo: sub.bottomAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            bar.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            cancel.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
            cancel.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
        ])
        p.contentView = v
        p.center()
        p.makeKeyAndOrderFront(nil)
        panel = p
    }

    func update(_ i: Int, total: Int? = nil, name: String, dest: String) {
        if let total { bar.maxValue = Double(max(1, total)) }
        bar.doubleValue = Double(i)
        sub.stringValue = dest.isEmpty ? name : "\(name) → \(dest)"
    }

    func close() { panel?.close(); panel = nil }
    @objc private func doCancel() {
        lock.lock()
        cancelled = true
        let handler = activeCancel
        lock.unlock()
        handler?()
    }
}
