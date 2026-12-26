import AppKit

protocol BrowserDelegate: AnyObject {
    func browserOpen(_ items: [FileItem], newTab: Bool)
    func browserSelectionChanged()
    func browserMenu(for items: [FileItem]) -> NSMenu
    func browserRename(_ item: FileItem, to name: String)
    func browserDrop(urls: [URL], onto item: FileItem?, info: NSDraggingInfo) -> Bool
    func browserValidateDrop(urls: [URL], onto item: FileItem?, info: NSDraggingInfo) -> NSDragOperation
    func browserSortChanged(_ key: SortKey, ascending: Bool)
    func isCut(_ item: FileItem) -> Bool
    var showExtensions: Bool { get }
    var isSearch: Bool { get }
    var isTrash: Bool { get }
    func originalLocation(for item: FileItem) -> String?
}

protocol BrowserView: AnyObject {
    var view: NSView { get }
    func display(_ items: [FileItem])
    var selectedItems: [FileItem] { get }
    func select(_ urls: Set<URL>, scroll: Bool)
    func refreshDecorations()
    func beginRename(_ item: FileItem)
    func focus()
    func selectAll()
    func invertSelection()
}

// MARK: - Drag helpers

func fileURLs(from pb: NSPasteboard) -> [URL] {
    (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
}

// MARK: - Inline rename

final class InlineRenamer: NSObject, NSTextFieldDelegate {
    private static var active: InlineRenamer?
    let field: NSTextField
    let original: String
    let selectLength: Int
    let commit: (String?) -> Void
    private var cancelled = false
    private var finished = false
    private var saved: (editable: Bool, selectable: Bool, bg: Bool, bezel: Bool, color: NSColor?, wraps: Bool)

    init(field: NSTextField, text: String, selectLength: Int, commit: @escaping (String?) -> Void) {
        self.field = field
        original = text
        self.selectLength = selectLength
        self.commit = commit
        saved = (field.isEditable, field.isSelectable, field.drawsBackground, field.isBordered, field.backgroundColor, field.cell?.wraps ?? false)
        super.init()
    }

    static func begin(field: NSTextField, text: String, selectLength: Int, commit: @escaping (String?) -> Void) {
        active?.finish(commitChanges: true)
        let r = InlineRenamer(field: field, text: text, selectLength: selectLength, commit: commit)
        active = r
        r.start()
    }

    private func start() {
        field.stringValue = original
        field.isEditable = true
        field.isSelectable = true
        field.drawsBackground = true
        field.backgroundColor = Theme.fieldBG
        field.isBordered = true
        field.delegate = self
        field.window?.makeFirstResponder(field)
        if let ed = field.currentEditor() {
            ed.selectedRange = NSRange(location: 0, length: min(selectLength, (original as NSString).length))
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) { finish(commitChanges: !cancelled) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            cancelled = true
            field.stringValue = original
            field.window?.makeFirstResponder(field.superview?.enclosingScrollView?.documentView ?? field.superview)
            return true
        }
        return false
    }

    func finish(commitChanges: Bool) {
        guard !finished else { return }
        finished = true
        let value = field.stringValue.trimmingCharacters(in: .whitespaces)
        field.delegate = nil
        field.isEditable = saved.editable
        field.isSelectable = saved.selectable
        field.drawsBackground = saved.bg
        field.isBordered = saved.bezel
        if let c = saved.color { field.backgroundColor = c }
        if Self.active === self { Self.active = nil }
        commit(commitChanges && !value.isEmpty && value != original ? value : nil)
    }
}

// MARK: - Row view with Explorer-style highlight

final class WinRowView: NSTableRowView {
    private var hovering = false
    var forceEmphasized: Bool?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        if hovering && !isSelected {
            Theme.hover.setFill()
            bounds.insetBy(dx: 2, dy: 0.5).fill()
        }
    }
    override func drawSelection(in dirtyRect: NSRect) {
        let emph = forceEmphasized ?? isEmphasized
        (emph ? Theme.selection : Theme.selectionInactive).setFill()
        let r = bounds.insetBy(dx: 2, dy: 0.5)
        NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
        if hovering { Theme.selection.withAlphaComponent(0.4).setFill(); NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill() }
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

// MARK: - Details view (NSTableView)

final class BrowserTableView: NSTableView {
    weak var browser: DetailsBrowser?
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let row = self.row(at: p)
        if row >= 0 {
            if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        } else {
            deselectAll(nil)
        }
        window?.makeFirstResponder(self)
        return browser?.contextMenu()
    }
    override func otherMouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, event.buttonNumber == 2 { browser?.middleClick(row: row) } else { super.otherMouseDown(with: event) }
    }
    override func mouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        // Explorer: slow second click on a selected item's name starts rename (disabled in Recycle Bin)
        if row >= 0, event.clickCount == 1, selectedRowIndexes == [row], window?.firstResponder === self,
           !(browser?.delegate?.isTrash ?? false),
           !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift) {
            let col = column(at: convert(event.locationInWindow, from: nil))
            if col == 0 { browser?.scheduleSlowClickRename(row: row) }
        } else {
            browser?.cancelSlowClickRename()
        }
        if event.clickCount > 1 { browser?.cancelSlowClickRename() }
        super.mouseDown(with: event)
    }
    override func drawGrid(inClipRect clipRect: NSRect) {}
}

