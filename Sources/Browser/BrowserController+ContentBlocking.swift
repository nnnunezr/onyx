import Cocoa
import WebKit
import UniformTypeIdentifiers

extension BrowserController {
    // MARK: - Private Search & Bot Challenge Bypass Engine
    /// The "Search on Brave instead" button on DuckDuckGo's bot check. Only runs when Natan
    /// clicks it: Onyx used to detect the check itself, delete DuckDuckGo's cookies and silently
    /// rerun the search on Brave.
    func handleBotChallenge(in webView: WKWebView) {
        let query = extractSearchQuery(from: webView.url)
        guard !query.isEmpty else { return }
        var comps = URLComponents(string: "https://search.brave.com/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        if let url = comps.url {
            webView.load(URLRequest(url: url))
        }
    }
    
    // MARK: - Global Ad & Tracker Blocker + YouTube Ad Engine
    
    var isAdBlockEnabled: Bool {
        return UserDefaults.standard.object(forKey: "OnyxAdBlockEnabled") as? Bool ?? true
    }
    
    func setupYouTubeAdBlocker(for config: WKWebViewConfiguration) {
        guard isAdBlockEnabled else { return }
        // Sites with blocking turned off keep the script out as well.
        let off = JS.literal(shieldOffSites) ?? "[]"
        let source = "if (!\(off).some(h => location.hostname === h || location.hostname.endsWith('.' + h))) {\n\(youTubeAdBlockerSource)\n}"
        let userScript = WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        config.userContentController.addUserScript(userScript)
    }

