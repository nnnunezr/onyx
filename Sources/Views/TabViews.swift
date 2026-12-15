import Cocoa
import WebKit
import UniformTypeIdentifiers

// MARK: - Tab Bar Container View (Native macOS Window Dragging on Empty Space)
class TabBarView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

// MARK: - Motion and colors shared by the tab chrome
enum TabMotion {
    /// 160 ms with the drawer curve; instant under Reduce Motion.
    static func run(duration: TimeInterval = 0.16, _ body: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = Motion.drawer
            Motion.prepare(ctx)
            body()
        }
    }
    static func white(_ alpha: CGFloat) -> NSColor { NSColor(white: 1, alpha: alpha) }
    static func groupColor(_ index: Int) -> NSColor { NSColor(rgb: TabGroupPalette.rgb[TabGroupPalette.clamped(index)]) }
    /// Keyboard focus shows a 2 pt ring; a mouse click does not.
    static var focusFromKeyboard: Bool { NSApp.currentEvent?.type == .keyDown }
}

/// A 2 pt ring drawn just outside a view's bounds.
private func makeFocusRing(radius: CGFloat) -> CALayer {
    let ring = CALayer()
    ring.borderWidth = 2
    ring.borderColor = NSColor(white: 1, alpha: 0.7).cgColor
    ring.cornerRadius = radius + 2
    ring.isHidden = true
    return ring
}

// MARK: - Icon buttons (new tab, overflow, sidebar new tab)
class TabBarIconButton: NSButton {
    private var trackingArea: NSTrackingArea?
    private let ring = makeFocusRing(radius: 8)
    private var hovered = false

    init(symbol: String, title: String? = nil, tooltip: String, target: AnyObject?, action: Selector?, size: NSSize = NSSize(width: 28, height: 28)) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        bezelStyle = .regularSquare
        isBordered = false
        wantsLayer = true
        focusRingType = .none
        toolTip = tooltip
        setAccessibilityLabel(tooltip)
        self.target = target
        self.action = action
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.addSublayer(ring)
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) {
            image = img.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12.5, weight: .regular))
        }
        if let title = title {
            self.title = "  " + title
            imagePosition = .imageLeading
            alignment = .left
            font = NSFont.systemFont(ofSize: 12, weight: .medium)
        } else {
            imagePosition = .imageOnly
        }
        contentTintColor = TabMotion.white(0.55)
        if size.width > 0 { widthAnchor.constraint(equalToConstant: size.width).isActive = true }
        heightAnchor.constraint(equalToConstant: size.height).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.frame = bounds.insetBy(dx: -2, dy: -2)
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        trackingArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(trackingArea!)
    }

    private func applyHover(_ on: Bool) {
        hovered = on
        TabMotion.run {
            self.layer?.backgroundColor = TabMotion.white(on ? 0.05 : 0).cgColor
            self.contentTintColor = TabMotion.white(on ? 0.75 : 0.55)
        }
    }
    override func mouseEntered(with event: NSEvent) { applyHover(true) }
    override func mouseExited(with event: NSEvent) { applyHover(false) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok && TabMotion.focusFromKeyboard { ring.isHidden = false }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        ring.isHidden = true
        return super.resignFirstResponder()
    }
    var focusRingVisible: Bool { !ring.isHidden }
}

// MARK: - Tab close button (16 pt surface, 20 pt hit area)
final class TabCloseButton: TabBarIconButton {
    private let surface = CALayer()

    init() {
        super.init(symbol: "xmark", tooltip: "Close Tab", target: nil, action: nil, size: NSSize(width: 20, height: 20))
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8.5, weight: .medium))
        layer?.cornerRadius = 10
        surface.cornerRadius = 6
        surface.cornerCurve = .continuous
        layer?.insertSublayer(surface, at: 0)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        surface.frame = bounds.insetBy(dx: 2, dy: 2)
        CATransaction.commit()
    }
    override func mouseEntered(with event: NSEvent) {
        TabMotion.run { self.surface.backgroundColor = TabMotion.white(0.10).cgColor; self.contentTintColor = TabMotion.white(0.75) }
    }
    override func mouseExited(with event: NSEvent) {
        TabMotion.run { self.surface.backgroundColor = NSColor.clear.cgColor; self.contentTintColor = TabMotion.white(0.55) }
    }
}

