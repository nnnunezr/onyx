import Cocoa
import WebKit
import UniformTypeIdentifiers

// MARK: - Bookmark Model
/// One stored entry: a bookmark, or a folder. The stored list stays flat and ordered; a folder's
/// members point at it with `parentId`. Items written by older builds have neither `kind` nor
/// `parentId`, so they load as top-level bookmarks in their stored order.
struct BookmarkItem: Codable, Equatable {
    enum Kind: String, Codable { case bookmark, folder }

    var id: String
    var title: String
    var shortcut: String
    var urlString: String
    var domain: String
    var iconName: String
    var kind: Kind
    var parentId: String?

    var isFolder: Bool { kind == .folder }

    init(id: String = UUID().uuidString, title: String, shortcut: String = "", urlString: String, domain: String = "", iconName: String = "globe", kind: Kind = .bookmark, parentId: String? = nil) {
        self.id = id
        self.title = title
        self.shortcut = shortcut
        self.urlString = urlString
        if domain.isEmpty, let host = URL(string: urlString)?.host {
            self.domain = host
        } else {
            self.domain = domain
        }
        self.iconName = iconName
        self.kind = kind
        self.parentId = parentId
    }

    static func folder(id: String = UUID().uuidString, title: String, parentId: String? = nil) -> BookmarkItem {
        BookmarkItem(id: id, title: title, urlString: "", iconName: "folder", kind: .folder, parentId: parentId)
    }
}

extension BookmarkItem {
    private enum CodingKeys: String, CodingKey { case id, title, shortcut, urlString, domain, iconName, kind, parentId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // An unknown kind from a newer build is read as a plain bookmark.
        let kind = (try c.decodeIfPresent(String.self, forKey: .kind)).flatMap(Kind.init(rawValue:)) ?? .bookmark
        // Bookmarks still need a URL (as before); a folder has none.
        let url = kind == .folder ? (try c.decodeIfPresent(String.self, forKey: .urlString) ?? "") : try c.decode(String.self, forKey: .urlString)
        self.init(
            id: try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString,
            title: try c.decodeIfPresent(String.self, forKey: .title) ?? url,
            shortcut: try c.decodeIfPresent(String.self, forKey: .shortcut) ?? "",
            urlString: url,
            domain: try c.decodeIfPresent(String.self, forKey: .domain) ?? "",
            iconName: try c.decodeIfPresent(String.self, forKey: .iconName) ?? (kind == .folder ? "folder" : "globe"),
            kind: kind,
            parentId: try c.decodeIfPresent(String.self, forKey: .parentId)
        )
    }

    /// Plain bookmarks encode exactly as before (no new keys). Folders add `kind` and an empty
    /// `urlString`, so an older build that reads the list still decodes it (it shows a folder as an
    /// inert bookmark and its members at the top level; nothing crashes or is dropped).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(shortcut, forKey: .shortcut)
        try c.encode(urlString, forKey: .urlString)
        try c.encode(domain, forKey: .domain)
        try c.encode(iconName, forKey: .iconName)
        if kind == .folder { try c.encode(kind, forKey: .kind) }
        if let parentId = parentId { try c.encode(parentId, forKey: .parentId) }
    }
}
