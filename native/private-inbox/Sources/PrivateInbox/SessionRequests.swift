import Foundation

extension SessionVault {
  // The backend verifies the bearer. Proofs name only the saved installation. Link tickets
  // are single-use, stay in memory and disappear even when the second prompt is cancelled.
  func request(
    _ endpoint: BackendRequest.Endpoint, _ path: String, _ arguments: [String: Any] = [:]
  ) async throws -> (Int, Data) {
    let saved = try store.saved()
    guard let identity = store.identity, let product = saved.product
    else { throw RegistrationError.unavailable }
    let response = try await store.registrationRequest(
      BackendRequest(
        endpoint: endpoint, path: path,
        args: arguments.merging(RegistrationStore.proof(product)) { $1 },
        identity: identity, product: product), saved: saved)
    let current = try store.saved()
    guard current.product?.productAccountId == product.productAccountId,
      current.product?.trustedDeviceId == product.trustedDeviceId,
      current.product?.trustedDeviceCredential == product.trustedDeviceCredential,
      current.accountRemoval?.operation == saved.accountRemoval?.operation
    else { throw RegistrationError.unavailable }
    return response
  }

  func result<Value: Decodable>(
    _ endpoint: BackendRequest.Endpoint, _ path: String, _ arguments: [String: Any] = [:]
  ) async throws -> Value {
    let (status, data) = try await request(endpoint, path, arguments)
    guard let value: Value = try RegistrationBackend.decode(status: status, data: data, path: path)
    else { throw RegistrationError.unavailable }
    return value
  }

  public func requestLink(_ other: SignInProvider) async throws -> Bool {
    struct Reply: Decodable {
      let signInProviders: [SignInProvider]
      let linkTicket: String?
    }
    let saved = try store.saved()
    guard let product = saved.product, product.pending != true, saved.accountRemoval == nil,
      let identity = store.identity, store.opens(saved, identity), other != saved.provider
    else { throw RegistrationError.invalidIdentity }
    let reply: Reply = try await result(
      .action, "/sign-in-links/request", ["provider": other.rawValue])
    guard reply.signInProviders.contains(saved.provider) else {
      throw RegistrationError.invalidIdentity
    }
    if let ticket = reply.linkTicket {
      guard ticket.utf8.count == 64, ticket.allSatisfy({ $0.isHexDigit && !$0.isUppercase })
      else { throw RegistrationError.unavailable }
      link = (ticket, other, product.productAccountId)
      return true
    }
    guard reply.signInProviders.contains(other) else { throw RegistrationError.unavailable }
    try store.saveSignInProviders(reply.signInProviders)
    return false
  }

  public func completeLink() async throws {
    struct Reply: Decodable {
      let signInProviders: [SignInProvider]
      let productAccountId: String
    }
    let saved = try store.saved()
    guard let link, store.identity?.provider == link.provider,
      link.account == saved.product?.productAccountId, saved.accountRemoval == nil
    else { throw RegistrationError.invalidIdentity }
    self.link = nil
    let reply: Reply = try await result(
      .action, "/sign-in-links/complete", ["linkTicket": link.ticket])
    guard reply.productAccountId == link.account, reply.signInProviders.contains(link.provider),
      reply.signInProviders.contains(saved.provider)
    else { throw RegistrationError.invalidIdentity }
    try store.saveSignInProviders(reply.signInProviders)
  }

  public func removalIdentity() throws -> (SignInProvider, Bool, Bool) {
    let saved = try store.saved()
    guard let product = saved.product else { throw RegistrationError.unavailable }
    return (
      saved.provider, product.signInProviders?.contains(.apple) == true, product.pending == true
    )
  }

  public func renewMissingProof() async throws {
    struct Status: Decodable {
      enum State: String, Decodable { case pending, approved, cancelled, expired }
      let state: State
    }
    do {
      let _: Status = try await result(.mutation, "productSyncEnrollment:status")
    } catch RegistrationError.pendingDeviceUnavailable {
      try await store.connectIdentity(.renew)
    }
  }

  // Settle already published key material before the backup guard. This cannot create
  // a device key, a new ring, or a replacement Recovery Key.
  public func prepareSignOut() async throws -> Bool {
    try await catchUp()
    return try store.prepareSignOut()
  }

  struct RemovalReceipt: Decodable {
    let keyEpoch: Int
    let recoveryKeyCurrent: Bool
  }

  func removalReceipt(_ id: String) async throws -> RemovalReceipt? {
    let path = "productAccount:getKeyRotationProposal"
    let (status, data) = try await request(.query, path, ["proposalId": id])
    return try RegistrationBackend.decode(status: status, data: data, path: path)
  }