// MARK: - Speaker button on a tab that plays audio
final class TabAudioButton: TabBarIconButton {
    var isMutedState = false { didSet { refreshSymbol() } }

    init() {
        super.init(symbol: "speaker.wave.2.fill", tooltip: "Mute Tab", target: nil, action: nil, size: NSSize(width: 20, height: 20))
        layer?.cornerRadius = 6
        refreshSymbol()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshSymbol() {
        let name = isMutedState ? "speaker.slash.fill" : "speaker.wave.2.fill"
        toolTip = isMutedState ? "Unmute Tab" : "Mute Tab"
        setAccessibilityLabel(toolTip)
        image = NSImage(systemSymbolName: name, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
    }
}

// MARK: - Tab item view
final class TabItemView: NSView {
    let tab: BrowserTab

    var isSelected: Bool = false {
        didSet { if oldValue != isSelected { animateAppearance() } }
    }
    var isPinned: Bool = false {
        didSet { if oldValue != isPinned { applyPinnedLayout(); animateAppearance() } }
    }
    /// The group's color: a 2 pt line under the tab. It runs on to the next tab when that one is in the group too.
    var groupColor: NSColor? { didSet { updateGroupLine() } }
    var underlineExtendsRight = false { didSet { updateGroupLine() } }

    private var trackingArea: NSTrackingArea?
    private var titleLabel: NSTextField!
    private var iconView: NSImageView!
    private(set) var closeBtn: TabCloseButton!
    private(set) var audioBtn: TabAudioButton!
    private(set) var isHovered = false
    private let highlight = CALayer()
    private let groupLine = CALayer()
    private let ring = makeFocusRing(radius: 8)
    private var iconLeading: NSLayoutConstraint!
    private var iconCenter: NSLayoutConstraint!
    private var titleLeading: NSLayoutConstraint!
    private var titleToClose: NSLayoutConstraint!
    private var titleToAudio: NSLayoutConstraint!
    private var audioToClose: NSLayoutConstraint!
    private var audioCenter: NSLayoutConstraint!
    private var audioShown = false

    var onReorder: ((TabItemView, NSEvent) -> Void)?
    /// The mouse was released after a press; `reordered` is true after a drag.
    var onPressEnd: ((BrowserTab, Bool) -> Void)?
    var onClose: ((BrowserTab) -> Void)?
    var onToggleMute: ((BrowserTab) -> Void)?
    var menuProvider: ((BrowserTab) -> NSMenu?)?
    private var pressStart: NSPoint?
    private var isReordering = false

    override var mouseDownCanMoveWindow: Bool { false }

    var showsClose: Bool { !isPinned && (isSelected || isHovered) }
    var showsAudio: Bool { audioShown }

    /// Every hit lands on the tab, except on the visible close and speaker buttons.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === closeBtn && showsClose { return hit }
        if hit === audioBtn && audioShown { return hit }
        return self
    }

    init(tab: BrowserTab) {
        self.tab = tab
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false
        layer?.borderColor = TabMotion.white(0.08).cgColor
        highlight.backgroundColor = TabMotion.white(0.06).cgColor
        highlight.opacity = 0
        groupLine.cornerRadius = 1
        groupLine.isHidden = true
        layer?.addSublayer(highlight)
        layer?.addSublayer(groupLine)
        layer?.addSublayer(ring)

        iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 3
        iconView.layer?.masksToBounds = true
        iconView.imageScaling = .scaleProportionallyUpOrDown
        if tab.favicon == nil, let host = tab.url.host, !tab.url.isFileURL {
            tab.favicon = FaviconManager.shared.cachedFavicon(for: host)
        }
        addSubview(iconView)

        titleLabel = NSTextField(labelWithString: tab.title)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(titleLabel)

        audioBtn = TabAudioButton()
        audioBtn.target = self
        audioBtn.action = #selector(audioClicked)
        audioBtn.isHidden = true
        addSubview(audioBtn)

        closeBtn = TabCloseButton()
        closeBtn.target = self
        closeBtn.action = #selector(closeClicked)
        closeBtn.alphaValue = 0
        addSubview(closeBtn)

        let height = heightAnchor.constraint(equalToConstant: 28)
        height.identifier = "onyxTabHeight"
        iconLeading = iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        iconCenter = iconView.centerXAnchor.constraint(equalTo: centerXAnchor)
        titleLeading = titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8)
        titleToClose = titleLabel.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -2)
        titleToAudio = titleLabel.trailingAnchor.constraint(equalTo: audioBtn.leadingAnchor, constant: -2)
        audioToClose = audioBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor)
        audioCenter = audioBtn.centerXAnchor.constraint(equalTo: centerXAnchor)
        NSLayoutConstraint.activate([
            height,
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            closeBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            audioBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconLeading, titleLeading, titleToClose, audioToClose
        ])
        toolTip = tab.title
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(tab.title)
        updateFavicon(tab.favicon)
        applyPinnedLayout()
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Layout
    override func layout() {
        super.layout()
        updateSublayerFrames()
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSublayerFrames()
    }
    private func updateSublayerFrames() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        highlight.frame = CGRect(x: 8, y: bounds.height - 2, width: max(bounds.width - 16, 0), height: 1)
        groupLine.frame = CGRect(x: 0, y: -4, width: bounds.width + (underlineExtendsRight ? 6 : 0), height: 2)
        ring.frame = bounds.insetBy(dx: -2, dy: -2)
        CATransaction.commit()
    }

    private func updateGroupLine() {
        groupLine.isHidden = groupColor == nil
        groupLine.backgroundColor = groupColor?.cgColor
        updateSublayerFrames()
    }

    /// Pinned tabs are a favicon in 36 pt: no title, no close button.
    private func applyPinnedLayout() {
        titleLabel.isHidden = isPinned
        iconLeading.isActive = !isPinned
        iconCenter.isActive = isPinned
        refreshAudioLayout()
    }

    // MARK: Content
    private func defaultIconName() -> String {
        let str = tab.url.absoluteString.lowercased()
        let host = tab.url.host?.lowercased() ?? ""
        if str.contains("settings") || tab.title.lowercased().contains("settings") {
            return "gearshape.fill"
        } else if host.contains("duck.ai") || str.contains("ia=chat") {
            return "brain"
        } else if tab.url.isFileURL || host.isEmpty {
            return "sparkles"
        } else if host.contains("github") {
            return "chevron.left.forwardslash.chevron.right"
        } else if host.contains("youtube") || host.contains("vimeo") || host.contains("netflix") {
            return "play.rectangle.fill"
        } else if host.contains("twitter") || host.contains("x.com") || host.contains("reddit") {
            return "bubble.left.and.bubble.right.fill"
        } else if host.contains("mail") {
            return "envelope.fill"
        } else if host.contains("news") || host.contains("nytimes") || host.contains("bbc") || host.contains("wsj") {
            return "newspaper.fill"
        }
        return "globe"
    }

    var titleText: String { titleLabel.stringValue }

    func updateTitle(_ title: String) {
        titleLabel.stringValue = title
        toolTip = title
        setAccessibilityLabel(title)
    }

    func updateFavicon(_ icon: NSImage?) {
        tab.favicon = icon
        if let icon = icon {
            iconView.image = icon
            iconView.contentTintColor = nil
        } else if let img = NSImage(systemSymbolName: defaultIconName(), accessibilityDescription: nil) {
            iconView.image = img.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
        }
        applyAppearance()
    }

    /// Shows the speaker while the page plays audio or is muted. `supported` false hides it for good.
    func updateAudio(audible: Bool, muted: Bool, supported: Bool) {
        audioShown = supported && (audible || muted)
        audioBtn.isMutedState = muted
        audioBtn.isHidden = !audioShown
        refreshAudioLayout()
    }

    private func refreshAudioLayout() {
        audioToClose.isActive = false
        audioCenter.isActive = false
        titleToClose.isActive = false
        titleToAudio.isActive = false
        titleLeading.isActive = !isPinned   // a pinned tab is too narrow for the title's constraints
        if isPinned {
            audioCenter.isActive = true
            iconView.isHidden = audioShown      // the speaker takes the favicon's place
        } else {
            audioToClose.isActive = true
            (audioShown ? titleToAudio : titleToClose).isActive = true
            iconView.isHidden = false
        }
    }

    // MARK: Appearance
    private func animateAppearance() { TabMotion.run { self.applyAppearance() } }

    private func applyAppearance() {
        let alpha: CGFloat = isSelected ? 0.92 : (isHovered ? 0.75 : 0.55)
        layer?.backgroundColor = TabMotion.white(isSelected ? 0.09 : (isHovered ? 0.05 : 0)).cgColor
        layer?.borderWidth = isSelected ? 1 : 0
        highlight.opacity = isSelected ? 1 : 0
        titleLabel.textColor = TabMotion.white(alpha)
        if tab.favicon == nil { iconView.contentTintColor = TabMotion.white(alpha) }
        closeBtn.alphaValue = showsClose ? 1 : 0
        setAccessibilityValue(isSelected ? 1 : 0)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        trackingArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(trackingArea!)
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; animateAppearance() }
    override func mouseExited(with event: NSEvent) { isHovered = false; animateAppearance() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    // MARK: Keyboard focus
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override func becomeFirstResponder() -> Bool {
        if TabMotion.focusFromKeyboard { ring.isHidden = false }
        return true
    }
    override func resignFirstResponder() -> Bool { ring.isHidden = true; return true }
    var focusRingVisible: Bool { !ring.isHidden }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49: onPressEnd?(tab, false)     // return, space
        default: super.keyDown(with: event)
        }
    }

    // MARK: Mouse
    override func mouseDown(with event: NSEvent) {
        pressStart = event.locationInWindow
        isReordering = false
    }

    /// A drag of a few points starts a reorder; a plain click never moves anything.
    override func mouseDragged(with event: NSEvent) {
        guard let start = pressStart else { return }
        if !isReordering {
            guard hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4 else { return }
            isReordering = true
            alphaValue = 0.85
        }
        onReorder?(self, event)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressStart != nil else { return }
        let reordered = isReordering
        pressStart = nil
        isReordering = false
        alphaValue = 1
        onPressEnd?(tab, reordered)
    }

    /// Middle-click closes the tab (not a pinned one).
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, !isPinned else { return }
        onClose?(tab)
    }

    @objc private func closeClicked() { onClose?(tab) }
    @objc private func audioClicked() { onToggleMute?(tab) }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?(tab) }
}

