import Foundation
import MailContent
import MailDomain

public struct ListRequest: Codable, Equatable, Sendable {
  let account, profile: String
  public let list, message: String
  public let identity: String?
  var retries: [Draft.ID]?
  var answered: Bool?
  // A predecessor confirmed in Sent can expire this retry for later list
  // messages. The retry itself still needs Check Again.
  var predecessorSentAt: Double?
  public internal(set) var sentAt: Double?

  func covers(_ source: InboxMessage, confirmedAt sentAt: Double?) -> Bool {
    guard let sentAt, message != source.id else { return true }
    guard let received = try? Date.ISO8601FormatStyle().parse(source.receivedAt) else {
      return false
    }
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
    requests.filter { $0.profile == request.profile && $0.identity == request.identity }.max {
      $0.sentAt < $1.sentAt
    }
  }
}

extension OutboxEntry {
  var validPurpose: Bool {
    if editable { return true }
    guard let epoch, !epoch.isEmpty, draft.to.count == 1, draft.cc.isEmpty, draft.bcc.isEmpty,
      draft.assets.isEmpty, !draft.to[0].address.isEmpty
    else { return false }
    if let invitation {
      return unsubscribe == nil && invitation.message != nil && invitation.kind == nil
        && invitation.at == nil && invitation.boundary == nil && messageId != nil
    }
    guard let unsubscribe else { return false }
    return !unsubscribe.account.isEmpty && !unsubscribe.profile.isEmpty
      && !unsubscribe.message.isEmpty && unsubscribe.answered != false
      && (unsubscribe.answered == nil || state == .unknown || state == .filing)
      && draft.response == nil
      && (unsubscribe.sentAt == nil || [.sending, .unknown, .filing].contains(state))
  }

  func answers(organizer: String) -> Bool {
    draft.to.first?.address.lowercased() == organizer.lowercased()
  }

  /// Whether both answer one meeting. Another organizer can use the same UID.
  func sameMeeting(as other: Self) -> Bool {
    guard let invitation, let prior = other.invitation, let organizer = other.draft.to.first
    else { return false }
    return invitation.sameMeeting(as: prior) && answers(organizer: organizer.address)
  }

  func sameRequest(as other: Self) -> Bool {
    guard draft.connection == other.draft.connection, epoch == other.epoch else { return false }
    if let invitation, let prior = other.invitation {
      return invitation.sequence == prior.sequence && sameMeeting(as: other)
    }
    guard let request = unsubscribe, let prior = other.unsubscribe,
      request.account == prior.account, request.profile == prior.profile
    else { return false }
    return request.identity == nil
      ? request.message == prior.message : request.identity == prior.identity
  }
}

extension DraftDocument {
  // A concurrent recovery can mark this submission unknown or retain its
  // confirmation. Bind writes to the same frozen request in its current state.
  func currentRequest(_ entry: OutboxEntry) throws -> OutboxEntry {
    guard let stored = try entries.first(where: { $0.id == entry.id }),
      stored.state == .sending || stored.state == .unknown
        || (stored.state == .filing && entry.state == .filing)
    else { throw DraftFailure.stale }
    var expected = entry
    expected.unsubscribe?.sentAt = stored.unsubscribe?.sentAt
    guard stored.matches(expected) else { throw DraftFailure.stale }
    return stored
  }
}

extension OutboxProcessor {
  private func remember(_ request: ListRequest, at: Double, recipient: String?) async throws {
    guard let identity = request.identity else { return }
    guard request.account == vault.accountID, let storage = vault as? any UnsubscribeOperations
    else { throw DraftFailure.stale }
    for attempt in 0...2 {
      let opened = try await storage.requests()
      var history = try Requests(opened.document)
      if let receipt = history.latest(request), receipt.sentAt >= at { return }
      history.requests.removeAll { $0.identity == identity && $0.profile == request.profile }
      history.requests.append(
        .init(
          profile: request.profile, identity: identity, list: request.list, sentAt: at,
          to: recipient))
      let text = String(decoding: try JSONEncoder().encode(history), as: UTF8.self)
      do {
        try await storage.saveRequests(text, expected: opened.revision)
        return
      } catch DraftFailure.stale where attempt < 2 { continue }
    }
  }

