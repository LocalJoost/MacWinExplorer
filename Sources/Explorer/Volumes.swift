import AppKit
import ExplorerCore

/// Coordinates safe asynchronous volume ejection and protection checks.
final class VolumeOps {
    static let shared = VolumeOps()
    private var ejectingPaths = Set<String>()

    func isMountedVolume(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        return NavPane.volumes().contains { $0.standardizedFileURL.path == p }
    }

    func isEjectable(_ url: URL) -> Bool {
        VolumeLogic.isEjectable(url)
    }

    func isProtected(_ url: URL) -> Bool {
        VolumeLogic.isProtected(url, mountedVolumes: NavPane.volumes())
    }

    func isEjecting(_ url: URL) -> Bool {
        ejectingPaths.contains(url.standardizedFileURL.path)
    }

    /// Returns the enclosing mounted volume if it is ejectable; otherwise nil.
    func ejectableVolumeContaining(_ url: URL) -> URL? {
        let root = VolumeLogic.volumeRoot(containing: url, mountedVolumes: NavPane.volumes())
        return isEjectable(root) ? root : nil
    }

    func eject(_ volumeURL: URL, window: NSWindow?, completion: @escaping (Bool) -> Void = { _ in }) {
        let std = volumeURL.standardizedFileURL
        guard isEjectable(std) else { completion(false); return }
        guard !ejectingPaths.contains(std.path) else { completion(false); return }

        ejectingPaths.insert(std.path)
        NotificationCenter.default.post(name: .volumeWillEject, object: std)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: std)
                DispatchQueue.main.async {
                    self.ejectingPaths.remove(std.path)
                    NotificationCenter.default.post(name: .volumeDidEject, object: std)
                    completion(true)
                }
            } catch {
                DispatchQueue.main.async {
                    self.ejectingPaths.remove(std.path)
                    NotificationCenter.default.post(name: .volumeEjectFailed, object: std)
                    let a = NSAlert()
                    a.alertStyle = .warning
                    a.messageText = "Couldn't eject \"\(FileItem.displayName(for: std))\""
                    a.informativeText = error.localizedDescription
                    a.addButton(withTitle: "OK")
                    a.runModal()
                    completion(false)
                }
            }
        }
    }
}
