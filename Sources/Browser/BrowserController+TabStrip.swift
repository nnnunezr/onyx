import Cocoa
import WebKit

// MARK: - Tab strip rendering
extension BrowserController {
    static let tabRowHeight: CGFloat = 36
    private static let tabSpacing: CGFloat = 6
    private static let pinnedPerRow = 5

    /// Brings the strip in line with `tabs`: reuses the view of every tab that is still there (so the
    /// selection surface animates instead of being rebuilt), and adds, removes and reorders the rest.
    func renderTabs() {
        guard tabStack != nil else { return }
        normalizeTabModel()
        let vertical = isVerticalTabs
        let activeID = tabs.indices.contains(activeTabIndex) ? tabs[activeTabIndex].id : nil
        let hadViews = !tabViews.isEmpty

        let live = Set(tabs.map(\.id))
        for (id, view) in tabViews where !live.contains(id) { view.removeFromSuperview(); tabViews[id] = nil }
        var added: [TabItemView] = []
        for tab in tabs where tabViews[tab.id] == nil {
            let view = makeTabItemView(tab)
            tabViews[tab.id] = view
            added.append(view)
        }
        let usedGroups = Set(tabs.compactMap(\.groupID))
        for (id, chip) in groupChips where !usedGroups.contains(id) { chip.removeFromSuperview(); groupChips[id] = nil }
        let supported = tabs.first.map { TabAudio.isSupported($0.webView) } ?? false

        var pinnedViews: [TabItemView] = []
        var items: [NSView] = []
        let ids = tabs.map(\.groupID)
        for (i, tab) in tabs.enumerated() {
            guard let view = tabViews[tab.id] else { continue }
            view.isPinned = tab.isPinned
            view.isSelected = (tab.id == activeID)
            view.updateAudio(audible: tab.isAudible, muted: tab.isMuted, supported: supported)
            view.groupColor = nil
            view.underlineExtendsRight = false
            if tab.isPinned { pinnedViews.append(view); continue }
            if let gid = tab.groupID, let group = tabGroups[gid] {
                if i == 0 || ids[i - 1] != gid {
                    let chip = groupChips[gid] ?? makeGroupChip(gid)
                    groupChips[gid] = chip
                    chip.configure(group: group, count: tabs.filter { $0.groupID == gid }.count, row: vertical)
                    items.append(chip)
                }
                if group.collapsed { view.removeFromSuperview(); continue }
                view.groupColor = TabMotion.groupColor(group.color)
                view.underlineExtendsRight = i + 1 < tabs.count && ids[i + 1] == gid
            }
            items.append(view)
        }

        if vertical {
            let rowCount = (pinnedViews.count + Self.pinnedPerRow - 1) / Self.pinnedPerRow
            while pinnedRows.count < rowCount { pinnedRows.append(makePinnedRow()) }
            while pinnedRows.count > rowCount { let row = pinnedRows.removeLast(); arrange([], in: row); row.removeFromSuperview() }
            for (r, row) in pinnedRows.enumerated() {
                arrange(Array(pinnedViews[(r * Self.pinnedPerRow)..<min((r + 1) * Self.pinnedPerRow, pinnedViews.count)]), in: row)
            }
            arrange(pinnedRows + items, in: tabStack)
        } else {
            arrange(pinnedViews + items, in: tabStack)
        }

        layoutTabStrip(animated: hadViews && !Motion.reduceMotion)
        if added.count == 1, hadViews { animateTabAppearing(added[0]) }
    }

    private func makePinnedRow() -> NSStackView {
        let row = NSStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.orientation = .horizontal
        row.spacing = Self.tabSpacing
        row.alignment = .centerY
        row.setHuggingPriority(.required, for: .horizontal)
        return row
    }

    /// Makes `stack` hold exactly `views`, in order, moving as few as it can.
    private func arrange(_ views: [NSView], in stack: NSStackView) {
        let wanted = Set(views.map(ObjectIdentifier.init))
        for view in stack.arrangedSubviews where !wanted.contains(ObjectIdentifier(view)) {
            view.removeFromSuperview()   // also takes it out of the arranged list
        }
        for (i, view) in views.enumerated() {
            if i < stack.arrangedSubviews.count, stack.arrangedSubviews[i] === view { continue }
            if let old = view.superview as? NSStackView, old.arrangedSubviews.contains(view) { old.removeArrangedSubview(view) }
            stack.insertArrangedSubview(view, at: i)
        }
    }

