import Cocoa
import WebKit
import UniformTypeIdentifiers

extension BrowserController {
    // MARK: - Dedicated Settings Tab & Native Bridge
    @objc func openSettingsTab() {
        if let idx = tabs.firstIndex(where: { isSettingsURL($0.url) }) {
            selectTab(at: idx)
            return
        }
        if activeTab.url.isFileURL && activeTab.url.path.contains("startpage.html") && tabs.count == 1 {
            loadURL(settingsPageURL)
        } else {
            createNewTab(url: settingsPageURL, switchTo: true)
        }
    }
    
    @objc func menuOpenSettings() {
        openSettingsTab()
    }
    
    func sendSettingsPayload(to webView: WKWebView) {
        let defaults = UserDefaults.standard
        let startup = startupBehavior
        let showBookmarks = defaults.object(forKey: "OnyxShowBookmarksBar") as? Bool ?? true
        let newsEnabled = defaults.object(forKey: "OnyxNewsEnabled") as? Bool ?? true
        let offerSavePasswords = defaults.object(forKey: "OnyxOfferSavePasswords") as? Bool ?? true
        let downloadsPath = (try? FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: false).path) ?? "~/Downloads"
        
        let profList: [[String: Any]] = profiles.map { p in
            let tCount = (p.id == activeProfile.id) ? tabs.count : (profileTabs[p.id]?.count ?? 0)
            return [
                "id": p.id,
                "name": p.name,
                "colorHex": p.colorHex,
                "tabCount": tCount,
                "isActive": (p.id == activeProfile.id),
                "isDefault": p.isDefault || p.id == "personal"
            ]
        }
        
        let residentMB = getResidentMemoryMB()
        let payload: [String: Any] = [
            "searchEngine": SearchEngines.current,
            "startup": startup,
            "showBookmarksBar": showBookmarks,
            "adBlockEnabled": isAdBlockEnabled,
            "newsEnabled": newsEnabled,
            "offerSavePasswords": offerSavePasswords,
            "downloadsPath": downloadsPath,
            "isDefaultBrowser": DefaultBrowser.isDefault,
            "shortcuts": shortcutList,
            "marketKeyConfigured": marketAPIKey() != nil,
            "bangs": customBangs.sorted { $0.key < $1.key }.map { ["key": $0.key, "url": $0.value] },
            "themes": OnyxTheme.all.map { ["id": $0.id, "name": $0.name, "accent": OnyxTheme.css($0.accent), "chrome": OnyxTheme.css($0.chrome)] },
            "theme": theme.id,
            "verticalTabs": isVerticalTabs,
            "compactMode": isCompactMode,
            "profiles": profList,
            "activeProfileId": activeProfile.id,
            "appVersion": appVersionString,
            "ramUsage": residentMB > 0 ? String(format: "%.1f MB", residentMB) : "–"
        ]
        
        guard let json = JS.literal(payload) else { return }
        let js = "if (window.renderSettings) window.renderSettings(\(json));"
        DispatchQueue.main.async {
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }
    
