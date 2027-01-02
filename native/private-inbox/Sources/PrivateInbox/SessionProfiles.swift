import CryptoKit
import Foundation

// Retain the maintained registration format, including fields other clients own.
private struct ProfileState {
  typealias Fields = [String: Any]
  var state: Fields
  var definitions: [Fields]
  var owners: [Fields]

  var hasNonDefaultOwner: Bool {
    let removed = Set(
      definitions.compactMap {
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

  // Once contested, a field needs an explicit choice unless the two values converge.
  static func mergeEdits(_ known: Fields, into fields: inout Fields) {
    fields["pendingRemoval"] = known["pendingRemoval"]
    let sent = known["sent"] as? Fields ?? known
    let prior = known["conflicts"] as? [String] ?? []
    var conflicts = [String]()
    var style = [String: String]()
    for key in ["name", "color", "icon"] {
      let attempted = sent[key] as? String
      let old = known["version"] == nil ? attempted : known[key] as? String
      let incoming = fields[key] as? String
      let pending =
        key == "name"
        ? (known["pending"] as? String ?? old)
        : ((known["pendingStyle"] as? Fields) ?? known)[key] as? String
      let edited =
        pending != incoming && (prior.contains(key) || pending != old || pending != attempted)
      if edited, prior.contains(key) || (incoming != old && incoming != attempted) {
        conflicts.append(key)
      }
      if key == "name" {
        if edited { fields["pending"] = pending }
      } else {
        style[key] = edited ? pending : incoming
      }
    }
    if style["color"] != fields["color"] as? String || style["icon"] != fields["icon"] as? String {
      fields["pendingStyle"] = style
    }
    if !conflicts.isEmpty { fields["conflicts"] = conflicts }
  }

  @MainActor mutating func markUnreadable(
    _ id: String, revision: Double, store: RegistrationStore
  ) throws {
    let ring = try store.publishedVault().ring
    for connection in try store.saved().connections {
      let record = try ring.identifier("mailbox", connection.receipt.account)
      guard try ring.identifier("mailbox-signature", record) == id else { continue }
      var failed = state["unreadableSignatures"] as? [Fields] ?? []
      let known = state["signatures"] as? [Fields] ?? []
      guard
        !(failed + known).contains(where: {
          $0["record"] as? String == record && ($0["updatedAt"] as? Double ?? 0) > revision
        })
      else { continue }
      failed.removeAll { $0["record"] as? String == record }
      failed.append(["record": record, "updatedAt": revision])
      state["unreadableSignatures"] = failed
    }
  }

  // Merge against the latest registration after each network wait, including CAS replies.
  @MainActor static func learn(_ rows: [StoredPayload], store: RegistrationStore) throws -> Bool {
    var current = try ProfileState(store.saved().profiles)
    return try current.merge(rows, store: store)
  }

  @MainActor private mutating func merge(_ rows: [StoredPayload], store: RegistrationStore) throws
    -> Bool
  {
    var readable = true
    var changed = false
    let values = try store.openProfileRecords(
      rows.map {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode($0))
      })
    for (row, value) in zip(rows, values) {
      guard var fields = value as? Fields else {
        if row.payloadIdentifier.hasPrefix("mailbox-signature.") {
          try markUnreadable(row.payloadIdentifier, revision: row.updatedAt, store: store)
          changed = true
          continue
        }
        // The opaque identifier cannot tell us which Profile lost its default.
        // Retain each version and revision so an older record cannot restore it.
        if row.payloadIdentifier.hasPrefix("profile-sending."),
          var defaults = state["sending"] as? [Fields]
        {
          for index in defaults.indices { defaults[index]["identity"] = nil }
          state["sending"] = defaults
          changed = true
        }
        readable = false
        continue
      }
      let kind = fields.removeValue(forKey: "kind") as? String
      let definition = kind == "profile"
      let signature = kind == "signature"
      let sending = kind == "sending"
      fields["updatedAt"] = row.updatedAt
      let key = sending ? "profile" : definition ? "id" : "record"
      guard sending || signature || Self.valid(fields, definition: definition),
        let id = fields[key] as? String, !id.isEmpty,
        let version = fields["version"] as? Int, version > 0
      else {
        readable = false
        continue
      }
      var items = definition ? definitions : owners
      if signature { items = state["signatures"] as? [Fields] ?? [] }
      if sending { items = state["sending"] as? [Fields] ?? [] }
      let index = items.firstIndex(where: { $0[key] as? String == id })
      let known = index.map { items[$0] }
      guard version >= (known?["version"] as? Int ?? 0) else {
        readable = false
        continue
      }
      if signature {
        // A replay must not make an older cached signature look current again.
        var failed = state["unreadableSignatures"] as? [Fields] ?? []
        guard row.updatedAt >= (known?["updatedAt"] as? Double ?? 0),
          !failed.contains(where: {
            $0["record"] as? String == id && ($0["updatedAt"] as? Double ?? 0) > row.updatedAt
          })
        else {
          readable = false
          continue
        }
        let count = failed.count
        failed.removeAll { $0["record"] as? String == id }
        if failed.count != count {
          state["unreadableSignatures"] = failed.isEmpty ? nil : failed
          changed = true
        }
      }
      if let index, let known {
        if definition, fields["name"] != nil {
          // A refresh of the same revision cannot settle an unanswered write.
          if known["sent"] != nil, version == known["version"] as? Int,
            row.updatedAt == known["updatedAt"] as? Double
          {
            continue
          }
          Self.mergeEdits(known, into: &fields)
        }
        if NSDictionary(dictionary: known).isEqual(to: fields) { continue }
        items[index] = fields
      } else {
        items.append(fields)
      }
      if signature {
        state["signatures"] = items
      } else if sending {
        state["sending"] = items
      } else if definition {
        definitions = items
      } else {
        owners = items
      }
      changed = true
    }
    if changed { try persist(store) }
    return readable
  }

  @MainActor mutating func persist(_ store: RegistrationStore) throws {
    state["profiles"] = definitions
    state["owners"] = owners
    try store.recordProfiles(state)
  }
}

extension SavedRegistration {
  // The Profiles removed on this or another device. One whose definition is missing is not proof.
  func removedProfiles() throws -> Set<String> {
    Set(
      try ProfileState(profiles).definitions.filter {
        $0["pendingRemoval"] != nil || ($0["version"] != nil && $0["name"] == nil)
      }.compactMap { $0["id"] as? String })
  }

  // A sending preference changes new messages, never the ownership of open mail or Drafts.
  // Neither does a Profile's name or style, so only what decides a mailbox's Profile remains.
  func accessProfiles() throws -> Data? {
    guard profiles != nil else { return nil }
    let profile = try ProfileState(profiles)
    var fields = profile.state
    fields["sending"] = nil
    fields["signatures"] = nil
    fields["unreadableSignatures"] = nil
    let owned = Set(profile.owners.compactMap { $0["profile"] as? String })
    let definitions = profile.definitions.compactMap { definition -> [String: Any]? in
      let removing = definition["pendingRemoval"] != nil
      let published = definition["version"] != nil
      let named = definition["name"] != nil
      guard let id = definition["id"] as? String,
        owned.contains(id) || removing || (published && !named)
      else { return nil }
      return ["id": id, "removing": removing, "published": published, "named": named]
    }
    fields["profiles"] = definitions.isEmpty ? nil : definitions
    if profile.owners.isEmpty { fields["owners"] = nil }
    return fields.isEmpty
      ? nil : try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
  }
}

extension RegistrationStore {
  func imapChoices(for connection: MailboxConnection, saved: SavedRegistration) throws -> [String:
    String]
  {
    struct Choices: Decodable { let folders: [MailboxFoldersRecord]? }
    guard let data = saved.profiles, let epoch = connection.epoch,
      let choices = try JSONDecoder().decode(Choices.self, from: data).folders, !choices.isEmpty
    else { return [:] }
    let record = try publishedVault().ring.identifier("mailbox", connection.receipt.account)
    let current = choices.filter { $0.record == record && $0.epoch == epoch }
    guard current.count == 1, let choice = current.first else { return [:] }
    return ["junk": choice.junk, "trash": choice.trash].compactMapValues { $0 }
  }

  /// The Mail Profile that a connection is assigned to, and the one that shows it. No Profile shows
  /// a quarantined connection, whose Profile is missing, unpublished or being removed.
  func ownership(of connection: MailboxConnection, saved: SavedRegistration) throws -> (
    assignment: String, profile: String?
  ) {
    let state = try ProfileState(saved.profiles)
    guard state.hasNonDefaultOwner else { return ("default", "default") }
    let record = try publishedVault().ring.identifier("mailbox", connection.receipt.account)
    guard let owner = state.owners.first(where: { $0["record"] as? String == record }),
      owner["epoch"] as? String == connection.epoch, let id = owner["profile"] as? String,
      id != "default"
    else { return ("default", "default") }
    guard let definition = state.definitions.first(where: { $0["id"] as? String == id }),
      definition["version"] != nil, definition["pendingRemoval"] == nil
    else { return (id, nil) }
    return definition["name"] == nil ? ("default", "default") : (id, id)
  }

  func profile(of connection: MailboxConnection, saved: SavedRegistration) throws -> String {
    guard let profile = try ownership(of: connection, saved: saved).profile else {
      throw PrivateInboxError.mailboxInvalidated
    }
    return profile
  }
}

extension SessionVault {
  /// Runs as soon as a mailbox can have another Profile, or none that this device can read.
  public func onProfilesChanged(_ work: @escaping @MainActor () -> Void) {
    store.profilesChanged = work
  }

  /// Nil while the connection is quarantined.
  public func assignedProfile(_ connection: String) throws -> String? {
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection), saved.accountRemoval == nil,
      let product = saved.product, product.pending != true
    else { throw RegistrationError.unavailable }
    return try store.ownership(of: mailbox, saved: saved).profile
  }

  /// The receiving address, also of a mailbox that waits for sign-in or cannot send.
  public func mailboxAddress(_ connection: String) throws -> String? {
    try store.saved().connection(connection)?.receipt.address
  }

  /// Throws while an older client on another Trusted Device keeps Profiles unpublished.
  public func requireProfileSupport() async throws {
    struct Fence: Decodable { let fenced: Bool }
    try beginSync()
    let fence: Fence = try await result(
      .mutation, "productSync:declareMailProfileCapability",
      ["capabilityVersion": 1])
    guard !fence.fenced else { throw WriteFailure.upgrade }
  }

  public func refreshProfiles() async throws {
    try await requireProfileSupport()
    var readable = true
    for prefix in ["profile.", "mailbox-profile.", "profile-sending."] {
      try await pages(prefix) { rows in
        if try !ProfileState.learn(rows, store: store) { readable = false }
      }
    }
    var failures = [(String, Double)]()
    try await pages("mailbox-signature.", unreadable: { failures.append(($0, $1)) }) { rows in
      _ = try ProfileState.learn(rows, store: store)
      if !failures.isEmpty {
        var current = try ProfileState(store.saved().profiles)
        for (id, revision) in failures {
          try current.markUnreadable(id, revision: revision, store: store)
        }
        try current.persist(store)
        failures.removeAll()
      }
    }
    // A bad definition must not hide a readable owner on a later page.
    guard readable else { throw WriteFailure.changed }
  }

  public func assign(_ connection: String, to profile: String) async throws -> Bool {
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection), let epoch = mailbox.epoch
    else { throw RegistrationError.unavailable }
    // The session gate excludes mailbox commits through the end of the move.
    if let cache = store.mailCache {
      let receipt = mailbox.receipt
      let clear = try await cache.perform { cache in
        guard
          let text = try cache.readMailboxDocument(
            connection: connection, address: receipt.address, subject: receipt.subject,
            requireOwner: true
          ).document
        else { return true }
        guard
          let document = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return false }
        return document["pending"] == nil || (document["pending"] as? [Any])?.isEmpty == true
      }
      guard clear, try store.saved().profiles == saved.profiles else { return false }
    }
    let state = try ProfileState(saved.profiles)
    let record = try store.publishedVault().ring.identifier("mailbox", mailbox.receipt.account)
    var records: [(ProfileState.Fields, ProfileState.Fields?)] = []
    records.append(
      (
        ["kind": "mailbox", "record": record, "epoch": epoch, "profile": profile],
        state.owners.first { $0["record"] as? String == record }
      ))
    if profile != "default" {
      guard var target = state.definitions.first(where: { $0["id"] as? String == profile }),
        target["name"] != nil, target["version"] != nil, target["pendingRemoval"] == nil
      else { throw RegistrationError.unavailable }
      target["kind"] = "profile"
      records.append((target, target))
    }
    return try await commitProfiles(records)
  }

  // Include the sealed identity's record and epoch even when its mailbox is absent locally.
  public func senderRevisions(account: String) throws -> [String: String] {
    let state = try profileState(account)
    var result = [String: String]()
    for fields in state.state["sending"] as? [ProfileState.Fields] ?? [] {
      guard let profile = fields["profile"] as? String, result[profile] == nil else {
        throw WriteFailure.changed
      }
      let bytes = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
      result[profile] = Data(SHA256.hash(data: bytes)).base64EncodedString()
    }
    return result
  }

  public func chooseSender(
    _ connection: String, account: String, profile: String, epoch: String,
    generation: String, address: String, descriptorRevision: Double, replacing: String?
  ) async throws {
    let access = try drafts(account: account)
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection),
      try store.profile(of: mailbox, saved: saved) == profile,
      let sender = try access.sender(connection), sender.epoch == epoch,
      sender.generation == generation,
      sender.address == address, sender.verified, !sender.refused
    else { throw WriteFailure.changed }
    guard try senderRevisions(account: account)[profile] == replacing else {
      throw WriteFailure.changed
    }
    let previous = try access.defaultSenders()[profile]
    if previous?.connection == connection, previous?.address == address { return }
    let state = try ProfileState(saved.profiles)
    let current = (state.state["sending"] as? [ProfileState.Fields])?.first {
      $0["profile"] as? String == profile
    }
    let ring = try store.publishedVault().ring
    let record = try ring.identifier("mailbox", mailbox.receipt.account)
    let owner = state.owners.first { $0["record"] as? String == record }
    var ownership: ProfileState.Fields = [
      "payloadIdentifier": try ring.identifier("mailbox-profile", record)
    ]
    // Omitting expectedUpdatedAt checks that no assignment has appeared since refresh.
    ownership["expectedUpdatedAt"] = owner?["updatedAt"]
    var checks: [ProfileState.Fields] = [
      ["payloadIdentifier": record, "expectedUpdatedAt": descriptorRevision], ownership,
    ]
    if let assigned = owner?["profile"] as? String, assigned != "default",
      owner?["epoch"] as? String == epoch
    {
      guard
        let revision = state.definitions.first(where: { $0["id"] as? String == assigned })?[
          "updatedAt"]
      else { throw WriteFailure.changed }
      checks.append([
        "payloadIdentifier": try ring.identifier("profile", assigned),
        "expectedUpdatedAt": revision,
      ])
    }
    let choice: ProfileState.Fields = [
      "kind": "sending", "profile": profile,
      "identity": ["record": record, "epoch": epoch, "address": address],
    ]
    guard try await commitProfiles([(choice, current)], checks: checks) else {
      throw WriteFailure.changed
    }
  }

  public func signature(
    _ connection: String, account: String, epoch: String, generation: String, address: String
  ) throws -> (text: String?, revision: Double?) {
    let state = try profileState(account).state
    guard let mailbox = try store.saved().connection(connection),
      let sender = try drafts(account: account).sender(connection), sender.epoch == epoch,
      sender.generation == generation, sender.address == address
    else { throw WriteFailure.changed }
    let record = try store.publishedVault().ring.identifier("mailbox", mailbox.receipt.account)
    let known = (state["signatures"] as? [ProfileState.Fields])?.first {
      $0["record"] as? String == record
    }
    let matches = known?["epoch"] as? String == epoch && known?["address"] as? String == address
    let revision = known?["updatedAt"] as? Double
    if let failed = (state["unreadableSignatures"] as? [ProfileState.Fields])?.first(where: {
      $0["record"] as? String == record
    }), matches || revision != failed["updatedAt"] as? Double {
      throw WriteFailure.changed
    }
    return (matches ? known?["signature"] as? String : nil, revision)
  }

  public func chooseSignature(
    _ connection: String, account: String, epoch: String, generation: String, address: String,
    text: String?, replacing revision: Double?, descriptorRevision: Double
  ) async throws {
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection),
      try signature(
        connection, account: account, epoch: epoch, generation: generation,
        address: address
      ).revision == revision
    else { throw WriteFailure.changed }
    let record = try store.publishedVault().ring.identifier("mailbox", mailbox.receipt.account)
    let state = try ProfileState(saved.profiles)
    let current = (state.state["signatures"] as? [ProfileState.Fields])?.first {
      $0["record"] as? String == record
    }
    var value: ProfileState.Fields = [
      "kind": "signature", "record": record, "epoch": epoch, "address": address,
    ]
    value["signature"] = text
    guard
      try await commitProfiles(
        [(value, current)],
        checks: [
          ["payloadIdentifier": record, "expectedUpdatedAt": descriptorRevision]
        ])
    else { throw WriteFailure.changed }
  }

  private func commitProfiles(
    _ records: [(ProfileState.Fields, ProfileState.Fields?)],
    checks: [ProfileState.Fields] = []
  ) async throws -> Bool {
    struct Reply: Decodable {
      let committed: Bool
      let payloads: [StoredPayload]
    }
    var writes = [[String: Any]]()
    var expected = [String: EncryptedPayload]()
    for (fields, current) in records {
      var value = fields
      let previous = current?["version"] as? Int ?? 0
      guard previous < Int.max else { throw WriteFailure.changed }
      value["version"] = previous + 1
      var sealed = try store.sealProfileRecord(value)
      guard let id = sealed["payloadIdentifier"] as? String,
        let payload = sealed["encryptedPayload"]
      else { throw RegistrationError.unavailable }
      expected[id] = try JSONDecoder().decode(
        EncryptedPayload.self, from: JSONSerialization.data(withJSONObject: payload))
      sealed["expectedUpdatedAt"] = current?["updatedAt"]
      writes.append(sealed)
    }
    let reply: Reply = try await write(
      "productSync:putEncryptedPayloadsAtomically",
      ["checks": checks, "deletes": [], "writes": writes])
    // A conflict also returns the checked mailbox descriptor. Only the normal
    // refresh path can open the mixed record types and adopt a new owner.
    if !reply.committed && !checks.isEmpty { return false }
    let ids = Set(reply.payloads.map(\.payloadIdentifier))
    guard ids.count == reply.payloads.count, ids.isSubset(of: expected.keys),
      !reply.committed || ids.count == expected.count
    else { throw RegistrationError.unavailable }
    let readable = try ProfileState.learn(reply.payloads, store: store)
    return readable && reply.committed
      && reply.payloads.allSatisfy { expected[$0.payloadIdentifier] == $0.encryptedPayload }
  }
}

