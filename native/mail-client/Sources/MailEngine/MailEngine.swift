import Foundation
import MailContent
import MailDomain

// A missing attachment inventory cannot be forwarded as a confirmed empty list.
typealias ReaderContent = (
  ReaderBody, [ReceivedAttachment]?, MailboxFailure?, String?, ActionHeaders?
)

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
  var attachments: [ReceivedAttachment]?
  var calendar: String?
  var headers: ActionHeaders?
  /// The files, while the invitation did not load. `attachments` is missing then, so that every
  /// client that shares this copy reads the message again.
  var listed: [ReceivedAttachment]?
  var files: [ReceivedAttachment]? { attachments ?? listed }
  /// Why the read that brought this copy stopped. It is not saved.
  var interruption: MailboxFailure?
  /// The read did not learn about an invitation, so `calendar` is an earlier one. It is not saved.
  var keepsCalendar = false

  private enum CodingKeys: CodingKey {
    case version, id, text, html, excluded, images, attachments, calendar, headers, listed
  }

  static func read(_ mailbox: any MailboxStore, id: String, readOnly: Bool) async throws
    -> CachedBody?
  {
    guard let store = mailbox as? any CachedBodyStore else { return nil }
    return decode(try await store.body(id: id, readOnly: readOnly), id: id)
  }

  static func decode(_ source: String?, id: String) -> CachedBody? {
    guard let source,
      source.utf8.count <= 40 * 1024 * 1024,
      let body = try? JSONDecoder().decode(CachedBody.self, from: Data(source.utf8)),
      body.version == 2, body.id == id, body.excluded != true
    else { return nil }
    if let files = body.files {
      guard files.count <= 500, Set(files.map(\.locator)).count == files.count,
        files.allSatisfy({
          $0.size >= 0 && $0.name == safeFilename($0.name)
            && $0.locator.wholeMatch(of: #/[0-9]+(\.[0-9]+)*/#) != nil
        })
      else { return nil }
    }
    return body
  }

  nonisolated(nonsending) func presentation() async throws -> (body: ReaderBody, complete: Bool) {
    let admitted = images?.admitted ?? []
    var budget = ImageBudget()
    var complete = attachments != nil
    let body = try await readerBody(html: html, text: text) { id in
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
  let changed: @Sendable () async -> Void

  func save(_ body: CachedBody, in store: any WritableBodyStore) async throws {
    // Match message-body.ts recentWorkingSet. The cached Inbox is capped at 200 rows.
    let end = Date(timeIntervalSince1970: Double(now) / 1000)
    let recent = end.addingTimeInterval(-30 * 86400)...end
    let protectedIDs = inbox.prefix(200).compactMap { row -> String? in
      guard let date = try? Date.ISO8601FormatStyle().parse(row.receivedAt), recent.contains(date)
      else { return nil }
      return row.id
    }
    let data = try JSONEncoder().encode(body)
    try Task.checkCancellation()
    do {
      try await store.cache(
        String(decoding: data, as: UTF8.self), id: body.id,
        protectedIDs: protectedIDs, revision: revision)
      await changed()
    } catch MailboxFailure.conflict {}  // Each window revalidates the row before presentation.
  }
}

extension ReaderBody {
  func naming(_ headers: ActionHeaders?) -> ReaderBody {
    guard let correspondence = headers?.correspondence else { return self }
    func names(_ key: String) -> [String] {
      Draft.Sender.recipients(correspondence[key] ?? "").map {
        // Headers can keep a name in RFC 2047's encoding, which nobody can read.
        $0.name.flatMap { $0.contains("=?") ? nil : $0 } ?? $0.address
      }
    }
    var body = self
    body.recipients = (names("to"), names("cc"))
    return body
  }
}

extension MailboxWorker {
  public func reader(_ row: Row, in inbox: Inbox) async throws -> ReaderBody {
    try await text(row, in: inbox).body
  }

  /// A message's text alone, and why the list of its files is missing. `retrying` asks for that list
  /// again: the text on the screen stays without it, and so does its preview.
  func text(_ row: Row, in inbox: Inbox, retrying: Bool = false) async throws
    -> (body: ReaderBody, listFailure: MailboxFailure?)
  {
    if imap != nil, let store = mailbox as? any IMAPBodyStore,
      try await !bodyAccess(row, in: inbox).cacheOnly
    {
      let id = try imapID(row, in: inbox)
      let source = try await store.source()
      let result = try await BodyReads.shared.load(scope) {
        let mime = try await MessageReader.read(id, from: source)
        let listed = (try? mime.attachments()) != nil
        return (
          body: try await mime.presentation().naming(mime.headers),
          listFailure: listed ? nil : MailboxFailure.unavailable
        )
      }
      guard try await !bodyAccess(row, in: inbox).cacheOnly else {
        throw MailboxFailure.invalidated
      }
      return result
    }
    let (body, files, failure, _, headers) = try await content(row, in: inbox)
    if !retrying || files != nil { adoptPreview(body, of: row.message) }
    return (body.naming(headers), files == nil ? failure ?? .unavailable : nil)
  }

  func cachedBody(_ id: String, readOnly: Bool = false) async throws -> CachedBody? {
    try await reads.body(.cache(id, readOnly: readOnly), scope: scope) { [mailbox] in
      try await CachedBody.read(mailbox, id: id, readOnly: readOnly)
    }
  }

  private func content(
    _ row: Row, in inbox: Inbox, actions: Bool = false, calendar shown: String? = nil
  ) async throws -> ReaderContent {
    try validate(row, in: inbox)
    let id = row.message.id
    guard graph == nil || GraphReader.valid(id) else { throw MailboxFailure.invalidated }
    let downloads = await reads.endedDownloads
    let cached = try await cachedBody(id)
    try Task.checkCancellation()
    try validate(row, in: inbox)
    let saved = try await cached?.presentation()
    try Task.checkCancellation()
    try validate(row, in: inbox)
    guard let graph else {
      // An invitation that is known stays when this read cannot load it. The one on the screen can
      // be newer than an incomplete copy, which a partial read does not replace.
      let known = shown ?? cached?.calendar
      // A missing list means the provider has not finished resolving files.
      // Keep the text readable but prevent Forward from silently dropping them.
      func content(_ body: ReaderBody, _ cache: CachedBody, keepsCalendar: Bool) -> ReaderContent {
        let keeps = keepsCalendar || cache.attachments == nil && cache.calendar == nil
        return (
          body, cache.files, cache.attachments == nil ? .unavailable : nil,
          keeps ? known : cache.calendar, cache.headers
        )
      }
      func refused(_ content: ReaderContent, _ failure: MailboxFailure?) -> ReaderContent {
        guard content.1 == nil, failure == .authorizationRequired else { return content }
        return (content.0, nil, failure, content.3, content.4)
      }
      let fallback = cached.flatMap { cache in
        saved.map { content($0.body, cache, keepsCalendar: !$0.complete) }
      }
      // Text-only entries can be read offline. Retry missing parts on newer
      // entries, and refresh legacy addressing before enabling responses.
      if let fallback {
        if cached?.headers == nil {
          if !actions, fallback.1 != nil { return fallback }
        } else if saved?.complete == true, !actions || cached?.headers?.correspondence != nil {
          return fallback
        }
      }
      let access = try await bodyAccess(row, in: inbox)
      if imap == nil, mailbox is any GmailTransport, !access.cacheOnly {
        let message = row.message
        let key = ReadScheduler.BodyKey.gmail(
          id: id, thread: message.thread, receivedAt: message.receivedAt)
        do {
          let body = try await reads.body(key, scope: scope) {
            // A read that ended since the check above can have saved the body.
            if cached == nil, await self.reads.endedDownloads != downloads,
              let saved = try await CachedBody.read(self.mailbox, id: id, readOnly: true)
            {
              return saved
            }
            return try await self.gmailBody(message)
          }
          try Task.checkCancellation()
          let shown = try await body?.presentation().body
          guard let body, let shown, try await !bodyAccess(row, in: inbox).cacheOnly else {
            throw MailboxFailure.invalidated
          }
          return refused(
            content(shown, body, keepsCalendar: body.keepsCalendar), body.interruption)
        } catch let failure as MailboxFailure {
          switch failure {
          case .unavailable, .authorizationRequired, .gmailLimit: break
          // The text alone stays readable while the check below still admits its row.
          case .invalidated where !actions: break
          default: throw failure
          }
          guard let fallback else { throw failure }
          try Task.checkCancellation()
          _ = try await bodyAccess(row, in: inbox)
          return refused(fallback, failure)
        }
      }
      if let fallback, !actions, fallback.1 != nil { return fallback }
      guard imap == nil, let source = mailbox as? any GmailSource, !access.cacheOnly else {
        if let fallback { return fallback }
        throw MailboxFailure.unavailable
      }
      do {
        let mime = try await BodyReads.shared.load(scope) {
          try await MIMEMessage(bytes: source.source(id: id))
        }
        let files = try mime.attachments(), calendar = try? mime.calendar()
        var images: CachedBody.Images? =
          saved?.complete == false && access.admission != nil ? .init() : nil
        let body = try await mime.presentation { cid, result in
          guard let result else { images?.refused.append(cid); return }
          images?.admitted.append(
            .init(
              contentId: cid, mimeType: result.mimeType, data: result.data.base64EncodedString(),
              width: result.image.width, height: result.image.height))
        }
        guard try await !bodyAccess(row, in: inbox).cacheOnly else {
          throw MailboxFailure.invalidated
        }
        if let cached, let admission = access.admission,
          let store = mailbox as? any WritableBodyStore
        {
          let enriched = CachedBody(
            version: cached.version, id: id, text: cached.text, html: cached.html,
            excluded: cached.excluded, images: images ?? cached.images,
            attachments: files, calendar: calendar, headers: mime.headers)
          try await admission.save(enriched, in: store)
          _ = try await bodyAccess(row, in: inbox)
        }
        return (body, files, nil, calendar, mime.headers)
      } catch {
        let failure = error as? MailboxFailure
        guard error is MIMEFailure || failure == .unavailable || failure == .authorizationRequired
        else { throw error }
        try Task.checkCancellation()
        _ = try await bodyAccess(row, in: inbox)
        guard let fallback else { throw error }
        return refused(fallback, failure)
      }
    }
    let access = try await bodyAccess(row, in: inbox)
    // Older v2 descriptors have only the MIME path. Refresh them before
    // offering a download so a replacement at that path cannot be opened.
    let identified =
      cached?.attachments?.allSatisfy { GraphReader.valid($0.providerID ?? "") } == true
    let files = identified ? cached?.attachments : nil
    // The React Native apps leave out the calendar of a large meeting, and can have saved the one of
    // an attached or inline file in its place. Only the provider tells them apart.
    let calendar = identified ? cached?.calendar : nil
    let fallback = saved?.body
    let readable =
      fallback?.rich != nil || fallback?.plainText.isEmpty == false || files?.isEmpty == false
    let complete = readable && identified && saved?.complete == true
    if let fallback, readable,
      access.cacheOnly || complete && (!actions || cached?.headers?.correspondence != nil)
    {
      return (fallback, files, nil, calendar, cached?.headers)
    }
    guard !access.cacheOnly else { throw MailboxFailure.unavailable }
    do {
      let result = try await BodyReads.shared.load(scope) {
        try await graph.body(
          id, admission: access.admission, preserveCompleteBody: complete)
      }
      guard try await !bodyAccess(row, in: inbox).cacheOnly else {
        throw MailboxFailure.invalidated
      }
      return result
    } catch let failure as MailboxFailure
      where failure == .unavailable || failure == .authorizationRequired
    {
      guard let fallback, readable else { throw failure }
      _ = try await bodyAccess(row, in: inbox)
      return (fallback, files, failure, calendar, cached?.headers)
    }
  }

  /// `actions` also asks the provider for the addressing of a response that an older saved body
  /// lacks. Without it, a complete saved body opens at once. `shown` is the calendar of the
  /// invitation on the screen, which stays if a Gmail read cannot load it. `retrying` asks for
  /// missing files again.
  public func presentation(
    _ row: Row, in inbox: Inbox, actions: Bool = true, calendar shown: String? = nil,
    retrying: Bool = false, transfer: @escaping @Sendable () -> any RemoteImages
  ) async throws -> MessageReader {
    let context = MessageReader.Context(
      worker: self, row: row, inbox: inbox, profile: owner.profile)
    if imap != nil, let store = mailbox as? any IMAPBodyStore,
      try await !bodyAccess(row, in: inbox).cacheOnly
    {
      let id = try imapID(row, in: inbox)
      let source = try await store.source()
      return try await BodyReads.shared.load(scope) {
        try await MessageReader.open(id, from: source, context: context, transfer: transfer) {
          guard try await !self.bodyAccess(row, in: inbox).cacheOnly else {
            throw MailboxFailure.invalidated
          }
        }
      }
    }
    let (body, files, failure, calendar, headers) = try await content(
      row, in: inbox, actions: actions, calendar: shown)
    try validate(row, in: inbox)
    let reader = MessageReader(
      body: body, sender: row.message.address, attachments: files,
      attachmentFailure: failure, downloads: downloads(for: row, in: inbox), context: context,
      calendar: calendar, headers: headers, transfer: transfer
    ) {
      _ = try await self.bodyAccess(row, in: inbox)
    }
    // The reader on the screen stays when a retry brings nothing, and so does its preview.
    if !retrying || reader.answersRetry(showing: shown) { adoptPreview(body, of: row.message) }
    return reader
  }

  func downloads(for row: Row, in inbox: Inbox) -> MessageReader.Downloads? {
    if let graph {
      return .init(store: graph.transport) {
        try await graph.download($0, message: row.message.id)
      }
    } else if imap == nil, mailbox is any GmailTransport,
      let store = mailbox as? any AttachmentStore
    {
      return .init(store: store) { descriptor in
        try await self.downloadGmail(descriptor, row: row, in: inbox)
      }
    } else if imap == nil, let source = mailbox as? any GmailSource {
      return .init(store: source) { descriptor in
        let mime = try await MIMEMessage(bytes: source.source(id: row.message.id))
        return try mime.download(descriptor)
      }
    }
    return nil
  }
}
