import Cocoa
import WebKit
import UniformTypeIdentifiers

/// Carries a "move to folder" choice through a menu item.
final class BookmarkMoveRequest: NSObject {
    let id: String
    let parent: String?
    init(id: String, parent: String?) { self.id = id; self.parent = parent }
}

extension BrowserController {
    // MARK: - Bookmarks Management & Actions
    var bookmarkStrip: BookmarkStripView? { bookmarksBar?.strip }

    /// Opens a bookmark (or Cmd-click: in a new tab).
    func activateBookmark(_ item: BookmarkItem, newTab: Bool = false) {
        guard !item.isFolder, let url = URL(string: item.urlString), url.scheme != nil else { return }
        if newTab { createNewTab(url: url) } else { loadURL(url) }
    }

    /// Cmd+1 to Cmd+9: top-level bookmarks in order, folders skipped.
    func openBookmarkIndex(_ idx: Int) {
        let slots = BookmarkTree.slotItems(bookmarks)
        guard idx >= 0, idx < slots.count else { return }
        activateBookmark(slots[idx])
    }

    @objc func toggleBookmarksBar() {
        let isVisible = bookmarksBarHeightConstraint.constant > 0
        setBookmarksBarVisible(!isVisible)
    }

    func setBookmarksBarVisible(_ show: Bool) {
        let currentlyVisible = bookmarksBarHeightConstraint.constant > 0
        guard show != currentlyVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            Motion.prepare(ctx)
            ctx.timingFunction = Motion.drawer
            self.bookmarksBarHeightConstraint.animator().constant = show ? BookmarkBarMetrics.height : 0
            self.bookmarksBar.animator().alphaValue = show ? 1.0 : 0.0
        }, completionHandler: { [weak self] in
            // Compact mode slides the bars by their total height, which just changed.
            self?.applyChromeLayout(animated: false)
        })
        UserDefaults.standard.set(show, forKey: "OnyxShowBookmarksBar")
    }

    @objc func manageBookmarksButtonClicked(_ sender: NSButton) {
        showBookmarksBarMenu(at: NSPoint(x: sender.bounds.minX, y: sender.bounds.minY), in: sender)
    }

    /// Builds the strip on first use and retires the old stack and "..." button (UI.swift creates them).
    @discardableResult
    func ensureBookmarkStrip() -> BookmarkStripView? {
        guard let bar = bookmarksBar else { return nil }
        if let s = bar.strip { return s }
        let strip = BookmarkStripView(frame: .zero)
        strip.translatesAutoresizingMaskIntoConstraints = false
        strip.controller = self
        strip.overflowButton.onClick = { [weak self] button, _ in self?.showOverflowMenu(from: button) }
        if let sep = bookmarksSeparator { bar.addSubview(strip, positioned: .below, relativeTo: sep) } else { bar.addSubview(strip) }
        NSLayoutConstraint.activate([
            strip.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            strip.topAnchor.constraint(equalTo: bar.topAnchor),
            strip.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        bar.strip = strip
        bar.toolTip = nil
        bookmarksStack?.isHidden = true
        manageBookmarksBtn?.isHidden = true
        return strip
    }

    func loadSavedBookmarks() {
        let result = Persistence.loadList(BookmarkItem.self, key: "OnyxBookmarks")
        if let problem = result.problem {
            // Raw data is already in Onyx/recovery. Show what survived (or the defaults); nothing is
            // written back until the user edits bookmarks.
            startupNotices.append(problem.userMessage)
            bookmarks = result.items.isEmpty ? BrowserController.defaultBookmarks : result.items
        } else if UserDefaults.standard.data(forKey: "OnyxBookmarks") == nil {
            bookmarks = BrowserController.defaultBookmarks
        } else {
            bookmarks = result.items
        }
    }
    
    func saveBookmarks() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: "OnyxBookmarks")
        }
    }
    
    func loadBrowsingHistory() {
        let result = Persistence.loadList(BrowsingHistoryItem.self, key: "OnyxBrowsingHistory")
        browsingHistory = result.items
        if let problem = result.problem {
            startupNotices.append(problem.userMessage)
            // History autosaves on every page load. Only allow that to replace the unreadable value
            // once its raw bytes are safely in Onyx/recovery.
            historySavingBlocked = problem.backupURL == nil
        }
    }
    
    func saveBrowsingHistory() {
        guard !historySavingBlocked else { return }
        if let data = try? JSONEncoder().encode(browsingHistory) {
            UserDefaults.standard.set(data, forKey: "OnyxBrowsingHistory")
        }
    }
    
    func addBrowsingHistory(title: String, url: URL) {
        let urlStr = url.absoluteString
        guard !urlStr.isEmpty, !url.isFileURL, !urlStr.contains("startpage.html"), !urlStr.contains("settings.html"), url.scheme == "http" || url.scheme == "https" else { return }
        let displayTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (url.host ?? urlStr) : title
        browsingHistory.removeAll { $0.urlString == urlStr }
        browsingHistory.insert(BrowsingHistoryItem(title: displayTitle, urlString: urlStr, timestamp: Date()), at: 0)
        if browsingHistory.count > 300 {
            browsingHistory = Array(browsingHistory.prefix(300))
        }
        saveBrowsingHistory()
    }
    
    func renderBookmarks() {
        guard let strip = ensureBookmarkStrip() else { return }
        hoveredBookmarkButton = nil
        let top = BookmarkTree.children(of: nil, in: bookmarks)
        let slotIds = BookmarkTree.slotItems(bookmarks).map { $0.id }
        let buttons = top.map { item -> BookmarkButton in
            let slot = slotIds.firstIndex(of: item.id).map { "⌘\($0 + 1)" } ?? ""
            let btn = BookmarkButton(bookmark: item, shortcut: slot)
            btn.onClick = { [weak self] button, flags in self?.bookmarkClicked(button, flags: flags) }
            btn.onOpenInNewTab = { [weak self] it in self?.activateBookmark(it, newTab: true) }
            btn.onEdit = { [weak self] it in self?.showEditBookmarkModal(it) }
            btn.onContextMenu = { [weak self] b in self?.createItemMenu(for: b.bookmark) }
            return btn
        }
        bookmarkButtons = buttons
        strip.setItems(buttons)
        updateActiveBookmarkHighlight()
        fetchMissingBookmarkFavicons()
    }

    func bookmarkClicked(_ button: BookmarkButton, flags: NSEvent.ModifierFlags) {
        if button.bookmark.isFolder {
            let menu = buildFolderMenu(button.bookmark.id)
            button.isMenuOpen = true
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
            button.isMenuOpen = false
            button.setHovered(false)
        } else {
            activateBookmark(button.bookmark, newTab: flags.contains(.command))
        }
    }

    func showOverflowMenu(from button: BookmarkButton) {
        guard let strip = bookmarkStrip else { return }
        let menu = NSMenu(title: "More Bookmarks")
        menu.autoenablesItems = false
        appendMenuItems(strip.hiddenItems, to: menu)
        button.isMenuOpen = true
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
        button.isMenuOpen = false
        button.setHovered(false)
    }

    // MARK: Favicons
    func bookmarkHost(_ item: BookmarkItem) -> String? {
        if let h = URL(string: item.urlString)?.host, !h.isEmpty { return h }
        return item.domain.isEmpty ? nil : item.domain
    }

    /// Asks each bookmarked site for its own /favicon.ico once (cached on disk; misses wait 24 h).
    func fetchMissingBookmarkFavicons() {
        var asked = Set<String>()
        for item in bookmarks where !item.isFolder {
            guard let url = URL(string: item.urlString), url.scheme == "http" || url.scheme == "https",
                  let host = url.host?.lowercased(), !asked.contains(host),
                  FaviconManager.shared.cachedFavicon(for: host) == nil,
                  let icon = URL(string: "\(url.scheme!)://\(host)/favicon.ico") else { continue }
            asked.insert(host)
            FaviconManager.shared.fetchFirstValidFavicon(from: [icon], forHost: host) { [weak self] image in
                guard image != nil else { return }
                DispatchQueue.main.async {
                    for b in self?.bookmarkButtons ?? [] where b.faviconHost?.lowercased() == host { b.refreshIcon() }
                }
            }
        }
    }

    // MARK: Changes (every edit goes through here: save, redraw, refresh the manager)
    func commitBookmarks(_ updated: [BookmarkItem]) {
        hoveredBookmarkButton = nil
        bookmarks = updated
        saveBookmarks()
        renderBookmarks()
        refreshBookmarkManagerList()
    }

    func deleteBookmark(id: String) {
        guard let item = bookmarks.first(where: { $0.id == id }) else { return }
        if item.isFolder { confirmDeleteFolder(id) } else { commitBookmarks(BookmarkTree.deleting(id, in: bookmarks)) }
    }

    func moveBookmark(_ id: String, toParent parent: String?, before: String? = nil) {
        guard let moved = BookmarkTree.moving(id, toParent: parent, before: before, in: bookmarks), moved != bookmarks else { return }
        commitBookmarks(moved)
    }

    @discardableResult
    func addBookmark(title: String, urlString: String, parent: String? = nil, before: String? = nil) -> BookmarkItem {
        let item = BookmarkItem(title: title, urlString: urlString, iconName: iconNameForURL(urlString))
        var list = bookmarks
        list.append(item)
        if parent != nil || before != nil, let placed = BookmarkTree.moving(item.id, toParent: parent, before: before, in: list) { list = placed }
        commitBookmarks(list)
        return item
    }

    func performBookmarkDrop(_ payload: BookmarkPasteboard.Payload, target: BookmarkDropTarget, items: [BookmarkItem]) -> Bool {
        let parent: String?
        let before: String?
        switch target {
        case .folder(let i):
            guard i < items.count else { return false }
            parent = items[i].id; before = nil
        case .insert(let i):
            parent = nil; before = i < items.count ? items[i].id : nil
        }
        switch payload {
        case .existing(let id):
            guard let moved = BookmarkTree.moving(id, toParent: parent, before: before, in: bookmarks) else { return false }
            if moved != bookmarks { commitBookmarks(moved) }
            return true
        case .links(let links):
            var list = bookmarks
            for l in links {
                let item = BookmarkItem(title: l.title, urlString: l.url, iconName: iconNameForURL(l.url))
                list.append(item)
                if let placed = BookmarkTree.moving(item.id, toParent: parent, before: before, in: list) { list = placed }
            }
            commitBookmarks(list)
            return true
        }
    }

    // MARK: Folders
    func promptNewFolder(parent: String? = nil) {
        promptFolderName(title: "New Folder", message: "Name the folder:", button: "Create", initial: "New Folder") { [weak self] name in
            guard let self = self else { return }
            self.createFolder(named: name, parent: parent)
        }
    }

    @discardableResult
    func createFolder(named name: String, parent: String? = nil) -> BookmarkItem {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = BookmarkItem.folder(title: clean.isEmpty ? "New Folder" : clean, parentId: parent)
        commitBookmarks(bookmarks + [folder])
        return folder
    }

    func renameFolder(_ id: String, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        var list = bookmarks
        list[idx].title = clean
        commitBookmarks(list)
    }

    func showRenameFolderModal(_ item: BookmarkItem) {
        promptFolderName(title: "Rename Folder", message: "Enter a new name:", button: "Save", initial: item.title) { [weak self] name in
            self?.renameFolder(item.id, to: name)
        }
    }

    private func promptFolderName(title: String, message: String, button: String, initial: String, done: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.stringValue = initial
        alert.accessoryView = input
        guard let win = window else { return }
        alert.window.initialFirstResponder = input
        alert.beginSheetModal(for: win) { resp in
            if resp == .alertFirstButtonReturn { done(input.stringValue) }
        }
    }

    func deleteFolder(_ id: String, keepContents: Bool) {
        commitBookmarks(keepContents ? BookmarkTree.deletingFolderKeepingContents(id, in: bookmarks) : BookmarkTree.deleting(id, in: bookmarks))
    }

    func confirmDeleteFolder(_ id: String) {
        guard let folder = bookmarks.first(where: { $0.id == id }) else { return }
        let count = BookmarkTree.descendantIds(of: id, in: bookmarks).count
        guard count > 0, let win = window else { deleteFolder(id, keepContents: false); return }
        let nested = BookmarkTree.parents(bookmarks)[id] != nil
        let alert = NSAlert()
        alert.messageText = "Delete \u{201C}\(folder.title)\u{201D}?"
        alert.informativeText = "It holds \(count) item\(count == 1 ? "" : "s"). You can keep them or delete them with the folder."
        alert.alertStyle = .warning
        alert.addButton(withTitle: nested ? "Move Contents Up" : "Move Contents to Bar")
        let del = alert.addButton(withTitle: "Delete Folder and Contents")
        del.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: win) { [weak self] resp in
            if resp == .alertFirstButtonReturn { self?.deleteFolder(id, keepContents: true) }
            else if resp == .alertSecondButtonReturn { self?.deleteFolder(id, keepContents: false) }
        }
    }

    func openAllInFolder(_ id: String) {
        let items = BookmarkTree.bookmarks(under: id, in: bookmarks).compactMap { it -> URL? in
            guard let u = URL(string: it.urlString), u.scheme != nil else { return nil }
            return u
        }
        guard !items.isEmpty else { return }
        let go = { for (i, u) in items.enumerated() { self.createNewTab(url: u, switchTo: i == 0) } }
        guard items.count > 12, let win = window else { go(); return }
        let alert = NSAlert()
        alert.messageText = "Open \(items.count) tabs?"
        alert.informativeText = "This folder has \(items.count) bookmarks."
        alert.addButton(withTitle: "Open All")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: win) { resp in if resp == .alertFirstButtonReturn { go() } }
    }

    // MARK: Menus
    private func symbol(_ name: String, size: CGFloat = 12) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular))
    }

    private func menuIcon(for item: BookmarkItem) -> NSImage? {
        if item.isFolder { return symbol("folder", size: 11) }
        if let host = bookmarkHost(item), let fav = FaviconManager.shared.cachedFavicon(for: host), let copy = fav.copy() as? NSImage {
            copy.size = NSSize(width: 14, height: 14)
            return copy
        }
        return symbol(item.iconName, size: 11) ?? symbol("globe", size: 11)
    }

    func appendMenuItems(_ items: [BookmarkItem], to menu: NSMenu) {
        for item in items {
            if item.isFolder {
                let mi = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                mi.image = menuIcon(for: item)
                mi.submenu = buildFolderMenu(item.id)
                menu.addItem(mi)
            } else {
                let mi = NSMenuItem(title: item.title, action: #selector(menuOpenBookmarkItem(_:)), keyEquivalent: "")
                mi.target = self
                mi.representedObject = item.id
                mi.image = menuIcon(for: item)
                mi.toolTip = item.urlString
                menu.addItem(mi)
            }
        }
    }

    func buildFolderMenu(_ folderId: String) -> NSMenu {
        let menu = NSMenu(title: bookmarks.first(where: { $0.id == folderId })?.title ?? "Folder")
        menu.autoenablesItems = false
        let kids = BookmarkTree.children(of: folderId, in: bookmarks)
        if kids.isEmpty {
            let empty = NSMenuItem(title: "Empty", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return menu
        }
        appendMenuItems(kids, to: menu)
        if !BookmarkTree.bookmarks(under: folderId, in: bookmarks).isEmpty {
            menu.addItem(.separator())
            let all = NSMenuItem(title: "Open All in New Tabs", action: #selector(menuOpenAllInFolder(_:)), keyEquivalent: "")
            all.target = self
            all.representedObject = folderId
            menu.addItem(all)
        }
        return menu
    }

    @objc func menuOpenBookmarkItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = bookmarks.first(where: { $0.id == id }) else { return }
        let newTab = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
        activateBookmark(item, newTab: newTab)
    }

    @objc func menuOpenAllInFolder(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { openAllInFolder(id) }
    }

    /// Right-click menu for one bar item.
    func createItemMenu(for item: BookmarkItem) -> NSMenu {
        let menu = NSMenu(title: item.title)
        menu.autoenablesItems = false
        func add(_ title: String, _ sel: Selector) {
            let mi = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            mi.target = self
            mi.representedObject = item.id
            menu.addItem(mi)
        }
        if item.isFolder {
            add("Open All in New Tabs", #selector(menuOpenAllInFolder(_:)))
            menu.addItem(.separator())
            add("Rename Folder...", #selector(menuEditItem(_:)))
        } else {
            add("Open", #selector(menuContextOpen(_:)))
            add("Open in New Tab", #selector(menuContextOpenNewTab(_:)))
            menu.addItem(.separator())
            add("Edit Bookmark...", #selector(menuEditItem(_:)))
        }
        let move = NSMenuItem(title: "Move to Folder", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "Move to Folder")
        sub.autoenablesItems = false
        let current = BookmarkTree.parents(bookmarks)[item.id]
        func target(_ title: String, _ parent: String?, depth: Int, icon: String) {
            let mi = NSMenuItem(title: title, action: #selector(menuMoveBookmark(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = BookmarkMoveRequest(id: item.id, parent: parent)
            mi.indentationLevel = depth
            mi.image = symbol(icon, size: 11)
            mi.state = parent == current ? .on : .off
            sub.addItem(mi)
        }
        target("Bookmarks Bar", nil, depth: 0, icon: "rectangle.topthird.inset.filled")
        for t in BookmarkTree.folderTargets(in: bookmarks, excluding: item.id) { target(t.folder.title, t.folder.id, depth: t.depth + 1, icon: "folder") }
        move.submenu = sub
        menu.addItem(move)
        if !item.isFolder { add("Copy Link", #selector(menuCopyLink(_:))) }
        menu.addItem(.separator())
        add(item.isFolder ? "Delete Folder..." : "Delete", #selector(menuDeleteItem(_:)))
        return menu
    }

    private func contextItem(_ sender: NSMenuItem) -> BookmarkItem? {
        guard let id = sender.representedObject as? String else { return nil }
        return bookmarks.first { $0.id == id }
    }
    @objc func menuContextOpen(_ sender: NSMenuItem) { if let i = contextItem(sender) { activateBookmark(i) } }
    @objc func menuContextOpenNewTab(_ sender: NSMenuItem) { if let i = contextItem(sender) { activateBookmark(i, newTab: true) } }
    @objc func menuEditItem(_ sender: NSMenuItem) { if let i = contextItem(sender) { showEditBookmarkModal(i) } }
    @objc func menuDeleteItem(_ sender: NSMenuItem) { if let i = contextItem(sender) { deleteBookmark(id: i.id) } }
    @objc func menuCopyLink(_ sender: NSMenuItem) {
        guard let i = contextItem(sender) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(i.urlString, forType: .string)
    }
    @objc func menuMoveBookmark(_ sender: NSMenuItem) {
        guard let r = sender.representedObject as? BookmarkMoveRequest else { return }
        moveBookmark(r.id, toParent: r.parent)
    }

    func showBookmarksBarMenu(at point: NSPoint, in view: NSView) {
        createBookmarksBarMenu(at: point).popUp(positioning: nil, at: point, in: view)
    }

    /// Menu for the empty part of the bar.
    func createBookmarksBarMenu(at point: NSPoint) -> NSMenu {
        let menu = NSMenu(title: "Bookmarks")
        menu.autoenablesItems = false
        func add(_ title: String, _ icon: String, _ sel: Selector) {
            let mi = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            mi.image = symbol(icon)
            mi.target = self
            menu.addItem(mi)
        }
        add("New Folder...", "folder.badge.plus", #selector(menuNewFolder))
        add("Add Bookmark...", "plus", #selector(menuAddBookmark))
        add("Add Current Page", "star", #selector(menuAddCurrentPage))
        add("Bookmark Manager...", "slider.horizontal.3", #selector(menuOpenManager))
        menu.addItem(.separator())
        add("Reset to Default Bookmarks...", "arrow.counterclockwise", #selector(menuResetDefaults))
        add("Delete All Bookmarks...", "trash", #selector(menuDeleteAllBookmarks))
        let isVisible = bookmarksBarHeightConstraint.constant > 0
        add(isVisible ? "Hide Bookmarks Bar" : "Show Bookmarks Bar", isVisible ? "eye.slash" : "eye", #selector(toggleBookmarksBar))
        return menu
    }

    @objc func menuNewFolder() { promptNewFolder() }

    @objc func menuAddBookmark() {
        addNewBookmarkPrompt()
    }

    @objc func menuAddCurrentPage() {
        let currentURL = activeTab.url
        var title = activeTab.title
        if title.isEmpty || title == "New Tab" {
            title = currentURL.host ?? "Bookmark"
        }
        addBookmark(title: title, urlString: currentURL.absoluteString)
    }

    @objc func menuOpenManager() {
        openBookmarkManagerModal()
    }

    private func confirm(_ title: String, _ text: String, button: String, then: @escaping () -> Void) {
        guard let win = window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = .critical
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: win) { resp in if resp == .alertFirstButtonReturn { then() } }
    }

    @objc func menuDeleteAllBookmarks() {
        confirm("Delete All Bookmarks?", "This removes every bookmark and folder. This cannot be undone.", button: "Delete All") { [weak self] in
            self?.commitBookmarks([])
        }
    }

    @objc func menuResetDefaults() {
        confirm("Reset to Default Bookmarks?", "Your bookmarks and folders will be replaced by the defaults. This cannot be undone.", button: "Reset") { [weak self] in
            self?.commitBookmarks(BrowserController.defaultBookmarks)
        }
    }

    func addNewBookmarkPrompt() {
        let alert = NSAlert()
        alert.messageText = "Add Bookmark"
        alert.informativeText = "Enter the title and URL for the new bookmark:"
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 64))
        
        let titleInput = NSTextField(frame: NSRect(x: 0, y: 36, width: 320, height: 24))
        titleInput.placeholderString = "Title (e.g. Google)"
        titleInput.stringValue = (activeTab.title != "New Tab" && !activeTab.title.isEmpty) ? activeTab.title : ""
        
        let urlInput = NSTextField(frame: NSRect(x: 0, y: 4, width: 320, height: 24))
        urlInput.placeholderString = "URL (e.g. https://google.com)"
        let activeURLStr = activeTab.url.absoluteString
        urlInput.stringValue = (!activeURLStr.contains("startpage.html") && !activeURLStr.isEmpty) ? activeURLStr : "https://"
        
        container.addSubview(titleInput)
        container.addSubview(urlInput)
        alert.accessoryView = container
        
        if let win = self.window {
            alert.beginSheetModal(for: win) { [weak self] resp in
                guard let self = self, resp == .alertFirstButtonReturn else { return }
                var t = titleInput.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                var u = urlInput.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { t = u }
                if !u.lowercased().hasPrefix("http://") && !u.lowercased().hasPrefix("https://") {
                    u = "https://" + u
                }
                self.addBookmark(title: t, urlString: u)
            }
        }
    }
    
    func showEditBookmarkModal(_ item: BookmarkItem) {
        if item.isFolder { showRenameFolderModal(item); return }
        let alert = NSAlert()
        alert.messageText = "Edit Bookmark"
        alert.informativeText = "Modify the title or destination URL:"
        alert.addButton(withTitle: "Save")
        let cancelBtn = alert.addButton(withTitle: "Cancel")
        cancelBtn.keyEquivalent = "\u{1b}"
        
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 64))
        
        let titleInput = NSTextField(frame: NSRect(x: 0, y: 36, width: 320, height: 24))
        titleInput.stringValue = item.title
        titleInput.placeholderString = "Bookmark Title"
        
        let urlInput = NSTextField(frame: NSRect(x: 0, y: 4, width: 320, height: 24))
        urlInput.stringValue = item.urlString
        urlInput.placeholderString = "https://..."
        
        container.addSubview(titleInput)
        container.addSubview(urlInput)
        alert.accessoryView = container
        
        if let win = self.window {
            alert.window.initialFirstResponder = titleInput
            DispatchQueue.main.async {
                titleInput.selectText(nil)
            }
            alert.beginSheetModal(for: win) { [weak self] resp in
                guard let self = self, resp == .alertFirstButtonReturn else { return }
                guard let idx = self.bookmarks.firstIndex(where: { $0.id == item.id }) else { return }
                var t = titleInput.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                var u = urlInput.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { t = item.title }
                if !u.lowercased().hasPrefix("http://") && !u.lowercased().hasPrefix("https://") {
                    u = "https://" + u
                }
                self.bookmarks[idx].title = t
                self.bookmarks[idx].urlString = u
                if let h = URL(string: u)?.host {
                    self.bookmarks[idx].domain = h
                }
                self.bookmarks[idx].iconName = self.iconNameForURL(u)
                self.commitBookmarks(self.bookmarks)
            }
        }
    }
    
    func openBookmarkManagerModal() {
        if let pop = bookmarkManagerPopover, pop.isShown {
            pop.performClose(nil)
            return
        }
        
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = NSAppearance(named: .vibrantDark)
        
        let contentWidth: CGFloat = 380
        let totalHeight: CGFloat = 400
        let headerHeight: CGFloat = 48
        let footerHeight: CGFloat = 44
        
        let container = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: contentWidth, height: totalHeight))
        container.material = .popover
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 14
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = NSColor(red: 10/255.0, green: 10/255.0, blue: 14/255.0, alpha: 0.25).cgColor
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor(white: 1.0, alpha: 0.16).cgColor
        
        // Header View
        let headerView = NSView(frame: NSRect(x: 0, y: totalHeight - headerHeight, width: contentWidth, height: headerHeight))
        let titleLabel = NSTextField(labelWithString: "Bookmarks")
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .white
        headerView.addSubview(titleLabel)
        
        let countBadge = NSTextField(labelWithString: "\(bookmarks.count) items")
        countBadge.translatesAutoresizingMaskIntoConstraints = false
        countBadge.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        countBadge.textColor = NSColor(white: 0.55, alpha: 1.0)
        headerView.addSubview(countBadge)
        self.bookmarkManagerCountLabel = countBadge
        
        let addBtn = NSButton(frame: .zero)
        addBtn.translatesAutoresizingMaskIntoConstraints = false
        addBtn.bezelStyle = .regularSquare
        addBtn.isBordered = false
        addBtn.wantsLayer = true
        addBtn.layer?.cornerRadius = 5
        addBtn.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.08).cgColor
        addBtn.setMonochromeTitle("＋ Add Bookmark", color: .white, font: NSFont.systemFont(ofSize: 11, weight: .medium))
        addBtn.target = self
        addBtn.action = #selector(managerAddClicked)
        headerView.addSubview(addBtn)
        let folderBtn = NSButton(frame: .zero)
        folderBtn.translatesAutoresizingMaskIntoConstraints = false
        folderBtn.bezelStyle = .regularSquare
        folderBtn.isBordered = false
        folderBtn.wantsLayer = true
        folderBtn.layer?.cornerRadius = 5
        folderBtn.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.08).cgColor
        folderBtn.setMonochromeTitle("＋ Folder", color: .white, font: NSFont.systemFont(ofSize: 11, weight: .medium))
        folderBtn.target = self
        folderBtn.action = #selector(managerNewFolderClicked)
        headerView.addSubview(folderBtn)
        container.addSubview(headerView)
        
        let headerSep = NSBox(frame: NSRect(x: 0, y: totalHeight - headerHeight, width: contentWidth, height: 1))
        headerSep.boxType = .custom
        headerSep.borderWidth = 0
        headerSep.fillColor = NSColor(white: 1.0, alpha: 0.08)
        container.addSubview(headerSep)
        
        // ScrollView & Stack
        let scrollY = footerHeight
        let scrollHeight = totalHeight - headerHeight - footerHeight
        let scrollView = NSScrollView(frame: NSRect(x: 6, y: scrollY, width: contentWidth - 12, height: scrollHeight))
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true
        
        let rowsStack = NSStackView()
        rowsStack.orientation = .vertical
        rowsStack.spacing = 4
        rowsStack.alignment = .leading
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        self.bookmarkManagerStack = rowsStack
        
        let clipView = NSClipView()
        clipView.drawsBackground = false
        clipView.documentView = rowsStack
        scrollView.contentView = clipView
        container.addSubview(scrollView)
        
        let footerSep = NSBox(frame: NSRect(x: 0, y: footerHeight, width: contentWidth, height: 1))
        footerSep.boxType = .custom
        footerSep.borderWidth = 0
        footerSep.fillColor = NSColor(white: 1.0, alpha: 0.08)
        container.addSubview(footerSep)
        
        // Footer View
        let footerView = NSView(frame: NSRect(x: 0, y: 0, width: contentWidth, height: footerHeight))
        let resetBtn = NSButton(frame: .zero)
        resetBtn.translatesAutoresizingMaskIntoConstraints = false
        resetBtn.bezelStyle = .regularSquare
        resetBtn.isBordered = false
        resetBtn.wantsLayer = true
        resetBtn.layer?.cornerRadius = 4
        resetBtn.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.06).cgColor
        resetBtn.setMonochromeTitle("Reset Defaults", color: NSColor(white: 0.70, alpha: 1.0), font: NSFont.systemFont(ofSize: 11, weight: .regular))
        resetBtn.target = self
        resetBtn.action = #selector(managerResetClicked)
        footerView.addSubview(resetBtn)
        
        let doneBtn = NSButton(frame: .zero)
        doneBtn.translatesAutoresizingMaskIntoConstraints = false
        doneBtn.bezelStyle = .regularSquare
        doneBtn.isBordered = false
        doneBtn.wantsLayer = true
        doneBtn.layer?.cornerRadius = 5
        doneBtn.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        doneBtn.setMonochromeTitle("Done", color: .white, font: NSFont.systemFont(ofSize: 11, weight: .semibold))
        doneBtn.target = self
        doneBtn.action = #selector(managerDoneClicked)
        footerView.addSubview(doneBtn)
        container.addSubview(footerView)
        
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            
            countBadge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            countBadge.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            
            addBtn.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -14),
            addBtn.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            addBtn.widthAnchor.constraint(equalToConstant: 104),
            addBtn.heightAnchor.constraint(equalToConstant: 24),
            
            folderBtn.trailingAnchor.constraint(equalTo: addBtn.leadingAnchor, constant: -6),
            folderBtn.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            folderBtn.widthAnchor.constraint(equalToConstant: 72),
            folderBtn.heightAnchor.constraint(equalToConstant: 24),
            
            resetBtn.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 14),
            resetBtn.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            resetBtn.widthAnchor.constraint(equalToConstant: 96),
            resetBtn.heightAnchor.constraint(equalToConstant: 24),
            
            doneBtn.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -14),
            doneBtn.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            doneBtn.widthAnchor.constraint(equalToConstant: 58),
            doneBtn.heightAnchor.constraint(equalToConstant: 24)
        ])
        
        refreshBookmarkManagerList()
        
        let vc = NSViewController()
        vc.view = container
        popover.contentViewController = vc
        self.bookmarkManagerPopover = popover
        
        revealChrome(animated: false)
        let anchor = NSRect(x: max(0, bookmarksBar.bounds.maxX - 40), y: 0, width: 24, height: bookmarksBar.bounds.height)
        popover.show(relativeTo: anchor, of: bookmarksBar, preferredEdge: .maxY)
        if let popWin = container.window {
            popWin.isOpaque = false
            popWin.backgroundColor = .clear
        }
    }
    
    func refreshBookmarkManagerList() {
        guard let stack = bookmarkManagerStack else { return }
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        
        bookmarkManagerCountLabel?.stringValue = "\(bookmarks.count) items"
        
        if bookmarks.isEmpty {
            let emptyLabel = NSTextField(labelWithString: "No bookmarks yet. Click ＋ Add Bookmark to create one.")
            emptyLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
            emptyLabel.textColor = NSColor(white: 0.5, alpha: 1.0)
            stack.addArrangedSubview(emptyLabel)
            return
        }
        
        for (bm, depth) in BookmarkTree.flattened(bookmarks) {
            let detail = bm.isFolder ? { let n = BookmarkTree.children(of: bm.id, in: bookmarks).count; return "\(n) item\(n == 1 ? "" : "s")" }() : nil
            let row = BookmarkManagerRowView(bookmark: bm, depth: depth, detail: detail)
            row.widthAnchor.constraint(equalToConstant: 356).isActive = true
            row.onDelete = { [weak self] in
                self?.deleteBookmark(id: bm.id)
            }
            row.onEdit = { [weak self] in
                self?.showEditBookmarkModal(bm)
            }
            row.onOpen = { [weak self] in
                self?.activateBookmark(bm)
                self?.bookmarkManagerPopover?.performClose(nil)
            }
            stack.addArrangedSubview(row)
        }
    }
    
    @objc func managerNewFolderClicked() {
        promptNewFolder()
    }
    
    @objc func managerAddClicked() {
        addNewBookmarkPrompt()
    }
    
    @objc func managerResetClicked() {
        menuResetDefaults()
    }
    
    @objc func managerDoneClicked() {
        bookmarkManagerPopover?.performClose(nil)
    }
    
    func iconNameForURL(_ urlString: String) -> String {
        let lower = urlString.lowercased()
        if lower.contains("github") { return "chevron.left.forwardslash.chevron.right" }
        if lower.contains("ninjatrader") || lower.contains("tradesea") || lower.contains("trade") || lower.contains("chart") || lower.contains("market") || lower.contains("stock") { return "chart.xyaxis.line" }
        if lower.contains("canvas") || lower.contains("unapec") || lower.contains("edu") || lower.contains("school") || lower.contains("college") { return "graduationcap" }
        if lower.contains("conflictly") || lower.contains("chat") || lower.contains("slack") || lower.contains("discord") { return "bubble.left.and.bubble.right" }
        if lower.contains("finviz") || lower.contains("crypto") || lower.contains("finance") { return "waveform.path.ecg" }
        if lower.contains("mail") || lower.contains("inbox") { return "envelope" }
        if lower.contains("news") || lower.contains("ycombinator") || lower.contains("article") { return "newspaper" }
        if lower.contains("youtube") || lower.contains("video") { return "play.rectangle" }
        if lower.contains("spotify") || lower.contains("music") { return "music.note" }
        return "globe"
    }
}
