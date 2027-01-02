import Foundation
import MailContent
import MailDomain
import Synchronization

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

    mutating func add(_ id: String, _ result: (image: ReaderImage, mimeType: String, data: Data)?) {
      guard let result else { refused.append(id); return }
      admitted.append(
        .init(
          contentId: id, mimeType: result.mimeType, data: result.data.base64EncodedString(),
          width: result.image.width, height: result.image.height))
    }
  }
  let version: Int
  let id: String
  let text, html: String?
  let excluded: Bool?
  var images: Images?
  var attachments: [ReceivedAttachment]?
  var calendar: String?
  var headers: ActionHeaders?
  /// The files, while the invitation did not load. `attachments` is missing then, so that every
  /// client that shares this copy reads the message again.
  var listed: [ReceivedAttachment]?
  var files: [ReceivedAttachment]? { attachments ?? listed }
  /// The files of a Microsoft message. The React Native apps also list inline images that the text
  /// does not show, below "0.0".
  static func ordinary(_ files: [ReceivedAttachment]?) -> [ReceivedAttachment]? {
    files?.filter { !$0.locator.hasPrefix("0.0.") }
  }
  /// The files that Microsoft's IDs can open.
  static func verified(_ files: [ReceivedAttachment]?) -> [ReceivedAttachment]? {
    let files = ordinary(files)
    return files?.allSatisfy { GraphReader.valid($0.providerID ?? "") } == true ? files : nil
  }
  var verifiedFiles: [ReceivedAttachment]? { Self.verified(attachments) ?? Self.verified(listed) }
  /// The files of an earlier copy, while the message has files that cannot be listed. No reader
  /// shows them. A later read that lists its files adds those that it missed.
  var unconfirmed: [ReceivedAttachment]?
  /// Whether a Microsoft message was a draft when its body was read. It keeps its ID when it is
  /// edited and sent, so only a body that says false stays current.
  var draft: Bool?
  /// Why the read that brought this copy stopped. It is not saved.
  var interruption: MailboxFailure?
  /// The read did not learn about an invitation, so `calendar` is an earlier one. It is not saved.
  var keepsCalendar = false

  private enum CodingKeys: CodingKey {
    case version, id, text, html, excluded, images, attachments, calendar, headers, listed,
      unconfirmed, draft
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
    if let files = body.files ?? body.unconfirmed {
      guard Set(files.map(\.locator)).count == files.count,
        files.allSatisfy({
          $0.size >= 0 && $0.name == safeFilename($0.name)
            && $0.locator.wholeMatch(of: #/[0-9]+(\.[0-9]+)*/#) != nil
        })
      else { return nil }
    }
    return body
  }

  /// With `placeholders`, an image that was not read counts as shown, as an open reads it.
  nonisolated(nonsending) func presentation(placeholders: Bool = false) async throws
    -> (body: ReaderBody, complete: Bool)
  {
    let admitted = images?.admitted ?? []
    var budget = ImageBudget()
    var complete = attachments != nil
    var body = try await readerBody(html: html, text: text) { id in
      if images?.refused.contains(id) == true { return nil }
      guard admitted.count <= 20, let candidate = admitted.first(where: { $0.contentId == id }),
        candidate.data.utf8.count <= 4 * ((5 * 1024 * 1024 + 2) / 3),
        let bytes = Data(base64Encoded: candidate.data),
        let image = budget.admit(bytes, declared: candidate.mimeType),
        image.width == candidate.width, image.height == candidate.height
      else {
        complete = false
        return placeholders ? ReaderImage(source: "", width: 1, height: 1, bytes: 0) : nil
      }
      return image
    }
    body.came(fromHTML: html, text: text, draft: draft)
    return (body, complete)
  }
}

extension MIMEMessage {
  /// What a reader shows, and the copy of it that opens without the server. A file that cannot be
  /// decoded leaves the list missing beside the text.
  nonisolated(nonsending) func shown(as id: String) async throws
    -> (body: ReaderBody, copy: CachedBody)
  {
    let files: [ReceivedAttachment]?
    do { files = try attachments() } catch is MIMEFailure { files = nil }
    let parts = try alternatives()
    var images = CachedBody.Images()
    let body = try await presentation(of: parts) { images.add($0, $1) }
    return (
      body,
      CachedBody(
        version: 2, id: id, text: parts.text, html: parts.html, excluded: nil, images: images,
        attachments: files, calendar: try? calendar(), headers: headers)
    )
  }
}

