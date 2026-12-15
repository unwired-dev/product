import Foundation

// Retain the maintained registration format, including preferences this port doesn't edit.
private struct ProfileState {
  typealias Fields = [String: Any]
  var state: Fields
  var definitions: [Fields]
  var owners: [Fields]

  var hasNonDefaultOwner: Bool {
    let removed = Set(definitions.compactMap {
      $0["version"] != nil && $0["name"] == nil ? $0["id"] as? String : nil
    })
    return owners.contains {
      guard let id = $0["profile"] as? String else { return true }
      return id != "default" && !removed.contains(id)
    }
  }

  init(_ data: Data?) throws {
    guard let data else {
      state = [:]
      definitions = []
      owners = []
      return
    }
    guard let state = try JSONSerialization.jsonObject(with: data) as? Fields,
      let definitions = state["profiles"] as? [Fields], let owners = state["owners"] as? [Fields],
      Set(definitions.compactMap { $0["id"] as? String }).count == definitions.count,
      Set(owners.compactMap { $0["record"] as? String }).count == owners.count,
      definitions.allSatisfy({ Self.valid($0, definition: true) }),
      owners.allSatisfy({ Self.valid($0, definition: false) })
    else { throw PrivateInboxError.mailboxInvalidated }
    self.state = state
    self.definitions = definitions
    self.owners = owners
  }

  static func valid(_ fields: Fields, definition: Bool) -> Bool {
    func text(_ key: String) -> Bool { (fields[key] as? String)?.isEmpty == false }
    if definition {
      guard text("id"), fields["id"] as? String != "default",
        fields["id"] as? String != "unavailable",
        fields["name"] == nil || text("name")
      else { return false }
      if fields["version"] == nil {
        return text("pending") || fields["pendingRemoval"] as? Bool == true
      }
    } else {
      guard (fields["record"] as? String)?.hasPrefix("mailbox.") == true,
        text("epoch"), text("profile")
      else { return false }
    }
    guard let version = fields["version"] as? Int, version > 0, version < Int.max,
      fields["updatedAt"] is Double
    else { return false }
    return true
  }

  // Merge against the latest registration after each network wait, including CAS replies.
  @MainActor static func learn(_ rows: [StoredPayload], store: RegistrationStore) throws -> Bool {
    var current = try ProfileState(store.saved().profiles)
    return try current.merge(rows, store: store)
  }

  @MainActor private mutating func merge(_ rows: [StoredPayload], store: RegistrationStore) throws -> Bool {
    var readable = true
    var changed = false
    let values = try store.openProfileRecords(
      rows.map {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode($0))
      })
    for (row, value) in zip(rows, values) {
      guard var fields = value as? Fields else {
        readable = false
        continue
      }
      let definition = fields.removeValue(forKey: "kind") as? String == "profile"
      fields["updatedAt"] = row.updatedAt
      let key = definition ? "id" : "record"
      guard Self.valid(fields, definition: definition), let id = fields[key] as? String,
        let version = fields["version"] as? Int
      else {
        readable = false
        continue
      }
      var items = definition ? definitions : owners
      if let index = items.firstIndex(where: { $0[key] as? String == id }) {
        let known = items[index]
        guard version >= (known["version"] as? Int ?? 0) else {
          readable = false
          continue
        }
        if definition, let name = fields["name"] as? String {
          if known["pending"] as? String != name { fields["pending"] = known["pending"] }
          fields["pendingRemoval"] = known["pendingRemoval"]
          if let style = known["pendingStyle"] as? Fields,
            style["color"] as? String != fields["color"] as? String
              || style["icon"] as? String != fields["icon"] as? String
          {
            fields["pendingStyle"] = style
          }
        }
        if NSDictionary(dictionary: known).isEqual(to: fields) { continue }
        items[index] = fields
      } else {
        items.append(fields)
      }
      if definition { definitions = items } else { owners = items }
      changed = true
    }
    if changed {
      state["profiles"] = definitions
      state["owners"] = owners
      try store.recordProfiles(state)
    }
    return readable
  }
}

