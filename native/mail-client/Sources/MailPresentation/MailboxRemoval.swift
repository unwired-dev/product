import Foundation
import MailDomain
import MailEngine

/// What the app asks before it removes a mailbox, the same on each device.
public struct MailboxRemoval: Identifiable {
  public let id: MailboxScope.Connection.ID
  /// What the message tells of. The removal goes ahead only while that is still true.
  public let unsent: UnsentMail
  public let title, message, action: String
  /// Whether the person can review the messages in the Outbox first.
  public let offersReview: Bool
  public let failures: Failures

  /// What to say when it fails. It names no message, so it can be kept after the question.
  public struct Failures {
    public let id: MailboxScope.Connection.ID
    fileprivate let failed, unconfirmed: String

    public func text(_ error: any Error) -> String {
      // These also end a removal whose outcome could not be read back.
      [.locked, .invalidIdentity].contains(error as? SessionFailure) ? unconfirmed : failed
    }
  }

  /// `device` is the product's name. `opensOutbox` tells whether the Outbox of the mailbox's Profile
  /// can be shown now.
  public init(
    _ mailbox: SessionMailbox, address: String, provider: String, unsent: UnsentMail,
    opensOutbox: Bool, device: String, catalog: InterfaceCatalog
  ) {
    let values = ["address": address, "provider": provider, "device": device]
    func text(_ key: String, count: Int? = nil, _ more: [String: String] = [:]) -> String {
      catalog.text(
        "mailboxes." + key, count: count, values: values.merging(more) { $1 })
    }
    id = mailbox.id
    self.unsent = unsent
    title = text("removal.title")
    let discards = !unsent.messages.isEmpty
    offersReview = unsent.reviewable && opensOutbox

    var paragraphs = [String]()
    if discards {
      // A message whose subject is withheld has its own line, so that the others keep theirs.
      func lines(_ outcome: UnsentMail.Outcome, _ key: String, unnamed: String? = nil) -> [String] {
        let messages = unsent.messages.filter { $0.outcome == outcome }
        let subjects = messages.compactMap(\.subject).map {
          text(
            "removal.subject", ["subject": $0.isEmpty ? catalog.text("drafts.noSubject") : $0])
        }
        let named = unnamed == nil ? messages.count : subjects.count
        let list = subjects.formatted(.list(type: .and).locale(catalog.locale))
        return [(key, named), (unnamed ?? key, messages.count - named)].filter { $0.1 > 0 }.map {
          text($0.0, count: $0.1, ["subjects": list])
        }
      }
      let work =
        lines(.waiting, "removal.waiting")
        + lines(.failed, "removal.notSent")
        + lines(.uncertain, "removal.uncertain", unnamed: "removal.uncertainUnnamed")
        + lines(.unfiled, "removal.unfiled", unnamed: "removal.unfiledUnnamed")
        + lines(.unreadable, "removal.unreadable")
      let uncertain = unsent.messages.contains {
        [.uncertain, .unreadable].contains($0.outcome)
      }
      let note =
        switch (uncertain, unsent.reviewable && !opensOutbox) {
        case (false, false): "removal.discards"
        case (true, false): "removal.discardsCheckSent"
        case (false, true): "removal.discardsSignIn"
        case (true, true): "removal.discardsCheckSentSignIn"
        }
      paragraphs = [work.joined(separator: "\n"), text(note)]
    }
    paragraphs.append(text(mailbox.consent == nil ? "confirm_imap" : "confirm"))
    message = paragraphs.joined(separator: "\n\n")
    action = text(discards ? "removal.discard" : "removal.remove")
    failures = Failures(
      id: mailbox.id, failed: text(discards ? "removal.failedDiscarded" : "removal.failed"),
      unconfirmed: text("removeUnconfirmed"))
  }

  /// Nil when its messages changed since the question, which must then be asked again.
  public func failure(_ error: any Error) -> String? {
    error as? DraftFailure == .stale ? nil : failures.text(error)
  }

  /// Why nothing was asked: the Outbox could not be read.
  public static func unchecked(address: String, device: String, catalog: InterfaceCatalog) -> String
  {
    catalog.text("mailboxes.removal.unchecked", values: ["address": address, "device": device])
  }
}

extension AccountSession {
  /// The catalog key of what Settings says, beside Try Again, of a removal that has not finished.
  public var removalNotice: String? {
    if mailboxRemovalPending { return "mailboxes.removal.pending" }
    return mailboxRemovalsUnread ? "mailboxes.removal.unread" : nil
  }
}
