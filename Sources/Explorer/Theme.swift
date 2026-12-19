import AppKit

extension NSColor {
    convenience init(hex: Int, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }

    /// A light/dark adaptive colour.
    static func dyn(_ light: Int, _ dark: Int, la: CGFloat = 1, da: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { ap in
            ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(hex: dark, alpha: da)
                : NSColor(hex: light, alpha: la)
        }
    }
}

/// Windows 11-ish palette.
enum Theme {
    static let tabStrip = NSColor.dyn(0xE6EBF1, 0x1C1C1C)
    static let chrome = NSColor.dyn(0xF9FAFC, 0x2B2B2B)
    static let content = NSColor.dyn(0xFFFFFF, 0x1F1F1F)
    static let separator = NSColor.dyn(0xE3E3E3, 0x3B3B3B)
    static let hover = NSColor.dyn(0xE5F3FF, 0x2D2D2D)
    static let selection = NSColor.dyn(0xCCE8FF, 0x38495C)
    static let selectionInactive = NSColor.dyn(0xD9D9D9, 0x3A3A3A)
    static let buttonHover = NSColor.dyn(0x000000, 0xFFFFFF, la: 0.055, da: 0.08)
    static let buttonPressed = NSColor.dyn(0x000000, 0xFFFFFF, la: 0.10, da: 0.05)
    static let text = NSColor.dyn(0x1B1B1B, 0xF3F3F3)
    static let secondaryText = NSColor.dyn(0x5F5F5F, 0xA8A8A8)
    static let disabledText = NSColor.dyn(0xA0A0A0, 0x6A6A6A)
    static let accent = NSColor.dyn(0x005FB8, 0x60CDFF)
    static let fieldBG = NSColor.dyn(0xFFFFFF, 0x2D2D2D)
    static let fieldBorder = NSColor.dyn(0xDCDCDC, 0x3F3F3F)
    static let capacityBar = NSColor.dyn(0x26A0DA, 0x26A0DA)
    static let capacityBarFull = NSColor.dyn(0xDA2626, 0xDA2626)
    static let capacityTrack = NSColor.dyn(0xE6E6E6, 0x3A3A3A)

    static let font = NSFont.systemFont(ofSize: 12)
    static let fontMedium = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let fontSmall = NSFont.systemFont(ofSize: 11)
    static let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    static func symbol(_ name: String, size: CGFloat = 14, weight: NSFont.Weight = .regular,
                       color: NSColor? = nil) -> NSImage? {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        var cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        if let color { cfg = cfg.applying(NSImage.SymbolConfiguration(hierarchicalColor: color)) }
        return img.withSymbolConfiguration(cfg) ?? img
    }

    static func menuSymbol(_ name: String, color: NSColor? = nil) -> NSImage? {
        symbol(name, size: 13, color: color)
    }

    static func label(_ s: String, font: NSFont = Theme.font, color: NSColor = Theme.text) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = font
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }
}

// MARK: - Icons

enum Icons {
    private static var folderCache: [Int: NSImage] = [:]

