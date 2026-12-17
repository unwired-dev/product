import Foundation
import MailDomain

/// The view stored by profile-windows.ts. A missing connection must never widen a saved query.
public enum MailView: Sendable, Equatable {
  public enum Role: String, Sendable, Codable {
    case sent = "SENT", archive = "ARCHIVE", all = "ALL_MAIL", spam = "SPAM", trash = "TRASH"
  }
  case inboxes, pins, unified(Role), folder(connection: String, name: String)
}

extension MailboxWorker.Row {
  // The maintained Pins record identifies IMAP by UIDVALIDITY, UID and folder.
  var pinKey: String { imap == nil && !message.threadId.isEmpty ? message.threadId : message.id }
}

public struct MailboxProjection: Sendable {
  package init() {}

  public struct ThreadID: Sendable, Hashable {
    public let scope: MailboxScope
    public let profile, thread: String
  }

  public struct PinID: Sendable, Hashable {
    let scope: MailboxScope
    let profile, key: String
  }

  public struct ID: Sendable, Hashable {
    public let thread: ThreadID
    public let message, receivedAt: String
  }

  public struct Row: Identifiable, Sendable {
    public let id: ID
    public var message: InboxMessage { source.message }
    public var pin: PinID { .init(scope: id.thread.scope, profile: id.thread.profile, key: source.pinKey) }
    public let savedBody: Bool?
    let source: MailboxWorker.Row

    init(_ row: MailboxWorker.Row, scope: MailboxScope, profile: String, savedBody: Bool? = nil) {
      source = row
      self.savedBody = savedBody
      let message = row.message
      id = ID(thread: ThreadID(scope: scope, profile: profile, thread: message.threadId.isEmpty ? message.id : message.threadId),
        message: message.id, receivedAt: message.receivedAt)
    }

    static func newer(_ a: Self, _ b: Self) -> Bool {
      if a.message.receivedAt != b.message.receivedAt { return a.message.receivedAt > b.message.receivedAt }
      let left = a.id.thread.scope.connection.id, right = b.id.thread.scope.connection.id
      return left == right ? a.message.id > b.message.id : left < right
    }
  }

  public enum Server: Sendable, Equatable {
    case offline, searching, complete, limited, failed(MailboxFailure)
  }

  public struct Coverage: Sendable {
    public let scope: MailboxScope
    public internal(set) var folders = [String]()
    public internal(set) var dropped = false
    public internal(set) var downloaded = 0
    public internal(set) var total: Int?
    public internal(set) var complete = false
    public internal(set) var failedFolders = Set<String>()
    public internal(set) var failure: MailboxFailure?
    public internal(set) var savedBodies = 0
    public internal(set) var checkedBodies = 0
    public internal(set) var bodyFailure = false
    public internal(set) var server: Server = .offline
    public internal(set) var cacheOnly = true
    public internal(set) var paused = false
    public internal(set) var pending = 0
    var canArchive = false
    var canTrash = false
    var excludedFromTrash = Set<String>()
  }

  public internal(set) var rows = [Row]()
  public internal(set) var online = [Row]()
  public internal(set) var coverage = [Coverage]()
  public var unread: Int { rows.count { $0.message.unread } }
  public var threads: [ThreadID: [Row]] { Dictionary(grouping: rows + online, by: \.id.thread) }
}

extension InboxState {
  // Resolve roles from provider evidence only. A virtual IMAP folder may also contain Junk.
  func route(_ view: MailView, roles: Set<String>, choices: [String: String]) -> [String] {
    let folders = imap?.folders.resolving(choices).filter(\.selectable)
    let custom = (labels ?? []).map(\.id)
    let graphViews = roles.union((views ?? []).map(\.label)).union((graphHistory?.folders ?? []).map(\.folder))
    let offered = isGraph ? graphViews.union(custom) : Set(custom + ["ALL_MAIL", "ARCHIVED", "SENT", "SPAM", "TRASH"])
    switch view {
    case .inboxes: return ["INBOX"]
    case .pins:
      if let folders { return folders.map(\.name) }
      return ["INBOX"] + offered.sorted().filter { $0 != "INBOX" }
    case .folder(_, let name):
      if name == "INBOX" { return [name] }
      if let folders { return folders.contains { $0.name.utf8.elementsEqual(name.utf8) } ? [name] : ["INBOX"] }
      return offered.contains(name) ? [name] : ["INBOX"]
    case .unified(let role):
      if let folders {
        if role == .all {
          guard !folders.contains(where: { $0.roles.contains("all") }),
            folders.unique("junk") != nil, folders.unique("trash") != nil else { return [] }
          return folders.filter { Set($0.roles).isDisjoint(with: ["junk", "trash", "flagged"]) }.map(\.name)
        }
        let key = role == .spam ? "junk" : role.rawValue.lowercased()
        guard let name = folders.unique(key),
          !folders.contains(where: { $0.name == name && $0.roles.contains("all") }) else { return [] }
        return [name]
      }
      if !isGraph { return [role == .archive ? "ARCHIVED" : role.rawValue] }
      if role == .all { return ["INBOX"] + offered.subtracting(["INBOX", "SPAM", "TRASH"]).sorted() }
      return graphViews.contains(role.rawValue) ? [role.rawValue] : []
    }
  }
}

extension MailboxProjection {
  init(inboxes: [MailboxWorker.Snapshot], profile: String, failures: [Coverage]) {
    coverage = failures
    for inbox in inboxes {
      let scope = inbox.revision.scope
      rows += inbox.rows.map { Row($0, scope: scope, profile: profile) }
      var status = Coverage(scope: scope)
      status.folders = ["INBOX"]
      status.pending = inbox.pending
      status.canArchive = inbox.canArchive
      status.canTrash = inbox.canTrash
      status.cacheOnly = inbox.cacheOnly
      status.paused = inbox.paused
      status.failedFolders = inbox.failedFolders
      status.downloaded = inbox.downloaded
      status.total = inbox.total
      status.complete = inbox.complete && inbox.failedFolders.isEmpty
      coverage.append(status)
    }
    rows.sort(by: Row.newer)
  }

  package func canTrash(_ row: Row) -> Bool {
    guard let status = coverage.first(where: { $0.scope == row.id.thread.scope }),
      !status.cacheOnly, status.failure == nil, status.canTrash, row.message.draft != true,
      !row.message.inView("TRASH"), !row.message.inView("SPAM") else { return false }
    return row.source.imap.map { !status.excludedFromTrash.contains($0.folder) } ?? true
  }

  package func canArchive(_ id: ID) -> Bool {
    coverage.contains { $0.scope == id.thread.scope && !$0.cacheOnly && $0.canArchive }
  }

  package var pending: Int { coverage.reduce(0) { $0 + $1.pending } }
  package var cacheOnly: Bool { coverage.allSatisfy(\.cacheOnly) }
}
