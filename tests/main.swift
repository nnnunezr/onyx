// Table-driven checks for URL classification and vault host matching. Run: tests/run.sh
import Foundation
var fails = 0
func check(_ cond: Bool, _ name: String) { if !cond { fails += 1; print("FAIL:", name) } else { print("ok:  ", name) } }
func u(_ s: String) -> URL { URL(string: s)! }
// Search / research classification
check(URLClassifier.isSearch(u("https://www.google.com/search?q=x")), "google search")
check(URLClassifier.isSearch(u("https://www.google.com.do/search?q=x")), "google.com.do search")
check(!URLClassifier.isSearch(u("https://google.zz.io/search?q=x")), "google.zz.io is not google")
check(!URLClassifier.isSearch(u("https://google.tradesea.ai-login.io/search?q=https://app.tradesea.ai/login")), "lookalike google host")
check(!URLClassifier.isSearch(u("https://mail.google.com/mail/u/0/")), "gmail not themed")
check(!URLClassifier.isSearch(u("https://docs.google.com/document/d/1")), "docs not themed")
check(URLClassifier.isSearch(u("https://duckduckgo.com/?q=x")), "ddg search")
check(URLClassifier.isSearch(u("https://search.brave.com/search?q=x")), "brave search")
check(!URLClassifier.isSearch(u("https://brave.com/download")), "brave.com home not search")
check(URLClassifier.isResearch(u("https://duck.ai/chat")), "duck.ai research")
check(URLClassifier.isResearch(u("https://duckduckgo.com/?q=x&ia=chat")), "ddg ia=chat research")
check(!URLClassifier.isResearch(u("https://evil.example/?via=chat")), "?via=chat not research")
check(!URLClassifier.isResearch(u("https://evil.example/?ia=chat")), "ia=chat on other host not research")
check(!URLClassifier.isSearch(u("https://notduckduckgo.com/?q=x")), "notduckduckgo.com")
check(URLClassifier.isSearch(u("https://www.google.com/search?q=x")) && !URLClassifier.isThemedSearch(u("https://www.google.com/search?q=x")), "google is search but not themed")
check(URLClassifier.isThemedSearch(u("https://duckduckgo.com/?q=x")), "ddg themed")
check(URLClassifier.isThemedSearch(u("https://search.brave.com/search?q=x")), "brave themed")
// Password host matching
func entry(_ url: String) -> OnyxPasswordEntry { OnyxPasswordEntry(title: "t", urlString: url, username: "u", password: "p") }
check(entry("https://tradesea.ai").matches(host: "app.tradesea.ai"), "tradesea subdomain matches")
check(!entry("https://tradesea.ai").matches(host: "tradesea.ai-secure.net"), "tradesea lookalike blocked")
check(!entry("https://netflix.com").matches(host: "x.com"), "x.com vs netflix.com")
check(!entry("https://ithub.com").matches(host: "github.com"), "ithub.com vs github.com")
check(entry("https://github.com/login").matches(host: "github.com"), "github exact")
check(entry("https://www.github.com").matches(host: "github.com"), "www stripped")
check(!entry("https://accounts.google.com").matches(host: "google.com"), "no reverse match")
// Loopback detection (autofill over http allowed only here or for http-saved logins)
check(URLClassifier.isLoopback("localhost"), "localhost loopback")
check(URLClassifier.isLoopback("app.localhost"), "*.localhost loopback")
check(URLClassifier.isLoopback("127.0.0.1"), "127.0.0.1 loopback")
check(!URLClassifier.isLoopback("localhost.evil.com"), "localhost.evil.com not loopback")
check(!URLClassifier.isLoopback("192.168.1.1"), "LAN is not loopback")
// Safe loading (ARCH-4): unreadable stored lists are backed up, good items are salvaged
let suite = "onyx.tests.\(ProcessInfo.processInfo.processIdentifier)"
let d = UserDefaults(suiteName: suite)!
d.set(Data("not json".utf8), forKey: "OnyxBookmarks")
// Keep recovery backups out of the real ~/Library/Application Support/Onyx/recovery.
let scratchRecovery = FileManager.default.temporaryDirectory.appendingPathComponent("onyx-tests-recovery-\(UUID().uuidString)", isDirectory: true)
Persistence.recoveryDirectoryOverride = scratchRecovery
let broken = Persistence.loadList(BookmarkItem.self, key: "OnyxBookmarks", defaults: d)
check(broken.problem != nil && broken.items.isEmpty, "garbage bookmarks flagged, nothing salvaged")
check(broken.problem?.backupURL.map { FileManager.default.fileExists(atPath: $0.path) } == true, "garbage bookmarks backed up")
check(d.data(forKey: "OnyxBookmarks") == Data("not json".utf8), "stored value not overwritten by load")
if let url = broken.problem?.backupURL { try? FileManager.default.removeItem(at: url) }
let mixed = #"[{"urlString":"https://github.com","title":"GitHub"},{"title":"no url"},{"id":"x","urlString":"https://a.com","extraFutureField":1}]"#
d.set(Data(mixed.utf8), forKey: "OnyxBookmarks")
let partial = Persistence.loadList(BookmarkItem.self, key: "OnyxBookmarks", defaults: d)
check(partial.items.map { $0.urlString } == ["https://github.com", "https://a.com"], "bad element skipped, others kept")
check(partial.problem?.recoveredCount == 2, "partial decode reported")
if let url = partial.problem?.backupURL { try? FileManager.default.removeItem(at: url) }
d.set(Data(#"[{"id":"p","name":"Personal"}]"#.utf8), forKey: "OnyxProfiles")
let profilesOld = Persistence.loadList(BrowserProfile.self, key: "OnyxProfiles", defaults: d)
check(profilesOld.problem == nil && profilesOld.items.first?.colorHex == "#FFFFFF", "missing profile fields get defaults")
check(Persistence.loadList(BookmarkItem.self, key: "missingKey", defaults: d).problem == nil, "missing key is not a problem")
check(DP.decideResponse(mimeType: "text/html; charset=utf-8", statusCode: 200, contentDisposition: nil, isMainFrame: true, canShowMIMEType: false) == .allow, "html page never downloads (youtube.com)")
check(DP.decideResponse(mimeType: "text/html", statusCode: 200, contentDisposition: "attachment; filename=r.html", isMainFrame: true, canShowMIMEType: true) == .download, "html attachment still downloads")
// Error page
check(ErrorPage.escape("<a href=\"x\">&'") == "&lt;a href=&quot;x&quot;&gt;&amp;&#39;", "error page escapes HTML")
check(ErrorPage.content(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost, host: "node.js", fallback: "").title == "Can't find node.js", "cannot find host title")
check(!ErrorPage.html(ErrorPage.content(domain: "x", code: 1, host: "<b>", fallback: "<script>"), failedURL: u("https://a.com/?q=<x>"), searchURL: nil).contains("<script>"), "error page never injects markup")
// Download policy: attachments and unrenderable main-frame responses are saved, not dropped
typealias DP = DownloadPolicy
check(DP.isAttachment("attachment; filename=\"a.pdf\""), "attachment with filename")
check(DP.isAttachment(" Attachment"), "attachment any case")
check(!DP.isAttachment("inline; filename=a.pdf"), "inline is not attachment")
check(!DP.isAttachment("attachmentx"), "attachmentx is not attachment")
check(DP.decideResponse(mimeType: "application/octet-stream", statusCode: 200, contentDisposition: "attachment; filename=r.pdf", isMainFrame: true, canShowMIMEType: true) == .download, "Gmail PDF attachment downloads")
check(DP.decideResponse(mimeType: "application/octet-stream", statusCode: 200, contentDisposition: "attachment", isMainFrame: false, canShowMIMEType: true) == .download, "iframe attachment downloads")
check(DP.decideResponse(mimeType: "application/octet-stream", statusCode: 200, contentDisposition: nil, isMainFrame: true, canShowMIMEType: false) == .download, "octet-stream main frame downloads")
check(DP.decideResponse(mimeType: "application/octet-stream", statusCode: 200, contentDisposition: nil, isMainFrame: false, canShowMIMEType: false) == .cancel, "unrenderable iframe dropped")
check(DP.decideResponse(mimeType: "application/octet-stream", statusCode: 200, contentDisposition: nil, isMainFrame: true, canShowMIMEType: true) == .allow, "normal page renders")
check(DP.decideResponse(mimeType: "application/octet-stream", statusCode: 302, contentDisposition: "attachment", isMainFrame: true, canShowMIMEType: false) == .allow, "redirect never downloads")
check(DP.decideResponse(mimeType: "application/octet-stream", statusCode: 204, contentDisposition: nil, isMainFrame: true, canShowMIMEType: false) == .allow, "204 never downloads")
// External app requests: unknown schemes prompt, web schemes never do, drive-by launches are dropped
typealias EP = ExternalAppPolicy
check(EP.decide(scheme: "zoommtg", handledByWebKit: false, isMainFrame: true, userInitiated: false) == .prompt, "main-frame zoommtg prompts")
check(EP.decide(scheme: "SLACK", handledByWebKit: false, isMainFrame: false, userInitiated: true) == .prompt, "clicked iframe link prompts (any case)")
check(EP.decide(scheme: "spotify", handledByWebKit: false, isMainFrame: false, userInitiated: false) == .block, "hidden iframe launch dropped")
check(EP.decide(scheme: "https", handledByWebKit: true, isMainFrame: true, userInitiated: true) == .notExternal, "https stays in WebKit")
check(EP.decide(scheme: nil, handledByWebKit: false, isMainFrame: true, userInitiated: true) == .notExternal, "no scheme is not external")
check(EP.decide(scheme: "applescript", handledByWebKit: false, isMainFrame: true, userInitiated: true) == .block, "applescript always blocked")
// Start page layout: unknown tabs, bad addresses and non-layouts are rejected
func layout(_ raw: Any?) -> [String: Any]? {
    StartLayout.sanitizedJSON(raw).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
}
let goodCard: [String: Any] = ["id": "research", "title": "  Mine ", "desc": "d", "url": "https://example.com/x"]
let cleaned = layout(["order": ["news", "bogus", "news", "workspaces"], "workspaces": [goodCard]])
check((cleaned?["order"] as? [String]) == ["news", "workspaces"], "layout keeps known tabs once, in order")
check(((cleaned?["workspaces"] as? [[String: String]])?.first?["title"]) == "Mine", "layout trims the card title")
let bad: [[String: Any]] = [
    ["id": "a", "title": "x", "url": "javascript:alert(1)"], ["id": "b", "title": "x", "url": "file:///etc/hosts"],
    ["id": "c", "title": "  ", "url": "https://example.com"], ["id": "", "title": "x", "url": "https://example.com"],
    ["id": "d", "title": "x", "url": "https://"]
]
check(((layout(["order": [], "workspaces": bad])?["workspaces"] as? [Any])?.isEmpty) == true, "layout drops non-http, blank and idless cards")
let longCard: [String: Any] = ["id": "e", "title": String(repeating: "a", count: 90), "desc": String(repeating: "b", count: 90), "url": "https://example.com"]
let longOut = (layout(["workspaces": [longCard]])?["workspaces"] as? [[String: String]])?.first
check(longOut?["title"]?.count == 40 && longOut?["desc"]?.count == 60, "layout caps title and subtitle length")
check(((layout(["workspaces": Array(repeating: goodCard, count: 30)])?["workspaces"] as? [Any])?.count) == StartLayout.maxCards && StartLayout.maxCards == 24, "layout caps card count at 24")
// Old saved layouts (no optional fields) keep every field and gain none
let oldCards: [[String: Any]] = [
    ["id": "research", "title": "AI Research", "desc": "Canvas & Synthesis", "url": "https://duckduckgo.com/?q=&ia=chat"],
    ["id": "card-a1", "title": "Claude course", "desc": "Learning course", "url": "https://claude.ai/learn"],
    ["id": "campus", "title": "UNAPEC Virtual", "desc": "Academic Portal", "url": "https://canvas.unapec.edu.do/"]
]
let oldOut = layout(["order": ["workspaces", "news"], "workspaces": oldCards])?["workspaces"] as? [[String: Any]] ?? []
check(oldOut.count == 3 && zip(oldOut, oldCards).allSatisfy { a, b in
    Set(a.keys) == Set(b.keys) && a.allSatisfy { k, v in (v as? String) == (b[k] as? String) || (k == "url" && (v as? String)?.hasPrefix("https://") == true) }
}, "old-format layout keeps every field and adds none")
let newCard: [String: Any] = ["id": "n", "title": "T", "url": "https://example.com", "icon": " 📚 ", "accent": "sage", "category": " Course ", "group": "School", "newTab": true]
let newOut = (layout(["workspaces": [newCard]])?["workspaces"] as? [[String: Any]])?.first
check(newOut?["icon"] as? String == "📚" && newOut?["accent"] as? String == "sage" && newOut?["category"] as? String == "Course" && newOut?["group"] as? String == "School" && newOut?["newTab"] as? Bool == true, "layout keeps and trims the new optional fields")
func badOut(_ extra: [String: Any]) -> [String: Any]? {
    let base: [String: Any] = ["id": "n", "title": "T", "url": "https://example.com"]
    return (layout(["workspaces": [base.merging(extra) { $1 }]])?["workspaces"] as? [[String: Any]])?.first
}
check(badOut(["icon": "toolong"])?["icon"] == nil && badOut(["icon": "toolong"])?["title"] as? String == "T", "layout drops an icon over 4 characters but keeps the card")
check(badOut(["icon": "a\nb"])?["icon"] == nil && badOut(["icon": "  "])?["icon"] == nil, "layout drops a multi-line or blank icon")
check(badOut(["icon": "👨‍👩‍👧"])?["icon"] as? String == "👨‍👩‍👧", "layout counts a family emoji as one character")
check(badOut(["accent": "#ff0000"])?["accent"] == nil && badOut(["accent": "Sage"])?["accent"] == nil && badOut(["accent": 3])?["accent"] == nil, "layout drops accents outside the palette")
check(StartLayout.accents.allSatisfy { badOut(["accent": $0])?["accent"] as? String == $0 }, "layout accepts every palette accent")
check((badOut(["category": String(repeating: "c", count: 60)])?["category"] as? String)?.count == 24 && (badOut(["group": String(repeating: "g", count: 60)])?["group"] as? String)?.count == 24, "layout caps category and group at 24")
check(badOut(["category": "   ", "group": 5])?["category"] == nil && badOut(["category": "   ", "group": 5])?["group"] == nil, "layout drops blank or non-text category and group")
check(badOut(["newTab": false])?["newTab"] == nil && badOut(["newTab": "yes"])?["newTab"] == nil && badOut(["newTab": true])?["newTab"] as? Bool == true, "layout keeps newTab only when true")
check(StartLayout.sanitizedJSON("nope") == nil && StartLayout.sanitizedJSON(nil) == nil, "layout rejects non-dictionaries")
// Tab reordering: the pointer picks a slot, and a reorder may never drop or duplicate a tab
let edges: [CGFloat] = [100, 206, 312]
check(TabReorder.slot(forX: 0, rightEdges: edges) == 0, "pointer left of the strip picks the first slot")
check(TabReorder.slot(forX: 150, rightEdges: edges) == 1, "pointer inside the second tab picks slot 1")
check(TabReorder.slot(forX: 206, rightEdges: edges) == 1, "right edge belongs to its own tab")
check(TabReorder.slot(forX: 900, rightEdges: edges) == 2, "pointer past the strip picks the last slot")
check(TabReorder.slot(forX: 5, rightEdges: []) == 0, "empty strip does not crash")
check(TabReorder.edgeScroll(pointerX: 50, visibleMinX: 0, visibleMaxX: 100) == 0, "pointer inside the strip does not scroll")
check(TabReorder.edgeScroll(pointerX: 110, visibleMinX: 0, visibleMaxX: 100) == 10, "pointer just past the right end scrolls right by the overshoot")
check(TabReorder.edgeScroll(pointerX: -8, visibleMinX: 0, visibleMaxX: 100) == -8, "pointer past the left end scrolls left")
check(TabReorder.edgeScroll(pointerX: 5000, visibleMinX: 0, visibleMaxX: 100) == 24, "far pointer scrolls at the capped pace")
check(TabReorder.arranged(["a", "b", "c"], by: ["c", "a", "b"], id: { $0 }) == ["c", "a", "b"], "reorder follows the given order")
check(TabReorder.arranged(["a", "b", "c"], by: ["a", "b"], id: { $0 }) == nil, "reorder missing a tab is refused")
check(TabReorder.arranged(["a", "b", "c"], by: ["a", "a", "b"], id: { $0 }) == nil, "reorder duplicating a tab is refused")
check(TabReorder.arranged(["a", "b", "c"], by: ["a", "b", "z"], id: { $0 }) == nil, "reorder naming an unknown tab is refused")
check(TabReorder.arranged(["a", "b", "b"], by: ["a", "b", "b"], id: { $0 }) == nil, "model with duplicate ids is refused")
// Download speed: first sample has no rate, then a smoothed bytes-per-second
var speed = DownloadSpeed()
speed.add(bytes: 0, at: 10)
check(speed.bytesPerSecond == 0, "first sample has no speed yet")
speed.add(bytes: 1_000_000, at: 11)
check(speed.bytesPerSecond == 1_000_000, "1 MB in 1 s is 1 MB/s")
speed.add(bytes: 3_000_000, at: 12)
check(abs(speed.bytesPerSecond - 1_300_000) < 1, "a faster second blends in at 30%")
speed.add(bytes: 3_000_000, at: 12)
check(abs(speed.bytesPerSecond - 1_300_000) < 1, "same timestamp is ignored")
speed.add(bytes: 100, at: 13)
check(speed.bytesPerSecond > 0 && speed.bytesPerSecond < 1_300_000, "a count that went backwards slows the rate, never goes negative")
// Per-site zoom: clamped, rounded, 100% forgets the site
check(SiteZoom.clamped(0.3) == 0.5 && SiteZoom.clamped(9) == 3.0, "zoom is clamped to 50% to 300%")
check(SiteZoom.clamped(1.0999999999) == 1.1, "zoom steps are rounded to 2 decimals")
check(SiteZoom.updated([:], host: "finviz.com", zoom: 0.9) == ["finviz.com": 0.9], "zoom is saved for the host")
check(SiteZoom.updated(["finviz.com": 0.9], host: "finviz.com", zoom: 1.0).isEmpty, "100% removes the saved entry")
check(SiteZoom.updated(["a.com": 1.2], host: "", zoom: 2.0) == ["a.com": 1.2], "empty host (start page, file) saves nothing")
// Filter list conversion
func convert(_ lines: String) -> [[String: Any]] { FilterList.rules(from: lines) }
func trigger(_ r: [String: Any]) -> [String: Any] { r["trigger"] as! [String: Any] }
func action(_ r: [String: Any]) -> [String: String] { r["action"] as! [String: String] }
let net = convert("||ads.example.com^$third-party")
check(net.count == 1 && trigger(net[0])["url-filter"] as? String == "^[^:]+://+([^:/]+\\.)?ads\\.example\\.com[:/]", "host rule is anchored to the host")
check((trigger(net[0])["load-type"] as? [String]) == ["third-party"] && (trigger(net[0])["resource-type"] as! [String]).contains("document"), "third-party rule blocks ad frames too")
check(!(trigger(convert("/banner/ads.js")[0])["resource-type"] as! [String]).contains("document"), "a rule without third-party never blocks the page itself")
let exc = convert("@@||good.com^$script,domain=a.com|~b.com\n||good.com^")
check(action(exc[0])["type"] == "block" && action(exc[1])["type"] == "ignore-previous-rules", "exceptions come after blocks")
check((trigger(exc[1])["if-domain"] as? [String]) == ["*a.com"] && (trigger(exc[1])["resource-type"] as? [String]) == ["script"], "domain and type options carry over")
let frame = convert("||x.example^$subdocument")
check((trigger(frame[0])["load-context"] as? [String]) == ["child-frame"], "subdocument only blocks frames")
check(FilterList.urlFilter("/ad_*/img?x=1") == "/ad_.*/img\\?x=1", "wildcards and specials are converted")
check(FilterList.urlFilter("|https://a.test/|") == "^https://a\\.test/$", "start and end anchors")
let css = convert("example.com##.ad-box\n##.generic\nshop.com#@#.generic\nexample.org#@#.never")
check(css.count == 2 && css.contains { (trigger($0)["if-domain"] as? [String]) == ["*example.com"] && action($0)["selector"] == ".ad-box" }, "site hiding rule")
check(css.contains { (trigger($0)["unless-domain"] as? [String]) == ["*shop.com"] && action($0)["selector"] == ".generic" }, "hiding exception becomes unless-domain")
let skipped = "! comment\n[Adblock Plus 2.0]\n||a.com^$csp=script-src\n||a.com^$redirect=noopjs\nb.com#?#.x:-abp-has(.y)\nb.com##+js(foo)\n##a{} body{background:url(//evil)}\n/ad[0-9]+/\nab\ngoogle.*##.x\n||ads.com^$domain=google.*"
check(convert(skipped).isEmpty, "unsupported and unsafe rules are skipped, never widened")
check(convert("##article:has(header:has(.sponsored))").isEmpty && convert("##li:has(.ad)").count == 1, "nested :has() is skipped, a single one is kept")
check(convert((0..<65).map { "##.c\($0)" }.joined(separator: "\n")).count == 3, "selectors are grouped")
// Sites with blocking off
check(ShieldSites.covers(["example.com"], host: "WWW.Example.com") && ShieldSites.covers(["example.com"], host: "a.example.com"), "a site covers www and subdomains")
check(!ShieldSites.covers(["example.com"], host: "badexample.com"), "lookalike host is not covered")
check(ShieldSites.toggled([], host: "www.example.com") == ["example.com"] && ShieldSites.toggled(["example.com"], host: "a.example.com") == [], "toggle adds and removes")
// Your own bangs
check(SearchBangs.key(" !Jira ") == "jira" && SearchBangs.key("a b") == nil && SearchBangs.key("") == nil, "bang key is cleaned or refused")
check(SearchBangs.template("jira.test/s?q=%s") == "https://jira.test/s?q=%s", "template gets https")
check(SearchBangs.template("javascript:alert(%s)") == nil && SearchBangs.template("file:///%s") == nil && SearchBangs.template("https://a.test/") == nil, "only http(s) with %s")
let bangs = ["j": "https://jira.test/s?q=%s"]
check(SearchBangs.resolve("!j a&b c", custom: bangs)?.absoluteString == "https://jira.test/s?q=a%26b%20c", "leading bang searches, encoded")
check(SearchBangs.resolve("login bug !J", custom: bangs)?.absoluteString == "https://jira.test/s?q=login%20bug", "trailing bang works")
check(SearchBangs.resolve("!j", custom: bangs)?.absoluteString == "https://jira.test/", "bang alone opens the site")
check(SearchBangs.resolve("!x hi", custom: bangs) == nil && SearchBangs.resolve("hello", custom: bangs) == nil, "unknown bang and plain text fall through")
// Keyboard shortcuts
let sc = KeyShortcut(key: "T", command: true, shift: true)
check(sc.stored == "cmd+shift+t" && KeyShortcut(stored: sc.stored) == sc && sc.display == "⇧⌘T", "shortcut round trip")
check(KeyShortcut(stored: "cmd++")?.key == "+" && KeyShortcut(stored: "hyper+a") == nil && KeyShortcut(stored: "") == nil, "plus key and junk")
check(!KeyShortcut(key: "a").isUsable && !KeyShortcut(key: "a", option: true).isUsable && KeyShortcut(key: "a", control: true).isUsable, "needs command or control")
check(KeyShortcut(key: "}", command: true, shift: true) == KeyShortcut(key: "}", command: true) && KeyShortcut(key: "t", command: true, shift: true).shift, "shift is part of a punctuation key")
check(KeyShortcut(key: "\u{f702}", command: true).display == "⌘←" && KeyShortcut(key: "\u{7f}", command: true).display == "⌘⌫", "special keys have names")
check(OnyxTheme.named("nope").id == "black" && OnyxTheme.css(0x0E0E11) == "#0E0E11", "theme fallback and css color")
// Market data budget
var limiter = RateLimiter(limit: 3, window: 60)
let t0 = Date()
check((0..<3).allSatisfy { _ in limiter.allow(now: t0) } && !limiter.allow(now: t0.addingTimeInterval(30)), "limiter refuses past the limit")
check(limiter.allow(now: t0.addingTimeInterval(61)), "limiter frees up after the window")
// Bookmark folders and the adaptive bar
do {
    let old = Data(#"[{"id":"a","title":"A","shortcut":"⌘1","urlString":"https://a.test","domain":"a.test","iconName":"globe"},{"title":"B","urlString":"https://b.test"}]"#.utf8)
    let oldItems = try! JSONDecoder().decode([BookmarkItem].self, from: old)
    check(oldItems.count == 2 && oldItems.allSatisfy { !$0.isFolder && $0.parentId == nil } && oldItems[0].id == "a" && oldItems[1].title == "B", "old bookmark JSON loads as top-level bookmarks in order")
    let reenc = String(data: try! JSONEncoder().encode(oldItems[0]), encoding: .utf8)!
    check(!reenc.contains("kind") && !reenc.contains("parentId"), "plain bookmarks encode without new keys")
    let f = BookmarkItem.folder(id: "f", title: "Work")
    let c = BookmarkItem(id: "c", title: "C", urlString: "https://c.test", parentId: "f")
    let rt = try! JSONDecoder().decode([BookmarkItem].self, from: try! JSONEncoder().encode([oldItems[0], f, c]))
    check(rt == [oldItems[0], f, c] && rt[1].isFolder && rt[2].parentId == "f", "new format round trips")
    struct OldBookmark: Codable { var id: String; var title: String; var shortcut: String; var urlString: String; var domain: String; var iconName: String }
    let asOld = try? JSONDecoder().decode([OldBookmark].self, from: try! JSONEncoder().encode([f, c]))
    check(asOld?.count == 2 && asOld?[0].urlString == "", "an older build's shape still decodes folders")
    let fNoUrl = try! JSONDecoder().decode([BookmarkItem].self, from: Data(#"[{"id":"x","title":"X","kind":"folder"},{"id":"y","title":"Y","urlString":"https://y.test","kind":"future"}]"#.utf8))
    check(fNoUrl[0].isFolder && fNoUrl[0].urlString == "" && !fNoUrl[1].isFolder, "folder without url and unknown kind decode")
    check((try? JSONDecoder().decode([BookmarkItem].self, from: Data(#"[{"title":"no url"}]"#.utf8))) == nil, "a bookmark without url still fails like before (salvaged by Persistence)")

    func bm(_ id: String, _ parent: String? = nil) -> BookmarkItem { BookmarkItem(id: id, title: id, urlString: "https://\(id).test", parentId: parent) }
    func fo(_ id: String, _ parent: String? = nil) -> BookmarkItem { BookmarkItem.folder(id: id, title: id, parentId: parent) }
    func ids(_ a: [BookmarkItem]) -> [String] { a.map { $0.id } }
    let tree = [bm("a"), fo("F"), bm("b", "F"), fo("G", "F"), bm("c", "G"), bm("d"), bm("e", "missing"), bm("f", "a")]
    check(ids(BookmarkTree.children(of: nil, in: tree)) == ["a", "F", "d", "e", "f"], "orphans and bookmark-parents count as top level")
    check(ids(BookmarkTree.slotItems(tree)) == ["a", "d", "e", "f"], "Cmd+1..9 slots are top-level bookmarks, folders skipped")
    check(BookmarkTree.slotItems((0..<12).map { bm("n\($0)") }).count == 9, "at most nine slots")
    check(ids(BookmarkTree.bookmarks(under: "F", in: tree)) == ["b", "c"], "open all lists nested bookmarks in order")
    check(BookmarkTree.flattened(tree).map { "\($0.item.id)\($0.depth)" } == ["a0", "F0", "b1", "G1", "c2", "d0", "e0", "f0"], "flattened depth order")
    let cyc = [fo("A", "B"), fo("B", "A"), bm("x", "A")]
    check(ids(BookmarkTree.children(of: nil, in: cyc)).count == 1 && ids(BookmarkTree.flattened(cyc).map { $0.item }).count == 3, "a folder cycle is broken, nothing lost")
    check(BookmarkTree.moving("F", toParent: "G", before: nil, in: tree) == nil && BookmarkTree.moving("F", toParent: "F", before: nil, in: tree) == nil && BookmarkTree.moving("a", toParent: "d", before: nil, in: tree) == nil, "no folder into itself, its child, or a bookmark")
    let m1 = BookmarkTree.moving("d", toParent: "F", before: "b", in: tree)!
    check(ids(BookmarkTree.children(of: "F", in: m1)) == ["d", "b", "G"], "move into folder before a sibling")
    let m2 = BookmarkTree.moving("a", toParent: nil, before: "d", in: tree)!
    check(ids(BookmarkTree.children(of: nil, in: m2)) == ["F", "a", "d", "e", "f"], "reorder on the bar")
    let m3 = BookmarkTree.moving("a", toParent: nil, before: "a", in: tree)!
    check(ids(BookmarkTree.children(of: nil, in: m3)) == ["F", "d", "e", "f", "a"] || ids(BookmarkTree.children(of: nil, in: m3)) == ids(BookmarkTree.children(of: nil, in: tree)), "moving before itself does not crash or drop")
    check(BookmarkTree.moving("b", toParent: nil, before: nil, in: tree)!.count == tree.count, "move keeps every item")
    check(ids(BookmarkTree.deleting("F", in: tree)) == ["a", "d", "e", "f"], "delete folder with contents removes descendants")
    let k = BookmarkTree.deletingFolderKeepingContents("F", in: tree)
    check(ids(BookmarkTree.children(of: nil, in: k)) == ["a", "b", "G", "d", "e", "f"] && !k.contains { $0.id == "F" } && ids(BookmarkTree.children(of: "G", in: k)) == ["c"], "delete folder keeping contents promotes members in place")
    let k2 = BookmarkTree.deletingFolderKeepingContents("G", in: tree)
    check(ids(BookmarkTree.children(of: "F", in: k2)) == ["b", "c"], "nested folder contents move up one level")
    check(BookmarkTree.folderTargets(in: tree, excluding: "F").isEmpty && BookmarkTree.folderTargets(in: tree, excluding: "a").map { $0.folder.id } == ["F", "G"], "move targets exclude self and descendants")
}
do {
    typealias S = BookmarkBarItemSpec
    let few = [S(isFolder: false, labelWidth: 40), S(isFolder: true, labelWidth: 30)]
    check(BookmarkBarLayout.plan(few, available: 400) == BookmarkBarPlan(mode: .full, visibleCount: 2, hasOverflow: false), "all fit: full labels")
    let wide = (0..<6).map { _ in S(isFolder: false, labelWidth: 200) }
    check(BookmarkBarLayout.plan(wide, available: 6 * 151 + 10).mode == .shortened, "long labels shorten to 120 before icons")
    check(BookmarkBarLayout.itemWidth(wide[0], mode: .shortened) == 6 + 14 + 5 + 120 + 6, "shortened width is capped")
    let many = (0..<30).map { _ in S(isFolder: false, labelWidth: 60) }
    let p = BookmarkBarLayout.plan(many, available: 30 * 26 + 29 * 2)
    check(p.mode == .iconsOnly && p.visibleCount == 30 && !p.hasOverflow, "favicon only when it fits icons")
    let q = BookmarkBarLayout.plan(many, available: 300)
    check(q.mode == .iconsOnly && q.hasOverflow && q.visibleCount > 0 && q.visibleCount < 30 && BookmarkBarLayout.itemWidth(many[0], mode: .iconsOnly) * CGFloat(q.visibleCount) + 2 * CGFloat(q.visibleCount - 1) <= 300 - 28, "overflow holds the rest and visible ones fit")
    check(BookmarkBarLayout.plan(many, available: 10) == BookmarkBarPlan(mode: .iconsOnly, visibleCount: 0, hasOverflow: true), "nothing fits: all in overflow")
    check(BookmarkBarLayout.plan([], available: 0) == BookmarkBarPlan(mode: .full, visibleCount: 0, hasOverflow: false), "empty bar")
    check(BookmarkBarLayout.itemWidth(S(isFolder: true, labelWidth: 300), mode: .iconsOnly) == 6 + 14 + 5 + 64 + 4 + 8 + 6, "folders keep a short label in icon mode")
    var last = 99
    var monotone = true
    for w in stride(from: 1200, through: 100, by: -20) { let v = BookmarkBarLayout.plan(many, available: CGFloat(w)).visibleCount; if v > last { monotone = false }; last = v }
    check(monotone, "narrower never shows more")
    let fr: [(minX: CGFloat, maxX: CGFloat, droppableFolder: Bool)] = [(12, 60, false), (62, 140, true), (142, 200, false)]
    check(BookmarkDrop.target(x: 100, frames: fr) == .folder(1) && BookmarkDrop.target(x: 70, frames: fr) == .insert(1) && BookmarkDrop.target(x: 30, frames: fr) == .insert(0) && BookmarkDrop.target(x: 190, frames: fr) == .insert(3) && BookmarkDrop.target(x: 135, frames: fr) == .insert(2), "drop target: folder middle or nearest gap")
}
runTabTests(check)
d.removePersistentDomain(forName: suite)
try? FileManager.default.removeItem(at: scratchRecovery)
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)
