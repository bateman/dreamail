#if DEBUG
import AppKit

// shortcut: temporary diagnostic for the accessibility recursion after an
// archive; removed before the fix is merged.
/// Walks the app's own accessibility tree and logs each element before
/// asking for its label, so a label that recurses names its element: the
/// last "AXPROBE" line before the crash.
enum AXTreeProbe {
    static var enabled: Bool { ProcessInfo.processInfo.environment["DREAMAIL_AX_PROBE"] == "1" }

    @MainActor
    static func dump(_ tag: String) {
        guard enabled else { return }
        var count = 0
        NSLog("AXPROBE begin %@", tag)
        for window in NSApp.windows where window.isVisible {
            walk(window, depth: 0, path: "window", count: &count)
        }
        NSLog("AXPROBE end %@ (%ld elements)", tag, count)
    }

    private static func call(_ object: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    @MainActor
    private static func walk(_ element: Any, depth: Int, path: String, count: inout Int) {
        guard depth < 80, count < 8000, let object = element as? NSObject else { return }
        count += 1
        let id = call(object, "accessibilityIdentifier") as? String ?? ""
        let role = call(object, "accessibilityRole") as? String ?? "?"
        let here = id.isEmpty ? "\(path)/\(role)" : "\(path)/\(role)#\(id)"
        NSLog("AXPROBE %ld %@ %@ ask-label", depth, String(describing: type(of: object)), here)
        let label = call(object, "accessibilityLabel") as? String ?? ""
        NSLog("AXPROBE %ld ok label=%@", depth, String(label.prefix(60)))
        let children = call(object, "accessibilityChildren") as? [Any] ?? []
        for child in children {
            walk(child, depth: depth + 1, path: here, count: &count)
        }
    }
}
#endif
