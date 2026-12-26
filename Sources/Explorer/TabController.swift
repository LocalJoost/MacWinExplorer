import AppKit

/// One Explorer tab: toolbar, command bar, navigation pane, contents, preview pane and status bar.
final class TabController: NSViewController, BrowserDelegate, NavPaneDelegate, AddressBarDelegate, NSSearchFieldDelegate, NSSplitViewDelegate, NSMenuItemValidation {
    weak var host: ExplorerWindowController?
    private(set) var location: Location
    private var backStack: [Location] = []
    private var forwardStack: [Location] = []

    // Chrome
    private let toolbar = ColorView(Theme.chrome)
    private lazy var backBtn = HoverButton(symbol: "arrow.left", size: 14, tooltip: "Back (Alt+Left Arrow)") { [weak self] in self?.goBack(nil) }
    private lazy var fwdBtn = HoverButton(symbol: "arrow.right", size: 14, tooltip: "Forward (Alt+Right Arrow)") { [weak self] in self?.goForward(nil) }
    private lazy var upBtn = HoverButton(symbol: "arrow.up", size: 14, tooltip: "Up to parent folder (Alt+Up Arrow)") { [weak self] in self?.goUp(nil) }
    private lazy var refreshBtn = HoverButton(symbol: "arrow.clockwise", size: 13, tooltip: "Refresh (F5)") { [weak self] in self?.refresh(nil) }
    let address = AddressBar()
    let searchField = NSSearchField()
    let commandBar = ColorView(Theme.chrome)
    private var cmd: [String: HoverButton] = [:]
    private var cmdTrashSep: NSView?
    private var cmdNewSep: NSView?
    private let split = NSSplitView()
    let nav = NavPane()
    private let center = NSView()
    let rightPane = RightPane()
    private let statusBar = ColorView(Theme.content)
    private let statusLeft = Theme.label("", font: Theme.font, color: Theme.text)
    private let statusRight = Theme.label("", font: Theme.font, color: Theme.secondaryText)
    private lazy var statusDetailsBtn = HoverButton(symbol: "list.bullet", size: 12, tooltip: "Details") { [weak self] in self?.setViewMode(.details) }
    private lazy var statusIconsBtn = HoverButton(symbol: "square.grid.2x2", size: 12, tooltip: "Large icons") { [weak self] in self?.setViewMode(.large) }
    private let emptyLabel = Theme.label("This folder is empty.", color: Theme.secondaryText)

    // Content
    private(set) lazy var details = DetailsBrowser(delegate: self)
    private(set) lazy var icons = IconsBrowser(delegate: self)
    private(set) lazy var home = HomeView(tab: self)
    private(set) lazy var thisPC = ThisPCView(tab: self)
    private(set) lazy var trashPermissionView: TrashPermissionView = {
        let v = TrashPermissionView()
        v.onOpenSettings = { TrashService.shared.openFullDiskAccessSettings() }
        v.onEmptyViaFinder = { [weak self] in self?.emptyRecycleBin(nil) }
        v.onRetry = { [weak self] in self?.reloadTrash() }
        return v
    }()
    private(set) var trashPermissionDenied = false
    private var currentContent: NSView?
    var browser: BrowserView? {
        guard location.usesBrowser, !(location.isTrash && trashPermissionDenied) else { return nil }
        return Prefs.viewMode == .details ? details : icons
    }

    private(set) var allItems: [FileItem] = []
    private(set) var items: [FileItem] = []
    private var watcher: FSWatcher?
    private(set) var repoRoot: URL?
    private var childRepos: [String: URL] = [:]   // child folder path -> repo root (when browsing a non-repo folder)
    private var searchOp: SearchOperation?
    private var searchDebounce: Timer?
    private var reloadDebounce: DispatchWorkItem?
    private var loadGeneration = 0
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var lastError: String?

    var tabIcon: NSImage {
        switch location {
        case .home: return Theme.symbol("house.fill", size: 12, color: NSColor(hex: 0x3B82C4)) ?? Icons.folder(16)
        case .thisPC: return Theme.symbol("desktopcomputer", size: 12, color: NSColor(hex: 0x2A7FC9)) ?? Icons.folder(16)
        case .trash:
            let sym = TrashService.shared.hasItems == true ? "trash.fill" : "trash"
            return Theme.symbol(sym, size: 12, color: NSColor(hex: 0x5B7DA8)) ?? Icons.folder(16)
        case .search: return Theme.symbol("magnifyingglass", size: 12) ?? Icons.folder(16)
        case .folder(let u): return Icons.special(for: u, size: 16)
        }
    }

    init(location: Location) {
        self.location = location
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Layout

    override func loadView() {
        let root = ColorView(Theme.content)
        view = root

        // Toolbar row
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(toolbar)
        let navBtns = NSStackView(views: [backBtn, fwdBtn, upBtn, refreshBtn])
        navBtns.spacing = 2
        navBtns.translatesAutoresizingMaskIntoConstraints = false
        for b in [backBtn, fwdBtn, upBtn, refreshBtn] { b.fixedSize = NSSize(width: 36, height: 32) }
        address.delegate = self
        searchField.placeholderString = "Search"
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = false
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchFieldAction)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.controlSize = .large
        searchField.font = Theme.font
        toolbar.addSubview(navBtns)
        toolbar.addSubview(address)
        toolbar.addSubview(searchField)

        // Command bar
        commandBar.bottomBorder = Theme.separator
        root.addSubview(commandBar)
        buildCommandBar()

        // Split view
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.translatesAutoresizingMaskIntoConstraints = false
        nav.delegate = self
        let navContainer = ColorView(Theme.content)
        navContainer.rightBorder = Theme.separator
        navContainer.addSubview(nav.view)
        pin(nav.view, in: navContainer, insets: NSEdgeInsets(top: 4, left: 0, bottom: 0, right: 1))
        center.translatesAutoresizingMaskIntoConstraints = false
        split.addArrangedSubview(navContainer)
        split.addArrangedSubview(center)
        split.addArrangedSubview(rightPane)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 2)
        root.addSubview(split)
        emptyLabel.isHidden = true