    func getResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        if kerr == KERN_SUCCESS {
            return Double(info.resident_size) / (1024.0 * 1024.0)
        }
        return 0
    }
    
    /// "1.2.0 (abc1234)": the release and the commit this build was made from (build.sh writes it).
    var appVersionString: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
    
    func handleSettingsMessage(_ dict: [String: Any], from webView: WKWebView?) {
        guard let action = dict["action"] as? String else { return }
        let defaults = UserDefaults.standard
        
        switch action {
        case "getSettings":
            break
            
        case "setSearchEngine":
            if let engine = dict["engine"] as? String {
                setLiveSearchEngine(engine)
            }
            
        case "setPins":
            // Start page "Pinned" grid. Validated again here: only http(s) addresses, short titles.
            guard let raw = dict["pins"] as? [[String: Any]] else { break }
            let clean: [[String: String]] = raw.prefix(24).compactMap { pin in
                guard let title = (pin["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                      let urlStr = pin["url"] as? String, let url = URL(string: urlStr),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
                return ["title": String(title.prefix(40)), "url": url.absoluteString]
            }
            if let data = try? JSONSerialization.data(withJSONObject: clean) {
                defaults.set(data, forKey: pinsKey(for: profileID(owning: webView)))
                OnyxLog.persistence.notice("saved \(clean.count, privacy: .public) start page pins")
            } else {
                OnyxLog.persistence.error("could not encode start page pins")
            }
            
        case "onboardingDone":
            defaults.set(true, forKey: "OnyxOnboardingDone")
            
        case "setStartLayout":
            // Start page tab order and workspace cards. Validated again here, like the pins.
            if let data = StartLayout.sanitizedJSON(dict["layout"]) {
                defaults.set(data, forKey: "OnyxStartLayout")
                OnyxLog.persistence.notice("saved start page layout")
            } else {
                OnyxLog.persistence.error("rejected malformed start page layout")
            }
            
        case "addBang":
            if let key = (dict["key"] as? String).flatMap(SearchBangs.key),
               let template = (dict["url"] as? String).flatMap(SearchBangs.template) {
                var bangs = customBangs
                bangs[key] = template
                defaults.set(bangs, forKey: "OnyxBangs")
            } else {
                showVaultToastHUD(icon: "exclamationmark.triangle.fill", title: "BANG NOT SAVED", message: "Use letters for the bang and an address containing %s")
            }
            
        case "setMarketKey":
            let key = (dict["key"] as? String) ?? ""
            if !setMarketAPIKey(key) {
                showVaultToastHUD(icon: "exclamationmark.triangle.fill", title: "KEY NOT SAVED", message: "A Finnhub key is 16 to 64 letters and numbers")
            }
            
        case "testMarketKey":
            testMarketKey(in: webView)
            
        case "openFinnhubSignup":
            if let url = URL(string: "https://finnhub.io/register") { createNewTab(url: url) }
            
        case "removeBang":
            if let key = dict["key"] as? String {
                var bangs = customBangs
                bangs.removeValue(forKey: key)
                defaults.set(bangs, forKey: "OnyxBangs")
            }
            
        case "recordShortcut":
            if let id = dict["id"] as? String {
                recordShortcut(for: id) { [weak self] in
                    if let webView = webView { self?.sendSettingsPayload(to: webView) }
                }
            }
            
        case "resetShortcuts":
            resetShortcuts()
            
        case "setTheme":
            if let id = dict["id"] as? String {
                setTheme(id)
            }
            
        case "setVerticalTabs":
            if let enabled = dict["enabled"] as? Bool {
                setVerticalTabs(enabled)
            }
            
        case "setCompactMode":
            if let enabled = dict["enabled"] as? Bool {
                setCompactMode(enabled)
            }
            
        case "setStartup":
            if let mode = dict["mode"] as? String, ["startpage", "restore", "blank"].contains(mode) {
                defaults.set(mode, forKey: "OnyxStartupBehavior")
                saveSession()
            }
            
        case "setShowBookmarksBar":
            if let enabled = dict["enabled"] as? Bool {
                setBookmarksBarVisible(enabled)
            }
            
        case "setAdBlockEnabled":
            if let enabled = dict["enabled"] as? Bool {
                defaults.set(enabled, forKey: "OnyxAdBlockEnabled")
                applyAdBlockSetting()
            }
            
        case "setNewsEnabled":
            if let enabled = dict["enabled"] as? Bool {
                defaults.set(enabled, forKey: "OnyxNewsEnabled")
                for tab in tabs where isStartPageURL(tab.url) {
                    tab.webView.evaluateJavaScript(startPageNewsScript(), completionHandler: nil)
                }
            }
            
        case "setOfferSavePasswords":
            if let enabled = dict["enabled"] as? Bool {
                defaults.set(enabled, forKey: "OnyxOfferSavePasswords")
            }
            
        case "switchWorkspace":
            if let profId = dict["id"] as? String, let prof = profiles.first(where: { $0.id == profId }) {
                switchToProfile(prof)
            }
            
        case "createWorkspace":
            if let name = dict["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let colorHex = (dict["colorHex"] as? String).flatMap { NSColor(hex: $0) != nil ? $0 : nil }
                addCustomProfile(name: name.trimmingCharacters(in: .whitespacesAndNewlines), hex: colorHex)
            }
            
        case "deleteWorkspace":
            if let profId = dict["id"] as? String {
                deleteCustomProfile(id: profId)
            }
            
        case "clearCache":
            clearActiveProfileCache()
            
        case "openDownloads":
            if let url = try? FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
                NSWorkspace.shared.open(url)
            }
            
        case "openPasswords":
            togglePasswordsPopover()

        case "makeDefaultBrowser":
            requestDefaultBrowser()

        default:
            return
        }
        
        // Every action re-syncs the page so it always reflects native state.
        if let webView = webView {
            sendSettingsPayload(to: webView)
        }
    }
    
    /// Pushes saved pins to the start page; nothing saved yet leaves its built-in defaults.
    /// Always sent (null when nothing is saved) so the page can restore its local backup.
    func startPagePinsScript(for webView: WKWebView) -> String? {
        let json = UserDefaults.standard.data(forKey: pinsKey(for: profileID(owning: webView))).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        return "if (window.setPins) window.setPins(\(json));"
    }
    
    /// Each workspace has its own Pinned list. Personal keeps the original key, so the pins saved
    /// before workspaces had their own stay there.
    func pinsKey(for profileID: String) -> String {
        profileID == "personal" ? "OnyxStartPins" : "OnyxStartPins.\(profileID)"
    }
    
    /// The workspace a web view belongs to: a background workspace's tab, else the open one.
    func profileID(owning webView: WKWebView?) -> String {
        profileTabs.first { $0.value.contains { $0.webView === webView } }?.key ?? activeProfile.id
    }
    
    /// Whether the first-run card was dismissed, and the current search engine for its picker.
    func startPageOnboardingScript() -> String {
        let done = UserDefaults.standard.bool(forKey: "OnyxOnboardingDone")
        return "if (window.setOnboarding) window.setOnboarding(\(done), \(JS.string(SearchEngines.current)));"
    }
    
    /// Same contract as the pins: always sent, null when nothing is saved.
    func startPageLayoutScript() -> String {
        let json = UserDefaults.standard.data(forKey: "OnyxStartLayout").flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        return "if (window.setStartLayout) window.setStartLayout(\(json));"
    }
    
    func startPageNewsScript() -> String {
        let enabled = UserDefaults.standard.object(forKey: "OnyxNewsEnabled") as? Bool ?? true
        return "if (window.setNewsEnabled) window.setNewsEnabled(\(enabled));"
    }
    
    // MARK: - Script Message Routing & Sender Verification
    /// Where a script message came from. Privileged bridges only answer Onyx's own pages;
    /// everything else on the web is untrusted and may post any message it likes.
    private func messageSource(_ message: WKScriptMessage) -> (isInternal: Bool, isSearchPage: Bool, url: URL?) {
        let frameURL = message.frameInfo.request.url
        guard message.frameInfo.isMainFrame else { return (false, false, frameURL) }
        return (isInternalPageURL(frameURL), isSearchURL(frameURL) || isResearchURL(frameURL), frameURL)
    }
    
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let source = messageSource(message)
        let body = message.body as? [String: Any]
        
        switch message.name {
        // Onyx's context-menu probe. Registered only in Onyx's own content world, so page
        // scripts cannot post it; any frame is fine.
        case "onyxContextMenu":
            guard let dict = body, let webView = message.webView as? OnyxWebView else { return }
            handleContextMenuMessage(dict, from: webView)
        // Posted by pages Onyx injects into web content: allowed from the web, but scoped.
        case "onyxSavePasswordPrompt":
            guard message.frameInfo.isMainFrame, let dict = body, let webView = message.webView else { return }
            handleSavePasswordPromptMessage(dict, from: webView)
        case "bypassBotChallenge":
            guard source.isSearchPage, let webView = message.webView else { return }
            handleBotChallenge(in: webView)
        case "openProfileManager":
            guard source.isInternal || source.isSearchPage else { return }
            showProfileManagerPopover()
            
        // Privileged bridges: Onyx's bundled start page and settings page only.
        default:
            guard source.isInternal else {
                OnyxLog.security.notice("blocked \(message.name, privacy: .public) from untrusted frame \(source.url?.absoluteString ?? "nil", privacy: .private)")
                return
            }
            switch message.name {
            case "onyxSettings":
                if let dict = body { handleSettingsMessage(dict, from: message.webView) }
            case "onyxNavigate", "onyxSwitchWorkspace":
                if let urlStr = body?["url"] as? String, !urlStr.isEmpty {
                    let target = resolveQuery(urlStr)
                    // The start page may only send the tab to the web or back to Onyx pages.
                    guard ["http", "https"].contains(target.scheme?.lowercased() ?? "") || isInternalPageURL(target) else { return }
                    if body?["newTab"] as? Bool == true {
                        createNewTab(url: target)
                    } else if let tab = tabs.first(where: { $0.webView == message.webView }) {
                        noteTypedGuess(tab: tab, input: urlStr, url: target)
                        loadTabURL(tab: tab, url: target)
                    } else {
                        loadURL(target)
                    }
                }
            case "onyxOpenSettings":
                openSettingsTab()
            case "onyxSetSearchEngine":
                if let engine = body?["engine"] as? String { setLiveSearchEngine(engine) }
            case "onyxFetchSuggestions":
                if let query = body?["query"] as? String, let reqId = body?["reqId"] as? String {
                    fetchSuggestionsForWeb(query: query, reqId: reqId, from: message.webView)
                }
            default:
                break
            }
        }
    }
    
    // MARK: - Start Page Feed Proxy
    /// The start page runs from file://, which (correctly) cannot read cross-origin feeds that
    /// lack CORS headers. This proxies an allowlisted set of feed hosts for Onyx's own pages only.
    static let feedHostAllowlist: Set<String> = [
        "news.google.com", "hn.algolia.com", "feeds.bbci.co.uk", "www.aljazeera.com",
        "www.theverge.com", "feeds.arstechnica.com", "api.github.com",
        "api.exchange.coinbase.com", "api.frankfurter.dev", "home.treasury.gov"
    ]
    private static let feedMaxBytes = 3_000_000
    
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.name == "onyxFetchFeed" || message.name == "onyxMarket" else { return replyHandler(nil, "unknown handler") }
        guard messageSource(message).isInternal else { return replyHandler(nil, "untrusted sender") }
        if message.name == "onyxMarket" { return handleMarketMessage(message.body as? [String: Any], reply: replyHandler) }
        guard let urlStr = (message.body as? [String: Any])?["url"] as? String,
              let url = URL(string: urlStr), url.scheme == "https",
              let host = url.host?.lowercased(), BrowserController.feedHostAllowlist.contains(host) else {
            return replyHandler(nil, "url not allowed")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.setValue("application/json, application/rss+xml, application/atom+xml, text/xml, text/csv, */*", forHTTPHeaderField: "Accept")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        request.setValue("Onyx/\(version) (macOS)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let ok = ((response as? HTTPURLResponse)?.statusCode ?? 0) < 400
            let tooBig = (data?.count ?? 0) > BrowserController.feedMaxBytes
            let text = tooBig ? nil : data.flatMap { String(data: $0, encoding: .utf8) }
            DispatchQueue.main.async {
                if tooBig {
                    replyHandler(nil, "response too large")
                } else if error == nil, ok, let text = text {
                    replyHandler(text, nil)
                } else {
                    replyHandler(nil, error?.localizedDescription ?? "fetch failed")
                }
            }
        }.resume()
    }
}