    private func makeTabItemView(_ tab: BrowserTab) -> TabItemView {
        let view = TabItemView(tab: tab)
        view.onReorder = { [weak self] item, event in self?.dragTab(item, event: event) }
        view.onPressEnd = { [weak self] t, reordered in self?.finishTabPress(t, reordered: reordered) }
        view.onClose = { [weak self] t in self?.closeTabAnimated(t) }
        view.onToggleMute = { [weak self] t in self?.toggleMute(t) }
        view.menuProvider = { [weak self] t in self?.tabContextMenu(for: t) }
        return view
    }

    private func makeGroupChip(_ id: UUID) -> TabGroupChipView {
        let chip = TabGroupChipView(groupID: id)
        chip.onToggle = { [weak self] gid in self?.toggleGroupCollapsed(gid) }
        chip.menuProvider = { [weak self] gid in self?.groupContextMenu(for: gid) }
        return chip
    }

    /// Title KVO path: updates one tab's label in place.
    func refreshTabTitle(_ tab: BrowserTab) {
        if let item = tabViews[tab.id], item.titleText != tab.title { item.updateTitle(tab.title) }
    }

    func refreshTabAudio(_ tab: BrowserTab) {
        let supported = TabAudio.isSupported(tab.webView)
        tabViews[tab.id]?.updateAudio(audible: tab.isAudible, muted: tab.isMuted, supported: supported)
        layoutTabStrip(animated: false)
    }

    // MARK: Widths
    /// Tabs share the space left of the new-tab button: 220 pt each when they fit, shrinking evenly to
    /// 96 pt (pinned tabs 36 pt). Past that the row scrolls, fades at its ends, keeps the active tab in
    /// view and shows the overflow button.
    func layoutTabStrip(animated: Bool = false) {
        guard let tabBar = tabBar, let stack = tabStack, let strip = tabScrollView else { return }
        let views = stack.arrangedSubviews
        if isVerticalTabs {
            let rowWidth = Self.sidebarWidth - 16
            for view in views where !(view is NSStackView) { setTabWidth(view, rowWidth) }
            for row in pinnedRows { for view in row.arrangedSubviews { setTabWidth(view, TabWidths.pinnedWidth) } }
            stack.layoutSubtreeIfNeeded()
            if let active = tabViews[activeTab.id], active.superview != nil {
                active.scrollToVisible(active.bounds.insetBy(dx: 0, dy: -8))
            }
            return
        }
        let tabViewsInStack = views.compactMap { $0 as? TabItemView }
        let chips = views.compactMap { $0 as? TabGroupChipView }
        let pinned = tabViewsInStack.filter(\.isPinned).count
        let normal = tabViewsInStack.count - pinned
        let leading: CGFloat = 12, trailingReserve: CGFloat = 48, newTab: CGFloat = 28 + 6
        let available = max(tabBar.bounds.width - leading - trailingReserve - newTab, 0)
        let layout = TabWidths.layout(available: available, spacing: Self.tabSpacing, pinned: pinned, normal: normal,
                                      chipWidths: chips.map(\.preferredWidth), buttonSpace: 28 + 4)
        var x: CGFloat = 0
        var activeSpan: (CGFloat, CGFloat)?
        let before = animated ? snapshotTabLayers() : [:]
        for view in views {
            let width: CGFloat
            if let chip = view as? TabGroupChipView { width = chip.preferredWidth }
            else if (view as? TabItemView)?.isPinned == true { width = TabWidths.pinnedWidth }
            else { width = layout.tabWidth }
            setTabWidth(view, width)
            if let item = view as? TabItemView, item.tab.id == activeTab.id { activeSpan = (x, x + width) }
            x += width + Self.tabSpacing
        }
        tabOverflowBtn?.isHidden = !layout.showsOverflowButton
        tabStripWidthConstraint.constant = min(layout.contentWidth, max(available - (layout.showsOverflowButton ? 32 : 0), 0))
        stack.layoutSubtreeIfNeeded()
        strip.layoutSubtreeIfNeeded()
        slideTabLayers(from: before)
        scrollActiveTabIntoView(span: activeSpan, contentWidth: layout.contentWidth)
    }

    // Layout always lands on its final frames at once. The glide is a layer animation on top, so an
    // animation that is cut short by the next change can never leave a view in the wrong place.
    private func snapshotTabLayers() -> [ObjectIdentifier: (CGPoint, CGRect, NSView?)] {
        var out: [ObjectIdentifier: (CGPoint, CGRect, NSView?)] = [:]
        let views: [NSView] = Array(tabViews.values) + Array(groupChips.values)
        for view in views where view.superview != nil {
            guard let layer = view.layer else { continue }
            let shown = layer.presentation() ?? layer
            out[ObjectIdentifier(view)] = (shown.position, shown.bounds, view.superview)
        }
        return out
    }

