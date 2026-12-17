import MailDomain

@MainActor struct TrustCoordinator {
  let vault: any PrivateSyncOperations

  // A saved pending ring means admission was interrupted after adoption. Try completion
  // before requesting a new code or overwriting anything with recovery material.
  func settle(recovery: String? = nil) async throws -> Bool {
    var state = try vault.trust()
    if !state.pending && !state.deviceKey && (state.initialized == true || state.published) {
      if state.removalSubmitted == true { try await vault.catchUp() }
      guard !state.backupRequired, try vault.trust().removalSubmitted != true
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
    case .replaceRecoveryKey(let present):
      let state = try vault.trust()
      guard state.removalSubmitted == nil, !state.backupRequired || state.replacing else {
        throw SessionFailure.backupRequired
      }
      try await vault.replaceRecoveryKey(present: present)
    case .revoke(let device):
      let state = try vault.trust()
      guard !state.backupRequired, state.removalSubmitted == nil else {
        throw SessionFailure.backupRequired
      }
      try await vault.prepareRemoval(device)
    case .confirmRevocation(let entry):
      guard try vault.trust().removalSubmitted != nil else { return }
      let activated = try await vault.activateRemoval(entry)
      try await vault.catchUp()
      guard activated else { throw SyncFailure.changed }
      guard try vault.trust().removalSubmitted == nil else { throw SessionFailure.unavailable }
    case .cancelRevocation:
      if try vault.trust().removalSubmitted != nil { try vault.discardRemoval() }
    case .refresh, .recover, .confirmBackup, .move: break
    }
  }
}