struct BodyAdmission: Sendable {
  let revision: MailboxRevision
  let inbox: [InboxMessage]
  /// When the last synchronization ended, from which the 30 days count back.
  let selected: Int64
  let now: Int64
  let changed: @Sendable (_ id: String) async -> Void

  /// Matches message-body.ts recentWorkingSet. The cached Inbox is capped at 200 rows.
  var recent: [InboxMessage] {
    let start = Date(timeIntervalSince1970: Double(selected) / 1000 - 30 * 86400)
    let days = start...max(start, Date(timeIntervalSince1970: Double(now) / 1000))
    return inbox.prefix(200).filter { row in
      guard let date = try? Date.ISO8601FormatStyle().parse(row.receivedAt) else { return false }
      return days.contains(date) && !row.labels.contains("SPAM") && !row.labels.contains("TRASH")
    }
  }

  /// False when another commit came first. A body read `ahead` that does not fit is a failure.
  /// `files` says whether the message has any, also when they could not be listed.
  @discardableResult
  func save(
    _ body: CachedBody, whole: Bool = true, ahead: Bool = false, files: Bool? = nil,
    in store: any WritableBodyStore
  ) async throws -> Bool {
    // Only Microsoft's messages change under the same ID.
    guard let draft = body.draft else { return try await write(body, ahead: ahead, in: store) }
    return try await BodySaves.shared.turn(revision.scope, body.id, draft: draft) {
      let saved = CachedBody.decode(
        try await (store as? any MailExportSource)?.exportBody(id: body.id), id: body.id)
      let stale = saved.map { $0.text != body.text || $0.html != body.html } ?? false
      // Also a part can say which files there are, which this copy does not know.
      let learned =
        !stale && saved?.attachments == nil && body.files != nil && body.files != saved?.listed
      var body = body
      if var saved {
        // A part of the body must not take the place of a copy that can have the rest.
        if !whole || ahead {
          if saved.draft == false, draft || !learned { return true }
          if learned, !draft, saved.draft != true {
            // Without `draft`, the rest can be a draft's, so it does not get these headers.
            saved.listed = body.files
            saved.unconfirmed = nil
            body = saved
          } else if !stale, !learned {
            // A draft's files change under the same text, so nothing of it goes beside this body,
            // and an offline Forward must not trust its list.
            let edited = saved.draft == true
            let empty = CachedBody.ordinary(saved.files)?.isEmpty
            guard let files, files == empty || files && edited else { return true }
          }
        }
      } else if !whole {
        return true
      }
      do {
        return try await write(body, ahead: ahead || stale, in: store)
      } catch MailboxFailure.unavailable where stale {
        // The old text must not open offline in place of what could not be saved.
        let nothing = CachedBody(version: 2, id: body.id, text: nil, html: nil, excluded: true)
        guard try await write(nothing, ahead: true, in: store) else { return false }
        throw MailboxFailure.unavailable
      }
    }
  }

  private func write(_ body: CachedBody, ahead: Bool, in store: any WritableBodyStore)
    async throws -> Bool
  {
    let data = try JSONEncoder().encode(body)
    try Task.checkCancellation()
    do {
      let fits: Bool
      do {
        defer { BodyWrites.add(in: revision.scope.account) }
        fits = try await store.cache(
          String(decoding: data, as: UTF8.self), id: body.id, preflight: !ahead,
          protectedIDs: recent.map(\.id), revision: revision)
      }
      guard fits || !ahead else { throw MailboxFailure.unavailable }
      await changed(body.id)
      return true
    } catch MailboxFailure.conflict {
      return false  // Each window revalidates the row before presentation.
    } catch {
      // It can have evicted others first.
      await changed(body.id)
      throw error
    }
  }
}

/// Counts the attempts to save a body. The mailboxes of a Product Account share one limit, so each
/// attempt, also one that failed, can have evicted a body of any of them.
enum BodyWrites {
  private static let counts = Mutex([MailboxScope.Account: Int]())

  static func count(in account: MailboxScope.Account) -> Int {
    counts.withLock { $0[account, default: 0] }
  }

  static func add(in account: MailboxScope.Account) {
    counts.withLock { $0[account, default: 0] += 1 }
  }
}

