import SwiftUI

/// The account's identity, at the top of its box in Settings → Accounts:
/// the label (only you see it), the "Send as" name (recipients see it) and
/// the label color. All local except "Send as", which goes out in From.
/// Changes apply at once; text is committed on Return or when the field
/// loses focus, never per keystroke.
struct AccountIdentitySettings: View {
    @Environment(MailStore.self) private var store
    let account: Account
    @State private var label: String
    @State private var senderName: String
    @FocusState private var focus: Field?
    private enum Field { case label, sender }

    /// The fields start with the account's values: an `onAppear` load could
    /// run after the first keystrokes and put the old label back.
    init(account: Account) {
        self.account = account
        _label = State(initialValue: account.displayName)
        _senderName = State(initialValue: account.senderName)
    }

    var body: some View {
        TextField("Label (only you see this)", text: $label, prompt: Text("e.g. Personal"))
            .focused($focus, equals: .label)
            .accessibilityIdentifier("accountLabel.\(account.id)")
            .onSubmit(commit)
        TextField("Send as (recipients see this)", text: $senderName, prompt: Text("e.g. Jane Doe"))
            .focused($focus, equals: .sender)
            .accessibilityIdentifier("accountSenderName.\(account.id)")
            .onChange(of: account.displayName) { if focus != .label { reload() } }
            .onChange(of: account.senderName) { if focus != .sender { reload() } }
            .onSubmit(commit)
            .onChange(of: focus) { old, _ in if old != nil { commit() } }
            .onDisappear { commit(); PickedColor.closeSharedPanel() }
        colorRows
    }

    private func reload() {
        label = account.displayName
        senderName = account.senderName
    }

    private func commit() {
        if label != account.displayName { store.renameAccount(account.id, label: label) }
        if senderName != account.senderName { store.setSenderName(account.id, name: senderName) }
    }

    private func setColor(_ hex: String?) { store.setAccountLabelColor(account.id, hex: hex) }

    /// Label color: a preview of the ringed avatar and the system color
    /// picker, then the organizer's swatches for one-click choices and
    /// "Default". The ring always shows the color, so the rows are always
    /// enabled.
    @ViewBuilder
    private var colorRows: some View {
        let chosen = LabelRGB.normalizedHex(account.labelColor)
        let shownHex = AccountLabelColor.resolvedHex(stored: chosen, accountId: account.id)
        HStack {
            Text("Label color")
            Spacer()
            AccountAvatarView(name: AccountLabelColor.title(account), key: account.id, size: 35,
                              photo: store.accountPhotos[account.id],
                              ring: .init(storedHex: chosen, surface: .groupedForm))
                .accessibilityLabel("Label color preview")
                .accessibilityIdentifier("accountLabelColorPreview.\(account.id)")
            ColorPicker("Label color", selection: Binding(
                get: {
                    Color(nsColor: AccountLabelColor.nsColor(hex: chosen, accountId: account.id))
                },
                set: { color in
                    if let hex = PickedColor.pickedHex(color, shown: shownHex) { setColor(hex) }
                }
            ), supportsOpacity: false)
            .labelsHidden()
            .accessibilityLabel("Label color for \(account.id)")
            .accessibilityIdentifier("accountLabelColorPicker.\(account.id)")
        }
        HStack(spacing: 5) {
            ForEach(Color.labelPalette, id: \.hex) { swatch in
                ColorSwatch(name: swatch.name, hex: swatch.hex,
                            selected: chosen == LabelRGB.normalizedHex(swatch.hex),
                            accessibilityID: "accountLabelSwatch.\(account.id).\(swatch.name)") {
                    setColor(LabelRGB.normalizedHex(swatch.hex))
                }
            }
            Spacer(minLength: 4)
            Button("Default") { setColor(nil) }
                .controlSize(.small)
                .disabled(chosen == nil)
                .help("Use the account's default color")
                .accessibilityLabel("Default label color")
                .accessibilityIdentifier("accountLabelColorDefault.\(account.id)")
        }
    }
}