final class NameCellView: NSTableCellView {
    let icon = IconBadgeView()
    let label = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = Theme.font
        label.textColor = Theme.text
        label.lineBreakMode = .byTruncatingTail
        label.cell?.isScrollable = true
        addSubview(icon); addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class TextCellView: NSTableCellView {
    let label = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = Theme.font
        label.textColor = Theme.secondaryText
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class DetailsBrowser: NSObject, BrowserView, NSTableViewDataSource, NSTableViewDelegate {
    weak var delegate: BrowserDelegate?
    let scroll = NSScrollView()
    let table = BrowserTableView()
    private(set) var items: [FileItem] = []
    private var slowClickTimer: Timer?
    private var suppressSelectionCallback = false
    var view: NSView { scroll }

    init(delegate: BrowserDelegate) {
        self.delegate = delegate
        super.init()
        table.browser = self
        table.style = .fullWidth
        table.headerView = NSTableHeaderView()
        table.rowHeight = Prefs.compact ? 22 : 28
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = Theme.content
        table.gridStyleMask = []
        table.focusRingType = .none
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
        table.draggingDestinationFeedbackStyle = .regular

        for (key, w) in [(SortKey.name, 300.0), (.date, 150.0), (.type, 150.0), (.size, 90.0), (.folder, 320.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key.rawValue))
            c.title = key.title
            c.width = w
            c.minWidth = 50
            c.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: true)
            if key == .size { c.headerCell.alignment = .right }
            c.isHidden = key == .folder
            table.addTableColumn(c)
        }
        table.autosaveName = "ExplorerDetailsColumns"
        table.autosaveTableColumns = true
        table.sortDescriptors = [NSSortDescriptor(key: Prefs.sortKey.rawValue, ascending: Prefs.sortAscending)]

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.content
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
    }

    func applyPrefs() {
        table.rowHeight = Prefs.compact ? 22 : 28
        table.sortDescriptors = [NSSortDescriptor(key: Prefs.sortKey.rawValue, ascending: Prefs.sortAscending)]
    }

