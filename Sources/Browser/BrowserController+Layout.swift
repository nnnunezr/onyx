import Cocoa
import WebKit

extension NSColor {
    /// 0xRRGGBB, as themes store colors.
    convenience init(rgb: Int) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

// MARK: - Themes
extension BrowserController {
    var theme: OnyxTheme { OnyxTheme.named(UserDefaults.standard.string(forKey: "OnyxTheme")) }

    var themeScript: String {
        "if (window.setOnyxTheme) window.setOnyxTheme({ page: '\(OnyxTheme.css(theme.page))', accent: '\(OnyxTheme.css(theme.accent))' });"
    }

    func setTheme(_ id: String) {
        UserDefaults.standard.set(OnyxTheme.named(id).id, forKey: "OnyxTheme")
        applyTheme(animated: true)
        for tab in tabs where isInternalPageURL(tab.webView.url ?? tab.url) {
            tab.webView.evaluateJavaScript(themeScript, completionHandler: nil)
        }
    }

    func applyTheme(animated: Bool) {
        let theme = self.theme
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = animated ? 0.3 : 0
            Motion.prepare(ctx)
            window?.backgroundColor = NSColor(rgb: theme.panel)
            for view in [titlebarBand, tabBar, topBar, sidebar] {
                view?.layer?.backgroundColor = NSColor(rgb: theme.chrome).cgColor
            }
            bookmarksBar.layer?.backgroundColor = NSColor(rgb: theme.panel).cgColor
            webContainerView.layer?.backgroundColor = NSColor(rgb: theme.page).cgColor
            searchContainer.layer?.backgroundColor = NSColor(rgb: theme.field).cgColor
            progressBar.fillColor = NSColor(rgb: theme.accent)
            progressBar.layer?.shadowColor = NSColor(rgb: theme.accent).cgColor
        }
    }
}

// MARK: - Vertical tabs and compact mode
extension BrowserController {
    static let sidebarWidth: CGFloat = 232
    private static let toolbarHeight: CGFloat = 40

    var isVerticalTabs: Bool { UserDefaults.standard.bool(forKey: "OnyxVerticalTabs") }
    var isCompactMode: Bool { UserDefaults.standard.bool(forKey: "OnyxCompactMode") }

    /// Builds the sidebar (empty and zero-wide until vertical tabs are on).
    func setupSidebar(in contentView: NSView) {
        sidebar = NSView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.wantsLayer = true
        sidebar.layer?.masksToBounds = true
        contentView.addSubview(sidebar, positioned: .above, relativeTo: webContainerView)

        let newTab = TabBarIconButton(symbol: "plus", title: "New Tab", tooltip: "New Tab (⌘T)", target: self,
                                      action: #selector(newTabClicked), size: NSSize(width: 0, height: 28))
        sidebar.addSubview(newTab)

        sideStack = NSStackView()
        sideStack.translatesAutoresizingMaskIntoConstraints = false
        sideStack.orientation = .vertical
        sideStack.alignment = .centerX
        sideStack.spacing = 6
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let clip = FlippedClipView()
        clip.drawsBackground = false
        clip.documentView = sideStack
        scroll.contentView = clip
        sidebar.addSubview(scroll)

        sidebarWidthConstraint = sidebar.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: bookmarksBar.bottomAnchor),
            sidebar.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            sidebarWidthConstraint,
            newTab.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 8),
            newTab.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16),
            newTab.trailingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: Self.sidebarWidth - 16),
            scroll.topAnchor.constraint(equalTo: newTab.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            // A fixed width keeps the tabs from squeezing while the sidebar slides.
            scroll.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),
            scroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            sideStack.topAnchor.constraint(equalTo: clip.topAnchor),
            sideStack.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            sideStack.widthAnchor.constraint(equalTo: clip.widthAnchor)
        ])
    }

    func setVerticalTabs(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "OnyxVerticalTabs")
        useTabStack(vertical: enabled)
        renderTabs()
        applyChromeLayout(animated: true)
    }

    /// `tabStack` is whichever row of tabs is on screen; rendering and dragging only know it.
    func useTabStack(vertical: Bool) {
        tabStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        tabViews.values.forEach { $0.removeFromSuperview() }
        tabViews = [:]
        groupChips.values.forEach { $0.removeFromSuperview() }
        groupChips = [:]
        pinnedRows.forEach { $0.removeFromSuperview() }
        pinnedRows = []
        tabScrollView?.layer?.mask = nil
        tabStack = vertical ? sideStack : topTabStack
    }

    func setCompactMode(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "OnyxCompactMode")
        isChromeRevealed = false
        isSidebarRevealed = false
        applyChromeLayout(animated: true)
    }

    /// Places the tab row, toolbar, sidebar and page for the current modes. In compact mode the
    /// bars slide out of sight and come back over the page, so the page never reflows.
    func applyChromeLayout(animated: Bool) {
        let vertical = isVerticalTabs, compact = isCompactMode
        let shown = !compact || isChromeRevealed
        let tabRow: CGFloat = vertical ? 0 : Self.tabRowHeight
        let chromeHeight = tabRow + Self.toolbarHeight + bookmarksBarHeightConstraint.constant
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = animated ? 0.3 : 0
            ctx.timingFunction = Motion.drawer
            Motion.prepare(ctx)
            tabBarHeightConstraint.constant = tabRow
            chromeTopConstraint.constant = shown ? 0 : -chromeHeight
            NSLayoutConstraint.deactivate([webTopToBookmarks, webTopToTitlebar, webLeadingToSidebar, webLeadingToEdge])
            NSLayoutConstraint.activate([compact ? webTopToTitlebar : webTopToBookmarks,
                                         vertical && !compact ? webLeadingToSidebar : webLeadingToEdge])
            sidebarWidthConstraint.constant = vertical && (!compact || isSidebarRevealed) ? Self.sidebarWidth : 0
            tabBar.alphaValue = shown && !vertical ? 1 : 0
            topBar.alphaValue = shown ? 1 : 0
            bookmarksBar.alphaValue = shown && bookmarksBarHeightConstraint.constant > 0 ? 1 : 0
            window?.contentView?.layoutSubtreeIfNeeded()
        }
        layoutTabStrip()
    }

    /// Pass `animated: false` before anchoring a popover, so it lands on the button's final place.
    func revealChrome(animated: Bool = true) {
        guard isCompactMode, !isChromeRevealed else { return }
        isChromeRevealed = true
        applyChromeLayout(animated: animated)
    }

    /// Compact mode: the pointer at the top edge brings the bars back, at the left edge the sidebar.
    func setupCompactTracking() {
        window?.acceptsMouseMovedEvents = true
        NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            if let self = self, event.window === self.window {
                self.compactPointerMoved(to: event.locationInWindow)
            }
            return event
        }
    }

    func compactPointerMoved(to point: NSPoint) {
        guard isCompactMode, let window = window else { return }
        let fromTop = window.frame.height - point.y
        let titlebar = window.frame.height - window.contentLayoutRect.height
        let bars = (isVerticalTabs ? 0 : Self.tabRowHeight) + Self.toolbarHeight + bookmarksBarHeightConstraint.constant
        var chrome = isChromeRevealed, side = isSidebarRevealed
        if fromTop < titlebar + 6 {
            chrome = true
        } else if fromTop > titlebar + bars + 24, searchField.currentEditor() == nil, window.attachedSheet == nil,
                  window.childWindows?.contains(where: { String(describing: type(of: $0)).contains("Popover") }) != true {
            chrome = false
        }
        if isVerticalTabs {
            if point.x < 8 { side = true } else if point.x > Self.sidebarWidth + 24 { side = false }
        }
        guard chrome != isChromeRevealed || side != isSidebarRevealed else { return }
        isChromeRevealed = chrome
        isSidebarRevealed = side
        applyChromeLayout(animated: true)
    }
}

