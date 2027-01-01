import Foundation
import MailContent
import MailDomain

// Gmail matches a unique boundary in the newest 20 Sent messages. Graph
// filters Sent Items by frozen Message-ID and must return one complete result.
@MainActor struct DeliveryReconciler {
  let vault: any DeliveryOperations

  /// A Sent reply that cannot be read, so it says nothing about whether the message was sent.
  struct MalformedReply: Error {}

  private func decode<T: Decodable>(_ reply: GmailReply) throws(MalformedReply) -> T {
    do { return try JSONDecoder().decode(T.self, from: Data(reply.body.utf8)) } catch {
      throw MalformedReply()
    }
  }

  private struct GraphPage: Decodable {
    let value: [GraphReader.ID]
    enum CodingKeys: String, CodingKey {
      case value
      case next = "@odata.nextLink"
    }

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: CodingKeys.self)
      guard !fields.contains(.next) else { throw MalformedReply() }
      value = try fields.decode([GraphReader.ID].self, forKey: .value)
    }
  }

  // SMTP ambiguity permits a lookup only. APPEND requires a durable acceptance.
  func sentCopy(
    _ entry: OutboxEntry, from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async throws -> String? {
    guard let smtp = vault as? any SMTPDelivery, let id = entry.messageId,
      mailbox.provider == .imap
    else { throw DraftFailure.invalid }
    let reader = IMAPReader(transport: try smtp.imap(mailbox))
    return try await reader.session { session in
      guard let folder = try await session.listing().folders.unique("sent") else {
        throw DeliveryFailure.sentFolder
      }
      let matches: IMAPReader.Matches = try await session.read(.sent(folder, messageID: id))
      try matches.validate(limit: 2)
      guard permitted(), try vault.sender(mailbox.connection) == mailbox else {
        throw DraftFailure.stale
      }
      if entry.state != .filing { return matches.total == 1 ? id : nil }
      if matches.total == 0 {
        try await smtp.append(entry.message, folder: folder, session: session.id, from: mailbox) {
          permitted() && (try? vault.sender(mailbox.connection)) == mailbox
        }
      }
      return id
    }
  }

  private struct ID: Decodable { let id: String }
  private struct Page: Decodable { let messages: [ID]? }
  private struct Metadata: Decodable {
    struct Payload: Decodable {
      struct Header: Decodable { let name, value: String }
      let headers: [Header]?
    }
    let id: String
    let payload: Payload
  }

  func find(
    _ entry: OutboxEntry, from mailbox: DeliveryMailbox, permitted: @escaping @MainActor () -> Bool
  ) async throws -> String? {
    if mailbox.provider == .imap {
      return try await sentCopy(entry, from: mailbox, permitted: permitted)
    }
    return try await find(
      boundary: entry.boundary, messageId: entry.messageId, from: mailbox, permitted: permitted)
  }

  func find(
    boundary: String?, messageId: String?, from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async throws -> String? {
    guard permitted(), try vault.sender(mailbox.connection) == mailbox else {
      throw DraftFailure.stale
    }
    if mailbox.provider == .microsoft {
      guard let id = messageId,
        id.wholeMatch(of: #/[a-zA-Z0-9_.-]{1,200}@[a-zA-Z0-9_.-]{1,200}/#) != nil
      else { return nil }
      let path = GraphReader.root + GraphReader.path("SENT") + "/messages"
      let url = path + "?$filter=internetMessageId%20eq%20'%3C\(id)%3E'&$select=id&$top=2"
      let reply = try await vault.graphSent(mailbox, url: url)
      guard permitted(), try vault.sender(mailbox.connection) == mailbox, reply.status == 200
      else { return nil }
      let page: GraphPage = try decode(reply)
      guard page.value.count == 1, GraphReader.valid(page.value[0].id) else { return nil }
      return page.value[0].id
    }
    guard let boundary else { return nil }
    let reply = try await vault.sent(mailbox, message: nil)
    guard reply.status == 200 else { return nil }
    let page: Page = try decode(reply)
    let ids = page.messages ?? []
    guard ids.count <= 20, Set(ids.map(\.id)).count == ids.count else { return nil }
    var match: String?
    for item in ids {
      guard permitted(), try vault.sender(mailbox.connection) == mailbox,
        item.id.wholeMatch(of: #/[a-zA-Z0-9]{1,100}/#) != nil
      else { return nil }
      let evidence = try await vault.sent(mailbox, message: item.id)
      if evidence.status == 404 { continue }
      guard evidence.status == 200 else { return nil }
      let message: Metadata = try decode(evidence)
      guard message.id == item.id else { return nil }
      let types = (message.payload.headers ?? []).filter { $0.name.lowercased() == "content-type" }
      guard types.count <= 1 else { return nil }
      if let type = types.first, try multipartBoundary(type.value) == boundary {
        guard match == nil else { return nil }
        match = item.id
      }
    }
    guard try vault.sender(mailbox.connection) == mailbox else { return nil }
    return match
  }
}

enum DeliveryAnswer {
  case accepted
  case sent(String?)
  case failed(DeliveryFailure)
  case queued(DeliveryFailure)
  case unknown

  /// Whether the provider is known not to have the message.
  var isRefusal: Bool {
    switch self {
    case .failed, .queued: true
    case .accepted, .sent, .unknown: false
    }
  }

  init(_ result: Submission, provider: DeliveryProvider) {
    switch result {
    case .unavailable: self = .queued(.offline)
    case .authorization: self = .failed(.authorization)
    case .assets: self = .failed(.assets)
    case .tooLarge: self = .failed(.tooLarge)
    case .unknown: self = .unknown
    case .response(let reply):
      switch reply.status {
      case 200...299:
        struct Accepted: Decodable { let id: String }
        let id = try? JSONDecoder().decode(Accepted.self, from: Data(reply.body.utf8)).id
        self = provider == .imap ? .accepted : .sent(id == "" ? nil : id)
      case 429: self = .queued(.rateLimited)
      case 403 where provider == .gmail && reply.gmailLimit != nil: self = .queued(.rateLimited)
      case 401, 403: self = .failed(.authorization)
      case 413: self = .failed(.tooLarge)
      case 400...499: self = .failed(.refused)
      default: self = .unknown
      }
    }
  }
}
