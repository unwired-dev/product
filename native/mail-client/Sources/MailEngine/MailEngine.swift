import Foundation
import MailContent
import MailDomain

private struct CachedBody: Decodable {
  struct Image: Decodable {
    let contentId, mimeType, data: String
    let width, height: Int
  }
  struct Images: Decodable { let admitted: [Image] }
  let version: Int
  let id: String
  let text, html: String?
  let excluded: Bool?
  let images: Images?

  func presentation() -> ReaderBody {
    let admitted = images?.admitted ?? []
    var budget = ImageBudget()
    return readerBody(html: html, text: text) { id in
      guard admitted.count <= 20, let candidate = admitted.first(where: { $0.contentId == id }),
        candidate.data.utf8.count <= 4 * ((5 * 1024 * 1024 + 2) / 3),
        let bytes = Data(base64Encoded: candidate.data),
        let image = budget.admit(bytes, declared: candidate.mimeType),
        image.width == candidate.width, image.height == candidate.height
      else { return nil }
      return image
    }
  }
}

extension MailboxWorker {
  public func reader(_ row: Row, in inbox: Inbox) async throws -> ReaderBody {
    try await content(row, in: inbox).0
  }

  private func content(_ row: Row, in inbox: Inbox) async throws -> (ReaderBody, [ReceivedAttachment], MailboxFailure?) {
    try validate(row, in: inbox)
    if let graph {
      let base = try await mailbox.read()
      try validate(row, in: inbox)
      guard GraphReader.valid(row.message.id), base.revision.scope == scope,
        row.searchRevision == nil || row.searchRevision == base.revision.number else { throw MailboxFailure.invalidated }
      if !base.cacheOnly {
        do {
          let result = try await graph.body(row.message.id, revision: base.revision)
          guard try await mailbox.read().revision == base.revision else { throw MailboxFailure.conflict }
          try validate(row, in: inbox)
          return result
        } catch MailboxFailure.unavailable { }
      }
    }
    guard let store = mailbox as? any CachedBodyStore,
      let source = try await reads.body(store, id: row.message.id),
      source.utf8.count <= 40 * 1024 * 1024,
      let body = try? JSONDecoder().decode(CachedBody.self, from: Data(source.utf8)),
      body.version == 2, body.id == row.message.id, body.excluded != true
    else { throw MailboxFailure.unavailable }
    try Task.checkCancellation()
    try validate(row, in: inbox)
    let result = body.presentation()
    try Task.checkCancellation()
    return (result, [], nil)
  }

  public func presentation(
    _ row: Row, in inbox: Inbox, transfer: @escaping @Sendable () -> any RemoteImages
  ) async throws -> MessageReader {
    let (body, files, failure) = try await content(row, in: inbox)
    try validate(row, in: inbox)
    let downloads = graph.map { graph in
      MessageReader.Downloads(store: graph.transport) { try await graph.download($0, message: row.message.id) }
    }
    return MessageReader(body: body, sender: row.message.address, attachments: files,
      attachmentFailure: failure, downloads: downloads, transfer: transfer) {
      try await self.validate(row, in: inbox)
    }
  }
}