extension SessionVault {
  private func profileState(_ account: String) throws -> ProfileState {
    let saved = try store.saved()
    guard saved.product?.productAccountId == account, saved.product?.pending != true,
      saved.accountRemoval == nil
    else { throw RegistrationError.unavailable }
    return try ProfileState(saved.profiles)
  }

  public func profiles(account: String) throws -> [(
    String, String, String?, String?, Bool, [String: String]?
  )] {
    try profileState(account).definitions.compactMap { fields in
      guard let id = fields["id"] as? String, fields["pendingRemoval"] == nil,
        let name = (fields["pending"] ?? fields["name"]) as? String
      else { return nil }
      let style = fields["pendingStyle"] as? ProfileState.Fields ?? fields
      // An empty value means that the other device cleared the field.
      let competing = (fields["conflicts"] as? [String]).map { conflicts in
        Dictionary(uniqueKeysWithValues: conflicts.map { ($0, fields[$0] as? String ?? "") })
      }
      return (
        id, name, style["color"] as? String, style["icon"] as? String,
        fields["pending"] != nil || fields["pendingStyle"] != nil || fields["sent"] != nil,
        competing
      )
    }
  }

  /// Conflicts stay open except in the fields that `settling` names, which keep the given value.
  public func editProfile(
    account: String, id: String, name: String, color: String?, icon: String?,
    creating: Bool, settling: Set<String> = []
  ) throws {
    var state = try profileState(account)
    let index = state.definitions.firstIndex { $0["id"] as? String == id }
    guard creating == (index == nil), id != "default", id != "unavailable", !id.isEmpty,
      id.count <= 200, !name.isEmpty, color != "", icon != ""
    else { throw WriteFailure.changed }
    var fields = index.map { state.definitions[$0] } ?? ["id": id]
    guard fields["pendingRemoval"] == nil, fields["version"] == nil || fields["name"] != nil
    else { throw WriteFailure.changed }
    let open = (fields["conflicts"] as? [String] ?? []).filter { !settling.contains($0) }
    fields["conflicts"] = open.isEmpty ? nil : open
    fields["pending"] = fields["name"] as? String == name ? nil : name
    if fields["version"] == nil {
      fields["pendingStyle"] = nil
      fields["color"] = color
      fields["icon"] = icon
    } else {
      let same = fields["color"] as? String == color && fields["icon"] as? String == icon
      fields["pendingStyle"] = same ? nil : ["color": color, "icon": icon].compactMapValues { $0 }
    }
    if let index { state.definitions[index] = fields } else { state.definitions.append(fields) }
    state.state["profiles"] = state.definitions
    state.state["owners"] = state.owners
    try store.recordProfiles(state.state)
  }

