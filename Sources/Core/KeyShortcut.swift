import Foundation

// MARK: - Keyboard shortcut
/// A menu shortcut as stored ("cmd+shift+t") and shown ("⇧⌘T").
/// Foundation-only so it can be unit-tested outside the app (tests/run.sh).
struct KeyShortcut: Equatable {
    var key: String          // one lowercase character
    var command = false
    var shift = false
    var option = false
    var control = false

    /// A shortcut without ⌘ or ⌃ would swallow ordinary typing.
    var isUsable: Bool { key.count == 1 && key != " " && (command || control) }

    var stored: String {
        ([command ? "cmd" : nil, shift ? "shift" : nil, option ? "opt" : nil, control ? "ctrl" : nil].compactMap { $0 } + [key])
            .joined(separator: "+")
    }

    init(key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key.lowercased()
        self.command = command
        // A punctuation key already says whether Shift was down ("]" or "}").
        let punctuation = self.key.unicodeScalars.first.map { $0.isASCII && $0.value > 32 && $0.value < 127 && !CharacterSet.alphanumerics.contains($0) } ?? false
        self.shift = shift && !punctuation
        self.option = option
        self.control = control
    }

    /// Reads `stored`. The key itself may be "+".
    init?(stored: String) {
        guard let last = stored.last else { return nil }
        let modifiers = stored.dropLast().split(separator: "+").map(String.init)
        guard modifiers.allSatisfy({ ["cmd", "shift", "opt", "ctrl"].contains($0) }) else { return nil }
        self.init(key: String(last), command: modifiers.contains("cmd"), shift: modifiers.contains("shift"),
                  option: modifiers.contains("opt"), control: modifiers.contains("ctrl"))
    }

    private static let keyNames = ["\r": "↩", "\t": "⇥", "\u{1b}": "⎋", "\u{7f}": "⌫",
                                   "\u{f700}": "↑", "\u{f701}": "↓", "\u{f702}": "←", "\u{f703}": "→"]

    var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + (Self.keyNames[key] ?? key.uppercased())
    }
}
