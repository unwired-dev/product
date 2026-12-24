import CryptoKit
import Foundation

extension SessionVault {
  public struct Trust {
    public let pending: Bool
    public let initialized: Bool?
    public let deviceKey: Bool
    public let enrolling: Bool
    public let epoch: Int?
    public let published: Bool
    public let backupRequired: Bool
    public let replacing: Bool
    public let removalSubmitted: Bool?
  }

  public func trust() throws -> Trust {
    let saved = try store.saved()
    guard saved.accountRemoval == nil, let product = saved.product,
      store.productSync != nil
    else { throw RegistrationError.unavailable }
    let account = product.productAccountId
    let vault = try store.loadVault(account)
    let hasDeviceKey = try store.keys.read(store.deviceKeyAccount(account)) != nil
    // A superseded key cannot unlock anything. Once the device key has
    // gone there is no replacement to save before requesting admission.
    let needsBackup =
      vault?.replacement != nil && (hasDeviceKey || vault?.replacement != .superseded)
    return Trust(
      pending: product.pending == true, initialized: product.productSyncMaterialInitialized,
      deviceKey: hasDeviceKey,
      enrolling: try store.loadEnrollment(product) != nil, epoch: vault?.ring.current,
      published: vault?.published == true,
      backupRequired: vault?.recoveryKeyConfirmed == false || needsBackup,
      replacing: needsBackup,
      removalSubmitted: vault?.revocation?.submitted)
  }

  // Transient display only. Neither the engine's session snapshot nor the roster holds codes.
  public func backupPrompt(account: String) throws -> (enrollment: String?, recovery: String?) {
    let saved = try store.saved()
    guard saved.accountRemoval == nil, let product = saved.product,
      account == product.productAccountId
    else { throw RegistrationError.unavailable }
    if product.pending == true {
      let enrollment = try store.loadEnrollment(product)
      return (try enrollment.map { try EnrollmentCode(parsing: $0.code).display }, nil)
    }
    guard let vault = try store.loadVault(account), vault.published else { return (nil, nil) }
    let key =
      vault.revocation?.recoveryKey ?? (vault.recoveryKeyConfirmed ? nil : vault.recoveryKey)
    return (nil, try key.map { try RecoveryKey(bytes: $0).display })
  }

  public func beginSync() throws {
    _ = try trust()
    if let expiry = (store.identity ?? store.session)?.tokenExpiresAt,
      expiry <= Date().timeIntervalSince1970
    {
      throw RegistrationError.staleAuthentication
    }
    try store.adoptIdentity()
  }

  public func finishSync() { store.finishSynchronization() }

  public func initializeKeys() async throws -> Bool {
    struct Reply: Decodable { let initialized: Bool }
    let keys = try store.createKeyRing()
    let reply: Reply = try await result(
      .mutation, "productSync:initialize",
      [
        "encryptedPayload": keys["recoveryEnvelope"] as Any,
        "recoveryVerifier": keys["recoveryVerifier"] as Any,
        "deviceEncryptionPublicKey": keys["deviceKey"] as Any,
      ])
    try store.recordInitialization(reply.initialized)
    return reply.initialized
  }

  public func confirmBackup(_ entry: String) throws { try store.confirmRecoveryKey(entry) }
  public func reenroll() async throws { try await store.reenroll() }
  public func confirmAdmission() async throws -> Bool { try await store.confirmAdmission() }

  public func requestEnrollment() async throws {
    struct Reply: Decodable { let expiresAt: Double }
    let keys = try store.beginEnrollment(notice: nil)
    let _: Reply = try await result(
      .mutation, "productSyncEnrollment:request",
      [
        "enrollmentPublicKey": keys["enrollmentPublicKey"] as Any,
        "deviceEncryptionPublicKey": keys["deviceKey"] as Any,
      ])
  }

  public enum Collection { case waiting, renew, stored }

  public func collectEnrollment() async throws -> Collection {
    struct Status: Decodable {
      enum State: String, Decodable { case pending, approved, cancelled, expired }
      struct Approval: Decodable {
        let ciphertextBase64: String
        let encapsulatedKeyBase64: String
        let keyVersion: Int
      }
      let state: State
      let approval: Approval?
    }
    let reply: Status = try await result(.mutation, "productSyncEnrollment:status")
    switch reply.state {
    case .pending: return .waiting
    case .cancelled, .expired: return .renew
    case .approved:
      guard let approval = reply.approval,
        try store.openEnrollment([
          "keyVersion": approval.keyVersion,
          "encapsulatedKeyBase64": approval.encapsulatedKeyBase64,
          "ciphertextBase64": approval.ciphertextBase64,
        ])
      else { return .renew }
      return .stored
    }
  }