    private func slideTabLayers(from before: [ObjectIdentifier: (CGPoint, CGRect, NSView?)]) {
        guard !before.isEmpty, !Motion.reduceMotion else { return }
        let views: [NSView] = Array(tabViews.values) + Array(groupChips.values)
        for view in views {
            guard let layer = view.layer, let old = before[ObjectIdentifier(view)], old.2 === view.superview else { continue }
            if abs(old.0.x - layer.position.x) > 0.5 || abs(old.0.y - layer.position.y) > 0.5 {
                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = NSValue(point: old.0)
                move.toValue = NSValue(point: layer.position)
                move.duration = 0.16
                move.timingFunction = Motion.drawer
                layer.add(move, forKey: "tabSlide")
            }
            if abs(old.1.width - layer.bounds.width) > 0.5 {
                let grow = CABasicAnimation(keyPath: "bounds")
                grow.fromValue = NSValue(rect: old.1)
                grow.toValue = NSValue(rect: layer.bounds)
                grow.duration = 0.16
                grow.timingFunction = Motion.drawer
                layer.add(grow, forKey: "tabGrow")
            }
        }
    }

    /// Scrolls the strip so the active tab is fully visible. Without a span it reads the tab's real frame.
    func scrollActiveTabIntoView(span: (CGFloat, CGFloat)? = nil, contentWidth: CGFloat? = nil) {
        guard let strip = tabScrollView, let stack = tabStack, !isVerticalTabs else { return }
        let clip = strip.contentView
        var itemSpan = span
        if itemSpan == nil, let view = tabViews[activeTab.id], view.superview === stack {
            itemSpan = (view.frame.minX, view.frame.maxX)
        }
        let content = contentWidth ?? stack.frame.width
        var target = min(clip.bounds.origin.x, max(0, content - clip.bounds.width))
        if let range = itemSpan {
            target = TabWidths.scrollOrigin(current: target, itemMin: range.0, itemMax: range.1,
                                            viewport: clip.bounds.width, contentWidth: content, margin: 12)
        }
        if abs(target - clip.bounds.origin.x) > 0.5 {
            clip.setBoundsOrigin(NSPoint(x: target, y: 0))
            strip.reflectScrolledClipView(clip)
        }
        updateTabStripFades(contentWidth: content, viewport: clip.bounds.width, originX: clip.bounds.origin.x)
    }

    private func setTabWidth(_ view: NSView, _ width: CGFloat) {
        if let c = view.constraints.first(where: { $0.identifier == "onyxTabWidth" }) {
            if c.constant != width { c.constant = width }
        } else {
            let c = view.widthAnchor.constraint(equalToConstant: width)
            c.identifier = "onyxTabWidth"
            c.isActive = true
        }
    }

    /// Soft fades at the strip's ends while tabs are scrolled out of view there.
    func updateTabStripFades(contentWidth: CGFloat? = nil, viewport: CGFloat? = nil, originX: CGFloat? = nil) {
        guard let strip = tabScrollView, !isVerticalTabs else { return }
        strip.wantsLayer = true
        let width = viewport ?? strip.bounds.width
        let content = contentWidth ?? (tabStack?.fittingSize.width ?? 0)
        let origin = originX ?? strip.contentView.bounds.origin.x
        let fadeLeft = origin > 1, fadeRight = origin + width < content - 1
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard width > 0, fadeLeft || fadeRight else { strip.layer?.mask = nil; return }
        let mask = (strip.layer?.mask as? CAGradientLayer) ?? CAGradientLayer()
        let fade: CGFloat = min(20, width / 4)
        mask.frame = CGRect(x: 0, y: 0, width: width, height: strip.bounds.height)
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        let opaque = NSColor.black.cgColor, clear = NSColor.clear.cgColor
        mask.colors = [fadeLeft ? clear : opaque, opaque, opaque, fadeRight ? clear : opaque]
        mask.locations = [0, NSNumber(value: Double(fade / width)), NSNumber(value: Double(1 - fade / width)), 1]
        strip.layer?.mask = mask
    }