  @discardableResult public func catchUp() async throws -> (proposal: String, current: Bool)? {
    guard let product = try store.saved().product else { throw RegistrationError.unavailable }
    let account = product.productAccountId
    if let vault = try store.loadVault(account), vault.published {
      try store.adoptIdentity()
      struct Epoch: Decodable { let keyEpoch: Int }
      struct Rotation: Decodable {
        let keyEpoch: Int
        let ciphertextBase64: String
        let encapsulatedKeyBase64: String
      }
      var proposal: RemovalReceipt?
      if let pending = vault.revocation, pending.submitted {
        proposal = try await removalReceipt(pending.request.proposalId)
      }
      var rotation: Rotation?
      if try store.keys.read(store.deviceKeyAccount(account)) != nil {
        let path = "productAccount:getProductSyncKeyRotation"
        let (status, data) = try await request(.query, path)
        rotation = try RegistrationBackend.decode(status: status, data: data, path: path)
        if let rotation {
          try store.adoptRotation(
            [
              "keyEpoch": rotation.keyEpoch, "ciphertextBase64": rotation.ciphertextBase64,
              "encapsulatedKeyBase64": rotation.encapsulatedKeyBase64,
            ], droppingReplacedKey: true)
        }
      }
      if try store.loadVault(account)?.recoveryKeyConfirmed == false {
        do {
          try await dropReplacedKey()
        } catch let error as RegistrationError where error.endsAccess {
          throw error
        } catch {
          // The key stays, and mail still syncs. A later sync checks again.
        }
      }
      var receipt: (proposal: String, current: Bool)?
      if let proposal, let pending = vault.revocation {
        try store.settleRevocation(
          keyEpoch: proposal.keyEpoch, recoveryKeyCurrent: proposal.recoveryKeyCurrent)
        let held = try store.publishedVault()
        guard held.revocation == nil else { throw RegistrationError.unavailable }
        receipt = (pending.request.proposalId, held.supersededRemoval == nil)
      }
      if let rotation {
        do {
          let _: Epoch = try await result(
            .mutation, "productAccount:acknowledgeProductSyncKeyRotation",
            ["keyEpoch": rotation.keyEpoch])
        } catch let error as RegistrationError where error.endsAccess {
          throw error
        } catch {
          // Adoption is durable. A later sync can acknowledge it.
        }
      }
      return receipt
    }
    return nil
  }

  public func beginRemoval(deleting: Bool) async throws {
    do {
      try await store.stopMailboxWatches()
    } catch let error as RegistrationError where error.endsAccess {
      throw error
    } catch {
      // The backend also removes the routes.
    }
    try Task.checkCancellation()
    try store.recordRemoval(deleting ? .deletion : .signOut)
    store.forgetMailboxAccess()
    try store.endSession()
  }

  public func unregister() async throws {
    struct Reply: Decodable { let registered: Bool }
    let saved = try store.saved()
    guard saved.accountRemoval?.operation == .signOut else { throw RegistrationError.unavailable }
    let path =
      saved.product?.pending == true
      ? "productAccount:unregisterPendingDevice" : "productAccount:unregisterTrustedDevice"
    let reply: Reply = try await result(
      .mutation, path, ["deviceIdentifier": saved.deviceIdentifier])
    guard !reply.registered else { throw RegistrationError.unavailable }
  }

  public enum Refusal: Error { case stale, refused, appleRequired, aborted }

  public func deleteAccount() async throws {
    struct Reply: Decodable { let deleted: Bool }
    struct Failure: Decodable { let code: String }
    guard try store.saved().accountRemoval?.operation == .deletion else {
      throw RegistrationError.unavailable
    }
    var args: [String: Any] = [:]
    if let code = store.identity?.authorizationCode { args["authorizationCode"] = code }
    let (status, data) = try await request(.action, "/product-account/delete", args)
    switch status {
    case 200:
      // Both complete and continuing deletion fence the account.
      _ = try JSONDecoder().decode(Reply.self, from: data)
    case 400: throw Refusal.refused
    case 401: throw Refusal.stale
    case 403:
      let code = try? JSONDecoder().decode(Failure.self, from: data).code
      if code == "PRODUCT_ACCOUNT_DELETION_ABORTED" { throw Refusal.aborted }
      if let code, let failure = RegistrationStore.backendErrors[code], failure.endsAccess {
        throw failure
      }
      throw Refusal.refused
    case 409: throw Refusal.appleRequired
    default: throw RegistrationError.unavailable
    }
  }

  public func refusedDeletion(kept: Bool, needsApple: Bool) throws {
    var saved = try store.saved()
    if kept { saved.accountRemoval = nil }
    if needsApple {
      var providers = saved.product?.signInProviders ?? [saved.provider]
      if !providers.contains(.apple) { providers.append(.apple) }
      saved.product?.signInProviders = providers
    }
    try store.save(saved)
  }

  public func purge(notice: String) async throws { try await store.purge(notice: notice) }
}