  private struct Pending: Decodable {
    let pendingDeviceId: String
    let deviceEncryptionPublicKey: String
    let enrollmentPublicKey: String
  }

  private struct Device: Decodable {
    let id: String
    let deviceEncryptionPublicKey: String?
    let displayName: String
    let registeredAt: Double
  }

  private func pending() async throws -> [Pending] {
    try await result(.mutation, "productSyncEnrollment:listPending")
  }

  private func devices() async throws -> [Device] {
    try await result(.query, "productAccount:listTrustedDevices")
  }

  // The roster grants membership only. Activity is client-reported under a
  // device-bound identifier, never inferred from server request timestamps.
  private func reports() async throws -> (
    values: [String: TrustedDeviceRecord], revisions: [String: Double]
  ) {
    var values = [String: TrustedDeviceRecord]()
    var revisions = [String: Double]()
    try await pages("device.", unreadable: { revisions[$0] = $1 }) { rows in
      for row in rows { revisions[row.payloadIdentifier] = row.updatedAt }
      for case let fields as [String: Any] in try store.openProfileRecords(rows.map(object)) {
        guard
          let report = try? JSONDecoder().decode(
            TrustedDeviceRecord.self,
            from: JSONSerialization.data(withJSONObject: fields)),
          !report.device.isEmpty, !report.deviceKind.isEmpty,
          (1...9_007_199_254_740_991).contains(report.version),
          abs(report.activeAt) <= 8_640_000_000_000_000
        else { continue }
        values[report.device] = report
      }
    }
    return (values, revisions)
  }

  public func reportActivity() async throws {
    guard let product = try store.saved().product, product.pending != true else {
      throw RegistrationError.unavailable
    }
    let id = product.trustedDeviceId
    let records = try await reports()
    let kind = RegistrationStore.deviceKind
    let now = Date().timeIntervalSince1970 * 1000
    let previous = records.values[id]
    if let previous, previous.deviceKind == kind, now - previous.activeAt < 900_000 { return }
    let version = previous?.version ?? 0
    guard version < Int.max else { throw RegistrationError.unavailable }
    var args = try store.sealProfileRecord([
      "kind": "device", "device": id, "version": version + 1, "deviceKind": kind, "activeAt": now,
    ])
    guard let identifier = args["payloadIdentifier"] as? String else {
      throw RegistrationError.unavailable
    }
    args["expectedUpdatedAt"] = records.revisions[identifier]
    let saved: StoredPayload = try await write("productSync:putEncryptedPayloadIfUnchanged", args)
    guard saved.payloadIdentifier == identifier else { throw RegistrationError.unavailable }
  }

  public func roster() async throws -> (
    pending: [String],
    trusted: [(
      id: String, name: String, kind: String?, registeredAt: Double, activeAt: Double?,
      current: Bool
    )]
  ) {
    guard let product = try store.saved().product else { throw RegistrationError.unavailable }
    let requests = try await pending()
    let activity = try await reports().values
    let trusted = try await devices()
    return (
      requests.map(\.pendingDeviceId),
      trusted.map {
        let current = $0.id == product.trustedDeviceId
        let record = activity[$0.id]
        return (
          $0.id, $0.displayName, current ? RegistrationStore.deviceKind : record?.deviceKind,
          $0.registeredAt, current ? nil : record?.activeAt, current
        )
      }
    )
  }

  public func contactEmail(account: String) throws -> String? {
    let saved = try store.saved()
    guard saved.accountRemoval == nil, saved.product?.productAccountId == account,
      saved.product?.pending != true
    else { throw RegistrationError.unavailable }
    return saved.contactEmail
  }

  public func answer(_ id: String, code: String?) async throws {
    guard !id.isEmpty else { throw RegistrationError.enrollmentUnavailable }
    guard let code else {
      struct Reply: Decodable { let declined: Bool }
      let reply: Reply = try await result(
        .mutation, "productSyncEnrollment:decline", ["pendingDeviceId": id])
      guard reply.declined else { throw RegistrationError.enrollmentUnavailable }
      return
    }
    guard let candidate = try await pending().first(where: { $0.pendingDeviceId == id })
    else { throw RegistrationError.enrollmentUnavailable }
    let request = [
      "pendingDeviceId": id, "enrollmentPublicKey": candidate.enrollmentPublicKey,
      "deviceEncryptionPublicKey": candidate.deviceEncryptionPublicKey,
    ]
    let sealed = try store.sealEnrollment(code, request: request)
    struct Reply: Decodable { let approved: Bool }
    let reply: Reply = try await result(
      .mutation, "productSyncEnrollment:approve",
      sealed.merging(request) { $1 })
    guard reply.approved else { throw RegistrationError.enrollmentUnavailable }
  }

