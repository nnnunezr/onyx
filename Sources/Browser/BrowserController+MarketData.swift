import Cocoa
import WebKit
import Security

extension BrowserController {
    // MARK: - Market data (Finnhub quotes with the user's own key)
    /// The key stays native: it is added to the request here and never sent back to a page.
    /// ONYX_MARKET_SERVICE lets throwaway test builds use their own Keychain item.
    private static let marketService = ProcessInfo.processInfo.environment["ONYX_MARKET_SERVICE"] ?? "com.company.onyx.marketdata"
    private static let marketAccount = "finnhub"
    /// Finnhub's free tier allows 60 calls a minute; stay under it so a runaway page cannot burn it.
    private static var marketLimiter = RateLimiter(limit: 55, window: 60)

    private static var marketQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: marketService,
         kSecAttrAccount as String: marketAccount]
    }

    func marketAPIKey() -> String? {
        var query = BrowserController.marketQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    /// nil or empty deletes. Returns false when the key is malformed or the Keychain refused it.
    @discardableResult
    func setMarketAPIKey(_ key: String?) -> Bool {
        let base = BrowserController.marketQuery
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            let status = SecItemDelete(base as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        guard key.range(of: "^[A-Za-z0-9]{16,64}$", options: .regularExpression) != nil else { return false }
        let data = Data(key.utf8)
        var status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Onyx Market Data Key"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(add as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    /// Reply handler body for "onyxMarket". The sender was already checked as an Onyx page.
    func handleMarketMessage(_ body: [String: Any]?, reply: @escaping (Any?, String?) -> Void) {
        switch body?["endpoint"] as? String {
        case "status":
            reply("{\"configured\":\(marketAPIKey() != nil)}", nil)
        case "quote":
            guard let symbol = body?["symbol"] as? String else { return reply(nil, "bad symbol") }
            fetchQuote(symbol: symbol, reply: reply)
        default:
            reply(nil, "unknown endpoint")
        }
    }

    func fetchQuote(symbol: String, reply: @escaping (Any?, String?) -> Void) {
        guard symbol.range(of: "^[A-Z.]{1,6}$", options: .regularExpression) != nil else { return reply(nil, "bad symbol") }
        guard let key = marketAPIKey() else { return reply(nil, "no key") }
        guard BrowserController.marketLimiter.allow() else { return reply(nil, "rate limited") }
        var parts = URLComponents(string: "https://finnhub.io/api/v1/quote")!
        parts.queryItems = [URLQueryItem(name: "symbol", value: symbol), URLQueryItem(name: "token", value: key)]
        guard let url = parts.url else { return reply(nil, "bad symbol") }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        URLSession.shared.dataTask(with: request) { data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            // Error text is fixed or from Finnhub's body, with the key scrubbed, so it never leaks back.
            let text = data.flatMap { String(data: $0.prefix(65536), encoding: .utf8) }?.replacingOccurrences(of: key, with: "")
            DispatchQueue.main.async {
                if error != nil || code == 0 { reply(nil, "fetch failed") }
                else if code == 429 { reply(nil, "rate limited") }
                else if code >= 400 { reply(nil, "http \(code): \(String(text?.prefix(120) ?? ""))") }
                else { reply(text, nil) }
            }
        }.resume()
    }

    /// Settings "Test": one SPY quote, result written into the status line (never the key).
    func testMarketKey(in webView: WKWebView?) {
        fetchQuote(symbol: "SPY") { [weak webView] value, error in
            let text = error == nil ? "Working" : "Not working (\(error ?? "error"))"
            webView?.evaluateJavaScript("if (window.setMarketStatus) window.setMarketStatus(\(JS.string(text)));", completionHandler: nil)
        }
    }
}
