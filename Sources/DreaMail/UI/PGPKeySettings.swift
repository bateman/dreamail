import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → OpenPGP keys (step 4B, scope B): each account's keys. Import
/// public keys (your correspondents') and your own secret keys from a file,
/// see each key's fingerprint, user IDs and expiry, export its public key,
/// delete it. Scope C (DEC-097): generate a key for a sending address, kept
/// only once its backup is saved. Shown only when the build turns OpenPGP on.
///
/// Public keys are kept in the encrypted database, secret keys in the
/// Keychain on this Mac only. Deleting a key removes both, at once.
struct PGPKeySettings: View {
    @Environment(MailStore.self) private var store
    @AppStorage(PGPCenter.settingsAccountKey) private var accountId = ""
    @State private var keys: [PGPKeySummary] = []
    /// The account `keys` and `identities` were loaded for: right after a
    /// switch they are still the previous account's.
    @State private var keysAccount = ""
    /// Per stored key: what DreaMail cannot do with it (empty when fine).
    @State private var outboundNotices: [PGPKeyReference: String] = [:]
    /// Keys listed with a secret half that this Mac's Keychain lacks.
    @State private var missingSecrets: Set<PGPKeyReference> = []
    @State private var loadError: String?
    /// The file panel, with the kind and account fixed when it opened.
    @State private var panel = PGPImportPanel()
    @State private var importResult: String?
    /// Sending address → its key (v73).
    @State private var identities: [String: PGPKeyReference] = [:]
    @State private var generating = false
    @State private var deleting: PGPKeySummary?
    @State private var expanded: Set<PGPKeyReference> = []
    /// A file read and inspected, waiting for the user to confirm.
    @State private var reviewing: PendingImport?
    /// Google's permission to send OpenPGP mail over SMTP (DEC-104).
    @State private var sendPermission = false
    @State private var askingSendPermission = false
    @State private var sendPermissionError: String?
    /// Sign/Encrypt state of a new compose window for this account (DEC-106).
    @State private var composeDefault: PGPComposeDefault = .off

    /// Opens on `accountId` the next time the pane shows.
    static func open(accountId: String) {
        UserDefaults.standard.set(accountId, forKey: PGPCenter.settingsAccountKey)
        UserDefaults.standard.set(SettingsView.Pane.openPGP.rawValue, forKey: "settingsPane")
    }

    struct PendingImport: Identifiable {
        let id = UUID()
        let accountId: String
        let data: Data
        let kind: ImportKind
        let keys: [PGPKeySummary]
        let claimedElsewhere: [PGPKeyReference: [String]]
        /// Keys DreaMail cannot sign with or encrypt to, with why.
        let outboundNotices: [PGPKeyReference: String]
        /// The sending addresses each secret key will sign for.
        var signsFrom: [PGPKeyReference: [String]] = [:]
    }

    typealias ImportKind = PGPKeyImportKind