  private func recovery() async throws -> StoredPayload {
    let id = "product-account-recovery-v1"
    let record: StoredPayload = try await result(
      .query, "productSync:getEncryptedPayloadForTrustedDevice",
      ["payloadIdentifier": id, "mailProfileCapability": 1])
    guard record.payloadIdentifier == id else { throw RegistrationError.unavailable }
    return record
  }

  // Another device can replace the account's key before this one confirms it. That changes the
  // published envelope and its verifier together; a change to only one of them may be damage.
  func findReplacedKey() async throws {
    let vault = try store.publishedVault()
    guard !vault.recoveryKeyConfirmed, let key = vault.recoveryKey else { return }
    let account = vault.productAccountId
    let first = try RecoveryKey(bytes: key)
    do {
      let replaced: Bool = try await result(
        .query, "productSync:isRecoveryKeyReplaced",
        ["recoveryVerifier": KeyRingEnvelope.recoveryVerifier(first, account: account)])
      guard replaced else { return }
      let envelope = try await recovery().encryptedPayload
      if (try? KeyRingEnvelope.openRecovery(envelope, key: first, account: account)) != nil {
        return
      }
    } catch let error as RegistrationError where error.endsAccess {
      throw error
    } catch {
      // A failed check proves nothing. The key stays, mail still syncs and a later sync checks again.
      try Task.checkCancellation()
      return
    }
    store.replacedRecoveryKey = SHA256.hash(data: key)
  }

  private func replacementVault(_ proposal: RecoveryReplacement, account: String) throws
    -> ProductSyncVault
  {
    let vault = try store.publishedVault()
    guard try store.saved().accountRemoval == nil, vault.productAccountId == account,
      vault.replacement == proposal, vault.revocation == nil
    else { throw RegistrationError.unavailable }
    return vault
  }

  // Marks a submitted key as superseded once another device's key has won, so it is never
  // shown or sent again.
  private func supersedeReplacement(by current: StoredPayload) throws -> ProductSyncVault {
    var vault = try store.publishedVault()
    guard vault.recoveryKeyConfirmed, vault.revocation == nil else {
      throw RegistrationError.unavailable
    }
    guard case .proposed(_, let envelope, let expected) = vault.replacement,
      current.encryptedPayload != envelope,
      // A proposal without a revision must not overwrite a key its device did not know.
      expected.map({ current.updatedAt != $0 })
        ?? (current.encryptedPayload != vault.recoveryEnvelope)
    else { return vault }
    vault.replacement = .superseded
    try store.saveVault(vault)
    return vault
  }

  // A new key is neither saved nor sent until the person confirms it, and may then replace only
  // the revision read here. A confirmed key whose request had no definite answer comes back
  // without a revision instead, so no second key can compete with it.
  public func prepareRecoveryKey() async throws -> (key: String, revision: Double?) {
    let current = try await recovery()
    let vault = try supersedeReplacement(by: current)
    if case .proposed(let bytes, _, _) = vault.replacement {
      return (try RecoveryKey(bytes: bytes).display, nil)
    }
    guard try store.keys.read(store.deviceKeyAccount(vault.productAccountId)) != nil else {
      throw RegistrationError.unavailable
    }
    return (RecoveryKey.generate().display, current.updatedAt)
  }

  // Whether this key's request was sent and has no definite answer yet.
  public func awaitsReplacement(_ shown: String) throws -> Bool {
    let vault = try store.publishedVault()
    guard vault.revocation == nil else { throw RegistrationError.unavailable }
    guard case .proposed(let bytes, _, _) = vault.replacement else { return false }
    return try RecoveryKey(parsing: shown).bytes == bytes
  }

  public func confirmsRecoveryKey(_ shown: String, _ entry: String) -> Bool {
    (try? RecoveryKey(parsing: shown))?.confirms(entry) == true
  }

