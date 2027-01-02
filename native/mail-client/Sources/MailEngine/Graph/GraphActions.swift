import Foundation
import MailDomain

public struct GraphCategory: Decodable, Sendable {
  public enum Failure: Error { case permissionDenied }

  public let id, displayName, color: String

  static func validColor(_ value: String) -> Bool {
    value.wholeMatch(of: #/none|preset([0-9]|1[0-9]|2[0-4])/#) != nil
  }

  public init(from decoder: Decoder) throws {
    struct Stored: Decodable { let id, displayName, color: String }
    let stored = try Stored(from: decoder)
    id = stored.id
    displayName = stored.displayName
    color = stored.color.lowercased()
    guard GraphReader.valid(id), Self.validColor(color) else { throw MailboxFailure.unavailable }
  }

  public static func label(_ name: String) -> String? {
    guard !name.isEmpty, name.utf16.count <= 255,
      !name.unicodeScalars.contains(where: {
        [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
      })
    else { return nil }
    return "CATEGORY_"
      + Data(name.utf8).base64EncodedString()
      .replacing("+", with: "-").replacing("/", with: "_")
      .replacing("=", with: "")
  }

  public static func name(_ label: String) -> String? {
    guard label.hasPrefix("CATEGORY_"), label.utf8.count <= 1029 else { return nil }
    guard let bytes = Data(base64URLEncoded: String(label.dropFirst(9))),
      let name = String(data: bytes, encoding: .utf8),
      self.label(name) == label
    else { return nil }
    return name
  }
}

extension InboxMessage {
  var isLegacySentDraft: Bool {
    draft == nil && labels.contains("SENT") && recipients?.isEmpty == true
  }
}

extension Pending.Change {
  var destination: String? {
    switch kind {
    case .archive: "ARCHIVE"
    case .trash: "TRASH"
    case .spam: "SPAM"
    case .restore, .move: add.first
    default: nil
    }
  }

  var graphValid: Bool {
    switch kind {
    case .label, .unlabel:
      return (kind == .label ? add : remove).count == 1 && (add + remove).count == 1
        && (add + remove).allSatisfy { GraphCategory.name($0) != nil }
    case .move, .restore:
      if kind == .restore, remove == ["SPAM"], add.count == 1 {
        return GraphReader.valid(add[0]) && !["DRAFT", "SPAM", "TRASH"].contains(add[0])
          && !add[0].hasPrefix("CATEGORY_")
      }
      return add.count == 1 && remove.count <= 1 && add != remove
        && (kind == .restore ? add == ["INBOX"] : GraphReader.roles[add[0]] == nil)
        && (add + remove).allSatisfy { GraphReader.valid($0) && !$0.hasPrefix("CATEGORY_") }
    case .star, .unstar: return false
    default: return valid
    }
  }

  func graphApplied(to labels: [String]) -> [String] {
    guard let destination else { return applied(to: labels) }
    return [destination] + labels.filter { $0 == "UNREAD" || $0.hasPrefix("CATEGORY_") }
  }
}

extension GraphReader {
  struct Placement: Decodable {
    let id, parentFolderId: String
    let isRead: Bool
    let isDraft: Bool?
    let categories: [String]
    let changeKey: String?
  }

  // Graph reports Draft status beside the folder, where Gmail has a label for it.
  func membership(
    _ message: InboxMessage, roles: Roles, change: Pending.Change? = nil,
    protectingDrafts: Bool = false
  ) async throws -> (labels: [String], draft: Bool, version: String?)? {
    let id = message.id
    func placement(_ reply: GmailReply) throws -> Placement {
      let value: Placement = try decode(reply, status: reply.status == 201 ? 201 : 200)
      guard value.id == id, Self.valid(value.parentFolderId) else {
        throw MailboxFailure.unavailable
      }
      return value
    }
    func current() async throws -> GmailReply {
      try await request(
        .read(
          Self.root
            + "messages/\(id)?$select=id,parentFolderId,isRead,categories,isDraft,changeKey"))
    }
    let reply: GmailReply
    if let change {
      let operation: GraphRequest
      if let destination = change.destination {
        if Self.roles[destination] != nil && !roles.values.contains(destination) { return nil }
        operation = .move(message: id, folder: Self.roles[destination] ?? destination)
      } else if change.kind == .read || change.kind == .unread {
        operation = .readState(message: id, read: change.kind == .read)
      } else {
        // PATCH replaces the entire list. Preserve categories added elsewhere
        // since the action was enqueued, and never write from partial data.
        let before = try await current()
        if before.status == 404 { return nil }
        var names = try placement(before).categories
        guard let label = (change.add + change.remove).first, let name = GraphCategory.name(label)
        else { return nil }
        if change.kind == .label {
          if !names.contains(name) { names.append(name) }
        } else {
          names.removeAll { $0 == name }
        }
        guard names.allSatisfy({ GraphCategory.label($0) != nil }) else { return nil }
        operation = .categories(message: id, names: names)
      }
      reply = try await request(operation)
      if [400, 404, 405, 422].contains(reply.status) { return nil }
    } else {
      reply = try await current()
      if reply.status == 404 { return nil }
    }
    let result = try placement(reply)
    if protectingDrafts && change == nil && result.isDraft == nil {
      throw MailboxFailure.unavailable
    }
    let folder = roles[result.parentFolderId] ?? result.parentFolderId
    let labels =
      [folder] + (result.isRead ? [] : ["UNREAD"])
      + result.categories.compactMap(GraphCategory.label)
    return (labels, result.isDraft == true, result.changeKey)
  }

  /// When the message was last changed, by anyone.
  func modified(_ id: String) async throws -> String {
    struct Change: Decodable { let lastModifiedDateTime: String }
    let change: Change = try decode(
      await request(
        .read(Self.root + "messages/\(id)?$select=id,parentFolderId,lastModifiedDateTime")))
    return change.lastModifiedDateTime
  }

  private static func kql(_ query: String) -> String {
    if query.contains("\"") { return query }
    var terms = [String](), days = [String]()
    for word in query.split(whereSeparator: \.isWhitespace) {
      let lower = word.lowercased()
      if lower == "has:attachment" { terms.append("hasAttachments:true"); continue }
      if let match = lower.wholeMatch(
        of: #/(after|before):([0-9]{4})([-\/])([0-9]{1,2})\3([0-9]{1,2})/#),
        let month = Int(match.4), let day = Int(match.5)
      {
        let date = String(format: "%@-%02d-%02d", String(match.2), month, day)
        if let parsed = try? Date.ISO8601FormatStyle().parse(date + "T00:00:00Z"),
          parsed.ISO8601Format().hasPrefix(date)
        {
          days.append((match.1 == "after" ? "received>=" : "received<") + date)
          continue
        }
      }
      terms.append(String(word))
    }
    if !days.isEmpty {
      terms.append(days.count > 1 ? "(" + days.joined(separator: " AND ") + ")" : days[0])
    }
    return terms.joined(separator: " ")
  }

  /// About 1,000 matches, from `link` on. `limited` says that Graph ended at that limit without
  /// another link.
  func search(_ query: String, roles: Roles, page link: String?) async throws -> (
    rows: [InboxMessage], next: String?, limited: Bool
  ) {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return ([], nil, false)
    }
    let escaped = Self.kql(query).replacing(scalar: "\\", with: "\\\\")
      .replacing(scalar: "\"", with: "\\\"")
    guard let term = "\"\(escaped)\"".addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    else { throw MailboxFailure.unavailable }
    var url =
      link ?? Self.root
      + "messages?$search=\(term)&$select=\(Self.addressed),parentFolderId&$top=50"
    var rows = [String: InboxMessage]()
    var visited = Set<String>()
    for _ in 0..<200 {
      guard visited.insert(url).inserted else { throw MailboxFailure.unavailable }
      let page: Page<Message> = try decode(await request(.read(url)))
      try Self.check(page.next, path: "messages")
      for item in page.value {
        guard let parent = item.parentFolderId, Self.valid(parent) else {
          throw MailboxFailure.unavailable
        }
        rows[item.id] = try item.row(roles[parent] ?? parent)
      }
      guard let next = page.next, rows.count < 1000 else {
        return (
          rows.values.sorted(by: InboxMessage.newer), page.next,
          page.next == nil && rows.count >= 1000
        )
      }
      url = next
    }
    throw MailboxFailure.unavailable
  }
}
