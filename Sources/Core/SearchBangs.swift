import Foundation

// MARK: - Your own search bangs
/// "!key words" searches the site you chose; the address holds %s where the words go.
/// Foundation-only so it can be unit-tested outside the app (tests/run.sh).
enum SearchBangs {
    /// "!Jira " -> "jira". Nil unless 1 to 12 letters or digits.
    static func key(_ raw: String) -> String? {
        var key = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if key.hasPrefix("!") { key.removeFirst() }
        guard (1...12).contains(key.count), key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return key
    }

    /// An http(s) address containing %s. "github.com/search?q=%s" gets https:// added.
    static func template(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard text.contains("%s"),
              let url = URL(string: text.replacingOccurrences(of: "%s", with: "x")),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return nil }
        return text
    }

    /// The address for "!key words" or "words !key"; the bang alone opens the site. Nil if no
    /// bang of yours is used.
    static func resolve(_ input: String, custom: [String: String]) -> URL? {
        let words = input.split(separator: " ").map(String.init)
        guard let index = [0, words.count - 1].first(where: { words.indices.contains($0) && words[$0].hasPrefix("!") }),
              let template = custom[String(words[index].dropFirst()).lowercased()] else { return nil }
        var rest = words
        rest.remove(at: index)
        if rest.isEmpty {
            guard let url = URL(string: template.replacingOccurrences(of: "%s", with: "")),
                  let scheme = url.scheme, let host = url.host else { return nil }
            return URL(string: "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")/")
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=#?/")
        let query = rest.joined(separator: " ").addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return URL(string: template.replacingOccurrences(of: "%s", with: query))
    }
}
