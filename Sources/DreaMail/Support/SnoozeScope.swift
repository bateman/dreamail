import Foundation

/// Snooze is DreaMail's own, on this Mac only: the Gmail API exposes no
/// snooze, so a snooze set here is an archive on Gmail that this Mac undoes
/// at the time, and a snooze set on gmail.com or the phone never shows here.
/// The words every snooze surface uses to say so (picker, menu, Snoozed).
enum SnoozeScope {
    /// One line, for the snooze menus.
    static let short = "Snoozes stay on this Mac only"

    /// The picker's and the Snoozed view's note.
    static let note = "Snoozes are on this Mac only. A conversation comes back while "
        + "DreaMail is open here; until then Gmail on the web, the phone and other "
        + "Macs show it as archived. Snoozes made in Gmail don't appear here."
}