        // Status bar
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(statusBar)
        for b in [statusDetailsBtn, statusIconsBtn] { b.fixedSize = NSSize(width: 26, height: 22); b.cornerRadius = 3 }
        let rightStack = NSStackView(views: [statusDetailsBtn, statusIconsBtn])
        rightStack.spacing = 2
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(statusLeft)
        statusBar.addSubview(statusRight)
        statusBar.addSubview(rightStack)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 46),
            navBtns.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 8),
            navBtns.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            address.leadingAnchor.constraint(equalTo: navBtns.trailingAnchor, constant: 8),
            address.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            address.heightAnchor.constraint(equalToConstant: 32),
            searchField.leadingAnchor.constraint(equalTo: address.trailingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -12),
            searchField.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            searchField.widthAnchor.constraint(equalTo: toolbar.widthAnchor, multiplier: 0.24),

            commandBar.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            commandBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            commandBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            commandBar.heightAnchor.constraint(equalToConstant: 46),

            split.topAnchor.constraint(equalTo: commandBar.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 26),
            statusLeft.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 14),
            statusLeft.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusRight.leadingAnchor.constraint(equalTo: statusLeft.trailingAnchor, constant: 18),
            statusRight.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusRight.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -10),
            rightStack.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -8),
            rightStack.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            navContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            center.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .prefsChanged, object: nil, queue: .main) { [weak self] _ in self?.prefsChanged() })
        observers.append(nc.addObserver(forName: .gitStatusUpdated, object: nil, queue: .main) { [weak self] n in self?.gitStatusUpdated(n.object as? String) })
        observers.append(nc.addObserver(forName: .clipboardChanged, object: nil, queue: .main) { [weak self] _ in
            self?.browser?.refreshDecorations(); self?.updateCommandBar()
        })
        observers.append(nc.addObserver(forName: .trashChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.location.isTrash { self.reloadTrash() } else { self.updateCommandBar() }
        })
        observers.append(nc.addObserver(forName: .trashStateUpdated, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.location.isTrash { self.host?.titleChanged() }
            self.updateCommandBar()
        })
        observers.append(nc.addObserver(forName: .volumeWillEject, object: nil, queue: .main) { [weak self] n in
            guard let self, let vol = n.object as? URL, let cur = self.location.folderURL else { return }
            if cur.standardizedFileURL.path == vol.standardizedFileURL.path || vol.isAncestor(of: cur) {
                self.watcher = nil
            }
        })
        observers.append(nc.addObserver(forName: .volumeEjectFailed, object: nil, queue: .main) { [weak self] n in
            guard let self, let vol = n.object as? URL, let cur = self.location.folderURL else { return }
            if cur.standardizedFileURL.path == vol.standardizedFileURL.path || vol.isAncestor(of: cur) {
                self.setupWatcher()
            }
        })

        let wnc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(wnc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.location == .thisPC { self.thisPC.reload() }
            else if self.location.isTrash { self.reloadTrash() }
        })
        workspaceObservers.append(wnc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] n in
            guard let self else { return }
            let vol = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            if self.location == .thisPC {
                self.thisPC.reload()
            } else if let vol, let cur = self.location.folderURL,
                      (cur.standardizedFileURL.path == vol.standardizedFileURL.path || vol.isAncestor(of: cur)) {
                self.navigate(to: .thisPC, record: false)
            } else if self.location.isTrash {
                self.reloadTrash()
            }
        })

        applyPanes()
        navigate(to: location, record: false)
    }

    private func pin(_ v: NSView, in c: NSView, insets: NSEdgeInsets = NSEdgeInsets()) {
        v.translatesAutoresizingMaskIntoConstraints = false
        if v.superview !== c { c.addSubview(v) }
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: c.topAnchor, constant: insets.top),
            v.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: insets.left),
            v.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -insets.right),
            v.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -insets.bottom),
        ])
    }

    private func buildCommandBar() {
        func btn(_ key: String, _ sym: String, _ title: String = "", tip: String, chevron: Bool = false, action: (() -> Void)? = nil, menu: (() -> NSMenu?)? = nil) -> HoverButton {
            let b = HoverButton(symbol: sym, title: title, size: 15, tooltip: tip, action: action)
            b.showsChevron = chevron
            b.menuProvider = menu
            if title.isEmpty { b.fixedSize = NSSize(width: 38, height: 34) }
            cmd[key] = b
            return b
        }
        func sep() -> NSView {
            let v = ColorView(Theme.separator)
            v.widthAnchor.constraint(equalToConstant: 1).isActive = true
            v.heightAnchor.constraint(equalToConstant: 22).isActive = true
            return v
        }
        let emptyTrash = btn("emptyTrash", "trash.slash", "Empty Recycle Bin", tip: "Empty Recycle Bin (Shift+Cmd+Backspace)") { [weak self] in self?.emptyRecycleBin(nil) }
        let restore = btn("restore", "arrow.uturn.backward.circle", "Restore all", tip: "Restore selected items (or all items)") { [weak self] in self?.restoreSelectedOrAll(nil) }
        let sTrash = sep()
        cmdTrashSep = sTrash
        let newB = btn("new", "plus.circle", "New", tip: "Create a new item in the current location.", chevron: true, menu: { [weak self] in self?.newMenu() })
        let sNew = sep()
        cmdNewSep = sNew
        let cut = btn("cut", "scissors", tip: "Cut (Ctrl+X)") { [weak self] in self?.cut(nil) }
        let copy = btn("copy", "doc.on.doc", tip: "Copy (Ctrl+C)") { [weak self] in self?.copy(nil) }
        let paste = btn("paste", "doc.on.clipboard", tip: "Paste (Ctrl+V)") { [weak self] in self?.paste(nil) }
        let rename = btn("rename", "character.cursor.ibeam", tip: "Rename (F2)") { [weak self] in self?.renameSelected(nil) }
        let share = btn("share", "square.and.arrow.up", tip: "Share") { [weak self] in self?.shareSelected() }
        let del = btn("delete", "trash", tip: "Delete (Delete)") { [weak self] in self?.delete(nil) }
        let sort = btn("sort", "arrow.up.arrow.down", "Sort", tip: "Sort items", chevron: true, menu: { [weak self] in self?.sortMenu() })
        let viewB = btn("view", "rectangle.grid.1x2", "View", tip: "Layout and view options", chevron: true, menu: { [weak self] in self?.viewMenu() })
        let filter = btn("filter", "line.3.horizontal.decrease", "Filter", tip: "Filter items", chevron: true, menu: { [weak self] in self?.filterMenu() })
        let more = btn("more", "ellipsis", tip: "See more", menu: { [weak self] in self?.moreMenu() })
        let left = NSStackView(views: [emptyTrash, restore, sTrash, newB, sNew, cut, copy, paste, rename, share, del, sep(), sort, viewB, filter, sep(), more])
        left.spacing = 4
        left.translatesAutoresizingMaskIntoConstraints = false
        let detailsB = btn("details", "sidebar.right", "Details", tip: "Show or hide the details pane (Alt+Shift+P)") { [weak self] in self?.toggleDetailsPane(nil) }
        detailsB.translatesAutoresizingMaskIntoConstraints = false
        commandBar.addSubview(left)
        commandBar.addSubview(detailsB)
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: commandBar.leadingAnchor, constant: 10),
            left.centerYAnchor.constraint(equalTo: commandBar.centerYAnchor),
            detailsB.trailingAnchor.constraint(equalTo: commandBar.trailingAnchor, constant: -10),
            detailsB.centerYAnchor.constraint(equalTo: commandBar.centerYAnchor),
            detailsB.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 8),
        ])
    }

    private var filterExt: String?
    var currentFilter: String? { filterExt }
    func setFilter(_ f: String?) {
        filterExt = f
        applySortAndDisplay()
        updateCommandBar()
    }

    private func applyPanes() {
        split.subviews[0].isHidden = !Prefs.showNavPane
        rightPane.mode = Prefs.rightPane
        split.subviews[2].isHidden = Prefs.rightPane == .none
        split.adjustSubviews()
        if didInitialSplit { layoutSplit() }
        cmd["details"]?.isToggled = Prefs.rightPane == .details
        updateRightPane()
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        i == 0 ? 120 : proposed
    }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        i == 0 ? min(proposed, splitView.bounds.width * 0.5) : proposed
    }
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    private var didInitialSplit = false
    private var navWidth: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "navWidth") as? Double ?? 230) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "navWidth") }
    }
    private var rightWidth: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "rightWidth") as? Double ?? 320) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "rightWidth") }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !didInitialSplit, split.bounds.width > 400 else { return }
        didInitialSplit = true
        layoutSplit()
    }

    private func layoutSplit() {
        guard split.bounds.width > 400 else { return }
        if Prefs.rightPane != .none { split.setPosition(split.bounds.width - max(200, rightWidth), ofDividerAt: 1) }
        if Prefs.showNavPane { split.setPosition(max(140, min(navWidth, split.bounds.width * 0.45)), ofDividerAt: 0) }
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard didInitialSplit, NSEvent.pressedMouseButtons != 0 else { return }
        let nav = split.subviews[0], right = split.subviews[2]
        if !nav.isHidden && nav.frame.width > 100 { navWidth = nav.frame.width }
        if !right.isHidden && right.frame.width > 150 { rightWidth = right.frame.width }
    }

    func didActivate() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let b = self.browser { b.focus() } else { self.view.window?.makeFirstResponder(self.currentContent) }
        }
        updateCommandBar()
    }

    func teardown() {
        watcher = nil
        searchOp?.cancel()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers = []
    }

    // MARK: - Navigation

    func navigate(to loc: Location, record: Bool = true, select: URL? = nil) {
        if case .folder(let u) = loc {
            if !u.isDirectoryOnDisk {
                let a = NSAlert()
                a.messageText = "Location is not available"
                a.informativeText = "\(u.path) is unavailable. If the location is on this Mac, make sure the device or drive is connected, then try again."
                a.runModal()
                return
            }
        }
        if record, loc != location {
            backStack.append(location)
            if backStack.count > 100 { backStack.removeFirst() }
            forwardStack.removeAll()
        }
        if case .search = loc {} else {
            searchOp?.cancel()
            searchOp = nil
            if searchField.stringValue != "" && !searchField.currentEditorIsActive { searchField.stringValue = "" }
        }
        filterExt = nil
        trashPermissionDenied = false
        location = loc
        loadGeneration += 1
        allItems = []
        items = []
        repoRoot = nil
        childRepos = [:]
        showContent()
        address.set(location: loc, icon: tabIcon)
        searchField.placeholderString = "Search \(loc.folderURL.map { FileItem.displayName(for: $0) } ?? loc.title)"
        nav.highlight(loc)
        host?.titleChanged()
        setupWatcher()

        switch loc {
        case .home: home.reload()
        case .thisPC: thisPC.reload()
        case .trash:
            reloadTrash(selecting: select.map { [$0] } ?? [], scroll: true)
            DispatchQueue.main.async { self.browser?.focus() }
        case .folder(let u):
            repoRoot = Git.repoRoot(for: u)
            reload(selecting: select.map { [$0] } ?? [], scroll: true)
            DispatchQueue.main.async { self.browser?.focus() }
        case .search(let root, let q):
            startSearch(root: root, query: q)
        }
        updateChrome()
    }

    private func showContent() {
        let v: NSView
        switch location {
        case .home: v = home.view
        case .thisPC: v = thisPC.view
        case .trash where trashPermissionDenied: v = trashPermissionView
        default:
            if Prefs.viewMode == .details { details.applyPrefs(); v = details.view } else { icons.mode = Prefs.viewMode; v = icons.view }
        }
        if currentContent !== v {
            currentContent?.removeFromSuperview()
            pin(v, in: center)
            currentContent = v
        }
        if emptyLabel.superview !== center {
            center.addSubview(emptyLabel)
            NSLayoutConstraint.activate([
                emptyLabel.centerXAnchor.constraint(equalTo: center.centerXAnchor),
                emptyLabel.topAnchor.constraint(equalTo: center.topAnchor, constant: 60),
            ])
        }
        emptyLabel.isHidden = true
    }

    private func setupWatcher() {
        watcher = nil
        guard case .folder(let u) = location else { return }
        var paths = [u.path]
        if let r = repoRoot, r.path != u.path { paths.append(r.path) }
        watcher = FSWatcher(paths: paths) { [weak self] changed in self?.fsChanged(changed) }
    }

    private func fsChanged(_ paths: [String]) {
        guard case .folder(let u) = location else { return }
        let me = u.standardizedFileURL.path
        var listing = false
        var gitTouched = false
        for p in paths {
            var pp = p
            if pp.hasSuffix("/") && pp.count > 1 { pp.removeLast() }
            if pp == me || (pp as NSString).deletingLastPathComponent == me { listing = true }
            if repoRoot != nil || !childRepos.isEmpty { gitTouched = true }
        }
        reloadDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if listing { self.reload(selecting: [], scroll: false) }
            if gitTouched { self.requestGit(force: true) }
        }
        reloadDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func reload(selecting: [URL] = [], scroll: Bool = false) {
        if case .trash = location {
            reloadTrash(selecting: selecting, scroll: scroll)
            return
        }
        guard case .folder(let dir) = location else {
            if case .home = location { home.reload() }
            if case .thisPC = location { thisPC.reload() }
            return
        }
        let gen = loadGeneration
        let showHidden = Prefs.showHidden
        DispatchQueue.global(qos: .userInitiated).async {
            var err: String?
            var list: [FileItem] = []
            do { list = try FileItem.list(dir, showHidden: showHidden) } catch { err = error.localizedDescription }
            DispatchQueue.main.async {
                guard gen == self.loadGeneration else { return }
                self.lastError = err
                self.allItems = list
                self.detectChildRepos()
                self.applyGitStatus()
                self.applySortAndDisplay()
                if !selecting.isEmpty { self.browser?.select(Set(selecting.map(\.standardizedFileURL)), scroll: scroll) }
                self.updateChrome()
                self.requestGit(force: true)
            }
        }
    }

    func reloadTrash(selecting: [URL] = [], scroll: Bool = false) {
        guard location.isTrash else { return }
        let gen = loadGeneration
        TrashService.shared.listItems { [weak self] result in
            guard let self, gen == self.loadGeneration, self.location.isTrash else { return }
            switch result {
            case .ok(let list):
                self.trashPermissionDenied = false
                self.lastError = nil
                self.showContent()
                self.allItems = list
                self.applySortAndDisplay()
                if !selecting.isEmpty { self.browser?.select(Set(selecting.map(\.standardizedFileURL)), scroll: scroll) }
            case .permissionDenied:
                self.trashPermissionDenied = true
                self.lastError = nil
                self.allItems = []
                self.items = []
                self.showContent()
                self.emptyLabel.isHidden = true
            case .error(let msg):
                self.trashPermissionDenied = false
                self.lastError = msg
                self.allItems = []
                self.showContent()
                self.applySortAndDisplay()
            }
            self.address.set(location: self.location, icon: self.tabIcon)
            self.host?.titleChanged()
            self.updateChrome()
        }
    }

    func applySortAndDisplay() {
        var list = allItems
        if let f = filterExt { list = list.filter { f == "folder" ? $0.isFolder : $0.ext.lowercased() == f } }
        items = sortItems(list)
        browser?.display(items)
        let emptyText: String
        if let e = lastError {
            emptyText = e
        } else if location.isTrash {
            emptyText = "Recycle Bin is empty."
        } else if location.folderURL != nil && searchOp != nil {
            emptyText = "Searching..."
        } else if isSearch {
            emptyText = "No items match your search."
        } else {
            emptyText = "This folder is empty."
        }
        emptyLabel.stringValue = emptyText
        emptyLabel.isHidden = !(items.isEmpty && location.usesBrowser && !(location.isTrash && trashPermissionDenied))
        if let e = lastError, !e.isEmpty { emptyLabel.isHidden = false }
        updateStatusBar()
    }

    private func sortItems(_ list: [FileItem]) -> [FileItem] {
        let key = Prefs.sortKey
        let asc = Prefs.sortAscending
        let inTrash = location.isTrash
        return list.sorted { a, b in
            if a.isFolder != b.isFolder { return asc ? a.isFolder : !a.isFolder }
            var r: ComparisonResult
            switch key {
            case .name: r = a.name.localizedStandardCompare(b.name)
            case .date: r = (a.modified ?? .distantPast).compare(b.modified ?? .distantPast)
            case .type: r = a.typeName.localizedStandardCompare(b.typeName)
            case .size: r = (a.size ?? -1) == (b.size ?? -1) ? .orderedSame : ((a.size ?? -1) < (b.size ?? -1) ? .orderedAscending : .orderedDescending)
            case .folder:
                if inTrash {
                    r = (originalLocation(for: a) ?? "").localizedStandardCompare(originalLocation(for: b) ?? "")
                } else {
                    r = a.url.deletingLastPathComponent().path.localizedStandardCompare(b.url.deletingLastPathComponent().path)
                }
            }
            if r == .orderedSame { r = a.name.localizedStandardCompare(b.name) }
            return asc ? r == .orderedAscending : r == .orderedDescending
        }
    }

    // MARK: - Git overlays

    private func detectChildRepos() {
        childRepos = [:]
        guard repoRoot == nil else { return }
        for it in allItems where it.isFolder && Git.isRepoRoot(it.url) { childRepos[it.url.path] = it.url }
    }

    private func requestGit(force: Bool) {
        if let r = repoRoot { GitStatusCenter.shared.request(r, force: force) }
        for (_, r) in childRepos { GitStatusCenter.shared.request(r, force: force) }
        if case .search = location {
            var roots = Set<URL>()
            for it in allItems.prefix(2000) { if let r = Git.repoRoot(for: it.url) { roots.insert(r) } }
            roots.forEach { GitStatusCenter.shared.request($0, force: force) }
        }
    }

    private func applyGitStatus() {
        if let r = repoRoot {
            let st = GitStatusCenter.shared.cached(r)
            for it in allItems { it.gitStatus = st?.status(for: it.url, isDir: it.isFolder) }
        } else if !childRepos.isEmpty {
            for it in allItems {
                if let r = childRepos[it.url.path] { it.gitStatus = GitStatusCenter.shared.cached(r)?.overall } else { it.gitStatus = nil }
            }
        } else if case .search = location {
            for it in allItems {
                if let r = Git.repoRoot(for: it.url), let st = GitStatusCenter.shared.cached(r) { it.gitStatus = st.status(for: it.url, isDir: it.isFolder) }
            }
        } else {
            for it in allItems { it.gitStatus = nil }
        }
    }

    private func gitStatusUpdated(_ rootPath: String?) {
        guard let rootPath else { return }
        let relevant = repoRoot?.path == rootPath || childRepos.values.contains { $0.path == rootPath } || isSearch
        guard relevant else { return }
        applyGitStatus()
        browser?.refreshDecorations()
        updateRightPane()
    }

    // MARK: - Search

    var isSearch: Bool { if case .search = location { return true }; return false }

    @objc private func searchFieldAction() { runSearchNow() }

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSSearchField === searchField else { return }
        searchDebounce?.invalidate()
        searchDebounce = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in self?.runSearchNow() }
    }

    private func runSearchNow() {
        searchDebounce?.invalidate()
        let q = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            if case .search(let root, _) = location { navigate(to: .folder(root), record: false) }
            return
        }
        let root: URL
        switch location {
        case .search(let r, _): root = r
        case .folder(let u): root = u
        default: root = FileManager.default.homeDirectoryForCurrentUser
        }
        if case .search = location { navigate(to: .search(root, q), record: false) } else { navigate(to: .search(root, q)) }
    }

    private func startSearch(root: URL, query: String) {
        searchOp?.cancel()
        let op = SearchOperation()
        searchOp = op
        let gen = loadGeneration
        statusRight.stringValue = "Searching..."
        op.start(root: root, query: query, showHidden: Prefs.showHidden, batch: { [weak self] b in
            guard let self, gen == self.loadGeneration else { return }
            self.allItems += b
            self.applyGitStatus()
            self.applySortAndDisplay()
        }, done: { [weak self] _ in
            guard let self, gen == self.loadGeneration else { return }
            self.searchOp = nil
            self.applySortAndDisplay()
            self.requestGit(force: false)
            self.updateStatusBar()
        })
        showContent()
        applySortAndDisplay()
    }

    // MARK: - Chrome updates

    func updateChrome() {
        backBtn.isEnabled = !backStack.isEmpty
        fwdBtn.isEnabled = !forwardStack.isEmpty
        upBtn.isEnabled = parentLocation() != nil
        updateCommandBar()
        updateStatusBar()
        updateRightPane()
        statusDetailsBtn.isToggled = Prefs.viewMode == .details
        statusIconsBtn.isToggled = Prefs.viewMode == .large
    }

    func updateCommandBar() {
        let sel = selectedItems
        let inTrash = location.isTrash
        let inBrowser = location.usesBrowser && !(inTrash && trashPermissionDenied)
        let deletable = !deletableURLs(from: sel.map(\.url)).isEmpty

        cmd["emptyTrash"]?.isHidden = !inTrash
        cmd["restore"]?.isHidden = !inTrash
        cmdTrashSep?.isHidden = !inTrash

        cmd["new"]?.isHidden = inTrash
        cmdNewSep?.isHidden = inTrash
        cmd["paste"]?.isHidden = inTrash
        cmd["rename"]?.isHidden = inTrash
        cmd["share"]?.isHidden = inTrash

        if inTrash {
            cmd["emptyTrash"]?.isEnabled = TrashService.shared.canEmpty
            let restoreTitle = sel.isEmpty ? "Restore all" : (sel.count == 1 ? "Restore" : "Restore (\(sel.count))")
            cmd["restore"]?.title = restoreTitle
            cmd["restore"]?.isEnabled = !allItems.isEmpty && !trashPermissionDenied
            cmd["delete"]?.toolTip = "Delete permanently (Delete)"
        } else {
            cmd["delete"]?.toolTip = "Delete (Delete)"
        }

        cmd["new"]?.isEnabled = currentFolder != nil
        cmd["cut"]?.isEnabled = !sel.isEmpty && inBrowser
        cmd["copy"]?.isEnabled = !sel.isEmpty
        cmd["paste"]?.isEnabled = currentFolder != nil && FileOps.shared.canPaste
        cmd["rename"]?.isEnabled = sel.count == 1 && !inTrash && location.folderURL != nil
        cmd["share"]?.isEnabled = !sel.isEmpty && !inTrash
        cmd["delete"]?.isEnabled = inBrowser && deletable
        cmd["sort"]?.isEnabled = inBrowser
        cmd["filter"]?.isEnabled = inBrowser
        cmd["filter"]?.isToggled = filterExt != nil
    }

    func updateStatusBar() {
        guard location.usesBrowser else {
            switch location {
            case .thisPC: statusLeft.stringValue = Fmt.items(thisPC.itemCount)
            case .home: statusLeft.stringValue = Fmt.items(home.itemCount)
            default: statusLeft.stringValue = ""
            }
            statusRight.stringValue = ""
            return
        }
        if location.isTrash && trashPermissionDenied {
            statusLeft.stringValue = "Full Disk Access required"
            statusRight.stringValue = ""
            return
        }
        statusLeft.stringValue = Fmt.items(items.count)
        let sel = selectedItems
        var s = ""
        if !sel.isEmpty {
            s = sel.count == 1 ? "1 item selected" : "\(sel.count) items selected"
            if sel.allSatisfy({ !$0.isFolder }) {
                let total = sel.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
                s += "  \(Fmt.human(total))"
            }
        }
        if searchOp != nil { s = s.isEmpty ? "Searching..." : s + "    Searching..." }
        if let r = repoRoot, Prefs.showOverlays { s += (s.isEmpty ? "" : "    ") + "Git branch: \(Git.currentBranch(r) ?? "detached HEAD")" }
        statusRight.stringValue = s
    }

    private func updateRightPane() {
        guard Prefs.rightPane != .none else { return }
        let sel = selectedItems
        if !sel.isEmpty {
            rightPane.show(items: sel)
        } else if let u = location.folderURL, !isSearch {
            rightPane.showFolder(FileItem(url: u), count: items.count)
        } else {
            rightPane.show(items: [])
        }
    }

    private func prefsChanged() {
        applyPanes()
        nav.outline.reloadData()
        if location.usesBrowser {
            let sel = Set(selectedItems.map(\.url))
            showContent()
            if case .folder = location { reload(selecting: Array(sel)) }
            else if case .trash = location { reloadTrash(selecting: Array(sel)) }
            else { applySortAndDisplay() }
            browser?.select(sel, scroll: false)
        } else {
            if case .home = location { home.reload() } else { thisPC.reload() }
        }
        updateChrome()
    }

    // MARK: - Helpers

    var currentFolder: URL? { if case .folder(let u) = location { return u }; return nil }
    var isTrash: Bool { location.isTrash }
    func originalLocation(for item: FileItem) -> String? { TrashService.shared.originalParentPath(for: item.url) }
    var selectedItems: [FileItem] {
        switch location {
        case .home: return home.selectedItems
        case .thisPC: return thisPC.selectedItems
        default: return browser?.selectedItems ?? []
        }
    }
    var showExtensions: Bool { Prefs.showExtensions }
    func isCut(_ item: FileItem) -> Bool { FileOps.shared.isCut(item.url) }

    private func parentLocation() -> Location? {
        switch location {
        case .home, .thisPC, .trash: return nil
        case .search(let u, _): return .folder(u)
        case .folder(let u):
            if u.path == "/" { return .thisPC }
            if NavPane.volumes().contains(where: { $0.path == u.path }) { return .thisPC }
            return .folder(u.deletingLastPathComponent())
        }
    }

    // MARK: - BrowserDelegate

    func browserOpen(_ items: [FileItem], newTab: Bool) { open(items, newTab: newTab) }

    func open(_ items: [FileItem], newTab: Bool = false, newWindow: Bool = false) {
        if location.isTrash {
            if !items.isEmpty { PropertiesWindow.show(items.map(\.url)) }
            return
        }
        if items.count == 1, items[0].isFolder {
            let u = items[0].isSymlink ? items[0].url.resolvingSymlinksInPath() : items[0].url
            if newWindow { (NSApp.delegate as? AppDelegate)?.newWindow(.folder(u)) }
            else if newTab { host?.addTab(.folder(u), activate: false, after: host?.tabs.firstIndex { $0 === self }) }
            else { navigate(to: .folder(u)) }
            return
        }
        for it in items {
            if it.isFolder {
                host?.addTab(.folder(it.url), activate: false)
            } else {
                Prefs.addRecent(it.url)
                if !NSWorkspace.shared.open(it.url) { NSSound.beep() }
            }
        }
    }

    func browserSelectionChanged() {
        updateCommandBar()
        updateStatusBar()
        rightPaneDebounce?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.updateRightPane() }
        rightPaneDebounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }
    private var rightPaneDebounce: DispatchWorkItem?

    func browserMenu(for items: [FileItem]) -> NSMenu {
        items.isEmpty ? backgroundMenu() : itemMenu(items)
    }

    func browserRename(_ item: FileItem, to name: String) {
        var n = name
        if !Prefs.showExtensions, !item.isFolder, !item.ext.isEmpty { n += "." + item.ext }
        if let repo = Git.repoRoot(for: item.url), let st = GitStatusCenter.shared.cached(repo),
           [.normal, .modified].contains(st.status(for: item.url, isDir: item.isFolder)) {
            // TortoiseGit renames versioned files with git mv so history is kept.
            let dst = item.url.deletingLastPathComponent().appendingPathComponent(n)
            let r = Git.run(["mv", "--", Git.rel(item.url, root: repo), Git.rel(dst, root: repo)], in: repo)
            if r.ok {
                FileOps.shared.record("Undo Rename", undo: { _ = Git.run(["mv", "--", Git.rel(dst, root: repo), Git.rel(item.url, root: repo)], in: repo) })
                GitStatusCenter.notifyChanged(repo)
                reload(selecting: [dst], scroll: true)
                return
            }
        }
        if let u = FileOps.shared.rename(item.url, to: n, window: view.window) { reload(selecting: [u], scroll: true) } else { reload() }
    }

    private func dropOperation(urls: [URL], dest: URL, info: NSDraggingInfo) -> NSDragOperation {
        guard !urls.isEmpty else { return [] }
        if urls.contains(where: { $0.standardizedFileURL == dest.standardizedFileURL || $0.isAncestor(of: dest) }) { return [] }
        let mask = info.draggingSourceOperationMask
        let flags = NSEvent.modifierFlags
        if flags.contains(.option) || flags.contains(.control) { return mask.contains(.copy) ? .copy : [] }
        if flags.contains(.shift) || flags.contains(.command) { return mask.contains(.move) ? .move : [] }
        if urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == dest.standardizedFileURL }) { return [] }
        let sameVolume = urls.first?.volumeID != nil && urls.first?.volumeID == dest.volumeID
        if sameVolume && mask.contains(.move) { return .move }
        return mask.contains(.copy) ? .copy : (mask.contains(.move) ? .move : [])
    }

    private func performDrop(urls: [URL], dest: URL, info: NSDraggingInfo) -> Bool {
        let op = dropOperation(urls: urls, dest: dest, info: info)
        guard !op.isEmpty else { return false }
        let done: ([URL]) -> Void = { [weak self] res in
            if dest == self?.currentFolder { self?.reload(selecting: res, scroll: true) } else { self?.reload() }
        }
        if op == .move { FileOps.shared.move(urls, to: dest, window: view.window, completion: done) }
        else { FileOps.shared.copy(urls, to: dest, window: view.window, completion: done) }
        return true
    }

    func browserValidateDrop(urls: [URL], onto item: FileItem?, info: NSDraggingInfo) -> NSDragOperation {
        if location.isTrash { return navPaneValidateTrashDrop(urls: urls) }
        guard let dest = item?.url ?? currentFolder else { return [] }
        return dropOperation(urls: urls, dest: dest, info: info)
    }
    func browserDrop(urls: [URL], onto item: FileItem?, info: NSDraggingInfo) -> Bool {
        if location.isTrash { return navPaneTrashDrop(urls: urls) }
        guard let dest = item?.url ?? currentFolder else { return false }
        return performDrop(urls: urls, dest: dest, info: info)
    }

    func browserSortChanged(_ key: SortKey, ascending: Bool) {
        if Prefs.sortKey != key { Prefs.sortKey = key }
        if Prefs.sortAscending != ascending { Prefs.sortAscending = ascending }
    }

    // MARK: - NavPaneDelegate

    func navPaneNavigate(_ loc: Location, newTab: Bool) {
        if newTab { host?.addTab(loc, activate: false) } else if loc != location { navigate(to: loc) }
    }
    func navPaneMenu(for node: NavNode) -> NSMenu? {
        if node.kind == .trash { return trashNavMenu() }
        guard let u = node.url else {
            let m = NSMenu.make()
            if let loc = node.location {
                m.add("Open in new tab", "plus.square.on.square") { [weak self] in self?.host?.addTab(loc, activate: false) }
                m.add("Open in new window", "macwindow.badge.plus") { (NSApp.delegate as? AppDelegate)?.newWindow(loc) }
            }
            return m
        }
        return itemMenu([FileItem(url: u)], fromNav: true, allowNavDelete: node.kind == .folder)
    }
    func navPaneDrop(urls: [URL], into dir: URL, info: NSDraggingInfo) -> Bool { performDrop(urls: urls, dest: dir, info: info) }
    func navPaneValidateDrop(urls: [URL], into dir: URL, info: NSDraggingInfo) -> NSDragOperation { dropOperation(urls: urls, dest: dir, info: info) }
    func navPaneEject(_ url: URL) { ejectVolume(url) }
    func navPaneValidateTrashDrop(urls: [URL]) -> NSDragOperation {
        guard !urls.isEmpty else { return [] }
        let valid = urls.contains { !VolumeOps.shared.isProtected($0) && !TrashService.shared.isInsideTrash($0) }
        return valid ? .move : []
    }
    func navPaneTrashDrop(urls: [URL]) -> Bool {
        let targets = urls.filter { !VolumeOps.shared.isProtected($0) && !TrashService.shared.isInsideTrash($0) }
        guard !targets.isEmpty else { return false }
        trashURLs(targets)
        return true
    }

    // MARK: - AddressBarDelegate

    func addressNavigate(_ loc: Location) { if loc != location { navigate(to: loc) } }

    func addressEditText() -> String {
        switch location {
        case .home: return "Home"
        case .thisPC: return "This PC"
        case .trash: return "Recycle Bin"
        case .folder(let u), .search(let u, _): return u.path
        }
    }

    func addressSubmit(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let lower = text.lowercased()
        let cwd = currentFolder ?? FileManager.default.homeDirectoryForCurrentUser
        switch lower {
        case "home": navigate(to: .home); return
        case "this pc", "computer", "my computer": navigate(to: .thisPC); return
        case "recycle bin", "trash", "~/.trash": navigate(to: .trash); return
        case "cmd", "cmd.exe", "powershell", "pwsh", "terminal", "wt", "bash", "zsh":
            openTerminal(at: cwd); return
        case "code", "code .":
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") {
                NSWorkspace.shared.open([cwd], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
            return
        case "explorer", "explorer .": (NSApp.delegate as? AppDelegate)?.newWindow(location); return
        default: break
        }
        if lower.hasPrefix("http://") || lower.hasPrefix("https://"), let u = URL(string: text) { NSWorkspace.shared.open(u); return }
        var path = (text as NSString).expandingTildeInPath
        if path.hasPrefix("file://"), let u = URL(string: path) { path = u.path }
        if !path.hasPrefix("/") { path = cwd.appendingPathComponent(path).path }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
            if isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path) { navigate(to: .folder(url)) }
            else { Prefs.addRecent(url); NSWorkspace.shared.open(url) }
        } else {
            let a = NSAlert()
            a.messageText = "Explorer"
            a.informativeText = "Explorer can't find '\(text)'. Check the spelling and try again."
            a.alertStyle = .warning
            a.runModal()
        }
    }

    // MARK: - Keyboard

    func handleKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .option, .shift, .control])
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (e.keyCode, mods) {
        case (123, [.option]), (33, [.command]): goBack(nil); return true          // Alt+Left / Cmd+[
        case (124, [.option]), (30, [.command]): goForward(nil); return true       // Alt+Right / Cmd+]
        case (126, [.option]), (126, [.command]): goUp(nil); return true           // Alt+Up / Cmd+Up
        case (51, []): if location.folderURL != nil || !backStack.isEmpty { goBack(nil); return true }   // Backspace
        case (117, []), (51, [.command]): delete(nil); return true                 // Delete / Cmd+Backspace
        case (117, [.shift]), (51, [.command, .option]): deletePermanently(nil); return true
        case (36, []), (76, []), (125, [.command]):                                 // Enter
            let sel = selectedItems
            if !sel.isEmpty { open(sel); return true }
        case (36, [.option]), (76, [.option]): showProperties(nil); return true      // Alt+Enter
        case (120, _): renameSelected(nil); return true                             // F2
        case (99, _): focusSearch(nil); return true                                 // F3
        case (118, _): focusAddress(nil); return true                               // F4
        case (96, _): refresh(nil); return true                                     // F5
        case (_, [.option]) where chars == "d": focusAddress(nil); return true      // Alt+D
        case (_, [.option]) where chars == "p": togglePreviewPane(nil); return true // Alt+P
        case (_, [.option, .shift]) where chars == "p": toggleDetailsPane(nil); return true
        case (53, []):
            if !FileOps.shared.cutURLs.isEmpty { FileOps.shared.setClipboard([], cut: false); return true }
        default: break
        }
        if mods == [.command, .shift] || mods == [.control, .shift] {
            // Ctrl+Shift+1..8 (by key position, so it works on any layout)
            let map: [UInt16: ViewMode] = [18: .extraLarge, 19: .large, 20: .medium, 21: .small, 23: .list, 22: .details, 26: .tiles, 28: .tiles]
            if let m = map[e.keyCode] { setViewMode(m); return true }
        }
        if mods == [.command] && (chars == "e") { focusSearch(nil); return true }
        return false
    }

    /// Keys that should work even while a text field has focus.
    func handleKeyWhileEditing(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 96: refresh(nil); return true
        default: return false
        }
    }

    // MARK: - Actions (also reachable from the main menu)

    @objc func goBack(_ sender: Any?) {
        guard let prev = backStack.popLast() else { return }
        forwardStack.append(location)
        let from = location.folderURL
        navigate(to: prev, record: false, select: from)
    }
    @objc func goForward(_ sender: Any?) {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(location)
        navigate(to: next, record: false)
    }
    @objc func goUp(_ sender: Any?) {
        guard let p = parentLocation() else { return }
        navigate(to: p, select: currentFolder)
    }
    @objc func goHome(_ sender: Any?) { navigate(to: .home) }
    @objc func goThisPC(_ sender: Any?) { navigate(to: .thisPC) }
    @objc func goTrash(_ sender: Any?) { navigate(to: .trash) }
    @objc func goFolder(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? String { navigate(to: .folder(URL(fileURLWithPath: p))) }
    }
    @objc func refresh(_ sender: Any?) {
        nav.reloadTree()
        if let r = repoRoot { GitStatusCenter.shared.request(r, force: true) }
        if case .search(let r, let q) = location { navigate(to: .search(r, q), record: false); return }
        reload()
        requestGit(force: true)
    }
    @objc func focusAddress(_ sender: Any?) { address.beginEditing() }
    @objc func focusSearch(_ sender: Any?) { view.window?.makeFirstResponder(searchField) }

    @objc func cut(_ sender: Any?) {
        let sel = selectedItems
        guard !sel.isEmpty else { return }
        FileOps.shared.setClipboard(sel.map(\.url), cut: true)
    }
    @objc func copy(_ sender: Any?) {
        let sel = selectedItems
        guard !sel.isEmpty else { return }
        FileOps.shared.setClipboard(sel.map(\.url), cut: false)
    }
    @objc func paste(_ sender: Any?) { pasteInto(currentFolder) }

    func pasteInto(_ dir: URL?) {
        guard let dir else { return }
        FileOps.shared.paste(into: dir, window: view.window) { [weak self] res in
            if dir == self?.currentFolder { self?.reload(selecting: res, scroll: true) } else { self?.reload() }
        }
    }
    @objc func copyAsPath(_ sender: Any?) {
        let sel = selectedItems
        let paths = sel.isEmpty ? [currentFolder?.path].compactMap { $0 } : sel.map(\.path)
        guard !paths.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(paths.map { "\"\($0)\"" }.joined(separator: "\n"), forType: .string)
    }
    @objc override func selectAll(_ sender: Any?) { browser?.selectAll(); browserSelectionChanged() }
    @objc func selectNone(_ sender: Any?) { browser?.select([], scroll: false); browserSelectionChanged() }
    @objc func invertSelection(_ sender: Any?) { browser?.invertSelection(); browserSelectionChanged() }

    private func deletableURLs(from urls: [URL]) -> [URL] {
        urls.filter { !VolumeOps.shared.isProtected($0) }
    }

    func trashURLs(_ urls: [URL]) {
        let targets = deletableURLs(from: urls)
        guard !targets.isEmpty else { NSSound.beep(); return }
        FileOps.shared.trash(targets, window: view.window) { [weak self] in
            self?.handlePostDeletion()
        }
    }

    func deleteURLsPermanently(_ urls: [URL]) {
        let targets = deletableURLs(from: urls)
        guard !targets.isEmpty else { NSSound.beep(); return }
        FileOps.shared.deletePermanently(targets, window: view.window) { [weak self] in
            self?.handlePostDeletion()
        }
    }

    private func handlePostDeletion() {
        nav.reloadTree()
        if let cur = currentFolder, !cur.isDirectoryOnDisk {
            let parent = cur.deletingLastPathComponent()
            if parent.isDirectoryOnDisk && parent.path != cur.path {
                navigate(to: .folder(parent), record: false)
            } else {
                navigate(to: .thisPC, record: false)
            }
            return
        }
        reload()
    }

    @objc func delete(_ sender: Any?) {
        let sel = selectedItems
        guard !sel.isEmpty, location.usesBrowser else { return }
        if location.isTrash {
            deleteURLsPermanently(sel.map(\.url))
        } else {
            trashURLs(sel.map(\.url))
        }
    }
    @objc func deletePermanently(_ sender: Any?) {
        let sel = selectedItems
        guard !sel.isEmpty, location.usesBrowser else { return }
        deleteURLsPermanently(sel.map(\.url))
    }

    @objc func emptyRecycleBin(_ sender: Any?) {
        TrashService.shared.emptyTrash(window: view.window) { [weak self] in
            if self?.location.isTrash == true { self?.reloadTrash() }
        }
    }

    @objc func restoreSelectedOrAll(_ sender: Any?) {
        guard location.isTrash else { return }
        let sel = selectedItems
        if !sel.isEmpty {
            TrashService.shared.restore(sel.map(\.url), window: view.window) { [weak self] in self?.reloadTrash() }
            return
        }
        guard !allItems.isEmpty else { return }
        let a = NSAlert()
        a.messageText = "Restore all items"
        a.informativeText = "Are you sure you want to restore all \(Fmt.items(allItems.count)) from the Recycle Bin?"
        a.addButton(withTitle: "Restore All")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        TrashService.shared.restore(allItems.map(\.url), window: view.window) { [weak self] in self?.reloadTrash() }
    }

    func restoreURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        TrashService.shared.restore(urls, window: view.window) { [weak self] in
            if self?.location.isTrash == true { self?.reloadTrash() }
        }
    }

    func ejectVolume(_ url: URL) {
        VolumeOps.shared.eject(url, window: view.window)
    }

    private var ejectTargetVolume: URL? {
        if location == .thisPC, let first = selectedItems.first,
           VolumeOps.shared.isMountedVolume(first.url), VolumeOps.shared.isEjectable(first.url) {
            return first.url
        }
        if let cur = location.folderURL, let vol = VolumeOps.shared.ejectableVolumeContaining(cur) {
            return vol
        }
        return nil
    }

    @objc func ejectSelected(_ sender: Any?) {
        guard let vol = ejectTargetVolume else { return }
        ejectVolume(vol)
    }
    @objc func renameSelected(_ sender: Any?) {
        guard let it = selectedItems.first, location.folderURL != nil else { return }
        browser?.beginRename(it)
    }
    @objc func undoFileOp(_ sender: Any?) { FileOps.shared.undo(); reload() }
    @objc func redoFileOp(_ sender: Any?) { FileOps.shared.redo(); reload() }

    @objc func newFolder(_ sender: Any?) {
        guard let dir = currentFolder, let u = FileOps.shared.newFolder(in: dir) else { return }
        createdAndRename(u)
    }
    func newFile(base: String, ext: String, contents: Data) {
        guard let dir = currentFolder, let u = FileOps.shared.newFile(in: dir, base: base, ext: ext, contents: contents) else { return }
        createdAndRename(u)
    }
    private func createdAndRename(_ u: URL) {
        let it = FileItem(url: u)
        allItems.append(it)
        applyGitStatus()
        applySortAndDisplay()
        browser?.select([it.url], scroll: true)
        DispatchQueue.main.async { if let x = self.items.first(where: { $0.url == it.url }) { self.browser?.beginRename(x) } }
    }

    @objc func showProperties(_ sender: Any?) {
        let sel = selectedItems
        if !sel.isEmpty { PropertiesWindow.show(sel.map(\.url)) }
        else if let u = location.folderURL { PropertiesWindow.show([u]) }
        else if location.isTrash { PropertiesWindow.show([TrashService.shared.homeTrashURL]) }
    }

    @objc func openTerminalHere(_ sender: Any?) {
        let sel = selectedItems
        if sel.count == 1, sel[0].isFolder { openTerminal(at: sel[0].url) }
        else if let u = currentFolder { openTerminal(at: u) }
    }

    func shareSelected() {
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty, let anchor = cmd["share"] else { return }
        NSSharingServicePicker(items: urls).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func setViewMode(_ m: ViewMode) { Prefs.viewMode = m }
    @objc func setViewModeFromMenu(_ sender: NSMenuItem) { if let m = ViewMode(rawValue: sender.tag) { setViewMode(m) } }
    @objc func toggleHidden(_ sender: Any?) { Prefs.showHidden.toggle() }
    @objc func toggleExtensions(_ sender: Any?) { Prefs.showExtensions.toggle() }
    @objc func toggleNavPane(_ sender: Any?) { Prefs.showNavPane.toggle() }
    @objc func togglePreviewPane(_ sender: Any?) { Prefs.rightPane = Prefs.rightPane == .preview ? .none : .preview }
    @objc func toggleDetailsPane(_ sender: Any?) { Prefs.rightPane = Prefs.rightPane == .details ? .none : .details }
    @objc func toggleCompact(_ sender: Any?) { Prefs.compact.toggle() }
    @objc func toggleOverlays(_ sender: Any?) { Prefs.showOverlays.toggle() }
    @objc func toggleMacWindowButtons(_ sender: Any?) { Prefs.macWindowButtons.toggle() }
    @objc func pinCurrent(_ sender: Any?) {
        let sel = selectedItems.filter(\.isFolder)
        if sel.isEmpty, let u = currentFolder { Prefs.togglePin(u) } else { sel.forEach { Prefs.togglePin($0.url) } }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let sel = selectedItems
        switch item.action {
        case #selector(goBack(_:)): return !backStack.isEmpty
        case #selector(goForward(_:)): return !forwardStack.isEmpty
        case #selector(goUp(_:)): return parentLocation() != nil
        case #selector(cut(_:)), #selector(copy(_:)): return !sel.isEmpty
        case #selector(delete(_:)), #selector(deletePermanently(_:)):
            return location.usesBrowser && !deletableURLs(from: sel.map(\.url)).isEmpty
        case #selector(emptyRecycleBin(_:)): return TrashService.shared.canEmpty
        case #selector(ejectSelected(_:)):
            if let vol = ejectTargetVolume {
                item.title = "Eject \"\(FileItem.displayName(for: vol))\""
                return !VolumeOps.shared.isEjecting(vol)
            }
            item.title = "Eject"
            return false
        case #selector(paste(_:)): return currentFolder != nil && FileOps.shared.canPaste
        case #selector(renameSelected(_:)): return sel.count == 1 && !location.isTrash && location.folderURL != nil
        case #selector(newFolder(_:)): return currentFolder != nil
        case #selector(undoFileOp(_:)):
            item.title = FileOps.shared.undoName ?? "Undo"
            return FileOps.shared.undoName != nil
        case #selector(redoFileOp(_:)): return FileOps.shared.redoName != nil
        case #selector(setViewModeFromMenu(_:)): item.state = item.tag == Prefs.viewMode.rawValue ? .on : .off; return true
        case #selector(toggleHidden(_:)): item.state = Prefs.showHidden ? .on : .off; return true
        case #selector(toggleExtensions(_:)): item.state = Prefs.showExtensions ? .on : .off; return true
        case #selector(toggleNavPane(_:)): item.state = Prefs.showNavPane ? .on : .off; return true
        case #selector(togglePreviewPane(_:)): item.state = Prefs.rightPane == .preview ? .on : .off; return true
        case #selector(toggleDetailsPane(_:)): item.state = Prefs.rightPane == .details ? .on : .off; return true
        case #selector(toggleCompact(_:)): item.state = Prefs.compact ? .on : .off; return true
        case #selector(toggleOverlays(_:)): item.state = Prefs.showOverlays ? .on : .off; return true
        case #selector(toggleMacWindowButtons(_:)): item.state = Prefs.macWindowButtons ? .on : .off; return true
        default: return true
        }
    }
}

extension NSSearchField {
    var currentEditorIsActive: Bool { currentEditor() != nil }
}
