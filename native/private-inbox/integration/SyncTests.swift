import AppleAdapters
import Foundation
import MailDomain
import MailEngine
import MailPresentation
import Testing

@testable import PrivateInbox

// Replay the Convex wire contract across separate Keychain services. Only the server and
// Google are simulated. The proposals, approvals, ciphertext and saved sessions are real.
@MainActor final class SyncFixture {
  let backend = SyntheticProductSyncBackend()
  let apple = SyntheticAppleRegistrationProvider()
  let account = "account-synthetic-product-subject"
  var requests = [String: [String: Any]]()
  var approvals = [String: [String: Any]]()
  var rotations = [String: [String: Any]]()
  var proposal: String?
  var removalKeyCurrent = true
  var targetLeavesDuringRemoval = false
  var delayRemoval = false
  var delayedRemoval: BackendRequest?
  var loseAdmissionReply = false
  var acknowledgements = Set<String>()
  var hideRotationOnce = false
  var loseProfileReply = false
  var fenced = false
  var rejectReplacement = false
  var replacementStatus: Int?
  var recoveryRevision = 1.0
  var delayReplacement = false
  var delayedEnvelope: EncryptedPayload?
  var fractionalSchemas = Set<String>()
  var loseReplacementReply = false
  var recoveryUnavailable = false
  var onRequest: ((String) -> Void)?
  // The server answers this request that the device was removed, and then none.
  var revokesDuring: String?
  // This request gets no answer.
  var unanswered: String?
  // How the server refuses the next Product Sign-In.
  var refusesSignIn: RegistrationError?
  var items = DeviceKeychain.Items.system
  var onRevocationCheck: (() -> Void)?
  var replacements = 0
  var staleWrites = 0
  var conflict: StoredPayload?
  var interveningRecord: StoredPayload?
  var services = [DeviceKeychain]()

  func cleanup() {
    for keys in services {
      for name in [
        "registration", "product-sync.", "product-sync-enrollment.", "product-sync-device-key.",
      ] {
        try? keys.remove(name == "registration" ? name : name + account)
      }
    }
  }

  // As another device's replacement does, publishes a new envelope with its verifier.
  func replaceRecoveryKey(_ account: String, ring: ProductSyncKeyRing) throws {
    let key = RecoveryKey.generate()
    backend.recovery[account] = try KeyRingEnvelope.recovery(ring, key: key, account: account)
    backend.verifiers[account] = KeyRingEnvelope.recoveryVerifier(key, account: account)
    recoveryRevision += 1
  }

  func device(
    reopening previous: RegistrationStore? = nil, cache: PrivateInboxStore? = nil,
    microsoft: SyntheticMicrosoftMailProvider? = nil, imap: any ImapProvider = SwiftMailImap(),
    smtp: any SmtpProvider = SwiftMailSmtp()
  ) -> (
    RegistrationStore, AppleSession, SessionCoordinator
  ) {
    let keys =
      previous?.keychain
      ?? DeviceKeychain(service: "dev.unwired.sync.tests.\(UUID().uuidString)", items: items)
    services.append(keys)
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let store = RegistrationStore(
      keys: keys, deployment: "https://synthetic.example.invalid", clientID: "synthetic-client",
      provider: google, apple: apple, microsoft: microsoft, imap: imap, smtp: smtp,
      productSync: backend.backend,
      deviceRevoked: { [self] in
        onRevocationCheck?()
        return backend.revoked.contains($0.trustedDeviceId)
      },
      transport: { [self] request in try await send(request, keys: keys) },
      mailCache: cache,
      connect: { [self] _, device, _ in
        if let refusesSignIn { throw refusesSignIn }
        return try backend.connect(account, device: device)
      })
    let adapter = AppleSession(SessionVault(store))
    return (store, adapter, SessionCoordinator(adapter))
  }

  func object(_ value: some Encodable) throws -> Any {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
  }

  func row(_ fields: [String: Any]) throws -> StoredPayload {
    var fields = fields
    backend.clock += 1
    fields["updatedAt"] = backend.clock
    return try JSONDecoder().decode(
      StoredPayload.self, from: JSONSerialization.data(withJSONObject: fields))
  }

