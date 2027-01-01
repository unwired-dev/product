import Foundation
import MailDomain

/// The files of a mailbox, and the messages of an IMAP mailbox. A reader can be the first to find
/// there that this device has no access, and then drops the texts that searches keep.
struct CheckedSource<Base: AttachmentStore>: AttachmentExport {
  let base: Base
  let texts: MailboxWorker.SavedTexts

  private func checked<Value>(
    _ work: () async throws(MailboxFailure) -> Value
  ) async throws(MailboxFailure) -> Value {
    do { return try await work() } catch {
      texts.forget(after: error)
      throw error
    }
  }

  func save(name: String, bytes: Data, message: String, protecting: Set<String>)
    async throws(MailboxFailure) -> String
  {
    try await checked { () async throws(MailboxFailure) -> String in
      try await base.save(name: name, bytes: bytes, message: message, protecting: protecting)
    }
  }

  func discard(_ file: String) async throws(MailboxFailure) {
    try await checked { () async throws(MailboxFailure) in try await base.discard(file) }
  }

  func exportURL(_ file: String) async throws -> URL {
    guard let base = base as? any AttachmentExport else { throw MailboxFailure.unavailable }
    return try await texts.forgettingOnceLocked { try await base.exportURL(file) }
  }
}

extension CheckedSource: MessageSource where Base: MessageSource {
  var scope: MailboxScope { base.scope }

  func validate() async throws(MailboxFailure) {
    try await checked { () async throws(MailboxFailure) in try await base.validate() }
  }

  func read(_ message: IMAPMessageID) async throws(MailboxFailure) -> MIMEInput {
    try await checked { () async throws(MailboxFailure) -> MIMEInput in
      try await base.read(message)
    }
  }
}

extension MailboxWorker {
  func checked(_ store: some AttachmentStore) -> any AttachmentStore {
    CheckedSource(base: store, texts: savedTexts)
  }

  func invitationHistory() async throws -> (MailboxDocument, [InvitationRecord]) {
    try await forgettingTextsOnceLocked { try await mailbox.invitationHistory() }
  }

  func source(from store: any IMAPBodyStore) async throws -> any MessageSource {
    func checked(_ source: some MessageSource) -> any MessageSource {
      CheckedSource(base: source, texts: savedTexts)
    }
    let source = try await forgettingTextsOnceLocked { try await store.source() }
    return checked(source)
  }
}
