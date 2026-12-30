import Foundation
import XCTest
@testable import ExplorerCore

final class ExplorerCoreTests: XCTestCase {

    // MARK: - VolumeLogic

    func testVolumeEjectableClassification() {
        // Root filesystem is never ejectable, even if flags claim otherwise.
        XCTAssertFalse(VolumeLogic.isEjectable(VolumeFlags(
            path: "/", isRootFileSystem: true, isEjectable: true, isRemovable: true, isInternal: false, isLocal: false
        )))
        XCTAssertFalse(VolumeLogic.isEjectable(VolumeFlags(
            path: "/Volumes/Data", isRootFileSystem: true, isEjectable: true
        )))
        // Internal non-ejectable APFS volume.
        XCTAssertFalse(VolumeLogic.isEjectable(VolumeFlags(
            path: "/Volumes/InternalData", isRootFileSystem: false, isEjectable: false, isRemovable: false, isInternal: true, isLocal: true
        )))
        // SD card / USB thumb drive.
        XCTAssertTrue(VolumeLogic.isEjectable(VolumeFlags(
            path: "/Volumes/SDCARD", isRootFileSystem: false, isEjectable: true, isRemovable: true, isInternal: false, isLocal: true
        )))
        // External USB SSD (macOS often reports ejectable=false, removable=false, internal=false).
        XCTAssertTrue(VolumeLogic.isEjectable(VolumeFlags(
            path: "/Volumes/SamsungT7", isRootFileSystem: false, isEjectable: false, isRemovable: false, isInternal: false, isLocal: true
        )))
        // Mounted disk image (.dmg).
        XCTAssertTrue(VolumeLogic.isEjectable(VolumeFlags(
            path: "/Volumes/Installer", isRootFileSystem: false, isEjectable: true, isRemovable: false, isInternal: true, isLocal: true
        )))
        // Network SMB/AFP share.
        XCTAssertTrue(VolumeLogic.isEjectable(VolumeFlags(
            path: "/Volumes/NAS", isRootFileSystem: false, isEjectable: false, isRemovable: false, isInternal: true, isLocal: false
        )))
    }

    func testProtectedPaths() {
        let home = URL(fileURLWithPath: "/Users/alice")
        let volumes = [URL(fileURLWithPath: "/"), URL(fileURLWithPath: "/Volumes/SDCARD")]

        XCTAssertTrue(VolumeLogic.isProtected(URL(fileURLWithPath: "/"), mountedVolumes: volumes, homeDirectory: home, uid: 501))
        XCTAssertTrue(VolumeLogic.isProtected(URL(fileURLWithPath: "/Volumes/SDCARD"), mountedVolumes: volumes, homeDirectory: home, uid: 501))
        XCTAssertTrue(VolumeLogic.isProtected(URL(fileURLWithPath: "/Volumes/SDCARD/.Trashes"), mountedVolumes: volumes, homeDirectory: home, uid: 501))
        XCTAssertTrue(VolumeLogic.isProtected(URL(fileURLWithPath: "/Volumes/SDCARD/.Trashes/501"), mountedVolumes: volumes, homeDirectory: home, uid: 501))
        XCTAssertTrue(VolumeLogic.isProtected(home, mountedVolumes: volumes, homeDirectory: home, uid: 501))
        XCTAssertTrue(VolumeLogic.isProtected(home.appendingPathComponent("Desktop"), mountedVolumes: volumes, homeDirectory: home, uid: 501))
        XCTAssertTrue(VolumeLogic.isProtected(home.appendingPathComponent(".Trash"), mountedVolumes: volumes, homeDirectory: home, uid: 501))

        // Regular items inside protected roots are deletable.
        XCTAssertFalse(VolumeLogic.isProtected(home.appendingPathComponent("Desktop/notes.txt"), mountedVolumes: volumes, homeDirectory: home, uid: 501))
        XCTAssertFalse(VolumeLogic.isProtected(home.appendingPathComponent(".Trash/deleted.txt"), mountedVolumes: volumes, homeDirectory: home, uid: 501))
        XCTAssertFalse(VolumeLogic.isProtected(URL(fileURLWithPath: "/Volumes/SDCARD/DCIM"), mountedVolumes: volumes, homeDirectory: home, uid: 501))
        XCTAssertFalse(VolumeLogic.isProtected(URL(fileURLWithPath: "/Volumes/SDCARD/.Trashes/501/photo.jpg"), mountedVolumes: volumes, homeDirectory: home, uid: 501))
    }

