import AppKit
import ExplorerCore

enum TrashListResult {
    case ok([FileItem])
    case permissionDenied(URL)
    case error(String)
}

enum TrashState: Equatable {
    case unknown
    case empty
    case nonEmpty(Int)
}

/// Manages unified macOS Trash (`~/.Trash` + `/Volumes/*/.Trashes/<uid>`), live watchers,
/// Restore / Put Back, Empty Recycle Bin, and graceful Full Disk Access handling.
final class TrashService {
    static let shared = TrashService()

    let store = TrashOriginStore()
    private(set) var state: TrashState = .unknown
    private var originalCache: [URL: URL] = [:]
    private var watcher: FSWatcher?
    private var watchDebounce: DispatchWorkItem?

    var homeTrashURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash")
            .standardizedFileURL
    }

    var hasItems: Bool? {
        switch state {
        case .empty: return false
        case .nonEmpty(let n): return n > 0
        case .unknown: return nil
        }
    }

    /// True when Recycle Bin has items, or when item count is unknown (e.g. awaiting Full Disk Access)
    /// so the Finder fallback for Empty Recycle Bin remains accessible.
    var canEmpty: Bool {
        switch state {
        case .empty: return false
        case .nonEmpty(let n): return n > 0
        case .unknown: return true
        }
    }

    private init() {
        setupWatcher()
        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setupWatcher()
            self?.refreshState(forceNotify: true)
        }
        wnc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setupWatcher()
            self?.refreshState(forceNotify: true)
        }
        refreshState(forceNotify: false)
    }

    func trashDirectories() -> [URL] {
        TrashEnumerator.trashDirectories(
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
            mountedVolumes: NavPane.volumes()
        )
    }

    func isInsideTrash(_ url: URL) -> Bool {
        let std = url.standardizedFileURL
        for dir in trashDirectories() {
            if dir.isAncestor(of: std) { return true }
        }
        return false
    }

    private func setupWatcher() {
        watcher = nil
        let existing = trashDirectories().filter { $0.isDirectoryOnDisk }.map(\.path)
        guard !existing.isEmpty else { return }
        watcher = FSWatcher(paths: existing, latency: 0.3) { [weak self] _ in
            self?.scheduleWatcherRefresh()
        }
    }

    private func scheduleWatcherRefresh() {
        watchDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshState(forceNotify: true)
        }
        watchDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    func recordOrigin(trashed: URL, original: URL) {
        let t = trashed.standardizedFileURL
        let o = original.standardizedFileURL
        store.record(trashed: t, original: o)
        originalCache[t] = o
    }

    func removeOrigins(for trashedURLs: [URL]) {
        let stds = trashedURLs.map(\.standardizedFileURL)
        store.remove(trashedPaths: stds.map(\.path))
        stds.forEach { originalCache.removeValue(forKey: $0) }
    }

    func originalURL(for trashedURL: URL) -> URL? {
        let std = trashedURL.standardizedFileURL
        return originalCache[std] ?? store.originalURL(for: std)
    }

    func originalParentPath(for trashedURL: URL) -> String? {
        guard let orig = originalURL(for: trashedURL) else { return nil }
        let parent = orig.deletingLastPathComponent().path
        let home = NSHomeDirectory()
        if parent == home { return "~" }
        if parent.hasPrefix(home + "/") {
            return "~" + parent.dropFirst(home.count)
        }
        return parent
    }

    func refreshState(forceNotify: Bool = false) {
        let dirs = trashDirectories()
        let primary = homeTrashURL
        DispatchQueue.global(qos: .utility).async {
            let newState: TrashState
            switch TrashEnumerator.scan(directories: dirs, primaryTrash: primary) {
            case .ok(let urls):
                newState = urls.isEmpty ? .empty : .nonEmpty(urls.count)
            case .permissionDenied, .error:
                newState = .unknown
            }
            DispatchQueue.main.async {
                let changed = self.state != newState
                self.state = newState
                if changed {
                    NotificationCenter.default.post(name: .trashStateUpdated, object: nil)
                }
                if forceNotify {
                    NotificationCenter.default.post(name: .trashChanged, object: nil)
                }
            }
        }
    }

    func listItems(completion: @escaping (TrashListResult) -> Void) {
        let dirs = trashDirectories()
        let primary = homeTrashURL
        DispatchQueue.global(qos: .userInitiated).async {
            switch TrashEnumerator.scan(directories: dirs, primaryTrash: primary) {
            case .ok(let urls):
                self.store.prune(keeping: Set(urls.map(\.path)))
                let origins = TrashEnumerator.resolveOriginalURLs(for: urls, homeTrash: primary, store: self.store)
                let items = urls.map { FileItem(url: $0) }
                let newState: TrashState = items.isEmpty ? .empty : .nonEmpty(items.count)
                DispatchQueue.main.async {
                    self.originalCache = origins
                    let changed = self.state != newState
                    self.state = newState
                    if changed {
                        NotificationCenter.default.post(name: .trashStateUpdated, object: nil)
                    }
                    completion(.ok(items))
                }
            case .permissionDenied(let u):
                DispatchQueue.main.async {
                    self.originalCache = [:]
                    let changed = self.state != .unknown
                    self.state = .unknown
                    if changed {
                        NotificationCenter.default.post(name: .trashStateUpdated, object: nil)
                    }
                    completion(.permissionDenied(u))
                }
            case .error(let msg):
                DispatchQueue.main.async {
                    completion(.error(msg))
                }
            }
        }
    }

    // MARK: - Empty Recycle Bin

    func emptyTrash(window: NSWindow?, completion: @escaping () -> Void = {}) {
        if case .empty = state { completion(); return }

        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Empty Recycle Bin"
        switch state {
        case .nonEmpty(1):
            a.informativeText = "Are you sure you want to permanently delete this item?\n\nYou can't undo this action."
        case .nonEmpty(let n):
            a.informativeText = "Are you sure you want to permanently delete these \(n) items?\n\nYou can't undo this action."
        case .unknown, .empty:
            a.informativeText = "Are you sure you want to permanently delete all items in the Recycle Bin?\n\nYou can't undo this action."
        }
        let emptyBtn = a.addButton(withTitle: "Empty Recycle Bin")
        emptyBtn.hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }

        let dirs = trashDirectories()
        let primary = homeTrashURL
        let estTotal: Int
        if case .nonEmpty(let n) = state { estTotal = max(1, n) } else { estTotal = 1 }
        let progress = OperationProgress(title: "Emptying Recycle Bin", total: estTotal)
        let showTimer = DispatchWorkItem { progress.show() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: showTimer)

        DispatchQueue.global(qos: .userInitiated).async {
            let result = TrashEnumerator.empty(
                directories: dirs,
                primaryTrash: primary,
                progress: { idx, total, name in
                    DispatchQueue.main.async {
                        progress.update(idx, total: total, name: name, dest: "")
                    }
                },
                shouldCancel: { progress.cancelled }
            )

            if result.permissionDenied {
                // Fall back to Finder AppleScript when Full Disk Access hasn't been granted yet.
                let fallbackError = self.emptyViaFinderAppleScript()
                DispatchQueue.main.async {
                    showTimer.cancel()
                    progress.close()
                    if let err = fallbackError {
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = "Couldn't empty Recycle Bin"
                        alert.informativeText = "macOS denied access to Trash. Grant Full Disk Access to Explorer (or allow Finder automation) in System Settings.\n\n\(err)"
                        alert.addButton(withTitle: "Open Full Disk Access Settings")
                        alert.addButton(withTitle: "OK")
                        if alert.runModal() == .alertFirstButtonReturn {
                            self.openFullDiskAccessSettings()
                        }
                    } else {
                        self.store.clearAll()
                        self.originalCache = [:]
                        FileOps.shared.clearTrashUndoEntries()
                        self.refreshState(forceNotify: true)
                    }
                    completion()
                }
                return
            }

            DispatchQueue.main.async {
                showTimer.cancel()
                progress.close()
                if !result.removed.isEmpty {
                    self.removeOrigins(for: result.removed)
                }
                if !result.cancelled && result.errors.isEmpty {
                    self.store.clearAll()
                    self.originalCache = [:]
                }
                FileOps.shared.clearTrashUndoEntries()
                self.refreshState(forceNotify: true)
                if !result.errors.isEmpty {
                    let e = NSAlert()
                    e.alertStyle = .warning
                    e.messageText = "Some items could not be deleted"
                    e.informativeText = result.errors.prefix(10).joined(separator: "\n")
                    e.runModal()
                }
                completion()
            }
        }
    }

    private func emptyViaFinderAppleScript() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "tell application \"Finder\" to empty trash"]
        let errPipe = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errPipe
        do {
            try p.run()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if p.terminationStatus == 0 { return nil }
            let msg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return msg.isEmpty ? "osascript exited with status \(p.terminationStatus)" : msg
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Restore / Put Back

    func restore(_ urls: [URL], window: NSWindow?, completion: @escaping () -> Void = {}) {
        guard !urls.isEmpty else { completion(); return }
        let stds = urls.map(\.standardizedFileURL)
        let resolved = TrashEnumerator.resolveOriginalURLs(for: stds, homeTrash: homeTrashURL, store: store)

        var known: [(src: URL, dst: URL)] = []
        var unknown: [URL] = []
        for u in stds {
            if let orig = originalCache[u] ?? resolved[u] {
                known.append((u, orig))
            } else {
                unknown.append(u)
            }
        }

        if known.isEmpty {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = "Restore Here"
            panel.message = stds.count == 1
                ? "The original location of \"\(stds[0].lastPathComponent)\" wasn't recorded. Choose a folder to restore it to:"
                : "The original locations of these \(stds.count) items weren't recorded. Choose a folder to restore them to:"
            guard panel.runModal() == .OK, let destDir = panel.url else { return }
            known = stds.map { ($0, destDir.appendingPathComponent($0.lastPathComponent).standardizedFileURL) }
            unknown = []
        }

        // Check if any original parent directories were removed since trashing.
        let fm = FileManager.default
        var missingParents = Set<URL>()
        for (_, dst) in known {
            let parent = dst.deletingLastPathComponent()
            if !parent.isDirectoryOnDisk { missingParents.insert(parent) }
        }
        if !missingParents.isEmpty {
            let a = NSAlert()
            a.alertStyle = .informational
            a.messageText = missingParents.count == 1 ? "Original folder doesn't exist" : "Some original folders don't exist"
            a.informativeText = missingParents.count == 1
                ? "The folder \"\(missingParents.first!.path)\" no longer exists. Would you like to recreate it?"
                : "\(missingParents.count) original destination folders no longer exist. Would you like to recreate them?"
            a.addButton(withTitle: "Recreate & Restore")
            a.addButton(withTitle: "Skip Missing")
            a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn:
                for dir in missingParents {
                    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                }
            case .alertSecondButtonReturn:
                known = known.filter { $0.dst.deletingLastPathComponent().isDirectoryOnDisk }
            default:
                return
            }
        }

        guard !known.isEmpty else { completion(); return }

        FileOps.shared.restoreMoves(known, window: window) { restoredSources in
            if !restoredSources.isEmpty {
                self.removeOrigins(for: restoredSources)
            }
            self.refreshState(forceNotify: true)
            if !unknown.isEmpty {
                let a = NSAlert()
                a.messageText = "Some items couldn't be restored automatically"
                a.informativeText = unknown.count == 1
                    ? "\"\(unknown[0].lastPathComponent)\" has no recorded original location. Right-click it and choose Restore to pick a destination folder."
                    : "\(unknown.count) items have no recorded original location and remain in the Recycle Bin. Select them and choose Restore to pick a destination folder."
                a.runModal()
            }
            completion()
        }
    }

    func openFullDiskAccessSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(u)
        }
    }
}
