import Foundation
import SwiftUI

/// Gmail's importance markers and personal level indicators in the list and
/// the reading pane. Sources: support.google.com/mail/answer/186543 and
/// /answer/14582217.
enum ImportanceMarkers {
    static let markersKey = "showImportanceMarkers"
    static let indicatorsKey = "showPersonalLevelIndicators"
    /// Gmail's defaults: markers on, indicators off.
    static let markersDefault = true
    static let indicatorsDefault = false

    // Gmail web's tooltips (observed in Gmail web; the help pages give none).
    static func help(important: Bool) -> String {
        important ? "Click to teach Gmail this conversation is not important"
                  : "Click to teach Gmail this conversation is important"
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


/// Material's `label_important` (the shape Gmail web uses): a label whose
/// right edge points. Filled when important; outline otherwise.
struct ImportanceMarkerShape: View {
    let filled: Bool
    let color: Color

    private struct Outline: Shape {
        func path(in r: CGRect) -> Path {
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height)
            }
            var path = Path()
            path.move(to: p(0.14, 0.22))
            path.addLine(to: p(0.70, 0.22))
            path.addLine(to: p(0.92, 0.50))
            path.addLine(to: p(0.70, 0.78))
            path.addLine(to: p(0.14, 0.78))
            path.addLine(to: p(0.32, 0.50))  // the V notch of Gmail's label_important
            path.closeSubpath()
            return path
        }
    }

    var body: some View {
        Group {
            if filled {
                Outline().fill(color)
                    .overlay(Outline().stroke(color, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round)))
            } else {
                Outline().stroke(color, style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}
