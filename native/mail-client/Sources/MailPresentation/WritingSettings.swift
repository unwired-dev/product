import Foundation
import MailDomain
import MailEngine
import Observation

/// Shared by the windows of one account. A Profile's shelf never supplies another Profile.
@Observable public final class WritingSettings {
  public struct Identity: Identifiable {
    public let id: MailboxScope
    public let address: String

    public init?(_ connection: InboxConnection) {
      guard connection.canSend, let scope = connection.id else { return nil }
      id = scope
      address = connection.address
    }
  }

  public typealias Signature = (body: [Draft.Block]?, revision: Double?)
  private let read: ((MailboxScope, String) throws -> (text: String?, revision: Double?))?
  private let store: TemplateStore?
  private var samples = [MailboxScope: Signature]()
  @ObservationIgnored private var shelves = [String: Shelf]()
  private let preferences: PreferenceStore
  @ObservationIgnored private var lists = [String: ListSettings]()

  public func list(_ profile: String) -> ListSettings {
    if let value = lists[profile] { return value }
    let value = ListSettings(store: preferences, profile: profile, owner: self)
    lists[profile] = value
    return value
  }

  @ObservationIgnored private var ruleSets = [String: RuleSettings]()

  public func rules(_ profile: String) -> RuleSettings {
    if let value = ruleSets[profile] { return value }
    let value = RuleSettings(store: preferences, profile: profile)
    ruleSets[profile] = value
    return value
  }

  // The Mac Settings picker writes every Profile. Open Inbox windows keep separate reads.
  var requestedPreview: PreferenceStore.Choice?

  func refreshPreviews(except source: ListSettings) async {
    for list in lists.values where list !== source { await list.load() }
  }

  public private(set) var signatureRevision = 0
  public var exitFailure: String?

  public init(
    preferences: PreferenceStore, templates: TemplateStore,
    signature: @escaping (MailboxScope, String) throws -> (text: String?, revision: Double?)
  ) {
    self.preferences = preferences
    read = signature
    store = templates
  }

  /// Mock Mail Sessions have no registration.
  public init(sample: PreferenceStore) {
    preferences = sample
    read = nil
    store = nil
  }

  public func signature(_ identity: Identity) throws -> Signature {
    guard let read else { return samples[identity.id] ?? (nil, nil) }
    let value = try read(identity.id, identity.address)
    return (try value.text.map(Draft.signature), value.revision)
  }

  public func save(
    _ body: [Draft.Block]?, for identity: Identity, replacing revision: Double?,
    perform: (SessionCoordinator.SyncCommand) async throws -> Void
  ) async throws {
    defer { signatureRevision += 1 }
    if read != nil {
      try await perform(
        .signature(
          identity.id, address: identity.address, body: body,
          replacing: revision))
    } else {
      guard samples[identity.id]?.revision == revision else { throw SyncFailure.changed }
      samples[identity.id] = (body, (revision ?? 0) + 1)
    }
  }

  // An unsigned alias does not confirm that a primary signature is absent.
  typealias Lookup = (sender: Draft.Sender, confirmedAbsent: Bool)

  func signed(
    _ sender: Draft.Sender, in connections: [InboxConnection], pending: Bool = false,
    isAlias: (Draft.Sender) -> Bool
  ) throws -> Lookup {
    if !pending && isAlias(sender) { return (sender, false) }
    // From can gain a mailbox before the composer has a worker for it.
    guard let mailbox = connections.first(where: { $0.id?.connection.id == sender.connection })
    else { throw SyncFailure.changed }
    guard mailbox.address == sender.address else {
      // A changed primary address cannot settle an earlier failed read.
      if pending { throw SyncFailure.changed }
      return (sender, false)
    }
    guard let identity = Identity(mailbox) else { throw SyncFailure.changed }
    let body = try signature(identity).body
    return (
      Draft.Sender(connection: sender.connection, address: sender.address, signature: body),
      body == nil
    )
  }