  public func publishProfiles() async throws {
    guard let account = try store.saved().product?.productAccountId else {
      throw RegistrationError.unavailable
    }
    do {
      try await checkRevocation()
      try beginSync()
      try await refreshProfiles()
      try await publishEdits()
    } catch {
      try await store.draftSyncFailure(owner: account, error: error)
    }
  }

  private func publishEdits() async throws {
    // Settle an unanswered write before publishing any subsequent edits. Even
    // a failed conditional write can deliver the original commit to mergeEdits.
    for fields in try ProfileState(store.saved().profiles).definitions {
      guard fields["pendingRemoval"] == nil, let sent = fields["sent"] as? ProfileState.Fields
      else { continue }
      guard try await commitProfiles([(sent, fields)]) else { throw WriteFailure.changed }
    }
    for (index, fields) in try ProfileState(store.saved().profiles).definitions.enumerated() {
      guard fields["pendingRemoval"] == nil,
        fields["pending"] != nil || fields["pendingStyle"] != nil
      else { continue }
      let style = fields["pendingStyle"] as? ProfileState.Fields ?? fields
      var definition: ProfileState.Fields = ["kind": "profile"]
      definition["id"] = fields["id"]
      definition["name"] = fields["pending"] ?? fields["name"]
      definition["color"] = style["color"]
      definition["icon"] = style["icon"]
      // Publish independent edits, leaving each contested field at the server value.
      if let conflicts = fields["conflicts"] as? [String] {
        for key in conflicts { definition[key] = fields[key] }
        if ["name", "color", "icon"].allSatisfy({
          definition[$0] as? String == fields[$0] as? String
        }) {
          continue
        }
      }
      // Remember the outgoing values even if a later edit returns to the saved value.
      var current = try ProfileState(store.saved().profiles)
      guard current.definitions.indices.contains(index),
        NSDictionary(dictionary: fields).isEqual(to: current.definitions[index])
      else { throw WriteFailure.changed }
      current.definitions[index]["sent"] = definition
      current.state["profiles"] = current.definitions
      try store.recordProfiles(current.state)
      guard try await commitProfiles([(definition, fields)]) else { throw WriteFailure.changed }
    }
  }

  public func badges(profile: String) -> Bool {
    let key = store.profileNotificationKey
    return !(UserDefaults.standard.stringArray(forKey: key) ?? []).contains(profile)
  }

  public func setBadges(_ enabled: Bool, profile: String) {
    let key = store.profileNotificationKey
    var off = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    if enabled { off.remove(profile) } else { off.insert(profile) }
    UserDefaults.standard.set(Array(off), forKey: key)
  }
}
