import Foundation

// MARK: - Tab model rules
/// Foundation-only so it can be unit-tested outside the app (tests/run.sh).
/// Pinned tabs come first. A group's tabs are contiguous. A pinned tab is never in a group.

struct TabInfo: Equatable {
    var id: UUID
    var pinned: Bool
    var group: UUID?
}

struct TabGroup: Equatable {
    var id: UUID
    var name: String
    var color: Int          // index into TabGroupPalette
    var collapsed: Bool
}

enum TabGroupPalette {
    /// Six muted hues, 0xRRGGBB. Shown only as a 3 pt dot and a 2 pt underline.
    static let rgb: [Int] = [0x8FA3C7, 0x86B7A2, 0xC9AB74, 0xC78C82, 0xAC93C8, 0x76AEBD]
    static let names = ["Blue", "Green", "Sand", "Clay", "Violet", "Teal"]
    static func clamped(_ index: Int) -> Int { max(0, min(index, rgb.count - 1)) }
}

enum TabOrdering {
    /// Pinned first, then groups gathered at their first member's place. Stable otherwise.
    static func normalize(_ tabs: [TabInfo]) -> [TabInfo] {
        let items = tabs.map { t -> TabInfo in var t = t; if t.pinned { t.group = nil }; return t }
        var result = items.filter { $0.pinned }
        var emitted = Set<UUID>()
        for t in items where !t.pinned {
            guard let g = t.group else { result.append(t); continue }
            if emitted.insert(g).inserted { result += items.filter { !$0.pinned && $0.group == g } }
        }
        return result
    }

    /// Moves `id` so it sits before `others[index]` (`others` is the list without it). Pinned tabs
    /// stay in the pinned range and the rest outside it. Between two members of one group the tab
    /// joins that group; a member that goes past the edge of its own group leaves it.
    static func move(_ tabs: [TabInfo], id: UUID, to index: Int) -> [TabInfo] {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return tabs }
        var moving = tabs[from]
        var others = tabs
        others.remove(at: from)
        let pinnedCount = others.filter { $0.pinned }.count
        let i = moving.pinned ? max(0, min(index, pinnedCount)) : max(pinnedCount, min(index, others.count))
        if moving.pinned {
            moving.group = nil
        } else {
            let before = i > 0 ? others[i - 1].group : nil
            let after = i < others.count ? others[i].group : nil
            if let b = before, b == after {
                moving.group = b
            } else if let g = moving.group {
                let members = others.indices.filter { others[$0].group == g }
                // A lone member carries its group along, wherever it is dropped.
                if let first = members.first, let last = members.last, i < first || i > last + 1 { moving.group = nil }
            }
        }
        others.insert(moving, at: i)
        return normalize(others)
    }

    /// Puts `id` at the end of group `group` (or alone, if it has no members yet).
    static func add(_ tabs: [TabInfo], id: UUID, toGroup group: UUID) -> [TabInfo] {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return tabs }
        var moving = tabs[from]
        moving.pinned = false
        moving.group = group
        var others = tabs
        others.remove(at: from)
        let pinnedCount = others.filter { $0.pinned }.count
        let at = others.lastIndex { $0.group == group }.map { $0 + 1 } ?? max(pinnedCount, others.count)
        others.insert(moving, at: at)
        return normalize(others)
    }

    /// Pinning drops the tab's group and puts it after the other pinned tabs; unpinning puts it
    /// first among the unpinned ones.
    static func setPinned(_ tabs: [TabInfo], id: UUID, pinned: Bool) -> [TabInfo] {
        guard let from = tabs.firstIndex(where: { $0.id == id }), tabs[from].pinned != pinned else { return tabs }
        var moving = tabs[from]
        moving.pinned = pinned
        moving.group = nil
        var others = tabs
        others.remove(at: from)
        others.insert(moving, at: others.filter { $0.pinned }.count)
        return normalize(others)
    }

    /// Where a dragged tab goes: the number of other tabs whose middle is before the pointer.
    static func insertionIndex(position: CGFloat, midpoints: [CGFloat]) -> Int {
        midpoints.filter { $0 < position }.count
    }
}

