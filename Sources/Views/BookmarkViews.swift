import Cocoa
import WebKit
import UniformTypeIdentifiers

// MARK: - Drag payloads
enum BookmarkPasteboard {
    static let type = NSPasteboard.PasteboardType("com.company.onyx.bookmark-id")
    static let urlName = NSPasteboard.PasteboardType("public.url-name")

    enum Payload {
        case existing(String)
        case links([(title: String, url: String)])
    }

    static func webURL(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains("\n"), let u = URL(string: t), let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = u.host, !host.isEmpty else { return nil }
        return u
    }

    /// An Onyx bookmark being moved, or web links dragged in from a page or the address bar.
    static func read(_ pb: NSPasteboard) -> Payload? {
        if let id = pb.string(forType: type) { return .existing(id) }
        var urls: [URL] = []
        if let objs = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            urls = objs.filter { ($0.scheme == "http" || $0.scheme == "https") && ($0.host?.isEmpty == false) }
        }
        if urls.isEmpty, let text = pb.string(forType: .string), let u = webURL(text) { urls = [u] }
        guard !urls.isEmpty else { return nil }
        let name = pb.string(forType: urlName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .links(urls.map { (name.isEmpty || urls.count > 1 ? ($0.host ?? $0.absoluteString) : name, $0.absoluteString) })
    }
}

// MARK: - Bookmark item (bar button, folder, or the overflow button)
class BookmarkButton: NSControl, NSDraggingSource {
    typealias M = BookmarkBarMetrics
    static let labelFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    let bookmark: BookmarkItem
    let shortcut: String
    /// Natural width of the title at 12 pt (what the layout plan measures).
    let labelWidth: CGFloat
    private(set) var presentation: BookmarkPresentation = .full
    private var trackingArea: NSTrackingArea?
    public private(set) var isHovered = false
    private var isPressed = false
    private var mouseDownEvent: NSEvent?
    private var didDrag = false

    /// Set for the overflow button, which is a folder-like item with its own symbol and no chevron.
    var customSymbol: String?

    var isActive = false {
        didSet {
            if bookmark.isFolder && isActive { isActive = false; return }
            if oldValue != isActive { updateAppearance(animated: true) }
        }
    }
    var isDropTarget = false {
        didSet { if oldValue != isDropTarget { updateAppearance(animated: true) } }
    }
    /// True while this item is the one being dragged, or its menu is open.
    var isMenuOpen = false {
        didSet { if oldValue != isMenuOpen { updateAppearance(animated: true) } }
    }
    var isBeingDragged = false {
        didSet { alphaValue = isBeingDragged ? 0.35 : 1 }
    }

    /// Plain click (modifier flags tell the controller about Cmd).
    var onClick: ((BookmarkButton, NSEvent.ModifierFlags) -> Void)?
    var onOpenInNewTab: ((BookmarkItem) -> Void)?
    var onEdit: ((BookmarkItem) -> Void)?
    var onContextMenu: ((BookmarkButton) -> NSMenu?)?
    var onDragEnded: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()