// MARK: - Group chip
/// The name of a tab group, at the start of its tabs. A click collapses or expands the group.
final class TabGroupChipView: NSView {
    let groupID: UUID
    var onToggle: ((UUID) -> Void)?
    var menuProvider: ((UUID) -> NSMenu?)?
    private let dot = CALayer()
    private let nameLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private let ring = makeFocusRing(radius: 8)
    private var trackingArea: NSTrackingArea?
    private var hovered = false
    private(set) var isRow = false
    private(set) var collapsed = false

    init(groupID: UUID) {
        self.groupID = groupID
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        dot.cornerRadius = 1.5
        layer?.addSublayer(dot)
        layer?.addSublayer(ring)
        for label in [nameLabel, countLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.isHidden = true
        addSubview(chevron)
        let h = heightAnchor.constraint(equalToConstant: 24)
        h.identifier = "onyxTabHeight"
        NSLayoutConstraint.activate([
            h,
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 17),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 6),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityRole(.button)
        applyAppearance()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }

    /// Width the chip needs in the strip (a row in the sidebar fills the width instead).
    var preferredWidth: CGFloat {
        let name = min(nameLabel.attributedStringValue.size().width.rounded(.up), 110)
        let count = collapsed ? countLabel.attributedStringValue.size().width.rounded(.up) + 6 : 0
        return 17 + name + count + 10
    }

    func configure(group: TabGroup, count: Int, row: Bool) {
        isRow = row
        collapsed = group.collapsed
        nameLabel.stringValue = group.name.isEmpty ? "Group" : group.name
        countLabel.stringValue = "\(count)"
        countLabel.isHidden = !group.collapsed
        dot.backgroundColor = TabMotion.groupColor(group.color).cgColor
        let symbol = group.collapsed ? "chevron.right" : "chevron.down"
        chevron.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .regular))
        chevron.contentTintColor = TabMotion.white(0.55)
        chevron.isHidden = !row
        toolTip = "\(nameLabel.stringValue), \(count) tab\(count == 1 ? "" : "s"). Click to \(group.collapsed ? "expand" : "collapse")."
        setAccessibilityLabel(toolTip)
        applyAppearance()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dot.frame = CGRect(x: 8, y: (bounds.height - 3) / 2, width: 3, height: 3)
        ring.frame = bounds.insetBy(dx: -2, dy: -2)
        CATransaction.commit()
    }

    private func applyAppearance() {
        layer?.backgroundColor = TabMotion.white(hovered ? 0.09 : 0.05).cgColor
        nameLabel.textColor = TabMotion.white(hovered ? 0.92 : 0.75)
        countLabel.textColor = TabMotion.white(0.55)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        trackingArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(trackingArea!)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; TabMotion.run { self.applyAppearance() } }
    override func mouseExited(with event: NSEvent) { hovered = false; TabMotion.run { self.applyAppearance() } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onToggle?(groupID) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?(groupID) }
    override func becomeFirstResponder() -> Bool { if TabMotion.focusFromKeyboard { ring.isHidden = false }; return true }
    override func resignFirstResponder() -> Bool { ring.isHidden = true; return true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 { onToggle?(groupID) } else { super.keyDown(with: event) }
    }
}