// MARK: - Strip widths
struct TabStripLayout: Equatable {
    var tabWidth: CGFloat
    var contentWidth: CGFloat
    var overflows: Bool
    /// The overflow button is shown, so `available` already had its room taken off.
    var showsOverflowButton: Bool
}

enum TabWidths {
    static let minWidth: CGFloat = 96
    static let maxWidth: CGFloat = 220
    static let pinnedWidth: CGFloat = 36

    /// Ordinary tabs share what is left after pinned tabs and group chips, between 96 and 220 pt.
    /// When even 96 pt each does not fit, the strip scrolls and the overflow button takes `buttonSpace`.
    static func layout(available: CGFloat, spacing: CGFloat, pinned: Int, normal: Int, chipWidths: [CGFloat],
                       buttonSpace: CGFloat) -> TabStripLayout {
        func pass(_ room: CGFloat) -> (width: CGFloat, content: CGFloat) {
            let count = pinned + normal + chipWidths.count
            let gaps = spacing * CGFloat(max(count - 1, 0))
            let fixed = CGFloat(pinned) * pinnedWidth + chipWidths.reduce(0, +) + gaps
            guard normal > 0 else { return (maxWidth, fixed) }
            let share = ((room - fixed) / CGFloat(normal)).rounded(.down)
            let width = min(maxWidth, max(minWidth, share))
            return (width, fixed + width * CGFloat(normal))
        }
        let first = pass(available)
        if first.content <= available + 0.5 {
            return TabStripLayout(tabWidth: first.width, contentWidth: first.content, overflows: false, showsOverflowButton: false)
        }
        let room = max(available - buttonSpace, 0)
        let second = pass(room)
        return TabStripLayout(tabWidth: second.width, contentWidth: second.content, overflows: true, showsOverflowButton: true)
    }

    /// The scroll position that brings [itemMin, itemMax] into view with `margin` to spare.
    static func scrollOrigin(current: CGFloat, itemMin: CGFloat, itemMax: CGFloat, viewport: CGFloat,
                             contentWidth: CGFloat, margin: CGFloat = 24) -> CGFloat {
        var origin = current
        if itemMin - margin < origin { origin = itemMin - margin }
        if itemMax + margin > origin + viewport { origin = itemMax + margin - viewport }
        return max(0, min(origin, max(0, contentWidth - viewport)))
    }
}

// MARK: - Saved session
struct SavedGroup: Codable, Equatable {
    var name: String
    var color: Int
    var collapsed: Bool
    var members: [Int]      // indexes into SavedWorkspace.urls
}

/// One workspace's tabs. `pinned` and `groups` came later: data saved without them restores as before.
struct SavedWorkspace: Codable, Equatable {
    var urls: [String]
    var activeIndex: Int
    var pinned: [Int]?
    var groups: [SavedGroup]?
}

enum SessionSnapshot {
    /// Tabs without a saveable URL are skipped; the indexes in the result count only the saved ones.
    static func make(tabs: [(url: String?, pinned: Bool, group: UUID?)], activeIndex: Int,
                     groups: [UUID: TabGroup]) -> SavedWorkspace {
        var urls: [String] = []
        var active = 0
        var pinned: [Int] = []
        var order: [UUID] = []
        var members: [UUID: [Int]] = [:]
        for (i, tab) in tabs.enumerated() {
            guard let url = tab.url else { continue }
            if i == activeIndex { active = urls.count }
            if tab.pinned { pinned.append(urls.count) }
            if !tab.pinned, let g = tab.group, groups[g] != nil {
                if members[g] == nil { order.append(g) }
                members[g, default: []].append(urls.count)
            }
            urls.append(url)
        }
        let saved = order.compactMap { id in groups[id].map { SavedGroup(name: $0.name, color: $0.color, collapsed: $0.collapsed, members: members[id] ?? []) } }
        return SavedWorkspace(urls: urls, activeIndex: active, pinned: pinned.isEmpty ? nil : pinned, groups: saved.isEmpty ? nil : saved)
    }
}