extension RegistrationStore {
  func profile(of connection: MailboxConnection, saved: SavedRegistration) throws -> String {
    let state = try ProfileState(saved.profiles)
    guard state.hasNonDefaultOwner else { return "default" }
    let record = try publishedVault().ring.identifier("mailbox", connection.receipt.account)
    guard let owner = state.owners.first(where: { $0["record"] as? String == record }),
      owner["epoch"] as? String == connection.epoch, let id = owner["profile"] as? String,
      id != "default"
    else { return "default" }
    guard let definition = state.definitions.first(where: { $0["id"] as? String == id }),
      definition["version"] != nil, definition["pendingRemoval"] == nil
    else { throw PrivateInboxError.mailboxInvalidated }
    return definition["name"] == nil ? "default" : id
  }
}

extension SessionVault {
  public func assignedProfile(_ connection: String) throws -> String {
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection), saved.accountRemoval == nil,
      let product = saved.product, product.pending != true
    else { throw RegistrationError.unavailable }
    return try store.profile(of: mailbox, saved: saved)
  }

  public func refreshProfiles() async throws {
    struct Fence: Decodable { let fenced: Bool }
    let fence: Fence = try await result(
      .mutation, "productSync:declareMailProfileCapability",
      ["capabilityVersion": 1])
    guard !fence.fenced else { throw RegistrationError.unavailable }
    var readable = true
    for prefix in ["profile.", "mailbox-profile."] {
      try await pages(prefix) { rows in
        if try !ProfileState.learn(rows, store: store) { readable = false }
      }
    }
    // A bad definition must not hide a readable owner on a later page.
    guard readable else { throw WriteFailure.changed }
  }

  public func assign(_ connection: String, to profile: String) async throws -> Bool {
    struct Reply: Decodable {
      let committed: Bool
      let payloads: [StoredPayload]
    }
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection), let epoch = mailbox.epoch
    else { throw RegistrationError.unavailable }
    // The session gate excludes mailbox commits through the end of the move.
    if let cache = store.mailCache {
      let receipt = mailbox.receipt
      let clear = try await cache.perform { cache in
        guard let text = try cache.readMailboxDocument(
          connection: connection, address: receipt.address, subject: receipt.subject,
          requireOwner: true).document else { return true }
        guard let document = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return false }
        return document["pending"] == nil || (document["pending"] as? [Any])?.isEmpty == true
      }
      guard clear, try store.saved().profiles == saved.profiles else { return false }
    }
    let state = try ProfileState(saved.profiles)
    let record = try store.publishedVault().ring.identifier("mailbox", mailbox.receipt.account)
    var writes = [[String: Any]]()
    var expected = [String: EncryptedPayload]()
    func append(_ fields: [String: Any], over current: [String: Any]?) throws {
      var value = fields
      value["version"] = (current?["version"] as? Int ?? 0) + 1
      var sealed = try store.sealProfileRecord(value)
      guard let id = sealed["payloadIdentifier"] as? String,
        let payload = sealed["encryptedPayload"]
      else { throw RegistrationError.unavailable }
      expected[id] = try JSONDecoder().decode(
        EncryptedPayload.self, from: JSONSerialization.data(withJSONObject: payload))
      sealed["expectedUpdatedAt"] = current?["updatedAt"]
      writes.append(sealed)
    }
    try append(
      ["kind": "mailbox", "record": record, "epoch": epoch, "profile": profile],
      over: state.owners.first { $0["record"] as? String == record })
    if profile != "default" {
      guard var target = state.definitions.first(where: { $0["id"] as? String == profile }),
        target["name"] != nil, target["version"] != nil, target["pendingRemoval"] == nil
      else { throw RegistrationError.unavailable }
      target["kind"] = "profile"
      try append(target, over: target)
    }
    let reply: Reply = try await write(
      "productSync:putEncryptedPayloadsAtomically",
      ["checks": [], "deletes": [], "writes": writes])
    let ids = Set(reply.payloads.map(\.payloadIdentifier))
    guard ids.count == reply.payloads.count, ids.isSubset(of: expected.keys),
      !reply.committed || ids.count == expected.count
    else { throw RegistrationError.unavailable }
    let readable = try ProfileState.learn(reply.payloads, store: store)
    return readable && reply.committed
      && reply.payloads.allSatisfy { expected[$0.payloadIdentifier] == $0.encryptedPayload }
  }
}
