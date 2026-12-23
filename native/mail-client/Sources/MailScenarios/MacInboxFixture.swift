import Foundation
import MailDomain

/// Two independently mutable inboxes for the Mac window and Profile journeys.
public enum MacInboxFixture: String, CaseIterable, Sendable {
  case personal, work

  public var address: String { self == .personal ? "mara.novak@gmail.com" : "mara@example.test" }

  public var scope: MailboxScope { scope(empty: false) }

  private func scope(empty: Bool) -> MailboxScope {
    MailboxScope(
      account: empty ? "mac-no-mail" : "mac-design", connection: .init(stringLiteral: rawValue),
      epoch: "1", generation: "1", profile: rawValue)
  }

  /// The lifecycle workload takes precedence over design flags at launch. The design's iCloud
  /// mailbox comes with both fixtures.
  public static func seedsDrafts(for active: [MailboxScope]) -> Bool {
    Set(allCases.map(\.scope)).isSubset(of: active)
  }

  /// The empty Work fixture removes the provider, not the owner of existing local edits.
  public static func draftScopes(for active: [MailboxScope]) -> [MailboxScope] {
    guard active.first?.account == personal.scope.account else { return active }
    let fixtures = allCases.map(\.scope)
    return fixtures + active.filter { !fixtures.contains($0) }
  }

  /// The Travel label's ID.
  static let travel = "Label_1"

  var labels: [[String: String]] {
    (self == .personal ? ["Receipts", "Travel"] : ["Family"]).enumerated().map {
      ["id": "Label_\($0.offset)", "name": $0.element]
    }
  }

  public func provider(
    trace: PilotTrace, directory: URL, empty: Bool = false, recovery: MacRecoveryFixture? = nil
  ) throws -> any GmailTransport {
    try DesignMailbox(
      fixture: self, scope: scope(empty: empty), target: trace.target,
      file: directory.appending(path: rawValue + "-labels.json"),
      unread: self == .personal ? trace.designUnreadIDs : ["work0"],
      travel: self == .personal ? trace.designTravelIDs : [],
      offline: recovery == nil ? nil : MacRecoveryFixture.lease)
  }

  public func seed(trace: PilotTrace, empty: Bool = false) throws -> (
    document: String, bodies: [String: String]
  ) {
    if empty { return (try document([]), [:]) }
    if self == .personal { return try trace.seed(for: self) }
    let examples = [
      ("Eva Nová", "Design review", "Can we move the review to Thursday morning?"),
      ("Noah Ellis", "Quarterly planning", "The updated timeline is ready for comments."),
      ("Mina Chen", "Team lunch", "I booked a table for six at noon."),
    ]
    var rows = [[String: Any]]()
    var bodies = [String: String]()
    for (index, item) in examples.enumerated() {
      let id = "work\(index)"
      let date = Date(timeIntervalSince1970: Double(trace.start) / 1000 - Double(index * 3600))
      rows.append([
        "id": id, "threadId": id, "sender": item.0, "address": "\(id)@example.test",
        "subject": item.1, "preview": item.2, "receivedAt": date.ISO8601Format(),
        "unread": index == 0, "labels": index == 0 ? ["INBOX", "UNREAD"] : ["INBOX"],
      ])
      bodies[id] = try json([
        "version": 2, "id": id, "html": "<p>\(item.2)</p>", "text": item.2,
        "headers": ["from": "\(id)@example.test", "to": address], "attachments": [String](),
      ])
    }
    return (try document(rows), bodies)
  }

  func document(_ rows: [[String: Any]]) throws -> String {
    // The pilot has no history pass. Keep removed rows in the local Archive, Spam and Trash views,
    // and Travel's saved view, which the sidebar counts, as if they had been opened.
    var views: [[String: Any]] = ["ARCHIVED", "SPAM", "TRASH"].map {
      ["label": $0, "messages": [[String: Any]]()]
    }
    let travel = rows.filter { ($0["labels"] as? [String])?.contains(Self.travel) == true }
    if !travel.isEmpty { views.append(["label": Self.travel, "messages": travel]) }
    return try json([
      "version": 1, "messages": rows, "labels": labels, "views": views,
      "checkpoint": ["kind": "current", "historyId": "1"],
    ])
  }

  private func json(_ value: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
  }
}