  // A read of the old revision cannot rule out a late commit. Only retry
  // the saved envelope, verifier and revision, never a new key at that revision.
  // Without a revision this only finishes a submitted replacement.
  public func replaceRecoveryKey(_ shown: String, preparedAt revision: Double?) async throws {
    let key = try RecoveryKey(parsing: shown)
    let current = try await recovery()
    var vault = try supersedeReplacement(by: current)
    let account = vault.productAccountId
    let previous = vault.replacement
    let envelope: EncryptedPayload
    if let previous, case .proposed(let bytes, let saved, _) = previous {
      guard bytes == key.bytes else { throw WriteFailure.changed }
      envelope = saved
      if current.encryptedPayload == saved {
        return try resolveReplacement(previous, account: account, winner: current)
      }
    } else {
      // Another window settled the request, so this key is current already or superseded.
      guard let revision else {
        guard vault.recoveryKey == key.bytes,
          current.encryptedPayload == vault.recoveryEnvelope
        else { throw WriteFailure.changed }
        return
      }
      guard current.updatedAt == revision else { throw WriteFailure.changed }
      envelope = try KeyRingEnvelope.recovery(vault.ring, key: key, account: account)
    }
    guard current.encryptedPayload.keyVersion == vault.ring.current,
      envelope.keyVersion == vault.ring.current,
      try store.keys.read(store.deviceKeyAccount(account)) != nil
    else { throw RegistrationError.unavailable }
    let proposal = RecoveryReplacement.proposed(
      key: key.bytes, envelope: envelope, expectedUpdatedAt: current.updatedAt)
    let arguments: [String: Any] = [
      "expectedUpdatedAt": current.updatedAt, "encryptedPayload": try object(envelope),
      "recoveryVerifier": KeyRingEnvelope.recoveryVerifier(key, account: account),
    ]
    try Task.checkCancellation()
    if previous != proposal {
      vault.replacement = proposal
      try store.saveVault(vault)
    }
    let response: (Int, Data)
    do {
      response = try await request(.action, "/product-sync/recovery-material", arguments)
    } catch let error as RegistrationError where error.endsAccess {
      throw error
    } catch {
      _ = try replacementVault(proposal, account: account)
      let readback = try await recovery()
      guard readback.updatedAt > current.updatedAt else { throw error }
      return try resolveReplacement(proposal, account: account, winner: readback)
    }
    let (status, data) = response
    switch status {
    case 200:
      let winner = try JSONDecoder().decode(StoredPayload.self, from: data)
      guard winner.payloadIdentifier == current.payloadIdentifier else {
        throw RegistrationError.unavailable
      }
      return try resolveReplacement(proposal, account: account, winner: winner)
    case 400, 401, 403, 409:
      // A refusal only settles this request. A prior attempt may still commit.
      if previous == nil || previous == .superseded {
        var held = try replacementVault(proposal, account: account)
        held.replacement = previous
        try store.saveVault(held)
      }
      if status == 401 { throw RegistrationError.staleAuthentication }
      if status == 403 {
        struct Failure: Decodable { let code: String }
        let code = try? JSONDecoder().decode(Failure.self, from: data).code
        throw code.flatMap { RegistrationStore.backendErrors[$0] } ?? RegistrationError.unavailable
      }
      throw WriteFailure.changed
    default: throw RegistrationError.unavailable
    }
  }

  private func resolveReplacement(
    _ proposal: RecoveryReplacement, account: String, winner: StoredPayload
  ) throws {
    var held = try replacementVault(proposal, account: account)
    guard case .proposed(let bytes, let envelope, let expected) = proposal else {
      throw WriteFailure.changed
    }
    guard winner.encryptedPayload == envelope else {
      if let expected, winner.updatedAt > expected {
        held.replacement = .superseded
        try store.saveVault(held)
      }
      throw WriteFailure.changed
    }
    guard held.ring.current == envelope.keyVersion else { throw WriteFailure.changed }
    held.recoveryKey = bytes
    held.recoveryEnvelope = envelope
    held.recoveryKeyConfirmed = true
    held.supersededRemoval = nil
    held.replacement = nil
    try store.saveVault(held)
  }

  public func readsAsRecoveryKey(_ entry: String) -> Bool { store.readsAsRecoveryKey(entry) }
  public func recover(_ entry: String) async throws {
    let rejected: Bool
    if try trust().pending {
      rejected = try await store.recoverPendingDevice(entry)
    } else {
      let envelope = try await recovery().encryptedPayload
      rejected = try await store.recoverTrustedDevice(entry, envelope: object(envelope))
    }
    if rejected { throw RegistrationError.recoveryKeyMismatch }
  }

