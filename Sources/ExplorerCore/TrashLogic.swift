import Foundation

/// Persists original paths of files/folders trashed by MacWinExplorer so Restore works even without `.DS_Store`.
public final class TrashOriginStore {
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, key: String = "trashOrigins") {
        self.defaults = defaults
        self.key = key
    }

    private func loadMapUnlocked() -> [String: String] {
        (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
    }

    private func saveMapUnlocked(_ map: [String: String]) {
        defaults.set(map, forKey: key)
    }

    public func record(trashed: URL, original: URL) {
        lock.lock()
        defer { lock.unlock() }
        var map = loadMapUnlocked()
        map[trashed.standardizedFileURL.path] = original.standardizedFileURL.path
        saveMapUnlocked(map)
    }

    public func originalURL(for trashed: URL) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard let p = loadMapUnlocked()[trashed.standardizedFileURL.path] else { return nil }
        return URL(fileURLWithPath: p).standardizedFileURL
    }

    public func remove(trashed: URL) {
        remove(trashedPaths: [trashed.standardizedFileURL.path])
    }

    public func remove(trashedPaths: [String]) {
        guard !trashedPaths.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var map = loadMapUnlocked()
        var changed = false
        for p in trashedPaths {
            if map.removeValue(forKey: p) != nil { changed = true }
        }
        if changed { saveMapUnlocked(map) }
    }

    /// Drops stale origin records for trashed paths that no longer exist in any scanned trash directory.
    public func prune(keeping existingPaths: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        let map = loadMapUnlocked()
        let filtered = map.filter { existingPaths.contains($0.key) }
        if filtered.count != map.count {
            saveMapUnlocked(filtered)
        }
    }

    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: key)
    }
}

public enum TrashScanResult {
    case ok([URL])
    case permissionDenied(URL)
    case error(String)
}

public struct TrashEmptyResult {
    public let removed: [URL]
    public let errors: [String]
    public let permissionDenied: Bool
    public let cancelled: Bool

    public init(removed: [URL], errors: [String], permissionDenied: Bool, cancelled: Bool) {
        self.removed = removed
        self.errors = errors
        self.permissionDenied = permissionDenied
        self.cancelled = cancelled
    }
}

public enum TrashEnumerator {
    private static let metadataNames: Set<String> = [".DS_Store", ".localized"]

    public static func isSystemMetadata(_ url: URL) -> Bool {
        metadataNames.contains(url.lastPathComponent)
    }

    /// Returns `~/.Trash` plus any existing `/Volumes/<vol>/.Trashes/<uid>` directories.
    public static func trashDirectories(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        mountedVolumes: [URL],
        uid: uid_t = getuid(),
        fileManager: FileManager = .default
    ) -> [URL] {
        let homeTrash = homeDirectory.appendingPathComponent(".Trash").standardizedFileURL
        var dirs: [URL] = [homeTrash]
        var seen = Set<String>([homeTrash.path])
        for vol in mountedVolumes {
            let vp = vol.standardizedFileURL.path
            if vp == "/" { continue }
            let candidate = vol.standardizedFileURL
                .appendingPathComponent(".Trashes", isDirectory: true)
                .appendingPathComponent(String(uid), isDirectory: true)
                .standardizedFileURL
            var isDir: ObjCBool = false
            if !seen.contains(candidate.path),
               fileManager.fileExists(atPath: candidate.path, isDirectory: &isDir),
               isDir.boolValue {
                dirs.append(candidate)
                seen.insert(candidate.path)
            }
        }
        return dirs
    }

    /// Infers the owning volume root for a given trash directory (`/` for `~/.Trash`, `/Volumes/X` for `/Volumes/X/.Trashes/501`).
    public static func volumeRoot(forTrashDir dir: URL, homeTrash: URL) -> URL {
        let std = dir.standardizedFileURL
        if std.path == homeTrash.standardizedFileURL.path {
            return URL(fileURLWithPath: "/")
        }
        let parent = std.deletingLastPathComponent()
        if parent.lastPathComponent == ".Trashes" {
            return parent.deletingLastPathComponent().standardizedFileURL
        }
        return URL(fileURLWithPath: "/")
    }

