import Cocoa
import WebKit
import UniformTypeIdentifiers

// MARK: - Browser Tab Model
class BrowserTab: NSObject {
    let id = UUID()
    var webView: WKWebView
    var title: String = "Onyx"
    var url: URL
    var favicon: NSImage?
    var estimatedProgress: Double = 0.0
    var isLoading: Bool = false
    var isObserved: Bool = false
    /// Set when this tab's WebContent process died while the tab was in the background.
    var needsReload: Bool = false
    /// Recent WebContent crashes, used to stop auto-reloading a page that keeps crashing.
    var recentCrashes: [Date] = []
    /// Address-bar input Onyx guessed was a site (`node.js` -> https://node.js). If that host does
    /// not exist, the input is searched instead.
    var typedGuess: (input: String, url: URL)?
    /// Pinned tabs sit first in the strip as a favicon only.
    var isPinned = false
    /// The tab's group, if any. Group names and colors live in the controller (`tabGroups`).
    var groupID: UUID?
    var isAudible = false
    var isMuted = false
    var audioWatcher: TabAudioWatcher?
    
    init(url: URL, configuration: WKWebViewConfiguration) {
        self.url = url
        self.title = url.isFileURL ? "Onyx" : (url.host ?? "New Tab")
        
        self.webView = OnyxWebView(frame: .zero, configuration: configuration)
        // Sized by autoresizing mask, not Auto Layout: element fullscreen (YouTube etc.) moves the
        // web view into WebKit's own window and sizes it by frame. Without a mask it collapses to
        // zero there and the fullscreen window stays black.
        self.webView.translatesAutoresizingMaskIntoConstraints = true
        self.webView.autoresizingMask = [.width, .height]
        self.webView.allowsBackForwardNavigationGestures = true
        if #available(macOS 13.3, *) {
            self.webView.isInspectable = true
        }
        self.webView.wantsLayer = true
        self.webView.layer?.backgroundColor = NSColor(red: 7/255.0, green: 7/255.0, blue: 9/255.0, alpha: 1.0).cgColor
        if #available(macOS 12.0, *) {
            self.webView.underPageBackgroundColor = NSColor(red: 7/255.0, green: 7/255.0, blue: 9/255.0, alpha: 1.0)
        }
        // The web view stays opaque: a page that sets no background expects the browser's white
        // canvas. Making it transparent put those pages on the near-black backdrop above, with
        // their dark text unreadable. The backdrop only shows before the first paint and when
        // overscrolling, and Onyx's own pages paint their own dark background.
        
        super.init()
    }

    deinit { audioWatcher?.stop() }
}

// MARK: - Page audio (private WebKit, guarded like PrivateWebKit)
/// `_isPlayingAudio` and `_setPageMuted:` are private but stable. Each is used only if the web view
/// still implements it; otherwise the speaker is never shown.
enum TabAudio {
    private static let playingSel = Selector(("_isPlayingAudio"))
    private static let muteSel = Selector(("_setPageMuted:"))
    /// `_WKMediaMutedState`: audio = 1 << 0.
    private static let audioMuted: UInt = 1

    static func isSupported(_ webView: WKWebView) -> Bool {
        !PrivateWebKit.isDisabled && webView.responds(to: playingSel) && webView.responds(to: muteSel)
    }

    static func isPlaying(_ webView: WKWebView) -> Bool {
        guard isSupported(webView) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(webView.method(for: playingSel), to: Getter.self)(webView, playingSel)
    }

    static func setMuted(_ webView: WKWebView, _ muted: Bool) {
        guard isSupported(webView) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(webView.method(for: muteSel), to: Setter.self)(webView, muteSel, muted ? audioMuted : 0)
    }
}

/// Reports changes of a web view's `_isPlayingAudio` (KVO).
final class TabAudioWatcher: NSObject {
    private weak var webView: WKWebView?
    private var onChange: (() -> Void)?
    private var running = false

    init?(webView: WKWebView, onChange: @escaping () -> Void) {
        guard TabAudio.isSupported(webView) else { return nil }
        self.webView = webView
        self.onChange = onChange
        super.init()
        webView.addObserver(self, forKeyPath: "_isPlayingAudio", options: [.new], context: nil)
        running = true
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard keyPath == "_isPlayingAudio" else { return }
        DispatchQueue.main.async { [weak self] in self?.onChange?() }
    }

    func stop() {
        guard running else { return }
        running = false
        webView?.removeObserver(self, forKeyPath: "_isPlayingAudio")
        onChange = nil
    }

    deinit { stop() }
}
