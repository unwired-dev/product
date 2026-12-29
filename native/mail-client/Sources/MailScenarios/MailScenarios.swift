import Foundation
import MailDomain
import Synchronization

/// Controlled Gmail responses. A lost reply still changes provider membership.
package actor ArchiveTranscript: GmailTransport {
  package enum Reply: String, Decodable { case offline, lost, ok }

  package let scope: MailboxScope
  private let target: String
  private let replies: [Reply]
  private struct State: Codable {
    var archived = Set<String>()
    var requests = 0
    var effects = 0
  }

  private var state = State()
  private let file: URL?
  private let unread: Set<String>
  package var inInbox: Bool { !state.archived.contains(target) }
  package var requests: Int { state.requests }
  package var effects: Int { state.effects }
  private var thread = "original"

  package init(scope: MailboxScope, target: String, replies: [Reply]) {
    self.scope = scope
    self.target = target
    self.replies = replies
    file = nil
    unread = []
  }

  init(scope: MailboxScope, target: String, replies: [Reply], file: URL, unread: Set<String>) throws
  {
    self.scope = scope
    self.target = target
    self.replies = replies
    self.file = file
    self.unread = unread
    if FileManager.default.fileExists(atPath: file.path) {
      state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
    }
  }

  package func recreate() { thread = "replacement" }

  package func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
    if file != nil, let reply = await ServerMail.reply(to: request, scope: scope) { return reply }
    let desired: Bool?
    let message: GmailMessageID
    switch request {
    case .metadata(let id): (message, desired) = (id, nil)
    case .modify(let id, [], ["INBOX"]): (message, desired) = (id, false)
    case .modify(let id, ["INBOX"], []): (message, desired) = (id, true)
    default: throw .invalidated
    }
    guard message.scope == scope, message.id == target || file != nil else { throw .invalidated }
    let id = message.id
    let expected = id == target ? thread : id
    if let desired {
      guard message.threadId?.rawValue == expected else { throw .invalidated }
      let reply: Reply
      if id == target && replies.indices.contains(requests) {
        reply = replies[requests]
      } else if file != nil {
        reply = .ok
      } else {
        throw .invalidated
      }
      var updated = state
      updated.requests += 1
      if reply != .offline {
        if desired == updated.archived.contains(id) { updated.effects += 1 }
        if desired { updated.archived.remove(id) } else { updated.archived.insert(id) }
      }
      if let file {
        do { try JSONEncoder().encode(updated).write(to: file, options: .atomic) } catch {
          throw .unavailable
        }
      }
      state = updated
      if reply != .ok { throw .unavailable }
    }
    var labels = state.archived.contains(id) ? [] : [#""INBOX""#]
    if unread.contains(id) { labels.append(#""UNREAD""#) }
    return GmailReply(
      status: 200,
      body:
        #"{"id":"\#(id)","threadId":"\#(expected)","labelIds":[\#(labels.joined(separator: ","))]}"#
    )
  }
}

/// Only the controlled provider's synthetic effects survive a process restart here.
/// The encrypted mailbox and action queue are owned by the vault and worker.
public struct PilotTrace: Decodable, Sendable {
  public struct Scenario: Decodable, Sendable {
    package let connection: MailboxScope.Connection.ID
    let replies: [ArchiveTranscript.Reply]
  }

  public let cases: [Scenario]
  let start: Int64
  let account: String
  public let target: String
  let messages: Int

  private func messageID(_ index: Int) -> String { index == 1 ? target : "m\(index)" }
  var unreadIDs: Set<String> {
    Set((0..<min(messages, 15)).filter { ![2, 4, 5].contains($0) }.map(messageID))
  }

  /// Nine unread, as the frames' Gmail Inbox shows beside the iCloud Inbox's three.
  var designUnreadIDs: Set<String> {
    Set((0..<min(messages, 14)).filter { ![2, 4, 5, 7, 8].contains($0) }.map(messageID))
  }

  /// Ana's plan and the two ČSA bookings carry Travel: two of them unread, as the frames show.
  var designTravelIDs: Set<String> { Set([1, 2, 11].filter { $0 < messages }.map(messageID)) }

  // Each scripted command is one second apart. Archive and Undo run in the same process.
  public func clock() -> @Sendable () -> Int64 {
    let next = Mutex(start)
    return {
      next.withLock { instant in
        defer { instant += 1000 }
        return instant
      }
    }
  }

  public func provider(for scenario: Scenario, directory: URL) throws -> any GmailTransport {
    let scope = MailboxScope(
      account: account, connection: scenario.connection, epoch: "1", generation: UUID().uuidString)
    let file = directory.appending(path: scenario.connection.rawValue + ".json")
    return try ArchiveTranscript(
      scope: scope, target: target, replies: scenario.replies, file: file, unread: unreadIDs)
  }

  static let examples = [
    (
      "Tomáš Dvořák", "Smlouva k bytu na Vinohradech",
      "Dobrý den, posílám upravenou verzi smlouvy. Prosím o kontrolu článku 4 a 7."
    ),
    (
      "Ana Kovač", "Lisbon weekend — final plan",
      "Flights are booked! Here is the plan for Friday, and one thing I need from you before Wednesday."
    ),
    (
      "ČSA Booking", "Your trip to Lisbon is confirmed",
      "Booking reference K7QX2M. Prague → Lisbon, Friday at 07:05."
    ),
    (
      "Jonas Weber", "Climbing on Saturday?",
      "The gym opens at nine. I can bring the spare harness if Ana is coming too."
    ),
    ("Mum", "Sunday lunch", "Dad is making svíčková again. Come at one and bring the photos."),
    ("Apple", "Your receipt from Apple", "iCloud+ with 200 GB storage. Billed to Mara Novak."),
    (
      "Lukas Brandt", "Photos from the wedding",
      "Finally sorted through them. The ones by the lake are my favourite."
    ),
    (
      "Field Notes Weekly", "Issue 112: Quiet tools",
      "This week: why the best software gets out of the way."
    ),
  ]
  static let paragraphs = [
    "Hi both,",
    "Flights are booked! We leave Friday at 07:05 from Terminal 1, so let’s share a taxi at 5:30. I’ve reserved the apartment in Alfama for two nights; the host will meet us at noon.",
    "One thing I need from you, Mara: could you book dinner for Saturday before Wednesday? Somewhere near Miradouro da Graça would be perfect.",
    "Jonas, bring the good camera.", "Ana",
  ]

  public func seed() throws -> (document: String, bodies: [String: String]) { try seed(for: nil) }

  func seed(for fixture: MacInboxFixture?) throws -> (document: String, bodies: [String: String]) {
    var examples = Self.examples
    let paragraphs = Self.paragraphs
    if fixture != nil {
      examples.append(
        (
          "Revolut", "Your October statement is ready",
          "Your monthly statement for the account ending in 0421 is ready."
        ))
    }
    let letter =
      paragraphs.map { "<p>\($0)</p>" }.joined() + """
        <img onerror="bad()" src="https://example.test/pixel" width="1" height="1">
        """
    var rows = [[String: Any]]()
    var bodies = [String: String]()
    let unreadMessages = fixture == nil ? unreadIDs : designUnreadIDs
    let newsletter = [
      "The best tools disappear. This week we look at five readers’ desks and the software they stopped noticing — which is the highest compliment software can get.",
      "Plus: a short history of the index card, and why paper still wins for planning a week.",
    ]
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: .now)
    let week = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
    let lastThursday =
      calendar.nextDate(
        after: week, matching: DateComponents(weekday: 5),
        matchingPolicy: .nextTime, direction: .backward) ?? today
    func received(_ index: Int) -> Date {
      guard fixture != nil else {
        return Date(timeIntervalSince1970: Double(start) / 1000 - Double(index * 5400))
      }
      let day =
        index < 4
        ? calendar.date(byAdding: .day, value: -(index / 2), to: today)
        : calendar.date(byAdding: .day, value: -((index - 4) / 2), to: lastThursday)
      let even = index.isMultiple(of: 2)
      return calendar.date(
        bySettingHour: even ? 9 : 8, minute: even ? 41 : 12, second: 0, of: day ?? today) ?? today
    }
    let address = (fixture ?? .personal).address
    for index in 0..<messages {
      let id = messageID(index)
      let (sender, subject, text) = examples[index % examples.count]
      let unread = unreadMessages.contains(id)
      let date = received(index)
      rows.append([
        "id": id, "threadId": index == 1 ? "original" : id, "sender": sender,
        "address": index == 1 ? "ana.kovac@gmail.com" : "sender\(index)@example.test",
        "subject": index < examples.count ? subject : "\(subject) (\(index))",
        "preview": text,
        "receivedAt": date.ISO8601Format(), "unread": unread,
        "labels": (unread ? ["INBOX", "UNREAD"] : ["INBOX"])
          + (fixture == .personal && designTravelIDs.contains(id) ? [MacInboxFixture.travel] : []),
      ])
      // The Remote Content frames show an image in this message (2550:269205).
      let pictured = fixture != nil && index == 7
      let shown = index == 1 ? paragraphs : pictured ? newsletter : [text]
      var html = index == 1 ? letter : shown.map { "<p>\($0)</p>" }.joined()
      if pictured {
        html =
          "<p><img src='https://images.example.test/desk' width='607' height='180' style='display:block'></p>"
          + html
      }
      if fixture == nil, index == 7 {
        // The links of the frames for an ordinary one (2550:268432) and a suspicious one (90:19457).
        let issue = "https://fieldnotes.example/issues/112/quiet-tools"
        html +=
          "<p><a href='\(issue)'>Read the full issue on the web</a>.</p>"
          + "<p><a href='https://docs-example.test/login'>docs.example.com</a></p>"
      }
      let body: [String: Any] = [
        "version": 2, "id": id, "html": html, "text": shown.joined(separator: "\n\n"),
        "headers": [
          "from": index == 1 ? "Ana Kovač <ana.kovac@gmail.com>" : "sender\(index)@example.test",
          "to": "Mara Novak <\(address)>, Jonas Weber <jonas@example.test>",
        ],
        "attachments": [String](),
      ]
      // The populated frames show attachments on Tomáš's and Lukas's messages.
      if fixture != nil, [0, 6].contains(index) { rows[rows.count - 1]["attachment"] = true }
      bodies[id] = try json(body)
    }
    if let fixture { return (try fixture.document(rows), bodies) }
    let document: [String: Any] = [
      "version": 1, "messages": rows, "checkpoint": ["kind": "current", "historyId": "1"],
    ]
    return (try json(document), bodies)
  }
}

/// Answers every remote image with the same picture and contacts no host.
public struct SampleImages: RemoteImages {
  public init() {}
  public func image(_ url: URL) async throws(MailboxFailure) -> Data? {
    Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAl8AAAC0AQMAAACQbds2AAAAA1BMVEVba4yllIHsAAAAJElEQVR42u3BAQ0AAADCoPdPbQ43oAAAAAAAAAAAAAAAAAB4NTYkAAGUXnxCAAAAAElFTkSuQmCC"
    )
  }
}

func json(_ value: [String: Any]) throws -> String {
  String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
}