    func testVolumeRootContaining() {
        let volumes = [
            URL(fileURLWithPath: "/"),
            URL(fileURLWithPath: "/Volumes/USB"),
            URL(fileURLWithPath: "/Volumes/USB/Nested"),
        ]
        XCTAssertEqual(
            VolumeLogic.volumeRoot(containing: URL(fileURLWithPath: "/Users/alice/foo"), mountedVolumes: volumes).path,
            "/"
        )
        XCTAssertEqual(
            VolumeLogic.volumeRoot(containing: URL(fileURLWithPath: "/Volumes/USB/DCIM/IMG.JPG"), mountedVolumes: volumes).path,
            "/Volumes/USB"
        )
        XCTAssertEqual(
            VolumeLogic.volumeRoot(containing: URL(fileURLWithPath: "/Volumes/USB/Nested/file.txt"), mountedVolumes: volumes).path,
            "/Volumes/USB/Nested"
        )
    }

    // MARK: - DSStoreParser

    func testDSStoreParserExtractsPutBackRecords() {
        let data = buildSyntheticDSStore(leafRecords: [
            ("report 2.pdf", "ptbL", "Users/alice/Documents/"),
            ("report 2.pdf", "ptbN", "report.pdf"),
            ("café.txt", "ptbL", "Users/alice/Desktop"),
            ("ignored.txt", "Iloc", nil), // non-ustr blob record to confirm parser skips other types
        ])

        let recs = DSStoreParser.parse(data: data)
        XCTAssertEqual(recs["report 2.pdf"], DSStoreParser.PutBackRecord(location: "Users/alice/Documents/", name: "report.pdf"))
        XCTAssertEqual(recs["café.txt"], DSStoreParser.PutBackRecord(location: "Users/alice/Desktop", name: nil))
        XCTAssertNil(recs["ignored.txt"])

        let resolvedReport = DSStoreParser.resolveOriginalURL(
            trashedName: "report 2.pdf",
            volumeRoot: URL(fileURLWithPath: "/"),
            records: recs
        )
        XCTAssertEqual(resolvedReport?.path, "/Users/alice/Documents/report.pdf")

        let resolvedCafe = DSStoreParser.resolveOriginalURL(
            trashedName: "café.txt",
            volumeRoot: URL(fileURLWithPath: "/"),
            records: recs
        )
        XCTAssertEqual(resolvedCafe?.path, "/Users/alice/Desktop/café.txt")

        // External volume resolution
        let sdRecs = ["IMG_001.JPG": DSStoreParser.PutBackRecord(location: "DCIM/100APPLE/", name: nil)]
        let resolvedSD = DSStoreParser.resolveOriginalURL(
            trashedName: "IMG_001.JPG",
            volumeRoot: URL(fileURLWithPath: "/Volumes/SDCARD"),
            records: sdRecs
        )
        XCTAssertEqual(resolvedSD?.path, "/Volumes/SDCARD/DCIM/100APPLE/IMG_001.JPG")
    }

    func testDSStoreParserHandlesMalformedInputSafely() {
        XCTAssertTrue(DSStoreParser.parse(data: Data()).isEmpty)
        XCTAssertTrue(DSStoreParser.parse(data: Data(repeating: 0xFF, count: 16)).isEmpty)
        XCTAssertTrue(DSStoreParser.parse(data: Data(repeating: 0x00, count: 128)).isEmpty)
        var bad = buildSyntheticDSStore(leafRecords: [("a.txt", "ptbL", "Users/alice/")])
        bad.removeLast(20) // truncated
        // Should never crash; either empty or partial safely bounded
        _ = DSStoreParser.parse(data: bad)
    }

