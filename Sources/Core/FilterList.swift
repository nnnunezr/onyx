import Foundation

// MARK: - Filter list conversion
/// Converts Adblock Plus syntax (EasyList and friends) into WebKit content-blocker rules. Only what
/// WebKit can express is kept; anything else is skipped rather than approximated.
/// Foundation-only so it can be unit-tested outside the app (tests/run.sh).
enum FilterList {
    typealias Rule = [String: Any]

    /// WebKit's limit per compiled list.
    static let maxRules = 150_000
    /// Selectors per hiding rule. WebKit drops a rule with one bad selector, so groups stay small.
    static let selectorsPerRule = 30

    private static let resourceTypes = [
        "script": "script", "image": "image", "stylesheet": "style-sheet", "xmlhttprequest": "raw",
        "media": "media", "font": "font", "websocket": "websocket", "ping": "ping", "popup": "popup",
        "other": "other", "subdocument": "document"
    ]
    private static let defaultTypes = ["image", "style-sheet", "script", "font", "raw", "svg-document",
                                       "media", "ping", "websocket", "other"]
    /// Extended syntax WebKit has no equivalent for.
    private static let unsupportedSelectors = [":-abp-", ":has-text(", ":contains(", ":matches-", ":xpath(",
                                               ":upward(", ":remove(", ":style("]

    private struct Hide {
        let include: [String]
        let exclude: [String]
        let selector: String
    }

    static func rules(from text: String) -> [Rule] {
        var blocks: [Rule] = []
        var allows: [Rule] = []
        var hides: [Hide] = []
        var hideExceptions: [String: Set<String>] = [:]   // selector -> domains, "" meaning everywhere

        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { continue }

            if let marker = line.range(of: "#@#") ?? line.range(of: "##") {
                let selector = String(line[marker.upperBound...])
                guard isPlainSelector(selector),
                      let scope = domains(line[..<marker.lowerBound], separator: ",") else { continue }
                if line[marker] == "#@#" {
                    hideExceptions[selector, default: []].formUnion(scope.include.isEmpty ? [""] : scope.include)
                } else {
                    hides.append(Hide(include: scope.include, exclude: scope.exclude, selector: selector))
                }
                continue
            }
            if line.contains("#?#") || line.contains("#$#") { continue }

            if line.hasPrefix("@@") {
                allows += network(String(line.dropFirst(2)), allow: true)
            } else {
                blocks += network(line, allow: false)
            }
        }