  func send(_ request: BackendRequest, keys: DeviceKeychain) async throws -> (Int, Data) {
    let product = try #require(request.product)
    let id = product.trustedDeviceId
    let args = request.args
    let value: Any
    let wire = try JSONSerialization.data(withJSONObject: args)
    #expect(!String(decoding: wire, as: UTF8.self).contains("same@example.invalid"))
    if request.path == revokesDuring {
      backend.offline = true
      throw RegistrationError.revoked
    }
    if request.path == unanswered { throw URLError(.timedOut) }
    if product.pending != true { try backend.trusted(product) }
    onRequest?(request.path)
    switch request.path {
    case "productSyncEnrollment:request":
      _ = try backend.pendingDevice(product)
      requests[id] = [
        "pendingDeviceId": id, "enrollmentPublicKey": args["enrollmentPublicKey"] as Any,
        "deviceEncryptionPublicKey": args["deviceEncryptionPublicKey"] as Any,
      ]
      value = ["expiresAt": backend.clock + 900_000]
    case "productSyncEnrollment:listPending":
      value = Array(requests.filter { backend.pending[$0.key] != nil }.values)
    case "productSyncEnrollment:approve":
      let target = try #require(args["pendingDeviceId"] as? String)
      approvals[target] = args
      backend.pending[target]?.approved = true
      backend.pending[target]?.deviceKey = Data(
        base64Encoded: try #require(args["deviceEncryptionPublicKey"] as? String))
      value = ["approved": true]
    case "productSyncEnrollment:status":
      if let approval = approvals[id] {
        value = ["state": "approved", "approval": approval] as [String: Any]
      } else {
        value = ["state": "pending"]
      }
    case "productSyncEnrollment:complete", "productAccount:acknowledgeProductSyncKeyRotation":
      let bytes = try #require(try keys.read("product-sync." + account))
      let saved = try JSONDecoder().decode(ProductSyncVault.self, from: bytes)
      #expect(saved.ring.current == backend.epoch(account))
      if product.pending == true {
        requests[id] = nil
        let response = try backend.transport(request)
        if loseAdmissionReply { throw URLError(.timedOut) }
        return response
      }
      acknowledgements.insert(id)
      value = ["keyEpoch": saved.ring.current]
    case "productAccount:getProductSyncKeyRotation":
      if hideRotationOnce {
        hideRotationOnce = false
        value = NSNull()
      } else {
        value = rotations[id] as Any? ?? NSNull()
      }
    case "productAccount:getKeyRotationProposal":
      if proposal == nil { return (200, Data(#"{"status":"success","value":null}"#.utf8)) }
      #expect(args["proposalId"] as? String == proposal)
      value =
        ["keyEpoch": backend.epoch(account), "recoveryKeyCurrent": removalKeyCurrent]
        as [String: Any]
    case "productAccount:listTrustedDevices":
      value = (backend.devices[account] ?? []).map {
        [
          "id": $0,
          "displayName": "Test iPhone", "platform": "ios", "registeredAt": backend.clock - 60000,
          "lastSeenAt": backend.clock,
          "deviceEncryptionPublicKey": backend.deviceKeys[$0]?.base64EncodedString() as Any,
        ]
      }
    case "productAccount:unregisterTrustedDevice":
      value = ["registered": false]
    case "productSync:getEncryptedPayloadForTrustedDevice":
      if recoveryUnavailable { throw URLError(.notConnectedToInternet) }
      value = try object(
        StoredPayload(
          payloadIdentifier: "product-account-recovery-v1",
          encryptedPayload: #require(backend.recovery[account]), updatedAt: recoveryRevision))
    case "productSync:isRecoveryKeyReplaced":
      if recoveryUnavailable { throw URLError(.notConnectedToInternet) }
      return try backend.transport(request)
    case "/product-sync/recovery-material":
      replacements += 1
      let expected = try #require(args["expectedUpdatedAt"] as? Double)
      #expect(
        Set(args.keys) == [
          "trustedDeviceId", "trustedDeviceCredential", "expectedUpdatedAt",
          "encryptedPayload", "recoveryVerifier",
        ])
      let candidate = try JSONDecoder().decode(
        EncryptedPayload.self,
        from: JSONSerialization.data(withJSONObject: #require(args["encryptedPayload"])))
      let local = try JSONDecoder().decode(
        ProductSyncVault.self,
        from: #require(try keys.read("product-sync." + account)))
      guard case .proposed(_, let saved, let revision) = local.replacement else {
        throw RegistrationError.unavailable
      }
      #expect(revision == expected)
      #expect(saved == candidate)
      if let replacementStatus {
        return (replacementStatus, Data(#"{"code":"TRUSTED_DEVICE_REVOKED"}"#.utf8))
      }
      if delayReplacement {
        delayedEnvelope = candidate
        throw URLError(.timedOut)
      }
      if let delayedEnvelope {
        #expect(candidate == delayedEnvelope)
        backend.recovery[account] = delayedEnvelope
        recoveryRevision += 1
      }
      if rejectReplacement { return (409, Data()) }
      if expected == recoveryRevision {
        recoveryRevision += 1
        backend.recovery[account] = candidate
        backend.verifiers[account] = args["recoveryVerifier"] as? String
      }
      if loseReplacementReply {
        recoveryUnavailable = true
        throw URLError(.timedOut)
      }
      return (
        200,
        try JSONEncoder().encode(
          StoredPayload(
            payloadIdentifier: "product-account-recovery-v1",
            encryptedPayload: #require(backend.recovery[account]), updatedAt: recoveryRevision))
      )
    case "/trusted-devices/revoke":
      let target = try #require(args["trustedDeviceToRevokeId"] as? String)
      if delayRemoval {
        guard delayedRemoval != nil else {
          delayedRemoval = request
          throw URLError(.timedOut)
        }
        return (409, Data(#"{"code":"KEY_ROTATION_CONFLICT"}"#.utf8))
      }
      if targetLeavesDuringRemoval {
        backend.devices[account]?.removeAll { $0 == target }
        return (409, Data(#"{"code":"KEY_ROTATION_CONFLICT"}"#.utf8))
      }
      proposal = try #require(args["proposalId"] as? String)
      backend.revoked.insert(target)
      backend.devices[account]?.removeAll { $0 == target }
      backend.committed[account] = 2
      backend.recovery[account] = try JSONDecoder().decode(
        EncryptedPayload.self,
        from: JSONSerialization.data(withJSONObject: #require(args["recoveryWrappedAccountKey"])))
      backend.verifiers[account] = args["recoveryVerifier"] as? String
      for var item in try #require(args["keyEnvelopes"] as? [[String: Any]]) {
        item["keyEpoch"] = 2
        rotations[try #require(item["trustedDeviceId"] as? String)] = item
      }
      throw URLError(.timedOut)
    case "productSync:listEncryptedPayloadsForTrustedDevice":
      let prefix = try #require(args["payloadIdentifierPrefix"] as? String)
      let rows = try await backend.backend.list(#require(request.identity), product, prefix)
      var page = try #require(try object(rows) as? [[String: Any]])
      for index in page.indices where fractionalSchemas.contains(rows[index].payloadIdentifier) {
        var envelope = try #require(page[index]["encryptedPayload"] as? [String: Any])
        envelope["schemaVersion"] = 1.5
        page[index]["encryptedPayload"] = envelope
      }
      value = ["page": page, "isDone": true, "continueCursor": ""] as [String: Any]
    case "productSync:putEncryptedPayloadIfUnchanged":
      let record = try row(args)
      if record.encryptedPayload.keyVersion < backend.epoch(account) {
        staleWrites += 1
        return (
          400,
          Data(
            #"{"status":"error","errorData":{"code":"PRODUCT_SYNC_KEY_ROTATION_REQUIRED"}}"#.utf8)
        )
      }
      value = try await object(
        backend.backend.put(
          #require(request.identity), product,
          record.payloadIdentifier, record.encryptedPayload, args["expectedUpdatedAt"] as? Double))
    case "productSync:declareMailProfileCapability": value = ["fenced": fenced]
    case "pushRelay:removeGmailConnection": value = ["hasRemainingGmailConnections": true]
    case "productSync:putEncryptedPayloadsAtomically":
      let writes = try #require(args["writes"] as? [[String: Any]])
      let rows = try writes.map(row)
      if let interveningRecord {
        backend.records[account, default: [:]][interveningRecord.payloadIdentifier] =
          interveningRecord
        self.interveningRecord = nil
      }
      let checks = try #require(args["checks"] as? [[String: Any]])
      let stale = checks.contains { check in
        guard let id = check["payloadIdentifier"] as? String else { return true }
        return check["expectedUpdatedAt"] as? Double != backend.records[account]?[id]?.updatedAt
      }
      if stale {
        let current = checks.compactMap { check in
          (check["payloadIdentifier"] as? String).flatMap { backend.records[account]?[$0] }
        }
        value = ["committed": false, "payloads": try object(current)] as [String: Any]
      } else if let conflict {
        #expect(rows.count == (conflict.payloadIdentifier.hasPrefix("profile.") ? 1 : 2))
        backend.records[account, default: [:]][conflict.payloadIdentifier] = conflict
        self.conflict = nil
        value = ["committed": false, "payloads": try object([conflict])] as [String: Any]
      } else {
        for (fields, row) in zip(writes, rows) {
          #expect(
            fields["expectedUpdatedAt"] as? Double
              == backend.records[account]?[row.payloadIdentifier]?.updatedAt)
          backend.records[account, default: [:]][row.payloadIdentifier] = row
        }
        if loseProfileReply { throw URLError(.timedOut) }
        value = ["committed": true, "payloads": try object(rows)] as [String: Any]
      }
    default: return try backend.transport(request)
    }
    return (200, try JSONSerialization.data(withJSONObject: ["status": "success", "value": value]))
  }
}

extension PrivateInboxTests {
  // Signs in, backs up the first Recovery Key and returns it.
  @MainActor private func backedUp(
    _ adapter: AppleSession, _ session: SessionCoordinator, _ provider: ProductProvider = .google
  ) async throws -> (account: MailboxScope.Account, key: String) {
    guard case .account(let active) = try await session.signIn(provider) else {
      throw SessionFailure.unavailable
    }
    let key = try #require(adapter.backupPrompt(account: active.account).recovery)
    _ = try await session.synchronize(.confirmBackup(String(key.suffix(4))), for: active.account)
    return (active.account, key)
  }

  @MainActor private func prepare(_ session: SessionCoordinator, _ account: MailboxScope.Account)
    async throws -> (key: String, revision: Double?)
  {
    var shown: (key: String, revision: Double?)?
    _ = try await session.synchronize(.prepareRecoveryKey { shown = ($0, $1) }, for: account)
    return try #require(shown)
  }

  private func confirm(_ key: String, at revision: Double? = nil) -> SessionCoordinator.SyncCommand
  {
    .replaceRecoveryKey(key, confirmedBy: String(key.suffix(4)), preparedAt: revision)
  }

  @Test(arguments: [true, false]) @MainActor
  func interruptedLegacyReplacementResumesAgainstTheSameConfirmedWrapper(superseded: Bool)
    async throws
  {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    let account = try await backedUp(adapter, session).account
    var vault = try store.publishedVault()
    let key = RecoveryKey.generate()
    let envelope = try KeyRingEnvelope.recovery(vault.ring, key: key, account: account.id)
    vault.replacement = .proposed(key: key.bytes, envelope: envelope, expectedUpdatedAt: nil)
    try store.saveVault(vault)
    let (_, _, restarted) = fixture.device(reopening: store)
    _ = try await restarted.restore()
    #expect(try await prepare(restarted, account) == (key.display, nil))
    if superseded {
      let winner = try KeyRingEnvelope.recovery(vault.ring, key: .generate(), account: account.id)
      fixture.backend.recovery[account.id] = winner
      fixture.recoveryRevision += 1
      await #expect(throws: SyncFailure.changed) {
        try await restarted.synchronize(confirm(key.display), for: account)
      }
      #expect(fixture.replacements == 0)
      #expect(try store.publishedVault().replacement == .superseded)
      #expect(fixture.backend.recovery[account.id] == winner)
      return
    }
    _ = try await restarted.synchronize(confirm(key.display), for: account)
    #expect(fixture.backend.recovery[account.id] == envelope)
    #expect(try store.publishedVault().replacement == nil)
  }

  @Test @MainActor func replacementRetriesTheSameEnvelopeWhileTheFirstRequestCanStillCommit()
    async throws
  {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    let account = try await backedUp(adapter, session).account
    let shown = try await prepare(session, account)
    fixture.delayReplacement = true
    await #expect(throws: SessionFailure.offline) {
      try await session.synchronize(confirm(shown.key, at: shown.revision), for: account)
    }
    #expect(try store.publishedVault().holdsUnsettledKeys)
    fixture.delayReplacement = false
    let (_, _, restarted) = fixture.device(reopening: store)
    _ = try await restarted.restore()
    // Another window's key cannot compete with the unanswered one.
    await #expect(throws: SyncFailure.changed) {
      try await restarted.synchronize(confirm(RecoveryKey.generate().display, at: 1), for: account)
    }
    #expect(try await prepare(restarted, account) == (shown.key, nil))
    _ = try await restarted.synchronize(confirm(shown.key), for: account)
    let winner = try #require(fixture.delayedEnvelope)
    #expect(
      try KeyRingEnvelope.openRecovery(
        winner, key: RecoveryKey(parsing: shown.key), account: account.id)
        == store.publishedVault().ring)
    #expect(fixture.replacements == 2 && fixture.recoveryRevision == 2)
  }

  @Test @MainActor func replacementRenewsAnExpiredSignInOnceAndHonorsRevocation() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    let account = try await backedUp(adapter, session).account
    let shown = try await prepare(session, account)
    fixture.replacementStatus = 401
    await #expect(throws: SessionFailure.staleAuthentication) {
      try await session.synchronize(confirm(shown.key, at: shown.revision), for: account)
    }
    #expect(fixture.replacements == 2)
    #expect(try store.publishedVault().replacement == nil)
    fixture.replacementStatus = 403
    #expect(
      try await session.synchronize(confirm(shown.key, at: shown.revision), for: account)
        == .signedOut(.revoked))
    #expect(try store.loadVault(account.id) == nil)
  }

  @Test @MainActor func replacementNeedsFreshMatchingSignInAndNeverOverwritesANewerKeyOnRetry()
    async throws
  {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    let account = try await backedUp(adapter, session, .apple).account
    let original = fixture.apple.subject
    fixture.apple.subject = "another-apple-id"
    await #expect(throws: SessionFailure.invalidIdentity) {
      try await prepare(session, account)
    }
    fixture.apple.subject = original
    let (first, revision) = try await prepare(session, account)
    fixture.loseReplacementReply = true
    await #expect(throws: SessionFailure.offline) {
      try await session.synchronize(confirm(first, at: revision), for: account)
    }
    fixture.loseReplacementReply = false
    fixture.recoveryUnavailable = false
    let newer = try KeyRingEnvelope.recovery(
      store.publishedVault().ring, key: .generate(), account: account.id)
    fixture.backend.recovery[account.id] = newer
    fixture.recoveryRevision += 1
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(confirm(first), for: account)
    }
    // A second window can still show the superseded key.
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(confirm(first), for: account)
    }
    #expect(fixture.replacements == 1)
    #expect(fixture.backend.recovery[account.id] == newer)
    await #expect(throws: SessionFailure.backupRequired) { try await session.signOut() }
    let second = try await prepare(session, account)
    #expect(second.key != first && second.revision != nil)
    _ = try await session.synchronize(confirm(second.key, at: second.revision), for: account)
    _ = try await session.synchronize(confirm(second.key), for: account)
    // Another device can replace even a finished key before this window resumes it.
    fixture.backend.recovery[account.id] = newer
    fixture.recoveryRevision += 1
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(confirm(second.key), for: account)
    }
    #expect(fixture.replacements == 2)
  }

  // The shown key was never sent, or its request lost the reply, when another device or window
  // replaced the Recovery Key.
  @Test(arguments: [(false, false), (false, true), (true, true)]) @MainActor
  func replacementNeverShowsOrSendsAKeyOlderThanTheCurrentOne(sent: Bool, elsewhere: Bool)
    async throws
  {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    let account = try await backedUp(adapter, session).account
    let stale = try await prepare(session, account)
    if sent {
      fixture.loseReplacementReply = true
      await #expect(throws: SessionFailure.offline) {
        try await session.synchronize(confirm(stale.key, at: stale.revision), for: account)
      }
      fixture.loseReplacementReply = false
      fixture.recoveryUnavailable = false
    }
    if elsewhere {
      fixture.backend.recovery[account.id] = try KeyRingEnvelope.recovery(
        store.publishedVault().ring, key: .generate(), account: account.id)
      fixture.recoveryRevision += 1
    } else {
      let newer = try await prepare(session, account)
      _ = try await session.synchronize(confirm(newer.key, at: newer.revision), for: account)
    }
    let winner = fixture.backend.recovery[account.id]
    let requests = fixture.replacements
    if !sent {
      await #expect(throws: SyncFailure.changed) {
        try await session.synchronize(confirm(stale.key, at: stale.revision), for: account)
      }
    }
    let fresh = try await prepare(session, account)
    #expect(fresh.key != stale.key && fresh.revision == fixture.recoveryRevision)
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(confirm(stale.key), for: account)
    }
    #expect(fixture.replacements == requests && fixture.backend.recovery[account.id] == winner)
    _ = try await session.synchronize(confirm(fresh.key, at: fresh.revision), for: account)
    #expect(try store.publishedVault().recoveryKey == RecoveryKey(parsing: fresh.key).bytes)
  }

  @Test @MainActor func firstRecoveryKeyStaysUntilConfirmedWithoutASignIn() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (creator, created, session) = fixture.device()
    guard case .account(let active) = try await session.signIn(.google) else {
      Issue.record("Missing account")
      return
    }
    let account = active.account
    let key = try #require(try created.firstRecoveryKey(account: account))
    for entry in ["", String(key.prefix(4))] {
      await #expect(throws: SyncFailure.rejected) {
        try await session.synchronize(.confirmBackup(entry), for: account)
      }
    }
    let (store, adapter, restarted) = fixture.device(reopening: creator)
    _ = try await restarted.restore()
    #expect(try adapter.firstRecoveryKey(account: account) == key)
    store.session?.tokenExpiresAt = 0
    // A mailbox request holds the gate while the first Inbox loads.
    try adapter.beginCommand()
    let waiting = Task.immediate {
      try await restarted.synchronize(.confirmBackup(key.suffix(4).lowercased()), for: account)
    }
    // The command settles Keychain reads first, then queues on the gate.
    await DeviceKeychain.Items.settle()
    await Task.yield()
    #expect(try adapter.firstRecoveryKey(account: account) == key)
    adapter.endCommand()
    _ = try await waiting.value
    #expect(try adapter.firstRecoveryKey(account: account) == nil)
    let (_, reopened, _) = fixture.device(reopening: store)
    #expect(try reopened.firstRecoveryKey(account: account) == nil)
  }

  @Test(arguments: [false, true]) @MainActor
  func firstRecoveryKeyEndsOnceAnotherDeviceReplacesIt(byRemoval: Bool) async throws {
    let fixture = SyncFixture()
    let keychain = RecordingKeychain()
    fixture.items = .init(keychain)
    let (creator, created, first) = fixture.device()
    guard case .account(let active) = try await first.signIn(.google) else {
      Issue.record("Missing account")
      return
    }
    let account = active.account
    let old = try #require(try created.firstRecoveryKey(account: account))
    let (_, recovered, second) = fixture.device()
    _ = try await second.signIn(.google)
    _ = try await second.synchronize(.recover(old), for: account)
    // Another device's admission alone replaces nothing.
    _ = try await first.synchronize(for: account)
    #expect(try created.firstRecoveryKey(account: account) == old)

    let current: String
    if byRemoval {
      let target = "lost-device"
      fixture.backend.devices[account.id, default: []].append(target)
      _ = try await second.synchronize(.revoke(device: target), for: account)
      let removal = try #require(try recovered.preparedRemoval(account: account))
      current = try #require(recovered.backupPrompt(account: account).recovery)
      let command = SessionCoordinator.SyncCommand.confirmRevocation(
        String(current.suffix(4)), proposal: removal.proposal)
      await #expect(throws: SessionFailure.offline) {
        try await second.synchronize(command, for: account)
      }
      _ = try await second.synchronize(for: account)
    } else {
      let shown = try await prepare(second, account)
      _ = try await second.synchronize(confirm(shown.key, at: shown.revision), for: account)
      current = shown.key
    }
    let published = try #require(fixture.backend.recovery[account.id])
    #expect(throws: (any Error).self) {
      try KeyRingEnvelope.openRecovery(
        published, key: RecoveryKey(parsing: old), account: account.id)
    }

    // Adopting the removal's ring already ends the key. Otherwise only the published material can tell.
    fixture.recoveryUnavailable = true
    if !byRemoval {
      _ = try await first.synchronize(for: account)
      #expect(try created.firstRecoveryKey(account: account) == old)
      fixture.recoveryUnavailable = false
    }
    // The replacement is known although the Keychain refuses the deletion, so the key ends now.
    let proof =
      byRemoval
      ? "productAccount:getProductSyncKeyRotation"
      : "productSync:isRecoveryKeyReplaced"
    fixture.onRequest = { if $0 == proof { keychain.failNextUpdate() } }
    await #expect(throws: (any Error).self) { try await first.synchronize(for: account) }
    fixture.onRequest = nil
    #expect(try created.firstRecoveryKey(account: account) == nil)
    #expect(throws: RegistrationError.recoveryKeyMismatch) {
      try creator.confirmRecoveryKey(String(old.suffix(4)))
    }
    _ = try await first.synchronize(for: account)
    fixture.recoveryUnavailable = false
    // A confirmation that waited for that sync must not vouch for the dropped key.
    await #expect(throws: SyncFailure.rejected) {
      try await first.synchronize(.confirmBackup(String(old.suffix(4))), for: account)
    }
    #expect(try created.firstRecoveryKey(account: account) == nil)
    let settled = try creator.publishedVault()
    #expect(settled.recoveryKey == nil && !settled.holdsUnsettledKeys)
    #expect(
      try KeyRingEnvelope.openRecovery(
        published, key: RecoveryKey(parsing: current), account: account.id) == settled.ring)

    let (store, reopened, restarted) = fixture.device(reopening: creator)
    _ = try await restarted.restore()
    #expect(try reopened.firstRecoveryKey(account: account) == nil)
    let next = try await prepare(restarted, account)
    _ = try await restarted.synchronize(confirm(next.key, at: next.revision), for: account)
    // A confirmed key still refuses another key's ending.
    await #expect(throws: SyncFailure.rejected) {
      try await restarted.synchronize(
        .confirmBackup(next.key.hasSuffix("0000") ? "1111" : "0000"), for: account)
    }
    #expect(
      try KeyRingEnvelope.openRecovery(
        #require(fixture.backend.recovery[account.id]), key: RecoveryKey(parsing: next.key),
        account: account.id) == store.publishedVault().ring)
  }

  // Earlier versions saved a removal's key as unconfirmed beside the account's first wrapper.
  @Test @MainActor func anUnconfirmedKeyStaysWhileTheAccountAcceptsIt() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    guard case .account(let active) = try await session.signIn(.google) else {
      Issue.record("Missing account")
      return
    }
    let account = active.account
    var vault = try store.publishedVault()
    let key = RecoveryKey.generate()
    vault.ring = ProductSyncKeyRing(
      current: 2, keys: vault.ring.keys + [.init(version: 2, key: ProductSyncSeal.randomKey())])
    vault.recoveryKey = key.bytes
    try store.saveVault(vault)
    fixture.backend.committed[account.id] = 2
    fixture.backend.recovery[account.id] = try KeyRingEnvelope.recovery(
      vault.ring, key: key, account: account.id)
    fixture.backend.verifiers[account.id] = KeyRingEnvelope.recoveryVerifier(
      key, account: account.id)
    _ = try await session.synchronize(for: account)
    #expect(try adapter.firstRecoveryKey(account: account) == key.display)
    _ = try await session.synchronize(.confirmBackup(String(key.display.suffix(4))), for: account)
    #expect(try store.publishedVault().recoveryKey == key.bytes)
  }

  // The first key guards re-enrollment only while it can still recover the account.
  @Test @MainActor func aReplacedFirstRecoveryKeyDoesNotBlockEnrollingAgain() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    guard case .account(let active) = try await session.signIn(.google) else {
      Issue.record("Missing account")
      return
    }
    let account = active.account
    let old = try #require(try adapter.firstRecoveryKey(account: account))
    try store.keys.remove(store.deviceKeyAccount(account.id))
    await #expect(throws: SessionFailure.backupRequired) {
      try await session.synchronize(for: account)
    }
    #expect(try adapter.firstRecoveryKey(account: account) == old)
    try fixture.replaceRecoveryKey(account.id, ring: store.publishedVault().ring)
    _ = try await session.synchronize(for: account)
    #expect(try store.saved().product?.pending == true)
    #expect(try adapter.backupPrompt(account: account).recovery == nil)
  }

  @Test @MainActor func aPurgeForgetsAReplacedKeyWhoseDeletionFailed() async throws {
    let fixture = SyncFixture()
    let keychain = RecordingKeychain()
    fixture.items = .init(keychain)
    let (store, _, session) = fixture.device()
    guard case .account(let active) = try await session.signIn(.google) else {
      Issue.record("Missing account")
      return
    }
    let account = active.account
    try fixture.replaceRecoveryKey(account.id, ring: store.publishedVault().ring)
    fixture.onRequest = {
      if $0 == "productSync:isRecoveryKeyReplaced" { keychain.failNextUpdate() }
    }
    await #expect(throws: (any Error).self) { try await session.synchronize(for: account) }
    #expect(store.replacedRecoveryKey != nil)
    try await store.purge()
    #expect(store.replacedRecoveryKey == nil)
  }

  // A replacement changes the envelope and its verifier together, so damage to one proves nothing.
  @Test(arguments: ["ciphertext", "nonce", "tag", "verifier", "tag without a verifier"]) @MainActor
  func damagedRecoveryMaterialKeepsTheFirstKey(_ damage: String) async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    guard case .account(let active) = try await session.signIn(.google) else {
      Issue.record("Missing account")
      return
    }
    let account = active.account
    let old = try #require(try adapter.firstRecoveryKey(account: account))
    let sealed = try #require(fixture.backend.recovery[account.id])
    func bytes(_ field: String, _ base64: String) throws -> String {
      var data = try #require(Data(base64Encoded: base64))
      if damage.hasPrefix(field) { data[0] ^= 1 }
      return data.base64EncodedString()
    }
    fixture.backend.recovery[account.id] = EncryptedPayload(
      ciphertextBase64: try bytes("ciphertext", sealed.ciphertextBase64),
      keyVersion: sealed.keyVersion, nonceBase64: try bytes("nonce", sealed.nonceBase64),
      schemaVersion: sealed.schemaVersion, tagBase64: try bytes("tag", sealed.tagBase64))
    if damage == "verifier" {
      fixture.backend.verifiers[account.id] = String(repeating: "0", count: 64)
    } else if damage == "tag without a verifier" {
      fixture.backend.verifiers[account.id] = nil
    }
    _ = try await session.synchronize(for: account)
    #expect(try adapter.firstRecoveryKey(account: account) == old)

    try store.keys.remove(store.deviceKeyAccount(account.id))
    await #expect(throws: SessionFailure.backupRequired) {
      try await session.synchronize(for: account)
    }
    #expect(try adapter.firstRecoveryKey(account: account) == old)
  }

  @Test @MainActor func replacementChangesNothingUntilItsLastFourCharactersMatch() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    let (account, old) = try await backedUp(adapter, session)
    let wrapper = fixture.backend.recovery[account.id]
    let abandoned = try await prepare(session, account)
    let shown = try await prepare(session, account)
    #expect(abandoned.revision != nil && shown.revision != nil && shown.key != abandoned.key)
    // Offline, so an entry that reached the network would fail differently.
    fixture.recoveryUnavailable = true
    for entry in ["", String(old.suffix(4)), String(shown.key.prefix(4))] {
      await #expect(throws: SyncFailure.rejected) {
        try await session.synchronize(
          .replaceRecoveryKey(shown.key, confirmedBy: entry, preparedAt: shown.revision),
          for: account)
      }
    }
    #expect(fixture.replacements == 0 && fixture.backend.recovery[account.id] == wrapper)
    let vault = try store.publishedVault()
    #expect(vault.replacement == nil && !vault.holdsUnsettledKeys)
    #expect(try vault.recoveryKey == RecoveryKey(parsing: old).bytes)
  }

  @Test(arguments: [true, false]) @MainActor
  func replacementKeepsTheRingAndSurvivesALostReply(loseDeviceKey: Bool) async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (creator, adapter, session) = fixture.device()
    guard case .account(let active) = try await session.signIn(.google) else {
      Issue.record("Missing account")
      return
    }
    let account = active.account
    let old = try #require(adapter.backupPrompt(account: account).recovery)
    let ring = try creator.publishedVault().ring
    await #expect(throws: SessionFailure.backupRequired) {
      try await prepare(session, account)
    }
    _ = try await session.synchronize(.confirmBackup(String(old.suffix(4))), for: account)
    let (shown, revision) = try await prepare(session, account)
    fixture.rejectReplacement = true
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(confirm(shown, at: revision), for: account)
    }
    #expect(try creator.publishedVault().replacement == nil)
    #expect(try creator.publishedVault().recoveryKey == RecoveryKey(parsing: old).bytes)
    fixture.rejectReplacement = false
    fixture.loseReplacementReply = true
    await #expect(throws: SessionFailure.offline) {
      try await session.synchronize(confirm(shown, at: revision), for: account)
    }
    #expect(try adapter.backupPrompt(account: account).recovery == nil)
    let key = try RecoveryKey(parsing: shown)
    guard case .proposed(let bytes, let envelope, _) = try creator.publishedVault().replacement
    else {
      Issue.record("Lost proposal")
      return
    }
    #expect(bytes == key.bytes)
    if loseDeviceKey { try creator.keys.remove(creator.deviceKeyAccount(account.id)) }
    let (store, resumed, restarted) = fixture.device(reopening: creator)
    _ = try await restarted.restore()
    await #expect(throws: SessionFailure.backupRequired) { try await restarted.signOut() }
    #expect(try resumed.backupPrompt(account: account).recovery == nil)
    fixture.recoveryUnavailable = false
    #expect(try await prepare(restarted, account) == (shown, nil))
    _ = try await restarted.synchronize(confirm(shown), for: account)
    #expect(fixture.replacements == 2)
    let published = try #require(fixture.backend.recovery[account.id])
    #expect(published == envelope)
    #expect(try KeyRingEnvelope.openRecovery(published, key: key, account: account.id) == ring)
    #expect(throws: (any Error).self) {
      try KeyRingEnvelope.openRecovery(
        published, key: RecoveryKey(parsing: old), account: account.id)
    }
    #expect(
      fixture.backend.verifiers[account.id]
        == KeyRingEnvelope.recoveryVerifier(key, account: account.id))
    let confirmed = try store.publishedVault()
    #expect(confirmed.replacement == nil && !confirmed.holdsUnsettledKeys)
    #expect(confirmed.ring == ring && confirmed.recoveryKey == key.bytes)
    #expect(try resumed.backupPrompt(account: account).recovery == nil)
  }

  @Test @MainActor func onlySealedReportsSupplyTrustedDeviceActivity() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, _, engine) = fixture.device()
    guard case .account(let active) = try await engine.signIn(.google) else {
      Issue.record("Missing first account")
      return
    }
    let account = active.account
    let backend = fixture.backend
    let id = try #require(store.saved().product?.trustedDeviceId)
    let ring = try store.publishedVault().ring
    let own = try ring.identifier("device", id)
    let peer = "other-device"
    let other = try ring.identifier("device", peer)
    backend.devices[account.id, default: []].append(peer)
    func report(_ device: String, kind: String = "mac", at: Double = 1000) throws -> StoredPayload {
      try fixture.row(
        store.sealProfileRecord([
          "kind": "device", "device": device, "version": 1, "deviceKind": kind, "activeAt": at,
        ]))
    }
    func otherDevice() async throws -> TrustedDeviceSummary? {
      try await engine.devices(for: account).trusted.first { $0.id == peer }
    }
    let missing = try #require(try await otherDevice())
    #expect(missing.kind == nil && missing.activeAt == nil)
    let prior = try report(id)
    backend.records[account.id, default: [:]][own] = prior
    backend.records[account.id]?[other] = StoredPayload(
      payloadIdentifier: other, encryptedPayload: prior.encryptedPayload, updatedAt: prior.updatedAt
    )
    let unreadable = try #require(try await otherDevice())
    #expect(unreadable.kind == nil && unreadable.activeAt == nil)
    backend.records[account.id]?[other] = try report(peer)
    _ = try await engine.synchronize(for: account)
    let refreshed = try #require(backend.records[account.id]?[own])
    #expect(refreshed != prior)
    let remote = try #require(try await otherDevice())
    #expect(remote.kind == "mac" && remote.activeAt == 1000)
    _ = try await engine.synchronize(for: account)
    #expect(backend.records[account.id]?[own] == refreshed)
    for malformed in [false, true] {
      let broken = try report(id, kind: RegistrationStore.deviceKind, at: 9e15)
      backend.records[account.id]?[own] = broken
      backend.records[account.id]?[other] = try report(peer, at: 9e15)
      if malformed { fixture.fractionalSchemas = [own, other] }
      let unknown = try #require(try await otherDevice())
      #expect(unknown.kind == nil && unknown.activeAt == nil)
      _ = try await engine.synchronize(for: account)
      #expect(backend.records[account.id]?[own] != broken)
      fixture.fractionalSchemas = []
    }
    backend.devices[account.id]?.removeAll { $0 == peer }
    #expect(try await otherDevice() == nil)
  }

  @Test(arguments: [true, false], [true, false]) @MainActor
  func authorizedDevicesRecoverAndRotateAcrossRestart(retryBeforeRestart: Bool, loseDeviceKey: Bool)
    async throws
  {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (creator, adapter, engine) = fixture.device()
    guard case .account(let session) = try await engine.signIn(.google) else {
      Issue.record("Missing first account")
      return
    }
    let account = session.account
    let key = try #require(adapter.backupPrompt(account: account).recovery)
    _ = try await engine.synchronize(.confirmBackup(String(key.suffix(4))), for: account)
    _ = try await engine.authorize(.gmail)
    let record = try #require(adapter.localMailboxes().connections.first)
    let original = try #require(fixture.backend.records[account.id]?[record.record])
    let (second, enrolled, approval) = fixture.device()
    _ = try await approval.signIn(.google)
    #expect(try second.loadVault(account.id) == nil)
    await #expect(throws: SessionFailure.unavailable) { try await approval.authorize(.gmail) }
    let expired = try #require(second.saved().product?.trustedDeviceId)
    let provider = try #require(second.provider as? SyntheticGoogleRegistrationProvider)
    provider.refreshFailure = RegistrationError.invalidIdentity
    _ = try await approval.restore()
    guard case .setup(.account(let stalled)) = MacRegistration(read: { try enrolled.state() })
    else {
      Issue.record("Missing pending enrollment")
      return
    }
    #expect(stalled.pendingDevice && stalled.setupReason == "unavailable")
    provider.refreshFailure = nil
    _ = try await approval.signIn(stalled.provider)
    #expect(try second.saved().product?.trustedDeviceId == expired)
    fixture.backend.clock += 900_001
    _ = try await approval.synchronize(for: account)
    #expect(try second.saved().product?.trustedDeviceId != expired)
    let code = try #require(enrolled.backupPrompt(account: account).enrollment)
    let roster = try await engine.devices(for: account)
    let id = try #require(roster.pending.first)
    let current = try #require(roster.trusted.first(where: { $0.current }))
    #expect(current.registeredAt == fixture.backend.clock - 60000 && current.activeAt == nil)
    #expect(current.id == (try creator.saved().product?.trustedDeviceId))
    #expect(current.name == "Test iPhone" && current.kind == RegistrationStore.deviceKind)
    fixture.backend.beforeList = { _, _ in throw RegistrationError.unavailable }
    _ = try await engine.synchronize(.approve(request: id, code: code), for: account)
    fixture.backend.beforeList = nil
    _ = try await approval.synchronize(for: account)
    let initial = try creator.loadVault(account.id)?.ring
    #expect(try second.loadVault(account.id)?.ring == initial)
    _ = try await approval.authorize(.gmail)

    let (third, recovered, recovery) = fixture.device()
    _ = try await recovery.signIn(.google)
    let google = try #require(third.provider as? SyntheticGoogleRegistrationProvider)
    let renewals = google.refreshes
    await #expect(throws: SyncFailure.rejected) {
      try await recovery.synchronize(.recover("malformed"), for: account)
    }
    #expect(google.refreshes == renewals)
    await #expect(throws: SessionFailure.unavailable) {
      try await recovery.synchronize(.recover(RecoveryKey.generate().display), for: account)
    }
    #expect(try third.loadVault(account.id) == nil)
    // Interrupted admission left a ring but lost the device key bound to it.
    try third.saveVault(#require(try second.loadVault(account.id)))
    try third.keys.remove(third.deviceKeyAccount(account.id))
    _ = try await recovery.synchronize(.recover(key), for: account)
    let admitted = try #require(third.saved().product?.trustedDeviceId)
    let afterRecovery = try await engine.devices(for: account)
    let reported = try #require(afterRecovery.trusted.first(where: { $0.id == admitted }))
    #expect(reported.kind == RegistrationStore.deviceKind && reported.activeAt != nil)
    _ = try await recovery.authorize(.gmail)
    let target = try #require(third.saved().product?.trustedDeviceId)
    let mailbox = try recovered.mailbox(account: account, connection: record.id, profile: "default")
    let savedDevices = fixture.backend.devices[account.id]
    fixture.backend.devices[account.id]?.removeAll { $0 == target }
    await #expect(throws: SyncFailure.changed) {
      try await engine.synchronize(.revoke(device: target), for: account)
    }
    #expect(try adapter.preparedRemoval(account: account) == nil)
    fixture.backend.devices[account.id] = savedDevices
    _ = try await engine.synchronize(.revoke(device: target), for: account)
    let cancelled = try #require(try adapter.preparedRemoval(account: account))
    _ = try await engine.synchronize(.cancelRevocation(proposal: cancelled.proposal), for: account)
    _ = try await engine.synchronize(.cancelRevocation(proposal: cancelled.proposal), for: account)
    #expect(try adapter.preparedRemoval(account: account) == nil)
    _ = try await engine.synchronize(.revoke(device: target), for: account)
    let first = try #require(try adapter.preparedRemoval(account: account))
    _ = try await engine.synchronize(.cancelRevocation(proposal: cancelled.proposal), for: account)
    #expect(try adapter.preparedRemoval(account: account)?.proposal == first.proposal)
    let firstKey = try #require(adapter.backupPrompt(account: account).recovery)
    #expect(try adapter.firstRecoveryKey(account: account) == nil)
    fixture.targetLeavesDuringRemoval = true
    await #expect(throws: SyncFailure.changed) {
      try await engine.synchronize(
        .confirmRevocation(String(firstKey.suffix(4)), proposal: first.proposal), for: account)
    }
    #expect(try adapter.preparedRemoval(account: account) == nil)
    fixture.targetLeavesDuringRemoval = false
    fixture.backend.devices[account.id] = savedDevices
    _ = try await engine.synchronize(.revoke(device: target), for: account)
    let replacement = try #require(adapter.backupPrompt(account: account).recovery)
    let prepared = try #require(try adapter.preparedRemoval(account: account))
    #expect(prepared.device == target && !prepared.submitted)
    let entry = String(replacement.suffix(4))
    await #expect(throws: SyncFailure.changed) {
      try await engine.synchronize(
        .confirmRevocation(entry, proposal: cancelled.proposal), for: account)
    }
    await #expect(throws: SyncFailure.rejected) {
      try await engine.synchronize(
        .confirmRevocation("", proposal: prepared.proposal), for: account)
    }
    #expect(fixture.proposal == nil)
    fixture.delayRemoval = loseDeviceKey
    await #expect(throws: SessionFailure.offline) {
      try await engine.synchronize(
        .confirmRevocation(entry, proposal: prepared.proposal), for: account)
    }
    if loseDeviceKey {
      // Another admission changes the roster temporarily. Its sign-out can
      // make the first request valid again, even after the retry conflicts.
      fixture.backend.devices[account.id]?.append("temporary")
      fixture.recoveryUnavailable = true
      await #expect(throws: SessionFailure.offline) {
        try await engine.synchronize(
          .confirmRevocation(entry, proposal: prepared.proposal), for: account)
      }
      fixture.recoveryUnavailable = false
      // The service retains the signed-out target. Only surviving devices
      // count toward the envelope set of the outstanding removal.
      if retryBeforeRestart { fixture.backend.devices[account.id]?.removeAll { $0 == target } }
      await #expect(throws: SessionFailure.unavailable) {
        try await engine.synchronize(
          .confirmRevocation(entry, proposal: prepared.proposal), for: account)
      }
      #expect(try adapter.preparedRemoval(account: account)?.proposal == prepared.proposal)
      fixture.backend.devices[account.id]?.removeAll { $0 == "temporary" }
      fixture.delayRemoval = false
      let delayed = try #require(fixture.delayedRemoval)
      await #expect(throws: URLError.self) {
        try await fixture.send(delayed, keys: creator.keychain)
      }
    }
    #expect(try creator.loadVault(account.id)?.revocation?.submitted == true)
    #expect(fixture.rotations[target] == nil)
    if retryBeforeRestart {
      var current: Bool?
      _ = try await engine.synchronize(
        .confirmRevocation(entry, proposal: prepared.proposal) {
          current = $0
        }, for: account)
      #expect(current == true)
      #expect(try adapter.preparedRemoval(account: account) == nil)
    }
    fixture.removalKeyCurrent = retryBeforeRestart
    if loseDeviceKey { try creator.keys.remove(creator.deviceKeyAccount(account.id)) }
    let (reopened, restored, restarted) = fixture.device(reopening: creator)
    _ = try await restarted.restore()
    #expect(try reopened.loadVault(account.id)?.revocation == nil)
    // A removal can overtake a descriptor edit between the rotation query and the CAS.
    let survivor = try #require(second.provider as? SyntheticGoogleRegistrationProvider)
    survivor.address = "changed@example.invalid"
    fixture.hideRotationOnce = true
    _ = try await approval.authorize(.gmail, connection: record.id)
    #expect(fixture.staleWrites == 1)
    #expect(fixture.backend.records[account.id]?[record.record]?.encryptedPayload.keyVersion == 2)
    #expect(fixture.acknowledgements.count == (loseDeviceKey && !retryBeforeRestart ? 1 : 2))
    if loseDeviceKey {
      #expect(try reopened.saved().product?.pending == true)
      let pending = try #require(reopened.saved().product?.trustedDeviceId)
      let enrollment = try #require(restored.backupPrompt(account: account).enrollment)
      _ = try await approval.synchronize(.approve(request: pending, code: enrollment), for: account)
      if retryBeforeRestart {
        _ = try await restarted.synchronize(for: account)
      } else {
        fixture.loseAdmissionReply = true
        await #expect(throws: SessionFailure.offline) {
          try await restarted.synchronize(for: account)
        }
        fixture.loseAdmissionReply = false
        let (_, _, reconnected) = fixture.device(reopening: reopened)
        _ = try await reconnected.restore()
      }
      #expect(try reopened.saved().product?.pending != true)
    }
    let notice = try restored.supersededRemoval(account: account)
    #expect(notice == (retryBeforeRestart ? nil : prepared.proposal))
    #expect(
      try restored.supersededRemoval(account: account, acknowledging: cancelled.proposal) == notice)
    _ = try restored.supersededRemoval(account: account, acknowledging: prepared.proposal)
    #expect(try restored.supersededRemoval(account: account) == nil)
    let ring = try #require(second.loadVault(account.id)?.ring)
    #expect(ring.current == 2)
    #expect(try ring.identifier("mailbox", "gmail:synthetic-product-subject") == record.record)
    let bytes = try ring.open(
      record: original.encryptedPayload, account: account.id, identifier: record.record,
      schemaVersion: 1)
    #expect(try JSONDecoder().decode(MailboxDescriptor.self, from: bytes).epoch == record.epoch)
    google.beforeGmail = { _ = try? await recovery.restore() }
    await #expect(throws: MailboxFailure.deviceRevoked) {
      try await mailbox.request(.list(label: "INBOX", pageToken: nil))
    }
    #expect(try third.load() == nil)
    #expect(try third.loadVault(account.id) == nil)
    try second.keys.remove(second.vaultAccount(account.id))
    await #expect(throws: SyncFailure.recoveryRequired) {
      try await approval.synchronize(for: account)
    }
    #expect(try second.loadVault(account.id) == nil)
    #expect(fixture.backend.initializations == 1)
  }

  @Test @MainActor func pendingAppleRefreshRenewsExpiredSignInAndCode() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (trusted, _, creator) = fixture.device()
    _ = try await creator.signIn(.apple)
    let (store, adapter, pending) = fixture.device()
    guard case .account(let session) = try await pending.signIn(.apple) else {
      Issue.record("Missing pending account")
      return
    }
    let (_, reopened, _) = fixture.device(reopening: store)
    #expect(session.pendingDevice)
    #expect(MacRegistration { try reopened.state() } == .setup(.account(session)))
    trusted.session?.tokenExpiresAt = 0
    await #expect(throws: SessionFailure.staleAuthentication) {
      try await creator.devices(for: session.account)
    }
    let beforeRenewal = fixture.apple.signIns
    let trustedID = try #require(trusted.saved().product?.trustedDeviceId)
    let renewed = try await creator.devices(for: session.account, renew: true)
    #expect(fixture.apple.signIns == beforeRenewal + 1)
    let current = try #require(renewed.trusted.first(where: { $0.current }))
    #expect(current.id == trustedID)
    let old = try #require(store.saved().product?.trustedDeviceId)
    let signIns = fixture.apple.signIns
    store.session?.tokenExpiresAt = 0
    fixture.backend.clock += 900_001
    _ = try await pending.synchronize(for: session.account)
    #expect(fixture.apple.signIns == signIns + 1)
    #expect(try store.saved().product?.trustedDeviceId != old)
    #expect(try adapter.backupPrompt(account: session.account).enrollment != nil)
    #expect(try store.loadVault(fixture.account) == nil)
  }

  @Test @MainActor func readbackOfReplacementPurgesJustPublishedGrant() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, _, engine) = fixture.device()
    _ = try await engine.signIn(.google)
    let backend = fixture.backend
    backend.beforeList = { account, prefix in
      guard prefix == "mailbox.",
        let id = backend.records[account]?.keys.first(where: { $0.hasPrefix("mailbox.") })
      else { return }
      backend.beforeList = nil
      let payload = try store.sealMailboxDescriptor(
        id, ["address": "same@example.invalid", "provider": "gmail", "epoch": "replacement"])
      backend.records[account]?[id] = try fixture.row([
        "payloadIdentifier": id, "encryptedPayload": payload,
      ])
    }
    _ = try await engine.authorize(.gmail)
    #expect(backend.beforeList == nil)
    #expect(try store.saved().connections.isEmpty)
    let (reopened, _, restarted) = fixture.device(reopening: store)
    _ = try await restarted.restore()
    #expect(try reopened.saved().connections.isEmpty)
  }

  @Test @MainActor func queuedArchiveBlocksLocalMoveAndStaysPrivateAfterRemoteMove() async throws {
    let fixture = SyncFixture()
    let service = "dev.unwired.sync.tests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      fixture.cleanup()
      try? DeviceKeychain(service: service + ".database").remove("encryption-key")
      try? FileManager.default.removeItem(at: directory)
    }
    let (store, adapter, engine) = fixture.device(
      cache: PrivateInboxStore(directory: directory, service: service))
    _ = try await engine.signIn(.google)
    _ = try await engine.authorize(.gmail)
    let local = try #require(adapter.localMailboxes().connections.first)
    let first = try AppleMailbox(
      try GmailMailboxAccess(
        store: store, gate: RegistrationOperationGate(), account: fixture.account,
        connection: local.id.rawValue))
    let account = first.scope.account
    let document = """
      {"version":1,"checkpoint":{"kind":"current","historyId":"1"},"messages":[
        {"id":"101","threadId":"2","sender":"","address":"","subject":"Test","preview":"",
        "receivedAt":"2026-12-14T10:00:00.000Z","unread":false,"labels":["INBOX"]}]}
      """
    _ = try await first.commit(document: document, expectedRevision: first.read().revision)
    let worker = MailboxWorker(mailbox: first, profile: "default")
    let window = try await worker.open(profile: "default")
    var snapshots = window.snapshots.makeAsyncIterator()
    let row = try #require(await snapshots.next()?.rows.first)
    _ = try await worker.archive(row, in: window)
    let queued = try await first.read()
    let profile = try fixture.row(
      store.sealProfileRecord(["kind": "profile", "id": "work", "name": "Work", "version": 1]))
    fixture.backend.records[account.id]?[profile.payloadIdentifier] = profile
    await #expect(throws: SyncFailure.changed) {
      try await engine.synchronize(
        .move(first.scope.connection, from: "default", to: "work"), for: account)
    }
    #expect(try adapter.assignedProfile(local.id) == "default")
    let owner = try fixture.row(
      store.sealProfileRecord([
        "kind": "mailbox", "record": local.record, "epoch": #require(local.epoch),
        "profile": "work", "version": 1,
      ]))
    fixture.backend.records[account.id]?[owner.payloadIdentifier] = owner
    _ = try await engine.synchronize(for: account)
    let moved = try adapter.mailbox(account: account, connection: local.id, profile: "work")
    let destination = MailboxWorker(mailbox: moved, profile: "work")
    let inbox = try await destination.open(profile: "work")
    var results = inbox.snapshots.makeAsyncIterator()
    let shown = try #require(await results.next())
    #expect(shown.cacheOnly && shown.rows.count == 1 && shown.pending == 0)
    await #expect(throws: MailboxFailure.invalidated) { try await destination.reconnect() }
    await #expect(throws: MailboxFailure.invalidated) { try await worker.reconnect() }
    #expect(try await moved.read().document == queued.document)
  }

  @Test(arguments: ["unresolved", "assignment", "descriptor", "renamed"]) @MainActor
  func defaultSenderRejectsConcurrentChanges(change: String) async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    guard case .account(let active) = try await session.signIn(.google) else {
      Issue.record("Missing first account")
      return
    }
    _ = try await session.authorize(.gmail)
    let account = active.account
    let local = try #require(adapter.localMailboxes().connections.first)
    let epoch = try #require(local.epoch)
    let scope = try adapter.mailbox(account: account, connection: local.id, profile: "default")
      .scope
    let address = try adapter.identity(in: scope).address
    let choose = SessionCoordinator.SyncCommand.chooseSender(
      scope, address: address, replacing: nil)
    let competing = try fixture.row(
      store.sealProfileRecord([
        "kind": "sending", "profile": "default", "version": 1,
        "identity": [
          "record": "mailbox.elsewhere", "epoch": "another", "address": "other@example.test",
        ],
      ]))
    switch change {
    case "unresolved":
      fixture.backend.records[account.id]?[competing.payloadIdentifier] = competing
    case "renamed":
      let payload = try store.sealMailboxDescriptor(
        local.record,
        [
          "provider": "gmail", "address": "renamed@example.test", "epoch": epoch,
        ])
      fixture.backend.records[account.id]?[local.record] = try fixture.row([
        "payloadIdentifier": local.record, "encryptedPayload": payload,
      ])
    case "assignment":
      fixture.interveningRecord = try fixture.row(
        store.sealProfileRecord([
          "kind": "mailbox", "record": local.record, "profile": "work", "version": 1,
          "epoch": epoch,
        ]))
    default:
      let previous = try #require(fixture.backend.records[account.id]?[local.record])
      fixture.interveningRecord = StoredPayload(
        payloadIdentifier: local.record,
        encryptedPayload: previous.encryptedPayload, updatedAt: previous.updatedAt + 1)
    }
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(choose, for: account)
    }
    let result = fixture.backend.records[account.id]?[competing.payloadIdentifier]
    #expect(result?.encryptedPayload == (change == "unresolved" ? competing.encryptedPayload : nil))
  }

  @Test @MainActor func defaultSenderRequiresTheDisplayedMailboxAndCurrentProfileChoice()
    async throws
  {
    let fixture = SyncFixture()
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let service = "dev.unwired.sender." + directory.lastPathComponent
    defer {
      fixture.cleanup()
      try? DeviceKeychain(service: service + ".database").remove("encryption-key")
      try? FileManager.default.removeItem(at: directory)
    }
    let (store, adapter, session) = fixture.device(
      cache: PrivateInboxStore(directory: directory, service: service))
    guard case .account(let active) = try await session.signIn(.google) else {
      Issue.record("Missing first account")
      return
    }
    let account = active.account
    _ = try await session.authorize(.gmail)
    let local = try #require(adapter.localMailboxes().connections.first)
    let mailbox = try adapter.mailbox(account: account, connection: local.id, profile: "default")
    let scope = mailbox.scope
    let address = try adapter.identity(in: scope).address
    let choose = SessionCoordinator.SyncCommand.chooseSender(
      scope, address: address, replacing: nil)
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(
        .chooseSender(scope, address: "alias@example.test", replacing: nil), for: account)
    }
    let moved = MailboxScope(
      account: account.id, connection: local.id, epoch: local.epoch,
      generation: scope.generation, profile: "work")
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(
        .chooseSender(moved, address: address, replacing: nil), for: account)
    }
    #expect(try adapter.defaultSenders(account: account).isEmpty)
    let editing = try SessionVault(store).drafts(account: account.id)
    _ = try await session.synchronize(choose, for: account)
    #expect(try editing.profile(local.id.rawValue) == "default")
    #expect(try editing.defaultSenders()["default"]?.address == address)
    _ = try await mailbox.read()
    // A signature, like the default, must not invalidate an open Draft's access.
    let signature = Draft.paragraphs("Thanks,\nMara")
    let add = SessionCoordinator.SyncCommand.signature(
      scope, address: address, body: signature, replacing: nil)
    _ = try await session.synchronize(add, for: account)
    let stored = try adapter.signature(scope, address: address)
    #expect(try Draft.signature(from: #require(stored.text)) == signature)
    #expect(try editing.profile(local.id.rawValue) == "default")
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(add, for: account)
    }
    _ = try await session.synchronize(
      .signature(scope, address: address, body: nil, replacing: stored.revision), for: account)
    #expect(try adapter.signature(scope, address: address).text == nil)
    let current = try #require(
      fixture.backend.records[account.id]?.values.first {
        $0.payloadIdentifier.hasPrefix("mailbox-signature.")
      })
    let key = current.payloadIdentifier
    let stale = try fixture.row(
      store.sealProfileRecord([
        "kind": "signature", "record": local.record, "epoch": #require(local.epoch),
        "address": address, "version": 1, "signature": #require(stored.text),
      ]))
    // The next revision is unreadable. Neither an older revision nor a lower
    // version with a recent timestamp can make the cached signature usable.
    let revision = stale.updatedAt + 1
    let vault = SessionVault(store)
    func refresh(_ payload: EncryptedPayload, at time: Double) async throws {
      fixture.backend.records[account.id]?[key] = StoredPayload(
        payloadIdentifier: key, encryptedPayload: payload, updatedAt: time)
      try await vault.refreshProfiles()
    }
    try await refresh(stale.encryptedPayload, at: revision)
    #expect(try adapter.signature(scope, address: address).text == nil)
    let otherPayload = try #require(
      fixture.backend.records[account.id]?.values.first {
        $0.payloadIdentifier.hasPrefix("profile-sending.")
      })
    try await refresh(otherPayload.encryptedPayload, at: revision)
    #expect(throws: SessionFailure.unavailable) { try adapter.signature(scope, address: address) }
    try await refresh(current.encryptedPayload, at: current.updatedAt)
    #expect(throws: SessionFailure.unavailable) { try adapter.signature(scope, address: address) }
    try await refresh(stale.encryptedPayload, at: revision + 1)
    #expect(throws: SessionFailure.unavailable) { try adapter.signature(scope, address: address) }
    try await refresh(current.encryptedPayload, at: revision)
    #expect(try adapter.signature(scope, address: address).text == nil)
    let saved = try #require(adapter.defaultSenders(account: account)["default"])
    #expect(saved.connection == local.id && saved.address == address)
    // Another device changed the default after Settings opened. Don't overwrite its choice.
    let other = "earlier@example.test"
    let row = try fixture.row(
      store.sealProfileRecord([
        "kind": "sending", "profile": "default", "version": 2,
        "identity": ["record": local.record, "epoch": #require(local.epoch), "address": other],
      ]))
    fixture.backend.records[account.id]?[row.payloadIdentifier] = row
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(choose, for: account)
    }
    #expect(try adapter.defaultSenders(account: account)["default"]?.address == other)
    let previous = try adapter.senderRevisions(account: account)["default"]
    _ = try await session.synchronize(
      .chooseSender(scope, address: address, replacing: previous), for: account)
    #expect(try adapter.defaultSenders(account: account)["default"]?.address == address)
    var changed = try store.saved()
    changed.update(local.id.rawValue) { $0.authorizationNeeded = true }
    try store.save(changed)
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(choose, for: account)
    }
  }

  @Test(arguments: [false, true])
  @MainActor func profileDefaultSurvivesReauthorizationButNotMailboxReplacement(alias: Bool)
    async throws
  {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    guard case .account(let active) = try await session.signIn(.google) else {
      Issue.record("Missing first account")
      return
    }
    _ = try await session.authorize(.gmail)
    let local = try #require(adapter.localMailboxes().connections.first)
    let epoch = try #require(local.epoch)
    let vault = SessionVault(store)
    let primary = try #require(store.saved().connection(local.id.rawValue)?.receipt.address)
    let address = alias ? "different@example.invalid" : primary
    func choice(_ version: Int) throws -> StoredPayload {
      try fixture.row(
        store.sealProfileRecord([
          "kind": "sending", "profile": "default", "version": version,
          "identity": ["record": local.record, "epoch": epoch, "address": address],
        ]))
    }
    let row = try choice(2)
    let key = row.payloadIdentifier
    fixture.backend.records[fixture.account, default: [:]][key] = row
    _ = try await session.synchronize(for: active.account)
    let original = try vault.drafts(account: fixture.account)
    #expect(try original.defaultSenders()["default"]?.connection == local.id.rawValue)
    #if os(macOS)
      let chosen = try original.sendingIdentities().first { $0.chosen != nil }
      #expect(chosen?.id == local.id.rawValue && chosen?.chosen == address)
    #endif

    // Restoration tolerates an unreadable record. It must still withdraw the old sender.
    let other = try #require(fixture.backend.records[fixture.account]?[local.record])
    fixture.backend.records[fixture.account]?[key] = StoredPayload(
      payloadIdentifier: key, encryptedPayload: other.encryptedPayload, updatedAt: row.updatedAt)
    _ = try await session.restore()
    #expect(try original.defaultSenders().isEmpty)
    #expect(try vault.drafts(account: fixture.account).defaultSenders().isEmpty)
    fixture.backend.records[fixture.account]?[key] = try choice(1)
    await #expect(throws: SyncFailure.changed) {
      try await session.synchronize(for: active.account)
    }
    #expect(try vault.drafts(account: fixture.account).defaultSenders().isEmpty)
    fixture.backend.records[fixture.account]?[key] = row
    _ = try await session.synchronize(for: active.account)
    let drafts = try vault.drafts(account: fixture.account)
    var saved = try store.saved()
    saved.update(local.id.rawValue) { $0.authorizationNeeded = true }
    try store.save(saved)
    let sender = try #require(drafts.defaultSenders()["default"])
    #expect(sender.connection == local.id.rawValue && sender.address == address)
    #expect(sender.isAlias == alias)
    #expect(try adapter.defaultSenders(account: active.account)["default"]?.isAlias == alias)
    saved.update(local.id.rawValue) { $0.epoch = "replacement" }
    try store.save(saved)
    #expect(throws: PrivateInboxError.mailboxInvalidated) { try drafts.defaultSenders() }
    #expect(try vault.drafts(account: fixture.account).defaultSenders().isEmpty)
  }

  @Test @MainActor func gmailAliasHistoryRecognizesWithdrawnSendersOnlyForTheOriginalMailbox()
    async throws
  {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    _ = try await session.signIn(.google)
    _ = try await session.authorize(.gmail)
    let local = try #require(adapter.localMailboxes().connections.first)
    let vault = SessionVault(store)
    let access = try vault.drafts(account: fixture.account)
    let generation = store.mailboxGeneration(local.id.rawValue).uuidString
    let address = "past@example.invalid"
    let names = try await access.rememberAliases(
      connection: local.id.rawValue, generation: generation, current: [address])
    #expect(names == [address])
    let rows = fixture.backend.records[fixture.account, default: [:]].filter {
      $0.key.hasPrefix("mailbox-alias.")
    }
    #expect(rows.count == 1)
    let row = try #require(rows.values.first)
    #expect(!row.payloadIdentifier.contains(address))
    let sealed = try JSONEncoder().encode(row.encryptedPayload)
    #expect(sealed.range(of: Data(address.utf8)) == nil)
    var saved = try store.saved()
    saved.update(local.id.rawValue) { $0.aliasHistory = nil }
    try store.save(saved)
    let restored = try await access.rememberAliases(
      connection: local.id.rawValue, generation: generation, current: [])
    #expect(restored == [address])
    #expect(try access.previousAliases(local.id.rawValue) == [address])
    let active = address.uppercased()
    let updated = try await access.rememberAliases(
      connection: local.id.rawValue, generation: generation, current: [active])
    #expect(updated == [active])
    store.session = nil
    let fresh = "local@example.invalid"
    _ = try? await access.rememberAliases(
      connection: local.id.rawValue, generation: generation, current: [fresh])
    let (reopened, _, _) = fixture.device(reopening: store)
    let history = try SessionVault(reopened).drafts(account: fixture.account).previousAliases(
      local.id.rawValue)
    #expect(Set(history) == [active, fresh])
    await #expect(throws: PrivateInboxError.mailboxInvalidated) {
      try await access.manualAliases(connection: local.id.rawValue, generation: generation)
    }
    saved = try store.saved()
    saved.update(local.id.rawValue) { $0.epoch = "replacement" }
    try store.save(saved)
    #expect(try vault.drafts(account: fixture.account).previousAliases(local.id.rawValue).isEmpty)
  }

  @Test @MainActor func encryptedNotificationRuleFollowsTheLiveMailbox() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, session) = fixture.device()
    _ = try await session.signIn(.google)
    _ = try await session.authorize(.gmail)
    let local = try #require(adapter.localMailboxes().connections.first)
    let epoch = try #require(local.epoch)
    let vault = SessionVault(store)
    let access = try vault.drafts(account: fixture.account)
    let generation = try vault.mailbox(
      account: fixture.account, connection: local.id.rawValue, profile: "default"
    ).generation
    func enabled() async throws -> Bool {
      try await access.notificationRules(
        connection: local.id.rawValue, epoch: epoch,
        generation: generation, profile: "default"
      ).enabled
    }
    #expect(try await !enabled())
    func choice(_ change: (enabled: Bool, version: Int)? = nil) async throws -> (
      enabled: Bool, version: Int
    ) {
      try await access.notificationChoice(
        connection: local.id.rawValue, epoch: epoch,
        generation: generation, profile: "default", change: change)
    }
    let initial = try await choice()
    #expect(!initial.enabled && initial.version == 0)
    let on = try await choice((true, initial.version))
    #expect(try await enabled())
    await #expect(throws: PrivateInboxError.conflict) { try await choice((false, initial.version)) }
    let off = try await choice((false, on.version))
    #expect(try await !enabled())
    _ = try await choice((true, off.version))
    #expect(try await enabled())
    let original = try #require(fixture.backend.records[fixture.account]?[local.record])
    for (removed, incarnation) in [(true, epoch), (false, "replacement")] {
      let payload = try store.sealMailboxDescriptor(
        local.record,
        [
          "address": "same@example.invalid", "provider": "gmail", "epoch": incarnation,
          "removed": removed,
        ])
      fixture.backend.records[fixture.account]?[local.record] = try fixture.row([
        "payloadIdentifier": local.record, "encryptedPayload": payload,
      ])
      #expect(try await !enabled())
    }
    fixture.backend.records[fixture.account]?[local.record] = original
    #expect(try await enabled())
    let move = try fixture.row(
      store.sealProfileRecord([
        "kind": "mailbox", "record": local.record, "epoch": epoch, "version": 1, "profile": "work",
      ]))
    fixture.backend.records[fixture.account]?[move.payloadIdentifier] = move
    #expect(try await !enabled())
    store.forgetMailboxAccess()
    await #expect(throws: PrivateInboxError.mailboxInvalidated) { try await enabled() }
  }

  @Test @MainActor func losingAssignmentInvalidatesOldMailAndKeepsWinner() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, engine) = fixture.device()
    _ = try await engine.signIn(.google)
    _ = try await engine.authorize(.gmail)
    let local = try #require(adapter.localMailboxes().connections.first)
    let old = try AppleMailbox(
      GmailMailboxAccess(
        store: store, gate: RegistrationOperationGate(),
        account: fixture.account, connection: local.id.rawValue))
    let account = old.scope.account
    let models = AppleAssistance()
    let consent = AssistanceSettings(
      try adapter.assistance(account: account), model: models, translation: models)
    #expect(!consent.enabled(profile: "default", mailbox: old.scope))
    try consent.setEnabled(true, profile: "default")
    #expect(consent.enabled(profile: "default", mailbox: old.scope))
    #expect(!consent.enabled(profile: "work"))
    #expect(try store.mailAssistance()["profiles"] as? [String] == ["default"])
    let epoch = try #require(local.epoch)
    for id in ["work", "other"] {
      let profile = try fixture.row(
        store.sealProfileRecord(["kind": "profile", "id": id, "name": id, "version": 1]))
      fixture.backend.records[account.id, default: [:]][profile.payloadIdentifier] = profile
    }
    func owner(_ profile: String, _ version: Int) throws -> StoredPayload {
      try fixture.row(
        store.sealProfileRecord([
          "kind": "mailbox", "record": local.record,
          "epoch": epoch, "profile": profile, "version": version,
        ]))
    }
    // A bridge save during the remote listing must survive learning the CAS winner.
    fixture.backend.beforeList = { _, prefix in
      guard prefix == "profile." else { return }
      fixture.backend.beforeList = nil
      try store.recordProfiles([
        "owners": [], "profiles": [["id": "draft", "pending": "Personal"]],
      ])
    }
    let winner = try owner("other", 2)
    fixture.conflict = winner
    await #expect(throws: SyncFailure.changed) {
      try await engine.synchronize(
        .move(old.scope.connection, from: "default", to: "work"), for: account)
    }
    #expect(try adapter.assignedProfile(local.id) == "other")
    let saved = try #require(store.saved().profiles)
    #expect(String(decoding: saved, as: UTF8.self).contains("Personal"))
    await #expect(throws: MailboxFailure.invalidated) {
      try await old.request(.list(label: "INBOX", pageToken: nil))
    }
    #expect(throws: (any Error).self) {
      try adapter.mailbox(account: account, connection: local.id, profile: "default")
    }
    fixture.backend.records[account.id]?[winner.payloadIdentifier] = try owner("default", 1)
    await #expect(throws: SyncFailure.changed) { try await engine.synchronize(for: account) }
    #expect(try adapter.assignedProfile(local.id) == "other")
    fixture.backend.records[account.id]?[winner.payloadIdentifier] = winner
    _ = try await engine.synchronize(
      .move(old.scope.connection, from: "other", to: "work"), for: account)
    #expect(try adapter.assignedProfile(local.id) == "work")
    // A fresh projection still learns the owner past an unrelated corrupt definition.
    try store.recordProfiles(["owners": [], "profiles": []])
    let bad = "profile.unreadable"
    fixture.backend.records[account.id]?[bad] = StoredPayload(
      payloadIdentifier: bad, encryptedPayload: winner.encryptedPayload, updatedAt: 1)
    await #expect(throws: SyncFailure.changed) { try await engine.synchronize(for: account) }
    #expect(try adapter.assignedProfile(local.id) == "work")
    fixture.backend.records[account.id]?[bad] = nil
    let access = try adapter.mailbox(account: account, connection: local.id, profile: "work")
    #expect(!consent.enabled(profile: "default", mailbox: old.scope))
    // A move invalidates the old handle. Its failed Off must survive the next local save.
    _ = try store.setMailAssistance(
      owner: account.id, profiles: ["default"], privateCloud: ["default"])
    #expect(throws: AssistanceFailure.unavailable) {
      try consent.setEnabled(false, profile: "default")
    }
    let fresh = AssistanceSettings(
      try adapter.assistance(account: account), model: models,
      translation: models, replacing: consent)
    #expect(!fresh.enabled(profile: "work", mailbox: access.scope))
    try fresh.setEnabled(true, profile: "default")
    #expect(try store.mailAssistance()["profiles"] as? [String] == ["default"])
    #expect(try store.mailAssistance()["privateCloud"] as? [String] == [])
    try fresh.setEnabled(false, profile: "default")
    _ = try await access.request(.list(label: "INBOX", pageToken: nil))
    let wrong = MailboxWorker(mailbox: access, profile: "other")
    await #expect(throws: MailboxFailure.invalidated) { try await wrong.open(profile: "other") }
    _ = try await engine.synchronize(
      .move(old.scope.connection, from: "work", to: "default"), for: account)
    try store.keys.remove(store.vaultAccount(account.id))
    #expect(try adapter.assignedProfile(local.id) == "default")
  }
}