/// Lets one body of a message be compared with the saved one and replace it at a time.
actor BodySaves {
  static let shared = BodySaves()
  private var last = [String: Task<Void, Never>]()
  /// The messages that Microsoft answered are not drafts, also when nothing of them was saved.
  private var sent = Set<String>()

  func turn(
    _ scope: MailboxScope, _ id: String, draft: Bool,
    _ save: @escaping @Sendable () async throws -> Bool
  ) async throws -> Bool {
    let key = "\(scope.connection.id) \(id)"
    if !draft { sent.insert(key) }
    let previous = last[key]
    let task = Task {
      await previous?.value
      // The answers for two opens can arrive in any order, but sent text is newer than a draft's.
      if draft, sent.contains(key) { return true }
      return try await save()
    }
    let done = Task { _ = await task.result }
    last[key] = done
    defer { if last[key] == done { last[key] = nil } }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}

extension ReaderBody {
  /// Whether this text, on the screen while missing files are asked for again, stays instead of
  /// the one that came: without the files, or when that one is empty or has only images, which may
  /// not fit. A plain alternative that shows in their place counts as text, their descriptions do
  /// not.
  func stays(insteadOf next: ReaderBody, listed: Bool) -> Bool {
    !isEmpty && !yields(to: next)
      && (!listed || next.isEmpty
        || (hasText || showsPlain && hasVisibleText(plainText)) && !next.hasText)
  }
  /// Whether Microsoft can have changed this text since, as it was a draft's or does not say.
  package func yields(to next: ReaderBody) -> Bool { next.isDraft != nil && isDraft != false }
  /// Whether the reader that shows this text stays when a retry could still not list the files.
  package func outlasts(_ next: ReaderBody) -> Bool {
    !yields(to: next) && (!isEmpty || next.isEmpty)
  }
  fileprivate var hasText: Bool { !preview.isEmpty && !onlyDescribes || plainStandsIn }
  package var isEmpty: Bool { rich == nil && plainText.isEmpty }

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

  /// A message's text alone, and why the list of its files is missing. `shown` is on the
  /// screen while that list is asked for again, and can stay with its preview.
  func text(_ row: Row, in inbox: Inbox, keeping shown: ReaderBody? = nil) async throws
    -> (body: ReaderBody, listFailure: MailboxFailure?)
  {
    let (read, whole) = try await readIMAP(row, in: inbox) { id, source, access in
      let (body, copy) = try await MessageReader.read(id, from: source).shown(as: row.message.id)
      try await self.keep(copy, of: row, in: inbox, access.admission)
      guard try await !self.bodyAccess(row, in: inbox).cacheOnly else {
        throw MailboxFailure.invalidated
      }
      return (
        body: body.naming(copy.headers),
        listFailure: copy.attachments == nil ? MailboxFailure.unavailable : nil
      )
    }
    if let read { return read }
    let (body, files, failure, _, headers) = try await content(
      row, in: inbox, copy: whole, keeping: shown)
    let listFailure = files == nil ? failure ?? .unavailable : nil
    if let shown, shown.stays(insteadOf: body, listed: files != nil) {
      adoptPreview(shown, of: row.message)
      return (shown, listFailure)
    }
    adoptPreview(body, of: row.message)
    return (body.naming(headers), listFailure)
  }

  /// Reads an IMAP message from its server, unless this device has a `copy` of all of it: the
  /// message never changes. Neither when only what is saved can be read.
  private func readIMAP<Value: Sendable>(
    _ row: Row, in inbox: Inbox,
    _ read:
      @Sendable (
        IMAPMessageID, any MessageSource, (cacheOnly: Bool, admission: BodyAdmission?)
      ) async throws -> Value
  ) async throws -> (value: Value?, copy: CachedBody?) {
    guard imap != nil, let store = mailbox as? any IMAPBodyStore else { return (nil, nil) }
    var access = try await bodyAccess(row, in: inbox)
    guard !access.cacheOnly else { return (nil, nil) }
    if access.admission != nil, await lists(row), let copy = try await cachedBody(row.message.id),
      copy.attachments != nil, copy.headers?.isComplete == true
    {
      return (nil, copy)
    }
    do {
      let id = try await locatedID(row, in: inbox)
      // No list names the message where it is now until that folder is read.
      if try id != imapID(row, in: inbox) { access.admission = nil }
      let source = try await store.source()
      return (
        try await BodyReads.shared.load(scope) { [access] in try await read(id, source, access) },
        nil
      )
    } catch MailboxFailure.unavailable {
      return (nil, nil)
    }
  }

  /// Saves a body that its provider has just sent. The text opens even if it cannot be saved.
  private func keep(
    _ body: CachedBody, whole: Bool = true, files: Bool? = nil, of row: Row, in inbox: Inbox,
    _ admission: BodyAdmission?
  ) async throws {
    guard let store = mailbox as? any WritableBodyStore else { return }
    var admission = admission
    do {
      // An IMAP message never changes, so its copy is saved once, unless another app read its
      // headers differently. This read already has one of the connection's slots: waiting for
      // another could hold up two opens forever.
      if imap != nil, admission != nil,
        let saved = try await CachedBody.read(
          mailbox, id: body.id, readOnly: false),
        saved.headers == body.headers, saved.html == body.html, saved.text == body.text,
        saved.calendar == body.calendar, saved.attachments == body.attachments
      {
        return
      }
      while let current = admission, await lists(row),
        try await !current.save(body, whole: whole, files: files, in: store)
      { admission = try await bodyAccess(row, in: inbox).admission }
    } catch MailboxFailure.unavailable {}
  }

  func cachedBody(_ id: String, readOnly: Bool = false) async throws -> CachedBody? {
    let saves = bodySaves
    let body = try await reads.body(.cache(id, readOnly: readOnly), scope: scope) { [mailbox] in
      try await CachedBody.read(mailbox, id: id, readOnly: readOnly)
    }
    // The read removes a body that is damaged, and a search can still list it.
    if body == nil {
      forgetText(of: id)
      if saves == bodySaves { _ = keep([id: .missing], unlessForgottenSince: textsForgotten) }
      bodiesGone([id])
    }
    return body
  }

  /// Which of these messages have a saved body. Nil when that could not be read twice.
  func savedBodies(_ ids: [String]) async throws -> Set<String>? {
    guard !ids.isEmpty, let store = mailbox as? any CachedBodyStore else { return [] }
    for _ in 0...1 {
      if let saved = try await readable({ try await store.savedBodies(ids) }) { return saved }
    }
    return nil
  }

  /// Nil when they could not be read, and nil for each one that is no longer there or not valid.
  func readBodies(_ ids: [String]) async throws -> [CachedBody?]? {
    guard !ids.isEmpty else { return [] }
    guard let store = mailbox as? any CachedBodyStore else { return nil }
    return try await readable {
      try zip(ids, try await store.bodies(ids)).map {
        try Task.checkCancellation()
        return CachedBody.decode($1, id: $0)
      }
    }
  }

  /// Nil when saved bodies cannot be read. A lock or a removed device ends the caller's work.
  private func readable<Value: Sendable>(_ read: @Sendable () async throws -> Value) async throws
    -> Value?
  {
    do {
      return try await BodyReads.shared.load(scope, operation: read)
    } catch let error as MailboxFailure where error != .unavailable {
      throw error
    } catch is CancellationError {
      throw CancellationError()
    } catch { return nil }
  }

  private func content(
    _ row: Row, in inbox: Inbox, copy: CachedBody? = nil, actions: Bool = false,
    calendar shown: String? = nil, keeping text: ReaderBody? = nil
  ) async throws -> ReaderContent {
    try validate(row, in: inbox)
    let id = row.message.id
    guard graph == nil || GraphReader.valid(id) else { throw MailboxFailure.invalidated }
    opening[id, default: 0] += 1
    defer { opening[id] = opening[id].flatMap { $0 > 1 ? $0 - 1 : nil } }
    var ahead: BodyAhead?
    var refused = false
    if let prefetching, prefetching.id == id {
      // Its text needs no second download, even if it was not saved. What it left out is read below.
      do { ahead = try await prefetching.task.value } catch {
        try Task.checkCancellation()
        // Asking again would only meet the same refusal. A saved copy from Microsoft still opens.
        refused = error as? MailboxFailure == .authorizationRequired
        if refused, graph == nil { throw error }
      }
      try Task.checkCancellation()
      try validate(row, in: inbox)
    }
    let downloads = await reads.endedDownloads
    // An open that reads nothing more must fail, not show an empty message.
    let copy =
      if let copy { copy } else {
        try await cachedBody(id) ?? (ahead?.blank == true ? nil : ahead?.body)
      }
    // The copy of a draft can be older than the text on the screen, so it does not answer a retry.
    let cached = graph != nil && text != nil && copy?.draft != false ? nil : copy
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
      // The saved mail can have changed meanwhile, and need not name what the server's search found.
      if imap != nil {
        guard await lists(row), try await bodyAccess(row, in: inbox).admission != nil else {
          throw MailboxFailure.unavailable
        }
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
          let body = try await reads.body(key, scope: scope) { [ahead] in
            // A read that ended since the check above can have saved the body.
            if cached == nil, await self.reads.endedDownloads != downloads,
              let saved = try await CachedBody.read(self.mailbox, id: id, readOnly: true)
            {
              return saved
            }
            return try await self.gmailBody(
              message, saved: cached ?? ahead?.body, read: ahead?.gmail)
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
        let body = try await mime.presentation { images?.add($0, $1) }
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
    let attached = CachedBody.verified(cached?.attachments)
    let identified = attached != nil && attached?.count == cached?.attachments?.count
    // A meeting without files is known to have none, while its invitation is not read yet.
    let files = cached?.verifiedFiles
    // The React Native apps leave out the calendar of a large meeting, and can have saved the one of
    // an attached or inline file in its place. Only the provider tells them apart.
    let calendar = identified ? cached?.calendar : nil
    let fallback = saved?.body
    let readable =
      fallback?.rich != nil || fallback?.plainText.isEmpty == false || files?.isEmpty == false
    let whole = readable && identified && saved?.complete == true
    let complete = whole && cached?.draft == false
    let answerable = !actions || cached?.headers?.correspondence != nil
    if let fallback, readable, access.cacheOnly || complete && answerable {
      return (fallback, files, identified ? nil : .unavailable, calendar, cached?.headers)
    }
    guard !access.cacheOnly else { throw MailboxFailure.unavailable }
    var result: ReaderContent
    // What Microsoft answered, also when only an earlier text has something to show.
    let answer = Mutex<CachedBody?>(nil)
    /// Microsoft answered, but the text that it named instead of a draft's could not be shown.
    struct Outdated: Error { let failure: MailboxFailure }
    // What the answer to a retry says when it has nothing to show. The text on the screen stays with
    // the files that it named, but what can be a draft's goes when the message shows another
    // document. Images can change in the same one, so a sent draft goes too, and a text that does
    // not say whether it was a draft's gets no headers of the sent message.
    func retried(after failure: MailboxFailure) async throws -> ReaderContent? {
      guard let text, let answer = answer.withLock({ $0 }) else { return nil }
      let current = try await answer.presentation(placeholders: true).body
      var nothing = ReaderBody(plainText: "", rich: nil)
      let same = text.source != nil && text.source == current.source
      if !same || text.isDraft == true && answer.draft == false {
        nothing.isDraft = answer.draft
      }
      let yields = text.yields(to: nothing)
      guard yields || answer.files != nil else { return nil }
      return (
        nothing, answer.files, failure, yields ? answer.calendar : answer.calendar ?? shown,
        yields || text.isDraft == false ? answer.headers : nil
      )
    }
    do {
      result = try await BodyReads.shared.load(scope) { [read = ahead?.graph, refused] in
        if refused { throw MailboxFailure.authorizationRequired }
        let received = if let read { read } else { try await graph.message(id) }
        do {
          return try await graph.body(received, preserveCompleteBody: complete) { body, whole in
            answer.withLock { $0 = body }
            try await self.keep(
              body, whole: whole, files: received.0.hasAttachments, of: row, in: inbox,
              access.admission)
          }
        } catch let failure as MailboxFailure
          where failure == .unavailable || failure == .authorizationRequired
        {
          // Microsoft answered, so the text of a draft must not stand in for the current text.
          guard readable, let cached, cached.draft != false,
            cached.text != received.0.text || cached.html != received.0.html
          else { throw failure }
          throw Outdated(failure: failure)
        }
      }
    } catch let outdated as Outdated {
      guard let retried = try await retried(after: outdated.failure) else {
        throw MailboxFailure.invalidated
      }
      _ = try await bodyAccess(row, in: inbox)
      return retried
    } catch let failure as MailboxFailure
      where failure == .unavailable || failure == .authorizationRequired
    {
      guard let fallback, readable else {
        guard let retried = try await retried(after: failure) else { throw failure }
        _ = try await bodyAccess(row, in: inbox)
        return retried
      }
      _ = try await bodyAccess(row, in: inbox)
      if cached?.draft != false {
        // Another open can have saved the sent text meanwhile, or dropped the draft's without that.
        guard let current = try await cachedBody(id) else { throw failure }
        if current.draft == false {
          return try await content(
            row, in: inbox, actions: actions, calendar: shown, keeping: text)
        }
      }
      // A whole copy from before `draft` was recorded is most likely of received mail, which
      // Forward must not refuse offline.
      let known = whole && answerable && cached?.draft == nil
      return (
        fallback, answer.withLock { $0?.files } ?? files, known ? nil : failure, calendar,
        cached?.headers
      )
    }
    guard try await !bodyAccess(row, in: inbox).cacheOnly else {
      throw MailboxFailure.invalidated
    }
    // The files that did not load are those of the saved copy, unless it can be a draft's: that is
    // sent under the same ID, and can have other files with the same text.
    if result.1 == nil, let files, cached?.draft == false { result.1 = files }
    return result
  }

  /// `actions` also asks the provider for the addressing of a response that an older saved body
  /// lacks. Without it, a complete saved body opens at once. `shown` is the calendar of the
  /// invitation on the screen, which stays if a Gmail read cannot load it. `text` is on the
  /// screen while missing files are asked for again, and can stay with its preview, also when an
  /// invitation comes.
  public func presentation(
    _ row: Row, in inbox: Inbox, actions: Bool = true, calendar shown: String? = nil,
    keeping text: ReaderBody? = nil, transfer: @escaping @Sendable () -> any RemoteImages
  ) async throws -> MessageReader {
    let context = MessageReader.Context(
      worker: self, row: row, inbox: inbox, profile: owner.profile)
    let (read, whole) = try await readIMAP(row, in: inbox) { id, source, access in
      var context = context
      context.opened = id
      return try await MessageReader.open(
        id, from: source, context: context, keeping: text, transfer: transfer
      ) {
        try await self.keep($0, of: row, in: inbox, access.admission)
      } validate: {
        guard try await !self.bodyAccess(row, in: inbox).cacheOnly else {
          throw MailboxFailure.invalidated
        }
      }
    }
    if let read { return read }
    let (body, files, failure, calendar, headers) = try await content(
      row, in: inbox, copy: whole, actions: actions, calendar: shown, keeping: text)
    try validate(row, in: inbox)
    let kept = text.flatMap { $0.stays(insteadOf: body, listed: files != nil) ? $0 : nil }
    let reader = MessageReader(
      // The envelope also names a sender that the message leaves ambiguous.
      body: kept ?? body, sender: imap == nil ? row.message.address : headers?.sender,
      attachments: files,
      attachmentFailure: failure, downloads: downloads(for: row, in: inbox), context: context,
      calendar: calendar, headers: headers, transfer: transfer
    ) {
      _ = try await self.bodyAccess(row, in: inbox)
    }
    adoptPreview(kept ?? body, of: row.message)
    return reader
  }

  func downloads(for row: Row, in inbox: Inbox) -> MessageReader.Downloads? {
    if let graph {
      return .init(store: graph.transport) {
        try await graph.download($0, message: row.message.id)
      }
    } else if imap != nil, let store = mailbox as? any IMAPBodyStore & AttachmentStore {
      // Opened from this device. Only a download asks the server for the message.
      return .init(store: store) { descriptor in
        guard try await !self.bodyAccess(row, in: inbox).cacheOnly else {
          throw MailboxFailure.unavailable
        }
        let id = try await self.locatedID(row, in: inbox)
        return try await MessageReader.read(id, from: store.source()).download(descriptor)
      }
    } else if mailbox is any GmailTransport, let store = mailbox as? any AttachmentStore {
      return .init(store: store) { descriptor in
        try await self.downloadGmail(descriptor, row: row, in: inbox)
      }
    } else if let source = mailbox as? any GmailSource {
      return .init(store: source) { descriptor in
        let mime = try await MIMEMessage(bytes: source.source(id: row.message.id))
        return try mime.download(descriptor)
      }
    }
    return nil
  }
}