    /// Scans all provided trash directories, skipping `.DS_Store` / `.localized` while preserving user-trashed dotfiles.
    public static func scan(
        directories: [URL],
        primaryTrash: URL,
        fileManager: FileManager = .default
    ) -> TrashScanResult {
        let primaryPath = primaryTrash.standardizedFileURL.path
        var results: [URL] = []

        for dir in directories {
            let stdDir = dir.standardizedFileURL
            do {
                let entries = try fileManager.contentsOfDirectory(
                    at: stdDir,
                    includingPropertiesForKeys: nil,
                    options: []
                )
                for u in entries where !isSystemMetadata(u) {
                    results.append(u.standardizedFileURL)
                }
            } catch {
                let nsErr = error as NSError
                let isPrimary = stdDir.path == primaryPath
                if isPrimary {
                    if isPermissionError(nsErr) {
                        return .permissionDenied(stdDir)
                    }
                    if isNoSuchFileError(nsErr) {
                        continue
                    }
                    return .error(error.localizedDescription)
                }
                // Secondary volume `.Trashes/<uid>` may be unreadable or unmounted concurrently; ignore.
            }
        }

        return .ok(results)
    }

    /// Resolves original URLs for a batch of trashed URLs, consulting `store` first and falling back to `.DS_Store`.
    public static func resolveOriginalURLs(
        for trashedURLs: [URL],
        homeTrash: URL,
        store: TrashOriginStore
    ) -> [URL: URL] {
        var resolved: [URL: URL] = [:]
        var dsStoreCache: [String: [String: DSStoreParser.PutBackRecord]] = [:]

        for raw in trashedURLs {
            let u = raw.standardizedFileURL
            if let stored = store.originalURL(for: u) {
                resolved[u] = stored
                continue
            }
            let trashDir = u.deletingLastPathComponent().standardizedFileURL
            let recs: [String: DSStoreParser.PutBackRecord]
            if let cached = dsStoreCache[trashDir.path] {
                recs = cached
            } else {
                let parsed = DSStoreParser.putBackRecords(at: trashDir.appendingPathComponent(".DS_Store"))
                dsStoreCache[trashDir.path] = parsed
                recs = parsed
            }
            let volRoot = volumeRoot(forTrashDir: trashDir, homeTrash: homeTrash)
            if let orig = DSStoreParser.resolveOriginalURL(
                trashedName: u.lastPathComponent,
                volumeRoot: volRoot,
                records: recs
            ) {
                resolved[u] = orig
            }
        }
        return resolved
    }

    /// Permanently deletes all children inside each trash directory while preserving the trash directories themselves.
    public static func empty(
        directories: [URL],
        primaryTrash: URL,
        fileManager: FileManager = .default,
        progress: ((Int, Int, String) -> Void)? = nil,
        shouldCancel: (() -> Bool)? = nil
    ) -> TrashEmptyResult {
        let primaryPath = primaryTrash.standardizedFileURL.path
        var targets: [URL] = []
        var metadataTargets: [URL] = []
        var errors: [String] = []

        for dir in directories {
            let stdDir = dir.standardizedFileURL
            do {
                let entries = try fileManager.contentsOfDirectory(
                    at: stdDir,
                    includingPropertiesForKeys: nil,
                    options: []
                )
                for u in entries {
                    let std = u.standardizedFileURL
                    if isSystemMetadata(std) {
                        metadataTargets.append(std)
                    } else {
                        targets.append(std)
                    }
                }
            } catch {
                let nsErr = error as NSError
                if stdDir.path == primaryPath {
                    if isPermissionError(nsErr) {
                        return TrashEmptyResult(removed: [], errors: [], permissionDenied: true, cancelled: false)
                    }
                    if !isNoSuchFileError(nsErr) {
                        errors.append(error.localizedDescription)
                    }
                }
            }
        }

        var removed: [URL] = []
        var cancelled = false
        let total = targets.count

        for (index, item) in targets.enumerated() {
            if shouldCancel?() == true {
                cancelled = true
                break
            }
            progress?(index, total, item.lastPathComponent)
            do {
                try fileManager.removeItem(at: item)
                removed.append(item)
            } catch {
                errors.append("\(item.lastPathComponent): \(error.localizedDescription)")
            }
        }

        // Remove stale `.DS_Store` Put Back metadata only if we completed without cancelling and with no errors.
        if !cancelled && errors.isEmpty {
            for meta in metadataTargets where meta.lastPathComponent == ".DS_Store" {
                try? fileManager.removeItem(at: meta)
            }
        }

        return TrashEmptyResult(
            removed: removed,
            errors: errors,
            permissionDenied: false,
            cancelled: cancelled
        )
    }

    public static func isPermissionError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError { return true }
        if error.domain == NSPOSIXErrorDomain && (error.code == Int(EPERM) || error.code == Int(EACCES)) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }

    private static func isNoSuchFileError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return true }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isNoSuchFileError(underlying)
        }
        return false
    }
}
