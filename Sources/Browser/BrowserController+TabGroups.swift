import Cocoa
import WebKit

// MARK: - Tab model: pins, groups, mute
extension BrowserController {
    func tabInfos() -> [TabInfo] {
        tabs.map { TabInfo(id: $0.id, pinned: $0.isPinned, group: $0.groupID) }
    }

    /// Writes an ordering back to `tabs`. Returns whether anything changed. The active tab stays active.
    @discardableResult
    func applyTabInfos(_ infos: [TabInfo]) -> Bool {
        guard infos != tabInfos(), infos.count == tabs.count else { return false }
        let activeID = tabs.indices.contains(activeTabIndex) ? tabs[activeTabIndex].id : nil
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [BrowserTab] = []
        for info in infos {
            guard let tab = byID[info.id] else { return false }
            tab.isPinned = info.pinned
            tab.groupID = info.group
            next.append(tab)
        }
        tabs = next
        if let id = activeID, let i = tabs.firstIndex(where: { $0.id == id }) { activeTabIndex = i }
        return true
    }

    /// Enforces the model rules (pinned first, groups contiguous) and drops groups nobody uses.
    func normalizeTabModel() {
        for tab in tabs where tab.groupID != nil && tabGroups[tab.groupID!] == nil { tab.groupID = nil }
        applyTabInfos(TabOrdering.normalize(tabInfos()))
        let used = Set((tabs + profileTabs.values.flatMap { $0 }).compactMap(\.groupID))
        for id in tabGroups.keys where !used.contains(id) { tabGroups[id] = nil }
    }

    private func changed() {
        renderTabs()
        scheduleSessionSave()
    }

    // MARK: Pin
    func setTabPinned(_ tab: BrowserTab, _ pinned: Bool) {
        applyTabInfos(TabOrdering.setPinned(tabInfos(), id: tab.id, pinned: pinned))
        changed()
    }

    // MARK: Groups
    @discardableResult
    func createTabGroup(with members: [BrowserTab], name: String = "Group") -> UUID {
        let id = UUID()
        let color = tabGroups.count % TabGroupPalette.rgb.count
        tabGroups[id] = TabGroup(id: id, name: name, color: color, collapsed: false)
        var infos = tabInfos()
        for tab in members {
            infos = TabOrdering.add(infos, id: tab.id, toGroup: id)
        }
        applyTabInfos(infos)
        changed()
        return id
    }

    func moveTab(_ tab: BrowserTab, toGroup id: UUID) {
        guard tabGroups[id] != nil else { return }
        applyTabInfos(TabOrdering.add(tabInfos(), id: tab.id, toGroup: id))
        changed()
    }

    func removeTabFromGroup(_ tab: BrowserTab) {
        guard let gid = tab.groupID else { return }
        // Out of the group means just after its last member.
        var infos = tabInfos()
        if let from = infos.firstIndex(where: { $0.id == tab.id }) {
            var moving = infos.remove(at: from)
            moving.group = nil
            let at = infos.lastIndex { $0.group == gid }.map { $0 + 1 } ?? from
            infos.insert(moving, at: min(at, infos.count))
        }
        applyTabInfos(TabOrdering.normalize(infos))
        changed()
    }

    func ungroup(_ id: UUID) {
        for tab in tabs where tab.groupID == id { tab.groupID = nil }
        for tab in profileTabs.values.flatMap({ $0 }) where tab.groupID == id { tab.groupID = nil }
        tabGroups[id] = nil
        changed()
    }

    func closeGroup(_ id: UUID) {
        let members = tabs.filter { $0.groupID == id }
        closeTabs(members)
    }

    func toggleGroupCollapsed(_ id: UUID) {
        guard var group = tabGroups[id] else { return }
        if !group.collapsed, tabs.indices.contains(activeTabIndex), tabs[activeTabIndex].groupID == id {
            // The page on screen leaves with its tab: show a tab outside the group instead.
            let outside = tabs.indices.filter { tabs[$0].groupID != id }
            guard let target = outside.min(by: { abs($0 - activeTabIndex) < abs($1 - activeTabIndex) }) else { return }
            group.collapsed = true
            tabGroups[id] = group
            selectTab(at: target)
            scheduleSessionSave()
            return
        }
        group.collapsed.toggle()
        tabGroups[id] = group
        changed()
    }

    func renameGroup(_ id: UUID, to name: String) {
        guard tabGroups[id] != nil else { return }
        tabGroups[id]?.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        changed()
    }

    func recolorGroup(_ id: UUID, colorIndex: Int) {
        guard tabGroups[id] != nil else { return }
        tabGroups[id]?.color = TabGroupPalette.clamped(colorIndex)
        changed()
    }

