// Tab model checks (pinned, groups, widths, saved session). Called from main.swift.
import Foundation

func runTabTests(_ check: (Bool, String) -> Void) {
    func t(_ n: Int, pinned: Bool = false, group: UUID? = nil) -> TabInfo {
        TabInfo(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(n)")!, pinned: pinned, group: group)
    }
    func ids(_ l: [TabInfo]) -> [Int] { l.map { Int(String($0.id.uuidString.last!))! } }
    let g = UUID(), h = UUID()

    // Normalize
    check(ids(TabOrdering.normalize([t(1), t(2, pinned: true), t(3)])) == [2, 1, 3], "pinned tabs move first")
    check(ids(TabOrdering.normalize([t(1, group: g), t(2), t(3, group: g)])) == [1, 3, 2], "group members become contiguous at the first member")
    check(TabOrdering.normalize([t(1, pinned: true, group: g)])[0].group == nil, "a pinned tab has no group")
    let base = [t(1), t(2), t(3), t(4)]
    check(TabOrdering.normalize(base) == base, "plain tabs keep their order")

    // Move
    check(ids(TabOrdering.move(base, id: base[0].id, to: 2)) == [2, 3, 1, 4], "move to a slot")
    let pinnedList = [t(1, pinned: true), t(2, pinned: true), t(3), t(4)]
    check(ids(TabOrdering.move(pinnedList, id: pinnedList[3].id, to: 0)) == [1, 2, 4, 3], "an unpinned tab cannot enter the pinned range")
    check(ids(TabOrdering.move(pinnedList, id: pinnedList[0].id, to: 3)) == [2, 1, 3, 4], "a pinned tab stays in the pinned range")
    let grouped = [t(1), t(2, group: g), t(3, group: g), t(4)]
    let joined = TabOrdering.move(grouped, id: grouped[3].id, to: 2)   // between the two members
    check(ids(joined) == [1, 2, 4, 3] && joined[2].group == g, "dropped between members joins the group")
    let edge = TabOrdering.move(grouped, id: grouped[3].id, to: 3)     // after the last member
    check(edge.last?.group == nil, "dropped at the edge stays outside")
    let left = TabOrdering.move(grouped, id: grouped[2].id, to: 3)     // past the next tab
    check(ids(left) == [1, 2, 4, 3] && left[3].group == nil && left[1].group == g, "a member dragged past the group edge leaves it")
    let stays = TabOrdering.move(grouped, id: grouped[2].id, to: 1)
    check(stays[1].group == g && stays[2].group == g, "a member moved inside its group stays")
    let lone = [t(1), t(2, group: g), t(3)]
    check(TabOrdering.move(lone, id: lone[1].id, to: 2).last?.group == g, "a lone member carries its group")
    let two = [t(1, group: g), t(2, group: g), t(3, group: h), t(4, group: h)]
    let into = TabOrdering.move(two, id: two[0].id, to: 2)             // between h members
    check(into.first(where: { $0.id == two[0].id })?.group == h, "a member dropped inside another group switches")
    check(TabOrdering.move(base, id: UUID(), to: 1) == base, "unknown id changes nothing")

    // Add, pin
    let added = TabOrdering.add(grouped, id: grouped[0].id, toGroup: g)
    check(ids(added) == [2, 3, 1, 4] && added[2].group == g, "add puts the tab after the group's last member")
    let pin = TabOrdering.setPinned(base, id: base[2].id, pinned: true)
    check(ids(pin) == [3, 1, 2, 4] && pin[0].pinned, "pinning moves to the front")
    let pin2 = TabOrdering.setPinned(pin, id: base[0].id, pinned: true)
    check(ids(pin2) == [3, 1, 2, 4], "second pinned tab goes after the first")
    let unpin = TabOrdering.setPinned(pin2, id: base[2].id, pinned: false)
    check(ids(unpin) == [1, 3, 2, 4] && !unpin[1].pinned, "unpinning puts the tab first among unpinned")
    let pinGrouped = TabOrdering.setPinned(grouped, id: grouped[1].id, pinned: true)
    check(pinGrouped[0].group == nil && pinGrouped[0].pinned, "pinning leaves the group")
    check(TabOrdering.insertionIndex(position: 50, midpoints: [10, 40, 90]) == 2 && TabOrdering.insertionIndex(position: 0, midpoints: [10]) == 0, "insertion index counts midpoints before the pointer")

    // Widths
    let few = TabWidths.layout(available: 1000, spacing: 6, pinned: 0, normal: 3, chipWidths: [], buttonSpace: 32)
    let fewContent: CGFloat = 672
    check(few.tabWidth == 220 && !few.overflows && few.contentWidth == fewContent, "few tabs get the maximum width")
    let mid = TabWidths.layout(available: 700, spacing: 6, pinned: 0, normal: 6, chipWidths: [], buttonSpace: 32)
    check(mid.tabWidth >= 96 && mid.tabWidth < 220 && !mid.overflows && mid.contentWidth <= 700, "tabs shrink to share the width")
    let lots = TabWidths.layout(available: 700, spacing: 6, pinned: 2, normal: 60, chipWidths: [80], buttonSpace: 32)
    let expected: CGFloat = CGFloat(2 * 36) + 80 + CGFloat(60 * 96) + CGFloat(62 * 6)
    check(lots.tabWidth == 96 && lots.overflows && lots.showsOverflowButton, "60 tabs hold the 96 pt minimum and show the overflow button")
    check(lots.contentWidth == expected, "60 tabs content width adds up")
    let fits = TabWidths.layout(available: CGFloat(606), spacing: 6, pinned: 0, normal: 6, chipWidths: [], buttonSpace: 32)
    check(!fits.overflows && fits.tabWidth == 96, "exact fit does not overflow")
    let onlyPinned = TabWidths.layout(available: 400, spacing: 6, pinned: 3, normal: 0, chipWidths: [], buttonSpace: 32)
    check(onlyPinned.contentWidth == CGFloat(120), "only pinned tabs")
    check(TabWidths.scrollOrigin(current: 0, itemMin: 900, itemMax: 1000, viewport: 500, contentWidth: 2000) == 524, "scrolls right to the active tab")
    check(TabWidths.scrollOrigin(current: 800, itemMin: 100, itemMax: 200, viewport: 500, contentWidth: 2000) == 76, "scrolls left to the active tab")
    check(TabWidths.scrollOrigin(current: 300, itemMin: 400, itemMax: 500, viewport: 500, contentWidth: 2000) == 300, "already in view stays")
    check(TabWidths.scrollOrigin(current: 0, itemMin: 1900, itemMax: 2000, viewport: 500, contentWidth: 2000) == 1500, "scroll never passes the end")

    // Saved session: old data without pins and groups restores as before
    let old = #"{"w":{"urls":["https://a.com","https://b.com"],"activeIndex":1}}"#
    let decoded = try? JSONDecoder().decode([String: SavedWorkspace].self, from: Data(old.utf8))
    check(decoded?["w"] == SavedWorkspace(urls: ["https://a.com", "https://b.com"], activeIndex: 1, pinned: nil, groups: nil), "old saved workspace decodes with no pins or groups")
    let plain = try? JSONEncoder().encode(["w": SavedWorkspace(urls: ["https://a.com"], activeIndex: 0)])
    let plainText = plain.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    check(!plainText.contains("pinned") && !plainText.contains("groups"), "a workspace without pins or groups is written in the old shape")
    let gid = UUID()
    let group = TabGroup(id: gid, name: "Work", color: 2, collapsed: true)
    let snap = SessionSnapshot.make(tabs: [("https://a.com", true, nil), (nil, false, nil), ("https://b.com", false, gid), ("https://c.com", false, gid), ("https://d.com", false, nil)],
                                    activeIndex: 3, groups: [gid: group])
    check(snap.urls.count == 4 && snap.activeIndex == 2 && snap.pinned == [0] && snap.groups == [SavedGroup(name: "Work", color: 2, collapsed: true, members: [1, 2])], "snapshot counts only saved tabs for pins, groups and the active tab")
    let back = (try? JSONEncoder().encode(snap)).flatMap { try? JSONDecoder().decode(SavedWorkspace.self, from: $0) }
    check(back == snap, "new saved workspace round-trips")
    check(SessionSnapshot.make(tabs: [("https://a.com", false, UUID())], activeIndex: 0, groups: [:]).groups == nil, "an unknown group id is dropped")
    check(TabGroupPalette.rgb.count == 6 && TabGroupPalette.clamped(99) == 5 && TabGroupPalette.clamped(-1) == 0, "six group colors, index clamped")
}
