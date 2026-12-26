import AppKit

final class NavNode {
    enum Kind { case home, thisPC, trash, folder, separator, pinned, volume }
    let kind: Kind
    let title: String
    let url: URL?
    let isEjectable: Bool
    var children: [NavNode]?
    weak var parent: NavNode?

    init(_ kind: Kind, _ title: String, url: URL? = nil, isEjectable: Bool = false, children: [NavNode]? = nil) {
        self.kind = kind
        self.title = title
        self.url = url?.standardizedFileURL
        self.isEjectable = isEjectable
        self.children = children
        children?.forEach { $0.parent = self }
    }

    var location: Location? {
        switch kind {
        case .home: return .home
        case .thisPC: return .thisPC
        case .trash: return .trash
        case .separator: return nil
        default: return url.map { .folder($0) }
        }
    }

    var icon: NSImage {
        switch kind {
        case .home: return Theme.symbol("house.fill", size: 13, color: NSColor(hex: 0x3B82C4)) ?? Icons.folder(16)
        case .thisPC: return Theme.symbol("desktopcomputer", size: 13, color: NSColor(hex: 0x2A7FC9)) ?? Icons.folder(16)
        case .trash:
            let sym = TrashService.shared.hasItems == true ? "trash.fill" : "trash"
            return Theme.symbol(sym, size: 13, color: NSColor(hex: 0x5B7DA8)) ?? Icons.folder(16)
        case .volume: return url.map { Icons.special(for: $0) } ?? Icons.folder(16)
        case .pinned, .folder: return url.map { Icons.special(for: $0) } ?? Icons.folder(16)
        case .separator: return NSImage()
        }
    }

    var expandable: Bool { kind == .thisPC || kind == .folder || kind == .volume || kind == .pinned }

    func loadChildren(showHidden: Bool) {
        guard children == nil, let url else { return }
        let items = (try? FileItem.list(url, showHidden: showHidden)) ?? []
        children = items.filter(\.isFolder)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { let n = NavNode(.folder, $0.name, url: $0.url); n.parent = self; return n }
    }
}

protocol NavPaneDelegate: AnyObject {
    func navPaneNavigate(_ loc: Location, newTab: Bool)
    func navPaneMenu(for node: NavNode) -> NSMenu?
    func navPaneDrop(urls: [URL], into dir: URL, info: NSDraggingInfo) -> Bool
    func navPaneValidateDrop(urls: [URL], into dir: URL, info: NSDraggingInfo) -> NSDragOperation
    func navPaneEject(_ url: URL)
    func navPaneValidateTrashDrop(urls: [URL]) -> NSDragOperation
    func navPaneTrashDrop(urls: [URL]) -> Bool
}

final class NavOutlineView: NSOutlineView {
    weak var pane: NavPane?
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let node = item(atRow: row) as? NavNode else { return nil }
        return pane?.delegate?.navPaneMenu(for: node)
    }
    override func otherMouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if event.buttonNumber == 2, row >= 0, let node = item(atRow: row) as? NavNode, let loc = node.location {
            pane?.delegate?.navPaneNavigate(loc, newTab: true)
        } else { super.otherMouseDown(with: event) }
    }
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        var r = super.frameOfOutlineCell(atRow: row)
        r.origin.x += 2
        return r
    }
}

