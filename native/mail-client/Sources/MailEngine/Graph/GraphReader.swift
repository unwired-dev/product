import Foundation
import MailDomain

// Match microsoft-graph.ts and the vault's own-mailbox allowlist. Continuations
// are opaque, but they must still name this operation and this folder.
struct GraphReader: Sendable {
  let transport: any GraphTransport
  let reads: ReadScheduler

  static let root = "https://graph.microsoft.com/v1.0/me/"
  static let roles = [
    "INBOX": "inbox", "ARCHIVE": "archive", "TRASH": "deleteditems", "SPAM": "junkemail",
    "DRAFT": "drafts", "SENT": "sentitems", "OUTBOX": "outbox",
  ]
  typealias Roles = [String: String]

  // These checks run for every folder of each saved document. Swift parses a regex literal again on
  // each use, which took most of that time.
  static func valid(_ id: String) -> Bool { id.utf8.count <= 512 && named(id) }

  static func named(_ id: some StringProtocol) -> Bool {
    !id.isEmpty
      && id.utf8.allSatisfy {
        switch $0 {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
          UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "="),
          UInt8(ascii: "-"):
          true
        default: false
        }
      }
  }

  static func path(_ view: String) -> String {
    "mailFolders/" + (roles[view] ?? view)
  }

  static func resource(_ url: String) throws -> String {
    guard url.hasPrefix(root), url.utf8.count <= 16_384, !url.contains("#"),
      !url.contains(where: \.isWhitespace), let query = url.firstIndex(of: "?"),
      url.index(after: query) < url.endIndex
    else { throw MailboxFailure.unavailable }
    var path = String(url[..<query].dropFirst(root.count))
    let lowercase = "mailfolders"
    if path.hasPrefix(lowercase) { path = "mailFolders" + path.dropFirst(lowercase.count) }
    guard path.hasPrefix("mailFolders('") else { return path }
    return
      path.replacing(#/^mailFolders\('([a-zA-Z0-9_=-]+)'\)/#) { "mailFolders/" + $0.1 }
  }

  static func check(_ url: String?, path: String, roles: Roles = [:]) throws {
    guard let url else { return }
    let actual = try resource(url)
    if actual == path { return }
    let parts = actual.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count >= 2, parts[0] == "mailFolders", let role = roles[String(parts[1])],
      Self.path(role) + parts.dropFirst(2).map({ "/" + $0 }).joined() == path
    else { throw MailboxFailure.unavailable }
  }

  func request(_ operation: GraphRequest) async throws -> GmailReply {
    try Task.checkCancellation()
    let reply = try await reads.metadata { try await transport.graph(operation) }
    try Task.checkCancellation()
    if reply.status == 401 || reply.status == 403 { throw MailboxFailure.authorizationRequired }
    return reply
  }

  func decode<T: Decodable>(_ reply: GmailReply, status: Int = 200) throws -> T {
    guard reply.status == status,
      let value = try? JSONDecoder().decode(T.self, from: Data(reply.body.utf8))
    else { throw MailboxFailure.unavailable }
    return value
  }

  struct Page<Item: Decodable>: Decodable {
    let value: [Item]
    let next, delta: String?
    enum CodingKeys: String, CodingKey {
      case value, next = "@odata.nextLink", delta = "@odata.deltaLink"
    }
  }

  struct ID: Decodable { let id: String }
  struct Change: Decodable {
    struct Removal: Decodable {}
    let id: String
    let removed: Removal?
    enum CodingKeys: String, CodingKey { case id, removed = "@removed" }
  }
  struct Folder: Decodable {
    let id, displayName: String
    let childFolderCount: Int?
  }

  func discover() async throws -> Roles {
    var roles = Roles()
    for (role, name) in Self.roles.sorted(by: { $0.key < $1.key }) {
      let reply = try await request(.read(Self.root + "mailFolders/\(name)?$select=id"))
      if reply.status == 404 { continue }
      let folder: ID = try decode(reply)
      guard Self.valid(folder.id), roles[folder.id] == nil else { throw MailboxFailure.unavailable }
      roles[folder.id] = role
    }
    return roles
  }

  static func folders(_ parent: String? = nil) -> String {
    root + "mailFolders" + (parent.map { "/\($0)/childFolders" } ?? "")
      + "?$select=id,displayName,childFolderCount&$top=100"
  }

  func catalog(_ roles: Roles) async throws -> (labels: [GmailLabel], limited: Bool) {
    var queue: [(url: String, path: [String], inbox: Bool)] = [(Self.folders(), [], false)]
    var seen = Set<String>(), labels = [GmailLabel]()
    var limited = false
    while !queue.isEmpty, labels.count < 250 {
      let parent = queue.removeFirst()
      let page: Page<Folder> = try decode(await request(.read(parent.url)))
      if page.next != nil { limited = true }
      for folder in page.value {
        guard Self.valid(folder.id), !folder.id.hasPrefix("CATEGORY_"), !folder.displayName.isEmpty,
          (folder.childFolderCount ?? 0) >= 0
        else { throw MailboxFailure.unavailable }
        guard seen.insert(folder.id).inserted else { limited = true; continue }
        let path = parent.path + [folder.displayName]
        if roles[folder.id] == nil {
          labels.append(
            .init(
              id: folder.id, name: path.joined(separator: " / "), path: path,
              inboxPath: parent.inbox))
        }
        if (folder.childFolderCount ?? 0) > 0 {
          queue.append((Self.folders(folder.id), path, parent.inbox || roles[folder.id] == "INBOX"))
        }
      }
    }
    return (
      labels.prefix(250).sorted { $0.name < $1.name },
      limited || !queue.isEmpty || labels.count > 250
    )
  }

  static let listed =
    "id,conversationId,receivedDateTime,subject,bodyPreview,from,isRead,categories,hasAttachments,isDraft"
  static let addressed = listed + ",toRecipients,ccRecipients,bccRecipients,sentDateTime"
  static func fields(_ view: String, history: Bool = false) -> String {
    if view == "SENT" { return addressed }
    return view == "INBOX" && !history ? listed + ",internetMessageHeaders,changeKey" : listed
  }

  struct Message: Decodable {
    struct Person: Decodable {
      struct Address: Decodable { let name, address: String? }
      let emailAddress: Address
    }
    struct Header: Decodable { let name, value: String }
    let id, receivedDateTime: String
    let conversationId, subject, bodyPreview, parentFolderId, sentDateTime, changeKey: String?
    let isRead, isDraft, hasAttachments: Bool?
    let categories: [String]?
    let from: Person?
    let toRecipients, ccRecipients, bccRecipients: [Person]?
    let internetMessageHeaders: [Header]?

    func row(_ view: String) throws -> InboxMessage {
      func date(_ string: String) throws -> String {
        guard let date = try? Date.ISO8601FormatStyle().parse(string) else {
          throw MailboxFailure.unavailable
        }
        return date.ISO8601Format(.init(includingFractionalSeconds: true))
      }
      guard valid(id), valid(view) else { throw MailboxFailure.unavailable }
      let address =
        from?.emailAddress.address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let name = from?.emailAddress.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let labels =
        [view] + (isRead == false ? ["UNREAD"] : [])
        + (categories ?? []).compactMap(GraphCategory.label)
      let recipients = (toRecipients ?? []) + (ccRecipients ?? []) + (bccRecipients ?? [])
      var seen = Set<String>()
      let addresses = recipients.compactMap { $0.emailAddress.address?.lowercased() }
        .filter { !$0.isEmpty && seen.insert($0).inserted }
      let list = internetMessageHeaders.map {
        $0.first { $0.name.lowercased() == "list-id" }?.value.firstMatch(of: #/<([^<>\s]+)>/#)?.1
          .lowercased() ?? ""
      }
      var message = try InboxMessage(
        id: id, thread: conversationId.flatMap(ProviderThread.ID.init) ?? .init(rawValue: id),
        sender: name.isEmpty ? address : name, address: address, subject: subject ?? "",
        preview: bodyPreview ?? "",
        receivedAt: date(receivedDateTime), labels: labels,
        recipients: view == "SENT" ? addresses : nil,
        attachment: hasAttachments == true ? true : nil, list: list,
        draft: isDraft == true ? true : nil,
        sentAt: view == "SENT" ? date(sentDateTime ?? receivedDateTime) : nil)
      let from = (internetMessageHeaders ?? []).filter { $0.name.lowercased() == "from" }
      if from.count > 1 || from.contains(where: { GmailReader.namesSeveral($0.value) }) {
        message.severalSenders = true
      }
      return message
    }
  }

  func listing(
    _ view: String, roles: Roles, until: String? = nil, scan: String? = nil,
    history: Bool = false, top: Int = 200
  )
    async throws -> (rows: [InboxMessage], versions: [String: String], next: String?)
  {
    let path = Self.path(view) + "/messages"
    let fields = Self.fields(view, history: history)
    let limit = history ? 50 : top
    var url =
      scan ?? Self.root + path + "?$select=\(fields)&$orderby=receivedDateTime%20desc&$top=\(limit)"
      + (until.map { "&$filter=receivedDateTime%20le%20\($0)" } ?? "")
    var rows = [String: InboxMessage](), versions = [String: String]()
    for _ in 0..<200 {
      try Self.check(url, path: path, roles: roles)
      let reply = try await request(.read(url))
      if reply.status == 404 { throw Missing.folder }
      let page: Page<Message> = try decode(reply)
      try Self.check(page.next, path: path, roles: roles)
      for item in page.value {
        rows[item.id] = try item.row(view)
        versions[item.id] = item.changeKey
      }
      guard page.next != url else { throw MailboxFailure.unavailable }
      if history || page.next == nil || rows.count >= limit {
        return (
          Array(rows.values.sorted(by: InboxMessage.newer).prefix(history ? rows.count : limit)),
          versions, page.next
        )
      }
      guard let next = page.next else { throw MailboxFailure.unavailable }
      url = next
    }
    throw MailboxFailure.unavailable
  }

  enum Missing: Error {
    case folder
    /// Mail is in these folders, which the list of folders does not have.
    case listed(Set<String>)
  }
  struct Delta {
    let ids: Set<String>
    /// Those that left the folder. They can be back by now.
    let removed: Set<String>
    let link: String
    let final: Bool
  }

  func delta(_ view: String, link: String?, roles: Roles) async throws -> Delta? {
    let path = Self.path(view) + "/messages/delta"
    try Self.check(link, path: path, roles: roles)
    let url = link ?? Self.root + path + "?$select=\(Self.listed)&$orderby=receivedDateTime%20desc"
    let reply = try await request(.read(url))
    if reply.status == 404 { throw Missing.folder }
    if link != nil && [400, 410].contains(reply.status) { return nil }
    let page: Page<Change> = try decode(reply)
    guard page.next != url, let continuation = page.next ?? page.delta,
      (page.next == nil) != (page.delta == nil),
      page.value.allSatisfy({ Self.valid($0.id) })
    else { throw MailboxFailure.unavailable }
    try Self.check(continuation, path: path, roles: roles)
    return Delta(
      ids: Set(page.value.map(\.id)),
      removed: Set(page.value.filter { $0.removed != nil }.map(\.id)),
      link: continuation, final: page.next == nil)
  }

  // A delta can repeat, partially describe or remove the same immutable ID.
  // Read its placement now, even for a tombstone. A move can win that read.
  func changed(_ ids: Set<String>, view: String, roles: Roles) async throws
    -> (rows: [InboxMessage], versions: [String: String])
  {
    let found = try await placed(
      ids, in: Self.path(view) + "/", fields: Self.fields(view), views: [view], roles: roles)
    var versions = [String: String]()
    for (row, version) in found { versions[row.id] = version }
    return (found.map(\.row), versions)
  }

  /// Reads these messages in the folder that each is in now, if it is one of `views` or without
  /// those.
  func placed(
    _ ids: Set<String>, in path: String = "", fields: String = Self.addressed,
    views: Set<String>? = nil, roles: Roles
  ) async throws -> [(row: InboxMessage, version: String?)] {
    try await withThrowingTaskGroup(of: (InboxMessage, String?)?.self) { group in
      var remaining = ids.makeIterator()
      func add() {
        guard let id = remaining.next() else { return }
        group.addTask {
          let reply = try await request(
            .read(Self.root + path + "messages/\(id)?$select=\(fields),parentFolderId"))
          if reply.status == 404 { return nil }
          let message: Message = try decode(reply)
          guard message.id == id, let parent = message.parentFolderId, Self.valid(parent) else {
            throw MailboxFailure.unavailable
          }
          let view = roles[parent] ?? parent
          return views?.contains(view) != false ? try (message.row(view), message.changeKey) : nil
        }
      }
      for _ in 0..<4 { add() }
      var rows = [(InboxMessage, String?)]()
      for try await found in group {
        if let found { rows.append(found) }
        add()
      }
      return rows
    }
  }
}
