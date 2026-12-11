import SwiftUI

/// The Drive files of a message some recipients cannot open, found at Send.
struct DriveSharePrompt: Identifiable {
    let id = UUID()
    /// Each file with the recipients its sharing does not reach.
    let lacking: [(file: DriveFile, recipients: [String])]
    let accountId: String
    /// The Bcc addresses (lowercased): sharing shows them in the file's access list.
    var bcc: Set<String> = []
}

/// Gmail's dialog before sending Drive links to people without access
/// (DEC-210): the files and recipients, then share with them (Viewer,
/// Commenter or Editor) or don't give access. Sharing changes only on
/// "Share & send"; Google sends no e-mail of its own.
struct DriveShareSheet: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let prompt: DriveSharePrompt
    /// Called once the choice is made and done; the message goes when the
    /// sheet is gone.
    let onSend: () -> Void

    @State private var share = true
    @State private var role: DriveShareRole = .reader
    @State private var working = false
    @State private var failure: String?

    private var recipients: [String] {
        var seen = Set<String>()
        return prompt.lacking.flatMap(\.recipients).filter { seen.insert($0.lowercased()).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Some recipients don’t have access to these Drive files")
                .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(prompt.lacking, id: \.file.id) { item in
                    HStack(spacing: 8) {
                        DriveTypeIcon(file: item.file)
                        Text(item.file.name).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            Text("Recipients without access: " + recipients.joined(separator: ", "))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .lineLimit(3)
                .accessibilityIdentifier("driveShareRecipients")
            if recipients.contains(where: { prompt.bcc.contains($0.lowercased()) }) {
                Text("Sharing shows Bcc recipients in the file’s access list.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Picker("", selection: $share) {
                HStack(spacing: 8) {
                    Text("Share with recipients as")
                    Picker("Role", selection: $role) {
                        ForEach(DriveShareRole.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(!share)
                    .accessibilityIdentifier("driveShareRole")
                }
                .tag(true)
                Text("Don’t give access").tag(false)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityIdentifier("driveShareChoice")
            if let failure {
                Text(failure).font(.system(size: 12)).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(share ? "Share & send" : "Send") { confirm() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working)
                    .accessibilityIdentifier("driveShareConfirm")
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func confirm() {
        guard share else {
            onSend()
            dismiss()
            return
        }
        working = true
        failure = nil
        Task { @MainActor in
            var done: [String] = []
            do {
                let client = store.driveClient(accountId: prompt.accountId)
                for item in prompt.lacking {
                    for email in item.recipients {
                        try await client.share(fileId: item.file.id, email: email, role: role)
                        done.append("\(item.file.name) with \(email)")
                    }
                }
                onSend()
                dismiss()
            } catch {
                working = false
                failure = MailStore.driveMessage(for: error)
                    + (done.isEmpty ? "" : " Already shared: " + done.joined(separator: "; ") + ".")
            }
        }
    }
}