final class NavPane: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    weak var delegate: NavPaneDelegate?
    let scroll = NSScrollView()
    let outline = NavOutlineView()
    private var roots: [NavNode] = []
    private var thisPC: NavNode!
    private var trashNode: NavNode?
    private var programmatic = false
    var view: NSView { scroll }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    override init() {
        super.init()
        outline.pane = self
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        col.resizingMask = .autoresizingMask
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .fullWidth
        outline.rowHeight = 26
        outline.indentationPerLevel = 14
        outline.backgroundColor = Theme.content
        outline.focusRingType = .none
        outline.selectionHighlightStyle = .regular
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.dataSource = self
        outline.delegate = self
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.registerForDraggedTypes([.fileURL])
        outline.target = self
        outline.action = #selector(clicked)
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.content
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        rebuild()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(rebuild), name: .pinsChanged, object: nil)
        nc.addObserver(self, selector: #selector(refreshTrashNode), name: .trashStateUpdated, object: nil)
        nc.addObserver(self, selector: #selector(refreshTrashNode), name: .trashChanged, object: nil)
        nc.addObserver(self, selector: #selector(refreshVolumeRows), name: .volumeWillEject, object: nil)
        nc.addObserver(self, selector: #selector(refreshVolumeRows), name: .volumeEjectFailed, object: nil)
        nc.addObserver(self, selector: #selector(rebuild), name: .volumeDidEject, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(rebuild), name: NSWorkspace.didMountNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(rebuild), name: NSWorkspace.didUnmountNotification, object: nil)
    }

    static func volumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsBrowsableKey]
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return vols.filter { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return v?.volumeIsBrowsable ?? true
        }
    }

    static var userFolders: [URL] {
        let h = FileManager.default.homeDirectoryForCurrentUser
        return [h] + ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Movies"].map { h.appendingPathComponent($0) }
    }

    @objc func rebuild() {
        let expanded = expandedURLs()
        var r: [NavNode] = [NavNode(.home, "Home"), NavNode(.separator, "")]
        for p in Prefs.pinned {
            let u = URL(fileURLWithPath: p)
            r.append(NavNode(.pinned, FileItem.displayName(for: u), url: u))
        }
        r.append(NavNode(.separator, ""))
        var pcChildren = NavPane.userFolders.map { u -> NavNode in
            NavNode(.folder, u == FileManager.default.homeDirectoryForCurrentUser ? NSUserName() : u.lastPathComponent, url: u)
        }
        for v in NavPane.volumes() {
            pcChildren.append(NavNode(
                .volume,
                FileItem.displayName(for: v) + (v.path == "/" ? " (/)" : ""),
                url: v,
                isEjectable: VolumeOps.shared.isEjectable(v)
            ))
        }
        thisPC = NavNode(.thisPC, "This PC", children: pcChildren)
        r.append(thisPC)
        r.append(NavNode(.separator, ""))
        let tn = NavNode(.trash, "Recycle Bin")
        trashNode = tn
        r.append(tn)
        roots = r
        outline.reloadData()
        outline.expandItem(thisPC)
        restoreExpanded(expanded, in: roots)
    }

    @objc private func refreshTrashNode() {
        guard let tn = trashNode else { return }
        let row = outline.row(forItem: tn)
        if row >= 0 {
            outline.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        }
    }

    @objc private func refreshVolumeRows() {
        guard let children = thisPC?.children else { return }
        var rows = IndexSet()
        for n in children where n.kind == .volume {
            let r = outline.row(forItem: n)
            if r >= 0 { rows.insert(r) }
        }
        if !rows.isEmpty {
            outline.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
        }
    }

    private func expandedURLs() -> Set<String> {
        var s = Set<String>()
        for row in 0..<outline.numberOfRows {
            if let n = outline.item(atRow: row) as? NavNode, outline.isItemExpanded(n), let u = n.url { s.insert("\(n.kind)|\(u.path)") }
        }
        return s
    }
    private func restoreExpanded(_ s: Set<String>, in nodes: [NavNode]) {
        for n in nodes {
            if let u = n.url, s.contains("\(n.kind)|\(u.path)") {
                outline.expandItem(n)
                restoreExpanded(s, in: n.children ?? [])
            }
        }
    }

    func reloadTree() {
        rebuild()
    }

    /// Highlights the node matching the current location, if visible.
    func highlight(_ loc: Location) {
        programmatic = true
        defer { programmatic = false }
        for row in 0..<outline.numberOfRows {
            if let n = outline.item(atRow: row) as? NavNode, let l = n.location, l == loc, n.kind != .folder || n.parent?.kind != .thisPC || true {
                outline.selectRowIndexes([row], byExtendingSelection: false)
                return
            }
        }
        outline.deselectAll(nil)
    }

    @objc private func clicked() {
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? NavNode, let loc = n.location else { return }
        let newTab = NSEvent.modifierFlags.contains(.command)
        delegate?.navPaneNavigate(loc, newTab: newTab)
    }

    // Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = item as? NavNode else { return roots.count }
        if n.kind != .thisPC { n.loadChildren(showHidden: Prefs.showHidden) }
        return n.children?.count ?? 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let n = item as? NavNode else { return roots[index] }
        return n.children![index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? NavNode else { return false }
        if let c = n.children { return !c.isEmpty }
        return n.expandable
    }
    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        (item as? NavNode)?.kind == .separator ? 11 : 26
    }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? NavNode)?.kind != .separator
    }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let r = WinRowView()
        r.forceEmphasized = true
        return r
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? NavNode else { return nil }
        if n.kind == .separator {
            let v = SeparatorRow()
            return v
        }
        let id = NSUserInterfaceItemIdentifier("NavCell")
        let cell = (outlineView.makeView(withIdentifier: id, owner: nil) as? NavCellView) ?? { let c = NavCellView(); c.identifier = id; return c }()
        cell.label.stringValue = n.title
        cell.iconView.image = n.icon
        let showPin = n.kind == .pinned
        let showEject = n.kind == .volume && n.isEjectable
        cell.pin.isHidden = !showPin
        cell.ejectBtn.isHidden = !showEject
        if showEject, let u = n.url {
            cell.ejectBtn.isEnabled = !VolumeOps.shared.isEjecting(u)
            cell.ejectBtn.action = { [weak self] in self?.delegate?.navPaneEject(u) }
        } else {
            cell.ejectBtn.action = nil
        }
        cell.setHasTrailingAccessory(showPin || showEject)
        return cell
    }
    func outlineViewItemDidExpand(_ notification: Notification) {}

    // Drag & drop onto folders and Recycle Bin
    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard let n = item as? NavNode, index == NSOutlineViewDropOnItemIndex else { return [] }
        let urls = fileURLs(from: info.draggingPasteboard)
        if n.kind == .trash {
            return delegate?.navPaneValidateTrashDrop(urls: urls) ?? []
        }
        guard let u = n.url else { return [] }
        return delegate?.navPaneValidateDrop(urls: urls, into: u, info: info) ?? []
    }
    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let n = item as? NavNode else { return false }
        let urls = fileURLs(from: info.draggingPasteboard)
        if n.kind == .trash {
            return delegate?.navPaneTrashDrop(urls: urls) ?? false
        }
        guard let u = n.url else { return false }
        return delegate?.navPaneDrop(urls: urls, into: u, info: info) ?? false
    }
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let n = item as? NavNode, n.kind == .folder || n.kind == .pinned, let u = n.url else { return nil }
        return u as NSURL
    }
}

