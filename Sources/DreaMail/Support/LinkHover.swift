import Foundation
import SwiftUI
import WebKit

/// What a link in a message shows on hover: the real destination, as the
/// status bar of a browser does under Gmail web. The host is what the
/// reader must trust, so it is separate (bold) from the rest (dimmed).
struct LinkHoverLabel: Equatable {
    /// Dimmed text before the host: the scheme when it is not `https`.
    var prefix = ""
    /// Bold: the real host (no user info), or the address of a `mailto:`.
    var host = ""
    /// Dimmed: port, path, query. Truncated in the middle when long.
    var rest = ""

    static let maxRest = 72
    /// Input bound; the page script cuts at the same length.
    static let maxInput = 2048

    /// Nil for no link (empty). A scheme that is not web or mail
    /// (`javascript:`, `data:`, ...) is shown as written, all in `rest`.
    static func parse(_ raw: String) -> LinkHoverLabel? {
        // Control and format scalars (bidi overrides) could reorder the text.
        let text = String(String.UnicodeScalarView(raw.prefix(maxInput).unicodeScalars.filter {
            $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
        }))
        guard !text.isEmpty else { return nil }
        guard let comps = URLComponents(string: text), let scheme = comps.scheme?.lowercased() else {
            return LinkHoverLabel(rest: middleTruncated(text))
        }
        switch scheme {
        case "mailto":
            let address = comps.percentEncodedPath.removingPercentEncoding ?? comps.path
            return LinkHoverLabel(host: headTruncated(address))
        case "http", "https", "ftp":
            guard let host = comps.host, let shown = displayHost(host) else {
                return LinkHoverLabel(rest: middleTruncated(text))
            }
            var rest = comps.port.map { ":\($0)" } ?? ""
            rest += comps.percentEncodedPath
            if let q = comps.percentEncodedQuery { rest += "?" + q }
            if let f = comps.percentEncodedFragment { rest += "#" + f }
            return LinkHoverLabel(
                prefix: scheme == "https" ? "" : scheme + "://",
                host: headTruncated(shown), rest: middleTruncated(rest))
        default:
            return LinkHoverLabel(rest: middleTruncated(text))
        }
    }

    /// Punycode when a label mixes scripts (`аpple.com` with a Cyrillic а);
    /// a plain IDN (`münchen.de`) stays readable. shortcut: a label wholly
    /// in one non-Latin script that imitates Latin letters is not flagged.
    static func displayHost(_ host: String) -> String? {
        let lower = host.lowercased()
        let mixed = lower.split(separator: ".").contains { scripts(of: $0).count > 1 }
        return mixed ? ChatLinkRule.asciiHost(lower) : (lower.isEmpty ? nil : lower)
    }

    private static func scripts(of label: Substring) -> Set<Int> {
        var found = Set<Int>()
        for s in label.unicodeScalars where s.properties.isAlphabetic {
            switch s.value {
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF: found.insert(0)
            case 0x370...0x3FF: found.insert(1)
            case 0x400...0x52F: found.insert(2)
            default: found.insert(3 + Int(s.value >> 8))
            }
        }
        return found
    }

    static let maxHost = 60

    /// Keeps the END of a host: the registrable domain is what matters.
    static func headTruncated(_ s: String, limit: Int = maxHost) -> String {
        s.count > limit ? "…" + s.suffix(limit) : s
    }

    static func middleTruncated(_ s: String, limit: Int = maxRest) -> String {
        guard s.count > limit else { return s }
        let head = (limit - 1) / 2 + 1, tail = limit - 1 - head
        return String(s.prefix(head)) + "…" + String(s.suffix(tail))
    }
}

/// The link under the pointer in the open message, or nil. One value for the
/// app: there is one pointer.
@MainActor @Observable
final class LinkHoverState {
    static let shared = LinkHoverState()
    var label: LinkHoverLabel?
}

/// Receives the hovered URL from `script` (WKWebView on macOS has no public
/// mouse-over callback). Content JavaScript is off for the message; this is
/// an app-injected user script.
final class LinkHoverHandler: NSObject, WKScriptMessageHandler {
    static let handlerName = "mmLinkHover"

    static let script = """
    (function(){
      var h=null;
      try{ h=window.webkit.messageHandlers.\(handlerName); }catch(e){}
      if(!h) return;
      function post(v){ try{ h.postMessage(v); }catch(e){} }
      document.addEventListener('mouseover',function(e){
        var t=e.target, a=t&&t.closest?t.closest('a[href]'):null;
        var u=a&&typeof a.href==='string'?a.href:'';
        post(u.slice(0,\(LinkHoverLabel.maxInput)));
      },true);
      document.addEventListener('mouseout',function(e){ if(!e.relatedTarget) post(''); },true);
    })();
    """

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let url = message.body as? String else { return }
        let label = LinkHoverLabel.parse(url)
        Task { @MainActor in LinkHoverState.shared.label = label }
    }
}

/// Bottom-left pill of the reading pane, as the browser status bar.
struct LinkHoverPill: View {
    private let state = LinkHoverState.shared

    var body: some View {
        if let label = state.label {
            // The host keeps its end (the real domain); the rest gives way first.
            HStack(spacing: 0) {
                Text(label.prefix).foregroundStyle(.secondary).lineLimit(1)
                Text(label.host).bold().lineLimit(1).truncationMode(.head)
                    .layoutPriority(1)
                Text(label.rest).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle)
            }
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .padding(8)
                .allowsHitTesting(false)
                .accessibilityIdentifier("linkHoverPill")
                .accessibilityLabel(label.prefix + label.host + label.rest)
        }
    }
}
