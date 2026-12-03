import AppKit

/// Settings stays above the mail windows while DreaMail is active, even
/// after a click on the mail, and is not modal: the mail stays usable
/// (DEC-122, owner's decision of 03/12/2026). The raised level holds only
/// while the app is active; when the user switches to another app,
/// Settings goes back to the normal level and behind it, with the rest of
/// DreaMail. A child window would follow one main window only, and break
/// with several windows and full screen; a level does not.
enum SettingsWindowLevel {
    static func level(appActive: Bool) -> NSWindow.Level {
        appActive ? .floating : .normal
    }
}