    // High-speed native ad/tracker rule compilation with YouTube ad shield
    func setupAdBlocker() {
        let blockedDomains = [
            // Third-party Ad & Tracker Networks (Never block first-party youtube.com to prevent video player streaming breakage)
            "googleads\\.g\\.doubleclick\\.net",
            "pagead2\\.googlesyndication\\.com",
            "adservice\\.google\\.com",
            "static\\.doubleclick\\.net",
            "doubleclick\\.net",
            "google-analytics\\.com",
            "googlesyndication\\.com",
            "googleadservices\\.com",
            "adnxs\\.com",
            "scorecardresearch\\.com",
            "facebook\\.net",
            "connect\\.facebook\\.net",
            "hotjar\\.com",
            "clarity\\.ms",
            "criteo\\.com",
            "criteo\\.net",
            "outbrain\\.com",
            "taboola\\.com",
            "amazon-adsystem\\.com",
            "ads-twitter\\.com",
            "analytics\\.twitter\\.com",
            "pubmatic\\.com",
            "openx\\.net",
            "rubiconproject\\.com",
            "rubiconproject\\.net",
            "casalemedia\\.com",
            "indexww\\.com",
            "adsrvr\\.org",
            "popads\\.net",
            "popcash\\.net",
            "adsterra\\.com",
            "quantserve\\.com",
            "moatads\\.com",
            "serving-sys\\.com",
            "adroll\\.com",
            "adform\\.net",
            "smartadserver\\.com",
            "bidswitch\\.net",
            "media\\.net"
        ]
        
        // Anchored to the request's host (the domain or a subdomain of it), third-party loads only.
        // The old ".*domain.*" filters blocked any URL that merely contained a tracker name, such
        // as a search for "doubleclick.net", with no feedback.
        var rules: [[String: Any]] = blockedDomains.map { pattern in
            ["trigger": ["url-filter": "^[^:]+://+([^:/]+\\.)?" + pattern + "[:/]", "load-type": ["third-party"]],
             "action": ["type": "block"]]
        }
        
        // Native CSS display:none for YouTube promo / ad nodes
        let ytAdSelectors = "#masthead-ad, #player-ads, ytd-ad-slot-renderer, ytd-in-feed-ad-layout-renderer, ytd-promoted-sparkles-web-renderer, ytd-promoted-video-renderer, ytd-compact-promoted-video-renderer, ytd-banner-promo-renderer, ytd-statement-banner-renderer, ytd-action-companion-ad-renderer, ytd-merch-shelf-renderer, .ytd-merch-shelf-renderer, .ytp-ad-overlay-container, .ytp-ad-message-container, .ytp-ad-preview-container, .ytp-ad-image-overlay, .ytp-ad-text-overlay, ytd-engagement-panel-section-list-renderer[target-id='engagement-panel-ads'], ytd-companion-slot-renderer, yt-mealbar-promo-renderer, ytd-mealbar-promo-renderer, ytd-enforcement-message-view-model"
        
        rules.append([
            "trigger": ["url-filter": ".*youtube\\.com.*"],
            "action": ["type": "css-display-none", "selector": ytAdSelectors]
        ])
        
        // Native CSS display:none for general web ad slots
        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": [
                "type": "css-display-none",
                "selector": "[id^='google_ads_'], [id^='div-gpt-ad'], .adsbygoogle, .ad-banner, [data-ad-unit], [data-ad-slot]"
            ]
        ])
        
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: []),
              let jsonStr = String(data: data, encoding: .utf8) else { return }
        
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "OnyxFastRules",
            encodedContentRuleList: jsonStr
        ) { [weak self] ruleList, error in
            if let ruleList = ruleList, let self = self {
                self.adBlockRuleList = ruleList
                self.applyAdBlockSetting()
            }
        }
    }
    
    /// Brings every workspace configuration in line with the stored ad-block preference:
    /// native rule list plus the YouTube script (user scripts are rebuilt so it can be dropped).
    func applyAdBlockSetting() {
        let enabled = isAdBlockEnabled
        for (_, config) in profileConfigurations {
            let ucc = config.userContentController
            ucc.removeAllContentRuleLists()
            if enabled { activeRuleLists.forEach(ucc.add) }
            ucc.removeAllUserScripts()
            installUserScripts(for: config)
        }
    }
    
    /// All per-configuration user scripts. Safe to call again after removeAllUserScripts().
    func installUserScripts(for config: WKWebViewConfiguration) {
        setupYouTubeAdBlocker(for: config)
        installSearchThemeScripts(for: config)
        // Onyx's own content world: pages cannot see or spoof the context-menu probe.
        config.userContentController.addUserScript(WKUserScript(source: onyxContextMenuScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
    }
}

// MARK: - Filter lists and per-site switch
extension BrowserController {
    static let filterListSources: [(name: String, url: URL)] = [
        ("easylist", URL(string: "https://easylist.to/easylist/easylist.txt")!),
        ("easyprivacy", URL(string: "https://easylist.to/easylist/easyprivacy.txt")!),
        ("cookie", URL(string: "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt")!)
    ]
    /// The lists ask to be refreshed every 4 days.
    static let filterListMaxAge: TimeInterval = 4 * 24 * 60 * 60

    /// The built-in rules plus whichever filter lists are compiled.
    var activeRuleLists: [WKContentRuleList] {
        [adBlockRuleList].compactMap { $0 } + filterRuleLists.sorted { $0.key < $1.key }.map(\.value)
    }

    func filterListDate(_ name: String) -> Date? {
        UserDefaults.standard.object(forKey: "OnyxFilterListDate.\(name)") as? Date
    }

    /// Uses the lists compiled on an earlier run at once, then refreshes the old or missing ones.
    /// shortcut: checked at launch only; add a timer if Onyx stays open for weeks.
    func setupFilterLists() {
        for list in Self.filterListSources {
            WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: "Onyx-\(list.name)") { [weak self] found, _ in
                guard let self = self else { return }
                if let found = found {
                    self.filterRuleLists[list.name] = found
                    self.applyAdBlockSetting()
                }
                let age = self.filterListDate(list.name).map { Date().timeIntervalSince($0) }
                if found == nil || age == nil || age! > Self.filterListMaxAge {
                    self.updateFilterList(list.name, from: list.url)
                }
            }
        }
    }

    /// Downloads, converts and compiles one list. A failure keeps whatever was compiled before.
    private func updateFilterList(_ name: String, from url: URL) {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        URLSession(configuration: .ephemeral).dataTask(with: request) { [weak self] data, response, _ in
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data = data, data.count < 20_000_000,
                  let text = String(data: data, encoding: .utf8), text.hasPrefix("[Adblock") else {
                OnyxLog.webkit.error("filter list \(name, privacy: .public): download failed")
                return
            }
            let rules = FilterList.rules(from: text)
            guard !rules.isEmpty, let json = try? JSONSerialization.data(withJSONObject: rules),
                  let encoded = String(data: json, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "Onyx-\(name)", encodedContentRuleList: encoded) { compiled, error in
                    guard let self = self, let compiled = compiled else {
                        OnyxLog.webkit.error("filter list \(name, privacy: .public): \(error?.localizedDescription ?? "not compiled", privacy: .public)")
                        return
                    }
                    self.filterRuleLists[name] = compiled
                    UserDefaults.standard.set(Date(), forKey: "OnyxFilterListDate.\(name)")
                    self.applyAdBlockSetting()
                }
            }
        }.resume()
    }

    var shieldOffSites: [String] {
        UserDefaults.standard.stringArray(forKey: "OnyxShieldOffSites") ?? []
    }

    func isShieldOff(for url: URL?) -> Bool {
        guard let url = url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host else { return false }
        return ShieldSites.covers(shieldOffSites, host: host)
    }

    func toggleShield(for host: String) {
        UserDefaults.standard.set(ShieldSites.toggled(shieldOffSites, host: host), forKey: "OnyxShieldOffSites")
        applyAdBlockSetting()
        activeWebView.reload()
    }

    /// What the Shield dialog says about the lists.
    var filterListStatus: String {
        let dates = Self.filterListSources.compactMap { filterRuleLists[$0.name] != nil ? filterListDate($0.name) : nil }
        guard dates.count == Self.filterListSources.count, let oldest = dates.min() else {
            return "Filter lists are not all downloaded yet, so a short built-in list is filling in."
        }
        let day = DateFormatter.localizedString(from: oldest, dateStyle: .medium, timeStyle: .none)
        return "Blocking ads, trackers and cookie banners with EasyList, EasyPrivacy and the EasyList Cookie List (easylist.to), updated \(day)."
    }
}
