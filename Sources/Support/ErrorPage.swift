import Foundation

// MARK: - Load error page
/// Shown in place of a page that failed to load. Before this, a bad host, being offline or a
/// certificate error left the previous page (or a blank tab) with no explanation. Foundation-only
/// so tests/run.sh can check the escaping.
enum ErrorPage {
    struct Content: Equatable {
        let title: String
        let message: String
        var eyebrow = ""
    }

    /// Title and message as before, plus an eyebrow such as "Can't reach this site · NSURLErrorDomain -1003".
    static func content(domain: String, code: Int, host: String, fallback: String) -> Content {
        var c = message(domain: domain, code: code, host: host, fallback: fallback)
        c.eyebrow = "\(kind(domain: domain, code: code)) \u{00B7} \(domain) \(code)"
        return c
    }

    private static func kind(domain: String, code: Int) -> String {
        if domain == "WebKitErrorDomain" && code == 104 { return "Blocked" }
        guard domain == NSURLErrorDomain else { return "Page failed to load" }
        switch code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "Can't reach this site"
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff: return "Offline"
        case NSURLErrorTimedOut: return "Timed out"
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost: return "Connection failed"
        case NSURLErrorBadURL, NSURLErrorUnsupportedURL: return "Bad address"
        case -1206 ... -1200: return "Not secure" // secure connection failed, certificate errors
        default: return "Page failed to load"
        }
    }

    private static func message(domain: String, code: Int, host: String, fallback: String) -> Content {
        let site = host.isEmpty ? "the site" : host
        if domain == NSURLErrorDomain {
            switch code {
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return Content(title: "Can't find \(site)", message: "Check the address for typos, or search for it instead.")
            case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
                return Content(title: "You're offline", message: "Onyx can't reach the internet. Check your Wi-Fi or network, then try again.")
            case NSURLErrorTimedOut:
                return Content(title: "\(site) took too long to respond", message: "The server may be busy or down. Try again in a moment.")
            case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
                return Content(title: "Can't connect to \(site)", message: "The server refused the connection or dropped it. Try again in a moment.")
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired:
                return Content(title: "Secure connection to \(site) failed", message: "Onyx can't verify this site's identity, so it did not open it. Someone could be impersonating it.")
            case NSURLErrorBadURL, NSURLErrorUnsupportedURL:
                return Content(title: "That address doesn't work", message: "Onyx can't open this kind of address.")
            default:
                break
            }
        }
        if domain == "WebKitErrorDomain" && code == 104 {
            return Content(title: "Blocked by Onyx", message: "This address matches one of Onyx's tracker-blocking rules.")
        }
        return Content(title: "Can't open \(site)", message: fallback)
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    /// Each character of the title is its own span so CSS can stagger the entrance. No scripts.
    static func characters(_ text: String) -> String {
        var i = 0
        return text.split(separator: " ").map { word in
            "<span class=\"w\">" + word.map { ch -> String in
                i += 1
                return "<span style=\"--i:\(i)\">\(escape(String(ch)))</span>"
            }.joined() + "</span>"
        }.joined(separator: " ")
    }

    /// Loaded with the failed site's URL as its address, so "Try again" is a plain link back to it.
    static func html(_ content: Content, failedURL: URL, searchURL: URL?) -> String {
        let retry = escape(failedURL.absoluteString)
        let host = escape(failedURL.host ?? failedURL.absoluteString)
        let search = searchURL.map { "<a class=\"btn\" href=\"\(escape($0.absoluteString))\">Search for it</a>" } ?? ""
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><meta name="color-scheme" content="dark">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(content.title))</title>
        <style>
        :root { --ease: cubic-bezier(0.22, 1, 0.36, 1); --mono: ui-monospace, "SF Mono", Menlo, monospace; }
        *, *::before, *::after { box-sizing: border-box; }
        html, body { margin: 0; padding: 0; min-height: 100%; scrollbar-width: none; }
        html::-webkit-scrollbar { display: none; }
        body { background: #070709; color: #fff; font: 14px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; -webkit-font-smoothing: antialiased; min-height: 100vh; display: flex; align-items: center; padding: 48px; }
        main { width: 100%; max-width: 560px; margin: 0 auto; }
        .eyebrow { display: flex; align-items: center; gap: 8px; font: 500 11px/1.4 var(--mono); letter-spacing: 0.12em; text-transform: uppercase; color: #71717a; overflow-wrap: anywhere; }
        .eyebrow::before { content: ""; flex: none; width: 6px; height: 6px; border-radius: 50%; background: #ff7a70; }
        h1 { margin: 16px 0 0; font: 600 40px/1.1 "SF Pro Display", -apple-system, BlinkMacSystemFont, sans-serif; letter-spacing: -0.035em; overflow-wrap: anywhere; }
        h1 .w { display: inline-block; }
        h1 .w span { display: inline-block; animation: rise 560ms var(--ease) both; animation-delay: calc(80ms + var(--i) * 22ms); }
        p { margin: 16px 0 0; max-width: 48ch; color: #a1a1aa; }
        .host { margin: 32px 0 0; padding: 16px 0; border-top: 1px solid rgba(255,255,255,0.08); border-bottom: 1px solid rgba(255,255,255,0.08); font: 500 13px/1.4 var(--mono); color: #d4d4d8; overflow-wrap: anywhere; }
        .actions { display: flex; flex-wrap: wrap; gap: 12px; margin-top: 32px; }
        .btn { display: inline-flex; align-items: center; height: 40px; padding: 0 20px; border-radius: 12px; text-decoration: none; font-weight: 500; color: #a1a1aa; border: 1px solid rgba(255,255,255,0.16); transition: color 200ms, background-color 200ms, border-color 200ms; }
        .btn:hover { color: #fff; border-color: rgba(255,255,255,0.4); }
        .btn.primary { color: #fff; border-color: rgba(255,255,255,0.6); }
        .btn.primary:hover { background: rgba(255,255,255,0.1); border-color: #fff; }
        .btn:focus-visible { outline: 2px solid rgba(255,255,255,0.6); outline-offset: 2px; }
        .in { animation: rise 560ms var(--ease) both; animation-delay: var(--d); }
        @keyframes rise { from { opacity: 0; transform: translateY(8px); } to { opacity: 1; transform: none; } }
        @media (max-width: 480px) { body { padding: 24px; } h1 { font-size: 32px; } }
        @media (prefers-reduced-motion: reduce) { *, *::before, *::after { animation: none !important; transition: none !important; } }
        </style></head>
        <body><main>
        <div class="eyebrow in" style="--d: 0ms">\(escape(content.eyebrow.isEmpty ? "Page failed to load" : content.eyebrow))</div>
        <h1 aria-label="\(escape(content.title))"><span aria-hidden="true">\(characters(content.title))</span></h1>
        <p class="in" style="--d: 240ms">\(escape(content.message))</p>
        <div class="host in" style="--d: 300ms" title="\(retry)">\(host)</div>
        <div class="actions in" style="--d: 360ms"><a class="btn primary" href="\(retry)">Try again</a>\(search)</div>
        </main></body></html>
        """
    }
}
