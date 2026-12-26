import AppKit

protocol AddressBarDelegate: AnyObject {
    func addressNavigate(_ loc: Location)
    func addressSubmit(_ text: String)
    func addressEditText() -> String
}

/// Breadcrumb address bar ("This PC > Macintosh HD > Users > me") that turns into a text field when clicked.
final class AddressBar: NSView, NSTextFieldDelegate {
    weak var delegate: AddressBarDelegate?
    private let field = NSTextField()
    private var crumbs: [NSView] = []
    private var segments: [(String, Location)] = []
    private let iconView = NSImageView()
    private(set) var editing = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Theme.font
        field.delegate = self
        field.isHidden = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        addSubview(field)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
        Theme.fieldBG.setFill(); p.fill()
        (editing ? Theme.accent : Theme.fieldBorder).setStroke(); p.lineWidth = 1; p.stroke()
        if editing {
            Theme.accent.setFill()
            NSRect(x: 4, y: bounds.height - 2, width: bounds.width - 8, height: 2).fill()
        }
    }

    func set(location: Location, icon: NSImage?) {
        iconView.image = icon
        segments = AddressBar.segments(for: location)
        rebuildCrumbs()
        if editing { endEditing() }
    }

    static func segments(for loc: Location) -> [(String, Location)] {
        switch loc {
        case .home: return [("Home", .home)]
        case .thisPC: return [("This PC", .thisPC)]
        case .trash: return [("Recycle Bin", .trash)]
        case .search(let u, _):
            var s = segments(for: .folder(u))
            s.append(("Search Results", loc))
            return s
        case .folder(let u):
            var segs: [(String, Location)] = [("This PC", .thisPC)]
            let path = u.standardizedFileURL.path
            // find containing volume
            var volume = URL(fileURLWithPath: "/")
            for v in NavPane.volumes() where v.path != "/" && (path == v.path || path.hasPrefix(v.path + "/")) { volume = v }
            segs.append((FileItem.displayName(for: volume), .folder(volume)))
            let rest = path == volume.path ? [] : String(path.dropFirst(volume.path == "/" ? 1 : volume.path.count + 1)).split(separator: "/").map(String.init)
            var cur = volume
            for c in rest {
                cur = cur.appendingPathComponent(c)
                segs.append((c, .folder(cur)))
            }
            return segs
        }
    }

    private func rebuildCrumbs() {
        crumbs.forEach { $0.removeFromSuperview() }
        crumbs = []
        for (i, s) in segments.enumerated() {
            let chevron = HoverButton(symbol: "chevron.right", size: 8)
            chevron.translatesAutoresizingMaskIntoConstraints = true
            chevron.cornerRadius = 3
            let parentLoc: Location? = i == 0 ? nil : segments[i - 1].1
            chevron.menuProvider = { [weak self] in self?.childMenu(after: parentLoc) }
            if i > 0 || true { addSubview(chevron); crumbs.append(chevron) }
            let b = HoverButton(title: s.0)
            b.translatesAutoresizingMaskIntoConstraints = true
            b.cornerRadius = 3
            let loc = s.1
            b.action = { [weak self] in self?.delegate?.addressNavigate(loc) }
            addSubview(b)
            crumbs.append(b)
        }
        needsLayout = true
    }

    private func childMenu(after loc: Location?) -> NSMenu {
        let m = NSMenu.make()
        guard let loc else {
            m.add("Home", "house") { [weak self] in self?.delegate?.addressNavigate(.home) }
            m.add("This PC", "desktopcomputer") { [weak self] in self?.delegate?.addressNavigate(.thisPC) }
            m.add("Recycle Bin", "trash") { [weak self] in self?.delegate?.addressNavigate(.trash) }
            m.sep()
            for p in Prefs.pinned {
                let u = URL(fileURLWithPath: p)
                let i = m.add(u.lastPathComponent) { [weak self] in self?.delegate?.addressNavigate(.folder(u)) }
                i.image = Icons.special(for: u)
            }
            return m
        }
        var children: [(String, URL)] = []
        switch loc {
        case .thisPC:
            children = (NavPane.userFolders + NavPane.volumes()).map { (FileItem.displayName(for: $0), $0) }
        case .folder(let u):
            children = ((try? FileItem.list(u, showHidden: Prefs.showHidden)) ?? []).filter(\.isFolder)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { ($0.name, $0.url) }
        default: break
        }
        if children.isEmpty { m.add("(empty)", enabled: false, nil) }
        for (n, u) in children.prefix(300) {
            let i = m.add(n) { [weak self] in self?.delegate?.addressNavigate(.folder(u)) }
            i.image = Icons.special(for: u, size: 16)
            if i.image?.size.width ?? 0 > 16 { i.image?.size = NSSize(width: 16, height: 16) }
        }
        return m
    }

    override func layout() {
        super.layout()
        iconView.frame = NSRect(x: 8, y: (bounds.height - 16) / 2, width: 16, height: 16)
        field.frame = NSRect(x: 30, y: (bounds.height - 17) / 2, width: bounds.width - 36, height: 17)
        // Lay out crumbs from the right so the deepest folders stay visible.
        let h: CGFloat = bounds.height - 6
        var widths = crumbs.map { $0.intrinsicContentSize.width }
        for (i, c) in crumbs.enumerated() where c is HoverButton && (c as! HoverButton).title.isEmpty { widths[i] = 18 }
        let avail = bounds.width - 30 - 30
        var start = 0
        var total = widths.reduce(0, +)
        while total > avail && start < crumbs.count - 2 { total -= widths[start]; start += 1 }
        var x: CGFloat = 28
        for (i, c) in crumbs.enumerated() {
            if i < start || editing { c.isHidden = true; continue }
            c.isHidden = false
            c.frame = NSRect(x: x, y: 3, width: widths[i], height: h)
            x += widths[i]
        }
    }

    // Editing

    override func mouseDown(with event: NSEvent) { beginEditing() }

    func beginEditing() {
        editing = true
        field.stringValue = delegate?.addressEditText() ?? ""
        field.isHidden = false
        iconView.isHidden = false
        needsLayout = true
        needsDisplay = true
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func endEditing() {
        editing = false
        field.isHidden = true
        needsLayout = true
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        let movement = (obj.userInfo?["NSTextMovement"] as? Int) ?? 0
        let text = field.stringValue
        endEditing()
        if movement == NSTextMovement.return.rawValue { delegate?.addressSubmit(text) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            endEditing()
            window?.makeFirstResponder(nil)
            return true
        }
        return false
    }
}