    /// Signed and encrypted mail goes through Gmail's SMTP server, which
    /// needs its own Google permission, asked for this account only.
    private var sendPermissionRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(sendPermission ? "Sending signed or encrypted mail: allowed"
                                    : "Sending signed or encrypted mail: not allowed yet")
                if sendPermission {
                    Button("Remove") {
                        store.removeOpenPGPSendPermission(accountId: accountId)
                        sendPermission = false
                    }
                    .accessibilityIdentifier("settings.openPGP.removeSendPermission")
                } else {
                    Button("Allow…") { allowSending() }
                        .disabled(askingSendPermission || accountId.isEmpty)
                        .accessibilityIdentifier("settings.openPGP.allowSendPermission")
                }
            }
            Text(sendPermission ? SMTPSendAuthorization.removeNote
                                : SMTPSendAuthorization.explanation(accountId: accountId))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if let sendPermissionError {
                Text(sendPermissionError).font(.system(size: 11)).foregroundStyle(.red)
            }
        }
    }

    /// How a new message, reply or forward from this account starts.
    private var composeDefaultRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Default for new messages", selection: Binding(
                get: { composeDefault },
                set: { value in
                    composeDefault = value
                    PGPComposeDefault.store(value, accountId: accountId)
                })) {
                ForEach(PGPComposeDefault.allCases) { value in
                    Text(value.title).tag(value)
                }
            }
            .frame(maxWidth: 360)
            .disabled(accountId.isEmpty)
            .accessibilityIdentifier("settings.openPGP.composeDefault")
            Text("Applies when you write, reply or forward from this account and its address has a key. Drafts keep their own setting, and replies to encrypted mail stay encrypted.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            // No sending address has a key to sign with yet.
            if keysAccount == accountId && identities.isEmpty {
                Text("Applies once this account has a key you can sign with.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.openPGP.composeDefaultNoKey")
            }
        }
    }

    private func allowSending() {
        let account = accountId
        askingSendPermission = true
        sendPermissionError = nil
        Task { @MainActor in
            defer { askingSendPermission = false }
            do {
                try await store.allowOpenPGPSending(accountId: account)
            } catch {
                if account == accountId { sendPermissionError = error.localizedDescription }
            }
            if account == accountId {
                sendPermission = store.hasOpenPGPSendPermission(accountId: account)
            }
        }
    }

    var body: some View {
        PaneScaffold(title: "OpenPGP keys",
                     subtitle: "Used to check signed mail and to read encrypted mail. Each account has its own keys.") {
            if store.accounts.isEmpty {
                Text("Add a Google account first.")
                    .foregroundStyle(.secondary)
                    .padding(20)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if store.accounts.count > 1 {
                            Picker("Account", selection: $accountId) {
                                ForEach(store.accounts) { account in
                                    Text(account.id).tag(account.id)
                                }
                            }
                            .frame(maxWidth: 360)
                            .accessibilityIdentifier("settings.openPGP.account")
                        }
                        HStack {
                            Button("Generate key…") { generating = true }
                                .accessibilityIdentifier("settings.openPGP.generate")
                            Button("Import public key…") { startImport(.publicKeys) }
                                .accessibilityIdentifier("settings.openPGP.importPublic")
                            Button("Import your secret key…") { startImport(.secretKeys) }
                                .accessibilityIdentifier("settings.openPGP.importSecret")
                        }
                        Text("A secret key stays under its own passphrase. DreaMail asks for it when a message needs it and keeps it in memory only, until it quits, the screen locks or the Mac sleeps.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        sendPermissionRow
                        composeDefaultRow
                        if let importResult {
                            Text(importResult).font(.system(size: 11)).foregroundStyle(.secondary)
                                .accessibilityIdentifier("settings.openPGP.importResult")
                        }
                        if let loadError {
                            Text(loadError).font(.system(size: 11)).foregroundStyle(.red)
                        }
                        keyList
                    }
                    .padding(20)
                }
            }
        }
        .onAppear(perform: validateAccount)
        .onChange(of: store.accounts.map(\.id)) { validateAccount() }
        .task(id: "\(accountId)|\(store.openPGP.keysRevision)") { await reload() }
        .onChange(of: accountId, initial: true) {
            importResult = nil
            // A file read for another account is not imported here.
            reviewing = nil
            sendPermission = !accountId.isEmpty && store.hasOpenPGPSendPermission(accountId: accountId)
            sendPermissionError = nil
            composeDefault = PGPComposeDefault.stored(accountId: accountId)
        }
        .fileImporter(isPresented: $panel.isPresented, allowedContentTypes: [.data, .plainText]) { result in
            guard let request = panel.request else { return }
            if case .success(let url) = result { Task { await importFile(url, request) } }
        }
        .sheet(isPresented: $generating) {
            PGPKeyGenerationSheet(accountId: accountId,
                                  identities: store.sendIdentities.filter { $0.accountId == accountId },
                                  existing: identities,
                                  onClose: { generating = false })
        }
        .sheet(item: $reviewing) { pending in
            PGPImportReviewSheet(pending: pending,
                                 onImport: {
                                     reviewing = nil
                                     Task { await confirmImport(pending) }
                                 },
                                 onCancel: { reviewing = nil })
        }
        .confirmationDialog("Delete this key?",
                            isPresented: Binding(get: { deleting != nil },
                                                 set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { key in
            Button("Delete", role: .destructive) { Task { await delete(key) } }
            Button("Cancel", role: .cancel) {}
        } message: { key in
            Text(key.hasSecretKey
                 ? "The key and its secret half are removed from this Mac. Mail encrypted to it can no longer be read here."
                 : "Signatures by this key will read “Can’t verify” again.")
        }
    }

    @ViewBuilder
    private var keyList: some View {
        if keys.isEmpty {
            Text("No keys for this account yet.")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.openPGP.empty")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(keys, id: \.key) { key in
                    keyRow(key)
                    Divider()
                }
            }
            .accessibilityIdentifier("settings.openPGP.keys")
        }
    }

    private func keyRow(_ key: PGPKeySummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Button {
                    if expanded.contains(key.key) { expanded.remove(key.key) } else { expanded.insert(key.key) }
                } label: {
                    Image(systemName: expanded.contains(key.key) ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .help(expanded.contains(key.key) ? "Hide details" : "Show details")
                .accessibilityLabel("Details")
                VStack(alignment: .leading, spacing: 2) {
                    if key.userIDs.isEmpty {
                        Text("No user ID").font(.system(size: 13, weight: .medium))
                    }
                    // Every user ID: each one is an address this key can
                    // sign for.
                    ForEach(key.userIDs, id: \.self) { userID in
                        Text(PGPDisplay.safeUserID(userID)).font(.system(size: 13, weight: .medium))
                    }
                    Text(PGPDisplay.grouped(key.key.fingerprint))
                        .font(.system(size: 11).monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                if key.hasSecretKey {
                    Text("Your key").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                let addresses = PGPDisplay.forAddresses(key, identities: identities)
                if !addresses.isEmpty {
                    Text("For \(addresses.joined(separator: ", "))")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(Self.validityText(key))
                    .font(.system(size: 11))
                    .foregroundStyle(key.validity == .valid ? Color.secondary : Color.orange)
                Button {
                    Task { await export(key) }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Export public key…")
                .accessibilityLabel("Export public key \(PGPDisplay.grouped(key.key.fingerprint))")
                .accessibilityIdentifier("settings.openPGP.key.export")
                Button {
                    deleting = key
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Delete key")
                .accessibilityLabel("Delete key \(PGPDisplay.grouped(key.key.fingerprint))")
            }
            if !key.hasSecretKey, missingSecrets.contains(key.key) {
                Label(Self.missingSecretText, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .padding(.leading, 22)
                    .accessibilityIdentifier("settings.openPGP.key.secretMissing")
            }
            if let notice = outboundNotices[key.key] {
                Label(notice, systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 22)
                    .accessibilityIdentifier("settings.openPGP.key.notice")
            }
            if expanded.contains(key.key) {
                VStack(alignment: .leading, spacing: 3) {
                    // The user IDs are all in the row title already, so
                    // they are not listed again here.
                    if PGPDisplay.showsUnverifiedNote(key, identities: identities) {
                        Text("User IDs are stated by the key; nobody has verified them. Compare the fingerprint with its owner.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    if let algorithm = PGPKeyAlgorithms.text(for: key) {
                        Text(algorithm)
                            .font(.system(size: 11))
                            .accessibilityIdentifier("settings.openPGP.key.algorithm")
                    }
                    if let created = key.created {
                        Text("Created \(created.formatted(date: .abbreviated, time: .omitted))")
                            .font(.system(size: 11))
                    }
                    Text(key.expires.map { "Expires \($0.formatted(date: .abbreviated, time: .omitted))" }
                         ?? "Does not expire")
                        .font(.system(size: 11))
                }
                .padding(.leading, 22)
            }
        }
        .padding(.vertical, 8)
    }

    static let missingSecretText =
        "Secret key missing on this Mac — use “Import your secret key…” with your backup to restore it."

    private func startImport(_ kind: ImportKind) {
        guard !accountId.isEmpty else { return }
        importResult = nil
        panel.open(kind, accountId: accountId)
    }

    static func validityText(_ key: PGPKeySummary) -> String {
        switch key.validity {
        case .valid: return "Valid"
        case .expired: return "Expired"
        case .revoked: return "Revoked"
        case .broken: return "Broken"
        case .unsupported: return "Unsupported"
        }
    }

    private func validateAccount() {
        guard !store.accounts.contains(where: { $0.id == accountId }) else { return }
        accountId = store.activeAccountId.flatMap { active in
            store.accounts.first { $0.id == active }?.id
        } ?? store.accounts.first?.id ?? ""
    }

    /// A reload the `.task(id:)` cancelled (the account or the keys
    /// changed again) writes nothing: its results, or its cancellation
    /// read as an error, would land over the newer reload's.
    private func reload() async {
        let account = accountId
        guard !account.isEmpty else {
            keys = []; keysAccount = ""; identities = [:]; outboundNotices = [:]; missingSecrets = []; return
        }
        do {
            let listed = try await store.openPGP.keys(accountId: account)
            await store.openPGP.bindImportedKeys(
                accountId: account,
                sendingAddresses: PGPIdentityTable.sendingAddresses(store.sendIdentities, accountId: account))
            let missing = try await store.openPGP.missingSecretKeys(accountId: account, listed: listed)
            let addresses = try await store.openPGP.identities(accountId: account)
            let notices = await store.openPGP.outboundNotices(stored: listed, accountId: account)
            guard !Task.isCancelled else { return }
            keys = listed
            keysAccount = account
            missingSecrets = missing
            identities = addresses
            outboundNotices = notices
            loadError = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            keys = []
            keysAccount = ""
            identities = [:]
            outboundNotices = [:]
            missingSecrets = []
            loadError = Self.message(error)
        }
    }

    /// Reads at most one byte more than the limit, whatever the file says
    /// its size is, then shows what it holds; nothing is stored until the
    /// user confirms.
    private func importFile(_ url: URL, _ request: PGPImportPanel.Request) async {
        let account = request.accountId, kind = request.kind
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            if account == accountId { importResult = "That file can’t be read." }
            return
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: PGPCenter.maxKeyFileBytes + 1), !data.isEmpty else {
            if account == accountId { importResult = "That file can’t be read." }
            return
        }
        do {
            let keys = try await store.openPGP.inspect(data, accountId: account)
            if kind == .publicKeys && PGPCenter.holdsSecretKeys(data, keys) {
                throw PGPKeyImportError.secretKeyInPublicImport
            }
            // Fails closed: without the stored keys the clash check cannot
            // run, so no sheet opens.
            let stored = try await store.openPGP.keys(accountId: account)
            let notices = await store.openPGP.outboundNotices(for: keys, accountId: account)
            // The account changed while the file was read: the sheet would
            // import into an account no longer on screen.
            guard account == accountId else { return }
            let plan = kind == .secretKeys
                ? await store.openPGP.plannedBindings(
                    for: keys, accountId: account,
                    sendingAddresses: PGPIdentityTable.sendingAddresses(store.sendIdentities, accountId: account))
                : nil
            guard account == accountId else { return }
            reviewing = PendingImport(accountId: account, data: data, kind: kind, keys: keys,
                                      claimedElsewhere: PGPDisplay.addressesClaimedElsewhere(keys, stored: stored),
                                      outboundNotices: notices,
                                      signsFrom: Dictionary((plan?.bindings ?? []).map { ($0.key, $0.addresses) },
                                                            uniquingKeysWith: { first, _ in first }))
            importResult = nil
        } catch {
            if account == accountId { importResult = Self.message(error) }
        }
    }

    private func confirmImport(_ pending: PendingImport) async {
        do {
            let imported = try await store.openPGP.importKeys(
                pending.data, accountId: pending.accountId, secret: pending.kind == .secretKeys,
                sendingAddresses: PGPIdentityTable.sendingAddresses(store.sendIdentities, accountId: pending.accountId))
            // The status belongs to the list on screen: another account's
            // import says nothing about it.
            guard pending.accountId == accountId else { return }
            let notValid = imported.filter { $0.validity == .revoked || $0.validity == .expired }.count
            importResult = (imported.count == 1 ? "Imported 1 key." : "Imported \(imported.count) keys.")
                + (notValid > 0 ? " Revoked or expired: \(notValid). A stored revoked or expired copy is kept; delete the key first to replace it." : "")
        } catch {
            if pending.accountId == accountId { importResult = Self.message(error) }
        }
    }

    private func delete(_ key: PGPKeySummary) async {
        importResult = nil
        do {
            try await store.openPGP.delete(key.key, accountId: accountId)
            loadError = nil
        } catch {
            loadError = Self.message(error)
        }
    }

    /// "Export public key…": the stored certificate, checked public, to a
    /// file the user picks. The key and the account are fixed here, at the
    /// click; the save panel is modal, so no `isPresented` binding sits
    /// between them and the write (the lesson of #171). A row still showing
    /// the previous account's keys after a switch exports nothing.
    private func export(_ key: PGPKeySummary) async {
        let account = accountId
        guard !account.isEmpty, account == keysAccount else { return }
        importResult = nil
        let data: Data
        do {
            data = try await store.openPGP.exportPublicKey(key.key, accountId: account)
        } catch {
            if account == accountId { importResult = Self.message(error) }
            return
        }
        // The account changed while the key was read: the file would hold a
        // key of an account no longer on screen.
        guard account == accountId, account == keysAccount else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = PGPKeyGeneration.publicKeyFileName(key, identities: identities)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try data.write(to: url, options: .atomic)
            importResult = "Public key saved."
        } catch {
            importResult = "That file couldn’t be saved. Choose another place or name."
        }
    }

    static func message(_ error: Error) -> String {
        switch error as? PGPKeyExportError {
        case .notStored?: return "That key is no longer stored in this account."
        case .notPublic?: return "That key can’t be exported: its stored copy isn’t a public key alone."
        case nil: break
        }
        switch error as? PGPKeyImportError {
        case .secretKeyInPublicImport?:
            return "That file holds a secret key. Use “Import your secret key…” to import it as your key."
        case .notListed?:
            return "The key was stored but doesn’t show as expected in this account’s list. Import it again."
        case nil: break
        }
        switch error as? PGPEngineError {
        case .noSecretKey?: return "No usable secret key in that file (it may be expired, revoked or public only)."
        case .malformed?, .unsupported?: return "That file holds no key DreaMail can use."
        case .tooLarge?: return "That file is too large (at most 1 MB and 50 keys)."
        case .unavailable?: return "This version of DreaMail has no OpenPGP support."
        case .passphraseRequired?, .notIntegrityProtected?: return "That didn’t work."
        case .keysUnavailable?: return "Your keys can’t be read right now. Unlock your Mac and try again."
        case nil: return error.localizedDescription
        }
    }
}

/// What a key file holds, before anything is stored: every key with its
/// fingerprint, all its user IDs (none verified) and its validity, and the
/// addresses another stored key already claims.
private struct PGPImportReviewSheet: View {
    let pending: PGPKeySettings.PendingImport
    let onImport: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pending.kind == .secretKeys ? "Import your secret key?" : "Import these keys?")
                .font(.headline)
            Text("Into \(pending.accountId)")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.openPGP.review.account")
            Text("A key can name any address. Import it only if you got it from its owner, and compare the fingerprint with them.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(pending.keys, id: \.key) { key in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(PGPDisplay.grouped(key.key.fingerprint))
                                .font(.system(size: 12).monospaced())
                                .textSelection(.enabled)
                            ForEach(key.userIDs, id: \.self) { Text(PGPDisplay.safeUserID($0)).font(.system(size: 12)) }
                            if key.userIDs.isEmpty {
                                Text("No user ID").font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            Text(PGPKeySettings.validityText(key))
                                .font(.system(size: 11))
                                .foregroundStyle(key.validity == .valid ? Color.secondary : Color.orange)
                            if let algorithm = PGPKeyAlgorithms.text(for: key) {
                                Text(algorithm)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("settings.openPGP.review.algorithm")
                            }
                            if let notice = pending.outboundNotices[key.key] {
                                Label(notice, systemImage: "info.circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("settings.openPGP.review.notice")
                            }
                            if let addresses = pending.signsFrom[key.key] {
                                Label("Signs mail from: \(addresses.joined(separator: ", "))",
                                      systemImage: "checkmark.seal")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("settings.openPGP.review.signsFrom")
                            }
                            if let clash = pending.claimedElsewhere[key.key] {
                                Label("Another of your keys already claims \(clash.joined(separator: ", ")).",
                                      systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.orange)
                            }
                        }
                        .accessibilityIdentifier("settings.openPGP.review.key")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Import", action: onImport)
                    .accessibilityIdentifier("settings.openPGP.review.import")
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// Generate key…: the sending address, a name, and a passphrase typed
/// twice; then the backup, the secret key and the revocation certificate,
/// each to a file the user picks. The key is kept only once both are saved;
/// cancelling at any step keeps nothing. The passphrase leaves the text
/// fields as soon as generation starts and is never stored or logged.
@MainActor
private struct PGPKeyGenerationSheet: View {
    @Environment(MailStore.self) private var store
    let accountId: String
    let identities: [SendIdentity]
    /// Address → the key it uses now.
    let existing: [String: PGPKeyReference]
    let onClose: () -> Void

    @State private var address = ""
    @State private var name = ""
    @State private var passphrase = ""
    @State private var confirmation = ""
    /// The key types the library offers, as it lists them; nil until it
    /// has answered.
    @State private var profiles: [PGPKeyProfile]?
    @State private var profile: PGPKeyProfile = .modern
    @State private var working = false
    @State private var error: String?
    /// The key made, held only until it is kept or discarded.
    @State private var generated: PGPGeneratedKey?
    @State private var backup = PGPKeyBackup()
    @State private var task: Task<Void, Never>?

    /// The account's sending addresses, primary first as Gmail lists them;
    /// the account's own address when none are known yet.
    private var addresses: [String] {
        PGPIdentityTable.sendingAddresses(identities, accountId: accountId)
    }

    private var problem: PGPKeyGeneration.PassphraseProblem? {
        PGPKeyGeneration.problem(passphrase: passphrase, confirmation: confirmation)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let generated { backupStep(generated) } else { form }
            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(.red)
                    .accessibilityIdentifier("settings.openPGP.generate.error")
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(working)
        .onAppear {
            guard address.isEmpty else { return }
            address = addresses.first ?? ""
            name = displayName(for: address)
        }
        .onChange(of: address) { name = displayName(for: address) }
        .task {
            let offered = await store.openPGP.keyProfiles(accountId: accountId)
            profile = PGPKeyProfile.initialChoice(in: offered) ?? .modern
            profiles = offered
        }
        .onDisappear(perform: discard)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Generate an OpenPGP key").font(.headline)
            if addresses.count > 1 {
                Picker("Address", selection: $address) {
                    ForEach(addresses, id: \.self) { Text($0).tag($0) }
                }
                .accessibilityIdentifier("settings.openPGP.generate.address")
            } else {
                LabeledContent("Address", value: address)
            }
            TextField("Name", text: $name)
                .accessibilityIdentifier("settings.openPGP.generate.name")
            // Only what the library says it can make.
            if let profiles, profiles.count > 1 {
                Picker("Key type", selection: $profile) {
                    ForEach(profiles, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("settings.openPGP.generate.profile")
            } else if let only = profiles?.first {
                LabeledContent("Key type", value: only.title)
            } else if profiles != nil {
                Text("DreaMail can’t make keys right now. Try again later.")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            SecureField("Passphrase", text: $passphrase)
                .accessibilityIdentifier("settings.openPGP.generate.passphrase")
            SecureField("Confirm passphrase", text: $confirmation)
                .accessibilityIdentifier("settings.openPGP.generate.confirmation")
            if let hint = passphraseHint {
                Text(hint).font(.system(size: 11)).foregroundStyle(.orange)
            }
            Text("The passphrase protects the key on this Mac and in its backup. DreaMail can’t recover it if you forget it.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if let current = existing[address] {
                Text("The new key replaces \(PGPDisplay.grouped(current.fingerprint)) as the key for \(address). That key stays, to read mail encrypted to it.")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            HStack {
                if working {
                    ProgressView().controlSize(.small)
                    Text("Generating…").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Generate", action: generate)
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || problem != nil || address.isEmpty || !offers(profile))
                    .accessibilityIdentifier("settings.openPGP.generate.start")
            }
        }
    }

    private func offers(_ profile: PGPKeyProfile) -> Bool {
        profiles?.contains(profile) ?? false
    }

    private var passphraseHint: String? {
        switch problem {
        case .tooShort? where !passphrase.isEmpty:
            return "Use at least \(PGPKeyGeneration.minimumPassphraseLength) characters."
        case .mismatch? where !confirmation.isEmpty:
            return "The two passphrases don’t match."
        default:
            return nil
        }
    }

    private func backupStep(_ key: PGPGeneratedKey) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Back up your new key").font(.headline)
            Text(PGPDisplay.grouped(key.summary.key.fingerprint))
                .font(.system(size: 12).monospaced())
                .textSelection(.enabled)
            if let algorithm = PGPKeyAlgorithms.text(for: key.summary) {
                Text(algorithm).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text("DreaMail keeps the key only once both files are saved: it can’t export the secret key later. Keep them somewhere safe, away from this Mac. The secret key stays under your passphrase. The revocation certificate lets you revoke the key if it is lost or someone else gets it; DreaMail doesn’t keep it. Cancel keeps nothing; delete any file you saved.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            backupRow("Save secret key…", saved: backup.secretKeySaved, id: "secretKey") { save(.secretKey, of: key) }
            backupRow("Save revocation certificate…", saved: backup.revocationSaved, id: "revocation") {
                save(.revocation, of: key)
            }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(working)
                Button("Done") { finish(key) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || !backup.isComplete)
                    .accessibilityIdentifier("settings.openPGP.generate.done")
            }
        }
    }

    private func backupRow(_ title: String, saved: Bool, id: String, action: @escaping () -> Void) -> some View {
        HStack {
            Button(title, action: action)
                .disabled(working)
                .accessibilityIdentifier("settings.openPGP.generate.save.\(id)")
            if saved {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Saved")
            }
        }
    }

    private func displayName(for address: String) -> String {
        identities.first { PGPIdentityTable.normalized($0.email) == address }?.displayName ?? ""
    }

    private func generate() {
        guard problem == nil, !working, offers(profile) else { return }
        let typed = passphrase
        passphrase = ""
        confirmation = ""
        let account = accountId, chosen = address, typedName = name, chosenProfile = profile
        working = true
        error = nil
        task = Task { @MainActor in
            // Best effort, as `PGPPassphrases.wipe`: these bytes are zeroed
            // once the library has them; the text fields' `String`s, the
            // `@State` copies, `typed` and the secure field's own buffer
            // cannot be zeroed from Swift and go when they are released.
            var secret = Data(typed.utf8)
            defer { secret.resetBytes(in: 0..<secret.count) }
            do {
                let key = try await store.openPGP.generateKey(accountId: account, name: typedName, address: chosen,
                                                              profile: chosenProfile, passphrase: secret)
                guard !Task.isCancelled else { return }
                backup = PGPKeyBackup()
                generated = key
            } catch {
                if !Task.isCancelled { self.error = Self.message(error) }
            }
            working = false
        }
    }

    private func save(_ part: PGPKeyBackup.Part, of key: PGPGeneratedKey) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = PGPKeyGeneration.backupFileName(address: address, part)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try backup.save(part, of: key, to: url)
            error = nil
        } catch {
            self.error = "That file couldn’t be saved. Choose another place or name."
        }
    }

    private func finish(_ key: PGPGeneratedKey) {
        guard !working else { return }
        // A file deleted, replaced or overwritten since it was saved must be
        // saved again; its checkmark goes.
        backup.recheck(of: key)
        guard backup.isComplete else {
            error = Self.backupChanged
            return
        }
        working = true
        let account = accountId, chosen = address, saved = backup
        Task { @MainActor in
            do {
                try await store.openPGP.keep(key, backup: saved, accountId: account, address: chosen)
                discard()
                onClose()
            } catch is KeychainError {
                // The backup is saved: Done can be tried again.
                self.error = "The key couldn’t be stored in the Keychain, so it wasn’t kept. Unlock your Mac and try again."
            } catch PGPKeyGenerationError.backupMissing {
                backup.recheck(of: key)
                self.error = Self.backupChanged
            } catch {
                self.error = "The key couldn’t be stored, so it wasn’t kept. Try again."
            }
            working = false
        }
    }

    private func cancel() {
        task?.cancel()
        discard()
        onClose()
    }

    /// Drops the key made and empties the passphrase fields; nothing of the
    /// key was stored. Dropping is not zeroing: the key's bytes and the
    /// typed `String`s stay in memory until Swift reuses it.
    private func discard() {
        task?.cancel()
        task = nil
        generated = nil
        backup = PGPKeyBackup()
        passphrase = ""
        confirmation = ""
        working = false
    }

    static let backupChanged = "A backup file was changed or removed after it was saved. Save it again."

    static func message(_ error: Error) -> String {
        switch error as? PGPOutboundError {
        case .unavailable?: return "This version of DreaMail has no OpenPGP support."
        case .passphraseRequired?, .badPassphrase?: return "Choose a passphrase for the key."
        case .invalidOptions?: return "DreaMail can’t make a key for that name and address. Check the name."
        default: return "DreaMail couldn’t make the key. Nothing was stored. Try again."
        }
    }
}
