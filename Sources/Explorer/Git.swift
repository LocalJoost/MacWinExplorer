import Foundation

enum GitStatus: Int, Comparable {
    case normal, ignored, unversioned, added, deleted, modified, conflicted
    static func < (a: GitStatus, b: GitStatus) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .normal: return "Normal"
        case .ignored: return "Ignored"
        case .unversioned: return "Unversioned"
        case .added: return "Added"
        case .deleted: return "Deleted"
        case .modified: return "Modified"
        case .conflicted: return "Conflicted"
        }
    }
}

struct GitResult {
    let code: Int32
    let out: String
    let err: String
    var ok: Bool { code == 0 }
    var message: String {
        let s = (err.isEmpty ? out : err).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? "git exited with code \(code)" : s
    }
}

enum Git {
    static let path: String = {
        for p in ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"] where FileManager.default.isExecutableFile(atPath: p) {
            return p
        }
        return "/usr/bin/git"
    }()

    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_EDITOR"] = "true"
        env["GIT_PAGER"] = "cat"
        if let exe = Bundle.main.executablePath {
            env["GIT_ASKPASS"] = exe
            env["SSH_ASKPASS"] = exe
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["EXPLORER_ASKPASS"] = "1"
            if env["DISPLAY"] == nil { env["DISPLAY"] = ":0" }
        }
        return env
    }

    @discardableResult
    static func run(_ args: [String], in dir: URL, stdin: String? = nil) -> GitResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.currentDirectoryURL = dir
        p.environment = environment()
        let o = Pipe(), e = Pipe()
        p.standardOutput = o
        p.standardError = e
        let inPipe = stdin != nil ? Pipe() : nil
        p.standardInput = inPipe ?? FileHandle.nullDevice
        do { try p.run() } catch { return GitResult(code: -1, out: "", err: error.localizedDescription) }
        var od = Data(), ed = Data()
        let g = DispatchGroup()
        g.enter(); DispatchQueue.global().async { od = o.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        g.enter(); DispatchQueue.global().async { ed = e.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        if let stdin, let inPipe {
            inPipe.fileHandleForWriting.write(Data(stdin.utf8))
            try? inPipe.fileHandleForWriting.close()
        }
        g.wait()
        p.waitUntilExit()
        return GitResult(code: p.terminationStatus, out: String(decoding: od, as: UTF8.self), err: String(decoding: ed, as: UTF8.self))
    }

    static func runAsync(_ args: [String], in dir: URL, completion: @escaping (GitResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = run(args, in: dir)
            DispatchQueue.main.async { completion(r) }
        }
    }

    // MARK: Repository discovery

    static func repoRoot(for url: URL) -> URL? {
        var path = url.standardizedFileURL.path
        if url.pathComponents.contains(".git") { return nil }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue {
            path = (path as NSString).deletingLastPathComponent
        }
        let fm = FileManager.default
        while true {
            if fm.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) { return URL(fileURLWithPath: path) }
            let parent = (path as NSString).deletingLastPathComponent
            if parent == path || parent.isEmpty { return nil }
            path = parent
        }
    }

    static func isRepoRoot(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path)
    }

    static func gitDir(_ root: URL) -> URL {
        let dotgit = root.appendingPathComponent(".git")
        if !dotgit.isDirectoryOnDisk, let s = try? String(contentsOf: dotgit, encoding: .utf8),
           let line = s.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) {
            let p = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            return p.hasPrefix("/") ? URL(fileURLWithPath: p) : root.appendingPathComponent(p).standardizedFileURL
        }
        return dotgit
    }

    /// Current branch name read straight from HEAD (fast, used when building menus).
    static func currentBranch(_ root: URL) -> String? {
        guard let s = try? String(contentsOf: gitDir(root).appendingPathComponent("HEAD"), encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("ref: refs/heads/") { return String(t.dropFirst("ref: refs/heads/".count)) }
        return nil
    }

    static func headDescription(_ root: URL) -> String {
        if let b = currentBranch(root) { return b }
        let r = run(["rev-parse", "--short", "HEAD"], in: root)
        return r.ok ? "(detached \(r.out.trimmingCharacters(in: .whitespacesAndNewlines)))" : "(no branch)"
    }

    static func isMergeInProgress(_ root: URL) -> Bool {
        FileManager.default.fileExists(atPath: gitDir(root).appendingPathComponent("MERGE_HEAD").path)
    }

    static func rel(_ url: URL, root: URL) -> String {
        let r = root.standardizedFileURL.path, p = url.standardizedFileURL.path
        if p == r { return "." }
        if p.hasPrefix(r + "/") { return String(p.dropFirst(r.count + 1)) }
        if r == "/" { return String(p.dropFirst()) }
        return p
    }

    static func lines(_ s: String) -> [String] {
        s.split(separator: "\n", omittingEmptySubsequences: true).map { String($0).trimmingCharacters(in: .whitespaces) }
    }

    static func localBranches(_ root: URL) -> [String] {
        lines(run(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: root).out)
    }
    static func remoteBranches(_ root: URL) -> [String] {
        lines(run(["for-each-ref", "--format=%(refname:short)", "refs/remotes"], in: root).out).filter { !$0.hasSuffix("/HEAD") && $0.contains("/") }
    }
    static func tags(_ root: URL) -> [String] {
        lines(run(["for-each-ref", "--format=%(refname:short)", "--sort=-creatordate", "refs/tags"], in: root).out)
    }
    static func remotes(_ root: URL) -> [String] {
        lines(run(["remote"], in: root).out)
    }
    static func upstream(_ root: URL) -> (remote: String, branch: String)? {
        let r = run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], in: root)
        guard r.ok else { return nil }
        let s = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slash = s.firstIndex(of: "/") else { return nil }
        return (String(s[..<slash]), String(s[s.index(after: slash)...]))
    }
    static func config(_ key: String, in root: URL?, global: Bool = false) -> String {
        var args = ["config"]
        if global { args.append("--global") }
        args += ["--get", key]
        return run(args, in: root ?? URL(fileURLWithPath: NSHomeDirectory())).out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Contents of a file at a revision (nil if it does not exist there).
    static func show(_ rev: String, _ relPath: String, root: URL) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["show", "\(rev):\(relPath)"]
        p.currentDirectoryURL = root
        p.environment = environment()
        let o = Pipe()
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? d : nil
    }
}

