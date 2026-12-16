import Foundation
import MailContent
import MailDomain

public struct ListRequest: Codable, Equatable, Sendable {
  let account, profile: String
  public let list, message: String
  public let identity: String?
  var retries: [String]?
  var answered: Bool?
  public internal(set) var sentAt: Double?

  func covers(_ source: InboxMessage, confirmedAt sentAt: Double?) -> Bool {
    guard let sentAt, message != source.id else { return true }
    guard let received = try? Date.ISO8601FormatStyle().parse(source.receivedAt) else { return false }
    return received.timeIntervalSince1970 * 1000 <= sentAt + 14 * 86400_000
  }
}

public enum UnsubscribeResult: Sendable, Equatable {
  case cancelled, receiveOnly, waiting(OutboxEntry), sent, failed, uncertain
}

private struct Requests: Codable {
  struct Receipt: Codable {
    let profile, identity, list: String
    let sentAt: Double
    let to: String?
  }
  var requests = [Receipt]()

  init(_ text: String?) throws {
    if let text { self = try decodeDraftValue(Self.self, Data(text.utf8)) }
  }

  func latest(_ request: ListRequest) -> Receipt? {
    requests.filter { $0.profile == request.profile && $0.identity == request.identity }.max { $0.sentAt < $1.sentAt }
  }
}

extension OutboxEntry {
  var validPurpose: Bool {
    if editable { return true }
    guard let epoch, !epoch.isEmpty, draft.to.count == 1, draft.cc.isEmpty, draft.bcc.isEmpty,
      draft.assets.isEmpty, !draft.to[0].address.isEmpty else { return false }
    if let invitation {
      return unsubscribe == nil && invitation.message != nil && invitation.kind == nil &&
        invitation.at == nil && invitation.boundary == nil && messageId != nil
    }
    guard let unsubscribe else { return false }
    return !unsubscribe.account.isEmpty && !unsubscribe.profile.isEmpty && !unsubscribe.message.isEmpty &&
      unsubscribe.answered != false && (unsubscribe.answered == nil || state == .unknown) &&
      draft.response == nil && (unsubscribe.sentAt == nil || [.sending, .unknown, .filing].contains(state))
  }

  func sameRequest(as other: Self) -> Bool {
    guard draft.connection == other.draft.connection, epoch == other.epoch else { return false }
    if let invitation, let prior = other.invitation {
      return invitation.uid == prior.uid && invitation.recurrence == prior.recurrence && invitation.sequence == prior.sequence
    }
    guard let request = unsubscribe, let prior = other.unsubscribe,
      request.account == prior.account, request.profile == prior.profile else { return false }
    return request.identity == nil ? request.message == prior.message : request.identity == prior.identity
  }
}

extension OutboxProcessor {
  private func remember(_ request: ListRequest, at: Double, recipient: String?) async throws {
    guard let identity = request.identity else { return }
    guard request.account == vault.accountID, let storage = vault as? any UnsubscribeOperations else { throw DraftFailure.stale }
    for attempt in 0...2 {
      let opened = try await storage.requests()
      var history = try Requests(opened.document)
      if let receipt = history.latest(request), receipt.sentAt >= at { return }
      history.requests.removeAll { $0.identity == identity && $0.profile == request.profile }
      history.requests.append(.init(profile: request.profile, identity: identity, list: request.list, sentAt: at, to: recipient))
      let text = String(decoding: try JSONEncoder().encode(history), as: UTF8.self)
      do {
        try await storage.saveRequests(text, expected: opened.revision)
        return
      } catch DraftFailure.stale where attempt < 2 { continue }
    }
  }

  // Evaluate the whole chain before applying the 14-day window. A confirmed
  // retry answers its predecessors even if the write marking them failed.
  private func pendingRequest(_ request: ListRequest, in document: DraftDocument,
    context: MessageReader.Context) throws -> (entry: OutboxEntry, sent: Bool)? {
    let connection = context.scope.connection.id
    let matches = try document.entries.filter {
      $0.draft.connection == connection && $0.epoch == (context.scope.connection.epoch ?? "legacy") &&
        $0.unsubscribe?.key(connection: connection) == request.key(connection: connection)
    }
    guard !matches.isEmpty else { return nil }
    var times = [String: Double](), answered = Set<String>()
    for receipt in try document.sent { times[receipt.id] = receipt.sentAt }
    for entry in matches {
      if let at = confirmedAt(entry) {
        times[entry.id] = at
        answered.formUnion(entry.unsubscribe?.retries ?? [])
      }
    }
    var newest: (OutboxEntry, Bool)?
    for entry in matches.reversed() {
      guard let held = entry.unsubscribe, held.answered == nil, !answered.contains(entry.id) else { continue }
      let at = times[entry.id] ?? held.retries?.compactMap { times[$0] }.max()
      guard held.covers(context.row.message, confirmedAt: at) else { continue }
      if held.message == context.row.message.id && times[entry.id] != nil { return (entry, true) }
      if newest == nil { newest = (entry, at != nil) }
    }
    return newest
  }

