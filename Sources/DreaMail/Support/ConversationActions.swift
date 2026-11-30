import Foundation

/// Gmail's mute, importance and "move to" on a whole conversation: the
/// local change, the Gmail change and the undo. Pure, like `ThreadUndo`,
/// so the round trip is tested against the database.
///
/// All of them are label edits on the thread (`threads.modify`):
/// - Mute is on this Mac only (`MutedThreads`): the Gmail API has no usable
///   mute, so Gmail only gets the archive (`INBOX` removed) and the thread
///   row records `mutedAt`. Unmute clears `mutedAt` and sends nothing: as in
///   Gmail, the conversation does not come back to the inbox.
/// - Important / not important add or remove `IMPORTANT`.
/// - Move to adds the label and removes `INBOX`, plus the place the move
///   leaves: the label of the label view it runs in, or `TRASH` from Trash
///   (`MoveSource`).
///
/// The undo is a label edit too, built from the pre-action snapshot, so it
/// gives back exactly what the action took (INBOX only when the thread had
/// it, the label only when it was new).
enum ConversationAction: Equatable {
    case mute
    case unmute
    case markImportant
    case markNotImportant
    /// `alsoRemove`: what the move leaves besides INBOX (`MoveSource`).
    case moveTo(labelId: String, alsoRemove: [String] = [])

    static let inboxLabel = "INBOX"
    static let importantLabel = "IMPORTANT"

    private var labelEdit: (add: [String], remove: [String]) {
        switch self {
        case .mute: return ([], ["INBOX"])
        case .unmute: return ([], [])
        case .markImportant: return ([Self.importantLabel], [])
        case .markNotImportant: return ([], [Self.importantLabel])
        case .moveTo(let labelId, let alsoRemove):
            // Moving to the Inbox itself (Gmail's "Move to Inbox") adds INBOX
            // and leaves only what the place it leaves asks for.
            return ([labelId], (["INBOX"] + alsoRemove.filter { $0 != "INBOX" })
                .filter { $0 != labelId })
        }
    }

    /// The Gmail side of the action.
    var remote: RemoteThreadChange {
        let edit = labelEdit
        return .modify(add: edit.add, remove: edit.remove)
    }

    /// The local side: labels and the denormalized flags together.
    func apply(_ t: inout MailThread, now: Date = Date()) {
        Self.applyLabels(remote, &t)
        switch self {
        case .mute: t.mutedAt = t.mutedAt ?? now
        case .unmute: t.mutedAt = nil
        default: break
        }
        if labelEdit.add.contains(Self.inboxLabel) {
            // Back in the Inbox means awake: a conversation snoozed here
            // takes the unsnooze path (date cleared).
            if t.snoozeUntil != nil { ThreadUndo.unsnooze(&t) }
            // Gmail's "Move to inbox" on a muted conversation unmutes it.
            t.mutedAt = nil
        }
    }

    /// Gmail side of the undo for one thread, from its pre-action snapshot.
    /// Can be empty (moving a thread outside the inbox to a label it already
    /// had): the store never sends an empty modify.
    func undoRemote(original: MailThread) -> RemoteThreadChange {
        let edit = labelEdit
        let had = Set(original.labels)
            .union(original.inInbox ? ["INBOX"] : [])
            .union(original.isStarred ? ["STARRED"] : [])
        return .modify(add: edit.remove.filter { had.contains($0) },
                       remove: edit.add.filter { !had.contains($0) })
    }

    /// Local undo; `t` is the post-action copy (the diff base of the write).
    /// Mute and unmute give back the mute; a move to the Inbox also gives
    /// back the snooze it ended (the date is local only, Gmail has none) and
    /// the mute.
    func restore(original: MailThread, _ t: inout MailThread) {
        Self.applyLabels(undoRemote(original: original), &t)
        if self == .mute || self == .unmute || labelEdit.add.contains(Self.inboxLabel) {
            t.mutedAt = original.mutedAt
        }
        if labelEdit.add.contains(Self.inboxLabel), !original.inInbox {
            t.snoozeUntil = original.snoozeUntil
        }
    }

    /// Bulk undo: one group per distinct undo change, because one bulk
    /// mutation carries one Gmail change. `acted` are the post-action copies,
    /// `originals` the pre-action snapshots; list order is kept per group.
    func undoGroups(acted: [MailThread], originals: [MailThread])
        -> [(change: RemoteThreadChange, threads: [MailThread])] {
        let byId = Dictionary(originals.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var groups: [(change: RemoteThreadChange, threads: [MailThread])] = []
        for thread in acted {
            guard let original = byId[thread.id] else { continue }
            let change = undoRemote(original: original)
            if let i = groups.firstIndex(where: { $0.change == change }) {
                groups[i].threads.append(thread)
            } else {
                groups.append((change, [thread]))
            }
        }
        return groups
    }

    private static func applyLabels(_ change: RemoteThreadChange, _ t: inout MailThread) {
        t.applyLabelMutation(add: Set(change.addLabels), remove: Set(change.removeLabels))
    }

    // MARK: - Toggles (one key, as Gmail's `m` and `!`)

    /// `m`: mute, or unmute a conversation that is already muted. Over a
    /// multi-select: mute all unless every one is muted.
    static func muteToggle(for threads: [MailThread]) -> ConversationAction {
        threads.allSatisfy(\.isMuted) && !threads.isEmpty ? .unmute : .mute
    }
}

/// What Gmail's "Move to" leaves, by the list it runs in: a label view
/// leaves that label, Trash leaves the trash, the inbox and every other list
/// only the inbox. There is no Spam list in the app; a spam conversation
/// found by a search keeps SPAM (moving it out of spam is "Not spam", `!`).
enum MoveSource {
    static func alsoRemove(labelViewId: String?, inTrashView: Bool) -> [String] {
        if inTrashView { return ["TRASH"] }
        return labelViewId.map { [$0] } ?? []
    }
}

/// A conversation action over the targets a key or menu picked, split by
/// account (labels belong to one account) and paired with its undo. Pure:
/// `MailStore` writes `acted` through `mutateThread(s)` and the undo groups
/// through `mutateThreads`; tests run the same plan against a database.
struct ConversationActionRun {
    let action: ConversationAction
    /// Pre-action snapshots that the action applies to.
    let targets: [MailThread]
    /// Post-action copies, in `targets` order.
    let acted: [MailThread]
    /// Targets left alone because they belong to another account.
    let skipped: [MailThread]

    /// - Parameter account: only threads of this account are acted on (a
    ///   label id means nothing in another account); nil acts on all.
    init(_ action: ConversationAction, targets all: [MailThread], account: String? = nil) {
        self.action = action
        targets = all.filter { account == nil || $0.accountId == account }
        skipped = all.filter { account != nil && $0.accountId != account }
        acted = targets.map { t in var c = t; action.apply(&c); return c }
    }

    var undoGroups: [(change: RemoteThreadChange, threads: [MailThread])] {
        action.undoGroups(acted: acted, originals: targets)
    }

    /// The local undo of one acted thread (its diff base is the post-action
    /// copy): labels and the mute back as they were before the action.
    func restore(_ t: inout MailThread) {
        guard let original = targets.first(where: { $0.id == t.id }) else { return }
        action.restore(original: original, &t)
    }
}

extension MailThread {
    /// Muted on this Mac (`MutedThreads`); Gmail's own mute is not readable.
    var isMuted: Bool { mutedAt != nil }
    var isImportant: Bool { labels.contains(ConversationAction.importantLabel) }
}
