import MailDomain

// The synthetic handoff is synchronous on the execution gate's actor. No suspension
// between checking the hold, persisting the fence and starting the provider request.
@MainActor package func replaySend(
  _ outbox: some PilotOutbox, profile: String, now: Int64, executionAllowed: () -> Bool
) throws -> PilotDelivery {
  var delivery = try outbox.read()
  guard delivery.account == outbox.scope.account.id, delivery.profile == profile,
    delivery.connection == outbox.scope.connection.id, delivery.epoch == outbox.scope.connection.epoch,
    delivery.device == outbox.device
  else { throw MailboxFailure.invalidated }
  guard delivery.state == .queued || delivery.state == .claimed,
    now >= delivery.deadline, outbox.authorized, executionAllowed()
  else { return delivery }

  if delivery.state == .queued {
    try outbox.claim(delivery.id)
    delivery.state = .claimed
    try outbox.save(delivery)
  }
  guard outbox.authorized, executionAllowed() else { return delivery }

  // A crash from here on and a lost reply have the same conservative recovery.
  delivery.state = .unknown
  try outbox.save(delivery)
  do { try outbox.submit(delivery) } catch { return delivery }
  delivery.state = .sent
  try outbox.save(delivery)
  return delivery
}