    /// A Windows 11 style yellow folder icon, resolution independent.
    static func folder(_ size: CGFloat = 64) -> NSImage {
        let key = Int(size)
        if let c = folderCache[key] { return c }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            drawFolder(in: r)
            return true
        }
        folderCache[key] = img
        return img
    }

    static func drawFolder(in r: NSRect) {
        let w = r.width, h = r.height
        let x0 = r.minX + w * 0.04, x1 = r.maxX - w * 0.04
        let yb = r.minY + h * 0.13
        let yt = r.minY + h * 0.86
        let rad = max(0.8, w * 0.05)
        let tabW = w * 0.36, tabH = h * 0.09

        let back = NSBezierPath()
        back.move(to: NSPoint(x: x0, y: yb + rad))
        back.line(to: NSPoint(x: x0, y: yt - rad))
        back.curve(to: NSPoint(x: x0 + rad, y: yt), controlPoint1: NSPoint(x: x0, y: yt), controlPoint2: NSPoint(x: x0, y: yt))
        back.line(to: NSPoint(x: x0 + tabW - w * 0.03, y: yt))
        back.line(to: NSPoint(x: x0 + tabW + w * 0.05, y: yt - tabH))
        back.line(to: NSPoint(x: x1 - rad, y: yt - tabH))
        back.curve(to: NSPoint(x: x1, y: yt - tabH - rad), controlPoint1: NSPoint(x: x1, y: yt - tabH), controlPoint2: NSPoint(x: x1, y: yt - tabH))
        back.line(to: NSPoint(x: x1, y: yb + rad))
        back.curve(to: NSPoint(x: x1 - rad, y: yb), controlPoint1: NSPoint(x: x1, y: yb), controlPoint2: NSPoint(x: x1, y: yb))
        back.line(to: NSPoint(x: x0 + rad, y: yb))
        back.curve(to: NSPoint(x: x0, y: yb + rad), controlPoint1: NSPoint(x: x0, y: yb), controlPoint2: NSPoint(x: x0, y: yb))
        back.close()
        NSColor(hex: 0xE0A22A).setFill()
        back.fill()

        // Paper sheet peeking out
        if w >= 32 {
            let paper = NSBezierPath(rect: NSRect(x: x0 + w * 0.08, y: yb + h * 0.1, width: (x1 - x0) - w * 0.16, height: (yt - tabH - h * 0.03) - (yb + h * 0.1)))
            NSColor(hex: 0xFFFFFF, alpha: 0.95).setFill()
            paper.fill()
        }

        let frontTop = yt - tabH - h * 0.075
        let front = NSBezierPath(roundedRect: NSRect(x: x0, y: yb, width: x1 - x0, height: frontTop - yb), xRadius: rad, yRadius: rad)
        NSGradient(starting: NSColor(hex: 0xFFDA6B), ending: NSColor(hex: 0xF6BE3A))!.draw(in: front, angle: -90)
        if w >= 24 {
            NSColor(hex: 0xFFE9A6).setStroke()
            let hl = NSBezierPath()
            hl.move(to: NSPoint(x: x0 + rad, y: frontTop - 0.5))
            hl.line(to: NSPoint(x: x1 - rad, y: frontTop - 0.5))
            hl.lineWidth = max(0.5, w / 64)
            hl.stroke()
        }
    }

    // Special folder glyphs (used in the navigation pane / This PC)
    static func special(for url: URL, size: CGFloat = 16) -> NSImage {
        let p = url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func sym(_ n: String, _ c: Int) -> NSImage { Theme.symbol(n, size: size * 0.85, color: NSColor(hex: c)) ?? folder(size) }
        switch p {
        case home: return sym("house.fill", 0x3B82C4)
        case home + "/Desktop": return sym("menubar.dock.rectangle", 0x2A8AD4)
        case home + "/Downloads": return sym("arrow.down.circle.fill", 0x1E9E5A)
        case home + "/Documents": return sym("doc.text.fill", 0x5B7DA8)
        case home + "/Pictures": return sym("photo.fill", 0x2D8CD7)
        case home + "/Music": return sym("music.note", 0xE0662C)
        case home + "/Movies": return sym("film.fill", 0x8A4FD1)
        case "/": return sym("internaldrive.fill", 0x707070)
        default:
            if p.hasPrefix("/Volumes/"), url.pathComponents.count == 3 { return sym("externaldrive.fill", 0x707070) }
            return folder(size)
        }
    }

    // MARK: TortoiseGit-like overlay badges

    static func badgeColor(_ s: GitStatus) -> NSColor {
        switch s {
        case .normal: return NSColor(hex: 0x1E9E3E)
        case .modified: return NSColor(hex: 0xD13438)
        case .deleted: return NSColor(hex: 0xD13438)
        case .conflicted: return NSColor(hex: 0xF29B11)
        case .added: return NSColor(hex: 0x0078D4)
        case .unversioned: return NSColor(hex: 0x6E86A8)
        case .ignored: return NSColor(hex: 0x9A9A9A)
        }
    }

    static func drawBadge(_ s: GitStatus, in rect: NSRect) {
        let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
        badgeColor(s).setFill()
        circle.fill()
        NSColor.white.setStroke()
        circle.lineWidth = max(1, rect.width * 0.09)
        circle.stroke()

        let u = rect.width
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: rect.minX + x * u, y: rect.minY + y * u) }
        let g = NSBezierPath()
        g.lineWidth = max(1.2, u * 0.13)
        g.lineCapStyle = .round
        g.lineJoinStyle = .round
        NSColor.white.setStroke()
        NSColor.white.setFill()
        switch s {
        case .normal:
            g.move(to: p(0.28, 0.52)); g.line(to: p(0.44, 0.34)); g.line(to: p(0.73, 0.67))
        case .modified, .conflicted:
            g.move(to: p(0.5, 0.72)); g.line(to: p(0.5, 0.47))
            g.stroke()
            let d = u * 0.13
            NSBezierPath(ovalIn: NSRect(x: rect.minX + 0.5 * u - d / 2, y: rect.minY + 0.29 * u - d / 2, width: d, height: d)).fill()
            return
        case .added:
            g.move(to: p(0.28, 0.5)); g.line(to: p(0.72, 0.5))
            g.move(to: p(0.5, 0.28)); g.line(to: p(0.5, 0.72))
        case .deleted:
            g.move(to: p(0.33, 0.33)); g.line(to: p(0.67, 0.67))
            g.move(to: p(0.33, 0.67)); g.line(to: p(0.67, 0.33))
        case .ignored:
            g.move(to: p(0.3, 0.5)); g.line(to: p(0.7, 0.5))
        case .unversioned:
            let f = NSFont.systemFont(ofSize: u * 0.7, weight: .heavy)
            let a = NSAttributedString(string: "?", attributes: [.font: f, .foregroundColor: NSColor.white])
            let sz = a.size()
            a.draw(at: NSPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2))
            return
        }
        g.stroke()
    }
}