    func display(_ items: [FileItem]) {
        let sel = Set(selectedItems.map(\.url))
        self.items = items
        if let col = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("folder")) {
            let isSearch = delegate?.isSearch ?? false
            let isTrash = delegate?.isTrash ?? false
            col.isHidden = !(isSearch || isTrash)
            col.title = isTrash ? "Original Location" : SortKey.folder.title
        }
        suppressSelectionCallback = true
        table.reloadData()
        select(sel, scroll: false)
        suppressSelectionCallback = false
    }

    var selectedItems: [FileItem] { table.selectedRowIndexes.compactMap { $0 < items.count ? items[$0] : nil } }

    func select(_ urls: Set<URL>, scroll: Bool) {
        var idx = IndexSet()
        for (i, it) in items.enumerated() where urls.contains(it.url) { idx.insert(i) }
        table.selectRowIndexes(idx, byExtendingSelection: false)
        if scroll, let f = idx.first { table.scrollRowToVisible(f) }
    }

    func refreshDecorations() {
        let rows = table.rows(in: table.visibleRect)
        for r in rows.location..<(rows.location + rows.length) {
            guard r < items.count, let cell = table.view(atColumn: 0, row: r, makeIfNecessary: false) as? NameCellView else { continue }
            configureName(cell, items[r])
        }
    }

    func focus() { table.window?.makeFirstResponder(table) }
    func selectAll() { table.selectAll(nil) }
    func invertSelection() {
        let all = IndexSet(integersIn: 0..<items.count)
        table.selectRowIndexes(all.subtracting(table.selectedRowIndexes), byExtendingSelection: false)
    }

    func beginRename(_ item: FileItem) {
        guard let row = items.firstIndex(of: item) else { return }
        table.scrollRowToVisible(row)
        table.selectRowIndexes([row], byExtendingSelection: false)
        guard let cell = table.view(atColumn: table.column(withIdentifier: NSUserInterfaceItemIdentifier("name")), row: row, makeIfNecessary: true) as? NameCellView else { return }
        let showExt = delegate?.showExtensions ?? true
        let text = item.displayName(showExtensions: showExt)
        let base = (item.isFolder || !showExt || item.ext.isEmpty) ? text.count : (text as NSString).deletingPathExtension.count
        InlineRenamer.begin(field: cell.label, text: text, selectLength: base) { [weak self] newName in
            guard let self else { return }
            self.table.window?.makeFirstResponder(self.table)
            if let n = newName { self.delegate?.browserRename(item, to: n) }
            else { cell.label.stringValue = text }
        }
    }

    func scheduleSlowClickRename(row: Int) {
        cancelSlowClickRename()
        slowClickTimer = Timer.scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval + 0.1, repeats: false) { [weak self] _ in
            guard let self, row < self.items.count, self.table.selectedRowIndexes == [row] else { return }
            self.beginRename(self.items[row])
        }
    }
    func cancelSlowClickRename() { slowClickTimer?.invalidate(); slowClickTimer = nil }

    func contextMenu() -> NSMenu? { delegate?.browserMenu(for: selectedItems) }
    func middleClick(row: Int) { if row < items.count { delegate?.browserOpen([items[row]], newTab: true) } }

    @objc func doubleClicked() {
        cancelSlowClickRename()
        let row = table.clickedRow
        guard row >= 0, row < items.count else { return }
        delegate?.browserOpen([items[row]], newTab: false)
    }

    // Data source

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { WinRowView() }

    private func configureName(_ cell: NameCellView, _ it: FileItem) {
        cell.label.stringValue = it.displayName(showExtensions: delegate?.showExtensions ?? true)
        cell.icon.image = IconProvider.shared.icon(for: it)
        cell.icon.status = Prefs.showOverlays ? it.gitStatus : nil
        cell.icon.isShortcut = it.isSymlink
        let cut = delegate?.isCut(it) ?? false
        cell.icon.dimmed = cut || it.isHidden
        cell.label.textColor = cut ? Theme.secondaryText : Theme.text
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, row < items.count else { return nil }
        let it = items[row]
        if col.identifier.rawValue == "name" {
            let id = NSUserInterfaceItemIdentifier("NameCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? NameCellView) ?? {
                let c = NameCellView(frame: .zero); c.identifier = id; return c
            }()
            configureName(cell, it)
            return cell
        }
        let id = NSUserInterfaceItemIdentifier("TextCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? TextCellView) ?? {
            let c = TextCellView(frame: .zero); c.identifier = id; return c
        }()
        cell.label.alignment = .left
        switch col.identifier.rawValue {
        case "date": cell.label.stringValue = it.modified.map { Fmt.date.string(from: $0) } ?? ""
        case "type": cell.label.stringValue = it.typeName
        case "size":
            cell.label.stringValue = it.size.map(Fmt.kb) ?? ""
            cell.label.alignment = .right
        case "folder":
            if delegate?.isTrash == true {
                cell.label.stringValue = delegate?.originalLocation(for: it) ?? ""
            } else {
                cell.label.stringValue = it.url.deletingLastPathComponent().path
            }
        default: cell.label.stringValue = ""
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let sd = tableView.sortDescriptors.first, let key = SortKey(rawValue: sd.key ?? "") else { return }
        delegate?.browserSortChanged(key, ascending: sd.ascending)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !suppressSelectionCallback { delegate?.browserSelectionChanged() }
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier.rawValue == "name" && row < items.count ? items[row].name : nil
    }

    // Drag & drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        cancelSlowClickRename()
        return row < items.count ? items[row].url as NSURL : nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        let urls = fileURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        var target: FileItem?
        if op == .on, row < items.count, items[row].isFolder {
            target = items[row]
        } else {
            tableView.setDropRow(-1, dropOperation: .on)
        }
        return delegate?.browserValidateDrop(urls: urls, onto: target, info: info) ?? []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = fileURLs(from: info.draggingPasteboard)
        let target = (row >= 0 && row < items.count && dropOperation == .on && items[row].isFolder) ? items[row] : nil
        return delegate?.browserDrop(urls: urls, onto: target, info: info) ?? false
    }
}