// MARK: - Status of a whole repository (drives the overlays)

final class RepoStatus {
    let root: URL
    var files: [String: GitStatus] = [:]
    var dirs: [String: GitStatus] = [:]
    var untrackedDirs = Set<String>()
    var ignoredDirs = Set<String>()
    var overall: GitStatus = .normal
    var valid = true

    init(root: URL) { self.root = root }

    func status(for url: URL, isDir: Bool) -> GitStatus {
        guard valid else { return .normal }
        let rootPath = root.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        if p == rootPath { return overall }
        guard p.hasPrefix(rootPath + "/") || rootPath == "/" else { return .normal }
        let rel = rootPath == "/" ? String(p.dropFirst()) : String(p.dropFirst(rootPath.count + 1))
        if rel == ".git" || rel.hasPrefix(".git/") { return .ignored }
        if let s = files[rel] { return s }
        var prefix = ""
        for comp in rel.split(separator: "/") {
            prefix = prefix.isEmpty ? String(comp) : prefix + "/" + comp
            if ignoredDirs.contains(prefix) { return .ignored }
            if untrackedDirs.contains(prefix) { return .unversioned }
        }
        if isDir, let s = dirs[rel] { return s }
        return .normal
    }

    static func parseStatusCode(_ x: Character, _ y: Character) -> GitStatus {
        if x == "?" { return .unversioned }
        if x == "!" { return .ignored }
        if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") { return .conflicted }
        if x == "A" { return .added }
        if x == "D" || y == "D" { return .deleted }
        return .modified
    }

    static func compute(_ root: URL) -> RepoStatus {
        let st = RepoStatus(root: root)
        let r = Git.run(["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignored=matching"], in: root)
        guard r.ok else { st.valid = false; return st }
        let parts = r.out.split(separator: "\0", omittingEmptySubsequences: false)
        var i = 0
        while i < parts.count {
            let e = Array(parts[i]); i += 1
            guard e.count >= 4 else { continue }
            let x = e[0], y = e[1]
            var path = String(e[3...])
            if x == "R" || x == "C" { i += 1 }
            let s = parseStatusCode(x, y)
            if path.hasSuffix("/") {
                path.removeLast()
                if s == .ignored { st.ignoredDirs.insert(path); continue }
                if s == .unversioned { st.untrackedDirs.insert(path); continue }
            }
            st.files[path] = s
            if s >= .added {
                let agg: GitStatus = s == .conflicted ? .conflicted : .modified
                var comps = path.split(separator: "/").map(String.init)
                comps.removeLast()
                var prefix = ""
                st.dirs[""] = max(st.dirs[""] ?? .normal, agg)
                for c in comps {
                    prefix = prefix.isEmpty ? c : prefix + "/" + c
                    st.dirs[prefix] = max(st.dirs[prefix] ?? .normal, agg)
                }
            }
        }
        st.overall = st.dirs[""] ?? .normal
        return st
    }
}