extension PrivateInboxTests {
  @Test @MainActor func profileEditsKeepOpenMailUntilAMailboxMoves() async throws {
    let fixture = SyncFixture()
    defer { fixture.cleanup() }
    let (store, adapter, engine) = fixture.device()
    _ = try await engine.signIn(.google)
    _ = try await engine.authorize(.gmail)
    let local = try #require(adapter.localMailboxes().connections.first)
    let mail = try AppleMailbox(
      GmailMailboxAccess(
        store: store, gate: RegistrationOperationGate(),
        account: fixture.account, connection: local.id.rawValue))
    let account = mail.scope.account
    let drafts = try SessionVault(store).drafts(account: fixture.account)
    let preferences = PreferenceStore(adapter, account: account)
    // Another Trusted Device that cannot keep Profiles apart refuses the first one.
    fixture.fenced = true
    await #expect(throws: SyncFailure.upgradeRequired) {
      try await preferences.saveProfile(name: "Work", color: nil, icon: nil)
    }
    #expect(try preferences.profiles().isEmpty)
    fixture.fenced = false
    func expectOpen() async throws {
      #expect(try drafts.profile(local.id.rawValue) == "default")
      _ = try await mail.request(.list(label: "INBOX", pageToken: nil))
    }
    let work = try await preferences.saveProfile(name: "Work", color: nil, icon: nil)
    try await expectOpen()
    try await preferences.publishProfiles()
    try await expectOpen()
    try await preferences.saveProfile(
      editing: #require(preferences.profiles().first), name: "Office", color: "blue", icon: "star")
    try await expectOpen()
    try await preferences.publishProfiles()
    try await expectOpen()
    _ = try await engine.synchronize(
      .move(mail.scope.connection, from: "default", to: work), for: account)
    #expect(!drafts.isCurrent)
    await #expect(throws: MailboxFailure.invalidated) {
      try await mail.request(.list(label: "INBOX", pageToken: nil))
    }
    // The Profile that now owns the mailbox can be renamed without closing it either.
    let moved = try SessionVault(store).drafts(account: fixture.account)
    try await preferences.saveProfile(
      editing: #require(preferences.profiles().first), name: "Studio", color: nil, icon: nil)
    try await preferences.publishProfiles()
    #expect(try moved.profile(local.id.rawValue) == work)
  }

