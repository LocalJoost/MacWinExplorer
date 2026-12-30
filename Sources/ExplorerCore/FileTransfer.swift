import Foundation

/// Handles file copy and move transfers (extracted to ExplorerCore for unit testing).
public enum FileTransfer {
    public static func copyItem(
        at src: URL,
        to dst: URL,
        fileManager: FileManager = .default,
        registerCancel: ((@escaping () -> Void) -> Void)? = nil
    ) throws {
        try performCoordinatedTransfer(
            at: src,
            to: dst,
            fileManager: fileManager,
            registerCancel: registerCancel
        ) { coordinatedSrc, destination in
            try fileManager.copyItem(at: coordinatedSrc, to: destination)
        }
    }

    public static func moveItem(
        at src: URL,
        to dst: URL,
        fileManager: FileManager = .default,
        registerCancel: ((@escaping () -> Void) -> Void)? = nil
    ) throws {
        try performCoordinatedTransfer(
            at: src,
            to: dst,
            fileManager: fileManager,
            registerCancel: registerCancel
        ) { coordinatedSrc, destination in
            try fileManager.moveItem(at: coordinatedSrc, to: destination)
        }
    }

    // MARK: - Private

    private final class CancelBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private weak var coordinator: NSFileCoordinator?

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func bind(_ coordinator: NSFileCoordinator?) -> Bool {
            lock.lock()
            self.coordinator = coordinator
            let wasCancelled = cancelled
            lock.unlock()
            if wasCancelled {
                coordinator?.cancel()
            }
            return !wasCancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let active = coordinator
            lock.unlock()
            active?.cancel()
        }
    }

    private static func isSymbolicLink(_ url: URL, fileManager: FileManager) -> Bool {
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            return true
        }
        if let type = (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType,
           type == .typeSymbolicLink {
            return true
        }
        return false
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        if let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) {
            return isDir
        }
        var isDirObjC: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirObjC) && isDirObjC.boolValue
    }

    private static func coordinateRead(
        at url: URL,
        cancelBox: CancelBox,
        accessor: (URL) throws -> Void
    ) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        guard cancelBox.bind(coordinator) else {
            throw CocoaError(.userCancelled)
        }
        defer { _ = cancelBox.bind(nil) }

        var coordinatorError: NSError?
        var accessorError: Error?

        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                if cancelBox.isCancelled {
                    throw CocoaError(.userCancelled)
                }
                try accessor(coordinatedURL)
            } catch {
                accessorError = error
            }
        }

        if let coordinatorError {
            throw coordinatorError
        }
        if let accessorError {
            throw accessorError
        }
    }

    private static func isLikelyVirtualOrTempPath(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        if p.hasPrefix("/var/folders/") || p.hasPrefix("/private/var/folders/")
            || p.hasPrefix("/tmp/") || p.hasPrefix("/private/tmp/") {
            return true
        }
        if p.contains("/Library/CloudStorage/") || p.contains("/Library/Mobile Documents/") {
            return true
        }
        return false
    }

    private static func materializeDirectoryChildren(
        at dir: URL,
        fileManager: FileManager,
        cancelBox: CancelBox
    ) throws {
        let keys: Set<URLResourceKey> = [
            .isSymbolicLinkKey,
            .isRegularFileKey,
            .isPackageKey,
            .fileSizeKey,
            .fileAllocatedSizeKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        guard let enumerator = fileManager.enumerator(
            at: dir,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return
        }

        let virtualOrTemp = isLikelyVirtualOrTempPath(dir)
        var coordinatedCount = 0

        while let item = enumerator.nextObject() as? URL {
            try autoreleasepool {
                if cancelBox.isCancelled {
                    throw CocoaError(.userCancelled)
                }
                let values = try? item.resourceValues(forKeys: keys)
                let isSymlink = values?.isSymbolicLink ?? isSymbolicLink(item, fileManager: fileManager)
                if isSymlink {
                    enumerator.skipDescendants()
                    return
                }
                let isPackage = values?.isPackage == true
                if isPackage {
                    enumerator.skipDescendants()
                }
                let isRegularOrPackage: Bool
                if let values {
                    isRegularOrPackage = values.isRegularFile == true || isPackage
                } else {
                    let type = (try? fileManager.attributesOfItem(atPath: item.path))?[.type] as? FileAttributeType
                    isRegularOrPackage = (type == .typeRegular)
                }
                guard isRegularOrPackage else { return }

                let size = values?.fileSize ?? 0
                let allocated = values?.fileAllocatedSize ?? size
                let isSparseOrDataless = (size > 0 && allocated == 0)
                    || values?.ubiquitousItemDownloadingStatus == .notDownloaded

                if isSparseOrDataless || virtualOrTemp || coordinatedCount < 100 {
                    try coordinateRead(at: item, cancelBox: cancelBox) { _ in }
                    coordinatedCount += 1
                }
            }
        }
    }

    private static func performCoordinatedTransfer(
        at src: URL,
        to dst: URL,
        fileManager: FileManager,
        registerCancel: ((@escaping () -> Void) -> Void)?,
        transfer: (URL, URL) throws -> Void
    ) throws {
        // Preserve symbolic links (including dangling links) untouched without triggering coordination.
        if isSymbolicLink(src, fileManager: fileManager) {
            try transfer(src, dst)
            return
        }

        let cancelBox = CancelBox()
        registerCancel?({ cancelBox.cancel() })

        // On macOS, NSFileCoordinator.coordinate(readingItemAt: dirURL, ...) does not invoke
        // relinquishPresentedItem(toReader:) on presenters registered on nested child files.
        // Materialize non-symlink child files sequentially first (never nested, avoiding deadlocks).
        if isDirectory(src, fileManager: fileManager) {
            try materializeDirectoryChildren(at: src, fileManager: fileManager, cancelBox: cancelBox)
        }

        try coordinateRead(at: src, cancelBox: cancelBox) { coordinatedSrc in
            try transfer(coordinatedSrc, dst)
        }
    }
}
