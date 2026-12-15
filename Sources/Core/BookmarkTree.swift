import Foundation
import CoreGraphics

// Pure logic for the bookmarks bar: folder structure over the flat stored list, and the adaptive
// layout plan. No UI types, so tests/run.sh can cover it.

enum BookmarkTree {
    /// id -> parent folder id, for items whose parent is a real folder and that are not in a cycle.
    /// Everything else (missing parent, parent is a bookmark, self-parent, cycles) counts as top level.
    static func parents(_ items: [BookmarkItem]) -> [String: String] {
        let folders = Set(items.filter { $0.isFolder }.map { $0.id })
        var map: [String: String] = [:]
        for it in items {
            if let p = it.parentId, p != it.id, folders.contains(p) { map[it.id] = p }
        }
        for it in items {
            var seen: Set<String> = [it.id]
            var cur = it.id
            while let p = map[cur] {
                if seen.contains(p) { map[cur] = nil; break }
                seen.insert(p)
                cur = p
            }
        }
        return map
    }

    /// Direct members of a folder (nil = the bar), in stored order.
    static func children(of parent: String?, in items: [BookmarkItem]) -> [BookmarkItem] {
        let map = parents(items)
        return items.filter { map[$0.id] == parent }
    }

    /// The bookmarks that Cmd+1 to Cmd+9 open: top-level bookmarks in order, folders skipped.
    static func slotItems(_ items: [BookmarkItem], limit: Int = 9) -> [BookmarkItem] {
        Array(children(of: nil, in: items).filter { !$0.isFolder }.prefix(limit))
    }

    static func descendantIds(of id: String, in items: [BookmarkItem]) -> Set<String> {
        let map = parents(items)
        var result: Set<String> = []
        var grew = true
        while grew {
            grew = false
            for it in items where !result.contains(it.id) {
                if let p = map[it.id], p == id || result.contains(p) { result.insert(it.id); grew = true }
            }
        }
        return result
    }

    /// Bookmarks (not folders) inside a folder, depth first, in display order.
    static func bookmarks(under id: String, in items: [BookmarkItem]) -> [BookmarkItem] {
        var out: [BookmarkItem] = []
        for child in children(of: id, in: items) {
            if child.isFolder { out += bookmarks(under: child.id, in: items) } else { out.append(child) }
        }
        return out
    }

    /// Whole tree in display order with depth (folder, then its members).
    static func flattened(_ items: [BookmarkItem]) -> [(item: BookmarkItem, depth: Int)] {
        func walk(_ parent: String?, _ depth: Int) -> [(item: BookmarkItem, depth: Int)] {
            children(of: parent, in: items).flatMap { child -> [(item: BookmarkItem, depth: Int)] in
                [(child, depth)] + (child.isFolder ? walk(child.id, depth + 1) : [])
            }
        }
        return walk(nil, 0)
    }

    /// Folders a given item may be moved into (never itself or its own descendants).
    static func folderTargets(in items: [BookmarkItem], excluding id: String?) -> [(folder: BookmarkItem, depth: Int)] {
        let blocked: Set<String> = id.map { descendantIds(of: $0, in: items).union([$0]) } ?? []
        return flattened(items).filter { $0.item.isFolder && !blocked.contains($0.item.id) }.map { ($0.item, $0.depth) }
    }

    /// Moves an item into `parent` (nil = bar) in front of sibling `before` (nil = at the end).
    /// Returns nil when the move is invalid (unknown id, target is not a folder, folder into itself).
    static func moving(_ id: String, toParent parent: String?, before: String?, in items: [BookmarkItem]) -> [BookmarkItem]? {
        guard let from = items.firstIndex(where: { $0.id == id }) else { return nil }
        if let p = parent {
            guard let target = items.first(where: { $0.id == p }), target.isFolder, p != id,
                  !descendantIds(of: id, in: items).contains(p) else { return nil }
        }
        var arr = items
        var item = arr.remove(at: from)
        item.parentId = parent
        var at = arr.count
        if let b = before, b != id, let bi = arr.firstIndex(where: { $0.id == b }) { at = bi }
        arr.insert(item, at: at)
        return arr
    }

    /// Removes a bookmark, or a folder with everything in it.
    static func deleting(_ id: String, in items: [BookmarkItem]) -> [BookmarkItem] {
        let gone = descendantIds(of: id, in: items).union([id])
        return items.filter { !gone.contains($0.id) }
    }

