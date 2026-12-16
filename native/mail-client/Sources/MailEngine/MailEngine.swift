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

  static func read(_ mailbox: any MailboxStore, id: String, readOnly: Bool) async throws -> CachedBody? {
    guard let store = mailbox as? any CachedBodyStore,
      let source = try await store.body(id: id, readOnly: readOnly),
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

struct BodyAdmission: Sendable {
  let revision: MailboxRevision
  let inbox: [InboxMessage]
  let now: Int64

  func save(_ body: CachedBody, in store: any WritableBodyStore) async throws {
    // Match message-body.ts recentWorkingSet. The cached Inbox is capped at 200 rows.
    let end = Date(timeIntervalSince1970: Double(now) / 1000)
    let recent = end.addingTimeInterval(-30 * 86400)...end
    let protectedIDs = inbox.prefix(200).compactMap { row -> String? in
      guard let date = try? Date.ISO8601FormatStyle().parse(row.receivedAt), recent.contains(date) else { return nil }
      return row.id
    }
    let data = try JSONEncoder().encode(body)
    try Task.checkCancellation()
    do {
      try await store.cache(String(decoding: data, as: UTF8.self), id: body.id,
        protectedIDs: protectedIDs, revision: revision)
    } catch MailboxFailure.conflict { } // Each window revalidates the row before presentation.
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
    try await reads.body(.cache(id, readOnly: readOnly), scope: scope) { [mailbox] in
      try await CachedBody.read(mailbox, id: id, readOnly: readOnly)
    }
  }

  private func content(_ row: Row, in inbox: Inbox) async throws -> (ReaderBody, [ReceivedAttachment], MailboxFailure?) {
    try validate(row, in: inbox)
    let id = row.message.id
    guard graph == nil || GraphReader.valid(id) else { throw MailboxFailure.invalidated }
    if graph == nil, imap == nil, let revision = row.searchRevision {
      let access = try await bodyAccess(row, in: inbox)
      let message = row.message
      let key = ReadScheduler.BodyKey.gmail(id: id, thread: message.threadId,
        receivedAt: message.receivedAt, revision: revision, cacheOnly: access.cacheOnly)
      // No window owns the shared task. Each subscriber validates its own handle on return.
      let body = try await reads.body(key, scope: scope) { [mailbox, reads] in
        if let cached = try await CachedBody.read(mailbox, id: id, readOnly: false) { return cached }
        try Task.checkCancellation()
        guard !access.cacheOnly, let transport = mailbox as? any GmailTransport else { throw MailboxFailure.unavailable }
        let body = try await GmailReader(transport: transport, reads: reads).body(message)
        if let admission = access.admission, let store = mailbox as? any WritableBodyStore {
          try await admission.save(body, in: store)
        }
        return body
      }
      try Task.checkCancellation()
      guard let body, try await bodyAccess(row, in: inbox).cacheOnly == access.cacheOnly
      else { throw MailboxFailure.invalidated }
      return (body.presentation().body, [], nil)
    }
    let cached = try await cachedBody(id)
    try Task.checkCancellation()
    try validate(row, in: inbox)
    let saved = cached?.presentation()
    try Task.checkCancellation()
    guard let graph else {
      guard let saved else { throw MailboxFailure.unavailable }
      return (saved.body, [], nil)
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
        try await graph.body(id, admission: access.admission)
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