    // MARK: Overflow menu
    func buildTabOverflowMenu() -> NSMenu {
        let menu = NSMenu(title: "Tabs")
        var lastGroup: UUID?
        var lastPinned = false
        for (i, tab) in tabs.enumerated() {
            if tab.isPinned != lastPinned, i > 0 { menu.addItem(.separator()) }
            lastPinned = tab.isPinned
            if tab.groupID != lastGroup {
                lastGroup = tab.groupID
                if let gid = tab.groupID, let group = tabGroups[gid] {
                    let header = NSMenuItem(title: group.name.isEmpty ? "Group" : group.name, action: nil, keyEquivalent: "")
                    header.isEnabled = false
                    header.image = Self.dotImage(TabMotion.groupColor(group.color))
                    menu.addItem(header)
                }
            }
            let title = tab.title.count > 60 ? String(tab.title.prefix(58)) + "…" : tab.title
            let item = NSMenuItem(title: title.isEmpty ? "Untitled" : title, action: #selector(overflowMenuSelect(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.state = i == activeTabIndex ? .on : .off
            item.image = Self.menuIcon(tab.favicon)
            menu.addItem(item)
        }
        return menu
    }

    @objc func showTabOverflowMenu(_ sender: Any?) {
        guard let button = tabOverflowBtn else { return }
        buildTabOverflowMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc func overflowMenuSelect(_ sender: NSMenuItem) { selectTab(at: sender.tag) }

    private static func menuIcon(_ image: NSImage?) -> NSImage {
        let source = image ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: 16, height: 16))
        let out = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            source.draw(in: rect.insetBy(dx: 1, dy: 1), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        return out
    }

    static func dotImage(_ color: NSColor, size: CGFloat = 10) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }

    // MARK: Drag to reorder
    /// Moves the dragged tab to the slot under the pointer. The tab model changes live and the
    /// neighbours slide aside (the stack's arranged positions animate); pins and group ranges hold.
    func dragTab(_ item: TabItemView, event: NSEvent) {
        let vertical = isVerticalTabs
        let point = tabStack.convert(event.locationInWindow, from: nil)
        let visibleOthers = tabs.filter { $0.id != item.tab.id }.compactMap { t -> (BrowserTab, NSView)? in
            guard let v = tabViews[t.id], v.superview != nil else { return nil }
            return (t, v)
        }
        let samePinned = visibleOthers.filter { $0.0.isPinned == item.tab.isPinned }
        let mids: [CGFloat] = samePinned.map { pair in
            let r = tabStack.convert(pair.1.bounds, from: pair.1)
            if vertical { return tabStack.isFlipped ? r.midY : tabStack.bounds.height - r.midY }
            return r.midX
        }
        var position = vertical ? (tabStack.isFlipped ? point.y : tabStack.bounds.height - point.y) : point.x
        // Pinned favicons in the sidebar sit in rows: order them by row, then by x.
        var rowMids = mids
        if vertical && item.tab.isPinned {
            rowMids = samePinned.map { pair in
                let r = tabStack.convert(pair.1.bounds, from: pair.1)
                return (tabStack.isFlipped ? r.midY : tabStack.bounds.height - r.midY) * 1000 + r.midX
            }
            let y = tabStack.isFlipped ? point.y : tabStack.bounds.height - point.y
            let rowY = samePinned.map { pair -> CGFloat in
                let r = tabStack.convert(pair.1.bounds, from: pair.1)
                return tabStack.isFlipped ? r.midY : tabStack.bounds.height - r.midY
            }
            let nearest = rowY.enumerated().min { abs($0.element - y) < abs($1.element - y) }?.element ?? y
            position = nearest * 1000 + point.x
        }
        let k = TabOrdering.insertionIndex(position: position, midpoints: rowMids)

        // Map the slot among visible tabs to an index in the full list without the dragged tab.
        let fullOthers = tabs.filter { $0.id != item.tab.id }
        let index: Int
        if k < samePinned.count, let i = fullOthers.firstIndex(where: { $0.id == samePinned[k].0.id }) {
            index = i
        } else if let last = samePinned.last, let i = fullOthers.firstIndex(where: { $0.id == last.0.id }) {
            index = i + 1
        } else {
            index = item.tab.isPinned ? 0 : fullOthers.filter(\.isPinned).count
        }
        if applyTabInfos(TabOrdering.move(tabInfos(), id: item.tab.id, to: index)) {
            renderTabs()
        }
        TabStripDrag.autoscroll(for: event, in: tabStack)
    }
}

// MARK: - Drag end
extension BrowserController {
    /// The mouse was released on a tab: a click selects it, a drag has already reordered the model.
    /// Selecting waits for the next turn of the run loop: the view handling this mouse-up stays alive.
    func finishTabPress(_ tab: BrowserTab, reordered: Bool) {
        if reordered { scheduleSessionSave() }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let index = self.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
            self.selectTab(at: index)
        }
    }
}