    init(bookmark: BookmarkItem, shortcut: String = "", customSymbol: String? = nil) {
        self.bookmark = bookmark
        self.shortcut = shortcut
        self.customSymbol = customSymbol
        self.labelWidth = ceil((bookmark.title as NSString).size(withAttributes: [.font: BookmarkButton.labelFont]).width)
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: M.itemHeight))
        wantsLayer = true
        layer?.cornerRadius = M.cornerRadius
        focusRingType = .exterior
        setAccessibilityRole(.button)
        setAccessibilityLabel(bookmark.isFolder ? "\(bookmark.title), folder" : bookmark.title)

        iconView.imageScaling = .scaleProportionallyDown
        iconView.imageAlignment = .alignCenter
        addSubview(iconView)

        titleLabel.stringValue = bookmark.title
        titleLabel.font = BookmarkButton.labelFont
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.usesSingleLineMode = true
        titleLabel.cell?.truncatesLastVisibleLine = true
        addSubview(titleLabel)

        if bookmark.isFolder && customSymbol == nil {
            let cfg = NSImage.SymbolConfiguration(pointSize: 7, weight: .bold)
            chevronView.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
            chevronView.contentTintColor = NSColor(white: 1, alpha: 0.40)
            chevronView.imageScaling = .scaleProportionallyDown
            addSubview(chevronView)
        }

        var tip = bookmark.title
        if !bookmark.isFolder {
            if !shortcut.isEmpty { tip += " (\(shortcut))" }
            tip += "\n" + bookmark.urlString
        }
        toolTip = tip
        refreshIcon()
        updateAppearance(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Content
    var faviconHost: String? {
        if let h = URL(string: bookmark.urlString)?.host, !h.isEmpty { return h }
        return bookmark.domain.isEmpty ? nil : bookmark.domain
    }

    func refreshIcon() {
        if bookmark.isFolder || customSymbol != nil {
            let name = customSymbol ?? "folder"
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
            iconView.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
            iconView.contentTintColor = NSColor(white: 1, alpha: 0.55)
        } else if let host = faviconHost, let fav = FaviconManager.shared.cachedFavicon(for: host) {
            iconView.image = fav
            iconView.contentTintColor = nil
        } else {
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            iconView.image = NSImage(systemSymbolName: bookmark.iconName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
                ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
            iconView.contentTintColor = NSColor(white: 1, alpha: 0.55)
        }
    }

    /// Sizes the item and places its parts. The width comes from `BookmarkBarLayout.itemWidth`.
    func apply(mode: BookmarkPresentation, width: CGFloat) {
        presentation = mode
        setFrameSize(NSSize(width: width, height: M.itemHeight))
        let showsLabel = mode != .iconsOnly || (bookmark.isFolder && customSymbol == nil)
        var x = showsLabel ? M.itemPad : (width - M.iconSize) / 2
        iconView.frame = NSRect(x: x, y: (M.itemHeight - M.iconSize) / 2, width: M.iconSize, height: M.iconSize)
        x += M.iconSize
        titleLabel.isHidden = !showsLabel
        if showsLabel {
            x += M.iconGap
            let chevron = (bookmark.isFolder && customSymbol == nil) ? M.chevronGap + M.chevronWidth : 0
            let allotted = max(0, width - x - M.itemPad - chevron)
            // The text cell insets its text by 2 pt on each side.
            titleLabel.frame = NSRect(x: x - 2, y: 3, width: allotted + 4, height: 16)
            x += allotted
        }
        if chevronView.superview != nil {
            chevronView.isHidden = false
            chevronView.frame = NSRect(x: width - M.itemPad - M.chevronWidth, y: (M.itemHeight - 8) / 2, width: M.chevronWidth, height: 8)
        }
        noteFocusRingMaskChanged()
    }

    // MARK: Appearance
    private func setBackground(_ color: NSColor, animated: Bool) {
        guard let layer = layer else { return }
        let new = color.cgColor
        let old = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        layer.backgroundColor = new
        if animated && !Motion.reduceMotion {
            let a = CABasicAnimation(keyPath: "backgroundColor")
            a.fromValue = old
            a.toValue = new
            a.duration = 0.16
            a.timingFunction = Motion.drawer
            layer.add(a, forKey: "bg")
        }
    }

    func updateAppearance(animated: Bool) {
        let bg: NSColor
        if isDropTarget { bg = NSColor(white: 1, alpha: 0.14) }
        else if isPressed || isMenuOpen { bg = NSColor(white: 1, alpha: 0.08) }
        else if isHovered { bg = NSColor(white: 1, alpha: 0.05) }
        else { bg = .clear }
        setBackground(bg, animated: animated)
        let bright = isHovered || isActive || isDropTarget || isMenuOpen
        titleLabel.textColor = NSColor(white: 1, alpha: bright ? 0.92 : 0.70)
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        updateAppearance(animated: true)
    }

    // MARK: Hit testing and tracking
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea = trackingArea { removeTrackingArea(trackingArea) }
        trackingArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(trackingArea!)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) {
        setHovered(false)
        if isPressed { isPressed = false; updateAppearance(animated: true) }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return self
    }

    // MARK: Focus ring and keyboard
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: M.cornerRadius, yRadius: M.cornerRadius).fill()
    }
    override var focusRingMaskBounds: NSRect { bounds }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76: onClick?(self, event.modifierFlags) // return, space, enter
        default: super.keyDown(with: event)
        }
    }

    // MARK: Mouse
    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        didDrag = false
        isPressed = true
        updateAppearance(animated: true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent, !didDrag, customSymbol == nil else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard hypot(dx, dy) > 4 else { return }
        didDrag = true
        isPressed = false
        updateAppearance(animated: false)
        beginDrag(with: down)
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        mouseDownEvent = nil
        updateAppearance(animated: true)
        guard wasPressed, !didDrag, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if event.modifierFlags.contains(.option) && customSymbol == nil { onEdit?(bookmark); return }
        if event.modifierFlags.contains(.command) && !bookmark.isFolder { onOpenInNewTab?(bookmark); return }
        onClick?(self, event.modifierFlags)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, !bookmark.isFolder, customSymbol == nil,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpenInNewTab?(bookmark)
    }

    override func menu(for event: NSEvent) -> NSMenu? { onContextMenu?(self) }

    // MARK: Dragging out (reorder, or hand the link to another app)
    private func beginDrag(with event: NSEvent) {
        let item = NSPasteboardItem()
        item.setString(bookmark.id, forType: BookmarkPasteboard.type)
        if !bookmark.isFolder {
            item.setString(bookmark.urlString, forType: .URL)
            item.setString(bookmark.urlString, forType: .string)
            item.setString(bookmark.title, forType: BookmarkPasteboard.urlName)
        }
        let dragItem = NSDraggingItem(pasteboardWriter: item)
        var image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image = NSImage(size: bounds.size)
            image.addRepresentation(rep)
        }
        dragItem.setDraggingFrame(bounds, contents: image)
        isBeingDragged = true
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.move] : [.copy]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isBeingDragged = false
        onDragEnded?()
    }
}