// MARK: - Icon views (NSCollectionView)

final class BrowserCollectionView: NSCollectionView {
    weak var browser: IconsBrowser?
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: p) {
            if !selectionIndexPaths.contains(ip) {
                deselectAll(nil)
                selectItems(at: [ip], scrollPosition: [])
                browser?.selectionDidChange()
            }
        } else {
            deselectAll(nil)
            browser?.selectionDidChange()
        }
        window?.makeFirstResponder(self)
        return browser?.delegate?.browserMenu(for: browser?.selectedItems ?? [])
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, let ip = indexPathForItem(at: p) {
            browser?.open(ip.item)
            return
        }
        super.mouseDown(with: event)
    }
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2, let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let b = browser, ip.item < b.items.count {
            b.delegate?.browserOpen([b.items[ip.item]], newTab: true)
        } else { super.otherMouseDown(with: event) }
    }
}

final class FileCollectionItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("FileCollectionItem")
    let icon = IconBadgeView()
    let label = NSTextField(wrappingLabelWithString: "")
    let detail1 = NSTextField(labelWithString: "")
    let detail2 = NSTextField(labelWithString: "")
    var mode: ViewMode = .large
    private var hovering = false
    var fileItem: FileItem?

    override func loadView() {
        let v = ItemBackgroundView()
        v.owner = self
        view = v
        label.font = Theme.font
        label.textColor = Theme.text
        label.maximumNumberOfLines = 3
        label.cell?.truncatesLastVisibleLine = true
        label.isSelectable = false
        for d in [detail1, detail2] { d.font = Theme.fontSmall; d.textColor = Theme.secondaryText; d.lineBreakMode = .byTruncatingTail }
        [icon, label, detail1, detail2].forEach { v.addSubview($0) }
    }

    override var isSelected: Bool { didSet { view.needsDisplay = true } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { view.needsDisplay = true } }

    func layoutForMode() {
        let b = view.bounds
        switch mode {
        case .extraLarge, .large, .medium:
            let iconSize: CGFloat = mode == .extraLarge ? 176 : (mode == .large ? 96 : 48)
            icon.frame = NSRect(x: (b.width - iconSize) / 2, y: b.height - iconSize - 6, width: iconSize, height: iconSize)
            label.alignment = .center
            label.maximumNumberOfLines = isSelected ? 0 : 2
            label.frame = NSRect(x: 4, y: 2, width: b.width - 8, height: b.height - iconSize - 12)
            detail1.isHidden = true; detail2.isHidden = true
        case .small, .list:
            icon.frame = NSRect(x: 4, y: (b.height - 16) / 2, width: 16, height: 16)
            label.alignment = .left
            label.maximumNumberOfLines = 1
            label.frame = NSRect(x: 26, y: (b.height - 16) / 2, width: b.width - 30, height: 16)
            detail1.isHidden = true; detail2.isHidden = true
        case .tiles, .details:
            icon.frame = NSRect(x: 6, y: (b.height - 48) / 2, width: 48, height: 48)
            label.alignment = .left
            label.maximumNumberOfLines = 1
            label.frame = NSRect(x: 60, y: b.height - 24, width: b.width - 64, height: 16)
            detail1.frame = NSRect(x: 60, y: b.height - 40, width: b.width - 64, height: 15)
            detail2.frame = NSRect(x: 60, y: b.height - 55, width: b.width - 64, height: 15)
            detail1.isHidden = false; detail2.isHidden = false
        }
    }

    func setHover(_ h: Bool) { hovering = h; view.needsDisplay = true }

    final class ItemBackgroundView: NSView {
        weak var owner: FileCollectionItem?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { owner?.setHover(true) }
        override func mouseExited(with event: NSEvent) { owner?.setHover(false) }
        override func layout() { super.layout(); owner?.layoutForMode() }
        override func draw(_ dirtyRect: NSRect) {
            guard let o = owner else { return }
            let r = bounds.insetBy(dx: 1, dy: 1)
            if o.isSelected || o.highlightState == .forSelection {
                let first = window?.firstResponder === enclosingScrollView?.documentView
                (first ? Theme.selection : Theme.selectionInactive).setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            } else if o.hovering {
                Theme.hover.setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            }
        }
    }
}