extension MacInboxFixture {
  /// The Lisbon message's source, as the approved Original Message frames show it (3627:83264).
  public static let lisbonSource = #"""
    Delivered-To: mara.novak@gmail.com
    Return-Path: <ana.kovac@gmail.com>
    Received: from mail.example.net (mail.example.net [192.0.2.41])
            by mx.example.com with ESMTPS id k7qx2m9f
            for <mara.novak@gmail.com>; Tue, 13 Oct 2026 08:12:06 +0200 (CEST)
    Authentication-Results: mx.example.com; dkim=pass header.d=gmail.com;
            spf=pass smtp.mailfrom=ana.kovac@gmail.com; dmarc=pass
    MIME-Version: 1.0
    Date: Tue, 13 Oct 2026 08:12:04 +0200
    Message-ID: <lisbon-final-plan.0812@mail.example.net>
    Subject: =?UTF-8?Q?Lisbon_weekend_=E2=80=94_final_plan?=
    From: =?UTF-8?Q?Ana_Kova=C4=8D?= <ana.kovac@gmail.com>
    To: Mara Novak <mara.novak@gmail.com>,
            Jonas Weber <jonas.weber@example.com>
    Content-Type: multipart/alternative; boundary="b1_4f2c81d07a"

    --b1_4f2c81d07a
    Content-Type: text/plain; charset="UTF-8"
    Content-Transfer-Encoding: quoted-printable

    Flights are booked! We leave Friday at 07:05 from Terminal 1, so let=E2=80=
    =99s share a taxi at 5:30. I=E2=80=99ve reserved the apartment in Alfama for=
     two nights; the host will meet us at noon.

    --b1_4f2c81d07a
    Content-Type: text/html; charset="UTF-8"
    Content-Transfer-Encoding: quoted-printable

    <html><body><p>Flights are booked! We leave Friday at 07:05 from Terminal 1,=
     so let=E2=80=99s share a taxi at 5:30.</p><p>I=E2=80=99ve reserved the apar=
    tment in Alfama for two nights; the host will meet us at noon.</p>
    <img src=3D"https://images.example.com/alfama.jpg" width=3D"560" alt=3D"Alfa=
    ma"></body></html>

    --b1_4f2c81d07a--
    """#
}

// Keep synthetic label changes across launches without changing the scripted archive trace.
private actor DesignMailbox: GmailTransport {
  let scope: MailboxScope
  private let fixture: MacInboxFixture
  private let target: String
  private let file: URL
  private let unread, travel: Set<String>
  private let offline: String?
  private var changes: [String: Set<String>]

  init(
    fixture: MacInboxFixture, scope: MailboxScope, target: String, file: URL, unread: Set<String>,
    travel: Set<String>, offline: String?
  ) throws {
    self.scope = scope
    self.fixture = fixture
    self.target = target
    self.file = file
    self.unread = unread
    self.travel = travel
    self.offline = offline
    changes =
      FileManager.default.fileExists(atPath: file.path)
      ? try JSONDecoder().decode([String: Set<String>].self, from: Data(contentsOf: file)) : [:]
  }

  func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
    if let reply = await ServerMail.reply(to: request, scope: scope) { return reply }
    if case .modify(let message, _, let remove) = request, message.id == offline,
      remove.contains("INBOX")
    {
      // Long enough to capture a retry in progress before it fails.
      try? await Task.sleep(for: .seconds(6))
      throw .unavailable
    }
    do {
      let message: GmailMessageID
      switch request {
      case .labels:
        // The provider returns a type, but the persisted GmailLabel only stores id and name.
        let labels = fixture.labels.map { $0.merging(["type": "user"]) { _, type in type } }
        return GmailReply(
          status: 200,
          body: String(decoding: try JSONEncoder().encode(["labels": labels]), as: UTF8.self))
      case .metadata(let id), .modify(let id, _, _): message = id
      default: throw MailboxFailure.invalidated
      }
      let id = message.id
      let thread = id == target ? "original" : id
      guard message.scope == scope else { throw MailboxFailure.invalidated }
      var labels =
        changes[id]
        ?? Set(unread.contains(id) ? ["INBOX", "UNREAD"] : ["INBOX"])
        .union(travel.contains(id) ? [MacInboxFixture.travel] : [])
      if case .modify(_, let add, let remove) = request {
        guard message.threadId?.rawValue == thread else { throw MailboxFailure.invalidated }
        labels.subtract(remove)
        labels.formUnion(add)
        var updated = changes
        updated[id] = labels
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
        changes = updated
      }
      let body = try JSONSerialization.data(withJSONObject: [
        "id": id, "threadId": thread, "labelIds": Array(labels),
      ])
      return GmailReply(status: 200, body: String(decoding: body, as: UTF8.self))
    } catch let failure as MailboxFailure { throw failure } catch { throw .unavailable }
  }
}