  // Evaluate the whole chain before applying the 14-day window. A confirmed
  // retry answers its predecessors even if the write marking them failed.
  private func pendingRequest(
    _ request: ListRequest, in document: DraftDocument,
    context: MessageReader.Context
  ) throws -> (entry: OutboxEntry, sent: Bool)? {
    let connection = context.scope.connection.id
    let matches = try document.entries.filter {
      $0.draft.connection == connection && $0.epoch == (context.scope.connection.epoch ?? "legacy")
        && $0.unsubscribe?.key(connection: connection) == request.key(connection: connection)
    }
    guard !matches.isEmpty else { return nil }
    var times = [Draft.ID: Double](), answered = Set<Draft.ID>()
    for receipt in try document.sent { times[receipt.id] = receipt.sentAt }
    for entry in matches {
      if let at = confirmedAt(entry) {
        times[entry.id] = at
        answered.formUnion(entry.unsubscribe?.retries ?? [])
      }
    }
    var newest: (OutboxEntry, Bool)?
    for entry in matches.reversed() {
      guard let held = entry.unsubscribe, held.answered == nil, !answered.contains(entry.id) else {
        continue
      }
      var confirmations = held.retries?.compactMap { times[$0] } ?? []
      if let at = held.predecessorSentAt { confirmations.append(at) }
      let at = times[entry.id] ?? confirmations.max()
      guard held.covers(context.row.message, confirmedAt: at) else { continue }
      if held.message == context.row.message.id && times[entry.id] != nil { return (entry, true) }
      if newest == nil { newest = (entry, at != nil) }
    }
    return newest
  }