final class IconsBrowser: NSObject, BrowserView, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout {
    weak var delegate: BrowserDelegate?
    let scroll = NSScrollView()
    let collection = BrowserCollectionView()
    let layout = NSCollectionViewFlowLayout()
    private(set) var items: [FileItem] = []
    var mode: ViewMode = .large { didSet { applyMode() } }
    var view: NSView { scroll }

    init(delegate: BrowserDelegate) {
        self.delegate = delegate
        super.init()
        collection.browser = self
        collection.collectionViewLayout = layout
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [Theme.content]
        collection.dataSource = self
        collection.delegate = self
        collection.register(FileCollectionItem.self, forItemWithIdentifier: FileCollectionItem.id)
        collection.registerForDraggedTypes([.fileURL])
        collection.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        collection.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
        layout.sectionInset = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.content
        scroll.translatesAutoresizingMaskIntoConstraints = false
        applyMode()
    }

    private var itemSize: NSSize {
        switch mode {
        case .extraLarge: return NSSize(width: 200, height: 232)
        case .large: return NSSize(width: 124, height: 142)
        case .medium: return NSSize(width: 98, height: 96)
        case .small, .list: return NSSize(width: 230, height: Prefs.compact ? 22 : 26)
        case .tiles, .details: return NSSize(width: 270, height: 64)
        }
    }

    func applyMode() {
        layout.itemSize = itemSize
        layout.minimumInteritemSpacing = mode == .small || mode == .list ? 2 : 4
        layout.minimumLineSpacing = mode == .small || mode == .list ? 0 : 4
        collection.reloadData()
    }

    func display(_ items: [FileItem]) {
        let sel = Set(selectedItems.map(\.url))
        self.items = items
        collection.reloadData()
        select(sel, scroll: false)
    }

    var selectedItems: [FileItem] {
        collection.selectionIndexPaths.map(\.item).sorted().compactMap { $0 < items.count ? items[$0] : nil }
    }

    func select(_ urls: Set<URL>, scroll: Bool) {
        var ips = Set<IndexPath>()
        for (i, it) in items.enumerated() where urls.contains(it.url) { ips.insert(IndexPath(item: i, section: 0)) }
        collection.deselectAll(nil)
        collection.selectItems(at: ips, scrollPosition: scroll ? .nearestHorizontalEdge : [])
        if scroll, let f = ips.min() { collection.scrollToItems(at: [f], scrollPosition: .nearestHorizontalEdge) }
    }

