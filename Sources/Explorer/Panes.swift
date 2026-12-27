import AppKit
import Quartz

// MARK: - Tile (Quick access / This PC)

final class TileView: NSView {
    let url: URL
    var onOpen: ((TileView) -> Void)?
    var onSelect: ((TileView) -> Void)?
    var menuProvider: ((TileView) -> NSMenu?)?
    var isSelected = false { didSet { needsDisplay = true } }
    private var hovering = false
    private let iconView = IconBadgeView()
    private let title = Theme.label("", font: Theme.font)
    private let subtitle = Theme.label("", font: Theme.fontSmall, color: Theme.secondaryText)
    private var capacity: Double?

    init(url: URL, title t: String, subtitle s: String, icon: NSImage, capacity: Double? = nil, status: GitStatus? = nil) {
        self.url = url
        self.capacity = capacity
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        iconView.image = icon
        iconView.status = status
        title.stringValue = t
        subtitle.stringValue = s
        iconView.translatesAutoresizingMaskIntoConstraints = true
        title.translatesAutoresizingMaskIntoConstraints = true
        subtitle.translatesAutoresizingMaskIntoConstraints = true
        addSubview(iconView); addSubview(title); addSubview(subtitle)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 8, y: (h - 40) / 2, width: 40, height: 40)
        let tx: CGFloat = 56
        if capacity != nil {
            title.frame = NSRect(x: tx, y: 8, width: bounds.width - tx - 8, height: 16)
            subtitle.frame = NSRect(x: tx, y: h - 22, width: bounds.width - tx - 8, height: 14)
        } else {
            title.frame = NSRect(x: tx, y: h / 2 - 17, width: bounds.width - tx - 8, height: 16)
            subtitle.frame = NSRect(x: tx, y: h / 2 + 1, width: bounds.width - tx - 8, height: 14)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected || hovering {
            (isSelected ? Theme.selection : Theme.hover).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        if let c = capacity {
            let r = NSRect(x: 56, y: bounds.height / 2 - 4, width: bounds.width - 72, height: 9)
            Theme.capacityTrack.setFill(); r.fill()
            (c > 0.9 ? Theme.capacityBarFull : Theme.capacityBar).setFill()
            NSRect(x: r.minX, y: r.minY, width: r.width * CGFloat(c), height: r.height).fill()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        onSelect?(self)
        if event.clickCount == 2 { onOpen?(self) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { onSelect?(self); return menuProvider?(self) }
}

/// Simple flipped container that flows tiles/rows vertically with section headers.
final class FlowDocumentView: NSView {
    enum Entry { case header(NSTextField), tiles([NSView], NSSize), rows([NSView], CGFloat) }
    var entries: [Entry] = [] { didSet { oldValue.forEach(remove); entries.forEach(add); needsLayout = true } }
    override var isFlipped: Bool { true }

    private func views(_ e: Entry) -> [NSView] {
        switch e {
        case .header(let l): return [l]
        case .tiles(let v, _), .rows(let v, _): return v
        }
    }
    private func remove(_ e: Entry) { views(e).forEach { $0.removeFromSuperview() } }
    private func add(_ e: Entry) { views(e).forEach { $0.translatesAutoresizingMaskIntoConstraints = true; addSubview($0) } }

    override func layout() {
        super.layout()
        let w = enclosingScrollView?.contentSize.width ?? bounds.width
        var y: CGFloat = 12
        for e in entries {
            switch e {
            case .header(let l):
                y += 6
                l.frame = NSRect(x: 20, y: y, width: w - 40, height: 20)
                y += 28
            case .tiles(let vs, let size):
                var x: CGFloat = 16
                for v in vs {
                    if x + size.width > w - 8 && x > 16 { x = 16; y += size.height + 4 }
                    v.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
                    x += size.width + 6
                }
                if !vs.isEmpty { y += size.height + 12 }
            case .rows(let vs, let h):
                for v in vs {
                    v.frame = NSRect(x: 12, y: y, width: w - 24, height: h)
                    y += h
                }
                y += 8
            }
        }
        let newH = max(y + 10, enclosingScrollView?.contentSize.height ?? 0)
        if abs(frame.height - newH) > 0.5 || abs(frame.width - w) > 0.5 { setFrameSize(NSSize(width: w, height: newH)) }
    }
}

func sectionHeader(_ s: String) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    l.textColor = Theme.text
    return l
}

// MARK: - Home

final class RecentRow: NSView {
    let url: URL
    var isSelected = false { didSet { needsDisplay = true } }
    var onSelect: ((RecentRow) -> Void)?
    var onOpen: ((RecentRow) -> Void)?
    var menuProvider: ((RecentRow) -> NSMenu?)?
    private var hovering = false
    private let icon = IconBadgeView()
    private let name = Theme.label("")
    private let date = Theme.label("", color: Theme.secondaryText)
    private let loc = Theme.label("", color: Theme.secondaryText)

    init(url: URL, date d: Date) {
        self.url = url
        super.init(frame: .zero)
        icon.image = NSWorkspace.shared.icon(forFile: url.path)
        name.stringValue = url.lastPathComponent
        date.stringValue = Fmt.date.string(from: d)
        loc.stringValue = url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        for v in [icon, name, date, loc] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = true; addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        icon.frame = NSRect(x: 8, y: (h - 16) / 2, width: 16, height: 16)
        name.frame = NSRect(x: 32, y: (h - 16) / 2, width: w * 0.42 - 32, height: 16)
        date.frame = NSRect(x: w * 0.42, y: (h - 16) / 2, width: w * 0.2, height: 16)
        loc.frame = NSRect(x: w * 0.62 + 8, y: (h - 16) / 2, width: w * 0.38 - 16, height: 16)
    }
    override func draw(_ dirtyRect: NSRect) {
        if isSelected || hovering {
            (isSelected ? Theme.selection : Theme.hover).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 0.5), xRadius: 3, yRadius: 3).fill()
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { onSelect?(self); if event.clickCount == 2 { onOpen?(self) } }
    override func menu(for event: NSEvent) -> NSMenu? { onSelect?(self); return menuProvider?(self) }
}

class SelectableHostView: NSObject {
    let scroll = NSScrollView()
    let doc = FlowDocumentView()
    weak var tab: TabController?
    var selectedURL: URL?
    var view: NSView { scroll }

    init(tab: TabController) {
        self.tab = tab
        super.init()
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.content
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        doc.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        doc.autoresizingMask = [.width]
    }

    var selectedItems: [FileItem] { selectedURL.map { [FileItem(url: $0)] } ?? [] }

    func selectView(_ url: URL) {
        selectedURL = url
        for v in doc.subviews {
            if let t = v as? TileView { t.isSelected = t.url == url }
            if let r = v as? RecentRow { r.isSelected = r.url == url }
        }
        tab?.browserSelectionChanged()
    }

    func tile(_ url: URL, title: String, subtitle: String, icon: NSImage, capacity: Double? = nil) -> TileView {
        let status: GitStatus? = Git.isRepoRoot(url) && Prefs.showOverlays ? GitStatusCenter.shared.cached(url)?.overall : nil
        if Git.isRepoRoot(url) { GitStatusCenter.shared.request(url) }
        let t = TileView(url: url, title: title, subtitle: subtitle, icon: icon, capacity: capacity, status: status)
        t.onSelect = { [weak self] v in self?.selectView(v.url) }
        t.onOpen = { [weak self] v in self?.tab?.navigate(to: .folder(v.url)) }
        t.menuProvider = { [weak self] v in self?.tab?.itemMenu([FileItem(url: v.url)], fromNav: true) }
        return t
    }
}

final class HomeView: SelectableHostView {
    private(set) var itemCount = 0
    private var recent: [(URL, Date)] = []

    func reload() {
        let pins = Prefs.pinned.map { URL(fileURLWithPath: $0) }.filter { $0.isDirectoryOnDisk }
        var tiles: [NSView] = []
        for u in pins {
            let big = Icons.special(for: u, size: 40)
            tiles.append(tile(u, title: FileItem.displayName(for: u), subtitle: u.deletingLastPathComponent().path == NSHomeDirectory() ? "This PC" : u.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), icon: big.size.width > 0 ? big : Icons.folder(40)))
        }
        itemCount = pins.count
        let rows = recent.map { r -> NSView in
            let row = RecentRow(url: r.0, date: r.1)
            row.onSelect = { [weak self] v in self?.selectView(v.url) }
            row.onOpen = { v in Prefs.addRecent(v.url); NSWorkspace.shared.open(v.url) }
            row.menuProvider = { [weak self] v in
                let m = NSMenu.make()
                m.add("Open", "arrow.up.forward.square") { NSWorkspace.shared.open(v.url) }
                m.add("Open file location", "folder") { [weak self] in self?.tab?.navigate(to: .folder(v.url.deletingLastPathComponent()), select: v.url) }
                m.sep()
                m.add("Copy", "doc.on.doc") { FileOps.shared.setClipboard([v.url], cut: false) }
                m.add("Copy as path", "link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("\"\(v.url.path)\"", forType: .string) }
                m.add("Remove from list", "minus.circle") { [weak self] in
                    Prefs.recent.removeAll { $0 == v.url.path }
                    self?.recent.removeAll { $0.0 == v.url }
                    self?.reload()
                }
                m.sep()
                m.add("Properties", "wrench.and.screwdriver") { PropertiesWindow.show([v.url]) }
                return m
            }
            return row
        }
        itemCount += rows.count
        doc.entries = [.header(sectionHeader("Quick access")), .tiles(tiles, NSSize(width: 230, height: 62)),
                       .header(sectionHeader("Recent")), .rows(rows, 28)]
        tab?.updateStatusBar()
        if recent.isEmpty { loadRecent() }
    }

    private var loading = false
    private func loadRecent() {
        guard !loading else { return }
        loading = true
        RecentFiles.load { [weak self] r in
            guard let self else { return }
            self.loading = false
            if !r.isEmpty { self.recent = r; self.reload() }
        }
    }
}

final class ThisPCView: SelectableHostView {
    private(set) var itemCount = 0