/// Image view that draws an icon / thumbnail with an optional git overlay badge (bottom-left, like TortoiseGit).
final class IconBadgeView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var status: GitStatus? { didSet { if oldValue != status { needsDisplay = true } } }
    var dimmed = false { didSet { if oldValue != dimmed { needsDisplay = true } } }
    var isShortcut = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        let b = bounds
        var r = b
        let s = image.size
        if s.width > 0, s.height > 0 {
            let scale = min(b.width / s.width, b.height / s.height)
            let w = s.width * scale, h = s.height * scale
            r = NSRect(x: b.midX - w / 2, y: b.minY + (b.height - h) / 2, width: w, height: h)
        }
        image.draw(in: r, from: .zero, operation: .sourceOver, fraction: dimmed ? 0.45 : 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        let side = min(b.width, b.height)
        if isShortcut {
            let a = max(7, side * 0.34)
            let rr = NSRect(x: b.minX, y: b.minY, width: a, height: a)
            NSColor.white.setFill(); NSBezierPath(rect: rr).fill()
            NSColor(hex: 0x1E5AA8).setStroke()
            let p = NSBezierPath(); p.lineWidth = max(1, a * 0.12)
            p.move(to: NSPoint(x: rr.minX + a * 0.25, y: rr.minY + a * 0.25))
            p.line(to: NSPoint(x: rr.maxX - a * 0.25, y: rr.maxY - a * 0.25))
            p.move(to: NSPoint(x: rr.maxX - a * 0.6, y: rr.maxY - a * 0.25))
            p.line(to: NSPoint(x: rr.maxX - a * 0.25, y: rr.maxY - a * 0.25))
            p.line(to: NSPoint(x: rr.maxX - a * 0.25, y: rr.maxY - a * 0.6))
            p.stroke()
        }
        if let st = status {
            let bs: CGFloat = side <= 20 ? 10 : min(36, side * 0.4)
            // anchor to the drawn image's bottom-left
            let ox = max(b.minX, r.minX - (side <= 20 ? 2 : 0))
            let oy = max(b.minY, r.minY - (side <= 20 ? 2 : 0))
            Icons.drawBadge(st, in: NSRect(x: ox, y: oy, width: bs, height: bs))
        }
    }
}

/// Flat button with hover highlight, used throughout the chrome.
class HoverButton: NSView {
    var image: NSImage? { didSet { needsDisplay = true; invalidateIntrinsicContentSize() } }
    var title: String = "" { didSet { needsDisplay = true; invalidateIntrinsicContentSize() } }
    var showsChevron = false { didSet { invalidateIntrinsicContentSize() } }
    var isEnabled = true { didSet { needsDisplay = true } }
    var isToggled = false { didSet { needsDisplay = true } }
    var action: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var fixedSize: NSSize?
    var cornerRadius: CGFloat = 4
    var font = Theme.font
    private var hovering = false
    private var pressed = false

