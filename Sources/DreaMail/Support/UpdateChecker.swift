import Foundation
import AppKit
import Security
import CryptoKit

/// Checks GitHub Releases for a newer version of the app. "Install and
/// Relaunch" downloads the release zip, verifies the published SHA-256 (required),
/// code signature, Team ID continuity, and notarization for Developer ID
/// builds, then hands the verified bundle to `UpdateInstaller`, which swaps it
/// over the running app and restarts. Verification failures open the release
/// page; install failures fall back to revealing the app in Finder.
///
/// Inert unless the build configured an `UpdateChannel` *and* the running
/// app is signed with a Team ID. Otherwise nothing here touches the network,
/// schedules a check, downloads, or installs: see `UpdateChannel` for why
/// there is no default channel, and `Availability.unsignedInstall` for why an
/// ad-hoc build never updates itself even with one.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker(
        channel: UpdateChannel.configured(in: Bundle.main.infoDictionary),
        runningTeamID: teamIdentifier(of: Bundle.main.bundleURL))

    enum Availability: Equatable {
        case enabled(UpdateChannel)
        /// No release channel configured: the tracked default.
        case noChannel
        /// A channel is configured, but the running app is ad-hoc signed
        /// (every `make build`, and `make install` without a team). With no
        /// Team ID to pin, the trust check could only ask for "some notarized
        /// Developer ID", which any publisher can satisfy (F-01), so such a
        /// build never replaces itself.
        case unsignedInstall
    }

    let availability: Availability
    /// Releases source, or `nil` when updates are off for this build.
    var channel: UpdateChannel? {
        if case .enabled(let channel) = availability { return channel }
        return nil
    }
    var isEnabled: Bool { channel != nil }

    /// Fetches the latest-release metadata. Injected so tests can prove that a
    /// disabled build never makes the request at all.
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let fetch: Fetch

    /// - Parameter runningTeamID: Team ID of the running app's signature,
    ///   `nil` for an ad-hoc build. Passed in rather than read here so tests
    ///   can state it.
    init(channel: UpdateChannel?, runningTeamID: String?,
         fetch: @escaping Fetch = { try await URLSession.shared.data(for: $0) }) {
        if let channel {
            availability = runningTeamID == nil ? .unsignedInstall : .enabled(channel)
        } else {
            availability = .noChannel
        }
        self.fetch = fetch
    }

    static let noChannelStatus =
        "Automatic updates are disabled in this build: no release channel is configured. "
        + "Update by building from source."
    static let unsignedInstallStatus =
        "Automatic updates are disabled: this copy of DreaMail is ad-hoc signed, so there is "
        + "no publisher identity to check an update against. Update by building from source."

    /// What Settings and an explicit check say when updates are off.
    var disabledStatus: String? {
        switch availability {
        case .enabled: return nil
        case .noChannel: return Self.noChannelStatus
        case .unsignedInstall: return Self.unsignedInstallStatus
        }
    }

    struct Release {
        let version: String       // tag with any leading "v" stripped
        let htmlURL: URL          // release page
        let assetURL: URL?        // direct .zip download when published
        let checksumURL: URL?     // SHA256SUMS (or *.sha256) companion asset
        let notes: String
    }

    /// Set only when the latest release is newer than the running version.
    @Published var available: Release?
    enum Activity: Equatable { case idle, checking(quietly: Bool), installing }
    @Published private(set) var activity: Activity = .idle
    var checking: Bool { if case .checking = activity { return true }; return false }
    var installing: Bool { activity == .installing }
    @Published var lastChecked: Date?
    /// Outcome of an explicit check ("You're up to date.", errors).
    @Published var status: String?

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Graceful-shutdown hook the app installs at launch, so an in-place
    /// install can close the database before the relaunched instance opens
    /// it. A closure rather than a direct `MailStore` call because the unit
    /// test target compiles this file without the app's store.
    var prepareForQuit: (() async -> Void)?
    /// Whether a compose window is open, for the same reason and by the same
    /// mechanism — the restart asks first when a draft is on screen.
    var hasOpenDraft: (() -> Bool)?

    private var timer: Timer?
    /// Whether the hourly timer is armed. Never true without a channel.
    var isCheckingPeriodically: Bool { timer != nil }
    private static let lastCheckKey = "updates.lastCheckAt"

    /// Quiet checks: always once at launch, then hourly ticks that re-check
    /// when the daily window lapses.
    ///
    /// Launch used to go through the same daily gate, which meant relaunching
    /// into a brand-new release showed nothing — the timestamp had been
    /// written hours earlier and survives in the app's preferences. A launch
    /// is rare and one request is cheap, so it always looks; the hourly tick
    /// exists for the opposite case, a mail app left open for days.
    func startPeriodicChecks() {
        // No channel, no schedule: not even the launch check.
        guard isEnabled else {
            timer?.invalidate()
            timer = nil
            return
        }
        // Off the main actor: it is a temp-directory scan, and nothing waits
        // for it. An install that died before its own cleanup ran leaves tens
        // of MB behind, and without this the app has to update again to
        // notice.
        Task.detached(priority: .utility) { Self.sweepStaleWorkDirectories() }
        // Delayed past launch: this runs from the first window's onAppear,
        // exactly when the first list query, the deferred startup work and
        // the first sync are all competing for the main actor and the
        // network. Nothing about a release check is urgent to the second.
        Task {
            try? await Task.sleep(nanoseconds: Self.launchCheckDelay)
            await check(quietly: true)
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3_600, repeats: true) { _ in
            Task { @MainActor in UpdateChecker.shared.checkIfDue() }
        }
        timer?.tolerance = TimerTolerance.forInterval(
            3_600, cap: TimerTolerance.updateCheckCap)
    }

    /// 30 s after the first frame.
    private static let launchCheckDelay: UInt64 = 30_000_000_000

    private func checkIfDue() {
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        guard Date().timeIntervalSince1970 - last > 86_400 else { return }
        Task { await check(quietly: true) }
    }

    func check(quietly: Bool = false) async {
        guard let channel else {
            available = nil
            if !quietly { status = disabledStatus }
            return
        }
        if checking {
            // A click during the background check should report its outcome.
            if !quietly { activity = .checking(quietly: false) }
            return
        }
        guard activity == .idle else { return }
        activity = .checking(quietly: quietly)
        defer {
            activity = .idle
            lastChecked = Date()
        }
        do {
            var req = URLRequest(url: channel.latestReleaseURL)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, resp) = try await fetch(req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                if code == 404 {
                    available = nil
                    if activity == .checking(quietly: false) { status = "No releases have been published on GitHub yet." }
                } else if activity == .checking(quietly: false) {
                    status = "GitHub returned an error (HTTP \(code)). Try again later."
                }
                return
            }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
            struct GHRelease: Decodable {
                struct Asset: Decodable { let name: String; let browser_download_url: URL }
                let tag_name: String
                let html_url: URL
                let body: String?
                let assets: [Asset]
            }
            let gh = try JSONDecoder().decode(GHRelease.self, from: data)
            let version = gh.tag_name.hasPrefix("v")
                ? String(gh.tag_name.dropFirst()) : gh.tag_name
            let zipAsset = gh.assets.first { $0.name.hasSuffix(".zip") }
            let checksumAsset = Self.pickChecksumAsset(from: gh.assets.map(\.name),
                                                       urls: gh.assets.map(\.browser_download_url),
                                                       zipName: zipAsset?.name)
            if Self.isNewer(version, than: currentVersion) {
                available = Release(version: version, htmlURL: gh.html_url,
                                    assetURL: zipAsset?.browser_download_url,
                                    checksumURL: checksumAsset,
                                    notes: gh.body ?? "")
                status = nil
            } else {
                available = nil
                if activity == .checking(quietly: false) { status = "You're up to date." }
            }
        } catch {
            if activity == .checking(quietly: false) { status = error.localizedDescription }
        }
    }

    /// Numeric dotted-version compare: "0.2.0" is newer than "0.1.9".
    ///
    /// The candidate must be digits and dots only. A suffixed tag is never
    /// newer: "0.6.0-beta.1" would otherwise split into [0, 6, 0, 1] and
    /// outrank the final 0.6.0, and the bundle-version pin would then reject
    /// the download anyway. `current` stays lenient (junk counts as 0) so an
    /// odd local build can still be offered a real release.
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let parts = candidate.trimmingCharacters(in: .whitespaces)
            .split(separator: ".", omittingEmptySubsequences: false)
        let a = parts.compactMap { part -> Int? in
            part.allSatisfy(\.isASCII) && part.allSatisfy(\.isNumber) ? Int(part) : nil
        }
        guard !a.isEmpty, a.count == parts.count else { return false }
        let b = current.split(separator: ".").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Prefer `SHA256SUMS`, then `DreaMail-*.zip.sha256`.
    nonisolated static func pickChecksumAsset(from names: [String], urls: [URL],
                                              zipName: String?) -> URL? {
        precondition(names.count == urls.count)
        if let i = names.firstIndex(where: { $0.uppercased() == "SHA256SUMS"
                                              || $0.uppercased() == "SHA256SUMS.TXT" }) {
            return urls[i]
        }
        if let zipName,
           let i = names.firstIndex(where: { $0 == "\(zipName).sha256" || $0 == "\(zipName).SHA256" }) {
            return urls[i]
        }
        return names.enumerated().first { $0.element.lowercased().hasSuffix(".sha256") }.map { urls[$0.offset] }
    }

    func openUpdate() {
        // A release can only get here through `check`, which already refuses
        // without a channel; this is the backstop in front of the download
        // and the in-place swap.
        guard isEnabled else {
            available = nil
            status = disabledStatus
            return
        }
        guard let available else { return }
        Task { await installOrOpenReleasePage(available) }
    }

    func openReleasePage() {
        guard isEnabled, let available else { return }
        NSWorkspace.shared.open(available.htmlURL)
    }

    private func installOrOpenReleasePage(_ release: Release) async {
        guard isEnabled, activity == .idle else { return }
        guard let assetURL = release.assetURL else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }
        // Claim the flow before the confirmation runs: a modal spins its own
        // run loop, so a second click during it would otherwise pass the
        // guard above and stack another alert.
        activity = .installing
        defer { activity = .idle }
        // Remembered so a draft opened *during* the download still gets its
        // own question: one answer shouldn't cover a draft that didn't exist
        // when it was given.
        let answeredWithDraftOpen = hasOpenDraft?() == true
        guard confirmRestartOverOpenDraft(release) else {
            status = "Update cancelled."
            return
        }
        status = "Downloading DreaMail \(release.version)…"

        let runningApp = Bundle.main.bundleURL
        let verified: VerifyResult
        do {
            verified = try await Self.downloadAndVerifyApp(
                from: assetURL,
                checksumURL: release.checksumURL,
                expectedVersion: release.version,
                runningAppURL: runningApp
            )
        } catch UpdateError.requiresNewerMacOS(let minimum) {
            let running = ProcessInfo.processInfo.operatingSystemVersionString
            status = "DreaMail \(release.version) needs macOS \(minimum) or later (this Mac: \(running)). "
                + "Nothing was installed. Opening the release page instead."
            NSWorkspace.shared.open(release.htmlURL)
            return
        } catch {
            status = "Couldn't verify the update (\(error.localizedDescription)). Opening the release page instead."
            NSWorkspace.shared.open(release.htmlURL)
            return
        }
        await install(verified, release: release, runningApp: runningApp,
                      draftAlreadyAnswered: answeredWithDraftOpen)
    }

    /// Restarting is disruptive in a way an ordinary button click is not, so
    /// an open draft gets a say first. Compose autosaves on a debounce and
    /// termination does not flush a save that is still pending, so the last
    /// few seconds of typing genuinely can be lost.
    private func confirmRestartOverOpenDraft(_ release: Release) -> Bool {
        guard hasOpenDraft?() == true else { return true }
        let alert = NSAlert()
        alert.messageText = "Install DreaMail \(release.version) and restart?"
        alert.informativeText = "You have a draft open. It saves to Gmail as you type, "
            + "but anything typed in the last moment could be lost."
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Swap the verified bundle over the running app and restart. Up to the
    /// swap, every failure degrades to the old reveal-in-Finder path instead
    /// of a dead end — the verified copy is still sitting in the temp
    /// directory.
    private func install(_ verified: VerifyResult, release: Release, runningApp: URL,
                         draftAlreadyAnswered: Bool) async {
        // A quarantined app launched from where it was downloaded runs off a
        // read-only App Translocation mount, so there is no install directory
        // to swap into until the user puts it somewhere real.
        guard !UpdateInstaller.isTranslocated(runningApp) else {
            revealForManualInstall(
                verified, reason: "DreaMail is running from a temporary location.")
            return
        }

        let installDir = UpdateInstaller.installDirectory(for: runningApp)
        let grant: URL
        do {
            grant = try UpdateInstaller.resolveGrant(installDirectory: installDir)
                ?? UpdateInstaller.requestGrant(installDirectory: installDir)
        } catch {
            revealForManualInstall(verified, reason: error.localizedDescription)
            return
        }

        // The confirmation upstream is a whole download old. A draft started
        // since then never got asked, and this is the last moment where
        // saying no still costs nothing.
        if !draftAlreadyAnswered, !confirmRestartOverOpenDraft(release) {
            status = "Update cancelled."
            Self.removeWorkDirectory(verified.workDirectory)
            return
        }

        // Start the relauncher before touching anything. It has to come from
        // the bundle we're running — the one LaunchServices knows and that
        // carries no quarantine. Once the swap lands, the only copy on disk is
        // the update's, which is quarantined like every file a sandboxed
        // process writes and therefore cannot be launched at all.
        //
        // So this failing means the update would install and then be
        // unopenable: better to leave the working app alone and hand over the
        // verified copy instead.
        do {
            try await UpdateInstaller.startRelauncher(appPath: runningApp)
        } catch {
            revealForManualInstall(
                verified,
                reason: "Couldn't start the updater (\(error.localizedDescription)).")
            return
        }

        status = "Installing DreaMail \(release.version)…"
        do {
            try UpdateInstaller.withAccess(to: grant) {
                try UpdateInstaller.swap(newApp: verified.appURL, onto: runningApp)
            }
        } catch {
            revealForManualInstall(
                verified,
                reason: "Couldn't install the update (\(error.localizedDescription)).")
            return
        }

        // Past this point the new bundle is already in place and there is no
        // going back: a failure must never read as "nothing happened".
        status = "Restarting DreaMail \(release.version)…"
        // The swap moved the bundle out of here; only the scratch directory
        // around it is left, and nothing reads it again.
        Self.removeWorkDirectory(verified.workDirectory)
        // Close the database before a second instance opens it. The pool is
        // WAL and multi-process safe, but the quit-path checkpoint shouldn't
        // race a fresh launch's first writes. Re-entrant, so the terminate
        // below awaits this same shutdown rather than redoing it.
        await prepareForQuit?()
        // Backstop, armed *before* terminate and on a background queue, both
        // on purpose. `terminate` can block this task in a nested AppKit
        // event loop (a `.terminateLater` reply scheduled on the main actor
        // can never run while this call is still on the stack), and a
        // main-actor backstop would be stuck in that same queue. Everything
        // is already flushed, so if quitting stalls, staying open only
        // misleads the user — and the relauncher's wait is bounded.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { exit(0) }
        // The relauncher is already running and watching this process; quitting
        // is the signal for it to unquarantine the new bundle and reopen it.
        NSApp.terminate(nil)
    }

    /// Fallback when the app can't install for itself: hand the user the
    /// verified bundle the way the old flow did. They double-click it out of
    /// a temp directory from here, so Gatekeeper's checks are the OS's job
    /// again and the quarantine tag belongs back on it.
    private func revealForManualInstall(_ verified: VerifyResult, reason: String) {
        Self.markQuarantined(verified.appURL)
        status = "\(reason) Drag the revealed DreaMail into Applications to install it."
        NSWorkspace.shared.activateFileViewerSelecting([verified.appURL])
    }

    struct VerifyResult {
        let appURL: URL
        /// The scratch directory `appURL` lives in. Whoever finishes with the
        /// bundle deletes it; nothing else may.
        let workDirectory: URL
        let teamID: String?
        let notarized: Bool
    }

    enum UpdateError: LocalizedError, Equatable {
        case badHTTP(Int)
        case noAppInArchive
        case invalidSignature(OSStatus)
        case unzipFailed(Int32)
        case checksumMismatch
        case checksumMissingForAsset
        case checksumMissing
        case downloadTooLarge
        case archiveTooLarge
        case versionMismatch(expected: String, found: String?)
        case teamMismatch(expected: String, found: String?)
        case adHocDowngrade
        case bundleIdentifierMismatch(expected: String?, found: String?)
        case unsignedInstall
        case notDeveloperID
        case notNotarized
        case requiresNewerMacOS(minimum: String)

        var errorDescription: String? {
            switch self {
            case .badHTTP(let code): return "download failed (HTTP \(code))"
            case .noAppInArchive: return "release archive contained no DreaMail.app"
            case .invalidSignature(let s): return "code signature invalid (OSStatus \(s))"
            case .unzipFailed(let c): return "unzip failed (exit \(c))"
            case .checksumMismatch: return "SHA-256 did not match the published checksum"
            case .checksumMissingForAsset: return "checksum file did not list this zip"
            case .checksumMissing: return "the release publishes no SHA256SUMS"
            case .downloadTooLarge: return "the download is larger than any DreaMail release"
            case .archiveTooLarge: return "the archive unpacks to more than any DreaMail release"
            case .versionMismatch(let exp, let found):
                return "release \(exp) contains DreaMail \(found ?? "of unknown version")"
            case .teamMismatch(let exp, let found):
                return "Team ID mismatch (running \(exp), update \(found ?? "ad-hoc"))"
            case .adHocDowngrade: return "refusing ad-hoc update while running a team-signed build"
            case .bundleIdentifierMismatch(let exp, let found):
                return "bundle identifier mismatch (running \(exp ?? "unknown"), update \(found ?? "unknown"))"
            case .unsignedInstall:
                return "this copy is ad-hoc signed, so no publisher can be verified"
            case .notDeveloperID: return "update is not Developer ID signed"
            case .notNotarized: return "update is not notarized"
            case .requiresNewerMacOS(let minimum): return "update needs macOS \(minimum) or later"
            }
        }
    }

    /// Full install pipeline: download zip (size-capped) → SHA-256 → size check → extract →
    /// version pinning → signature + Team ID + notarization policy →
    /// verified app URL.
    nonisolated static func downloadAndVerifyApp(
        from zipURL: URL,
        checksumURL: URL?,
        expectedVersion: String,
        runningAppURL: URL
    ) async throws -> VerifyResult {
        // Anything left over from an install that crashed or was abandoned in
        // an earlier run is fair game now; the current one is about to make
        // its own directory. Zips are tens of MB, and they used to pile up.
        sweepStaleWorkDirectories()

        let (bytes, resp) = try await URLSession.shared.bytes(from: zipURL)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw UpdateError.badHTTP(code) }
        guard resp.expectedContentLength <= maxDownloadBytes else { throw UpdateError.downloadTooLarge }
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(workPrefix)download-\(UUID().uuidString).zip")
        // Moved into the work directory on success; gone either way.
        defer { try? FileManager.default.removeItem(at: tempFile) }
        try await save(bytes, to: tempFile)

        return try await stageAndVerify(
            downloadedZip: tempFile,
            assetName: zipURL.lastPathComponent,
            checksumURL: checksumURL,
            expectedVersion: expectedVersion,
            runningAppURL: runningAppURL)
    }

    /// Everything after the download: stage the zip in a fresh work directory,
    /// check it, extract it, and return the verified bundle. On any failure the
    /// work directory goes with it — the caller only has something to clean up
    /// when this succeeds.
    nonisolated static func stageAndVerify(
        downloadedZip tempFile: URL,
        assetName: String,
        checksumURL: URL?,
        expectedVersion: String,
        runningAppURL: URL,
        workRoot: URL = FileManager.default.temporaryDirectory
    ) async throws -> VerifyResult {
        let fm = FileManager.default
        let work = workRoot
            .appendingPathComponent("\(workPrefix)\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        do {
            return try await verify(downloadedZip: tempFile, in: work, assetName: assetName,
                                    checksumURL: checksumURL, expectedVersion: expectedVersion,
                                    runningAppURL: runningAppURL)
        } catch {
            removeWorkDirectory(work)
            throw error
        }
    }

    private nonisolated static func verify(
        downloadedZip tempFile: URL,
        in work: URL,
        assetName: String,
        checksumURL: URL?,
        expectedVersion: String,
        runningAppURL: URL
    ) async throws -> VerifyResult {
        let fm = FileManager.default
        let zipPath = work.appendingPathComponent("release.zip")
        if fm.fileExists(atPath: zipPath.path) { try fm.removeItem(at: zipPath) }
        try fm.moveItem(at: tempFile, to: zipPath)

        // Required, as in scripts/update-dreamail.sh: `make release` always
        // publishes one, so a release without it is not ours.
        guard let checksumURL else { throw UpdateError.checksumMissing }
        let (sumsBytes, sumsResp) = try await URLSession.shared.bytes(from: checksumURL)
        // Only a local file (the tests) has no HTTP status; a web answer must be 2xx.
        if !checksumURL.isFileURL {
            let sumsCode = (sumsResp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(sumsCode) else { throw UpdateError.badHTTP(sumsCode) }
        }
        let sumsFile = work.appendingPathComponent("SHA256SUMS")
        try await save(sumsBytes, to: sumsFile, limit: maxChecksumBytes)
        let text = (try? String(contentsOf: sumsFile, encoding: .utf8)) ?? ""
        guard let expected = parseChecksum(text, assetName: assetName) else {
            throw UpdateError.checksumMissingForAsset
        }
        let actual = try sha256Hex(ofFile: zipPath)
        guard actual == expected.lowercased() else { throw UpdateError.checksumMismatch }

        try checkArchiveSize(zipPath)
        let extractDir = work.appendingPathComponent("extract", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try unzip(zipPath, into: extractDir)
        // The extracted bundle is what everything downstream uses, so the
        // archive is dead weight from here on — including on the
        // reveal-in-Finder path, which keeps the rest of this directory.
        try? fm.removeItem(at: zipPath)

        guard let appURL = findApp(in: extractDir) else { throw UpdateError.noAppInArchive }
        try verifyCodeSignature(of: appURL)
        // Same app, not merely the same publisher: a team's other signed
        // apps must not be able to take this one's place (and its container
        // and Keychain items). Read after the signature check, which seals
        // Info.plist.
        let runningID = bundleIdentifier(of: runningAppURL)
        let updateID = bundleIdentifier(of: appURL)
        guard let runningID, updateID == runningID else {
            throw UpdateError.bundleIdentifierMismatch(expected: runningID, found: updateID)
        }
        // Signatures prove identity, not freshness. Every past release is
        // public and carries the same Team ID, so whoever controls the GitHub
        // account — with no signing key at all — could re-publish an old,
        // vulnerable build under a higher tag and roll the app backwards past
        // every other check here. Pin the bundle's own version to the tag we
        // decided was newer; `make release` derives one from the other. The
        // two checks close the gap together: Info.plist is sealed by the code
        // directory, so editing the version to match breaks the signature —
        // which is also why this reads the plist only after that passes.
        let shipped = bundleVersion(of: appURL)
        guard shipped == expectedVersion else {
            throw UpdateError.versionMismatch(expected: expectedVersion, found: shipped)
        }
        // An update that needs a newer macOS than this Mac runs would be
        // swapped in and then refuse to launch, leaving no working app.
        // Sealed like the version above, so read after the signature check.
        if let minimum = infoValue("LSMinimumSystemVersion", of: appURL),
           !runs(minimumSystemVersion: minimum, on: ProcessInfo.processInfo.operatingSystemVersion) {
            throw UpdateError.requiresNewerMacOS(minimum: minimum)
        }
        let trust = try evaluateTrust(updateApp: appURL, runningApp: runningAppURL)
        // Deliberately not quarantined here: an in-place install has already
        // cleared stronger checks than Gatekeeper would apply. Only the
        // manual-install fallback tags it (see `revealForManualInstall`).
        return VerifyResult(appURL: appURL, workDirectory: work,
                            teamID: trust.teamID, notarized: trust.notarized)
    }

    // MARK: - Scratch directory

    nonisolated static let workPrefix = "DreaMailUpdate-"

    /// Deletes a work directory and everything in it. Missing is success.
    nonisolated static func removeWorkDirectory(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Sweeps work directories abandoned by earlier runs. Recent ones are left
    /// alone: another window's install may be using one right now, and its
    /// files are the only copy of the update.
    nonisolated static func sweepStaleWorkDirectories(
        in root: URL = FileManager.default.temporaryDirectory,
        olderThan age: TimeInterval = 86_400,
        now: Date = Date()
    ) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .creationDateKey, .contentModificationDateKey]
        guard let entries = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return }
        // Directories and the partial downloads saved next to them.
        for url in entries where url.lastPathComponent.hasPrefix(workPrefix) {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let stamp = values.contentModificationDate ?? values.creationDate ?? now
            guard now.timeIntervalSince(stamp) > age else { continue }
            removeWorkDirectory(url)
        }
    }

    // MARK: - Checksums

    /// SHA-256 hex of a file (streaming via `Data(contentsOf:)` is fine for
    /// release zips; they're tens of MB at most).
    nonisolated static func sha256Hex(ofFile url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Parses GNU `SHA256SUMS` (`<hash>  <name>` / `<hash> *<name>`) or a bare
    /// 64-char hex line (single-asset `.sha256` files).
    nonisolated static func parseChecksum(_ text: String, assetName: String) -> String? {
        let wanted = assetName.lowercased()
        var bareHex: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                .map { String($0) }
            guard let first = tokens.first else { continue }
            let hash = first.lowercased()
            guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { continue }
            if tokens.count == 1 {
                bareHex = hash
                continue
            }
            let name = tokens[1].trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            let base = URL(fileURLWithPath: name).lastPathComponent.lowercased()
            if base == wanted || name.lowercased() == wanted { return hash }
        }
        return bareHex
    }

    // MARK: - Size limits (F-08)

    /// Far above any real release (tens of MB zipped, a few thousand files),
    /// low enough that a hostile asset cannot fill the disk.
    nonisolated static let maxDownloadBytes: Int64 = 200_000_000
    nonisolated static let maxArchiveEntries = 20_000
    nonisolated static let maxUnpackedBytes: Int64 = 1_000_000_000
    nonisolated static let maxChecksumBytes: Int64 = 64_000

    /// Writes a download to `file`, counting the bytes actually received:
    /// a missing or false Content-Length does not lift the cap.
    nonisolated static func save<Bytes: AsyncSequence>(
        _ bytes: Bytes, to file: URL, limit: Int64 = maxDownloadBytes
    ) async throws where Bytes.Element == UInt8 {
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)
        var total: Int64 = 0
        for try await byte in bytes {
            total += 1
            guard total <= limit else { throw UpdateError.downloadTooLarge }
            buffer.append(byte)
            if buffer.count == 1 << 16 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        try handle.write(contentsOf: buffer)
    }

    /// Reads the zip's central directory (`zipinfo -t`) before anything is
    /// extracted, and refuses an archive with too many entries or too many
    /// bytes once unpacked. A directory that does not parse is refused too.
    /// Only a cheap pre-check: the directory can lie, so `unzip` enforces the
    /// same limits on what it actually writes.
    nonisolated static func checkArchiveSize(
        _ zip: URL, maxEntries: Int = maxArchiveEntries, maxBytes: Int64 = maxUnpackedBytes
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        proc.arguments = ["-t", zip.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let totals = parseZipTotals(String(decoding: output, as: UTF8.self))
        else { throw UpdateError.unzipFailed(proc.terminationStatus) }
        guard totals.entries <= maxEntries, totals.bytes <= maxBytes else {
            throw UpdateError.archiveTooLarge
        }
    }

    /// "117 files, 4955350 bytes uncompressed, 1982549 bytes compressed:  60.0%"
    nonisolated static func parseZipTotals(_ text: String) -> (entries: Int, bytes: Int64)? {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count >= 4, words[1].hasPrefix("file"),
              words[3] == "bytes", let entries = Int(words[0]),
              let bytes = Int64(words[2].trimmingCharacters(in: [","])) else { return nil }
        return (entries, bytes)
    }

    // MARK: - Unzip / find

    /// Extracts with `ditto`, measuring what it has written every 50 ms and
    /// once more at the end: past `maxEntries` or `maxBytes` it is stopped and
    /// the archive refused, whatever the zip's directory declared.
    nonisolated static func unzip(_ zip: URL, into destination: URL,
                                  maxEntries: Int = maxArchiveEntries,
                                  maxBytes: Int64 = maxUnpackedBytes) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-x", "-k", zip.path, destination.path]
        try proc.run()
        func overLimit() -> Bool {
            let written = extractedSize(of: destination)
            return written.entries > maxEntries || written.bytes > maxBytes
        }
        while proc.isRunning {
            if overLimit() {
                proc.terminate()
                proc.waitUntilExit()
                throw UpdateError.archiveTooLarge
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        proc.waitUntilExit()
        guard !overLimit() else { throw UpdateError.archiveTooLarge }
        guard proc.terminationStatus == 0 else {
            throw UpdateError.unzipFailed(proc.terminationStatus)
        }
    }

    /// Entries and logical bytes under `root`, links not followed.
    nonisolated static func extractedSize(of root: URL) -> (entries: Int, bytes: Int64) {
        var entries = 0
        var bytes: Int64 = 0
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
        while let url = walker?.nextObject() as? URL {
            entries += 1
            bytes += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return (entries, bytes)
    }

    /// `CFBundleShortVersionString` of a bundle on disk — the same string
    /// `currentVersion` reads for the running app, so the two compare.
    nonisolated static func bundleVersion(of appURL: URL) -> String? {
        infoValue("CFBundleShortVersionString", of: appURL)
    }

    /// Whether a Mac on `os` meets a bundle's `LSMinimumSystemVersion`
    /// ("27.0", "27.0.1"; missing parts count as 0). A value that does not
    /// parse counts as not met: better the release page than an app that
    /// may not launch.
    nonisolated static func runs(minimumSystemVersion minimum: String,
                                 on os: OperatingSystemVersion) -> Bool {
        let parts = minimum.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...3).contains(parts.count), parts.allSatisfy({ ($0 ?? -1) >= 0 }) else { return false }
        let needed = parts.compactMap { $0 } + Array(repeating: 0, count: 3 - parts.count)
        let have = [os.majorVersion, os.minorVersion, os.patchVersion]
        return !have.lexicographicallyPrecedes(needed)
    }

    /// `CFBundleIdentifier` of a bundle on disk.
    nonisolated static func bundleIdentifier(of appURL: URL) -> String? {
        infoValue("CFBundleIdentifier", of: appURL)
    }

    private nonisolated static func infoValue(_ key: String, of appURL: URL) -> String? {
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any]
        else { return nil }
        return info[key] as? String
    }

    nonisolated static func findApp(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var fallback: URL?
        for case let url as URL in enumerator {
            guard url.pathExtension == "app" else { continue }
            if url.lastPathComponent == "DreaMail.app" { return url }
            if fallback == nil { fallback = url }
            enumerator.skipDescendants()
        }
        return fallback
    }

    // MARK: - Code signature / trust

    nonisolated static func verifyCodeSignature(of appURL: URL) throws {
        var staticCode: SecStaticCode?
        let create = SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode)
        guard create == errSecSuccess, let staticCode else {
            throw UpdateError.invalidSignature(create)
        }
        let flags = strictSignatureFlags
        let check = SecStaticCodeCheckValidity(staticCode, flags, nil)
        guard check == errSecSuccess else {
            throw UpdateError.invalidSignature(check)
        }
    }

    /// Requirement used for Team ID continuity. Keep this as a pure builder so
    /// the trust anchor is visible and testable independently of Code Signing.
    nonisolated static func teamRequirementString(for teamID: String) -> String {
        Relaunch.teamRequirementString(for: teamID)
    }

    private nonisolated static let strictSignatureFlags = SecCSFlags(
        rawValue: kSecCSCheckNestedCode | kSecCSCheckAllArchitectures | kSecCSStrictValidate)

    /// CodeDirectory metadata is useful for diagnostics, but the certificate
    /// requirement is the identity anchor. A downloaded bundle must satisfy
    /// both before it can inherit the running app's trust.
    nonisolated static func satisfiesTeamRequirement(of appURL: URL, teamID: String) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return false }
        var requirement: SecRequirement?
        let requirementString = teamRequirementString(for: teamID)
        guard SecRequirementCreateWithString(
            requirementString as CFString, [], &requirement) == errSecSuccess,
            let requirement else { return false }
        return SecStaticCodeCheckValidity(staticCode, strictSignatureFlags, requirement)
            == errSecSuccess
    }

    /// Team ID from a bundle's code signature (`nil` = ad-hoc / unsigned team).
    nonisolated static func teamIdentifier(of appURL: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// True when the binary satisfies Apple's `notarized` requirement.
    nonisolated static func isNotarized(_ appURL: URL) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("notarized" as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        return SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess
    }

    /// True when signed as Developer ID Application (not just "valid signature").
    nonisolated static func isDeveloperID(_ appURL: URL) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return false }
        // Leaf has Developer ID Application OID; intermediate is Developer ID CA.
        let reqStr = """
            anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
            and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
            """
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(reqStr as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        return SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess
    }

    struct TrustOutcome {
        let teamID: String?
        let notarized: Bool
    }

    /// Trust rules (open-source friendly — no embedded secrets / no hard-coded
    /// Team ID):
    /// - Structural signature already checked by the caller.
    /// - **Team continuity**: if the running app has a Team ID, the update must
    ///   share it (blocks a foreign Developer ID on a compromised release).
    /// - **No ad-hoc downgrade** from a team-signed install.
    /// - **Developer ID updates must be notarized** (whether or not a checksum
    ///   was published) — covers ad-hoc/source installs upgrading to a public
    ///   binary and official Developer ID releases.
    /// - **Source/ad-hoc installs never update in place.** With no Team ID to
    ///   pin, "notarized Developer ID" is all that could be asked for, and any
    ///   publisher satisfies it (F-01). `UpdateChecker` is already inert for
    ///   such a build; this is the same rule at the trust layer.
    /// - Apple Development builds retain Team ID continuity.
    nonisolated static func evaluateTrust(updateApp: URL, runningApp: URL) throws -> TrustOutcome {
        let runningTeam = teamIdentifier(of: runningApp)
        let updateTeam = teamIdentifier(of: updateApp)
        let notarized = isNotarized(updateApp)
        let developerID = isDeveloperID(updateApp)

        if let runningTeam {
            guard let updateTeam else { throw UpdateError.adHocDowngrade }
            guard updateTeam == runningTeam else {
                throw UpdateError.teamMismatch(expected: runningTeam, found: updateTeam)
            }
            guard satisfiesTeamRequirement(of: updateApp, teamID: runningTeam) else {
                throw UpdateError.teamMismatch(expected: runningTeam, found: updateTeam)
            }
        } else {
            // An ad-hoc signature proves only that the archive was internally
            // consistent; anybody can create one. And an ad-hoc *installation*
            // has nothing to compare a Developer ID against, so even a
            // notarized one is refused: there is no publisher to match.
            guard developerID else { throw UpdateError.notDeveloperID }
            throw UpdateError.unsignedInstall
        }

        if developerID {
            guard notarized else { throw UpdateError.notNotarized }
        }

        return TrustOutcome(teamID: updateTeam, notarized: notarized)
    }

    /// Same quarantine tagging the attachment path uses.
    nonisolated static func markQuarantined(_ url: URL) {
        let stamp = String(format: "%08x", UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970)))
        let value = "0001;\(stamp);DreaMail;\(UUID().uuidString)"
        value.withCString { cstr in
            _ = setxattr(url.path, "com.apple.quarantine", cstr, strlen(cstr), 0, 0)
        }
    }
}