// MARK: - The strip that lays the items out, shows drop feedback, and accepts drops
class BookmarkStripView: NSView {
    typealias M = BookmarkBarMetrics
    weak var controller: BrowserController?
    override var isFlipped: Bool { true }

    private(set) var itemViews: [BookmarkButton] = []
    let overflowButton: BookmarkButton
    private(set) var plan = BookmarkBarPlan(mode: .full, visibleCount: 0, hasOverflow: false)
    private var baseFrames: [NSRect] = []
    private let indicator = NSView()
    private(set) var dropTarget: BookmarkDropTarget?
    private var draggedId: String?

    var visibleItems: [BookmarkItem] { itemViews.prefix(plan.visibleCount).map { $0.bookmark } }
    var hiddenItems: [BookmarkItem] { itemViews.dropFirst(plan.visibleCount).map { $0.bookmark } }

    override init(frame frameRect: NSRect) {
        overflowButton = BookmarkButton(bookmark: BookmarkItem.folder(id: "__overflow__", title: "More Bookmarks"), customSymbol: "chevron.right.2")
        super.init(frame: frameRect)
        wantsLayer = true
        indicator.wantsLayer = true
        indicator.layer?.backgroundColor = NSColor(white: 1, alpha: 0.85).cgColor
        indicator.layer?.cornerRadius = 1
        indicator.isHidden = true
        overflowButton.isHidden = true
        overflowButton.toolTip = "More bookmarks"
        addSubview(overflowButton)
        addSubview(indicator)
        registerForDraggedTypes([BookmarkPasteboard.type, .URL, .string])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setItems(_ buttons: [BookmarkButton]) {
        for v in itemViews { v.removeFromSuperview() }
        itemViews = buttons
        dropTarget = nil
        indicator.isHidden = true
        for v in buttons { addSubview(v, positioned: .below, relativeTo: overflowButton) }
        layoutItems()
    }

    override func layout() {
        super.layout()
        layoutItems()
    }

    /// Deterministic from the width and the titles, so a resize never flickers between states.
    func layoutItems() {
        let specs = itemViews.map { BookmarkBarItemSpec(isFolder: $0.bookmark.isFolder, labelWidth: $0.labelWidth) }
        plan = BookmarkBarLayout.plan(specs, available: max(0, bounds.width - M.inset * 2))
        baseFrames = []
        var x = M.inset
        for (i, v) in itemViews.enumerated() {
            if i < plan.visibleCount {
                let w = BookmarkBarLayout.itemWidth(specs[i], mode: plan.mode)
                v.isHidden = false
                v.apply(mode: plan.mode, width: w)
                let f = NSRect(x: x, y: 3, width: w, height: M.itemHeight)
                v.frame = f
                baseFrames.append(f)
                x += w + M.gap
            } else {
                v.isHidden = true
            }
        }
        overflowButton.isHidden = !plan.hasOverflow
        if plan.hasOverflow {
            overflowButton.apply(mode: .iconsOnly, width: M.overflowWidth)
            overflowButton.frame = NSRect(x: bounds.width - M.inset - M.overflowWidth, y: 3, width: M.overflowWidth, height: M.itemHeight)
            overflowButton.toolTip = "\(hiddenItems.count) more bookmark\(hiddenItems.count == 1 ? "" : "s")"
        }
    }

    // MARK: Empty area
    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.createBookmarksBarMenu(at: convert(event.locationInWindow, from: nil))
    }