    // MARK: - TrashOriginStore & TrashEnumerator

    func testTrashOriginStoreLifecycle() {
        let suite = "ExplorerCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = TrashOriginStore(defaults: defaults, key: "origins")
        let t1 = URL(fileURLWithPath: "/tmp/trash/a.txt")
        let o1 = URL(fileURLWithPath: "/tmp/work/a.txt")
        let t2 = URL(fileURLWithPath: "/tmp/trash/b.txt")
        let o2 = URL(fileURLWithPath: "/tmp/work/b.txt")

        store.record(trashed: t1, original: o1)
        store.record(trashed: t2, original: o2)
        XCTAssertEqual(store.originalURL(for: t1)?.path, o1.path)
        XCTAssertEqual(store.originalURL(for: t2)?.path, o2.path)

        store.prune(keeping: [t1.path])
        XCTAssertEqual(store.originalURL(for: t1)?.path, o1.path)
        XCTAssertNil(store.originalURL(for: t2))

        store.remove(trashed: t1)
        XCTAssertNil(store.originalURL(for: t1))

        store.record(trashed: t2, original: o2)
        store.clearAll()
        XCTAssertNil(store.originalURL(for: t2))
    }

    func testTrashEnumeratorScanResolveAndEmpty() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ExplorerTrashTest-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        let homeDir = root.appendingPathComponent("home")
        let homeTrash = homeDir.appendingPathComponent(".Trash")
        let volDir = root.appendingPathComponent("vol")
        let volTrash = volDir.appendingPathComponent(".Trashes/501")
        let outsideTarget = root.appendingPathComponent("keep-me.txt")

        try fm.createDirectory(at: homeTrash, withIntermediateDirectories: true)
        try fm.createDirectory(at: volTrash, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: outsideTarget)

        // Populate home trash with file, folder, user dotfile, symlink, and macOS metadata files.
        let fileA = homeTrash.appendingPathComponent("hello.txt")
        let folderB = homeTrash.appendingPathComponent("nested")
        let dotfileC = homeTrash.appendingPathComponent(".env")
        let linkD = homeTrash.appendingPathComponent("link-to-keep")
        let dsStore = homeTrash.appendingPathComponent(".DS_Store")
        let localized = homeTrash.appendingPathComponent(".localized")

        try Data("hello".utf8).write(to: fileA)
        try fm.createDirectory(at: folderB, withIntermediateDirectories: true)
        try Data("inside".utf8).write(to: folderB.appendingPathComponent("child.txt"))
        try Data("SECRET=1".utf8).write(to: dotfileC)
        try fm.createSymbolicLink(at: linkD, withDestinationURL: outsideTarget)
        try buildSyntheticDSStore(leafRecords: [
            ("hello.txt", "ptbL", "Users/alice/Desktop/"),
        ]).write(to: dsStore)
        try Data().write(to: localized)

        // Populate external volume trash.
        let extFile = volTrash.appendingPathComponent("clip.mp4")
        try Data("video".utf8).write(to: extFile)

        // Discover trash directories.
        let dirs = TrashEnumerator.trashDirectories(homeDirectory: homeDir, mountedVolumes: [URL(fileURLWithPath: "/"), volDir], uid: 501)
        XCTAssertEqual(dirs.map(\.path), [homeTrash.standardizedFileURL.path, volTrash.standardizedFileURL.path])

        // Scan skips .DS_Store and .localized, preserves user dotfiles and external volume items.
        let scan = TrashEnumerator.scan(directories: dirs, primaryTrash: homeTrash)
        guard case .ok(let listed) = scan else {
            return XCTFail("Expected .ok scan result")
        }
        let listedNames = Set(listed.map(\.lastPathComponent))
        XCTAssertEqual(listedNames, Set(["hello.txt", "nested", ".env", "link-to-keep", "clip.mp4"]))

        // Resolve original URLs: store overrides .DS_Store; .DS_Store resolves Finder-trashed items.
        let suite = "ExplorerCoreTests.Resolve.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TrashOriginStore(defaults: defaults)
        store.record(trashed: dotfileC, original: URL(fileURLWithPath: "/Users/alice/project/.env"))