        // Exceptions go last: "ignore-previous-rules" only undoes what comes before it.
        let room = max(0, maxRules - blocks.count - allows.count)
        return blocks + hideRules(hides, exceptions: hideExceptions).prefix(room) + allows
    }

    private static func isPlainSelector(_ selector: String) -> Bool {
        // Braces would let a selector smuggle in its own CSS.
        !selector.isEmpty && !selector.contains("{") && !selector.contains("}")
            && !selector.hasPrefix("+js(") && !selector.hasPrefix("^")
            && !unsupportedSelectors.contains { selector.contains($0) }
            // WebKit rejects :has() inside :has(). shortcut: also drops the rare side-by-side pair.
            && selector.components(separatedBy: ":has(").count < 3
    }

    /// "a.com,~b.com" split into WebKit's "*host" form. Nil when the rule names sites to apply to
    /// but none of them can be expressed, so it must not become a rule for every site.
    private static func domains(_ list: Substring, separator: Character) -> (include: [String], exclude: [String])? {
        var include: [String] = [], exclude: [String] = [], wantsInclude = false
        for entry in list.split(separator: separator) {
            let negated = entry.hasPrefix("~")
            let host = (negated ? entry.dropFirst() : entry).lowercased()
            if !negated { wantsInclude = true }
            guard !host.isEmpty, host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { continue }
            if negated { exclude.append("*" + host) } else { include.append("*" + host) }
        }
        return wantsInclude && include.isEmpty ? nil : (include, exclude)
    }

    private static func network(_ line: String, allow: Bool) -> [Rule] {
        var pattern = Substring(line)
        var options: [String] = []
        if let dollar = line.lastIndex(of: "$") {
            let tail = line[line.index(after: dollar)...]
            if tail.range(of: #"^~?[A-Za-z0-9_-]+(=[^,]*)?(,~?[A-Za-z0-9_-]+(=[^,]*)?)*$"#, options: .regularExpression) != nil {
                pattern = line[..<dollar]
                options = tail.split(separator: ",").map(String.init)
            }
        }
        // "/.../" is a full regular expression in this syntax; WebKit's subset cannot take them safely.
        if pattern.count > 1 && pattern.hasPrefix("/") && pattern.hasSuffix("/") { return [] }

        var types: [String] = [], negated: [String] = []
        var trigger: Rule = [:]
        for option in options {
            let name = option.lowercased()
            if let type = resourceTypes[name] {
                types.append(type)
            } else if name.hasPrefix("~"), let type = resourceTypes[String(name.dropFirst())] {
                negated.append(type)
            } else if name == "third-party" || name == "~first-party" {
                trigger["load-type"] = ["third-party"]
            } else if name == "~third-party" || name == "first-party" {
                trigger["load-type"] = ["first-party"]
            } else if name == "match-case" {
                trigger["url-filter-is-case-sensitive"] = true
            } else if name.hasPrefix("domain=") {
                guard let scope = domains(Substring(name.dropFirst(7)), separator: "|") else { return [] }
                if !scope.include.isEmpty { trigger["if-domain"] = scope.include }
                else if !scope.exclude.isEmpty { trigger["unless-domain"] = scope.exclude }
            } else if name != "important" {
                return []   // an option with no WebKit equivalent changes what the rule means
            }
        }
        guard let filter = urlFilter(String(pattern)) else { return [] }
        trigger["url-filter"] = filter

        let action = ["type": allow ? "ignore-previous-rules" : "block"]
        let thirdParty = (trigger["load-type"] as? [String]) == ["third-party"]
        if types.isEmpty && !negated.isEmpty { types = defaultTypes.filter { !negated.contains($0) } }
        if types.isEmpty {
            // Never block the page being visited: the main document is always first-party, so
            // "document" is only safe to include (for ad frames) on third-party rules.
            if !allow { trigger["resource-type"] = thirdParty ? defaultTypes + ["document"] : defaultTypes }
            return [["trigger": trigger, "action": action]]
        }

        var result: [Rule] = []
        if types.contains("document") && !thirdParty {
            var frame = trigger
            frame["resource-type"] = ["document"]
            frame["load-context"] = ["child-frame"]
            result.append(["trigger": frame, "action": action])
            types.removeAll { $0 == "document" }
        }
        if !types.isEmpty {
            trigger["resource-type"] = types
            result.append(["trigger": trigger, "action": action])
        }
        return result
    }

    /// The pattern as a WebKit url-filter, or nil when it is too broad or not expressible.
    static func urlFilter(_ pattern: String) -> String? {
        var body = Substring(pattern)
        var prefix = "", suffix = ""
        let hostAnchored = body.hasPrefix("||")
        if hostAnchored {
            prefix = "^[^:]+://+([^:/]+\\.)?"
            body = body.dropFirst(2)
        } else if body.hasPrefix("|") {
            prefix = "^"
            body = body.dropFirst()
        }
        if body.hasSuffix("|") {
            suffix = "$"
            body = body.dropLast()
        }
        if prefix.isEmpty { while body.hasPrefix("*") { body = body.dropFirst() } }
        if suffix.isEmpty { while body.hasSuffix("*") { body = body.dropLast() } }
        guard body.count >= 3, body.allSatisfy({ $0.isASCII }) else { return nil }

        var out = ""
        for index in body.indices {
            let c = body[index]
            switch c {
            case "*":
                out += ".*"
            case "^":
                let endsHost = hostAnchored && index == body.index(before: body.endIndex) && !body.contains("/")
                out += endsHost ? "[:/]" : "[^a-zA-Z0-9_.%-]"
            default:
                if c.isLetter || c.isNumber || "/-_%:=&,~@!#;".contains(c) { out.append(c) }
                else { out += "\\" + String(c) }
            }
        }
        return prefix + out + suffix
    }

    private static func hideRules(_ hides: [Hide], exceptions: [String: Set<String>]) -> [Rule] {
        // Selectors that share a scope are combined, keeping the rule count low.
        var groups: [[[String]]: [String]] = [:]
        for hide in hides {
            var include = hide.include, exclude = hide.exclude
            if let excepted = exceptions[hide.selector] {
                if excepted.contains("") { continue }
                if include.isEmpty {
                    exclude += excepted.sorted()
                } else {
                    include.removeAll { excepted.contains($0) }
                    if include.isEmpty { continue }
                }
            }
            // A trigger takes if-domain or unless-domain, never both.
            groups[[include, include.isEmpty ? exclude : []], default: []].append(hide.selector)
        }

        return groups.sorted { "\($0.key)" < "\($1.key)" }.flatMap { scope, selectors -> [Rule] in
            var trigger: Rule = ["url-filter": ".*"]
            if !scope[0].isEmpty { trigger["if-domain"] = scope[0] }
            else if !scope[1].isEmpty { trigger["unless-domain"] = scope[1] }
            return stride(from: 0, to: selectors.count, by: selectorsPerRule).map { start in
                let group = selectors[start..<min(start + selectorsPerRule, selectors.count)]
                return ["trigger": trigger, "action": ["type": "css-display-none", "selector": group.joined(separator: ", ")]]
            }
        }
    }
}

// MARK: - Sites with blocking turned off
enum ShieldSites {
    static func key(_ host: String) -> String {
        let lower = host.lowercased()
        return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
    }

    /// A listed site also covers its subdomains.
    static func covers(_ sites: [String], host: String) -> Bool {
        let host = key(host)
        return sites.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func toggled(_ sites: [String], host: String) -> [String] {
        guard covers(sites, host: host) else { return sites + [key(host)] }
        let host = key(host)
        return sites.filter { host != $0 && !host.hasSuffix("." + $0) }
    }
}
