import SwiftUI
import WebKit

/// A signature as it will be sent, drawn like the body of a message: on
/// the surface behind it (no white page), in the body's text colour and
/// link colour, in light and dark appearance alike. In dark the reading
/// pane's rule applies (`HTMLBodyDarkMode`): text is forced light and links
/// blue, so authored text colours do not show there; in light they do.
/// Display only: the HTML that goes out is not touched.
///
/// No page script, nothing remote (`HTMLBodyCSP` with no image source; the
/// HTML was already rebuilt by `SignatureHTML`, which drops images), no
/// navigation: a click on a link does nothing.
struct SignaturePreview: NSViewRepresentable {
    /// Rebuilt signature HTML (or the rendered Markdown of a local one).
    let html: String
    var maxHeight: CGFloat = 160
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        // App script (page scripts stay off): per-element contrast, as in the reading pane.
        config.userContentController.addUserScript(WKUserScript(
            source: HTMLBodyDarkMode.applyContrastJS, injectionTime: .atDocumentEnd,
            forMainFrameOnly: true))
        let view = PreviewWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.setAccessibilityElement(false)
        context.coordinator.load(html, into: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.load(html, into: view)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: SignaturePreview
        private var loaded: String?

        init(_ parent: SignaturePreview) { self.parent = parent }

        func load(_ html: String, into view: WKWebView) {
            guard loaded != html else { return }
            loaded = html
            view.loadHTMLString(SignaturePreviewDocument.html(html), baseURL: nil)
        }

        /// Only the page DreaMail loads (`loadHTMLString` with no base URL
        /// is about:blank); a click, a drop or anything else is cancelled.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url?.absoluteString ?? ""
            let initial = action.navigationType == .other
                && action.targetFrame?.isMainFrame == true
                && (url.isEmpty || url == "about:blank")
            decisionHandler(initial ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // The body's own height (not the viewport's), so it can shrink.
            webView.evaluateJavaScript("Math.ceil(document.body.getBoundingClientRect().height)") { [weak self] value, _ in
                guard let self, let h = value as? Double else { return }
                let next = min(CGFloat(h), self.parent.maxHeight)
                if abs(next - self.parent.height) > 0.5 { self.parent.height = next }
            }
        }
    }
}

/// A preview box that takes the height of its content (up to a limit).
struct SignaturePreviewBox: View {
    let html: String
    @State private var height: CGFloat = 40

    var body: some View {
        SignaturePreview(html: html, height: $height)
            .frame(height: height)
            .frame(maxWidth: 440, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Preview as sent")
    }
}

/// The signature in the compose window: shown once, as it is sent, with
/// no label and only a hairline edge, on the card's own surface. Read-only; its content's height between `minHeight` and
/// `maxHeight`, as the card's room allows, scrolling inside past that.
struct ComposeSignatureBlock: View {
    let html: String
    /// The signature's text, for VoiceOver: it is not in the editor.
    let text: String
    static let maxHeight: CGFloat = 240
    /// About three lines.
    static let minHeight: CGFloat = 60
    @State private var height: CGFloat = 40

    var body: some View {
        SignaturePreview(html: html, maxHeight: Self.maxHeight, height: $height)
            .frame(minHeight: min(height, Self.minHeight), maxHeight: height)
            .frame(maxWidth: 480, alignment: .leading)
            .overlay(Rectangle().strokeBorder(.separator, lineWidth: 0.5))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Signature")
            .accessibilityValue(text)
            .accessibilityIdentifier("compose.richSignature")
    }
}

/// No context menu: "Open Link" or "Download Linked File" would reach past
/// the preview's no-navigation rule.
///
/// Not a drop target either: a file or link dropped on it is refused (the
/// web view would otherwise try to open it) instead of being taken here.
private final class PreviewWebView: WKWebView {
    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        unregisterDraggedTypes()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        unregisterDraggedTypes()
    }

    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.removeAllItems()
    }
}