// MARK: - Tab strip drag helpers
enum TabStripDrag {
    /// Scrolls the strip while the pointer is past its ends: sideways for the tab row, vertically for the sidebar.
    static func autoscroll(for event: NSEvent, in stack: NSStackView) {
        if stack.orientation == .vertical { stack.autoscroll(with: event) } else { scrollSideways(for: event, in: stack) }
    }

    /// The tab ids in the order they are on screen.
    static func order(in stack: NSStackView) -> [UUID] {
        stack.arrangedSubviews.compactMap { ($0 as? TabItemView)?.tab.id }
    }

    /// Not `autoscroll(with:)`: that scrolls vertically too, and a pointer that left the strip
    /// pushed the tabs down out of view.
    fileprivate static func scrollSideways(for event: NSEvent, in stack: NSStackView) {
        guard let scroll = stack.enclosingScrollView else { return }
        let clip = scroll.contentView
        let step = TabReorder.edgeScroll(pointerX: clip.convert(event.locationInWindow, from: nil).x,
                                         visibleMinX: clip.bounds.minX, visibleMaxX: clip.bounds.maxX)
        guard step != 0 else { return }
        var origin = clip.bounds.origin
        origin.x = max(0, min(origin.x + step, stack.frame.width - clip.bounds.width))
        clip.setBoundsOrigin(origin)
        scroll.reflectScrolledClipView(clip)
    }
}

// MARK: - Tab strip scroll view
/// Horizontal-only scroller for the tab row. A mouse wheel (vertical) scrolls it sideways.
final class TabStripScrollView: NSScrollView {
    /// In the transparent titlebar region a click on a view that can move the window drags it, so
    /// hits go to the tabs; the empty bar around the row still drags the window.
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let doc = documentView, !isHidden else { return super.hitTest(point) }
        let inClip = contentView.convert(point, from: superview)
        if contentView.bounds.contains(inClip), let hit = doc.hitTest(contentView.convert(inClip, to: doc.superview)) {
            return hit
        }
        return super.hitTest(point)
    }

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
              let doc = documentView else {
            return super.scrollWheel(with: event)
        }
        let clip = contentView
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
        var origin = clip.bounds.origin
        origin.x = max(0, min(origin.x - step, doc.frame.width - clip.bounds.width))
        clip.setBoundsOrigin(origin)
        reflectScrolledClipView(clip)
    }
}
