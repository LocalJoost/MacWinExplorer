import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers
import CoreServices

// MARK: - Location

enum Location: Equatable {
    case home
    case thisPC
    case trash
    case folder(URL)
    case search(URL, String)

    var folderURL: URL? {
        switch self {
        case .folder(let u), .search(let u, _): return u
        default: return nil
        }
    }

    var isTrash: Bool { self == .trash }
    var usesBrowser: Bool { folderURL != nil || self == .trash }

    var title: String {
        switch self {
        case .home: return "Home"
        case .thisPC: return "This PC"
        case .trash: return "Recycle Bin"
        case .folder(let u): return FileItem.displayName(for: u)
        case .search(let u, let q): return "\(q) - Search Results in \(FileItem.displayName(for: u))"
        }
    }

    static func == (a: Location, b: Location) -> Bool {
        switch (a, b) {
        case (.home, .home), (.thisPC, .thisPC), (.trash, .trash): return true
        case (.folder(let x), .folder(let y)): return x.standardizedFileURL.path == y.standardizedFileURL.path
        case (.search(let x, let q1), .search(let y, let q2)): return x.path == y.path && q1 == q2
        default: return false
        }
    }
}

// MARK: - FileItem

final class FileItem: Hashable {
    static let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey,
                                         .creationDateKey, .localizedTypeDescriptionKey, .isSymbolicLinkKey, .isApplicationKey,
                                         .isAliasFileKey]

    let url: URL
    let name: String
    let isFolder: Bool        // navigable folder (directory that is not a package, or a symlink to one)
    let isPackage: Bool
    let isHidden: Bool
    let isSymlink: Bool
    let size: Int64?
    let modified: Date?
    let created: Date?
    let typeName: String
    var gitStatus: GitStatus?
    var thumbnail: NSImage?

    var path: String { url.path }
    var ext: String { url.pathExtension }

    init(url u: URL) {
        let url = u.standardizedFileURL
        self.url = url
        let v = try? url.resourceValues(forKeys: Set(FileItem.keys))
        name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        isSymlink = v?.isSymbolicLink ?? false
        isPackage = v?.isPackage ?? false
        var dir = (v?.isDirectory ?? false) && !isPackage
        if isSymlink {
            var isD: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.resolvingSymlinksInPath().path, isDirectory: &isD), isD.boolValue {
                dir = !(NSWorkspace.shared.isFilePackage(atPath: url.resolvingSymlinksInPath().path))
            }
        }
        isFolder = dir
        isHidden = (v?.isHidden ?? false) || name.hasPrefix(".")
        size = dir ? nil : (v?.fileSize).map { Int64($0) }
        modified = v?.contentModificationDate
        created = v?.creationDate
        if dir {
            typeName = "File folder"
        } else if v?.isApplication == true {
            typeName = "Application"
        } else if let t = v?.localizedTypeDescription, !t.isEmpty {
            typeName = t
        } else {
            typeName = url.pathExtension.isEmpty ? "File" : "\(url.pathExtension.uppercased()) File"
        }
    }

    func displayName(showExtensions: Bool) -> String {
        if showExtensions || isFolder || ext.isEmpty { return name }
        if isPackage && ext == "app" { return url.deletingPathExtension().lastPathComponent }
        return url.deletingPathExtension().lastPathComponent
    }

    static func displayName(for url: URL) -> String {
        if url.path == "/" {
            return (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "Macintosh HD"
        }
        return url.lastPathComponent
    }

    static func == (a: FileItem, b: FileItem) -> Bool { a.url == b.url }
    func hash(into h: inout Hasher) { h.combine(url) }

    static func list(_ dir: URL, showHidden: Bool) throws -> [FileItem] {
        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                               options: showHidden ? [] : [.skipsHiddenFiles])
        return urls.compactMap { u in
            let it = FileItem(url: u)
            if !showHidden && it.isHidden { return nil }
            return it
        }
    }

    var canThumbnail: Bool {
        guard !isFolder, !isPackage, let t = UTType(filenameExtension: ext) else { return false }
        return t.conforms(to: .image) || t.conforms(to: .movie) || t.conforms(to: .pdf) || t.conforms(to: .audiovisualContent)
    }
}