  public func unsubscribe(_ reader: MessageReader, retrying: OutboxEntry? = nil,
    confirm: @MainActor (UnsubscribeOffer, String) async -> Bool) async throws -> UnsubscribeResult
  {
    guard var offer = reader.unsubscribe, let context = reader.context,
      let storage = vault as? any UnsubscribeOperations, vault.accountID == context.scope.account.id,
      try vault.profile(context.scope.connection.id) == context.profile else { throw DraftFailure.stale }
    try await reader.requireCurrent()
    let message = context.row.message
    var request = ListRequest(account: vault.accountID, profile: context.profile, list: offer.list,
      message: message.id, identity: offer.identity)
    let connection = context.scope.connection.id
    let messageKey = request.messageKey(connection: connection, epoch: context.scope.connection.epoch)
    func alreadySent() async throws -> Bool {
      if confirmedMessages.contains(messageKey) { return true }
      guard request.identity != nil, let receipt = try await Requests(storage.requests().document).latest(request)
      else { return false }
      guard let received = try? Date.ISO8601FormatStyle().parse(message.receivedAt) else { return true }
      return received.timeIntervalSince1970 * 1000 <= receipt.sentAt + 14 * 86400_000
    }
    if try await alreadySent() { return .sent }
    if let match = try await pendingRequest(request, in: repository.read().document, context: context) {
      if match.sent { return .sent }
      let current = match.entry
      guard current == retrying, current.state == .unknown || current.state == .failed,
        var original = current.unsubscribe, let to = current.draft.to.first else { return .waiting(current) }
      let body = current.draft.body.map { ($0.spans ?? []).map(\.text).joined() }.joined(separator: "\n")
      offer = .init(list: original.list, identity: original.identity,
        method: .mail(address: to.address, subject: current.draft.subject, body: body))
      original.retries = (original.retries ?? []) + [current.id]
      request = original
    } else if retrying != nil { throw DraftFailure.stale }
    try await reader.requireCurrent()
    let recipient = try storage.receivingAddress(context.scope)
    if case .mail = offer.method, try vault.sender(connection) == nil { return .receiveOnly }
    if confirmedMessages.contains(messageKey) { return .sent }
    guard await confirm(offer, recipient) else { return .cancelled }
    let key = request.key(connection: context.scope.connection.id)
    guard confirming.insert(key).inserted else { throw DraftFailure.busy }
    defer { confirming.remove(key) }
    if try await alreadySent() { return .sent }
    try await reader.requireCurrent()
    guard try storage.receivingAddress(context.scope) == recipient else { throw DraftFailure.stale }
    if confirmedMessages.contains(messageKey) { return .sent }
    switch offer.method {
    case .oneClick(let url):
      switch await storage.oneClick(url, scope: context.scope) {
      case .sent:
        confirmedMessages.insert(messageKey)
        try? await remember(request, at: now().rounded(.down), recipient: nil)
        return .sent
      case .failed: return .failed
      case .uncertain: return .uncertain
      }
    case .mail(let address, let subject, let body):
      let sender = try sender(for: context)
      let at = now().rounded(.down)
      var draft = Draft(connection: sender.connection, from: sender.address, updatedAt: at)
      draft.to = [.init(address, name: nil)]
      draft.subject = subject
      draft.body = Draft.paragraphs(body)
      let message = try await freezeMessage(draft, at: Date(timeIntervalSince1970: at / 1000), provider: sender.provider)
      let entry = OutboxEntry(id: draft.id, draft: draft, message: message, sendAt: at,
        epoch: sender.epoch, state: .waiting, unsubscribe: request)
      let admitted = try await admitRequest(entry, reader: reader, mailbox: sender, retrying: retrying)
      return admitted.map(UnsubscribeResult.waiting) ?? .sent
    }
  }