    func refreshDecorations() {
        for ip in collection.indexPathsForVisibleItems() {
            if let it = collection.item(at: ip) as? FileCollectionItem, ip.item < items.count { configure(it, items[ip.item]) }
        }
    }

    func focus() { collection.window?.makeFirstResponder(collection) }
    func selectAll() { collection.selectAll(nil); delegate?.browserSelectionChanged() }
    func invertSelection() {
        let all = Set((0..<items.count).map { IndexPath(item: $0, section: 0) })
        let inv = all.subtracting(collection.selectionIndexPaths)
        collection.deselectAll(nil)
        collection.selectItems(at: inv, scrollPosition: [])
        delegate?.browserSelectionChanged()
    }

    func beginRename(_ item: FileItem) {
        guard let i = items.firstIndex(of: item) else { return }
        let ip = IndexPath(item: i, section: 0)
        collection.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
        collection.deselectAll(nil)
        collection.selectItems(at: [ip], scrollPosition: [])
        collection.layoutSubtreeIfNeeded()
        guard let ci = collection.item(at: ip) as? FileCollectionItem else { return }
        let showExt = delegate?.showExtensions ?? true
        let text = item.displayName(showExtensions: showExt)
        let base = (item.isFolder || !showExt || item.ext.isEmpty) ? text.count : (text as NSString).deletingPathExtension.count
        InlineRenamer.begin(field: ci.label, text: text, selectLength: base) { [weak self] newName in
            guard let self else { return }
            self.focus()
            if let n = newName { self.delegate?.browserRename(item, to: n) } else { ci.label.stringValue = text }
        }
    }

    func open(_ index: Int) {
        guard index < items.count else { return }
        delegate?.browserOpen([items[index]], newTab: false)
    }

    func selectionDidChange() { delegate?.browserSelectionChanged() }

    private func configure(_ ci: FileCollectionItem, _ it: FileItem) {
        ci.mode = mode
        ci.fileItem = it
        ci.label.stringValue = it.displayName(showExtensions: delegate?.showExtensions ?? true)
        let cut = delegate?.isCut(it) ?? false
        ci.icon.dimmed = cut || it.isHidden
        ci.icon.status = Prefs.showOverlays ? it.gitStatus : nil
        ci.icon.isShortcut = it.isSymlink
        var img = IconProvider.shared.icon(for: it)
        if (mode == .extraLarge || mode == .large || mode == .medium), it.canThumbnail {
            let sz: CGFloat = mode == .extraLarge ? 176 : (mode == .large ? 96 : 48)
            if let t = Thumbnails.shared.thumbnail(for: it, size: sz, ready: { [weak self] _ in
                guard let self, let idx = self.items.firstIndex(of: it) else { return }
                self.collection.reloadItems(at: [IndexPath(item: idx, section: 0)])
            }) { img = t }
        }
        ci.icon.image = img
        ci.detail1.stringValue = it.typeName
        ci.detail2.stringValue = it.size.map(Fmt.human) ?? (it.modified.map { Fmt.date.string(from: $0) } ?? "")
        ci.view.needsLayout = true
        ci.view.needsDisplay = true
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let ci = collectionView.makeItem(withIdentifier: FileCollectionItem.id, for: indexPath) as! FileCollectionItem
        configure(ci, items[indexPath.item])
        return ci
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { delegate?.browserSelectionChanged() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { delegate?.browserSelectionChanged() }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        indexPath.item < items.count ? items[indexPath.item].url as NSURL : nil
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop info: NSDraggingInfo,
                        proposedIndexPath ip: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation op: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let urls = fileURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        let idx = (ip.pointee as IndexPath).item
        var target: FileItem?
        if op.pointee == .on, idx < items.count, items[idx].isFolder { target = items[idx] } else { op.pointee = .before }
        return delegate?.browserValidateDrop(urls: urls, onto: target, info: info) ?? []
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        let urls = fileURLs(from: info.draggingPasteboard)
        let target = (dropOperation == .on && indexPath.item < items.count && items[indexPath.item].isFolder) ? items[indexPath.item] : nil
        return delegate?.browserDrop(urls: urls, onto: target, info: info) ?? false
    }
}