// MARK: - Formatting

enum Fmt {
    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()
    static let longDate: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .medium
        return f
    }()
    static let grouping: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        return f
    }()

    /// Size column format: rounded up to KB like Explorer.
    static func kb(_ b: Int64) -> String {
        let k = (b + 1023) / 1024
        return (grouping.string(from: NSNumber(value: k)) ?? "\(k)") + " KB"
    }

    /// "1.20 MB" style, as in the status bar / properties.
    static func human(_ b: Int64) -> String {
        if b < 1024 { return "\(b) bytes" }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var v = Double(b) / 1024
        var i = 0
        while v >= 1000 && i < units.count - 1 { v /= 1024; i += 1 }
        let s: String
        if v >= 100 { s = String(format: "%.0f", v) } else if v >= 10 { s = String(format: "%.1f", v) } else { s = String(format: "%.2f", v) }
        return "\(s) \(units[i])"
    }

    static func bytes(_ b: Int64) -> String {
        (grouping.string(from: NSNumber(value: b)) ?? "\(b)") + " bytes"
    }

    static func items(_ n: Int) -> String { n == 1 ? "1 item" : "\(grouping.string(from: NSNumber(value: n)) ?? "\(n)") items" }
}

// MARK: - Preferences

enum ViewMode: Int, CaseIterable {
    case extraLarge, large, medium, small, list, details, tiles

    var title: String {
        switch self {
        case .extraLarge: return "Extra large icons"
        case .large: return "Large icons"
        case .medium: return "Medium icons"
        case .small: return "Small icons"
        case .list: return "List"
        case .details: return "Details"
        case .tiles: return "Tiles"
        }
    }
    var symbol: String {
        switch self {
        case .extraLarge, .large: return "photo"
        case .medium: return "square.grid.2x2"
        case .small: return "square.grid.3x3"
        case .list: return "list.bullet"
        case .details: return "list.bullet.rectangle"
        case .tiles: return "rectangle.grid.1x2"
        }
    }
}

enum SortKey: String, CaseIterable {
    case name, date, type, size, folder
    var title: String {
        switch self {
        case .name: return "Name"
        case .date: return "Date modified"
        case .type: return "Type"
        case .size: return "Size"
        case .folder: return "Folder"
        }
    }
}

enum RightPaneMode: Int { case none, preview, details }

extension Notification.Name {
    static let prefsChanged = Notification.Name("ExplorerPrefsChanged")
    static let gitStatusUpdated = Notification.Name("ExplorerGitStatusUpdated")
    static let gitRepoChanged = Notification.Name("ExplorerGitRepoChanged")
    static let pinsChanged = Notification.Name("ExplorerPinsChanged")
    static let clipboardChanged = Notification.Name("ExplorerClipboardChanged")
    static let trashChanged = Notification.Name("ExplorerTrashChanged")
    static let trashStateUpdated = Notification.Name("ExplorerTrashStateUpdated")
    static let volumeWillEject = Notification.Name("ExplorerVolumeWillEject")
    static let volumeDidEject = Notification.Name("ExplorerVolumeDidEject")
    static let volumeEjectFailed = Notification.Name("ExplorerVolumeEjectFailed")
}

enum Prefs {
    static let d = UserDefaults.standard

