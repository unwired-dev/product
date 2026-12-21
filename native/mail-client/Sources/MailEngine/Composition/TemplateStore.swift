import Foundation
import MailDomain

// The v1 item shared with mail-templates.ts. Pending is derived, never written.
struct StoredTemplate: Codable, Equatable, Sendable {
  var id: Draft.Template.ID
  let profile, name, subject: String
  let body: [Draft.Block]
  let to, cc, bcc: [Draft.Recipient]?
  var conflict: Bool?

  func conflictCopy(used: inout Set<String>) throws -> Self {
    typealias ID = Draft.Template.ID
    let root = id.rawValue.replacing(#/-conflict-[0-9]+$/#, with: "")
    let prefix = String(decoding: root.utf16.prefix(100), as: UTF16.self)
    var suffix = 1
    while used.contains("\(prefix)-conflict-\(suffix)") { suffix += 1 }
    let copy = "\(prefix)-conflict-\(suffix)"
    guard let copyID = ID(rawValue: copy) else { throw DraftFailure.invalid }
    used.insert(copy)
    var local = self
    local.id = copyID
    local.conflict = true
    return local
  }

  func value(account: String, pending: Bool) throws -> Draft.Template {
    guard !profile.isEmpty, conflict != false,
      [to, cc, bcc].allSatisfy({ field in
        field?.allSatisfy { $0.name != "" && IMAPForm.sendable($0.address) } != false
      })
    else { throw DraftFailure.invalid }
    var value = try Draft.Template(
      id: id, name: name, subject: subject, body: body, pending: pending, conflict: conflict == true
    )
    value.source = self
    value.account = account
    return value
  }
}

private struct TemplateDocument: Codable, Equatable {
  typealias ID = Draft.Template.ID

  struct Sent: Codable, Equatable {
    let id: ID
    let version: Int
    let write: String
  }

  // Both the sealed payload and the local base must encode a removal as explicit null.
  struct Payload: Codable, Equatable {
    let template: StoredTemplate?
    let write: String

    func encode(to encoder: Encoder) throws {
      var fields = encoder.container(keyedBy: CodingKeys.self)
      try fields.encode(template, forKey: .template)
      try fields.encode(write, forKey: .write)
    }
  }

  struct Base: Codable, Equatable {
    let id: ID
    let version: Int
    let updatedAt: Double
    let template: StoredTemplate?
    let write: String

    func encode(to encoder: Encoder) throws {
      var fields = encoder.container(keyedBy: CodingKeys.self)
      try fields.encode(id, forKey: .id)
      try fields.encode(version, forKey: .version)
      try fields.encode(updatedAt, forKey: .updatedAt)
      try fields.encode(template, forKey: .template)
      try fields.encode(write, forKey: .write)
    }

    func validate(account: String) throws {
      guard version > 0, version < Int.max, updatedAt.isFinite, !write.isEmpty,
        template == nil || template?.id == id
      else { throw DraftFailure.invalid }
      _ = try template?.value(account: account, pending: false)
    }
  }

  var templates: [StoredTemplate] = []
  var synced: [Base]?
  var sent: [Sent]?

  static func open(_ text: String?, account: String) throws -> Self {
    guard let text else { return Self() }
    let document = try decodeDraftValue(Self.self, Data(text.utf8))
    let bases = document.synced ?? []
    guard Set(document.templates.map(\.id)).count == document.templates.count,
      Set(bases.map(\.id)).count == bases.count,
      (document.sent ?? []).allSatisfy({
        $0.version > 0 && $0.version < Int.max && !$0.write.isEmpty
      })
    else { throw DraftFailure.invalid }
    for item in document.templates {
      _ = try item.value(account: account, pending: false)
      if let previous = document.base(item.id)?.template, previous.profile != item.profile {
        throw DraftFailure.invalid
      }
    }
    for base in bases { try base.validate(account: account) }
    return document
  }

  func base(_ id: ID) -> Base? { synced?.first { $0.id == id } }

  mutating func settle(_ record: Base) {
    synced = (synced ?? []).filter { $0.id != record.id } + [record]
    sent?.removeAll { $0.id == record.id && $0.version <= record.version }
  }

  // Each id belongs to just one Profile. A tombstone has no Profile of its own.
  mutating func merge(_ pull: TemplatePull, account: String, profile: String) throws -> [ID] {
    var skipped = Set(pull.unreadable)
    let rows = Dictionary(grouping: pull.records, by: \.id)
    var used = Set(rows.keys).union(skipped)
    used.formUnion(templates.map { $0.id.rawValue })
    used.formUnion((synced ?? []).map { $0.id.rawValue })
    for row in pull.records where !skipped.contains(row.id) {
      guard let id = ID(rawValue: row.id), rows[row.id]?.count == 1, let content = row.content,
        let payload = try? decodeDraftValue(Payload.self, Data(content.utf8))
      else {
        skipped.insert(row.id)
        continue
      }
      let record = Base(
        id: id, version: row.version, updatedAt: row.updatedAt, template: payload.template,
        write: payload.write)
      let prior = base(id)
      let index = templates.firstIndex { $0.id == id }
      let local = index.map { templates[$0] }
      let remote = payload.template
      let owners = [local, prior?.template, remote].compactMap { $0?.profile }
      guard (try? record.validate(account: account)) != nil, owners.allSatisfy({ $0 == profile }),
        row.version > (prior?.version ?? 0)
      else {
        if record != prior { skipped.insert(row.id) }
        continue
      }
      let own = sent?.contains {
        $0.id == id && $0.write == payload.write && $0.version == row.version
      }
      settle(record)
      if own == true { continue }
      if let index, let local {
        if local != prior?.template {
          // A pending edit survives removal. A competing edit keeps the original id.
          guard let remote, remote != local else { continue }
          templates.append(try local.conflictCopy(used: &used))
        }
        if let remote { templates[index] = remote } else { templates.remove(at: index) }
      } else if let remote {
        templates.append(remote)
      }
    }
    let live = templates.filter { $0.profile == profile && $0 != base($0.id)?.template }
    let removed = (synced ?? []).filter { record in
      record.template?.profile == profile && !templates.contains { $0.id == record.id }
    }
    return (live.map(\.id) + removed.map(\.id)).filter {
      !skipped.contains($0.rawValue) && $0.rawValue.utf16.count <= 200
    }
  }
}

@MainActor public struct TemplateStore {
  private let vault: any TemplateOperations
  private let account: String