  func admitRequest(_ entry: OutboxEntry, reader: MessageReader, mailbox: DeliveryMailbox,
    retrying: OutboxEntry? = nil, status: InvitationStatus? = nil) async throws -> OutboxEntry? {
    guard let context = reader.context, entry.validPurpose else { throw DraftFailure.invalid }
    if mailbox.provider == .imap {
      _ = try entry.envelope()
      try await requireSent(mailbox)
    }
    if let status, try await invitationStatus(reader) != status { throw DraftFailure.stale }
    try await reader.requireCurrent()
    let (_, admitted) = try await repository.update { document -> OutboxEntry? in
      guard try sender(for: context) == mailbox, try !document.hasDelivery(entry.id) else { throw DraftFailure.stale }
      let entries = try document.entries
      if let event = entry.invitation, entries.contains(where: {
        $0.draft.connection == mailbox.connection && $0.epoch == mailbox.epoch && $0.state != .failed &&
          $0.invitation?.uid == event.uid && $0.invitation?.recurrence == event.recurrence &&
          ($0.invitation?.sequence ?? -1) > event.sequence
      }) { throw DraftFailure.stale }
      let existing: OutboxEntry?
      if let request = entry.unsubscribe {
        if confirmedMessages.contains(request.messageKey(connection: mailbox.connection, epoch: mailbox.epoch)) { return nil }
        let match = try pendingRequest(request, in: document, context: context)
        if match?.sent == true { return nil }
        existing = match?.entry
        if existing != retrying {
          if let existing { return existing }
          throw DraftFailure.stale
        }
      } else {
        existing = entries.last(where: entry.sameRequest)
      }
      if let existing, existing.state == .failed {
        try document.replace(existing, with: nil)
      } else if let existing, retrying == nil { return existing }
      var admitted = entry
      admitted.sendAt = now().rounded(.down) + 10_000
      try document.replace(nil, with: admitted)
      return admitted
    }
    if let admitted { schedule(at: admitted.sendAt) }
    return admitted
  }

  public func undoRequest(_ entry: OutboxEntry, profile: String) async throws {
    guard !entry.editable, entry.state == .waiting, now() < entry.sendAt,
      entry.unsubscribe == nil || (entry.unsubscribe?.account == vault.accountID && entry.unsubscribe?.profile == profile)
    else { throw DraftFailure.stale }
    _ = try await repository.update { document in
      guard try vault.profile(entry.draft.connection) == profile,
        try vault.sender(entry.draft.connection)?.epoch == entry.epoch else { throw DraftFailure.stale }
      try document.replace(entry, with: nil)
    }
  }

  // Persist the receipt before retiring the row. A retry of this step never submits mail.
  func completeRequest(_ entry: OutboxEntry, at: Double) async throws {
    var current = entry
    if let request = entry.unsubscribe {
      confirmedMessages.insert(request.messageKey(connection: entry.draft.connection, epoch: entry.epoch))
      if request.answered == nil {
        if request.sentAt == nil {
          current.unsubscribe?.sentAt = at
          _ = try await repository.update { document in
            // If Sent also finds the original while its retry's receipt is
            // waiting for storage, let the retry establish the list's time.
            if try document.entries.contains(where: {
              $0.unsubscribe?.retries?.contains(entry.id) == true && confirmedAt($0) != nil
            }) { throw DraftFailure.busy }
            try document.replace(entry, with: current)
            // Confirming either side of a retry chain must prevent a second delivery.
            for other in try document.entries where entry.sameRequest(as: other) && other.id != entry.id {
              if request.retries?.contains(other.id) == true && other.state == .unknown {
                if let found = confirmedAt(other) {
                  try document.replace(other, with: nil, receipt: .init(id: other.id, message: nil, sentAt: found))
                  continue
                }
                var answered = other
                answered.unsubscribe?.answered = true
                try document.replace(other, with: answered)
              } else if other.unsubscribe?.retries?.contains(entry.id) == true,
                [.waiting, .queued, .failed].contains(other.state) {
                try document.replace(other, with: nil)
              }
            }
          }
        }
        try await remember(request, at: at, recipient: entry.draft.to.first?.address)
      }
    } else if let answer = entry.invitation, let sender = try vault.sender(entry.draft.connection), sender.epoch == entry.epoch {
      guard let smtp = vault as? any SMTPDelivery, sender.provider == .imap else { throw DeliveryFailure.mailbox }
      let store = try smtp.imap(sender)
      let (_, history) = try await store.invitationHistory()
      let previous = history.first { $0.uid == answer.uid && $0.sequence == answer.sequence && $0.recurrence == answer.recurrence }
      if previous?.choice != answer.choice || previous?.at == nil {
        try await store.saveResponse(answer.confirmed(at), replacing: previous, revision: answer)
      }
    }
    _ = try await repository.update { try $0.replace(current, with: nil, receipt: .init(id: entry.id, message: nil, sentAt: at)) }
  }
}

extension ListRequest {
  // A session receipt stays with its source even when there is no list identity to persist.
  func messageKey(connection: String, epoch: String?) -> [String] {
    [account, profile, connection, epoch ?? "legacy", message]
  }

  func key(connection: String) -> [String] {
    [account, profile, connection, identity == nil ? "message" : "list", identity ?? message]
  }
}
