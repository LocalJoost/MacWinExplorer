import Foundation

/// Resource-value snapshot for classifying whether a mounted volume can be ejected.
public struct VolumeFlags: Equatable {
    public let path: String
    public let isRootFileSystem: Bool?
    public let isEjectable: Bool?
    public let isRemovable: Bool?
    public let isInternal: Bool?
    public let isLocal: Bool?

    public init(
        path: String,
        isRootFileSystem: Bool? = nil,
        isEjectable: Bool? = nil,
        isRemovable: Bool? = nil,
        isInternal: Bool? = nil,
        isLocal: Bool? = nil
    ) {
        self.path = path
        self.isRootFileSystem = isRootFileSystem
        self.isEjectable = isEjectable
        self.isRemovable = isRemovable
        self.isInternal = isInternal
        self.isLocal = isLocal
    }
}

public enum VolumeLogic {
    private static let ejectKeys: Set<URLResourceKey> = [
        .volumeIsRootFileSystemKey,
        .volumeIsEjectableKey,
        .volumeIsRemovableKey,
        .volumeIsInternalKey,
        .volumeIsLocalKey,
    ]

    private static let protectedUserSubdirs: [String] = [
        "Desktop",
        "Documents",
        "Downloads",
        "Music",
        "Pictures",
        "Movies",
        "Library",
        "Public",
        ".Trash",
    ]

    /// Pure classification rule for ejectable volumes (removable media, external drives, DMGs, network mounts).
    public static func isEjectable(_ flags: VolumeFlags) -> Bool {
        if flags.path == "/" || flags.isRootFileSystem == true { return false }
        return (flags.isEjectable == true)
            || (flags.isRemovable == true)
            || (flags.isInternal == false)
            || (flags.isLocal == false)
    }

    /// Queries macOS volume resource values to determine if a mounted volume URL is ejectable.
    public static func isEjectable(_ url: URL) -> Bool {
        let std = url.standardizedFileURL
        if std.path == "/" { return false }
        guard let rv = try? std.resourceValues(forKeys: ejectKeys) else { return false }
        let flags = VolumeFlags(
            path: std.path,
            isRootFileSystem: rv.volumeIsRootFileSystem,
            isEjectable: rv.volumeIsEjectable,
            isRemovable: rv.volumeIsRemovable,
            isInternal: rv.volumeIsInternal,
            isLocal: rv.volumeIsLocal
        )
        return isEjectable(flags)
    }

    /// Returns true if `url` is a mounted volume root, `/`, `$HOME`, a standard user root folder, or a Trash root.
    /// Prevents destructive actions (`Delete` / `Delete permanently`) on critical system or mount locations.
    public static func isProtected(
        _ url: URL,
        mountedVolumes: [URL],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        uid: uid_t = getuid()
    ) -> Bool {
        let p = url.standardizedFileURL.path
        if p == "/" { return true }
        let home = homeDirectory.standardizedFileURL.path
        if p == home { return true }
        for sub in protectedUserSubdirs {
            if p == home + "/" + sub { return true }
        }
        for v in mountedVolumes {
            let vp = v.standardizedFileURL.path
            if p == vp { return true }
            if vp != "/" {
                let trashes = vp + "/.Trashes"
                if p == trashes || p == "\(trashes)/\(uid)" { return true }
            }
        }
        return false
    }

    /// Returns the most specific mounted volume containing `url`, falling back to `/`.
    public static func volumeRoot(containing url: URL, mountedVolumes: [URL]) -> URL {
        let p = url.standardizedFileURL.path
        var best = URL(fileURLWithPath: "/")
        var bestLen = 1
        for v in mountedVolumes {
            let vp = v.standardizedFileURL.path
            if vp == "/" { continue }
            if (p == vp || p.hasPrefix(vp + "/")), vp.count > bestLen {
                best = v.standardizedFileURL
                bestLen = vp.count
            }
        }
        return best
    }
}
