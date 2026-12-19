import AppKit

final class ExplorerWindow: NSWindow {
    weak var explorer: ExplorerWindowController?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let editingText = firstResponder is NSTextView
            // Ctrl+<key> behaves like Cmd+<key> (Windows muscle memory).
            if mods.contains(.control), !mods.contains(.command), let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty {
                if event.keyCode == 48 { // Ctrl+Tab
                    explorer?.cycleTab(mods.contains(.shift) ? -1 : 1)
                    return
                }
                if !editingText || "acvxzy".contains(chars) {
                    var newMods = mods
                    newMods.remove(.control)
                    newMods.insert(.command)
                    if let e = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: newMods, timestamp: event.timestamp,
                                                windowNumber: event.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                                isARepeat: event.isARepeat, keyCode: event.keyCode) {
                        if NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return }
                        if explorer?.activeTab?.handleKey(e) == true { return }
                    }
                }
            }
            if !editingText, explorer?.activeTab?.handleKey(event) == true { return }
            if editingText, explorer?.activeTab?.handleKeyWhileEditing(event) == true { return }
        }
        super.sendEvent(event)
    }
}

final class ExplorerWindowController: NSWindowController, NSWindowDelegate {
    private(set) var tabs: [TabController] = []
    private(set) var activeIndex = 0
    let strip = TabStripView()
    let container = NSView()
    private var activeConstraints: [NSLayoutConstraint] = []

    var activeTab: TabController? { tabs.indices.contains(activeIndex) ? tabs[activeIndex] : nil }

    init(location: Location) {
        let w = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = false
        w.minSize = NSSize(width: 640, height: 400)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.explorer = self
        w.delegate = self
        prefsObserver = NotificationCenter.default.addObserver(forName: .prefsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applyButtonStyle()
        }

        let root = ColorView(Theme.chrome)
        strip.owner = self
        strip.translatesAutoresizingMaskIntoConstraints = false
        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(strip)
        root.addSubview(container)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: root.topAnchor),
            strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            strip.heightAnchor.constraint(equalToConstant: 40),
            container.topAnchor.constraint(equalTo: strip.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        w.contentView = root
        addTab(location)
        if !w.setFrameUsingName("ExplorerWindow") { w.center() }
        w.setFrameAutosaveName("ExplorerWindow")
        applyButtonStyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    func addTab(_ loc: Location, activate: Bool = true, after: Int? = nil) {
        let t = TabController(location: loc)
        t.host = self
        let idx = after.map { $0 + 1 } ?? tabs.count
        tabs.insert(t, at: min(idx, tabs.count))
        if activate { self.activate(min(idx, tabs.count - 1)) } else { strip.reload() }
    }

    func activate(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        if let cur = activeTab, cur.view.superview != nil { cur.view.removeFromSuperview() }
        NSLayoutConstraint.deactivate(activeConstraints)
        activeIndex = i
        let v = tabs[i].view
        v.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(v)
        activeConstraints = [
            v.topAnchor.constraint(equalTo: container.topAnchor),
            v.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            v.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ]
        NSLayoutConstraint.activate(activeConstraints)
        strip.reload()
        tabs[i].didActivate()
        titleChanged()
    }

    func closeTab(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        if tabs.count == 1 { window?.performClose(nil); return }
        let t = tabs.remove(at: i)
        t.teardown()
        if t.view.superview != nil { t.view.removeFromSuperview() }
        let next = i < activeIndex ? activeIndex - 1 : (i == activeIndex ? min(i, tabs.count - 1) : activeIndex)
        activeIndex = -1
        activate(next)
    }

    func cycleTab(_ d: Int) {
        guard tabs.count > 1 else { return }
        activate((activeIndex + d + tabs.count) % tabs.count)
    }

    func moveTab(from: Int, to: Int) {
        guard from != to, tabs.indices.contains(from), tabs.indices.contains(to) else { return }
        let t = tabs.remove(at: from)
        tabs.insert(t, at: to)
        activeIndex = tabs.firstIndex { $0 === activeTab } ?? to
        if from == activeIndex || to == activeIndex { activeIndex = to }
        strip.reload()
    }

    func titleChanged() {
        window?.title = activeTab?.location.title ?? "Explorer"
        strip.reload()
    }

    func windowWillClose(_ notification: Notification) {
        tabs.forEach { $0.teardown() }
        (NSApp.delegate as? AppDelegate)?.windowClosed(self)
    }
    func windowDidResize(_ notification: Notification) { strip.needsLayout = true; strip.maxBtn.needsDisplay = true; positionTrafficLights() }
    func windowDidExitFullScreen(_ notification: Notification) { positionTrafficLights() }
    func windowDidEnterFullScreen(_ notification: Notification) { positionTrafficLights() }

    private var prefsObserver: NSObjectProtocol?
    private var appliedMacButtons: Bool?

    /// Windows caption buttons on the right, or the macOS traffic lights on the left.
    func applyButtonStyle() {
        let mac = Prefs.macWindowButtons
        guard mac != appliedMacButtons, let w = window else { return }
        appliedMacButtons = mac
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = !mac }
        for b in [strip.minBtn, strip.maxBtn, strip.closeBtn] { b.isHidden = mac }
        strip.needsLayout = true
        positionTrafficLights()
    }

