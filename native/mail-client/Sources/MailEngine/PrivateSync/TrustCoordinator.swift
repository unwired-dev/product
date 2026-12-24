import MailDomain

@MainActor struct TrustCoordinator {
  let vault: any PrivateSyncOperations

  // A saved pending ring means admission was interrupted after adoption. Try completion
  // before requesting a new code or overwriting anything with recovery material.
  func settle(recovery: String? = nil) async throws -> Bool {
    var state = try vault.trust()
    if !state.pending && !state.deviceKey && (state.initialized == true || state.published) {
      if state.removalSubmitted == true || state.backupRequired {
        try await vault.catchUp()
        state = try vault.trust()
      }
      guard !state.backupRequired, state.removalSubmitted != true
      else { throw SessionFailure.backupRequired }
      try await vault.reenroll()
      state = try vault.trust()
    }
    if state.pending {
      guard state.initialized == true else { throw SyncFailure.recoveryRequired }
      if state.deviceKey, state.epoch != nil, try await vault.confirmAdmission() { return true }
      if let recovery {
        if !state.deviceKey { try await vault.requestEnrollment() }
        try await vault.recover(recovery)
        guard try await vault.confirmAdmission() else { throw SyncFailure.rejected }
        return true
      }
      if state.enrolling && state.deviceKey {
        switch try await vault.collectEnrollment() {
        case .waiting: return false
        case .stored: if try await vault.confirmAdmission() { return true }
        case .renew: break
        }
      }
      try await vault.requestEnrollment()
      return false
    }
    if !state.published {
      if state.epoch == nil && state.initialized != false {
        guard state.initialized == true, let recovery else { throw SyncFailure.recoveryRequired }
        try await vault.recover(recovery)
      } else {
        guard try await vault.initializeKeys() else { throw SyncFailure.recoveryRequired }
      }
    }
    try await vault.catchUp()
    return true
  }

  func perform(_ command: SessionCoordinator.SyncCommand) async throws {
    switch command {
    case .approve(let id, let code):
      guard try !vault.trust().backupRequired else { throw SessionFailure.backupRequired }
      try await vault.answer(id, code: code)
    case .decline(let id): try await vault.answer(id, code: nil)
    case .prepareRecoveryKey, .replaceRecoveryKey:
      let state = try vault.trust()
      guard state.removalSubmitted == nil, !state.backupRequired || state.replacing else {
        throw SessionFailure.backupRequired
      }
      if case .prepareRecoveryKey(let present) = command {
        let replacement = try await vault.prepareRecoveryKey()
        present(replacement.key, replacement.revision)
      }
      if case .replaceRecoveryKey(let key, _, let revision) = command {
        try await vault.replaceRecoveryKey(key, preparedAt: revision)
      }
    case .revoke(let device):
      let state = try vault.trust()
      guard !state.backupRequired, state.removalSubmitted == nil else {
        throw SessionFailure.backupRequired
      }
      try await vault.prepareRemoval(device)
    case .confirmRevocation(let entry, let proposal, let settled):
      guard try vault.trust().removalSubmitted != nil else { return }
      if let receipt = try await vault.catchUp() {
        guard receipt.proposal == proposal else { throw SyncFailure.changed }
        settled(receipt.current)
        return
      }
      guard try await vault.activateRemoval(entry, proposal: proposal) else {
        throw SyncFailure.changed
      }
      guard let receipt = try await vault.catchUp(), receipt.proposal == proposal
      else { throw SessionFailure.unavailable }
      settled(receipt.current)
    case .cancelRevocation(let proposal):
      try vault.discardRemoval(proposal: proposal)
    case .refresh, .recover, .confirmBackup, .move, .signature, .chooseSender: break
    }
  }
}