// MARK: - Menu checkmarks
extension BrowserController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(menuToggleVerticalTabs): item.state = isVerticalTabs ? .on : .off
        case #selector(menuToggleCompactMode): item.state = isCompactMode ? .on : .off
        case #selector(menuChooseTheme(_:)): item.state = (item.representedObject as? String) == theme.id ? .on : .off
        case #selector(menuToggleActiveTabPin): item.title = activeTab.isPinned ? "Unpin Tab" : "Pin Tab"
        case #selector(menuToggleActiveTabMute):
            let supported = TabAudio.isSupported(activeTab.webView)
            item.isHidden = !supported
            item.title = activeTab.isMuted ? "Unmute Tab" : "Mute Tab"
        case #selector(menuRemoveActiveTabFromGroup): return activeTab.groupID != nil
        case #selector(menuNewGroupFromActiveTab): return !activeTab.isPinned
        case #selector(menuCloseOtherTabs): return tabs.contains { $0.id != activeTab.id && !$0.isPinned }
        case #selector(menuCloseTabsToRight):
            return tabs.firstIndex(where: { $0.id == activeTab.id }).map { i in tabs[(i + 1)...].contains { !$0.isPinned } } ?? false
        default: break
        }
        return true
    }

    @objc func menuToggleVerticalTabs() { setVerticalTabs(!isVerticalTabs) }
    @objc func menuToggleCompactMode() { setCompactMode(!isCompactMode) }
    @objc func menuChooseTheme(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { setTheme(id) }
    }
}

// MARK: - Tab motion
extension BrowserController {
    /// A tab that just opened grows into place.
    func animateTabAppearing(_ view: NSView) {
        guard !Motion.reduceMotion else { return }
        view.layoutSubtreeIfNeeded()
        Motion.centerScale(view.layer, scales: [0.86, 1.02, 1.0], keyTimes: [0, 0.7, 1], duration: 0.22,
                           timing: Motion.drawer, key: "appear")
        Motion.fadeIn(view.layer, from: 0, duration: 0.22)
    }

    /// Closing from the tab's button fades it first; the neighbours then slide over.
    func closeTabAnimated(_ tab: BrowserTab) {
        guard !Motion.reduceMotion, tabs.count > 1, let view = tabViews[tab.id], view.superview != nil else {
            return closeTab(tab: tab)
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = Motion.drawer
            ctx.allowsImplicitAnimation = true
            view.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.closeTab(tab: tab)
        })
    }
}
