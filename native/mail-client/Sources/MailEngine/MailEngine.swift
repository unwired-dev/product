import Foundation
import MailContent
import MailDomain

struct CachedBody: Codable {
  struct Image: Codable {
    let contentId, mimeType, data: String
    let width, height: Int
  }
  struct Images: Codable {
    var admitted = [Image]()
    var refused = [String]()
  }
  let version: Int
  let id: String
  let text, html: String?
  let excluded: Bool?
  let images: Images?
  let attachments: [ReceivedAttachment]?

  func presentation() -> (body: ReaderBody, complete: Bool) {
    let admitted = images?.admitted ?? []
    var budget = ImageBudget()
    var complete = attachments != nil
    let body = readerBody(html: html, text: text) { id in
      if images?.refused.contains(id) == true { return nil }
      guard admitted.count <= 20, let candidate = admitted.first(where: { $0.contentId == id }),
        candidate.data.utf8.count <= 4 * ((5 * 1024 * 1024 + 2) / 3),
        let bytes = Data(base64Encoded: candidate.data),
        let image = budget.admit(bytes, declared: candidate.mimeType),
        image.width == candidate.width, image.height == candidate.height
      else { complete = false; return nil }
      return image
    }
    return (body, complete)
  }
}

extension MailboxWorker {
  public func reader(_ row: Row, in inbox: Inbox) async throws -> ReaderBody {
    if imap != nil, let store = mailbox as? any IMAPBodyStore, try await !bodyAccess(row, in: inbox).cacheOnly {
      let id = try imapID(row, in: inbox)
      let source = try await store.source()
      let body = try await BodyReads.shared.load(scope) {
        try await MessageReader.read(id, from: source).presentation()
      }
      guard try await !bodyAccess(row, in: inbox).cacheOnly else { throw MailboxFailure.invalidated }
      return body
    }
    return try await content(row, in: inbox).0
  }

  func cachedBody(_ id: String, readOnly: Bool = false) async throws -> CachedBody? {
    guard let store = mailbox as? any CachedBodyStore,
      let source = try await reads.body(store, id: id, readOnly: readOnly),
      source.utf8.count <= 40 * 1024 * 1024,
      let body = try? JSONDecoder().decode(CachedBody.self, from: Data(source.utf8)),
      body.version == 2, body.id == id, body.excluded != true
    else { return nil }
    if let files = body.attachments {
      guard files.count <= 500, files.allSatisfy({
        $0.size >= 0 && $0.name == safeFilename($0.name) && $0.locator.wholeMatch(of: #/[0-9]+(\.[0-9]+)*/#) != nil
      }) else { return nil }
    }
    return body
  }

  private func content(_ row: Row, in inbox: Inbox) async throws -> (ReaderBody, [ReceivedAttachment], MailboxFailure?) {
    try validate(row, in: inbox)
    let id = row.message.id
    guard graph == nil || GraphReader.valid(id) else { throw MailboxFailure.invalidated }
    let cached = try await cachedBody(id)
    try Task.checkCancellation()
    try validate(row, in: inbox)
    let saved = cached?.presentation()
    try Task.checkCancellation()
    guard let graph else {
      if let saved { return (saved.body, [], nil) }
      guard imap == nil, row.searchRevision != nil else { throw MailboxFailure.unavailable }
      let access = try await bodyAccess(row, in: inbox)
      guard !access.cacheOnly else { throw MailboxFailure.unavailable }
      let reader = try gmail
      let body = try await BodyReads.shared.load(scope) { try await reader.body(row.message) }
      try Task.checkCancellation()
      let current = try await bodyAccess(row, in: inbox)
      guard !current.cacheOnly else { throw MailboxFailure.invalidated }
      if let revision = access.admission, revision == current.admission, let store = mailbox as? any WritableBodyStore {
        let data = try JSONEncoder().encode(body)
        do { try await store.cache(String(decoding: data, as: UTF8.self), id: id, revision: revision) }
        catch MailboxFailure.conflict { }
        guard try await !bodyAccess(row, in: inbox).cacheOnly else { throw MailboxFailure.invalidated }
      }
      return (body.presentation().body, [], nil)
    }
    let access = try await bodyAccess(row, in: inbox)
    // Older v2 descriptors have only the MIME path. Refresh them before
    // offering a download so a replacement at that path cannot be opened.
    let identified = cached?.attachments?.allSatisfy { GraphReader.valid($0.providerID ?? "") } == true
    let files = identified ? (cached?.attachments ?? []) : []
    let fallback = saved?.body
    let readable = fallback?.rich != nil || fallback?.plainText.isEmpty == false || !files.isEmpty
    if let fallback, readable, access.cacheOnly || identified && saved?.complete == true { return (fallback, files, nil) }
    guard !access.cacheOnly else { throw MailboxFailure.unavailable }
    do {
      let result = try await BodyReads.shared.load(scope) {
        try await graph.body(id, revision: access.admission)
      }
      guard try await !bodyAccess(row, in: inbox).cacheOnly else { throw MailboxFailure.invalidated }
      return result
    } catch let failure as MailboxFailure where failure == .unavailable || failure == .authorizationRequired {
      guard let fallback, readable else { throw failure }
      _ = try await bodyAccess(row, in: inbox)
      return (fallback, files, failure)
    }
  }

  public func presentation(
    _ row: Row, in inbox: Inbox, transfer: @escaping @Sendable () -> any RemoteImages
  ) async throws -> MessageReader {
    if imap != nil, let store = mailbox as? any IMAPBodyStore, try await !bodyAccess(row, in: inbox).cacheOnly {
      let id = try imapID(row, in: inbox)
      let source = try await store.source()
      return try await BodyReads.shared.load(scope) {
        try await MessageReader.open(id, from: source, transfer: transfer) {
          guard try await !self.bodyAccess(row, in: inbox).cacheOnly else { throw MailboxFailure.invalidated }
        }
      }
    }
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