    init(symbol: String? = nil, title: String = "", size: CGFloat = 15, tooltip: String? = nil, action: (() -> Void)? = nil) {
        super.init(frame: .zero)
        if let symbol { image = Theme.symbol(symbol, size: size) }
        self.title = title
        self.action = action
        toolTip = tooltip
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        if let fixedSize { return fixedSize }
        var w: CGFloat = 10
        if image != nil { w += 18 }
        if !title.isEmpty {
            w += (title as NSString).size(withAttributes: [.font: font]).width + (image != nil ? 6 : 0)
        }
        if showsChevron { w += 14 }
        return NSSize(width: max(32, w + 6), height: 32)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true; needsDisplay = true
        if let menuProvider, let m = menuProvider() {
            pressed = false; needsDisplay = true
            m.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
            hovering = false; needsDisplay = true
            return
        }
    }
    override func mouseUp(with event: NSEvent) {
        guard isEnabled, pressed else { return }
        pressed = false; needsDisplay = true
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        if isEnabled && (hovering || pressed || isToggled) {
            (pressed ? Theme.buttonPressed : Theme.buttonHover).setFill()
            NSBezierPath(roundedRect: r, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        let fg = isEnabled ? Theme.text : Theme.disabledText
        var x: CGFloat = 8
        let titleW = title.isEmpty ? 0 : (title as NSString).size(withAttributes: [.font: font]).width
        let contentW = (image != nil ? 18 : 0) + (title.isEmpty ? 0 : titleW + (image != nil ? 6 : 0)) + (showsChevron ? 14 : 0)
        x = max(4, (bounds.width - contentW) / 2)
        if let image {
            let tinted = image.tinted(fg)
            let s = tinted.size
            let ir = NSRect(x: x + (18 - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
            tinted.draw(in: ir, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += 18 + (title.isEmpty ? 0 : 6)
        }
        if !title.isEmpty {
            let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
            let h = (title as NSString).size(withAttributes: a).height
            (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - h) / 2), withAttributes: a)
            x += titleW
        }
        if showsChevron, let c = Theme.symbol("chevron.down", size: 8, weight: .semibold)?.tinted(fg) {
            c.draw(in: NSRect(x: x + 5, y: (bounds.height - c.size.height) / 2, width: c.size.width, height: c.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

extension NSImage {
    /// Returns a copy tinted with the given colour if it is a template image; otherwise self.
    func tinted(_ color: NSColor) -> NSImage {
        guard isTemplate else { return self }
        let img = NSImage(size: size, flipped: false) { r in
            self.draw(in: r)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
        return img
    }
}

/// Simple coloured background view.
class ColorView: NSView {
    var color: NSColor { didSet { needsDisplay = true } }
    var bottomBorder: NSColor?
    var topBorder: NSColor?
    var rightBorder: NSColor?
    init(_ color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill(); bounds.fill()
        if let b = bottomBorder { b.setFill(); NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill() }
        if let b = topBorder { b.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
        if let b = rightBorder { b.setFill(); NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill() }
    }
}

/// NSMenuItem with a closure.
final class ActionMenuItem: NSMenuItem {
    private var handler: (() -> Void)?
    init(_ title: String, symbol: String? = nil, color: NSColor? = nil, key: String = "", enabled: Bool = true, handler: (() -> Void)?) {
        self.handler = handler
        super.init(title: title, action: handler == nil ? nil : #selector(fire), keyEquivalent: key)
        target = self
        isEnabled = enabled && handler != nil
        if let symbol { image = Theme.menuSymbol(symbol, color: color) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler?() }
}

extension NSMenu {
    @discardableResult
    func add(_ title: String, _ symbol: String? = nil, color: NSColor? = nil, key: String = "", enabled: Bool = true, state: Bool = false, _ handler: (() -> Void)?) -> NSMenuItem {
        let i = ActionMenuItem(title, symbol: symbol, color: color, key: key, enabled: enabled, handler: handler)
        i.state = state ? .on : .off
        addItem(i)
        return i
    }
    func sub(_ title: String, _ symbol: String? = nil, color: NSColor? = nil) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let symbol { item.image = Theme.menuSymbol(symbol, color: color) }
        let m = NSMenu(title: title)
        m.autoenablesItems = false
        item.submenu = m
        addItem(item)
        return m
    }
    func sep() {
        if let last = items.last, !last.isSeparatorItem { addItem(.separator()) }
    }
    static func make() -> NSMenu { let m = NSMenu(); m.autoenablesItems = false; return m }
}