    /// Asks for a group's name in a sheet.
    func promptRenameGroup(_ id: UUID) {
        guard let group = tabGroups[id], let window = window, window.attachedSheet == nil else { return }
        let field = NSTextField(string: group.name)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        let alert = NSAlert()
        alert.messageText = "Name this group"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.renameGroup(id, to: field.stringValue) }
        }
    }

    // MARK: Closing several
    func closeTabs(_ list: [BrowserTab]) {
        guard !list.isEmpty else { return }
        // Keep a surviving tab selected first, so closing the others never switches pages in between.
        let doomed = Set(list.map(\.id))
        if let survivor = tabs.firstIndex(where: { !doomed.contains($0.id) }), doomed.contains(activeTab.id) {
            selectTab(at: survivor)
        }
        for tab in list { closeTab(tab: tab) }
    }

    func closeOtherTabs(_ tab: BrowserTab) {
        closeTabs(tabs.filter { $0.id != tab.id && !$0.isPinned })
    }

    func closeTabsToRight(of tab: BrowserTab) {
        guard let i = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        closeTabs(tabs[(i + 1)...].filter { !$0.isPinned })
    }

    // MARK: Mute
    func toggleMute(_ tab: BrowserTab) {
        guard TabAudio.isSupported(tab.webView) else { return }
        tab.isMuted.toggle()
        TabAudio.setMuted(tab.webView, tab.isMuted)
        refreshTabAudio(tab)
    }

    /// Watches a tab's audio. Does nothing where WebKit lacks the private selectors.
    func watchAudio(of tab: BrowserTab) {
        tab.audioWatcher = TabAudioWatcher(webView: tab.webView) { [weak self, weak tab] in
            guard let self = self, let tab = tab else { return }
            tab.isAudible = TabAudio.isPlaying(tab.webView)
            self.refreshTabAudio(tab)
        }
    }

    // MARK: Menus
    private func menuTab(_ sender: NSMenuItem) -> BrowserTab { (sender.representedObject as? BrowserTab) ?? activeTab }

    private func item(_ title: String, _ action: Selector, _ tab: BrowserTab, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = tab
        item.isEnabled = enabled
        return item
    }

    func tabContextMenu(for tab: BrowserTab) -> NSMenu {
        let menu = NSMenu(title: "Tab Options")
        menu.autoenablesItems = false
        menu.addItem(item(tab.isPinned ? "Unpin Tab" : "Pin Tab", #selector(tabMenuTogglePin(_:)), tab))
        if TabAudio.isSupported(tab.webView) {
            menu.addItem(item(tab.isMuted ? "Unmute Tab" : "Mute Tab", #selector(tabMenuToggleMute(_:)), tab))
        }
        menu.addItem(.separator())
        if !tab.isPinned {
            menu.addItem(item("Move to New Group", #selector(tabMenuNewGroup(_:)), tab))
            let others = tabGroups.values.filter { $0.id != tab.groupID }
                .filter { g in tabs.contains { $0.groupID == g.id } }
            if !others.isEmpty {
                let sub = NSMenu(title: "Move to Group")
                for group in others.sorted(by: { $0.name < $1.name }) {
                    let it = item(group.name.isEmpty ? "Group" : group.name, #selector(tabMenuMoveToGroup(_:)), tab)
                    it.tag = group.color
                    it.toolTip = group.id.uuidString
                    it.image = Self.dotImage(TabMotion.groupColor(group.color))
                    sub.addItem(it)
                }
                let parent = NSMenuItem(title: "Move to Group", action: nil, keyEquivalent: "")
                parent.submenu = sub
                menu.addItem(parent)
            }
            if tab.groupID != nil { menu.addItem(item("Remove from Group", #selector(tabMenuRemoveFromGroup(_:)), tab)) }
            menu.addItem(.separator())
        }
        menu.addItem(item("Reload Tab", #selector(tabMenuReload(_:)), tab))
        menu.addItem(item("Duplicate Tab", #selector(tabMenuDuplicate(_:)), tab))
        menu.addItem(item("Copy Link", #selector(tabMenuCopyLink(_:)), tab))
        menu.addItem(.separator())
        menu.addItem(item("Close Tab", #selector(tabMenuClose(_:)), tab))
        let hasOthers = tabs.contains { $0.id != tab.id && !$0.isPinned }
        menu.addItem(item("Close Other Tabs", #selector(tabMenuCloseOthers(_:)), tab, enabled: hasOthers))
        let hasRight = tabs.firstIndex(where: { $0.id == tab.id }).map { i in tabs[(i + 1)...].contains { !$0.isPinned } } ?? false
        menu.addItem(item("Close Tabs to the Right", #selector(tabMenuCloseRight(_:)), tab, enabled: hasRight))
        return menu
    }

    func groupContextMenu(for id: UUID) -> NSMenu? {
        guard let group = tabGroups[id] else { return nil }
        let menu = NSMenu(title: "Group")
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = self
            it.representedObject = id
            menu.addItem(it)
            return it
        }
        _ = add(group.collapsed ? "Expand Group" : "Collapse Group", #selector(groupMenuToggle(_:)))
        _ = add("Rename Group…", #selector(groupMenuRename(_:)))
        let colors = NSMenu(title: "Color")
        for (i, name) in TabGroupPalette.names.enumerated() {
            let it = NSMenuItem(title: name, action: #selector(groupMenuColor(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = id
            it.tag = i
            it.image = Self.dotImage(TabMotion.groupColor(i))
            it.state = i == group.color ? .on : .off
            colors.addItem(it)
        }
        let colorItem = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
        colorItem.submenu = colors
        menu.addItem(colorItem)
        menu.addItem(.separator())
        _ = add("Ungroup", #selector(groupMenuUngroup(_:)))
        _ = add("Close Group", #selector(groupMenuClose(_:)))
        return menu
    }

    @objc func tabMenuTogglePin(_ s: NSMenuItem) { let t = menuTab(s); setTabPinned(t, !t.isPinned) }
    @objc func tabMenuToggleMute(_ s: NSMenuItem) { toggleMute(menuTab(s)) }
    @objc func tabMenuNewGroup(_ s: NSMenuItem) {
        let id = createTabGroup(with: [menuTab(s)])
        promptRenameGroup(id)
    }
    @objc func tabMenuMoveToGroup(_ s: NSMenuItem) {
        if let id = s.toolTip.flatMap(UUID.init(uuidString:)) { moveTab(menuTab(s), toGroup: id) }
    }
    @objc func tabMenuRemoveFromGroup(_ s: NSMenuItem) { removeTabFromGroup(menuTab(s)) }
    @objc func tabMenuReload(_ s: NSMenuItem) { menuTab(s).webView.reload() }
    @objc func tabMenuDuplicate(_ s: NSMenuItem) { duplicateTab(menuTab(s)) }
    @objc func tabMenuCopyLink(_ s: NSMenuItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(menuTab(s).url.absoluteString, forType: .string)
    }
    @objc func tabMenuClose(_ s: NSMenuItem) { closeTabAnimated(menuTab(s)) }
    @objc func tabMenuCloseOthers(_ s: NSMenuItem) { closeOtherTabs(menuTab(s)) }
    @objc func tabMenuCloseRight(_ s: NSMenuItem) { closeTabsToRight(of: menuTab(s)) }

    private func groupID(_ s: NSMenuItem) -> UUID? { s.representedObject as? UUID }
    @objc func groupMenuToggle(_ s: NSMenuItem) { if let id = groupID(s) { toggleGroupCollapsed(id) } }
    @objc func groupMenuRename(_ s: NSMenuItem) { if let id = groupID(s) { promptRenameGroup(id) } }
    @objc func groupMenuColor(_ s: NSMenuItem) { if let id = groupID(s) { recolorGroup(id, colorIndex: s.tag) } }
    @objc func groupMenuUngroup(_ s: NSMenuItem) { if let id = groupID(s) { ungroup(id) } }
    @objc func groupMenuClose(_ s: NSMenuItem) { if let id = groupID(s) { closeGroup(id) } }

    // Menu bar (Tab menu): these act on the tab on screen.
    @objc func menuToggleActiveTabPin() { setTabPinned(activeTab, !activeTab.isPinned) }
    @objc func menuToggleActiveTabMute() { toggleMute(activeTab) }
    @objc func menuNewGroupFromActiveTab() { promptRenameGroup(createTabGroup(with: [activeTab])) }
    @objc func menuRemoveActiveTabFromGroup() { removeTabFromGroup(activeTab) }
    @objc func menuDuplicateActiveTab() { duplicateTab(activeTab) }
    @objc func menuCloseOtherTabs() { closeOtherTabs(activeTab) }
    @objc func menuCloseTabsToRight() { closeTabsToRight(of: activeTab) }

    /// ⌃1 to ⌃8 select that tab, ⌃9 the last one (⌘1 to ⌘9 open bookmarks).
    @objc func menuSelectTabSlot(_ sender: NSMenuItem) {
        guard !isShowingSheet, !tabs.isEmpty else { return }
        selectTab(at: sender.tag >= 8 ? tabs.count - 1 : min(sender.tag, tabs.count - 1))
    }
}
