import Foundation
import NaturalLanguage

/// Gmail's "Help me write" (A2): what the compose prompt bar keeps between
/// versions, when Polish is offered, and the language and register hint the
/// prompts carry (owner's decision 5, 5 December 2026).
enum HelpMeWrite {
    /// Gmail offers Polish in drafts of 12 words or more.
    static let polishWordThreshold = 12

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    static func offersPolish(_ text: String) -> Bool {
        wordCount(text) >= polishWordThreshold
    }

    /// The versions of the authored text, as Gmail's Undo and Redo arrows
    /// step through them. The first is the user's own text from before the
    /// first AI version, so Undo always gets it back.
    struct History: Equatable {
        private(set) var versions: [String] = []
        private(set) var index = 0

        var hasVersion: Bool { versions.count > 1 }
        var canUndo: Bool { index > 0 }
        var canRedo: Bool { index < versions.count - 1 }

        /// `current` is the text in the editor now: kept as a version of its
        /// own when the user changed the one shown, so an edit is never lost.
        private mutating func keep(_ current: String) {
            if versions.isEmpty {
                versions = [current]
                index = 0
            } else if versions[index] != current {
                versions.removeSubrange((index + 1)...)
                versions.append(current)
                index += 1
            }
        }

        /// A new AI version replaces `current`; later versions are dropped.
        mutating func add(_ generated: String, replacing current: String) {
            keep(current)
            versions.removeSubrange((index + 1)...)
            versions.append(generated)
            index += 1
        }

        mutating func undo(current: String) -> String? {
            guard !versions.isEmpty else { return nil }
            keep(current)
            guard index > 0 else { return nil }
            index -= 1
            return versions[index]
        }

        mutating func redo(current: String) -> String? {
            guard canRedo, versions[index] == current else { return nil }
            index += 1
            return versions[index]
        }
    }

    /// Refine (a preset, or the instruction once a version exists) needs
    /// text: on an emptied body the bar creates again.
    static func refines(preset: Bool, hasVersion: Bool, headIsEmpty: Bool) -> Bool {
        !headIsEmpty && (preset || hasVersion)
    }

    /// Lowercased bare addresses of recipient chips.
    static func addresses(_ recipients: [String]) -> Set<String> {
        Set(recipients.map { MessageParser.emailAddress($0).lowercased() }.filter { $0.contains("@") })
    }

    /// A sent, unencrypted message with one of `addresses` as a whole To or
    /// Cc address ("ann@x" never matches "joann@x").
    static func isStyleSample(_ message: Message, to addresses: Set<String>) -> Bool {
        guard message.isEncrypted != true,
              message.labelIds.split(separator: " ").contains("SENT") else { return false }
        return MessageParser.splitAddresses(message.toHeader + "," + message.ccHeader).contains {
            addresses.contains(MessageParser.emailAddress($0).lowercased())
        }
    }

    enum Register: String, Equatable {
        case formal, informal
    }

    /// The language and register a draft should follow, read from text the
    /// app has: no model call. Nil parts are left to the model.
    struct StyleHint: Equatable {
        var language: String?
        var register: Register?
    }

    /// Language from the conversation first, then the user's earlier
    /// messages to the recipients, then the user's own notes. Register from
    /// the conversation and the earlier messages together, else the notes.
    static func styleHint(conversation: String, pastMessages: String,
                          notes: String) -> StyleHint {
        let language = [conversation, pastMessages, notes].lazy
            .compactMap(languageName).first
        let register = register(of: conversation + "\n" + pastMessages) ?? register(of: notes)
        return StyleHint(language: language, register: register)
    }

    /// English name of the dominant language ("Italian"), nil when the text
    /// is too short or mixed to tell.
    static func languageName(_ text: String) -> String? {
        let sample = String(text.prefix(4_000))
        guard sample.count >= 20 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= 0.5 else { return nil }
        return Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue)
    }

    // Greetings, closings and forms of address that mark a register in
    // Italian and English mail. "Caro/Cara" is friendly; "Gentile" formal.
    private static let formalMarkers = markerRegex([
        "gentile", "gentili", "gentilissimo", "gentilissima", "egregio", "egregia",
        "spettabile", "cordiali saluti", "distinti saluti", "cordialmente",
        "la ringrazio", "la saluto", "resto a sua disposizione", "in attesa di un suo",
        "dear", "kind regards", "best regards", "yours sincerely", "sincerely",
        "yours faithfully", "i would be grateful", "please find attached",
    ])
    private static let informalMarkers = markerRegex([
        "ciao", "caro", "cara", "cari", "care", "un abbraccio", "a presto", "baci",
        "un saluto", "grazie mille", "ti ringrazio", "fammi sapere",
        "hi", "hey", "cheers", "thanks!", "talk soon", "see you", "let me know", "xx",
    ])

    /// One alternation; letters around a marker make it another word ("chiaro").
    private static func markerRegex(_ markers: [String]) -> NSRegularExpression {
        let alternatives = markers.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        return try! NSRegularExpression(pattern: "(?<![\\p{L}])(?:\(alternatives))(?![\\p{L}])")
    }

    /// Most characters the register check reads.
    static let registerSampleLimit = 4_000

    static func register(of text: String) -> Register? {
        let lower = String(text.prefix(registerSampleLimit)).lowercased()
        let range = NSRange(lower.startIndex..., in: lower)
        let formal = formalMarkers.numberOfMatches(in: lower, range: range)
        let informal = informalMarkers.numberOfMatches(in: lower, range: range)
        if formal == informal { return nil }
        return formal > informal ? .formal : .informal
    }
}