/// Caches repository statuses and recomputes them in the background.
final class GitStatusCenter {
    static let shared = GitStatusCenter()
    private var cache: [String: RepoStatus] = [:]
    private var running = Set<String>()
    private var rerun = Set<String>()
    private let queue = DispatchQueue(label: "explorer.gitstatus", qos: .userInitiated, attributes: .concurrent)

    init() {
        NotificationCenter.default.addObserver(forName: .gitRepoChanged, object: nil, queue: .main) { [weak self] n in
            if let root = n.object as? URL { self?.request(root, force: true) }
        }
    }

    func cached(_ root: URL) -> RepoStatus? { cache[root.standardizedFileURL.path] }

    func request(_ root: URL, force: Bool = false) {
        let key = root.standardizedFileURL.path
        if !force, cache[key] != nil { return }
        if running.contains(key) {
            if force { rerun.insert(key) }
            return
        }
        running.insert(key)
        queue.async {
            let st = RepoStatus.compute(URL(fileURLWithPath: key))
            DispatchQueue.main.async {
                self.cache[key] = st
                self.running.remove(key)
                NotificationCenter.default.post(name: .gitStatusUpdated, object: key)
                if self.rerun.remove(key) != nil { self.request(URL(fileURLWithPath: key), force: true) }
            }
        }
    }

    static func notifyChanged(_ root: URL) {
        NotificationCenter.default.post(name: .gitRepoChanged, object: root.standardizedFileURL)
    }
}

// MARK: - Change entries (commit / revert / add dialogs)

struct ChangeEntry {
    var path: String          // relative to root
    var origPath: String?     // for renames
    var status: GitStatus
    var code: String          // XY
    var added: Int?
    var removed: Int?
    var checked = false

    var statusText: String {
        if code.first == "R" { return "Renamed" }
        if code.first == "C" { return "Copied" }
        return status.label
    }
}

enum GitChanges {
    /// Lists changed files (optionally restricted to pathspecs) with line counts.
    static func load(root: URL, pathspecs: [String], includeUntracked: Bool, includeIgnored: Bool = false) -> [ChangeEntry] {
        var args = ["status", "--porcelain=v1", "-z", includeUntracked ? "--untracked-files=all" : "--untracked-files=no"]
        if includeIgnored { args.append("--ignored=matching") }
        if !pathspecs.isEmpty { args.append("--"); args += pathspecs }
        let r = Git.run(args, in: root)
        var out: [ChangeEntry] = []
        let parts = r.out.split(separator: "\0", omittingEmptySubsequences: false)
        var i = 0
        while i < parts.count {
            let e = Array(parts[i]); i += 1
            guard e.count >= 4 else { continue }
            let x = e[0], y = e[1]
            let path = String(e[3...])
            var orig: String?
            if x == "R" || x == "C" { orig = i < parts.count ? String(parts[i]) : nil; i += 1 }
            let s = RepoStatus.parseStatusCode(x, y)
            if s == .ignored && !includeIgnored { continue }
            out.append(ChangeEntry(path: path, origPath: orig, status: s, code: String([x, y])))
        }
        // line stats
        var numArgs = ["diff", "HEAD", "--numstat", "-z"]
        if !pathspecs.isEmpty { numArgs.append("--"); numArgs += pathspecs }
        let n = Git.run(numArgs, in: root)
        if n.ok {
            var stats: [String: (Int?, Int?)] = [:]
            let toks = n.out.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            var j = 0
            while j < toks.count {
                let t = toks[j]; j += 1
                let f = t.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard f.count >= 3 else { continue }
                var p = f[2]
                if p.isEmpty, j + 1 < toks.count { p = toks[j + 1]; j += 2 } // rename: "" old new
                stats[p] = (Int(f[0]), Int(f[1]))
            }
            for k in out.indices { if let s = stats[out[k].path] { out[k].added = s.0; out[k].removed = s.1 } }
        }
        for k in out.indices where out[k].status == .unversioned {
            if let d = FileManager.default.contents(atPath: root.appendingPathComponent(out[k].path).path), !d.contains(0) {
                out[k].added = String(decoding: d, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).count
                out[k].removed = 0
            }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