    /// Centres the traffic lights vertically on the (taller than usual) tab strip.
    func positionTrafficLights() {
        guard Prefs.macWindowButtons, let w = window, !w.styleMask.contains(.fullScreen) else { return }
        guard let close = w.standardWindowButton(.closeButton), let container = close.superview else { return }
        let stripCenterFromTop: CGFloat = 23
        var x: CGFloat = 14
        for t in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = w.standardWindowButton(t) else { continue }
            let h = b.frame.height
            // titlebar coordinates are not flipped: y measured from the bottom of the button's superview
            let y = container.frame.height - stripCenterFromTop - h / 2
            b.setFrameOrigin(NSPoint(x: x, y: y))
            x += b.frame.width + 6
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { strip.needsDisplay = true; positionTrafficLights() }
    func windowDidResignKey(_ notification: Notification) { positionTrafficLights() }
    func windowDidDeminiaturize(_ notification: Notification) { positionTrafficLights() }

    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let t = activeTab, t.responds(to: action) { return t }
        return super.supplementalTarget(forAction: action, sender: sender)
    }

    @objc func newTab(_ sender: Any?) {
        addTab(.home, after: activeIndex)
    }
    @objc func closeActiveTab(_ sender: Any?) { closeTab(activeIndex) }
    @objc func nextTab(_ sender: Any?) { cycleTab(1) }
    @objc func previousTab(_ sender: Any?) { cycleTab(-1) }
}

// MARK: - Tab strip

final class TabStripView: NSView {
    weak var owner: ExplorerWindowController?
    private var tabViews: [TabItemView] = []
    let plus = HoverButton(symbol: "plus", size: 13, tooltip: "Add new tab")
    let minBtn = CaptionButton(kind: .minimize)
    let maxBtn = CaptionButton(kind: .maximize)
    let closeBtn = CaptionButton(kind: .close)

