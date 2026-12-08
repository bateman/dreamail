import Foundation

/// Gmail's importance markers and personal level indicators in the list and
/// the reading pane. Sources: support.google.com/mail/answer/186543 and
/// /answer/14582217.
enum ImportanceMarkers {
    static let markersKey = "showImportanceMarkers"
    static let indicatorsKey = "showPersonalLevelIndicators"
    /// Gmail's defaults: markers on, indicators off.
    static let markersDefault = true
    static let indicatorsDefault = false

    // Gmail web's tooltips for the marker.
    static func help(important: Bool) -> String {
        important ? "Important because of your past actions. Click to mark as not important"
                  : "Not important. Click to mark as important"
    }
    static func accessibilityLabel(important: Bool) -> String {
        important ? "Mark as not important" : "Mark as important"
    }
    static func accessibilityValue(important: Bool) -> String {
        important ? "Important" : "Not important"
    }
}

/// Gmail's personal level indicators: » sent only to you, › sent to you and
/// others, nothing for a mailing list or when you are not a To/Cc recipient.
enum PersonalLevel: Int {
    case none = 0, group = 1, onlyYou = 2

    var glyph: String? {
        switch self {
        case .none: return nil
        case .group: return "›"
        case .onlyYou: return "»"
        }
    }

    var help: String? {
        switch self {
        case .none: return nil
        case .group: return "Sent to me and others"
        case .onlyYou: return "Sent only to me"
        }
    }

    /// `listUnsubscribe` stands in for List-Id, which the store does not
    /// keep (shortcut: a list without List-Unsubscribe reads as a group
    /// mail; add List-Id to the message table if that matters).
    /// `own`: the account address (shortcut: send-as aliases are not known
    /// to derive, so mail to an alias shows no indicator).
    static func of(to: String, cc: String, listUnsubscribe: String?, own: String) -> PersonalLevel {
        if let u = listUnsubscribe, !u.isEmpty { return .none }
        let all = (MessageParser.splitAddresses(to) + MessageParser.splitAddresses(cc))
            .map { MessageParser.emailAddress($0).lowercased() }
            .filter { !$0.isEmpty }
        guard all.contains(own.lowercased()) else { return .none }
        return Set(all).count == 1 ? .onlyYou : .group
    }
}
