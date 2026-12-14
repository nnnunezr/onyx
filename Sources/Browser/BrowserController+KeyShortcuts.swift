import Cocoa

extension KeyShortcut {
    /// The shortcut a key press spells.
    init?(event: NSEvent) {
        guard let chars = event.charactersIgnoringModifiers, chars.count == 1 else { return nil }
        let flags = event.modifierFlags
        self.init(key: chars, command: flags.contains(.command), shift: flags.contains(.shift),
                  option: flags.contains(.option), control: flags.contains(.control))
    }

    init?(item: NSMenuItem) {
        guard item.keyEquivalent.count == 1 else { return nil }
        let flags = item.keyEquivalentModifierMask
        // AppKit writes ⇧T as an upper-case key equivalent.
        self.init(key: item.keyEquivalent, command: flags.contains(.command),
                  shift: flags.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased(),
                  option: flags.contains(.option), control: flags.contains(.control))
    }
}

/// Shows and keeps the next ⌘ or ⌃ combination pressed while its sheet is open.
final class ShortcutRecorderView: NSTextField {
    private(set) var captured: KeyShortcut?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let shortcut = KeyShortcut(event: event), shortcut.isUsable else { return super.performKeyEquivalent(with: event) }
        captured = shortcut
        stringValue = shortcut.display
        return true
    }
}

// MARK: - Your own shortcuts
extension BrowserController {
    private static let shortcutsKey = "OnyxShortcuts"   // [action id: "cmd+t"]

    private var savedShortcuts: [String: String] {
        UserDefaults.standard.dictionary(forKey: Self.shortcutsKey) as? [String: String] ?? [:]
    }

    private func allMenuItems(_ menu: NSMenu? = NSApp.mainMenu) -> [NSMenuItem] {
        (menu?.items ?? []).flatMap { [$0] + allMenuItems($0.submenu) }
    }

    private func shortcutID(_ item: NSMenuItem) -> String {
        "\(item.action.map(NSStringFromSelector) ?? "")|\(item.title)"
    }

    /// Onyx's own menu actions that have a shortcut out of the box. Copy, Quit and the other
    /// system shortcuts are left alone.
    private var customizableItems: [NSMenuItem] {
        allMenuItems().filter { isCustomizable($0) && defaultShortcuts[shortcutID($0)] != nil }
    }

    /// Bookmarks ⌘1-9 stay positional: their menu titles change with the bookmarks bar.
    private func isCustomizable(_ item: NSMenuItem) -> Bool {
        item.target === self && !item.isHidden && item.action != #selector(menuOpenBookmarkSlot(_:))
    }

    /// Remembers the built-in keys once, then lays the saved ones over them.
    func applyShortcuts() {
        for item in allMenuItems() where isCustomizable(item) {
            let id = shortcutID(item)
            if defaultShortcuts[id] == nil, let original = KeyShortcut(item: item) { defaultShortcuts[id] = original }
        }
        let saved = savedShortcuts
        for item in customizableItems {
            let id = shortcutID(item)
            guard let shortcut = saved[id].flatMap(KeyShortcut.init(stored:)) ?? defaultShortcuts[id] else { continue }
            item.keyEquivalent = shortcut.key
            item.keyEquivalentModifierMask = [
                shortcut.command ? .command : [], shortcut.shift ? .shift : [],
                shortcut.option ? .option : [], shortcut.control ? .control : []
            ]
        }
    }

    /// The keys currently bound to an action, for the key monitor.
    func shortcuts(for action: Selector) -> [KeyShortcut] {
        allMenuItems().filter { $0.action == action }.compactMap(KeyShortcut.init(item:))
    }

    /// Saves a shortcut (nil restores the built-in one). Returns why it cannot be used.
    @discardableResult
    func setShortcut(_ shortcut: KeyShortcut?, for id: String) -> String? {
        guard customizableItems.contains(where: { shortcutID($0) == id }) else { return "That action cannot be changed." }
        var saved = savedShortcuts
        if let shortcut = shortcut ?? defaultShortcuts[id] {
            guard shortcut.isUsable else { return "Use ⌘ or ⌃ with a key." }
            if let other = allMenuItems().first(where: { shortcutID($0) != id && KeyShortcut(item: $0) == shortcut }) {
                return "\(other.title) already uses \(shortcut.display)."
            }
        }
        saved[id] = shortcut?.stored
        UserDefaults.standard.set(saved, forKey: Self.shortcutsKey)
        applyShortcuts()
        return nil
    }

    var shortcutList: [[String: Any]] {
        customizableItems.map { item in
            ["id": shortcutID(item), "title": item.title.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: ""),
             "keys": KeyShortcut(item: item)?.display ?? "", "custom": savedShortcuts[shortcutID(item)] != nil]
        }
    }

    func resetShortcuts() {
        UserDefaults.standard.removeObject(forKey: Self.shortcutsKey)
        applyShortcuts()
    }

    /// Asks for the new keys in a sheet. `done` runs after the sheet closes, saved or not.
    func recordShortcut(for id: String, done: @escaping () -> Void) {
        guard let window = window, window.attachedSheet == nil,
              let item = customizableItems.first(where: { shortcutID($0) == id }) else { return done() }
        let recorder = ShortcutRecorderView(labelWithString: "Press the new keys")
        recorder.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        recorder.alignment = .center
        recorder.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        let alert = NSAlert()
        alert.messageText = "Shortcut for \(item.title)"
        alert.informativeText = "Press a combination with ⌘ or ⌃."
        alert.accessoryView = recorder
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Use Default")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self = self else { return }
            var problem: String?
            if response == .alertFirstButtonReturn, let captured = recorder.captured {
                problem = self.setShortcut(captured, for: id)
            } else if response == .alertThirdButtonReturn {
                problem = self.setShortcut(nil, for: id)
            }
            if let problem = problem {
                self.showVaultToastHUD(icon: "keyboard", title: "SHORTCUT NOT SAVED", message: problem)
            }
            done()
        }
    }
}