  public func signing(
    _ draft: Draft, in connections: [InboxConnection],
    isAlias: (Draft.Sender) -> Bool = { _ in false }
  ) -> Draft {
    var copy = draft
    let sender = Draft.Sender(connection: draft.connection, address: draft.from)
    if draft.signatureEdit == .unedited {
      let resolved = try? signed(sender, in: connections, isAlias: isAlias)
      copy.signature = resolved?.sender.signature
      copy.signaturePending = resolved == nil ? true : nil
    }
    return copy
  }

  public func shelf(_ profile: String) -> Shelf {
    if let shelf = shelves[profile] { return shelf }
    let shelf = Shelf(profile: profile, store: store)
    shelves[profile] = shelf
    return shelf
  }

  public enum TemplateSave {
    case saved(Draft.Template.ID)
    case failed(Shelf.Recovery, conflict: Bool)
  }

  public func saveTemplate(
    _ original: Draft.Template, in shelf: Shelf, subject: String, body: [Draft.Block],
    removed: Bool, replacing recovery: Shelf.Recovery?, exited: () -> Bool
  ) async -> TemplateSave {
    do {
      let id = try await shelf.save(
        name: original.name, subject: subject, body: body,
        replacing: removed ? nil : original, recovering: removed ? original : nil)
      shelf.discard(recovery)
      return .saved(id)
    } catch {
      let conflict = error as? SyncFailure == .changed
      if conflict { await shelf.load() }
      let kept = shelf.keep(original, subject: subject, body: body, replacing: recovery)
      // The editor can disappear during either the write or the conflict reload.
      if exited() { exitFailure = "templates.notSavedDetail" }
      return .failed(kept, conflict: conflict)
    }
  }

  public func refresh() async {
    signatureRevision += 1
    for list in lists.values { await list.load() }
    for rules in ruleSets.values { await rules.load() }
    for shelf in shelves.values { await shelf.refresh() }
  }

  @Observable public final class Shelf {
    private let profile: String
    private let store: TemplateStore?
    public private(set) var templates = [Draft.Template]()
    public private(set) var unavailable = false
    public private(set) var loaded = false
    private var reading = 0
    // Windows share a shelf. A retry or discard consumes only the exact edit it displayed.
    public struct Recovery: Equatable {
      public let original: Draft.Template
      public let subject: String
      public let body: [Draft.Block]
    }

    public private(set) var unsaved = [Recovery]()

    /// Losing the editor is not consent to overwrite a newer template or recreate a deletion.
    public func interrupted(
      _ original: Draft.Template, subject: String, body: [Draft.Block],
      replacing previous: Recovery?, saving: Bool
    ) {
      guard !saving, subject != original.subject || body != original.body else { return }
      keep(original, subject: subject, body: body, replacing: previous)
    }

    @discardableResult
    public func keep(
      _ original: Draft.Template, subject: String, body: [Draft.Block],
      replacing previous: Recovery?
    ) -> Recovery {
      let edit = Recovery(original: previous?.original ?? original, subject: subject, body: body)
      discard(previous)
      if !unsaved.contains(edit) { unsaved.append(edit) }
      return edit
    }

    public func discard(_ edit: Recovery?) {
      if let edit { unsaved.removeAll { $0 == edit } }
    }

    fileprivate init(profile: String, store: TemplateStore?) {
      self.profile = profile
      self.store = store
    }

    public func load() async {
      reading += 1
      let request = reading
      do {
        let local = try await store?.templates(profile: profile) ?? templates
        guard request == reading else { return }
        templates = local
        loaded = true
        unavailable = false
      } catch {
        if request == reading && !Task.isCancelled { unavailable = true }
      }
    }

    public func refresh() async {
      // A refused publication keeps the local edit pending.
      try? await store?.synchronize(profile: profile)
      await load()
    }

    public func save(
      name: String, subject: String, body: [Draft.Block], replacing original: Draft.Template?,
      recovering removed: Draft.Template? = nil
    ) async throws -> Draft.Template.ID {
      let value = try Draft.Template(
        id: original?.id ?? .unique(), name: name,
        subject: subject, body: body)
      if let store {
        try await store.save(value, profile: profile, replacing: original, recovering: removed)
      } else if let original {
        guard let index = templates.firstIndex(of: original) else { throw SyncFailure.changed }
        templates[index] = value
      } else {
        templates.append(value)
      }
      await load()
      Task { await refresh() }
      return value.id
    }
  }
}