  public init(_ vault: any TemplateOperations, account: MailboxScope.Account) {
    self.vault = vault
    self.account = account.id
  }

  public func templates(profile: String) async throws -> [Draft.Template] {
    let access = try vault.templateAccess(account: account, profile: profile)
    let document = try TemplateDocument.open(try await access.read().document, account: account)
    return try document.templates.filter { $0.profile == profile }.map {
      try $0.value(account: account, pending: $0 != document.base($0.id)?.template)
    }
  }

  public func save(
    _ template: Draft.Template, profile: String, replacing original: Draft.Template?,
    recovering removed: Draft.Template? = nil
  )
    async throws
  {
    guard template.id.rawValue.utf16.count <= 200, !profile.isEmpty else {
      throw DraftFailure.invalid
    }
    if let source = template.source, template.account != account || source.profile != profile {
      throw SyncFailure.changed
    }
    let access = try vault.templateAccess(account: account, profile: profile)
    try await update(access) { document in
      let index = document.templates.firstIndex { $0.id == template.id }
      let current = index.map { document.templates[$0] }
      if let original {
        guard original.account == account, original.source?.profile == profile,
          original.source == current
        else { throw SyncFailure.changed }
      } else if current != nil || document.base(template.id) != nil {
        throw SyncFailure.changed
      }
      if let removed {
        guard original == nil, removed.account == account, removed.source?.profile == profile,
          !document.templates.contains(where: { $0.id == removed.id }),
          document.base(removed.id)?.template == nil
        else { throw SyncFailure.changed }
      }
      let recipients = current ?? removed?.source
      let stored = StoredTemplate(
        id: template.id, profile: profile, name: template.name, subject: template.subject,
        body: template.body, to: recipients?.to, cc: recipients?.cc, bcc: recipients?.bcc,
        conflict: current?.conflict)
      if let index { document.templates[index] = stored } else { document.templates.append(stored) }
    }
  }

  private func update<T>(
    _ access: any TemplateAccess, _ change: (inout TemplateDocument) throws -> T
  ) async throws -> T {
    let local = try await access.read()
    let current = try TemplateDocument.open(local.document, account: account)
    var next = current
    let result = try change(&next)
    if current != next {
      try Task.checkCancellation()
      try await access.commit(
        String(decoding: JSONEncoder().encode(next), as: UTF8.self), expected: local.revision)
    }
    return result
  }

  public func synchronize(profile: String) async throws {
    let access = try vault.templateAccess(account: account, profile: profile)
    for _ in 0..<5 {
      try Task.checkCancellation()
      do {
        let local = try TemplateDocument.open(try await access.read().document, account: account)
        let known = Set(local.templates.map(\.id) + (local.synced ?? []).map(\.id))
        let pull = try await access.pull(known: known.map(\.rawValue))
        let changes = try await update(access) {
          try $0.merge(pull, account: account, profile: profile)
        }
        for id in changes {
          try Task.checkCancellation()
          try await publish(id, profile: profile, access: access)
        }
        return
      } catch SyncFailure.changed { continue }
    }
    throw SyncFailure.changed
  }

  private func publish(_ id: Draft.Template.ID, profile: String, access: any TemplateAccess)
    async throws
  {
    // Remember each attempt before transport. A later pull can recognize a lost reply even
    // when the person has edited the template again.
    let intent = try await update(access) { document -> (TemplateDocument.Payload, Int, Double?)? in
      let item = document.templates.first { $0.id == id }
      let base = document.base(id)
      guard (item ?? base?.template)?.profile == profile, item != base?.template
      else { return nil }
      let sent = document.sent ?? []
      let highest = sent.filter { $0.id == id }.map(\.version).max() ?? 0
      let version = max(highest, base?.version ?? 0) + 1
      guard version < Int.max else { throw DraftFailure.invalid }
      let write = UUID().uuidString.lowercased()
      document.sent = sent + [.init(id: id, version: version, write: write)]
      return (.init(template: item, write: write), version, base?.updatedAt)
    }
    guard let (payload, version, expected) = intent else { return }
    let content = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
    guard
      let at = try await access.push(
        id: id.rawValue, version: version, content: content, expected: expected)
    else { throw SyncFailure.changed }
    try await update(access) { document in
      guard (document.base(id)?.version ?? 0) < version else { return }
      document.settle(
        .init(
          id: id, version: version, updatedAt: at, template: payload.template, write: payload.write)
      )
    }
  }
}