  public func unsubscribe(
    _ reader: MessageReader, retrying: OutboxEntry? = nil,
    confirm: @MainActor (UnsubscribeOffer, String) async -> Bool
  ) async throws -> UnsubscribeResult {
    guard var offer = reader.unsubscribe, let context = reader.context,
      let storage = vault as? any UnsubscribeOperations,
      vault.accountID == context.scope.account.id,
      try vault.profile(context.scope.connection.id) == context.profile
    else { throw DraftFailure.stale }
    try await reader.requireCurrent()
    let message = context.row.message
    var request = ListRequest(
      account: vault.accountID, profile: context.profile, list: offer.list,
      message: message.id, identity: offer.identity)
    let connection = context.scope.connection.id
    let messageKey = request.messageKey(
      connection: connection, epoch: context.scope.connection.epoch)
    func alreadySent() async throws -> Bool {
      if live.confirmedMessages.contains(messageKey) { return true }
      guard request.identity != nil else { return false }
      let history = try await storage.requests()
      guard let receipt = try? Requests(history.document).latest(request) else { return false }
      guard let received = try? Date.ISO8601FormatStyle().parse(message.receivedAt) else {
        return true
      }
      return received.timeIntervalSince1970 * 1000 <= receipt.sentAt + 14 * 86400_000
    }
    if try await alreadySent() { return .sent }
    if let match = try await pendingRequest(
      request, in: repository.read().document, context: context)
    {
      if match.sent { return .sent }
      let current = match.entry
      guard current == retrying, current.state == .unknown || current.state == .failed,
        var original = current.unsubscribe, let to = current.draft.to.first
      else { return .waiting(current) }
      let body = current.draft.body.map { ($0.spans ?? []).map(\.text).joined() }.joined(
        separator: "\n")
      offer = .init(
        list: original.list, identity: original.identity,
        method: .mail(address: to.address, subject: current.draft.subject, body: body))
      original.retries = (original.retries ?? []) + [current.id]
      request = original
    } else if retrying != nil {
      throw DraftFailure.stale
    }
    try await reader.requireCurrent()
    let recipient = try storage.receivingAddress(context.scope)
    if case .mail = offer.method, try vault.sender(connection) == nil { return .receiveOnly }
    if live.confirmedMessages.contains(messageKey) { return .sent }
    guard await confirm(offer, recipient) else { return .cancelled }
    let key = request.key(connection: context.scope.connection.id)
    guard live.confirming.insert(key).inserted else { throw DraftFailure.busy }
    defer { live.confirming.remove(key) }
    // A second window can queue mail while the native confirmation is open.
    if case .oneClick = offer.method,
      let match = try await pendingRequest(
        request, in: repository.read().document, context: context)
    {
      return match.sent ? .sent : .waiting(match.entry)
    }
    if try await alreadySent() { return .sent }
    try await reader.requireCurrent()
    guard try storage.receivingAddress(context.scope) == recipient else { throw DraftFailure.stale }
    if live.confirmedMessages.contains(messageKey) { return .sent }
    switch offer.method {
    case .oneClick(let url):
      switch await storage.oneClick(url, scope: context.scope) {
      case .sent:
        live.confirmedMessages.insert(messageKey)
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
      let message = try await freezeMessage(
        draft, at: Date(timeIntervalSince1970: at / 1000), provider: sender.provider)
      let entry = OutboxEntry(
        id: draft.id, draft: draft, message: message, sendAt: at,
        epoch: sender.epoch, state: .waiting, unsubscribe: request)
      let admitted = try await admitRequest(
        entry, reader: reader, mailbox: sender, retrying: retrying)
      return admitted.map(UnsubscribeResult.waiting) ?? .sent
    }
  }

  func admitRequest(
    _ entry: OutboxEntry, reader: MessageReader, mailbox: DeliveryMailbox,
    retrying: OutboxEntry? = nil, status: InvitationStatus? = nil
  ) async throws -> OutboxEntry? {
    guard let context = reader.context, entry.validPurpose else { throw DraftFailure.invalid }
    if mailbox.provider == .imap {
      guard let smtp = vault as? any SMTPDelivery, smtp.carries(mailbox.address),
        try entry.envelope().recipients.allSatisfy(smtp.carries)
      else { throw DraftFailure.invalid }
      do {
        // Nobody reaches the server before the mailbox is verified.
        guard mailbox.access == .verified else { throw MailboxFailure.unavailable }
        try await requireSent(mailbox)
      } catch MailboxFailure.unavailable {
        try await requireKnownSent(mailbox, savedIn: context.worker.mailbox)
      }
    }
    if let status, try await invitationStatus(reader) != status { throw DraftFailure.stale }
    try await reader.requireCurrent()
    var attempted: OutboxEntry?
    let admitted: OutboxEntry?
    do {
      (_, admitted) = try await repository.update(validating: { try await reader.requireCurrent() })
      { document -> OutboxEntry? in
        attempted = nil
        guard entry.invitation == nil || reader.keepsInvitation,
          try sender(for: context) == mailbox, try !document.hasDelivery(entry.id)
        else { throw DraftFailure.stale }
        let entries = try document.entries
        if let event = entry.invitation {
          for other in entries
          where other.draft.connection == mailbox.connection && other.epoch == mailbox.epoch {
            guard let prior = other.invitation, entry.sameMeeting(as: other) else { continue }
            if prior.sequence > event.sequence, other.state != .failed { throw DraftFailure.stale }
            if prior.sequence < event.sequence {
              if other.state == .sending { throw DraftFailure.busy }
              // A refused response can no longer be chosen again from its older invitation.
              if [.waiting, .queued, .failed].contains(other.state) {
                try document.replace(other, with: nil)
              }
            }
          }
        }
        let existing: OutboxEntry?
        if let request = entry.unsubscribe {
          if live.confirmedMessages.contains(
            request.messageKey(connection: mailbox.connection, epoch: mailbox.epoch))
          {
            return nil
          }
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
        } else if let existing, retrying == nil {
          return existing
        }
        var admitted = entry
        admitted.sendAt = now().rounded(.down) + 10_000
        try document.admit(admitted, from: mailbox)
        attempted = admitted
        return admitted
      }
    } catch {
      // The write may have committed even if the acknowledgement was lost. Then it is sent on time,
      // also when storage cannot be read now.
      guard let attempted else { throw error }
      schedule(at: attempted.sendAt)
      guard let entries = try? await repository.read().document.entries,
        let saved = entries.first(where: attempted.matches)
      else { throw error }
      admitted = saved
    }
    if let admitted { schedule(at: admitted.sendAt) }
    return admitted
  }

  /// A request as the person can still act on it. Once its Undo has ended it only waits to be
  /// sent, also while another message's delivery keeps the saved row from moving on.
  package func shown(_ entry: OutboxEntry) -> OutboxEntry {
    guard !entry.editable, entry.state == .waiting, now() >= entry.sendAt else { return entry }
    return entry.moving(to: .queued)
  }

  /// An Undo that starts in time holds for a request that is still waiting, also when the saved
  /// Outbox is read later. Another message's delivery can keep it that long.
  public func undoRequest(_ entry: OutboxEntry, profile: String) async throws {
    guard !entry.editable, shown(entry).state == .waiting,
      entry.unsubscribe == nil
        || (entry.unsubscribe?.account == vault.accountID && entry.unsubscribe?.profile == profile)
    else { throw DraftFailure.stale }
    live.handled.insert(entry.id)
    do {
      _ = try await repository.update { document in
        guard try vault.profile(entry.draft.connection) == profile,
          try vault.sender(entry.draft.connection)?.epoch == entry.epoch
        else { throw DraftFailure.stale }
        try document.replace(entry, with: nil)
      }
    } catch {
      // The write may have committed even if the acknowledgement was lost.
      guard case .removed? = try? await standing(entry) else {
        live.handled.remove(entry.id)
        throw error
      }
    }
  }

  package enum Standing { case held(OutboxEntry), sent, removed }

  /// What became of a request, from one read of the saved Outbox. Throws when that fails.
  package func standing(_ entry: OutboxEntry) async throws -> Standing {
    let document = try await repository.read().document
    if let held = try document.entries.first(where: { $0.id == entry.id }) { return .held(held) }
    if try document.sent.contains(where: { $0.id == entry.id }) { return .sent }
    guard try !document.hasDelivery(entry.id) else { throw DraftFailure.invalid }
    // The Outbox keeps few receipts, so one that is missing does not prove that nothing was sent.
    return live.delivering.contains(entry.id) ? .held(entry.moving(to: .unknown)) : .removed
  }

  // Persist the receipt before retiring the row. A retry of this step never submits mail.
  func completeRequest(_ entry: OutboxEntry, at: Double) async throws {
    var current = entry
    if let request = entry.unsubscribe {
      live.confirmedMessages.insert(
        request.messageKey(connection: entry.draft.connection, epoch: entry.epoch))
      if request.answered == nil {
        if request.sentAt == nil {
          (_, current) = try await repository.update { document in
            let stored = try document.currentRequest(entry)
            if stored.unsubscribe?.sentAt != nil || stored.unsubscribe?.answered == true {
              return stored
            }
            // If Sent also finds the original while its retry's receipt is
            // waiting for storage, let the retry establish the list's time.
            if try document.entries.contains(where: {
              $0.unsubscribe?.retries?.contains(entry.id) == true && confirmedAt($0) != nil
            }) {
              throw DraftFailure.busy
            }
            var stamped = stored
            stamped.unsubscribe?.sentAt = at
            try document.replace(stored, with: stamped)
            // Confirming either side of a retry chain must prevent a second delivery.
            for other in try document.entries
            where entry.sameRequest(as: other) && other.id != entry.id {
              if request.retries?.contains(other.id) == true
                && (other.state == .unknown || other.state == .filing)
              {
                if let found = confirmedAt(other) {
                  try document.replace(
                    other, with: nil, receipt: .init(id: other.id, message: nil, sentAt: found))
                  continue
                }
                var answered = other
                answered.unsubscribe?.answered = true
                try document.replace(other, with: answered)
              } else if other.unsubscribe?.retries?.contains(entry.id) == true {
                if other.state == .unknown || other.state == .sending {
                  var retry = other
                  retry.unsubscribe?.predecessorSentAt = max(
                    other.unsubscribe?.predecessorSentAt ?? at, at)
                  try document.replace(other, with: retry)
                } else if [.waiting, .queued, .failed].contains(other.state) {
                  live.delivering.insert(other.id)
                  try document.replace(other, with: nil)
                }
              }
            }
            return stamped
          }
        }
        if let confirmed = current.unsubscribe?.sentAt {
          try await remember(request, at: confirmed, recipient: entry.draft.to.first?.address)
        }
      }
    } else if let answer = entry.invitation, let sender = try vault.sender(entry.draft.connection),
      sender.epoch == entry.epoch
    {
      guard let smtp = vault as? any SMTPDelivery, sender.provider == .imap else {
        throw DeliveryFailure.mailbox
      }
      let store = try smtp.imap(sender)
      let (_, history) = try await store.invitationHistory()
      let organizer = entry.draft.to.first?.address
      if let message = answer.message, let organizer {
        remember(
          organizer: organizer, as: store.scope.connection.answered(message), in: store.scope)
      }
      var previous: InvitationRecord?, others = [InvitationRecord]()
      for record in history
      where record.sequence == answer.sequence && record.sameMeeting(as: answer) {
        var same = record.message == answer.message
        if !same, previous == nil, let known = try? await self.organizer(of: record, in: store) {
          same = known.lowercased() == organizer?.lowercased()
        }
        // An answer to another organizer stays, as does one that cannot be told apart.
        if same, previous == nil { previous = record } else { others.append(record) }
      }
      if previous?.choice != answer.choice || previous?.sent != true
        || previous?.message != answer.message
      {
        let accepted = try await repository.read().document.accepted[entry.id.rawValue]
        let save = { @Sendable [previous, others] in
          _ = try await store.saveResponse(
            answer.confirmed(accepted ?? at, accepted: accepted != nil), replacing: previous,
            revision: answer, beside: others)
        }
        if let worker = activeMailbox(store.scope) {
          try await worker.publishing(save)
        } else {
          try await save()
        }
      }
    }
    _ = try await repository.update { document in
      let stored = try document.currentRequest(current)
      try document.replace(
        stored, with: nil,
        receipt: .init(id: entry.id, message: nil, sentAt: stored.unsubscribe?.sentAt ?? at))
    }
  }
}

extension ListRequest {
  // A session receipt stays with its source even when there is no list identity to persist.
  func messageKey(connection: MailboxScope.Connection.ID, epoch: String?) -> [String] {
    [account, profile, connection.rawValue, epoch ?? "legacy", message]
  }

  func key(connection: MailboxScope.Connection.ID) -> [String] {
    [
      account, profile, connection.rawValue, identity == nil ? "message" : "list",
      identity ?? message,
    ]
  }
}
