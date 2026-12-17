import Foundation
import MailDomain

/// The view stored by profile-windows.ts. A missing connection must never widen a saved query.
public enum MailView: Sendable, Equatable {
  public enum Role: String, Sendable, Codable {
    case sent = "SENT"
    case archive = "ARCHIVE"
    case all = "ALL_MAIL"
    case spam = "SPAM"
    case trash = "TRASH"
  }
  case inboxes, pins, unified(Role), folder(connection: String, name: String)
}

extension MailboxWorker.Row {
  // The maintained Pins record identifies IMAP by UIDVALIDITY, UID and folder.
  var pinKey: String { imap == nil && !message.threadId.isEmpty ? message.threadId : message.id }
}

public struct MailboxProjection: Sendable {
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
    public var pin: PinID {
      .init(scope: id.thread.scope, profile: id.thread.profile, key: source.pinKey)
    }
    public let savedBody: Bool?
    let source: MailboxWorker.Row

    init(_ row: MailboxWorker.Row, scope: MailboxScope, profile: String, savedBody: Bool? = nil) {
      source = row
      self.savedBody = savedBody
      let message = row.message
      id = ID(
        thread: ThreadID(
          scope: scope, profile: profile,
          thread: message.threadId.isEmpty ? message.id : message.threadId),
        message: message.id, receivedAt: message.receivedAt)
    }

    static func newer(_ a: Self, _ b: Self) -> Bool {
      if a.message.receivedAt != b.message.receivedAt {
        return a.message.receivedAt > b.message.receivedAt
      }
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
    public internal(set) var refreshing = false
    public internal(set) var syncFailure: MailboxFailure?
    var downloading = false
    var pages = 0
    var revision: Int?
    package internal(set) var revealed = 0
    public internal(set) var pending = 0
    var destinations = [GmailLabel]()
    var canArchive = false
    var canTrash = false
    var excludedFromTrash = Set<String>()
  }

  public internal(set) var rows = [Row]()
  public internal(set) var online = [Row]()
  public internal(set) var coverage = [Coverage]()
  package struct Page: Sendable, Equatable {
    let subscription: UUID
    let index: Int
  }
  package internal(set) var nextPage: Page?
  public var unread: Int { rows.count { $0.message.unread } }
  public var threads: [ThreadID: [Row]] { Dictionary(grouping: rows + online, by: \.id.thread) }
}

extension InboxState {
  // Resolve roles from provider evidence only. A virtual IMAP folder may also contain Junk.
  func route(_ view: MailView, roles: Set<String>, choices: [String: String]) -> [String] {
    let folders = imap?.folders.resolving(choices).filter(\.selectable)
    let custom = (labels ?? []).map(\.id)
    let graphViews = roles.union((views ?? []).map(\.label)).union(
      (graphHistory?.folders ?? []).map(\.folder))
    let offered =
      isGraph
      ? graphViews.union(custom) : Set(custom + ["ALL_MAIL", "ARCHIVED", "SENT", "SPAM", "TRASH"])
    switch view {
    case .inboxes: return ["INBOX"]
    case .pins:
      if let folders { return folders.map(\.name) }
      return ["INBOX"] + offered.sorted().filter { $0 != "INBOX" }
    case .folder(_, let name):
      if name == "INBOX" { return [name] }
      if let folders {
        return folders.contains { $0.name.utf8.elementsEqual(name.utf8) } ? [name] : ["INBOX"]
      }
      return offered.contains(name) ? [name] : ["INBOX"]
    case .unified(let role):
      if let folders {
        if role == .all {
          guard !folders.contains(where: { $0.roles.contains("all") }),
            folders.unique("junk") != nil, folders.unique("trash") != nil
          else { return [] }
          return folders.filter { Set($0.roles).isDisjoint(with: ["junk", "trash", "flagged"]) }
            .map(\.name)
        }
        let key = role == .spam ? "junk" : role.rawValue.lowercased()
        guard let name = folders.unique(key),
          !folders.contains(where: { $0.name == name && $0.roles.contains("all") })
        else { return [] }
        return [name]
      }
      if !isGraph { return [role == .archive ? "ARCHIVED" : role.rawValue] }
      if role == .all {
        return ["INBOX"] + offered.subtracting(["INBOX", "SPAM", "TRASH"]).sorted()
      }
      return graphViews.contains(role.rawValue) ? [role.rawValue] : []
    }
  }
}

extension MailboxProjection {
  init(inbox: MailboxWorker.Snapshot, profile: String) {
    coverage = [inbox.coverage]
    rows = inbox.rows.map { Row($0, scope: inbox.revision.scope, profile: profile) }
  }

  init(failure: MailboxFailure, scope: MailboxScope) {
    coverage = [Coverage(scope: scope, failure: failure)]
  }

  init(parts: [MailboxProjection], subscription: UUID, pages: Int) {
    coverage = parts.flatMap(\.coverage)
    rows = parts.flatMap(\.rows).sorted(by: Row.newer)
    if coverage.contains(where: { $0.revealed < $0.pages }) {
      nextPage = Page(subscription: subscription, index: pages + 1)
    }
  }

  public enum SyncStatus: Equatable, Sendable {
    case idle
    case updating(count: Int, percent: Int?)
    case paused(count: Int, until: Int64?)
    case attention(count: Int)
  }

  /// Only the connections in this projection participate. Count a connection once,
  /// even if a failed storage read hides a previous Gmail pause.
  public var syncStatus: SyncStatus {
    var failures = 0, limits = 0, updating = 0
    var until: Int64?
    var downloaded = 0.0, total = 0.0
    for item in coverage {
      if item.failure != nil || !item.failedFolders.isEmpty {
        failures += 1
      } else if case .gmailLimit(let deadline) = item.syncFailure {
        limits += 1
        until = deadline
      } else if item.syncFailure != nil || item.paused {
        failures += 1
      } else if item.refreshing || item.downloading {
        updating += 1
        if item.downloading, let size = item.total, size > 0 {
          downloaded += Double(min(item.downloaded, size))
          total += Double(size)
        }
      }
    }
    if failures > 0 { return .attention(count: failures + limits) }
    if limits > 0 { return .paused(count: limits, until: limits == 1 ? until : nil) }
    guard updating > 0 else { return .idle }
    return .updating(count: updating, percent: total > 0 ? Int(downloaded * 100 / total) : nil)
  }

  package var needsAttention: Bool {
    if case .attention = syncStatus { return true }
    return false
  }

  package func canArchive(_ row: Row) -> Bool {
    row.message.draft != true && row.message.inView("INBOX")
      && coverage.contains { $0.scope == row.id.thread.scope && !$0.cacheOnly && $0.canArchive }
  }

  package func destinations(for row: Row) -> [GmailLabel] {
    guard row.message.draft != true, row.message.inView("INBOX"),
      let status = coverage.first(where: { $0.scope == row.id.thread.scope }),
      !status.cacheOnly, status.failure == nil
    else { return [] }
    return status.destinations.filter { $0.id != "INBOX" && !row.message.labels.contains($0.id) }
  }

  package func canTrash(_ row: Row) -> Bool {
    coverage.contains { status in
      status.scope == row.id.thread.scope && !status.cacheOnly && status.failure == nil
        && status.canTrash
        && row.message.draft != true && !row.message.inView("TRASH") && !row.message.inView("SPAM")
        && row.source.imap.map { !status.excludedFromTrash.contains($0.folder) } != false
    }
  }

  package var pending: Int { coverage.reduce(0) { $0 + $1.pending } }
  package var cacheOnly: Bool { coverage.allSatisfy(\.cacheOnly) }
}
