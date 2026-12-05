import Foundation

extension MailStore {
    /// Gmail's quick reactions in the picker, in a fixed order: Gmail's
    /// help documents no ordering by recent use. The "+" after them opens
    /// the system's emoji picker for any other.
    static let quickReactions = ["👍", "❤️", "🎉", "😂", "😮", "🙏"]

    /// Reacts to `message` with `emoji` (DEC-133), as Gmail: shown at once
    /// with Undo, and sent once the undo-send window ends. The caller has
    /// checked `EmailReaction.unavailable`. A reaction cannot be taken back
    /// after that, as in Gmail. Not sent in the demo inbox.
    func addReaction(_ emoji: String, to message: Message) {
        guard EmailReaction.isSingleEmoji(emoji) else { return }
        guard !demoMode else {
            showNotice("Sending is disabled in the demo inbox")
            return
        }
        // As a reply in Gmail: from the address the message reached.
        let own = ownAddresses(ofAccount: message.accountId)
        let from = fromHeader(accountId: message.accountId,
                              fromEmail: DeliveredAddress.replyFromEmail(for: message, ownEmails: own) ?? "")
        // One reaction per emoji: one already waiting is not sent twice.
        if localReactions[message.id]?.contains(where: { $0.emoji == emoji }) == true { return }
        let local = EmailReaction.Reaction(messageId: "local:\(UUID().uuidString)", emoji: emoji,
                                           fromHeader: from, date: Date(), isOwn: true)
        localReactions[message.id, default: []].append(local)
        let undoId = offerUndo("Reaction sent") { [weak self] in
            self?.dropLocalReaction(local, of: message.id)
        }
        let raw = EmailReaction.outgoing(emoji: emoji, reactingTo: message, from: from,
                                         accountId: message.accountId, ownAddresses: own,
                                         messageId: MIMEBuilder.makeMessageID())
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.undoSendWindow))
            guard let self,
                  self.localReactions[message.id]?.contains(local) == true else { return }
            // Sent from here on: its Undo goes, whatever the toast's own timer.
            if self.triageUndo?.id == undoId {
                self.triageUndo = nil
                self.undoTimer?.invalidate()
                self.undoTimer = nil
            }
            await self.deliverReaction(raw, local: local, to: message)
        }
    }

    /// The addresses of one mailbox: its own and its send-as aliases. A
    /// reaction is about this account only: another linked account is just
    /// another person to it.
    func ownAddresses(ofAccount accountId: String) -> Set<String> {
        Set([accountId.lowercased()] + sendIdentities
            .filter { $0.accountId.caseInsensitiveCompare(accountId) == .orderedSame }
            .map { $0.email.lowercased() })
    }

    private func deliverReaction(_ raw: Data, local: EmailReaction.Reaction, to message: Message) async {
        let threadId = SendThreading.apiThreadId(localThreadId: message.threadId,
                                                 apiAccountId: message.accountId)
        do {
            try await client(for: message.accountId).send(raw: raw, threadId: threadId)
        } catch {
            dropLocalReaction(local, of: message.id)
            lastError = "Reaction not sent: \(error.localizedDescription)"
            return
        }
        await sync(accountId: message.accountId)
    }

    private func dropLocalReaction(_ reaction: EmailReaction.Reaction, of messageId: String) {
        localReactions[messageId]?.removeAll { $0 == reaction }
        if localReactions[messageId]?.isEmpty == true { localReactions[messageId] = nil }
    }
}