    static var viewMode: ViewMode {
        get { d.object(forKey: "viewMode") == nil ? .details : (ViewMode(rawValue: d.integer(forKey: "viewMode")) ?? .details) }
        set { d.set(newValue.rawValue, forKey: "viewMode"); changed() }
    }
    static var showHidden: Bool {
        get { d.bool(forKey: "showHidden") }
        set { d.set(newValue, forKey: "showHidden"); changed() }
    }
    static var showExtensions: Bool {
        get { d.object(forKey: "showExtensions") as? Bool ?? true }
        set { d.set(newValue, forKey: "showExtensions"); changed() }
    }
    static var showNavPane: Bool {
        get { d.object(forKey: "showNavPane") as? Bool ?? true }
        set { d.set(newValue, forKey: "showNavPane"); changed() }
    }
    static var compact: Bool {
        get { d.object(forKey: "compact") as? Bool ?? false }
        set { d.set(newValue, forKey: "compact"); changed() }
    }
    static var rightPane: RightPaneMode {
        get { RightPaneMode(rawValue: d.integer(forKey: "rightPane")) ?? .none }
        set { d.set(newValue.rawValue, forKey: "rightPane"); changed() }
    }
    static var sortKey: SortKey {
        get { SortKey(rawValue: d.string(forKey: "sortKey") ?? "name") ?? .name }
        set { d.set(newValue.rawValue, forKey: "sortKey"); changed() }
    }
    static var sortAscending: Bool {
        get { d.object(forKey: "sortAscending") as? Bool ?? true }
        set { d.set(newValue, forKey: "sortAscending"); changed() }
    }
    static var macWindowButtons: Bool {
        get { d.bool(forKey: "macWindowButtons") }
        set { d.set(newValue, forKey: "macWindowButtons"); changed() }
    }
    static var showOverlays: Bool {
        get { d.object(forKey: "showOverlays") as? Bool ?? true }
        set { d.set(newValue, forKey: "showOverlays"); changed() }
    }

    static var defaultPins: [String] {
        let h = FileManager.default.homeDirectoryForCurrentUser.path
        return ["Desktop", "Downloads", "Documents", "Pictures", "Music", "Movies"].map { h + "/" + $0 }
    }
    static var pinned: [String] {
        get { d.stringArray(forKey: "pinned") ?? defaultPins }
        set { d.set(newValue, forKey: "pinned"); NotificationCenter.default.post(name: .pinsChanged, object: nil) }
    }
    static func isPinned(_ u: URL) -> Bool { pinned.contains(u.standardizedFileURL.path) }
    static func togglePin(_ u: URL) {
        let p = u.standardizedFileURL.path
        if let i = pinned.firstIndex(of: p) { pinned.remove(at: i) } else { pinned.append(p) }
    }

    static var recent: [String] {
        get { d.stringArray(forKey: "recent") ?? [] }
        set { d.set(Array(newValue.prefix(40)), forKey: "recent") }
    }
    static func addRecent(_ u: URL) {
        var r = recent
        r.removeAll { $0 == u.path }
        r.insert(u.path, at: 0)
        recent = r
    }

    private static func changed() { NotificationCenter.default.post(name: .prefsChanged, object: nil) }
}

// MARK: - Icon & thumbnail cache

final class IconProvider {
    static let shared = IconProvider()
    private var byExt: [String: NSImage] = [:]
    private let perFile = NSCache<NSString, NSImage>()
    private static let perFileExts: Set<String> = ["app", "icns", "exe", "prefpane", "workflow", ""]

    func icon(for item: FileItem) -> NSImage {
        if item.isFolder { return Icons.folder() }
        let e = item.ext.lowercased()
        if item.isPackage || Self.perFileExts.contains(e) {
            if let c = perFile.object(forKey: item.path as NSString) { return c }
            let i = NSWorkspace.shared.icon(forFile: item.path)
            perFile.setObject(i, forKey: item.path as NSString)
            return i
        }
        if let c = byExt[e] { return c }
        let i: NSImage
        if let t = UTType(filenameExtension: e) { i = NSWorkspace.shared.icon(for: t) } else { i = NSWorkspace.shared.icon(forFile: item.path) }
        byExt[e] = i
        return i
    }
}

final class Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, NSImage>()
    private var inflight = Set<String>()

    /// Returns a cached thumbnail, or nil and calls `ready` later (main thread) when generated.
    func thumbnail(for item: FileItem, size: CGFloat, ready: @escaping (NSImage) -> Void) -> NSImage? {
        let key = "\(item.path)|\(Int(size))|\(item.modified?.timeIntervalSince1970 ?? 0)"
        if let c = cache.object(forKey: key as NSString) { return c }
        guard !inflight.contains(key) else { return nil }
        inflight.insert(key)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let req = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: size, height: size), scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            DispatchQueue.main.async {
                self.inflight.remove(key)
                guard let rep else { return }
                let img = rep.nsImage
                self.cache.setObject(img, forKey: key as NSString)
                ready(img)
            }
        }
        return nil
    }
}

