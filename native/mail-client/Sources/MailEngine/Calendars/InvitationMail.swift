import Foundation
import MailContent
import MailDomain

/// Reads invitations for `InvitationCalendar` without opening their messages.
extension MailboxWorker {
  /// What these senders, in lowercase, sent to the Inbox since the time of each, oldest first.
  func inboxMail(from senders: [String: String]) -> [InboxMessage] {
    guard let published, !latest.cacheOnly else { return [] }
    return published.projected.filter { message in
      message.draft != true
        && senders[message.address.lowercased()].map { message.receivedAt >= $0 } == true
    }.sorted { $0.receivedAt < $1.receivedAt }
  }

  func isJunk(_ message: InboxMessage) -> Bool {
    if let imap = published?.imap {
      return imap.mailboxes.contains { mailbox in
        imap.folders.contains {
          $0.name.utf8.elementsEqual(mailbox.name.utf8) && $0.roles.contains("junk")
        } && mailbox.cache.messages.contains { $0.id == message.id }
      }
    }
    return message.inView("SPAM")
  }

  /// Nil when the message has no invitation that can be read, or has several senders. Asks the mail
  /// provider, never Unwired's server, which must not learn of single messages.
  func invitation(in message: InboxMessage) async throws -> Invitation? {
    if graph == nil,
      let copy = try? await CachedBody.read(mailbox, id: message.id, readOnly: true),
      copy.calendar != nil || copy.attachments != nil
    {
      guard copy.headers?.severalSenders != true else { return nil }
      return try? copy.calendar.map(Invitation.init)
    }
    let calendar = try await BodyReads.shared.load(scope) { try await self.calendar(of: message) }
    return try? calendar.map(Invitation.init)
  }

  private func calendar(of message: InboxMessage) async throws -> String? {
    if let graph {
      guard GraphReader.valid(message.id) else { throw MailboxFailure.invalidated }
      return try await graph.calendar(message.id)
    }
    guard let imap = published?.imap else {
      try checkGmailLimit(automatic: true)
      return try await gmailRead { try await $0.calendar(message) }
    }
    guard let store = mailbox as? any IMAPBodyStore,
      let item = imap.mailboxes.lazy.flatMap(\.cache.messages).first(where: {
        $0.id == message.id
      })
    else { throw MailboxFailure.unavailable }
    let id = IMAPMessageID(
      scope: scope, folder: item.folder, uidValidity: item.uidValidity, uid: item.uid)
    let source = try await MessageReader.read(id, from: store.source())
    return try? source.calendar()
  }
}

extension ActionHeaders {
  /// Whether From is repeated or names more than one sender. A message that Microsoft delivered
  /// within one organization can have no headers at all.
  var severalSenders: Bool {
    from.map(GmailReader.namesSeveral)
      ?? (correspondence?.keys.contains { $0 != "message-id" } == true)
  }
}