    func reload() {
        let folders = NavPane.userFolders.dropFirst().map { u -> NSView in
            tile(u, title: u.lastPathComponent, subtitle: "", icon: Icons.special(for: u, size: 40))
        }
        var drives: [NSView] = []
        for v in NavPane.volumes() {
            let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
            let rv = try? v.resourceValues(forKeys: keys)
            let total = Int64(rv?.volumeTotalCapacity ?? 0)
            // Non-APFS volumes (exFAT, FAT32, HFS+, NTFS, SMB…) report 0 — not nil — for
            // "important usage", so only trust it when positive and otherwise fall back.
            let important = rv?.volumeAvailableCapacityForImportantUsage ?? 0
            let free = important > 0 ? important : Int64(rv?.volumeAvailableCapacity ?? 0)
            let used = total > 0 ? Double(total - free) / Double(total) : 0
            let icon = NSWorkspace.shared.icon(forFile: v.path)
            let name = FileItem.displayName(for: v) + (v.path == "/" ? " (/)" : "")
            drives.append(tile(v, title: name, subtitle: "\(Fmt.human(free)) free of \(Fmt.human(total))", icon: icon, capacity: used))
        }
        itemCount = folders.count + drives.count
        doc.entries = [.header(sectionHeader("Folders (\(folders.count))")), .tiles(Array(folders), NSSize(width: 230, height: 56)),
                       .header(sectionHeader("Devices and drives (\(drives.count))")), .tiles(drives, NSSize(width: 280, height: 62))]
        tab?.updateStatusBar()
    }
}

// MARK: - Preview / details pane

final class RightPane: NSView {
    var mode: RightPaneMode = .none { didSet { if oldValue != mode { current = nil; rebuild() } } }
    private var current: [URL]?
    private var ql: QLPreviewView?
    private let placeholder = Theme.label("", color: Theme.secondaryText)
    private let stack = NSStackView()
    private let scroll = NSScrollView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        placeholder.alignment = .center
        placeholder.maximumNumberOfLines = 3
        placeholder.lineBreakMode = .byWordWrapping
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let flip = FlippedView()
        flip.translatesAutoresizingMaskIntoConstraints = false
        flip.addSubview(stack)
        scroll.documentView = flip
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        addSubview(placeholder)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            flip.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            flip.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            flip.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: flip.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: flip.trailingAnchor),
            stack.topAnchor.constraint(equalTo: flip.topAnchor),
            stack.bottomAnchor.constraint(equalTo: flip.bottomAnchor),
            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -30),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.content.setFill(); bounds.fill()
        Theme.separator.setFill(); NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    private func rebuild() {
        ql?.removeFromSuperview()
        ql = nil
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        scroll.isHidden = true
        placeholder.isHidden = true
    }

    func show(items: [FileItem]) {
        let urls = items.map(\.url)
        if urls == current { return }
        current = urls
        rebuild()
        guard !items.isEmpty else {
            placeholder.stringValue = mode == .preview ? "Select a file to preview." : "Select a single file to get more information and share your content."
            placeholder.isHidden = false
            return
        }
        if mode == .preview {
            guard items.count == 1 else {
                placeholder.stringValue = "\(items.count) items selected"
                placeholder.isHidden = false
                return
            }
            if let q = QLPreviewView(frame: bounds.insetBy(dx: 1, dy: 0), style: .normal) {
                q.autoresizingMask = [.width, .height]
                q.shouldCloseWithWindow = false
                q.previewItem = items[0].url as NSURL
                addSubview(q)
                ql = q
            }
        } else {
            showDetails(items)
        }
    }

    func showFolder(_ folder: FileItem, count: Int) {
        if mode == .preview { show(items: []); return }
        rebuild()
        showDetails([folder], countOverride: count)
        current = nil
    }

    private func showDetails(_ items: [FileItem], countOverride: Int? = nil) {
        scroll.isHidden = false
        let iconView = IconBadgeView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 96).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 96).isActive = true
        let first = items[0]
        iconView.image = IconProvider.shared.icon(for: first)
        iconView.status = Prefs.showOverlays ? first.gitStatus : nil
        if first.canThumbnail {
            if let t = Thumbnails.shared.thumbnail(for: first, size: 96, ready: { img in iconView.image = img }) { iconView.image = t }
        }
        let title = Theme.label(items.count == 1 ? first.name : "\(items.count) items selected", font: NSFont.systemFont(ofSize: 15, weight: .semibold))
        title.maximumNumberOfLines = 3
        title.lineBreakMode = .byWordWrapping
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(title)
        stack.setCustomSpacing(16, after: title)
        let hdr = Theme.label("Properties", font: NSFont.systemFont(ofSize: 12, weight: .semibold))
        stack.addArrangedSubview(hdr)
        func row(_ k: String, _ v: String) {
            let kl = Theme.label(k, color: Theme.secondaryText)
            let vl = Theme.label(v)
            vl.lineBreakMode = .byTruncatingMiddle
            vl.isSelectable = true
            let s = NSStackView(views: [kl, vl])
            s.orientation = .vertical
            s.alignment = .leading
            s.spacing = 1
            stack.addArrangedSubview(s)
            s.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }
        if items.count == 1 {
            row("Type", first.typeName)
            if let s = first.size { row("Size", "\(Fmt.human(s)) (\(Fmt.bytes(s)))") }
            if let c = countOverride { row("Items", Fmt.items(c)) }
            if let d = first.modified { row("Date modified", Fmt.date.string(from: d)) }
            if let d = first.created { row("Date created", Fmt.date.string(from: d)) }
            if let orig = TrashService.shared.originalParentPath(for: first.url) {
                row("Original location", orig)
            }
            row("Location", first.url.deletingLastPathComponent().path)
            if let repo = Git.repoRoot(for: first.url) {
                let st = GitStatusCenter.shared.cached(repo)?.status(for: first.url, isDir: first.isFolder)
                row("Git", "\(st?.label ?? "…") on branch \(Git.currentBranch(repo) ?? "(detached)")")
                let rel = Git.rel(first.url, root: repo)
                let label = Theme.label("…", color: Theme.secondaryText)
                label.maximumNumberOfLines = 3
                label.lineBreakMode = .byWordWrapping
                let s = NSStackView(views: [Theme.label("Last commit", color: Theme.secondaryText), label])
                s.orientation = .vertical; s.alignment = .leading; s.spacing = 1
                stack.addArrangedSubview(s)
                s.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
                Git.runAsync(["log", "-1", "--format=%h %s%n%an, %ar", "--", rel], in: repo) { r in
                    label.stringValue = r.ok && !r.out.isEmpty ? r.out.trimmingCharacters(in: .whitespacesAndNewlines) : "(not committed)"
                }
            }
        } else {
            let files = items.filter { !$0.isFolder }
            let total = files.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
            if !files.isEmpty { row("Total size", Fmt.human(total)) }
            row("Location", first.url.deletingLastPathComponent().path)
        }
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Displayed inside the Recycle Bin view when macOS TCC blocks direct reads of `~/.Trash`.
final class TrashPermissionView: NSView {
    var onOpenSettings: (() -> Void)?
    var onEmptyViaFinder: (() -> Void)?
    var onRetry: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        let icon = NSImageView()
        icon.image = Theme.symbol("lock.shield", size: 36, color: Theme.secondaryText)
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = Theme.label("Full Disk Access required to view Recycle Bin", font: NSFont.systemFont(ofSize: 15, weight: .semibold), color: Theme.text)
        title.alignment = .center

