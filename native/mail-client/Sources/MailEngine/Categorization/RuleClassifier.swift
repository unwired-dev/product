import Foundation
import MailDomain

/// The least data System Categorization needs. A body is present only when it was already saved.
struct ClassificationInput: Sendable {
  let sender, address, subject, preview: String
  let mailingList: Bool
  var body: String?
}

enum ClassificationDecision: Equatable, Sendable {
  case assigned(Set<SystemCategory>)
  case needsBody
  case uncategorized
}

protocol ClassificationEngine: Sendable {
  func classify(_ input: ClassificationInput) -> ClassificationDecision
}

/// ADR 0007's first engine: deterministic phrases, on the device.
struct RuleClassifier: ClassificationEngine {
  func classify(_ input: ClassificationInput) -> ClassificationDecision {
    let subject = Phrases.normalized(input.subject)
    let text = Phrases.normalized(input.preview + " " + (input.body?.prefix(4000) ?? ""))
    let both = subject + text
    // Security codes, automatic replies and shared files are neither purchases nor conversation.
    if Phrases.notices.contains(where: both.contains) { return .uncategorized }

    let bulk = Phrases.bulk.contains(where: text.contains)
    let machine = bulk || Phrases.automatic.contains(where: text.contains) || isMachine(input)
    let reply = Phrases.replies.contains(where: subject.hasPrefix)
    if input.mailingList && !machine || input.mailingList && reply {
      // A person's post to a discussion list is not direct conversation.
      return .uncategorized
    }
    // People also discuss invoices, trips and offers, so their words need more evidence.
    let needed = machine ? 2 : 3
    var found = Set<SystemCategory>()
    if Phrases.flights.score(both) >= needed { found.insert(.flights) }
    if !reply {
      if Phrases.orders.score(both) >= needed { found.insert(.orders) }
      if Phrases.invites.score(both) >= 2 { found.insert(.invites) }
      if Phrases.promotions.score(both) >= needed { found.insert(.promotions) }
    }
    if found.isEmpty && (bulk || input.mailingList) { found = [.promotions] }
    if !found.isEmpty { return .assigned(found) }
    if !machine && input.address.contains("@") { return .assigned([.people]) }
    return input.body == nil ? .needsBody : .uncategorized
  }

  private func isMachine(_ input: ClassificationInput) -> Bool {
    let parts = input.address.split(separator: "@", maxSplits: 1)
    guard parts.count == 2 else { return true }
    let local = Phrases.normalized(String(parts[0])), name = Phrases.normalized(input.sender)
    if Phrases.senders.contains(where: { local.contains($0) || name.contains($0) }) { return true }
    let host = parts[1].lowercased().split(separator: ".")
    if host.count > 2, Phrases.bulkHosts.contains(String(host[0])) { return true }
    // An organization signs with its domain's name, as "Blue Fern" does at bluefern.com. A person
    // at a domain of their own is also named in the address before the @.
    let joined = name.filter { $0 != " " }
    guard let domain = host.dropLast().max(by: { $0.count < $1.count }), domain.count > 3 else {
      return false
    }
    return joined.hasPrefix(domain.filter { $0 != "-" })
      && !name.split(separator: " ").contains { local.contains(" " + $0) }
  }
}
