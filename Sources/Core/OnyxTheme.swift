import Foundation

// MARK: - Themes
/// Colors as 0xRRGGBB. All dark on purpose: the toolbar and pages use light text.
struct OnyxTheme: Equatable {
    let id: String
    let name: String
    let chrome: Int     // title band, tab row, toolbar, sidebar
    let panel: Int      // bookmarks bar, window
    let page: Int       // start page, settings, empty web area
    let field: Int      // address field
    let accent: Int     // progress bar, highlights

    static let all: [OnyxTheme] = [
        OnyxTheme(id: "black", name: "Pitch Black", chrome: 0x0E0E11, panel: 0x161619, page: 0x070709, field: 0x18181C, accent: 0xFFFFFF),
        OnyxTheme(id: "slate", name: "Slate", chrome: 0x1B1F27, panel: 0x222733, page: 0x141821, field: 0x272D39, accent: 0x93C5FD),
        OnyxTheme(id: "midnight", name: "Midnight", chrome: 0x0F1230, panel: 0x161A40, page: 0x090B20, field: 0x1C2150, accent: 0xA5B4FC),
        OnyxTheme(id: "forest", name: "Forest", chrome: 0x0F1D17, panel: 0x15271F, page: 0x08120E, field: 0x1B2F25, accent: 0x6EE7B7),
        OnyxTheme(id: "plum", name: "Plum", chrome: 0x1D1020, panel: 0x27162B, page: 0x120914, field: 0x311C36, accent: 0xF0ABFC),
        OnyxTheme(id: "ember", name: "Ember", chrome: 0x201310, panel: 0x2B1A15, page: 0x130A08, field: 0x35211B, accent: 0xFDBA74)
    ]

    static func named(_ id: String?) -> OnyxTheme { all.first { $0.id == id } ?? all[0] }

    static func css(_ color: Int) -> String { String(format: "#%06X", color) }
}