        let msg = Theme.label(
            "macOS protects ~/.Trash from third-party file managers. Enable Full Disk Access for Explorer in System Settings (Privacy & Security ▸ Full Disk Access), then relaunch or click Retry. You can still empty the Recycle Bin via Finder.",
            font: Theme.font,
            color: Theme.secondaryText
        )
        msg.alignment = .center
        msg.maximumNumberOfLines = 4
        msg.lineBreakMode = .byWordWrapping
        msg.preferredMaxLayoutWidth = 440

        let openBtn = NSButton(title: "Open Full Disk Access Settings", target: self, action: #selector(openSettings))
        openBtn.bezelStyle = .rounded
        openBtn.controlSize = .regular

        let emptyBtn = NSButton(title: "Empty Recycle Bin via Finder", target: self, action: #selector(emptyFinder))
        emptyBtn.bezelStyle = .rounded

        let retryBtn = NSButton(title: "Retry", target: self, action: #selector(retry))
        retryBtn.bezelStyle = .rounded

        let buttons = NSStackView(views: [openBtn, emptyBtn, retryBtn])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView(views: [icon, title, msg, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(16, after: msg)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -24),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        Theme.content.setFill()
        bounds.fill()
    }

    @objc private func openSettings() { onOpenSettings?() }
    @objc private func emptyFinder() { onEmptyViaFinder?() }
    @objc private func retry() { onRetry?() }
}
