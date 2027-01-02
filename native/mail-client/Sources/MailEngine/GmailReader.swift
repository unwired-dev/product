import Foundation
import MailContent
import MailDomain

extension InboxMessage {
  var isDraft: Bool { draft == true || labels.contains("DRAFT") }

  static func newer(_ left: Self, _ right: Self) -> Bool {
    (left.receivedAt, left.id) > (right.receivedAt, right.id)
  }

  func inView(_ label: String) -> Bool {
    if label == "SPAM" || label == "TRASH" { return labels.contains(label) }
    guard !labels.contains("SPAM"), !labels.contains("TRASH") else { return false }
    if label == "ARCHIVED" { return Set(labels).isDisjoint(with: ["INBOX", "SENT", "DRAFT"]) }
    return label == "ALL_MAIL" || labels.contains(label)
  }

  func withLabels(_ labels: [String]) -> Self {
    var row = self
    if !labels.contains("SENT") {
      row.recipients = nil
      row.sentAt = nil
    }
    row.labels = labels
    row.unread = labels.contains("UNREAD")
    return row
  }
}

private extension MailboxFailure {
  var stopsOptionalReads: Bool {
    switch self {
    case .authorizationRequired, .gmailLimit: true
    default: false
    }
  }
}

struct GmailReader: Sendable {
  let transport: any GmailTransport
  let reads: ReadScheduler

  struct Profile: Decodable {
    let historyId: String
    let messagesTotal: Int?
  }

  struct Page {
    let ids: Set<String>
    let rows: [InboxMessage]
    let versions: [String: String]
    let next: String?
  }

  struct Delta {
    let id: String
    let ids: Set<String>
    let rows, arrivals: [InboxMessage]
    /// The messages from others that Gmail added since `observed`, in the order it did.
    let added: [GmailArrival]
    /// The messages that left the Inbox.
    let left: Set<String>
    /// Messages that were put into the Inbox after they came, such as out of Spam, marked as unread or
    /// had a label taken off.
    let moved: Set<String>
    let versions: [String: String]
    let more: Bool
  }

  private struct ID: Decodable { let id: String }
  private struct Listing: Decodable {
    let messages: [ID]?
    let nextPageToken: String?
  }

  private struct History: Decodable {
    struct Record: Decodable {
      struct Entry: Decodable {
        let message: ID
        let labelIds: [String]?
      }
      let id: String
      struct Labels: Decodable {
        let message: ID
        let labelIds: [String]?
        /// The message was put into the Inbox or marked as unread, which no rule overrides.
        var renews: Bool { labelIds?.contains { ["INBOX", "UNREAD"].contains($0) } == true }
        /// Gmail's own labels have other IDs.
        var hasCustom: Bool { labelIds?.contains { $0.hasPrefix("Label_") } == true }
      }
      let messagesAdded, messagesDeleted: [Entry]?
      let labelsAdded, labelsRemoved: [Labels]?
    }
    let historyId: String
    let history: [Record]?
    let nextPageToken: String?
  }

  private struct Metadata: Decodable {
    struct Payload: Decodable {
      struct Header: Decodable { let name, value: String }
      let headers: [Header]?
    }
    let id, internalDate: String
    let threadId: ProviderThread.ID
    let snippet, historyId: String?
    let payload: Payload?
    let labelIds: [String]?

    // Gmail escapes a snippet once. Match scalars, so an entity before a joiner is decoded too.
    private static func decoded(_ snippet: String) -> String {
      snippet.replacing(#/&(lt|gt|\#39|quot|amp);/#.matchingSemantics(.unicodeScalar)) { match in
        switch match.1 {
        case "lt": "<"
        case "gt": ">"
        case "#39": "'"
        case "quot": "\""
        default: "&"
        }
      }
    }