    /// Removes a folder but keeps its direct members, which take the folder's place under its parent.
    static func deletingFolderKeepingContents(_ id: String, in items: [BookmarkItem]) -> [BookmarkItem] {
        guard let folder = items.first(where: { $0.id == id }) else { return items }
        let up = parents(items)[id]
        let kids = children(of: id, in: items).map { k -> BookmarkItem in var k = k; k.parentId = up; return k }
        let kidIds = Set(kids.map { $0.id })
        var out: [BookmarkItem] = []
        for it in items {
            if it.id == folder.id { out += kids } else if !kidIds.contains(it.id) { out.append(it) }
        }
        return out
    }
}

// MARK: - Adaptive bar layout
enum BookmarkBarMetrics {
    static let height: CGFloat = 28
    static let itemHeight: CGFloat = 22
    static let cornerRadius: CGFloat = 6
    static let gap: CGFloat = 2
    static let inset: CGFloat = 12
    static let itemPad: CGFloat = 6
    static let iconSize: CGFloat = 14
    static let iconGap: CGFloat = 5
    static let maxLabel: CGFloat = 120
    static let folderShortLabel: CGFloat = 64
    static let chevronWidth: CGFloat = 8
    static let chevronGap: CGFloat = 4
    static let overflowWidth: CGFloat = 24
    static let overflowGap: CGFloat = 4
}

enum BookmarkPresentation { case full, shortened, iconsOnly }

struct BookmarkBarItemSpec: Equatable {
    var isFolder: Bool
    var labelWidth: CGFloat
}

struct BookmarkBarPlan: Equatable {
    var mode: BookmarkPresentation
    var visibleCount: Int
    var hasOverflow: Bool
}

enum BookmarkBarLayout {
    /// Width of one item in a presentation mode. Both the plan and the views use this.
    static func itemWidth(_ spec: BookmarkBarItemSpec, mode: BookmarkPresentation) -> CGFloat {
        typealias M = BookmarkBarMetrics
        let label: CGFloat
        switch mode {
        case .full: label = spec.labelWidth
        case .shortened: label = min(spec.labelWidth, M.maxLabel)
        case .iconsOnly: label = spec.isFolder ? min(spec.labelWidth, M.folderShortLabel) : 0
        }
        var w = M.itemPad * 2 + M.iconSize
        if label > 0 { w += M.iconGap + label }
        if spec.isFolder { w += M.chevronGap + M.chevronWidth }
        return ceil(w)
    }

    /// Picks the richest presentation that shows everything; otherwise icons only plus an overflow
    /// button holding the rest. `available` is the width between the left and right insets.
    static func plan(_ specs: [BookmarkBarItemSpec], available: CGFloat) -> BookmarkBarPlan {
        typealias M = BookmarkBarMetrics
        func total(_ mode: BookmarkPresentation, count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            return specs.prefix(count).reduce(0) { $0 + itemWidth($1, mode: mode) } + M.gap * CGFloat(count - 1)
        }
        for mode in [BookmarkPresentation.full, .shortened, .iconsOnly] where total(mode, count: specs.count) <= available {
            return BookmarkBarPlan(mode: mode, visibleCount: specs.count, hasOverflow: false)
        }
        let room = available - M.overflowWidth - M.overflowGap
        var n = specs.count
        while n > 0 && total(.iconsOnly, count: n) > room { n -= 1 }
        return BookmarkBarPlan(mode: .iconsOnly, visibleCount: n, hasOverflow: true)
    }
}

// MARK: - Drop target
enum BookmarkDropTarget: Equatable {
    case folder(Int)       // index into the visible items
    case insert(Int)       // insert before this visible index (count = at the end)
}

enum BookmarkDrop {
    /// `frames` are the visible items' x ranges. A point over the middle half of a droppable folder
    /// targets that folder; otherwise the nearest gap by item midpoints.
    static func target(x: CGFloat, frames: [(minX: CGFloat, maxX: CGFloat, droppableFolder: Bool)]) -> BookmarkDropTarget {
        for (i, f) in frames.enumerated() where f.droppableFolder {
            let w = f.maxX - f.minX
            if x >= f.minX + w * 0.25 && x <= f.maxX - w * 0.25 { return .folder(i) }
        }
        for (i, f) in frames.enumerated() where x < (f.minX + f.maxX) / 2 { return .insert(i) }
        return .insert(frames.count)
    }
}
