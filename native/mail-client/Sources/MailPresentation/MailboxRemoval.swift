import Foundation
import MailDomain
import MailEngine

/// What the app asks before it removes a mailbox, the same on each device.
public struct MailboxRemoval: Identifiable {
  public let id: MailboxScope.Connection.ID
  /// Whose Outbox holds the mailbox's messages.
  public let profile: String?
  public let title, message, action: String
  /// Whether removing discards messages, which the person can review first.
  public let discards: Bool
  /// Says that the mailbox stays.
  public let failure: String

  /// `unsent` is nil when the Outbox could not be read. `device` is the product's name.
  public init(
    _ mailbox: SessionMailbox, address: String, provider: String, profile: String?,
    unsent: UnsentMail?, device: String, catalog: InterfaceCatalog
  ) {
    let values = ["address": address, "provider": provider, "device": device]
    func text(_ key: String, count: Int? = nil, _ more: [String: String] = [:]) -> String {
      catalog.text(
        "mailboxes." + key, count: count, values: values.merging(more) { $1 })
    }
    id = mailbox.id
    self.profile = profile
    title = text("removal.title")
    failure = text("removeFailed")

    var paragraphs = [String]()
    if let unsent {
      var work = [String]()
      if unsent.waiting > 0 { work.append(text("removal.waiting", count: unsent.waiting)) }
      if !unsent.uncertain.isEmpty {
        let subjects = unsent.uncertain.map {
          text("removal.subject", ["subject": $0.isEmpty ? catalog.text("drafts.noSubject") : $0])
        }
        work.append(
          text(
            "removal.uncertain", count: subjects.count,
            ["subjects": subjects.formatted(.list(type: .and).locale(catalog.locale))]))
      }
      if !work.isEmpty {
        var note = text("removal.discards")
        if !unsent.uncertain.isEmpty { note += " " + text("removal.checkSent") }
        paragraphs = [work.joined(separator: "\n"), note]
      }
      discards = !work.isEmpty
    } else {
      paragraphs = [text("removal.unchecked")]
      discards = true
    }
    paragraphs.append(text(mailbox.consent == nil ? "confirm_imap" : "confirm"))
    message = paragraphs.joined(separator: "\n\n")
    action = text(discards ? "removal.discard" : "removal.remove")
  }
}