        let origins = TrashEnumerator.resolveOriginalURLs(for: listed, homeTrash: homeTrash, store: store)
        XCTAssertEqual(origins[dotfileC.standardizedFileURL]?.path, "/Users/alice/project/.env")
        XCTAssertEqual(origins[fileA.standardizedFileURL]?.path, "/Users/alice/Desktop/hello.txt")

        // Empty removes all children & .DS_Store, keeps trash dirs intact, does NOT delete symlink target.
        let emptyRes = TrashEnumerator.empty(directories: dirs, primaryTrash: homeTrash)
        XCTAssertFalse(emptyRes.permissionDenied)
        XCTAssertFalse(emptyRes.cancelled)
        XCTAssertTrue(emptyRes.errors.isEmpty)
        XCTAssertEqual(emptyRes.removed.count, 5)
        XCTAssertTrue(fm.fileExists(atPath: homeTrash.path))
        XCTAssertTrue(fm.fileExists(atPath: volTrash.path))
        XCTAssertFalse(fm.fileExists(atPath: dsStore.path))
        XCTAssertTrue(fm.fileExists(atPath: outsideTarget.path), "Emptying a symlink in Trash must never delete its target")

        guard case .ok(let afterEmpty) = TrashEnumerator.scan(directories: dirs, primaryTrash: homeTrash) else {
            return XCTFail("Expected .ok scan after empty")
        }
        XCTAssertTrue(afterEmpty.isEmpty)
    }

    func testDSStoreParserHandlesMultiLevelBTree() {
        let data = buildTwoLevelDSStore(
            leftLeaf: [("alpha.txt", "ptbL", "Users/alice/Desktop/")],
            internalRec: ("middle.txt", "ptbL", "Users/alice/Documents/"),
            rightLeaf: [("zeta.txt", "ptbL", "Users/alice/Downloads/"), ("zeta.txt", "ptbN", "final.txt")]
        )
        let recs = DSStoreParser.parse(data: data)
        XCTAssertEqual(recs["alpha.txt"], DSStoreParser.PutBackRecord(location: "Users/alice/Desktop/", name: nil))
        XCTAssertEqual(recs["middle.txt"], DSStoreParser.PutBackRecord(location: "Users/alice/Documents/", name: nil))
        XCTAssertEqual(recs["zeta.txt"], DSStoreParser.PutBackRecord(location: "Users/alice/Downloads/", name: "final.txt"))
    }

    func testTrashEnumeratorEmptyRespectsCancellation() throws {
        let fm = FileManager.default
        let trashDir = fm.temporaryDirectory.appendingPathComponent("ExplorerCancelTest-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: trashDir) }
        try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
        for i in 0..<5 {
            try Data("x".utf8).write(to: trashDir.appendingPathComponent("f\(i).txt"))
        }
        var seen = 0
        let res = TrashEnumerator.empty(
            directories: [trashDir],
            primaryTrash: trashDir,
            progress: { _, _, _ in seen += 1 },
            shouldCancel: { seen >= 2 }
        )
        XCTAssertTrue(res.cancelled)
        XCTAssertEqual(res.removed.count, 2)
        let remaining = try fm.contentsOfDirectory(at: trashDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(remaining.count, 3)
    }

    // MARK: - FileTransfer (NSFileCoordinator / NSFilePresenter)

    /// Simulates a lazy file presenter that pre-allocates a sparse zero-filled placeholder file
    /// and only populates real contents when `relinquishPresentedItem(toReader:)` fires.
    private final class LazyPlaceholderPresenter: NSObject, NSFilePresenter {
        let presentedItemURL: URL?
        let presentedItemOperationQueue: OperationQueue = {
            let q = OperationQueue()
            q.maxConcurrentOperationCount = 1
            return q
        }()
        let payload: Data
        private(set) var readerRelinquishCount = 0

        init(url: URL, payload: Data) {
            self.presentedItemURL = url
            self.payload = payload
            super.init()
        }

        func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
            readerRelinquishCount += 1
            if let url = presentedItemURL {
                try? payload.write(to: url, options: [])
            }
            reader(nil)
        }
    }

    private func createSparsePlaceholder(at url: URL, size: UInt64) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let fh = try FileHandle(forWritingTo: url)
        try fh.truncate(atOffset: size)
        try fh.close()
    }

    func testCopyTriggersNSFilePresenterMaterialization() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ExplorerCoordinatedCopy-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let payload = Data("\u{FEFF}2026-12-30 07:48:58 [INFO] Sample diagnostic log\r\n".utf8)
            + Data(repeating: UInt8(ascii: "A"), count: 3830)
        let src = root.appendingPathComponent("diagnostics.log")
        let dst = root.appendingPathComponent("pasted.log")
        try createSparsePlaceholder(at: src, size: UInt64(payload.count))

        // Confirm placeholder starts out as all zeros (same logical size, 0 non-zero bytes).
        let before = try Data(contentsOf: src)
        XCTAssertEqual(before.count, payload.count)
        XCTAssertTrue(before.allSatisfy { $0 == 0 })

        let presenter = LazyPlaceholderPresenter(url: src, payload: payload)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        try FileTransfer.copyItem(at: src, to: dst)

        let copied = try Data(contentsOf: dst)
        XCTAssertEqual(presenter.readerRelinquishCount, 1, "Copy must coordinate reading so registered file presenters materialize the file")
        XCTAssertEqual(copied, payload, "Copied file must contain materialized data, not zero-filled placeholder bytes")
    }

    func testCopyDirectoryTriggersChildFilePresenter() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ExplorerCoordinatedDirCopy-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let srcDir = root.appendingPathComponent("SampleLogs")
        let nestedDir = srcDir.appendingPathComponent("sub")
        let dstDir = root.appendingPathComponent("PastedLogs")
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let payload = Data("materialized nested log contents".utf8)
        let childSrc = nestedDir.appendingPathComponent("diag.log")
        try createSparsePlaceholder(at: childSrc, size: UInt64(payload.count))

        let presenter = LazyPlaceholderPresenter(url: childSrc, payload: payload)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        try FileTransfer.copyItem(at: srcDir, to: dstDir)

        let copiedChild = try Data(contentsOf: dstDir.appendingPathComponent("sub/diag.log"))
        XCTAssertGreaterThanOrEqual(presenter.readerRelinquishCount, 1, "Copying a folder must coordinate child file presenters")
        XCTAssertEqual(copiedChild, payload)
    }

    func testMoveTriggersNSFilePresenter() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ExplorerCoordinatedMove-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let payload = Data("materialized before move".utf8)
        let src = root.appendingPathComponent("placeholder.log")
        let dst = root.appendingPathComponent("moved.log")
        try createSparsePlaceholder(at: src, size: UInt64(payload.count))

        let presenter = LazyPlaceholderPresenter(url: src, payload: payload)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        try FileTransfer.moveItem(at: src, to: dst)

        let moved = try Data(contentsOf: dst)
        XCTAssertEqual(presenter.readerRelinquishCount, 1)
        XCTAssertEqual(moved, payload)
    }

    func testCopyPreservesSymlinkIncludingDanglingLink() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ExplorerSymlinkCopy-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let link = root.appendingPathComponent("dangling")
        let dst = root.appendingPathComponent("dangling-copy")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "/nonexistent/target/path")

        try FileTransfer.copyItem(at: link, to: dst)

        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: dst.path), "/nonexistent/target/path")
    }

    // MARK: - Synthetic .DS_Store builder for testing

    private func buildTwoLevelDSStore(
        leftLeaf: [(filename: String, structID: String, ustrValue: String?)],
        internalRec: (filename: String, structID: String, ustrValue: String?),
        rightLeaf: [(filename: String, structID: String, ustrValue: String?)]
    ) -> Data {
        func appendUInt32(_ d: inout Data, _ v: UInt32) {
            var be = v.bigEndian; d.append(Data(bytes: &be, count: 4))
        }
        func appendRecord(_ d: inout Data, _ rec: (filename: String, structID: String, ustrValue: String?)) {
            let units = Array(rec.filename.utf16)
            appendUInt32(&d, UInt32(units.count))
            for u in units { var be = u.bigEndian; d.append(Data(bytes: &be, count: 2)) }
            d.append(contentsOf: rec.structID.utf8.prefix(4))
            if let str = rec.ustrValue {
                d.append(contentsOf: "ustr".utf8)
                let su = Array(str.utf16)
                appendUInt32(&d, UInt32(su.count))
                for u in su { var be = u.bigEndian; d.append(Data(bytes: &be, count: 2)) }
            }
        }

        // Blocks: 0=root(0x4000,2048), 1=DSDB(0x40,32), 2=internalRoot(0x1000,4096), 3=leftLeaf(0x2000,4096), 4=rightLeaf(0x3000,4096)
        var dsdb = Data()
        appendUInt32(&dsdb, 2); appendUInt32(&dsdb, 1); appendUInt32(&dsdb, UInt32(leftLeaf.count + 1 + rightLeaf.count))
        appendUInt32(&dsdb, 3); appendUInt32(&dsdb, 0x1000)
        dsdb.append(Data(count: 32 - dsdb.count))

        var internalNode = Data()
        appendUInt32(&internalNode, 4) // P = rightLeaf (block 4)
        appendUInt32(&internalNode, 1) // 1 record
        appendUInt32(&internalNode, 3) // leftChild = leftLeaf (block 3)
        appendRecord(&internalNode, internalRec)
        internalNode.append(Data(count: 4096 - internalNode.count))

        var leftNode = Data()
        appendUInt32(&leftNode, 0); appendUInt32(&leftNode, UInt32(leftLeaf.count))
        for r in leftLeaf { appendRecord(&leftNode, r) }
        leftNode.append(Data(count: 4096 - leftNode.count))

        var rightNode = Data()
        appendUInt32(&rightNode, 0); appendUInt32(&rightNode, UInt32(rightLeaf.count))
        for r in rightLeaf { appendRecord(&rightNode, r) }
        rightNode.append(Data(count: 4096 - rightNode.count))

        var rootBlock = Data()
        appendUInt32(&rootBlock, 5); appendUInt32(&rootBlock, 0)
        appendUInt32(&rootBlock, 0x4000 | 11)
        appendUInt32(&rootBlock, 0x0040 | 5)
        appendUInt32(&rootBlock, 0x1000 | 12)
        appendUInt32(&rootBlock, 0x2000 | 12)
        appendUInt32(&rootBlock, 0x3000 | 12)
        for _ in 5..<256 { appendUInt32(&rootBlock, 0) }
        appendUInt32(&rootBlock, 1)
        rootBlock.append(4); rootBlock.append(contentsOf: "DSDB".utf8); appendUInt32(&rootBlock, 1)
        rootBlock.append(Data(count: 2048 - rootBlock.count))

        var file = Data(count: 4 + 0x4000 + 2048)
        var hdr = Data()
        appendUInt32(&hdr, 0x0000_0001); hdr.append(contentsOf: "Bud1".utf8)
        appendUInt32(&hdr, 0x4000); appendUInt32(&hdr, 2048); appendUInt32(&hdr, 0x4000)
        file.replaceSubrange(0..<hdr.count, with: hdr)
        file.replaceSubrange((4 + 0x0040)..<(4 + 0x0040 + dsdb.count), with: dsdb)
        file.replaceSubrange((4 + 0x1000)..<(4 + 0x1000 + internalNode.count), with: internalNode)
        file.replaceSubrange((4 + 0x2000)..<(4 + 0x2000 + leftNode.count), with: leftNode)
        file.replaceSubrange((4 + 0x3000)..<(4 + 0x3000 + rightNode.count), with: rightNode)
        file.replaceSubrange((4 + 0x4000)..<(4 + 0x4000 + rootBlock.count), with: rootBlock)
        return file
    }

    /// Builds a minimal spec-compliant `Bud1` / `DSDB` single-leaf `.DS_Store` binary.
    private func buildSyntheticDSStore(leafRecords: [(filename: String, structID: String, ustrValue: String?)]) -> Data {
        func appendUInt32(_ d: inout Data, _ v: UInt32) {
            var be = v.bigEndian
            d.append(Data(bytes: &be, count: 4))
        }
        func appendUTF16BE(_ d: inout Data, _ s: String) {
            let units = Array(s.utf16)
            appendUInt32(&d, UInt32(units.count))
            for u in units {
                var be = u.bigEndian
                d.append(Data(bytes: &be, count: 2))
            }
        }

        // Block 1: DSDB superblock (size 32, buddy offset 0x40 -> file offset 0x44)
        var dsdb = Data()
        appendUInt32(&dsdb, 2) // rootNodeBlockID = 2
        appendUInt32(&dsdb, 0) // levels = 0 (leaf root)
        appendUInt32(&dsdb, UInt32(leafRecords.count))
        appendUInt32(&dsdb, 1) // nodeCount
        appendUInt32(&dsdb, 0x1000) // pageSize
        dsdb.append(Data(count: 32 - dsdb.count))

        // Block 2: Leaf B-tree node (size 4096, buddy offset 0x1000 -> file offset 0x1004)
        var leaf = Data()
        appendUInt32(&leaf, 0) // P = 0 (leaf)
        appendUInt32(&leaf, UInt32(leafRecords.count))
        for rec in leafRecords {
            appendUTF16BE(&leaf, rec.filename)
            leaf.append(contentsOf: rec.structID.utf8.prefix(4))
            if let str = rec.ustrValue {
                leaf.append(contentsOf: "ustr".utf8)
                appendUTF16BE(&leaf, str)
            } else {
                leaf.append(contentsOf: "blob".utf8)
                appendUInt32(&leaf, 8)
                leaf.append(Data(count: 8))
            }
        }
        leaf.append(Data(count: 4096 - leaf.count))

        // Block 0: Allocator root block (size 2048, buddy offset 0x2000 -> file offset 0x2004)
        var rootBlock = Data()
        appendUInt32(&rootBlock, 3) // 3 blocks: 0=root, 1=DSDB, 2=leaf
        appendUInt32(&rootBlock, 0)
        let rootAddr: UInt32 = 0x2000 | 11 // 2^11 = 2048
        let dsdbAddr: UInt32 = 0x0040 | 5  // 2^5 = 32
        let leafAddr: UInt32 = 0x1000 | 12 // 2^12 = 4096
        appendUInt32(&rootBlock, rootAddr)
        appendUInt32(&rootBlock, dsdbAddr)
        appendUInt32(&rootBlock, leafAddr)
        // Pad block offset table to 256 entries
        for _ in 3..<256 { appendUInt32(&rootBlock, 0) }
        // TOC: 1 entry ("DSDB" -> block 1)
        appendUInt32(&rootBlock, 1)
        rootBlock.append(4)
        rootBlock.append(contentsOf: "DSDB".utf8)
        appendUInt32(&rootBlock, 1)
        rootBlock.append(Data(count: 2048 - rootBlock.count))

        // Assemble full file (total 4 + 0x2000 + 2048 bytes)
        var file = Data(count: 4 + 0x2000 + 2048)
        var hdr = Data()
        appendUInt32(&hdr, 0x0000_0001)
        hdr.append(contentsOf: "Bud1".utf8)
        appendUInt32(&hdr, 0x2000) // rootOffset
        appendUInt32(&hdr, 2048)   // rootSize
        appendUInt32(&hdr, 0x2000) // rootOffset2
        file.replaceSubrange(0..<hdr.count, with: hdr)
        file.replaceSubrange((4 + 0x0040)..<(4 + 0x0040 + dsdb.count), with: dsdb)
        file.replaceSubrange((4 + 0x1000)..<(4 + 0x1000 + leaf.count), with: leaf)
        file.replaceSubrange((4 + 0x2000)..<(4 + 0x2000 + rootBlock.count), with: rootBlock)
        return file
    }
}