    static func receivedAt(_ internalDate: String) throws -> String {
      guard internalDate.wholeMatch(of: #/[0-9]{1,15}/#) != nil,
        let milliseconds = Int64(internalDate)
      else { throw MailboxFailure.unavailable }
      // Formatting a fractional Date can truncate a millisecond and change row identity.
      let seconds = Date(timeIntervalSince1970: Double(milliseconds / 1000)).ISO8601Format()
      return String(seconds.dropLast()) + String(format: ".%03lldZ", milliseconds % 1000)
    }

    // As `sender` in gmail-reader.ts. A header with several mailboxes has no one sender to name or
    // block, so it is kept whole. Match scalars, so a combining mark cannot hide a delimiter.
    fileprivate static func sender(_ header: String) -> (name: String, address: String) {
      let from = header.trimmingCharacters(in: .whitespacesAndNewlines)
      let uncommented = MIMEHeaders.unfolded(from)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let whole = uncommented.flatMap { $0.isEmpty ? nil : $0 } ?? from
      let bracketed = #/(?s)(.*)<([^<>]+)>/#.matchingSemantics(.unicodeScalar)
      // A comment may follow the address or be part of the name.
      guard let match = from.wholeMatch(of: bracketed) ?? whole.wholeMatch(of: bracketed) else {
        return (whole, whole)
      }
      let before = whole.wholeMatch(of: bracketed)?.1 ?? whole[...]
      let several: Bool
      if uncommented == nil {
        // A quote or comment that never closes may hide a mailbox.
        several = before.unicodeScalars.contains("@")
      } else {
        // Closed quoted names separate nothing. One that never closes matches to the end and stays,
        // so a header takes linear time.
        let quoted = #/(?s)"(?:\\.|[^"\\])*(?:(")|\\?\z)/#.matchingSemantics(.unicodeScalar)
        func withoutQuotedNames(_ text: some StringProtocol) -> String {
          String(text).replacing(quoted) { $0.1 == nil ? $0.0 : "\"\"" }
        }
        let outside = withoutQuotedNames(before)
        let separator = outside.unicodeScalars.lastIndex { $0 == "," || $0 == ";" }
        let listed = outside[..<(separator ?? outside.startIndex)]
        // Only an `@` with space before it can belong to a name, such as `Company @ Work`, and only
        // when no quoted text stands before that space, as in `"maya" @localhost`. A comment or
        // folded line can leave the space in an address too, so the name must have neither.
        several =
          outside.contains(#/<[^<>@]*@[^<>]*>/#.matchingSemantics(.unicodeScalar))
          || listed.contains(
            #/\S@|""\s*@|@\s*(?:\[|[^\s,;@]+\s*\.\S)/#.matchingSemantics(.unicodeScalar))
          || listed.unicodeScalars.contains("@")
            && (listed.unicodeScalars.contains("\n")
              || !withoutQuotedNames(from).hasPrefix(listed))
      }
      if several { return (whole, whole) }
      let address = match.2.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = match.1.replacing(#/\\(.)|"/#.matchingSemantics(.unicodeScalar)) { $0.1 ?? "" }
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return (name.isEmpty ? address : name, address)
    }

    func row(for expected: String) throws -> InboxMessage {
      guard id == expected else { throw MailboxFailure.unavailable }
      let received = try Self.receivedAt(internalDate)
      let headers = payload?.headers ?? []
      func header(_ key: String) -> String {
        headers.first { $0.name.lowercased() == key }?.value ?? ""
      }
      let from = Self.sender(header("from"))
      let labels = labelIds ?? []
      var recipients = [String]()
      if labels.contains("SENT") {
        for field in headers where ["to", "cc", "bcc"].contains(field.name.lowercased()) {
          for match in field.value.matches(of: #/[^<>,\s"]+@[^<>,\s"]+/#) {
            let address = String(match.output).lowercased()
            if !recipients.contains(address) { recipients.append(address) }
          }
        }
      }
      let list = header("list-id").firstMatch(of: #/<([^<>\s]+)>/#)?.1
      var message = InboxMessage(
        id: id, thread: threadId, sender: from.name, address: from.address,
        subject: header("subject"),
        preview: Self.decoded(snippet ?? ""),
        receivedAt: received,
        labels: labels, recipients: labels.contains("SENT") ? recipients : nil,
        attachment: header("content-type").lowercased().hasPrefix("multipart/mixed") ? true : nil,
        list: list?.lowercased() ?? "")
      let senders = headers.filter { $0.name.lowercased() == "from" }
      if senders.count > 1 || senders.contains(where: { GmailReader.namesSeveral($0.value) }) {
        message.severalSenders = true
      }
      return message
    }
  }

  private func decode<T: Decodable>(_ reply: GmailReply) throws -> T {
    if let limit = reply.gmailLimit { throw limit }
    if reply.status == 401 || reply.status == 403 { throw MailboxFailure.authorizationRequired }
    guard reply.status == 200,
      let value = try? JSONDecoder().decode(T.self, from: Data(reply.body.utf8))
    else { throw MailboxFailure.unavailable }
    return value
  }

  typealias Received = (GmailPart, GmailPart.Fetch)

  private func parts(_ message: InboxMessage) async throws -> Received {
    struct Full: Decodable {
      let id: String
      let threadId: ProviderThread.ID
      let internalDate: String?
      let payload: GmailPart
    }
    let target = GmailMessageID(scope: transport.scope, id: message.id, threadId: message.thread)
    let full: Full = try decode(await transport.request(.body(target, part: nil)))
    guard full.id == target.id, full.threadId == target.threadId else {
      throw MailboxFailure.invalidated
    }
    if let date = full.internalDate {
      guard try Metadata.receivedAt(date) == message.receivedAt else {
        throw MailboxFailure.invalidated
      }
    }
    @Sendable func fetch(_ part: String) async throws -> GmailPart.Body {
      try decode(await transport.request(.body(target, part: part)))
    }
    return (full.payload, fetch)
  }

  func download(_ file: ReceivedAttachment, message: InboxMessage) async throws -> Data {
    let (payload, fetch) = try await parts(message)
    return try await payload.download(file, fetch: fetch)
  }

  /// Without another request for a message that was just `read`.
  func body(_ message: InboxMessage, saved: CachedBody?, read: Received?) async throws
    -> CachedBody
  {
    let (payload, fetch) = if let read { read } else { try await parts(message) }
    var interruption: MailboxFailure?
    var files = [ReceivedAttachment]()
    do { files = try payload.attachments() } catch MailboxFailure.unavailable {
      interruption = .unavailable
    } catch is MIMEFailure { interruption = .unavailable }
    let filesPending = interruption != nil
    // The earlier copy must learn that its files may not be all of them, whatever else fails.
    let outdatesList = filesPending && (saved?.files ?? saved?.unconfirmed) != nil
    func alternative(_ type: String) async throws -> String? {
      if interruption?.stopsOptionalReads == true { return nil }
      do { return try await payload.text(type, fetch: fetch) } catch let failure as MailboxFailure
        where outdatesList && (failure == .unavailable || failure.stopsOptionalReads)
      {
        interruption = failure
        return nil
      }
    }
    var html = saved?.html, text = saved?.text
    if html == nil { html = try await alternative("text/html") }
    if text == nil { text = try await alternative("text/plain") }
    var calendar: String?
    var calendarPending = interruption?.stopsOptionalReads == true
    do {
      if !calendarPending { calendar = try await payload.text("text/calendar", fetch: fetch) }
    } catch MailboxFailure.unavailable {
      calendarPending = true
      interruption = .unavailable
    } catch let failure as MailboxFailure where failure.stopsOptionalReads {
      calendarPending = true
      interruption = failure
    }
    var references = [String]()
    let fallback = try await readerBody(html: html, text: text) { cid in
      references.append(cid); return nil
    }
    if fallback.rich == nil, fallback.plainText.isEmpty { text = nil }
    var imagesPending = false
    var images = CachedBody.Images()
    var budget = ImageBudget(), remaining = 20 * 1024 * 1024
    for cid in references {
      if interruption?.stopsOptionalReads == true { imagesPending = true; break }
      do {
        guard let (type, data) = try await payload.image(cid, remaining: &remaining, fetch: fetch),
          let image = budget.admit(data, declared: type)
        else { images.refused.append(cid); continue }
        images.admitted.append(
          .init(
            contentId: cid, mimeType: type, data: data.base64EncodedString(),
            width: image.width, height: image.height))
      } catch MailboxFailure.unavailable {
        imagesPending = true
        interruption = .unavailable
      } catch let failure as MailboxFailure where failure.stopsOptionalReads {
        imagesPending = true
        interruption = failure
        break
      }
    }
    guard
      fallback.rich != nil || !fallback.plainText.isEmpty || calendar != nil
        || (!imagesPending && !images.admitted.isEmpty)
        || (!filesPending && !files.isEmpty) || outdatesList
    else { throw interruption ?? MailboxFailure.unavailable }
    // As in inbox-store.ts, missing images or attachment metadata allow a later
    // open to retry optional parts without losing the text on an offline restart.
    return CachedBody(
      version: 2, id: message.id, text: text, html: html, excluded: nil,
      images: imagesPending || references.isEmpty ? nil : images,
      attachments: filesPending || calendarPending ? nil : files, calendar: calendar,
      headers: payload.headers, listed: calendarPending && !filesPending ? files : nil,
      interruption: interruption)
  }

  /// The text of a message nobody opened. Leaves out Inline Images and an invitation that needs a
  /// request of its own, which an open then reads. Not `whole` if a request for its text failed.
  func text(_ message: InboxMessage) async throws -> (CachedBody, Received, whole: Bool) {
    let read = try await parts(message)
    let (payload, fetch) = read
    let files = try? payload.attachments()
    var calendar: String?, calendarPending = false
    do {
      calendar = try await payload.text("text/calendar") { _ in throw MailboxFailure.unavailable }
    } catch { calendarPending = true }
    var text: String?, html: String?, whole = true
    do {
      text = try await payload.text("text/plain", fetch: fetch)
      html = try await payload.text("text/html", fetch: fetch)
    } catch MailboxFailure.unavailable { whole = false }
    let body = CachedBody(
      version: 2, id: message.id, text: text, html: html, excluded: nil, images: nil,
      attachments: calendarPending ? nil : files, calendar: calendar, headers: payload.headers,
      listed: calendarPending ? files : nil)
    return (body, read, whole)
  }

  func profile() async throws -> Profile {
    let profile: Profile = try decode(await transport.request(.profile))
    guard UInt64(profile.historyId) != nil, (profile.messagesTotal ?? 0) >= 0 else {
      throw MailboxFailure.unavailable
    }
    return profile
  }

  func labels() async throws -> [GmailLabel] {
    struct Catalog: Decodable {
      struct Label: Decodable { let id, name: String; let type: String? }
      let labels: [Label]?
    }
    let catalog: Catalog = try decode(await transport.request(.labels))
    return (catalog.labels ?? []).filter { $0.type == "user" && GmailLabel.valid($0.id) }
      .map { GmailLabel(id: $0.id, name: $0.name) }.sorted { $0.name < $1.name }
  }

  private func fetch(_ ids: Set<String>) async throws
    -> (rows: [InboxMessage], versions: [String: String])
  {
    guard ids.allSatisfy({ $0.wholeMatch(of: #/[0-9A-Za-z]+/#) != nil }) else {
      throw MailboxFailure.unavailable
    }
    return try await withThrowingTaskGroup(of: (InboxMessage, String?)?.self) { group in
      var remaining = ids.makeIterator()
      func add() {
        guard let id = remaining.next() else { return }
        group.addTask {
          try Task.checkCancellation()
          let message = GmailMessageID(scope: transport.scope, id: id, threadId: nil)
          let reply = try await reads.metadata(message, on: transport)
          if reply.status == 404 { return nil }
          let value: Metadata = try decode(reply)
          return try (value.row(for: id), value.historyId)
        }
      }
      for _ in 0..<4 { add() }
      var rows = [InboxMessage](), versions = [String: String]()
      for try await found in group {
        if let (row, version) = found {
          rows.append(row)
          versions[row.id] = version
        }
        add()
      }
      return (rows.sorted(by: InboxMessage.newer), versions)
    }
  }

  func search(_ query: String, page token: String?) async throws -> (
    rows: [InboxMessage], next: String?
  ) {
    let listing: Listing = try decode(
      await transport.request(.search(query, pageToken: token)))
    let ids = listing.messages ?? []
    guard ids.count <= 50 else { throw MailboxFailure.unavailable }
    let rows = try await fetch(Set(ids.map(\.id))).rows
    return (rows.filter { $0.inView("ALL_MAIL") }, listing.nextPageToken)
  }

  // A nil page rejects only a saved continuation. Other failures preserve it.
  func page(label: String?, token: String?) async throws -> Page? {
    let reply = try await transport.request(.list(label: label, pageToken: token))
    if token != nil && reply.status == 400 { return nil }
    let listing: Listing = try decode(reply)
    let listed = listing.messages ?? []
    guard listed.count <= (label == nil ? 100 : 50),
      listing.nextPageToken == nil || listing.nextPageToken != token && listing.nextPageToken != ""
    else { throw MailboxFailure.unavailable }
    let ids = Set(listed.map(\.id))
    let (rows, versions) = try await fetch(ids)
    return Page(ids: ids, rows: rows, versions: versions, next: listing.nextPageToken)
  }

  func history(after start: String, observed: String) async throws -> Delta? {
    let reply = try await transport.request(.history(after: start))
    if reply.status == 404 { return nil }
    let page: History = try decode(reply)
    let records = page.history ?? []
    let more = page.nextPageToken != nil
    guard let end = UInt64(page.historyId), var last = UInt64(start),
      let boundary = UInt64(observed),
      end >= last, !more || !records.isEmpty
    else { throw MailboxFailure.unavailable }
    var deleted = Set<String>(), changed = Set<String>(), added = [String: UInt64]()
    var left = Set<String>(), moved = Set<String>()
    for record in records {
      guard let id = UInt64(record.id), id > last, id <= end else {
        throw MailboxFailure.unavailable
      }
      last = id
      deleted.formUnion((record.messagesDeleted ?? []).map(\.message.id))
      let arrivals = (record.messagesAdded ?? []).map(\.message.id)
      changed.formUnion(arrivals)
      changed.formUnion((record.labelsAdded ?? []).map(\.message.id))
      moved.formUnion((record.labelsAdded ?? []).filter(\.renews).map(\.message.id))
      changed.formUnion((record.labelsRemoved ?? []).map(\.message.id))
      for message in arrivals { added[message] = id }
      left.formUnion(
        (record.labelsRemoved ?? []).filter { $0.labelIds?.contains("INBOX") == true }
          .map(\.message.id))
      // Another device's rule can have applied the label, and the person took it off.
      moved.formUnion((record.labelsRemoved ?? []).filter(\.hasCustom).map(\.message.id))
    }
    let (rows, versions) = try await fetch(changed.subtracting(deleted))
    // New mail that changed again before it was read here: only later history says how.
    let outdated = added.contains { id, history in
      history > boundary && versions[id].flatMap(UInt64.init).map { $0 > end } == true
    }
    return Delta(
      id: more ? String(last) : page.historyId, ids: deleted.union(changed), rows: rows,
      arrivals: rows.filter {
        added[$0.id].map { $0 > boundary } == true && $0.unread && $0.inView("INBOX")
      },
      added: rows.compactMap { row in
        guard let history = added[row.id], history > boundary, !row.labels.contains("SENT"),
          !row.isDraft
        else {
          return nil
        }
        return GmailArrival(
          message: row.id, thread: row.conversation, history: String(history),
          elsewhere: row.inView("INBOX") ? nil : true)
      }
      .sorted { $0.place < $1.place }, left: left,
      moved: moved, versions: versions, more: more || outdated)
  }

  func membership(_ message: InboxMessage, change: Pending.Change? = nil) async throws
    -> (labels: [String], version: String?)?
  {
    struct Result: Decodable {
      let id: String
      let threadId: ProviderThread.ID
      let labelIds: [String]?
      let historyId: String?
    }
    let target = GmailMessageID(scope: transport.scope, id: message.id, threadId: message.thread)
    let reply: GmailReply
    if let change {
      reply = try await transport.request(.modify(target, add: change.add, remove: change.remove))
    } else {
      reply = try await reads.metadata(target, on: transport)
    }
    if reply.status == 404 || change != nil && reply.status == 400 { return nil }
    let result: Result = try decode(reply)
    guard result.id == message.id, result.threadId == message.thread else {
      throw MailboxFailure.invalidated
    }
    return (result.labelIds ?? [], result.historyId)
  }
}

extension GmailReader {
  /// Whether a From header names anything but one sender.
  static func namesSeveral(_ from: String) -> Bool {
    !MailRule.isAddress(Metadata.sender(from).address)
  }

  struct Step {
    var done = false
    var restart = false
    /// Gmail no longer knows what changed, so the Inbox is listed again.
    var expired = false
    var arrivals = [InboxMessage]()
    var changed = Set<String>()
    /// Gmail's version of each message that this step read for the Inbox.
    var versions = [String: String]()
    /// What a page of Gmail's history says was put into the Inbox or marked as unread.
    var moved = Set<String>()
    /// Mail that was read or has left the Inbox.
    var left = Set<String>()
    // A view Gmail could not list now. It keeps its saved messages until the next synchronization.
    var failed: String?
  }

  /// Returns nil when the listing has to start again.
  private func list(
    _ label: String, messages: inout [InboxMessage], listing: inout InboxState.View.Listing,
    history: inout GmailHistory?
  ) async throws -> Page? {
    let filter = ["ALL_MAIL", "ARCHIVED"].contains(label) ? nil : label
    guard let page = try await page(label: filter, token: listing.pageToken) else {
      listing.pageToken = nil
      listing.seen = []
      return nil
    }
    // What was noted before history expired can say that a message left that is back.
    let noted = Set(history?.changes.map(\.id) ?? [])
    history?.record(noted.intersection(page.rows.map(\.id)), rows: page.rows)
    let merged =
      (messages.filter { !page.ids.contains($0.id) } + page.rows.filter { $0.inView(label) })
      .sorted(by: InboxMessage.newer)
    let seen = Set(listing.seen).union(page.ids)
    let verified = merged.filter { seen.contains($0.id) }
    if page.next != nil && verified.count < 200 {
      let retained = merged.filter { !seen.contains($0.id) }
      messages = (verified + retained.prefix(200 - verified.count)).sorted(by: InboxMessage.newer)
      listing.seen = verified.map(\.id)
      listing.pageToken = page.next
    } else {
      messages = Array(verified.prefix(200))
      listing.pageToken = nil
    }
    return page
  }

  /// Keeps what the new listing of `label` has no place for. Once all of it was read, what it leaves
  /// out although it has older mail is known to have lost that label.
  private func keepAside(
    _ dropped: [InboxMessage], of label: String, listing rows: [InboxMessage], listed: Bool,
    in state: inout InboxState
  ) {
    state.keepAside(dropped)
    guard listed else { return }
    let here = Set(rows.map(\.id)), oldest = rows.count == 200 ? rows.last?.receivedAt ?? "" : ""
    state.take(label) { !here.contains($0.id) && $0.receivedAt > oldest }
  }

  /// A new listing does not say what became of the mail that it leaves out. Asks Gmail about what
  /// is of these Threads. New mail does not wait for the answer, so a later step asks again when
  /// Gmail does not give it.
  private func check(
    _ rows: [InboxMessage], of threads: Set<String>?, in state: inout InboxState
  ) async throws {
    let asked = Dictionary(
      rows.filter { threads?.contains($0.conversation) == true }.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first })
    guard !asked.isEmpty else { return }
    let ids = Set(asked.keys)
    var unplaced = (state.unplacedMail ?? []).filter { !ids.contains($0.id) }
    do {
      state.apply(ids, rows: try await fetch(ids).rows)
    } catch MailboxFailure.unavailable {
      unplaced += asked.values.sorted(by: InboxMessage.newer)
    }
    state.unplacedMail = unplaced.isEmpty ? nil : unplaced
  }

  /// `snoozed` are the snoozed Threads, or nil while they are unknown, and `new` those that no
  /// earlier step knew.
  func advance(
    _ state: inout InboxState, initial: Bool, skipping failed: Set<String> = [],
    snoozed: Set<String>?, new: Set<String>
  ) async throws -> Step {
    try await check(state.aside, of: new, in: &state)
    // One that cannot be read does not keep the others from being checked.
    for row in state.checkpoint.kind == "current" ? state.unplacedMail ?? [] : [] {
      try await check([row], of: [row.conversation], in: &state)
    }
    let checkpoint = state.checkpoint
    guard let start = checkpoint.historyId else { throw MailboxFailure.invalidated }
    if initial || checkpoint.kind == "backfill" {
      let id = initial ? try await profile().historyId : start
      var listing = InboxState.View.Listing(
        historyId: id, pageToken: checkpoint.pageToken, seen: checkpoint.seen ?? [])
      var rows = state.messages
      let page = try await list(
        "INBOX", messages: &rows, listing: &listing, history: &state.history)
      let restart = page == nil
      let kept = Set(rows.map(\.id)), dropped = state.messages.filter { !kept.contains($0.id) }
      state.replaceInbox(rows)
      if let page { state.dropCopies(of: page.ids, keeping: page.rows) }
      // It can be snoozed until this is saved, and the next step then asks about it.
      keepAside(
        dropped, of: "INBOX", listing: rows, listed: !restart && listing.pageToken == nil,
        in: &state)
      try await check(dropped, of: snoozed, in: &state)
      state.notificationHistoryId = state.notificationHistoryId ?? id
      state.checkpoint =
        restart || listing.pageToken != nil
        ? .init(kind: "backfill", historyId: id, pageToken: listing.pageToken, seen: listing.seen)
        : .init(historyId: id)
      return Step(restart: restart, versions: page?.versions ?? [:])
    }

    let listed = state.views?.firstIndex { $0.listing != nil && !failed.contains($0.label) }
    if let index = listed,
      var view = state.views?[index], var listing = view.listing
    {
      let restart: Bool, before = view.messages
      do {
        let page = try await list(
          view.label, messages: &view.messages, listing: &listing, history: &state.history)
        restart = page == nil
        let kept = Set(view.messages.map(\.id)), dropped = before.filter { !kept.contains($0.id) }
        view.listing = restart || listing.pageToken != nil ? listing : nil
        state.views?[index] = view
        if let page { state.dropCopies(of: page.ids, keeping: page.rows) }
        keepAside(
          dropped, of: view.label, listing: view.messages, listed: view.listing == nil, in: &state)
        try await check(dropped, of: snoozed, in: &state)
      } catch MailboxFailure.unavailable {
        return Step(failed: view.label)
      }
      state.notificationHistoryId = state.notificationHistoryId ?? start
      if view.listing == nil, let id = UInt64(listing.historyId), id < (UInt64(start) ?? 0) {
        state.checkpoint = .init(historyId: listing.historyId)
      }
      return Step(restart: restart)
    }

    let observed = state.notificationHistoryId ?? start
    guard let delta = try await history(after: start, observed: observed) else {
      let profile = try await profile()
      state.history?.restart()
      state.history?.total = profile.messagesTotal
      // No later history says what became of this mail. The new lists can leave it out, and a saved
      // one can still have what is gone.
      try await check(
        state.messages + (state.views ?? []).flatMap(\.messages) + state.aside, of: snoozed,
        in: &state)
      state.checkpoint = .init(kind: "backfill", historyId: profile.historyId, seen: [])
      state.notificationHistoryId = String(
        max(UInt64(observed) ?? 0, UInt64(profile.historyId) ?? 0))
      for index in state.views?.indices ?? 0..<0 {
        state.views?[index].listing = .init(historyId: profile.historyId, seen: [])
      }
      return Step(restart: true, expired: true)
    }
    state.checkpoint = .init(historyId: delta.id)
    state.notificationHistoryId = String(max(UInt64(observed) ?? 0, UInt64(delta.id) ?? 0))
    state.note(delta.added, left: delta.left, more: delta.more)
    if !delta.more { state.historyAhead = nil }
    state.apply(delta.ids, rows: delta.rows)
    let refill =
      state.checkpoint.kind == "backfill"
      || state.views?.contains { $0.listing != nil && !failed.contains($0.label) } == true
    return Step(
      done: !delta.more && !refill,
      arrivals: delta.arrivals, changed: delta.ids, versions: delta.versions,
      moved: delta.moved,
      left: delta.ids.subtracting(
        delta.rows.filter { $0.unread && $0.inView("INBOX") }.map(\.id)))
  }
}

// Gmail as the destination of a move from another connection (ADR 0015, cross-provider Move).
extension GmailReader {
  struct Copy: Equatable {
    let id: String
    let thread: ProviderThread.ID
  }

  // Gmail holds a message with this Message-ID under any label, in Spam or in Trash.
  func holds(_ messageID: String) async throws -> Bool {
    let query = "rfc822msgid:\(messageID) in:anywhere"
    let listing: Listing = try decode(await transport.request(.search(query, pageToken: nil)))
    return !(listing.messages ?? []).isEmpty
  }

  // Nil is a definite refusal: Gmail imported nothing.
  func importCopy(_ bytes: Data, labels: [String]) async throws -> Copy? {
    struct Imported: Decodable {
      let id: String
      let threadId: ProviderThread.ID
    }
    let reply = try await transport.request(.importMessage(bytes, labels: labels))
    if [400, 404, 413].contains(reply.status) { return nil }
    let value: Imported = try decode(reply)
    guard value.id.wholeMatch(of: #/[0-9A-Za-z]+/#) != nil else {
      throw MailboxFailure.unavailable
    }
    return Copy(id: value.id, thread: value.threadId)
  }

  // The messages with this Message-ID that Gmail added after `start` and still holds. Nil when
  // Gmail no longer keeps that history, or it is too long to read, so nothing can be proven.
  func added(after start: String, messageID: String) async throws -> [Copy]? {
    var ids = Set<String>()
    guard
      try await readHistory(
        after: start,
        while: {
          ids.formUnion(($0.messagesAdded ?? []).map(\.message.id))
          return ids.count <= 200
        })
    else { return nil }
    var copies = [Copy]()
    for id in ids.sorted() {
      guard id.wholeMatch(of: #/[0-9A-Za-z]+/#) != nil else { throw MailboxFailure.unavailable }
      let reply = try await reads.metadata(
        GmailMessageID(scope: transport.scope, id: id, threadId: nil), on: transport)
      if reply.status == 404 { continue }
      let value: Metadata = try decode(reply)
      let header = value.payload?.headers?.filter { $0.name.lowercased() == "message-id" }
      guard value.id == id, header?.count == 1,
        header?.first?.value.trimmingCharacters(in: .whitespaces) == "<\(messageID)>"
      else { continue }
      copies.append(Copy(id: id, thread: value.threadId))
    }
    return copies
  }

  /// Whether the message was put into the Inbox, marked as unread or had a label taken off after
  /// `start`, or Gmail no longer keeps that history.
  func mayHaveReturned(_ id: String, after start: String) async throws -> Bool {
    try await !readHistory(after: start) { record in
      record.labelsAdded?.contains { $0.message.id == id && $0.renews } != true
        && record.labelsRemoved?.contains { $0.message.id == id && $0.hasCustom } != true
    }
  }

  /// Returns whether Gmail still keeps its history after `start` and `proceed` took all of it.
  private func readHistory(after start: String, while proceed: (History.Record) -> Bool)
    async throws -> Bool
  {
    var cursor = start
    while true {
      let reply = try await transport.request(.history(after: cursor))
      if reply.status == 404 { return false }
      let page: History = try decode(reply)
      let records = page.history ?? []
      guard var last = UInt64(cursor), let end = UInt64(page.historyId), end >= last,
        page.nextPageToken == nil || !records.isEmpty
      else { throw MailboxFailure.unavailable }
      for record in records {
        guard let id = UInt64(record.id), id > last, id <= end else {
          throw MailboxFailure.unavailable
        }
        last = id
        guard proceed(record) else { return false }
      }
      guard page.nextPageToken != nil else { return true }
      cursor = String(last)
    }
  }

  func message(_ id: String) async throws -> InboxMessage? { try await fetch([id]).rows.first }
}
