import Foundation

/// The page behind the compose window's signature and the Settings preview
/// (`SignaturePreview`), a pure string so a test can read it.
enum SignaturePreviewDocument {
    static func html(_ html: String) -> String {
        let csp = HTMLBodyCSP.metaTag(allowRemoteImages: false)
            .replacingOccurrences(of: "img-src data: cid:", with: "img-src 'none'")
        // After the reading pane's sheet (same specificity, later wins): the
        // signature's own size and, in light, Gmail's text and link colours.
        let style = HTMLBodyDarkMode.injectedCSS(fontScale: 1)
            + "html{margin:0;padding:0;background:transparent}"
            + "body{margin:0;padding:6px 8px;background:transparent;color:#222;"
            + "font:13px Arial,Helvetica,sans-serif}a{color:#1155cc}"
        return "<!doctype html><html><head><meta charset=\"utf-8\">\(csp)"
            + "<style>\(style)</style></head><body>\(html)</body></html>"
    }
}