  @Test @MainActor func offlineSettingsKeepBothChoicesAndIsolateProfiles() async throws {
    let fixture = SyncFixture()
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let services = ["a", "b"].map { "dev.unwired.settings.\(directory.lastPathComponent).\($0)" }
    defer {
      fixture.cleanup()
      for service in services {
        try? DeviceKeychain(service: service + ".database").remove("encryption-key")
      }
      try? FileManager.default.removeItem(at: directory)
    }
    let caches = services.map {
      PrivateInboxStore(directory: directory.appending(path: $0), service: $0)
    }
    let (store, adapter, first) = fixture.device(cache: caches[0])
    guard case .account(let session) = try await first.signIn(.google) else {
      Issue.record("Missing account")
      return
    }
    let account = session.account
    let key = try #require(adapter.backupPrompt(account: account).recovery)
    _ = try await first.synchronize(.confirmBackup(String(key.suffix(4))), for: account)
    let (otherStore, secondAdapter, second) = fixture.device(cache: caches[1])
    _ = try await second.signIn(.google)
    _ = try await second.synchronize(.recover(key), for: account)
    let a = PreferenceStore(adapter, account: account, device: .iphone)
    let b = PreferenceStore(secondAdapter, account: account, device: .mac)
    // Notification Settings can open while another scene holds registration.
    try adapter.beginCommand()
    let waiting = Task { try await a.quietSchedule(profile: "default") }
    await Task.yield()
    adapter.endCommand()
    #expect(try await waiting.value == PreferenceStore.QuietSchedule())
    fixture.backend.offline = true
    let work = try await a.saveProfile(name: " Work ", color: "green", icon: nil)
    defer { _ = try? a.badges(profile: work, setting: true) }
    #expect(try !a.badges(profile: work, setting: false))
    #expect(try a.badges(profile: "default"))
    try await a.selection(.previewLines, profile: "default", setting: .previewLines(1))
    try await a.selection(.density, profile: work, setting: .density(.compact))
    var quiet = PreferenceStore.QuietSchedule()
    quiet.enabled = true
    quiet.start = 22 * 60 + 15
    let before = try await a.quietSchedule(profile: work)
    try await a.editSchedule(profile: work, from: before, to: quiet)
    await #expect(throws: SyncFailure.changed) {
      try await a.editSchedule(profile: work, from: before, to: .init())
    }
    try await a.selection(.quietUntil, profile: work, setting: .quietUntil(nil))
    try await b.selection(.previewLines, profile: "default", setting: .previewLines(3))
    try await b.selection(.groupByThread, profile: "default", setting: .groupByThread(false))
    await #expect(throws: SessionFailure.unavailable) {
      try await a.synchronize(.inbox, profile: "default")
    }
    fixture.backend.offline = false
    fixture.loseProfileReply = true
    await #expect(throws: SessionFailure.offline) { try await a.publishProfiles() }
    fixture.loseProfileReply = false
    // A maintained host stores a draft style in both the definition and pendingStyle.
    let data = try #require(store.saved().profiles)
    let draft = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var definitions = try #require(draft["profiles"] as? [[String: Any]])
    definitions[0]["pendingStyle"] = ["color": "green"]
    try store.recordProfiles(draft.merging(["profiles": definitions]) { _, updated in updated })
    try await a.saveProfile(
      editing: #require(a.profiles().first), name: "Work", color: "blue", icon: nil)
    #expect(try a.profiles().first?.color == "blue")
    // The original write becomes visible only after the retry has refreshed.
    let created = try #require(
      fixture.backend.records[account.id]?.keys.first { $0.hasPrefix("profile.") })
    fixture.conflict = fixture.backend.records[account.id]?.removeValue(forKey: created)
    await #expect(throws: SyncFailure.changed) { try await a.publishProfiles() }
    #expect(try a.profiles().first?.color == "blue")
    try await a.publishProfiles()
    try await b.publishProfiles()
    let original = try #require(b.profiles().first)
    #expect(original.name == "Work" && original.color == "blue")
    try await a.saveProfile(
      editing: #require(a.profiles().first), name: "Office", color: "red", icon: nil)
    try await b.saveProfile(editing: original, name: "Team", color: "blue", icon: "star")
    try await b.publishProfiles()
    try await a.publishProfiles()
    try await a.publishProfiles()
    let competing = try #require(a.profiles().first)
    #expect(competing.name == "Office" && competing.competing?["name"] == "Team")
    #expect(competing.color == "red" && competing.icon == "star")
    // Another color leaves the contested name for its own choice, also after it publishes.
    for color in ["teal", "red"] {
      try await a.saveProfile(
        editing: #require(a.profiles().first), name: "Office", color: color, icon: "star")
      try await a.publishProfiles()
      let restyled = try #require(a.profiles().first)
      #expect(restyled.name == "Office" && restyled.color == color)
      #expect(restyled.competing == ["name": "Team"])
    }
    try await b.publishProfiles()
    let merged = try #require(b.profiles().first)
    #expect(merged.name == "Team" && merged.color == "red" && merged.icon == "star")
    try await b.saveProfile(editing: merged, name: "Work", color: merged.color, icon: merged.icon)
    try await b.publishProfiles()
    try await a.publishProfiles()
    let reverted = try #require(a.profiles().first)
    #expect(reverted.name == "Office" && reverted.competing?["name"] == "Work")
    try await a.saveProfile(
      editing: reverted, name: "Office", color: reverted.color, icon: reverted.icon,
      settling: ["name"])
    try await a.publishProfiles()
    try await b.publishProfiles()
    #expect(try b.profiles().first?.name == "Office")
    try await a.saveProfile(
      editing: #require(a.profiles().first), name: "Away", color: nil, icon: nil)
    fixture.loseProfileReply = true
    await #expect(throws: SessionFailure.offline) { try await a.publishProfiles() }
    fixture.loseProfileReply = false
    try await a.saveProfile(
      editing: #require(a.profiles().first), name: "Office", color: "red", icon: "star")
    try await a.publishProfiles()
    try await b.publishProfiles()
    let restoredProfile = try #require(b.profiles().first)
    #expect(
      restoredProfile.name == "Office" && restoredProfile.color == "red"
        && restoredProfile.icon == "star")
    try await a.selection(.previewLines, profile: work, setting: .previewLines(1))
    fixture.backend.beforePut = { _, _ in
      fixture.backend.beforePut = nil
      try await a.selection(.previewLines, profile: work, setting: .previewLines(2))
    }
    try await a.synchronize(.inbox, profile: work)
    #expect(fixture.backend.beforePut == nil)
    try await b.synchronize(.inbox, profile: work)
    let updated = try await a.selection(.previewLines, profile: work)
    #expect(!updated.pending && updated.competing == nil)
    #expect(try await b.selection(.previewLines, profile: work).choice == .previewLines(2))
    #expect(try await b.selection(.density, profile: work).choice == .density(.compact))
    #expect(try await b.selection(.density, profile: "default").choice == .density(.comfortable))
    #expect(try await b.quietSchedule(profile: work) == quiet)
    #expect(try await b.selection(.quietUntil, profile: work).choice == .quietUntil(nil))
    #expect(try await b.quietSchedule(profile: "default") == PreferenceStore.QuietSchedule())
    #expect(try await b.selection(.quietUntil, profile: "default").choice == .quietUntil(0))
    // Different schedule controls merge. Only competing changes to the same
    // control require a choice, and neither value is silently overwritten.
    try await a.selection(.quietStart, profile: work, setting: .quietStart(1260))
    try await b.selection(.quietEnd, profile: work, setting: .quietEnd(480))
    try await b.synchronize(.inbox, profile: work)
    // The pull succeeds while the unrelated local edit cannot be published.
    fixture.backend.beforePut = { _, _ in
      fixture.backend.beforePut = nil
      throw RegistrationError.unavailable
    }
    await #expect(throws: SessionFailure.unavailable) {
      try await a.synchronize(.inbox, profile: work)
    }
    #expect(try await a.selection(.quietEnd, profile: work).choice == .quietEnd(480))
    #expect(try await a.selection(.quietStart, profile: work).pending)
    try await a.synchronize(.inbox, profile: work)
    try await b.synchronize(.inbox, profile: work)
    quiet.start = 1260
    quiet.end = 480
    #expect(try await a.quietSchedule(profile: work) == quiet)
    #expect(try await b.quietSchedule(profile: work) == quiet)
    try await a.selection(.quietEnd, profile: work, setting: .quietEnd(540))
    try await b.selection(.quietEnd, profile: work, setting: .quietEnd(600))
    try await b.synchronize(.inbox, profile: work)
    try await a.synchronize(.inbox, profile: work)
    let scheduleConflict = try await a.selection(.quietEnd, profile: work)
    #expect(scheduleConflict.edit?.device == .iphone)
    #expect(scheduleConflict.otherEdit?.device == .mac)
    #expect(
      scheduleConflict.choice == .quietEnd(540) && scheduleConflict.competing == .quietEnd(600))
    try await a.selection(
      .quietEnd, profile: work, setting: .quietEnd(600), resolving: scheduleConflict)
    try await a.synchronize(.inbox, profile: work)
    try await b.synchronize(.inbox, profile: work)
    #expect(try await b.selection(.quietEnd, profile: work).choice == .quietEnd(600))

    // Two pending rows survive reopening the protected cache without connectivity.
    fixture.backend.offline = true
    try await a.selection(.quietEnd, profile: work, setting: .quietEnd(450), offline: true)
    try await a.selection(.quietUntil, profile: work, setting: .quietUntil(0), offline: true)
    let (_, offlineAdapter, restarted) = fixture.device(reopening: store, cache: caches[0])
    let offline = PreferenceStore(offlineAdapter, account: account, device: .iphone)
    let rows = try await offline.quietSelections(profile: work, profiles: [work, "default"])
    #expect(rows.schedule[.quietEnd]?.pending == true)
    #expect(rows.schedule[.quietStart]?.pending == false)
    #expect(rows.interruptions[work]?.pending == true)
    #expect(rows.interruptions["default"]?.pending == false)
    try await b.selection(.quietUntil, profile: work, setting: .quietUntil(8_000_000_000_000))
    fixture.backend.offline = false
    try await b.synchronize(.inbox, profile: work)
    _ = try await restarted.restore()
    try await offline.synchronize(.inbox, profile: work)
    let quietMerge = try await offline.quietSelections(profile: work, profiles: [work])
    #expect(quietMerge.schedule[.quietEnd]?.pending == false)
    let disputed = try #require(quietMerge.interruptions[work])
    #expect(disputed.edit?.offline == true && disputed.edit?.device == .iphone)
    #expect(disputed.otherEdit?.device == .mac && disputed.otherEdit?.date != nil)
    #expect(
      disputed.choice == .quietUntil(0) && disputed.competing == .quietUntil(8_000_000_000_000))
    try await offline.selection(
      .quietUntil, profile: work, setting: disputed.choice, resolving: disputed)
    try await offline.synchronize(.inbox, profile: work)
    try await b.synchronize(.inbox, profile: work)
    let confirmed = try await b.quietSelections(profile: work, profiles: [work])
    #expect(confirmed.interruptions[work]?.choice == .quietUntil(0))
    #expect(confirmed.interruptions[work]?.pending == false)
    #expect(confirmed.schedule[.quietEnd]?.choice == .quietEnd(450))
    try await b.synchronize(.inbox, profile: "default")
    try await a.synchronize(.inbox, profile: "default")
    let (_, reopened, _) = fixture.device(reopening: store, cache: caches[0])
    let restored = PreferenceStore(reopened, account: account)
    let conflict = try await restored.selection(.previewLines, profile: "default")
    #expect(
      conflict.choice == .previewLines(1) && conflict.competing == .previewLines(3)
        && conflict.pending)
    #expect(
      try await restored.selection(.groupByThread, profile: "default").choice
        == .groupByThread(false))
    try await b.selection(.previewLines, profile: "default", setting: .previewLines(2))
    try await b.synchronize(.inbox, profile: "default")
    try await a.synchronize(.inbox, profile: "default")
    await #expect(throws: SyncFailure.changed) {
      try await a.selection(
        .previewLines, profile: "default", setting: .previewLines(1), resolving: conflict)
    }
    await #expect(throws: SyncFailure.changed) { try await a.setPreviewLines(1) }
    let latest = try await a.selection(.previewLines, profile: "default")
    #expect(latest.competing == .previewLines(2))
    try await a.selection(
      .previewLines, profile: "default", setting: .previewLines(1), resolving: latest)
    try await a.synchronize(.inbox, profile: "default")
    try await b.synchronize(.inbox, profile: "default")
    #expect(try await b.selection(.previewLines, profile: "default").choice == .previewLines(1))
    try await a.setPreviewLines(3)
    #expect(try await a.selection(.previewLines, profile: work).choice == .previewLines(3))
    #expect(try await a.selection(.previewLines, profile: "default").choice == .previewLines(3))
    let domain = PreferenceStore.Block.domain(
      "@Example.org", subdomains: true, exempt: ["Safe@example.org"])
    try await a.setBlocked(true, sender: domain, profile: work)
    try await a.synchronize(.blocked, profile: work)
    try await b.synchronize(.blocked, profile: work)
    #expect(try await b.isBlocked("user@a.example.org", profile: work))
    #expect(try await !b.isBlocked("safe@example.org", profile: work))
    #expect(try await !b.isBlocked("user@a.example.org", profile: "default"))
    try await b.setBlocked(false, sender: domain, profile: work)
    try await b.synchronize(.blocked, profile: work)
    // Replaying the same local block must not undo the other device's later unblock.
    let replay = PreferenceStore(adapter, account: account, now: { 9_000_000_000_000 })
    try await replay.setBlocked(true, sender: domain, profile: work)
    try await a.synchronize(.blocked, profile: work)
    #expect(try await a.blocks(profile: work).isEmpty)
    let encrypted = try Data(
      contentsOf: directory.appending(path: services[0]).appending(
        path: "blocked-senders.enc"))
    #expect(!String(decoding: encrypted, as: UTF8.self).contains("example.org"))
    #expect(!fixture.backend.records[account.id, default: [:]].keys.contains { $0.contains(work) })
    try await a.selection(.markRead, profile: work, setting: .markRead(.manually))
    let hidden = PreferenceStore.Field.hiddenSuggestion("A@Example.org")
    try await a.selection(hidden, profile: work, setting: .hidden(true))
    fixture.backend.beforeList = { _, _ in throw SessionVault.WriteFailure.changed }
    await #expect(throws: SyncFailure.changed) { try await a.retryPending() }
    fixture.backend.beforeList = nil
    try await b.retryPending()
    #expect(try await b.selection(.markRead, profile: work).choice == .markRead(.manually))
    #expect(try await b.selection(hidden, profile: work).choice == .hidden(true))
    #expect(try await b.selection(hidden, profile: "default").choice == .hidden(false))
    // Hide at 100 and 300 on separate devices. The show at 200 arrives last.
    let delayed = PreferenceStore(secondAdapter, account: account, now: { 100 })
    let recent = PreferenceStore(adapter, account: account, now: { 300 })
    try await delayed.selection(hidden, profile: "default", setting: .hidden(true))
    try await delayed.synchronize(.compose, profile: "default")
    try await recent.selection(hidden, profile: "default", setting: .hidden(true))
    try await PreferenceStore(secondAdapter, account: account, now: { 200 })
      .selection(hidden, profile: "default", setting: .hidden(false))
    try await recent.synchronize(.compose, profile: "default")
    try await delayed.synchronize(.compose, profile: "default")
    #expect(try await delayed.selection(hidden, profile: "default").choice == .hidden(true))

    // A server refusal belongs to the requesting device. Even reenrollment
    // into the same account must not let a late response purge the new keys.
    let originalRegistration = try store.saved()
    let replacement = try otherStore.saved().product
    try await a.selection(.quietEnabled, profile: "default", setting: .quietEnabled(true))
    fixture.backend.beforePut = { _, _ in
      fixture.backend.beforePut = nil
      var switched = originalRegistration
      switched.product = replacement
      try store.save(switched)
      throw RegistrationError.revoked
    }
    await #expect(throws: SessionFailure.self) {
      try await a.synchronize(.inbox, profile: "default")
    }
    #expect(fixture.backend.beforePut == nil)
    #expect(try store.saved().product?.trustedDeviceId == replacement?.trustedDeviceId)
    #expect(try store.loadVault(account.id) != nil)
    try store.save(originalRegistration)

    fixture.backend.revoked.insert(try #require(store.saved().product?.trustedDeviceId))
    await #expect(throws: SessionFailure.revoked) { try await a.retryPending() }
    #expect(try store.loadVault(account.id) == nil)
    #expect(try store.load() == nil)
    await #expect(throws: (any Error).self) { _ = try await a.selection(.density, profile: work) }
  }
}