    override init(frame: NSRect) {
        super.init(frame: frame)
        plus.translatesAutoresizingMaskIntoConstraints = true
        plus.action = { [weak self] in
            guard let o = self?.owner else { return }
            o.addTab(.home)
        }
        addSubview(plus)
        for b in [minBtn, maxBtn, closeBtn] { addSubview(b) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func reload() {
        guard let o = owner else { return }
        while tabViews.count < o.tabs.count {
            let tv = TabItemView()
            tv.strip = self
            addSubview(tv, positioned: .below, relativeTo: plus)
            tabViews.append(tv)
        }
        while tabViews.count > o.tabs.count { tabViews.removeLast().removeFromSuperview() }
        for (i, t) in o.tabs.enumerated() {
            tabViews[i].index = i
            tabViews[i].title = t.location.title
            tabViews[i].icon = t.tabIcon
            tabViews[i].isActive = i == o.activeIndex
            tabViews[i].needsDisplay = true
        }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let capW: CGFloat = 46
        closeBtn.frame = NSRect(x: bounds.width - capW, y: 0, width: capW, height: 32)
        maxBtn.frame = NSRect(x: bounds.width - capW * 2, y: 0, width: capW, height: 32)
        minBtn.frame = NSRect(x: bounds.width - capW * 3, y: 0, width: capW, height: 32)
        let mac = Prefs.macWindowButtons
        let left: CGFloat = mac ? 84 : 8
        let avail = bounds.width - left - (mac ? 0 : capW * 3) - 36 - 48
        let n = CGFloat(max(1, tabViews.count))
        let tw = max(56, min(240, avail / n))
        var x = left
        for tv in tabViews {
            tv.frame = NSRect(x: x, y: 6, width: tw, height: h - 6)
            x += tw
        }
        plus.frame = NSRect(x: x + 4, y: 8, width: 30, height: 28)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.tabStrip.setFill()
        bounds.fill()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            // Windows style: maximise. Mac style: follow System Settings (Desktop & Dock → double-click a title bar).
            let action = Prefs.macWindowButtons ? (UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize") : "Maximize"
            switch action {
            case "Minimize": window?.miniaturize(nil)
            case "None": break
            default: window?.zoom(nil)
            }
            return
        }
        window?.performDrag(with: event)
    }

    func tabClicked(_ i: Int) { owner?.activate(i) }
    func tabClose(_ i: Int) { owner?.closeTab(i) }
    func tabDragged(_ i: Int, toX x: CGFloat) {
        guard let o = owner, let tv = tabViews.first else { return }
        let w = tv.frame.width
        let target = max(0, min(o.tabs.count - 1, Int((x - 8) / w)))
        if target != i { o.moveTab(from: i, to: target) }
    }
    func tabMenu(_ i: Int) -> NSMenu {
        let m = NSMenu.make()
        m.add("New tab", "plus") { [weak self] in self?.owner?.addTab(.home, after: i) }
        m.add("Duplicate tab", "plus.square.on.square") { [weak self] in
            guard let o = self?.owner else { return }
            o.addTab(o.tabs[i].location, after: i)
        }
        m.add("Move tab to new window", "macwindow.badge.plus") { [weak self] in
            guard let o = self?.owner else { return }
            let loc = o.tabs[i].location
            (NSApp.delegate as? AppDelegate)?.newWindow(loc)
            o.closeTab(i)
        }
        m.sep()
        m.add("Close tab", "xmark") { [weak self] in self?.owner?.closeTab(i) }
        m.add("Close other tabs", enabled: (owner?.tabs.count ?? 0) > 1) { [weak self] in
            guard let o = self?.owner else { return }
            for j in (0..<o.tabs.count).reversed() where j != i { o.closeTab(j) }
        }
        m.add("Close tabs to the right", enabled: i < (owner?.tabs.count ?? 0) - 1) { [weak self] in
            guard let o = self?.owner else { return }
            for j in ((i + 1)..<o.tabs.count).reversed() { o.closeTab(j) }
        }
        return m
    }
}

final class TabItemView: NSView {
    weak var strip: TabStripView?
    var index = 0
    var title = ""
    var icon: NSImage?
    var isActive = false
    private var hovering = false
    private var hoverClose = false
    private var dragStart: NSPoint?
    private var dragging = false

    override var isFlipped: Bool { true }
    private var closeRect: NSRect { NSRect(x: bounds.width - 30, y: (bounds.height - 22) / 2 - 1, width: 22, height: 22) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; hoverClose = false; needsDisplay = true }
    override func mouseMoved(with event: NSEvent) {
        let h = closeRect.contains(convert(event.locationInWindow, from: nil))
        if h != hoverClose { hoverClose = h; needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if closeRect.contains(p) { return }
        dragStart = event.locationInWindow
        dragging = false
        strip?.tabClicked(index)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let s = dragStart else { return }
        if abs(event.locationInWindow.x - s.x) > 6 || dragging {
            dragging = true
            if let sv = strip { strip?.tabDragged(index, toX: sv.convert(event.locationInWindow, from: nil).x) }
        }
    }
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if dragStart == nil && closeRect.contains(p) { strip?.tabClose(index) }
        if dragStart != nil && !dragging && closeRect.contains(p) { strip?.tabClose(index) }
        dragStart = nil
        dragging = false
    }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { strip?.tabClose(index) } }
    override func menu(for event: NSEvent) -> NSMenu? { strip?.tabMenu(index) }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        if isActive {
            let path = NSBezierPath()
            let rad: CGFloat = 8
            path.move(to: NSPoint(x: -6, y: r.maxY))
            path.curve(to: NSPoint(x: 0, y: r.maxY - 6), controlPoint1: NSPoint(x: -1, y: r.maxY), controlPoint2: NSPoint(x: 0, y: r.maxY - 1))
            path.line(to: NSPoint(x: 0, y: rad))
            path.curve(to: NSPoint(x: rad, y: 0), controlPoint1: NSPoint(x: 0, y: 0), controlPoint2: NSPoint(x: 0, y: 0))
            path.line(to: NSPoint(x: r.maxX - rad, y: 0))
            path.curve(to: NSPoint(x: r.maxX, y: rad), controlPoint1: NSPoint(x: r.maxX, y: 0), controlPoint2: NSPoint(x: r.maxX, y: 0))
            path.line(to: NSPoint(x: r.maxX, y: r.maxY - 6))
            path.curve(to: NSPoint(x: r.maxX + 6, y: r.maxY), controlPoint1: NSPoint(x: r.maxX, y: r.maxY - 1), controlPoint2: NSPoint(x: r.maxX + 1, y: r.maxY))
            path.close()
            Theme.chrome.setFill()
            path.fill()
        } else {
            if hovering {
                Theme.buttonHover.setFill()
                NSBezierPath(roundedRect: NSRect(x: 2, y: 2, width: r.width - 4, height: r.height - 8), xRadius: 6, yRadius: 6).fill()
            }
            Theme.separator.setFill()
            NSRect(x: r.maxX - 1, y: 10, width: 1, height: r.height - 20).fill()
        }
        let showClose = r.width > 90 || isActive
        if let icon {
            icon.draw(in: NSRect(x: 12, y: (r.height - 16) / 2 - 1, width: 16, height: 16), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let a: [NSAttributedString.Key: Any] = [.font: Theme.font, .foregroundColor: Theme.text,
                                                .paragraphStyle: { let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail; return p }()]
        let tx: CGFloat = 36
        let tw = r.width - tx - (showClose ? 34 : 8)
        (title as NSString).draw(in: NSRect(x: tx, y: (r.height - 16) / 2 - 1, width: max(0, tw), height: 16), withAttributes: a)
        if showClose {
            let cr = closeRect
            if hoverClose {
                Theme.buttonHover.setFill()
                NSBezierPath(roundedRect: cr, xRadius: 4, yRadius: 4).fill()
            }
            Theme.text.setStroke()
            let x = NSBezierPath(); x.lineWidth = 1
            let c = NSPoint(x: cr.midX, y: cr.midY), d: CGFloat = 4.5
            x.move(to: NSPoint(x: c.x - d, y: c.y - d)); x.line(to: NSPoint(x: c.x + d, y: c.y + d))
            x.move(to: NSPoint(x: c.x - d, y: c.y + d)); x.line(to: NSPoint(x: c.x + d, y: c.y - d))
            x.stroke()
        }
    }
}

/// Windows-style caption buttons (minimise / maximise / close).
final class CaptionButton: NSView {
    enum Kind { case minimize, maximize, close }
    let kind: Kind
    private var hovering = false
    private var pressed = false

    init(kind: Kind) { self.kind = kind; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { pressed = true; needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        pressed = false; needsDisplay = true
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        switch kind {
        case .minimize: window?.miniaturize(nil)
        case .maximize: window?.zoom(nil)
        case .close: window?.performClose(nil)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        var fg = (window?.isKeyWindow ?? true) ? Theme.text : Theme.secondaryText
        if hovering || pressed {
            if kind == .close {
                NSColor(hex: pressed ? 0xC84031 : 0xC42B1C).setFill(); bounds.fill()
                fg = .white
            } else {
                (pressed ? Theme.buttonPressed : Theme.buttonHover).setFill(); bounds.fill()
            }
        }
        fg.setStroke()
        let c = NSPoint(x: bounds.midX.rounded() + 0.5, y: bounds.midY.rounded() + 0.5)
        let p = NSBezierPath(); p.lineWidth = 1
        switch kind {
        case .minimize:
            p.move(to: NSPoint(x: c.x - 5, y: c.y)); p.line(to: NSPoint(x: c.x + 5, y: c.y))
        case .maximize:
            if window?.isZoomed == true {
                p.appendRoundedRect(NSRect(x: c.x - 5, y: c.y - 3, width: 8, height: 8), xRadius: 1, yRadius: 1)
                p.move(to: NSPoint(x: c.x - 3, y: c.y - 5)); p.line(to: NSPoint(x: c.x + 5, y: c.y - 5)); p.line(to: NSPoint(x: c.x + 5, y: c.y + 3))
            } else {
                p.appendRoundedRect(NSRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10), xRadius: 1.5, yRadius: 1.5)
            }
        case .close:
            p.move(to: NSPoint(x: c.x - 5, y: c.y - 5)); p.line(to: NSPoint(x: c.x + 5, y: c.y + 5))
            p.move(to: NSPoint(x: c.x - 5, y: c.y + 5)); p.line(to: NSPoint(x: c.x + 5, y: c.y - 5))
        }
        p.stroke()
    }
}
