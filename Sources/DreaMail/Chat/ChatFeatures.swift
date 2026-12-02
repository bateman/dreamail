import Foundation

/// Build-time switch for the Google Chat integration (DEC-116), built like
/// `CalendarFeatures`: the value comes from the build setting
/// `DREAMAIL_CHAT`, which Info.plist expands under `infoKey`; the tracked
/// `Config/Signing.xcconfig` leaves it empty, and only an untracked
/// `Config/Local.xcconfig` (or the `xcodebuild` command line) can set it to
/// `YES`. `make install` and `make release` always take the tracked value.
///
/// With the switch off:
/// - no Chat surface exists (Settings shows nothing);
/// - `ChatTransport.live`, the one network path to the Chat API, refuses
///   before anything is sent;
/// - `ChatAuthorization.request` refuses before a listener or a browser
///   opens, so no Chat scope is ever asked for;
/// - `ChatTokenSource` refuses before the Keychain is read.
///
/// The Gmail sign-in (`OAuthConfig.scopes`) never includes a Chat scope.
enum ChatFeatures {
    /// Info.plist key the build setting expands into.
    static let infoKey = "DreaMailChat"

    /// The state this process was built with. Read once.
    static let isEnabled: Bool = configured(in: Bundle.main.infoDictionary)

    /// True only for an explicit yes, like `AIFeatures.isOn`.
    static func configured(in infoDictionary: [String: Any]?) -> Bool {
        AIFeatures.isOn(infoDictionary?[infoKey] as? String)
    }

    /// What a refused Chat action says, when it says anything.
    static let disabledMessage = "Google Chat is turned off in this build."

    /// Chat is offered only on personal Google accounts (owner's decision,
    /// DEC-116): their address is `@gmail.com` or `@googlemail.com`. A
    /// Workspace account has its own domain and is never offered Chat.
    static let personalDomains: Set<String> = ["gmail.com", "googlemail.com"]

    static func isOffered(accountId: String) -> Bool {
        let parts = accountId.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        return personalDomains.contains(parts[1].lowercased())
    }
}