    // MARK: Drop feedback
    private func animate(_ body: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            Motion.prepare(ctx)
            ctx.timingFunction = Motion.drawer
            body()
        }
    }

    private func showFeedback(_ target: BookmarkDropTarget?) {
        guard target != dropTarget else { return }
        dropTarget = target
        for v in itemViews { v.isDropTarget = false }
        let n = baseFrames.count
        switch target {
        case .folder(let i)?:
            if i < n { itemViews[i].isDropTarget = true }
            indicator.isHidden = true
            animate { for i in 0..<n { self.itemViews[i].animator().frame = self.baseFrames[i] } }
        case .insert(let at)?:
            let left = at > 0 && at <= n ? baseFrames[at - 1].maxX - 2 : nil
            let right = at < n ? baseFrames[at].minX + 2 : nil
            let lx: CGFloat
            switch (left, right) {
            case let (l?, r?): lx = (l + r) / 2 - 1
            case let (l?, nil): lx = l + 2
            case let (nil, r?): lx = r - 4
            default: lx = M.inset
            }
            indicator.frame = NSRect(x: lx.rounded(), y: 3, width: 2, height: M.itemHeight)
            indicator.isHidden = false
            animate { for i in 0..<n { self.itemViews[i].animator().frame = self.baseFrames[i].offsetBy(dx: i < at ? -2 : 2, dy: 0) } }
        case nil:
            indicator.isHidden = true
            animate { for i in 0..<n { self.itemViews[i].animator().frame = self.baseFrames[i] } }
        }
    }

    private func targetFor(_ info: NSDraggingInfo) -> BookmarkDropTarget? {
        guard BookmarkPasteboard.read(info.draggingPasteboard) != nil else { return nil }
        draggedId = info.draggingPasteboard.string(forType: BookmarkPasteboard.type)
        let x = convert(info.draggingLocation, from: nil).x
        let frames = baseFrames.enumerated().map { (i, f) in
            (minX: f.minX, maxX: f.maxX, droppableFolder: itemViews[i].bookmark.isFolder && itemViews[i].bookmark.id != draggedId)
        }
        return BookmarkDrop.target(x: x, frames: frames)
    }

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        info.draggingPasteboard.string(forType: BookmarkPasteboard.type) != nil ? .move : .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let t = targetFor(sender)
        showFeedback(t)
        return t == nil ? [] : operation(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let t = targetFor(sender)
        showFeedback(t)
        return t == nil ? [] : operation(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { showFeedback(nil) }
    override func draggingEnded(_ sender: NSDraggingInfo) { showFeedback(nil) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { showFeedback(nil) }
        guard let target = targetFor(sender), let payload = BookmarkPasteboard.read(sender.draggingPasteboard) else { return false }
        return controller?.performBookmarkDrop(payload, target: target, items: itemViews.map { $0.bookmark }) ?? false
    }
}

// MARK: - Bookmark Manager Action Button
class ManagerActionButton: NSButton {
    private var trackingArea: NSTrackingArea?
    private let hoverBg: NSColor
    private let normalTint: NSColor
    private let hoverTint: NSColor
    
    init(iconName: String, tooltip: String, normalTint: NSColor, hoverTint: NSColor, hoverBg: NSColor, target: AnyObject?, action: Selector) {
        self.normalTint = normalTint
        self.hoverTint = hoverTint
        self.hoverBg = hoverBg
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        bezelStyle = .regularSquare
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.backgroundColor = NSColor.clear.cgColor
        toolTip = tooltip
        self.target = target
        self.action = action
        
        if let img = NSImage(systemSymbolName: iconName, accessibilityDescription: tooltip) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            self.image = img.withSymbolConfiguration(cfg)
            self.contentTintColor = normalTint
        }
        
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24)
        ])
    }
    
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea = trackingArea { removeTrackingArea(trackingArea) }
        trackingArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(trackingArea!)
    }
    
    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.10
            Motion.prepare(ctx)
            self.layer?.backgroundColor = hoverBg.cgColor
            self.contentTintColor = hoverTint
        }
    }
    
    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.10
            Motion.prepare(ctx)
            self.layer?.backgroundColor = NSColor.clear.cgColor
            self.contentTintColor = normalTint
        }
    }
    
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Bookmark Manager Row View (Used in the Bookmark Management Popover)
class BookmarkManagerRowView: NSView {
    let bookmark: BookmarkItem
    var onDelete: (() -> Void)?
    var onEdit: (() -> Void)?
    var onOpen: (() -> Void)?
    private var trackingArea: NSTrackingArea?
    