// MARK: - FSEvents watcher

final class FSWatcher {
    private var stream: FSEventStreamRef?
    private let handler: ([String]) -> Void

    init?(paths: [String], latency: Double = 0.25, handler: @escaping ([String]) -> Void) {
        self.handler = handler
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<FSWatcher>.fromOpaque(info).takeUnretainedValue()
            let arr = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            me.handler(Array(arr.prefix(count)))
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)) else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, DispatchQueue.main)
        FSEventStreamStart(s)
    }

    deinit {
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }
}

// MARK: - Recent files (Spotlight)

enum RecentFiles {
    static func load(completion: @escaping ([(URL, Date)]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var out: [(URL, Date)] = []
            var seen = Set<String>()
            // Files opened through this app
            for p in Prefs.recent where FileManager.default.fileExists(atPath: p) {
                let u = URL(fileURLWithPath: p)
                let d = (try? u.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate) ?? Date.distantPast
                out.append((u, d)); seen.insert(p)
            }
            // Spotlight's last-used dates
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            p.arguments = ["-onlyin", NSHomeDirectory(), "kMDItemLastUsedDate >= $time.today(-21) && kMDItemContentTypeTree != public.folder && kMDItemContentType != com.apple.application-bundle"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
                for path in lines.prefix(400) {
                    if seen.contains(path) || path.contains("/Library/") || path.contains("/.") || path.contains(".app/") { continue }
                    guard let md = MDItemCreate(nil, path as CFString),
                          let d = MDItemCopyAttribute(md, kMDItemLastUsedDate) as? Date else { continue }
                    out.append((URL(fileURLWithPath: path), d)); seen.insert(path)
                }
            }
            out.sort { $0.1 > $1.1 }
            let result = Array(out.prefix(40))
            DispatchQueue.main.async { completion(result) }
        }
    }
}

// MARK: - Search

final class SearchOperation {
    private(set) var cancelled = false
    func cancel() { cancelled = true }

    func start(root: URL, query: String, showHidden: Bool, batch: @escaping ([FileItem]) -> Void, done: @escaping (Int) -> Void) {
        let q = query.lowercased()
        let wildcard = q.contains("*") || q.contains("?")
        DispatchQueue.global(qos: .userInitiated).async {
            var opts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
            if !showHidden { opts.insert(.skipsHiddenFiles) }
            let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: FileItem.keys, options: opts, errorHandler: { _, _ in true })
            var pending: [FileItem] = []
            var last = Date()
            var total = 0
            while let u = e?.nextObject() as? URL {
                if self.cancelled { return }
                let n = u.lastPathComponent.lowercased()
                let match = wildcard ? fnmatch(q, n, 0) == 0 : n.contains(q)
                if match {
                    pending.append(FileItem(url: u))
                    total += 1
                }
                if !pending.isEmpty && (pending.count >= 200 || Date().timeIntervalSince(last) > 0.25) {
                    let b = pending; pending = []; last = Date()
                    DispatchQueue.main.async { if !self.cancelled { batch(b) } }
                }
                if total >= 20000 { break }
            }
            let b = pending
            DispatchQueue.main.async {
                if self.cancelled { return }
                if !b.isEmpty { batch(b) }
                done(total)
            }
        }
    }
}

// MARK: - Helpers

extension URL {
    var isDirectoryOnDisk: Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }
    func isAncestor(of other: URL) -> Bool {
        let a = standardizedFileURL.path, b = other.standardizedFileURL.path
        return b.hasPrefix(a == "/" ? "/" : a + "/")
    }
    var volumeID: AnyHashable? {
        (try? resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? AnyHashable
    }
}

func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

func openTerminal(at dir: URL) {
    let cfg = NSWorkspace.OpenConfiguration()
    let candidates = ["com.mitchellh.ghostty", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.apple.Terminal"]
    for id in candidates {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.open([dir], withApplicationAt: app, configuration: cfg)
            return
        }
    }
}