  public func preparedRemoval(account: String) throws -> (
    device: String, proposal: String, submitted: Bool
  )? {
    let saved = try store.saved()
    guard saved.accountRemoval == nil, saved.product?.productAccountId == account,
      saved.product?.pending != true
    else { throw RegistrationError.unavailable }
    guard let pending = try store.loadVault(account)?.revocation else { return nil }
    return (pending.request.trustedDeviceId, pending.request.proposalId, pending.submitted)
  }

  public func supersededRemoval(account: String, acknowledging shown: String? = nil) throws
    -> String?
  {
    let saved = try store.saved()
    guard saved.accountRemoval == nil, saved.product?.productAccountId == account,
      saved.product?.pending != true
    else { throw RegistrationError.unavailable }
    var vault = try store.publishedVault()
    guard let shown, vault.supersededRemoval == shown else { return vault.supersededRemoval }
    vault.supersededRemoval = nil
    try store.saveVault(vault)
    return nil
  }

  public func prepareRemoval(_ target: String) async throws {
    let revision = try await recovery().updatedAt
    let roster = try await devices()
    guard Set(roster.map(\.id)).count == roster.count else { throw RegistrationError.unavailable }
    guard roster.contains(where: { $0.id == target }) else { throw WriteFailure.changed }
    try store.prepareRevocation([
      "trustedDeviceId": target, "expectedRecoveryUpdatedAt": revision,
      "devices": roster.filter { $0.id != target }.map {
        ["id": $0.id, "deviceEncryptionPublicKey": $0.deviceEncryptionPublicKey as Any]
      },
    ])
  }

  public func discardRemoval(proposal: String) throws {
    // Another window may already have settled or replaced the displayed proposal.
    guard let pending = try store.publishedVault().revocation,
      pending.request.proposalId == proposal, !pending.submitted
    else { return }
    try store.discardRevocation()
  }

  public func activateRemoval(_ entry: String, proposal id: String) async throws -> Bool {
    struct Success: Decodable { let keyEpoch: Int }
    struct Failure: Decodable { let code: String }
    guard let pending = try store.publishedVault().revocation,
      pending.request.proposalId == id
    else { throw WriteFailure.changed }
    let submitted = pending.submitted
    let proposal: [String: Any]
    do { proposal = try store.submitRevocation(entry) } catch RegistrationError.recoveryKeyMismatch
    { throw WriteFailure.mismatch }
    let (status, data) = try await request(.action, "/trusted-devices/revoke", proposal)
    let code = try? JSONDecoder().decode(Failure.self, from: data).code
    switch status {
    case 200:
      let reply = try JSONDecoder().decode(Success.self, from: data)
      guard let epoch = proposal["expectedKeyEpoch"] as? Int, reply.keyEpoch == epoch + 1
      else { throw RegistrationError.unavailable }
      return true
    case 409 where code == "KEY_ROTATION_CONFLICT" || code == "TRUSTED_DEVICE_ALREADY_REMOVED":
      if submitted {
        // A retry can lose a roster race while the first request can still
        // commit. A newly admitted device might leave again. Only a newer
        // wrapper or a vanished survivor makes that request obsolete. The
        // server retains the target after sign-out and never seals to it.
        if code == "KEY_ROTATION_CONFLICT",
          try await recovery().updatedAt <= pending.request.expectedRecoveryUpdatedAt
        {
          let roster = Set(try await devices().map(\.id))
          let survivors = pending.request.envelopes.map(\.trustedDeviceId)
          guard !roster.isSuperset(of: survivors) else { throw RegistrationError.unavailable }
        }
        // Read after the irreversible change, in case the first request won.
        if try await removalReceipt(id) != nil { return true }
      }
      guard try store.publishedVault().revocation?.request.proposalId == id else {
        throw WriteFailure.changed
      }
      try store.discardRevocation()
      if code == "KEY_ROTATION_CONFLICT", try trust().deviceKey {
        try await catchUp()
        try await prepareRemoval(pending.request.trustedDeviceId)
      }
      return false
    case 400, 401, 403, 404, 409:
      if submitted == false { try store.withdrawRevocation() }
      if status == 401 { throw RegistrationError.staleAuthentication }
      throw code.flatMap { RegistrationStore.backendErrors[$0] } ?? RegistrationError.unavailable
    default: throw RegistrationError.unavailable
    }
  }

  func object(_ value: some Encodable) throws -> [String: Any] {
    guard
      let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        as? [String: Any]
    else { throw RegistrationError.unavailable }
    return object
  }
}
