import Foundation
import MailContent
import MailDomain

/// One confirmed export reads only the mailboxes selected in this account.
/// A mailbox change during the read invalidates the entire staged snapshot.
public enum CachedMailExport {
  private struct Manifest: Encodable {
    let format = "EML"
    let content = "Cached plain text or message preview. Attachments and remote content are excluded."
    var mailboxes = [Mailbox]()
  }

  fileprivate struct Mailbox: Encodable {
    let address: String
    let directory: String
    var messages = 0
    var previewsOnly = [Int]()
  }

  public static func write(account: MailboxScope.Account,
    mailboxes: [MailboxWorker], to destination: any MailExportDestination
  ) async throws {
    guard !mailboxes.isEmpty, mailboxes.allSatisfy({ $0.scope.account == account }),
      Set(mailboxes.map { $0.scope.connection.id }).count == mailboxes.count
    else { throw MailboxFailure.invalidated }
    var manifest = Manifest()
    var snapshots = [(any MailExportSource, MailboxRevision)]()
    for (index, item) in mailboxes.enumerated() {
      try Task.checkCancellation()
      guard let source = item.mailbox as? any MailExportSource else { throw MailboxFailure.unavailable }
      let (record, revision) = try await item.exportCachedMail(number: index + 1, from: source, to: destination)
      manifest.mailboxes.append(record)
      snapshots.append((source, revision))
    }
    for (source, revision) in snapshots {
      guard try await source.exportSnapshot().snapshot.revision == revision else { throw MailboxFailure.conflict }
    }
    try Task.checkCancellation()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try destination.write(encoder.encode(manifest), as: .manifest)
  }
}

extension MailboxWorker {
  fileprivate func exportCachedMail(number: Int, from source: any MailExportSource, to destination: any MailExportDestination)
    async throws -> (CachedMailExport.Mailbox, MailboxRevision)
  {
    let (address, base) = try await source.exportSnapshot()
    guard !address.isEmpty, address.rangeOfCharacter(from: .controlCharacters) == nil,
      base.revision.scope == scope, scope.profile == nil || scope.profile == owner.profile,
      base.document != nil || base.revision.number == 0 else { throw MailboxFailure.invalidated }
    let state: InboxState
    if imap != nil {
      var local = try IMAPState.decode(base.document)
      local.pending = nil
      state = local.snapshot()
    } else {
      var local = try InboxState.decode(base.document, owner: owner, graph: graph != nil)
      local.pending = nil
      state = local
    }
    // The Pins route covers every saved folder, including those outside the unified Inbox.
    var coverage = MailboxProjection.Coverage(scope: scope)
    coverage.folders = state.route(.pins, roles: [], choices: imap?.transport.imapChoices ?? [:])
    coverage.measure(state)
    coverage.revealed = coverage.pages
    let rows = try await savedRows(state, window: UUID(), allFolders: true, scan: true, previous: nil,
      coverage: &coverage)
    guard coverage.failedFolders.isEmpty else { throw MailboxFailure.unavailable }
    var record = CachedMailExport.Mailbox(address: address, directory: "mailbox-\(number)")
    try destination.beginMailbox(number)
    for id in rows.keys.sorted() {
      try Task.checkCancellation()
      guard let message = rows[id]?.message else { continue }
      let body = CachedBody.decode(try await source.exportBody(id: id), id: id)
      func recipients(_ key: String) -> [Draft.Recipient] {
        guard let field = body?.headers?.correspondence?[key] else {
          return key == "to" ? (message.recipients ?? []).compactMap(Draft.Recipient.parse) : []
        }
        return Draft.Recipient.split(MIMEHeaders.unfolded(field)).compactMap(Draft.Recipient.parse)
      }
      let text = body.map { readerBody(html: $0.html, text: $0.text).plainText }
      let plain = text?.isEmpty == false ? text : nil
      record.messages += 1
      if plain == nil { record.previewsOnly.append(record.messages) }
      let bytes = try savedMessage(message, plainText: plain, to: recipients("to"), cc: recipients("cc"))
      try destination.write(bytes, as: .message(mailbox: number, number: record.messages))
    }
    return (record, base.revision)
  }
}
