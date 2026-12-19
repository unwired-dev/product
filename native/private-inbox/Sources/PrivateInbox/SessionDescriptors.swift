import Foundation

extension SessionVault {
  public enum WriteFailure: Error { case rotation, changed, mismatch, upgrade }

  func write<Value: Decodable>(_ path: String, _ arguments: [String: Any]) async throws -> Value {
    do {
      return try await result(
        .mutation, path, arguments.merging(["mailProfileCapability": 1]) { $1 })
    } catch ProductSyncWriteFailure.keyRotationRequired {
      throw WriteFailure.rotation
    } catch ProductSyncWriteFailure.payloadChanged { throw WriteFailure.changed }
  }

  // Keep the CAS revision even if the device that wrote the envelope
  // used a schema this version cannot decode. Other readers stay strict.
  private struct ListedPayload: Decodable {
    let payloadIdentifier: String
    let updatedAt: Double
    let row: StoredPayload?

    private enum Field: CodingKey { case payloadIdentifier, updatedAt }

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: Field.self)
      payloadIdentifier = try fields.decode(String.self, forKey: .payloadIdentifier)
      updatedAt = try fields.decode(Double.self, forKey: .updatedAt)
      row = try? StoredPayload(from: decoder)
    }
  }

  func pages(
    _ prefix: String, unreadable: ((String, Double) -> Void)? = nil,
    consume: ([StoredPayload]) throws -> Void
  ) async throws {
    struct Page: Decodable {
      let page: [ListedPayload]
      let isDone: Bool
      let continueCursor: String
    }
    var cursor: String?
    var seen = Set<String>()
    var identifiers = Set<String>()
    for _ in 0..<1000 {
      try Task.checkCancellation()
      let page: Page = try await result(
        .query, "productSync:listEncryptedPayloadsForTrustedDevice",
        [
          "payloadIdentifierPrefix": prefix, "mailProfileCapability": 1,
          "paginationOpts": ["cursor": cursor as Any? ?? NSNull(), "numItems": 100]
            as [String: Any],
        ])
      guard page.page.count <= 100,
        page.page.allSatisfy({
          $0.payloadIdentifier.hasPrefix(prefix)
            && identifiers.insert($0.payloadIdentifier).inserted
        })
      else { throw RegistrationError.unavailable }
      for record in page.page where record.row == nil {
        guard let unreadable else { throw RegistrationError.unavailable }
        unreadable(record.payloadIdentifier, record.updatedAt)
      }
      try consume(page.page.compactMap(\.row))
      if page.isDone { return }
      guard seen.insert(page.continueCursor).inserted else { break }
      cursor = page.continueCursor
    }
    throw RegistrationError.unavailable
  }

  public func localMailboxes() throws -> (
    connections: [(
      id: String, record: String, epoch: String?, published: Bool, fresh: Bool, usable: Bool,
      observed: String?
    )],
    removals: [(record: String, epoch: String?)]
  ) {
    let saved = try store.saved()
    let ring = try store.publishedVault().ring
    return (
      try saved.connections.map {
        (
          $0.id, try ring.identifier("mailbox", $0.receipt.account), $0.epoch, $0.published == true,
          store.newlyAuthorizedMailboxes.contains($0.id), $0.authorizationNeeded != true,
          $0.observed == true ? $0.observedEpoch : nil
        )
      },
      try (saved.mailboxRemovals ?? []).map {
        (try ring.identifier("mailbox", $0.receipt.account), $0.epoch)
      }
    )
  }

  public typealias Descriptor = (
    revision: Double, readable: Bool, epoch: String?, removed: Bool, matchesAddress: Bool
  )

  private func open(_ row: StoredPayload, vault: ProductSyncVault, local: GmailRegistrationReceipt?)
    -> (Descriptor, String?)
  {
    guard
      let bytes = try? vault.ring.open(
        record: row.encryptedPayload,
        account: vault.productAccountId, identifier: row.payloadIdentifier,
        schemaVersion: MailboxDescriptor.schemaVersion),
      let value = try? JSONDecoder().decode(MailboxDescriptor.self, from: bytes),
      MailProvider(rawValue: value.provider) != nil, !value.address.isEmpty,
      value.epoch?.isEmpty != true, local == nil || value.provider == local?.mailProvider.rawValue
    else { return ((row.updatedAt, false, nil, false, false), nil) }
    return (
      (row.updatedAt, true, value.epoch, value.removed == true, value.address == local?.address),
      value.address
    )
  }

  public func descriptors(readback: Bool) async throws -> [String: Descriptor] {
    let vault = try store.publishedVault()
    var local = [String: GmailRegistrationReceipt]()
    for connection in try store.saved().connections {
      local[try vault.ring.identifier("mailbox", connection.receipt.account)] = connection.receipt
    }
    var records = [String: Descriptor]()
    var confirmed = [String: String]()
    var epochs = [String: String]()
    var addresses = Set<String>()
    try await pages("mailbox.") { page in
      for row in page {
        let id = row.payloadIdentifier
        let (descriptor, address) = open(row, vault: vault, local: local[id])
        records[id] = descriptor
        guard let address else { continue }
        epochs[id] = descriptor.epoch ?? ""
        if !descriptor.removed {
          addresses.insert(address)
          if descriptor.matchesAddress { confirmed[id] = address }
        }
      }
    }
    if readback {
      try store.recordMailboxReadback(
        addresses: addresses.sorted(), confirmed: confirmed, epochs: epochs)
    }
    return records
  }

  public func publish(_ record: String, epoch: String, removed: Bool, revision: Double?)
    async throws -> Descriptor
  {
    let saved = try store.saved()
    let vault = try store.publishedVault()
    let receipts =
      removed ? (saved.mailboxRemovals ?? []).map(\.receipt) : saved.connections.map(\.receipt)
    guard
      let receipt = try receipts.first(where: {
        try vault.ring.identifier("mailbox", $0.account) == record
      })
    else { throw RegistrationError.unavailable }
    let descriptor = MailboxDescriptor(
      provider: receipt.mailProvider.rawValue, address: receipt.address,
      epoch: epoch, removed: removed ? true : nil)
    var args: [String: Any] = [
      "payloadIdentifier": record,
      "encryptedPayload": try store.sealMailboxDescriptor(record, object(descriptor)),
    ]
    args["expectedUpdatedAt"] = revision
    let row: StoredPayload = try await write("productSync:putEncryptedPayloadIfUnchanged", args)
    guard row.payloadIdentifier == record else { throw RegistrationError.unavailable }
    return open(row, vault: vault, local: receipt).0
  }

  public func checkpoint(_ id: String, epoch: String?, published: Bool) throws {
    try store.recordMailboxChanges(
      connections: [
        ["id": id, "epoch": epoch as Any? ?? NSNull(), "published": published]
      ], settledRemovals: [])
  }

  public func settleRemovals(_ records: [String]) async throws {
    if !records.isEmpty {
      try store.recordMailboxChanges(connections: [], settledRemovals: records)
    }
    try await store.removeQueuedPushRoutes()
  }

  public func purgeMailbox(_ id: String) async throws { try await store.purgeMailbox(id) }
}