final class NavCellView: NSTableCellView {
    let iconView = NSImageView()
    let label = NSTextField(labelWithString: "")
    let pin = NSImageView()
    let ejectBtn = HoverButton(symbol: "eject.fill", size: 10, tooltip: "Eject")
    private var labelTrailing: NSLayoutConstraint!
    init() {
        super.init(frame: .zero)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        label.font = Theme.font
        label.textColor = Theme.text
        label.lineBreakMode = .byTruncatingTail
        pin.image = Theme.symbol("pin", size: 10)
        pin.contentTintColor = Theme.secondaryText
        ejectBtn.fixedSize = NSSize(width: 20, height: 20)
        ejectBtn.cornerRadius = 4
        ejectBtn.isHidden = true
        for v in [iconView, label, pin, ejectBtn] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        textField = label
        imageView = iconView
        labelTrailing = label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            labelTrailing,
            pin.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            pin.centerYAnchor.constraint(equalTo: centerYAnchor),
            ejectBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            ejectBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func setHasTrailingAccessory(_ hasAccessory: Bool) {
        labelTrailing.constant = hasAccessory ? -30 : -8
    }
}

final class SeparatorRow: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Theme.separator.setFill()
        NSRect(x: 8, y: bounds.midY, width: bounds.width - 16, height: 1).fill()
    }
}