    init(bookmark: BookmarkItem, depth: Int = 0, detail: String? = nil) {
        self.bookmark = bookmark
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.clear.cgColor
        
        let iconPlate = NSView()
        iconPlate.translatesAutoresizingMaskIntoConstraints = false
        iconPlate.wantsLayer = true
        iconPlate.layer?.cornerRadius = 6
        iconPlate.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.05).cgColor
        iconPlate.layer?.borderWidth = 1
        iconPlate.layer?.borderColor = NSColor(white: 1.0, alpha: 0.08).cgColor
        addSubview(iconPlate)
        
        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        if !bookmark.isFolder, let host = URL(string: bookmark.urlString)?.host, let fav = FaviconManager.shared.cachedFavicon(for: host) {
            iconView.image = fav
            iconView.imageScaling = .scaleProportionallyDown
        } else if let img = NSImage(systemSymbolName: bookmark.isFolder ? "folder" : bookmark.iconName, accessibilityDescription: bookmark.title) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            iconView.image = img.withSymbolConfiguration(cfg)
            iconView.contentTintColor = NSColor(white: 0.75, alpha: 1.0)
        }
        iconPlate.addSubview(iconView)
        
        let titleLabel = NSTextField(labelWithString: bookmark.title)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = NSColor.white
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)
        
        let urlLabel = NSTextField(labelWithString: detail ?? bookmark.urlString)
        urlLabel.translatesAutoresizingMaskIntoConstraints = false
        urlLabel.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        urlLabel.textColor = NSColor(white: 0.50, alpha: 1.0)
        urlLabel.lineBreakMode = .byTruncatingTail
        addSubview(urlLabel)
        
        let delBtn = ManagerActionButton(
            iconName: "trash",
            tooltip: bookmark.isFolder ? "Delete Folder" : "Delete Bookmark",
            normalTint: NSColor(red: 248/255.0, green: 113/255.0, blue: 113/255.0, alpha: 0.85),
            hoverTint: NSColor(red: 254/255.0, green: 202/255.0, blue: 202/255.0, alpha: 1.0),
            hoverBg: NSColor(red: 239/255.0, green: 68/255.0, blue: 68/255.0, alpha: 0.20),
            target: self,
            action: #selector(deleteClicked)
        )
        addSubview(delBtn)
        
        let editBtn = ManagerActionButton(
            iconName: "pencil",
            tooltip: bookmark.isFolder ? "Rename Folder" : "Edit Bookmark",
            normalTint: NSColor(white: 0.65, alpha: 1.0),
            hoverTint: .white,
            hoverBg: NSColor(white: 1.0, alpha: 0.12),
            target: self,
            action: #selector(editClicked)
        )
        addSubview(editBtn)
        
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),
            
            iconPlate.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8 + CGFloat(depth) * 16),
            iconPlate.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconPlate.widthAnchor.constraint(equalToConstant: 26),
            iconPlate.heightAnchor.constraint(equalToConstant: 26),
            
            iconView.centerXAnchor.constraint(equalTo: iconPlate.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconPlate.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 13),
            iconView.heightAnchor.constraint(equalToConstant: 13),
            
            titleLabel.leadingAnchor.constraint(equalTo: iconPlate.trailingAnchor, constant: 8),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: editBtn.leadingAnchor, constant: -6),
            
            urlLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            urlLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            urlLabel.trailingAnchor.constraint(lessThanOrEqualTo: editBtn.leadingAnchor, constant: -6),
            
            delBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            delBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            
            editBtn.trailingAnchor.constraint(equalTo: delBtn.leadingAnchor, constant: -4),
            editBtn.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea = trackingArea { removeTrackingArea(trackingArea) }
        trackingArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(trackingArea!)
    }
    
    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.07).cgColor
    }
    
    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }
    
    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if loc.x < bounds.width - 60 && !bookmark.isFolder {
            onOpen?()
        }
    }
    
    @objc func editClicked() { onEdit?() }
    @objc func deleteClicked() { onDelete?() }
}

// MARK: - Bookmarks Stack View (unused now: the strip below holds the items)
class BookmarksStackView: NSStackView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Bookmarks Bar Container View
class BookmarksBarView: NSView {
    weak var controller: BrowserController?
    var strip: BookmarkStripView?

    override func menu(for event: NSEvent) -> NSMenu? {
        let loc = convert(event.locationInWindow, from: nil)
        return controller?.createBookmarksBarMenu(at: loc)
    }
}
