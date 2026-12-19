import AppleAdapters
import Foundation
import MailDomain
import MailEngine
import MailPresentation
import Observation

@MainActor @Observable final class MacRuntime {
  static let shared = MacRuntime()
  private init() {}
  private(set) var mail: MacMail?

  #if PILOT_TESTING
    @ObservationIgnored private var bootstrap: Task<Void, Never>?
  #endif

  func start() {
    #if PILOT_TESTING
      guard bootstrap == nil else { return }
      bootstrap = Task {
        do {
          let connections = try await pilotConnections().filter { $0.workers.count == 1 }
          let workers = connections.flatMap(\.workers)
          let scopes = workers.map(\.scope)
          let draftScopes = MacInboxFixture.draftScopes(for: scopes)
          let storage = try MacPilotDrafts(
            mailboxes: zip(workers, connections).map { ($0.scope, $1.address) },
            draftScopes: draftScopes)
          // Synthetic mail has no Private Sync service. Its local Drafts are the source of truth.
          let repository = DraftRepository(storage, automaticSync: false)
          let delivery = ProcessInfo.processInfo.environment["UNWIRED_MAC_DESIGN"] == "delivery"
          if delivery, try await storage.read().document == nil {
            for draft in MacInboxFixture.drafts {
              _ = try await repository.create(draft, profile: "personal")
            }
            for draft in try await MacInboxFixture.outbox(storage) {
              let saved = try await repository.create(draft, profile: "personal")
              _ = try await repository.outbox().admit(saved, profile: "personal")
            }
          } else if MacInboxFixture.seedsDrafts(for: scopes),
            try await storage.read().document == nil
          {
            let sender = Draft.Sender(
              connection: "personal", address: MacInboxFixture.personal.address)
            for subject in ["Saturday dinner", "Photos from the wedding"] {
              var draft = sender.message()
              draft.subject = subject
              _ = try await repository.create(draft, profile: "personal")
            }
          }
          let refresh = RefreshCoordinator(
            outbox: try repository.outbox(), workers: workers,
            hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in },
            reminders: { delivery ? MacInboxFixture.reminders(profile: $0) : [:] },
            notificationsAllowed: { !delivery })
          guard await refresh.resumeDelivery(foreground: true), !Task.isCancelled else {
            refresh.retire()
            throw MailboxFailure.unavailable
          }
          let profiles = Set(draftScopes.map { $0.profile ?? "personal" })
          let identities = zip(workers, connections).map { worker, connection in
            MacIdentity(
              profile: worker.scope.profile ?? "personal", id: worker.scope.connection.id,
              address: connection.address, available: true, chosen: false)
          }
          let created = MacMail(
            refresh: refresh, connections: connections, identities: identities,
            profiles: samples(
              profiles,
              // The frames' Work account waits for sign-in, which the synthetic Gmail cannot.
              accounts: MacInboxFixture.seedsDrafts(for: scopes)
                ? [
                  .init(profile: "personal", provider: "mailProviders.gmail", needsSignIn: false),
                  .init(
                    profile: "personal", provider: "imap.providers.icloud", needsSignIn: false),
                  .init(
                    profile: "work", provider: "mailProviders.microsoft-graph", needsSignIn: true),
                ]
                : workers.map {
                  .init(
                    profile: $0.scope.profile ?? "personal",
                    provider: "mailProviders." + $0.provider,
                    needsSignIn: false)
                }),
            startupProfile: "personal", places: storage.places, collections: storage)
          // The populated frames show two Saved Searches in Personal.
          if MacInboxFixture.seedsDrafts(for: scopes), let saved = created.collections["personal"],
            (try? await saved.searches())?.isEmpty == true
          {
            for (name, query) in [("Flights", "flights"), ("From Mum", "from:mum")] {
              try? await saved.save(name: name, query: query, view: .inboxes)
            }
          }
          // They also pin Mum's Sunday lunch.
          if MacInboxFixture.seedsDrafts(for: scopes), let pins = try? await storage.open(.pins),
            pins.document == nil
          {
            let at = Int(Date.now.timeIntervalSince1970 * 1000)
            _ = try? await storage.save(
              .pins,
              document: #"{"pins":[{"connection":"personal","thread":"m4","pinnedAt":\#(at)}]}"#,
              expected: pins.revision)
          }
          guard !Task.isCancelled else {
            refresh.retire()
            return
          }
          mail = created
        } catch {
          if !Task.isCancelled { bootstrap = nil }
        }
      }
    #elseif REGISTRATION
      let session = ApplicationSession.shared
      session.refreshChanged = { [weak self] in self?.update() }
      session.activate()
    #endif
  }

  func stop() {
    #if PILOT_TESTING
      bootstrap?.cancel()
      bootstrap = nil
      mail?.refresh.retire()
    #elseif REGISTRATION
      let session = ApplicationSession.shared
      session.refreshChanged = nil
      session.suspend(locked: true)
    #endif
    mail = nil
  }

  #if PILOT_TESTING
    private func samples(_ ids: Set<String>, accounts: [MacProfiles.Account]) -> MacProfiles {
      let all: [ProfileDetails] = [
        ("personal", "Personal", nil, "person", false, nil),
        ("work", "Work", nil, "laptop", false, nil),
      ]
      // The pilot has no Profile document, so its edits last until it quits.
      return MacProfiles(
        all.filter { ids.contains($0.id) }, accounts: accounts, catalog: UnwiredMac.shared.catalog
      ) { [weak self] original, edited, _ in
        guard let profiles = self?.mail?.profiles else { throw SyncFailure.changed }
        var list = profiles.list
        if let index = list.firstIndex(where: { $0.id == original?.id }) {
          list[index] = edited
        } else {
          list.append(
            (UUID().uuidString, edited.name, edited.color, edited.icon, false, nil))
        }
        self?.mail?.adopt(list, accounts: accounts)
      }
    }
  #endif

  #if REGISTRATION
    private func update() {
      let session = ApplicationSession.shared
      do {
        guard let refresh = session.refresh, let adapter = session.adapter,
          case .account(let current) = try adapter.state(), !current.pendingDevice,
          refresh.matches(
            account: current.account, scopes: try session.stores(current, adapter).map(\.scope))
        else {
          replaceMail(nil)
          // A locked account keeps the text for its next runtime. A signed-out one does not.
          switch try? session.adapter?.state() {
          case .account, nil: break
          default: unsaved = []
          }
          return
        }
        // A failed Draft publication stays local until a later activation or reconnect.
        Task { try? await refresh.drafts.synchronize() }
        // Activation and reconnect both publish the refreshed session, including when workers are reused.
        let account = current.account
        let list: [ProfileDetails] =
          [("default", "", nil, nil, false, nil)] + (try adapter.profiles(account: account.id))
        let identities = try? adapter.macWindows(account: account).identities
        // Accounts that wait for sign-in have no worker.
        let accounts = try current.mailboxes.map { mailbox in
          let address = identities?.first { $0.id == mailbox.id }?.address
          return MacProfiles.Account(
            profile: try adapter.assignedProfile(mailbox.id),
            provider: ApplicationSession.providerKey(mailbox, address: address ?? ""),
            needsSignIn: mailbox.access == .authorizationRequired)
        }
        if let mail, mail.refresh === refresh, mail.assistance === session.assistance {
          // A new Default Sending Identity keeps the workers, windows and Drafts. When it
          // cannot be read, drop only the default, because it may have been withdrawn.
          mail.identities =
            identities
            ?? mail.identities.map {
              MacIdentity(
                profile: $0.profile, id: $0.id, address: $0.address, available: $0.available,
                chosen: false)
            }
          for window in UnwiredMac.shared.inboxes where window.mail === mail {
            guard let inbox = window.inbox else { continue }
            inbox.defaultSender = mail.defaultSender(inbox.profile)
          }
          mail.adopt(list, accounts: accounts)
          mail.synchronizeCollections()
          return
        }
        let windows = try adapter.macWindows(account: account)
        let profiles = MacProfiles(list, accounts: accounts, catalog: UnwiredMac.shared.catalog) {
          [weak self] in
          try await self?.save($0, $1, settling: $2, account: account, in: adapter)
        }
        let connections = try refresh.workers.map { worker in
          guard let profile = worker.scope.profile, profiles[profile] != nil else {
            throw MailboxFailure.invalidated
          }
          return InboxConnection(
            address: try windows.address(worker.scope), worker: worker,
            assistance: session.assistance,
            readOnOpen: ReadOnOpen(PreferenceStore(adapter, account: account))
          ) {
            session.activate()
          }
        }
        // Drafts from removed mailboxes still belong to the Default Profile.
        replaceMail(
          MacMail(
            refresh: refresh, connections: connections, identities: windows.identities,
            profiles: profiles, startupProfile: "default",
            places: windows.places,
            collections: try adapter.collections(account: account), assistance: session.assistance))
        refresh.drafts.adopt(unsaved)
        unsaved = []
        mail?.synchronizeCollections()
      } catch { replaceMail(nil) }
    }

    private func save(
      _ original: ProfileDetails?, _ edited: ProfileDetails, settling: Set<String>,
      account: MailboxScope.Account, in adapter: AppleSession
    ) async throws {
      let session = ApplicationSession.shared
      // A refused edit also needs the current Profiles, so that trying again can succeed.
      defer {
        // Quitting during an edit keeps its mail closed.
        if session.active {
          update()
          // Publishing can show that another device moved a mailbox, which needs a new runtime.
          if mail == nil { session.reactivate() }
        }
      }
      let store = PreferenceStore(adapter, account: account)
      try await store.saveProfile(
        editing: original, name: edited.name, color: edited.color, icon: edited.icon,
        settling: settling)
      if session.active { update() }
      // An edit that cannot publish stays saved. The next activation publishes it.
      do { try await store.publishProfiles() } catch { session.reporting.record(error) }
    }

    /// Text from composers that a registration change closed. Removing a mailbox leaves no
    /// runtime for a while, so it waits here for the account's next repository.
    @ObservationIgnored private var unsaved = [UnsavedDraft]()

    private func replaceMail(_ next: MacMail?) {
      unsaved += UnwiredMac.shared.windows.compactMap { $0.composer?.retire() }
      mail = next
    }
  #endif
}

@MainActor @Observable final class MacMail {
  private(set) var version = 0
  enum Recovery { case idle, checking, pending }
  var recovery = Recovery.idle
  private(set) var collections = [String: MailCollections]()
  private let collectionOperations: any CollectionOperations
  #if PILOT_TESTING
    let loadedAt = Date.now
  #endif
  let refresh: RefreshCoordinator
  fileprivate let assistance: AssistanceSettings?
  let connections: [InboxConnection]
  fileprivate(set) var identities: [MacIdentity]
  let profiles: MacProfiles
  private let fallback: String
  private var startupKey: String {
    "dev.unwired.preference.startup-profile:" + refresh.accountID
  }
  var startupProfile: String {
    get {
      guard let id = UserDefaults.standard.string(forKey: startupKey), profiles[id] != nil else {
        return fallback
      }
      return id
    }
    set {
      guard profiles[newValue] != nil else { return }
      UserDefaults.standard.set(newValue, forKey: startupKey)
    }
  }
  private let places: MacWindowPlaces

  fileprivate init(
    refresh: RefreshCoordinator, connections: [InboxConnection], identities: [MacIdentity],
    profiles: MacProfiles,
    startupProfile: String, places: MacWindowPlaces, collections: any CollectionOperations,
    assistance: AssistanceSettings? = nil
  ) {
    collectionOperations = collections
    self.refresh = refresh
    self.connections = connections
    self.identities = identities
    self.profiles = profiles
    fallback = startupProfile
    self.places = places
    self.assistance = assistance
    refresh.outgoingChanged = { [weak self] in self?.version += 1 }
    openCollections()
  }

  private func openCollections() {
    for profile in profiles.list where collections[profile.id] == nil {
      collections[profile.id] = MailCollections(
        collectionOperations, profile: profile.id, workers: refresh.workers)
    }
  }

  fileprivate func adopt(_ list: [ProfileDetails], accounts: [MacProfiles.Account]) {
    profiles.update(list, accounts: accounts)
    openCollections()
  }

  func defaultSender(_ profile: String) -> MailboxScope.Connection.ID? {
    identities.first { $0.profile == profile && $0.chosen }?.id
  }

  func profile(_ connection: InboxConnection) -> String {
    connection.workers.first?.scope.profile ?? "personal"
  }

  func pinsChanged() {
    version += 1
    #if REGISTRATION
      synchronizeCollections()
    #endif
  }

  #if REGISTRATION
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var syncAgain = false

    // Serialize passes across Profiles because they share one encrypted collection document.
    func synchronizeCollections() {
      guard !syncing else { syncAgain = true; return }
      syncing = true
      Task {
        defer { syncing = false }
        repeat {
          syncAgain = false
          for collection in collections.values {
            guard MacRuntime.shared.mail === self else { return }
            // Offline edits stay committed for the next activation or reconnect.
            try? await collection.synchronize()
          }
          version += 1
        } while syncAgain
      }
    }
  #endif

  enum DraftSource {
    case new(MailboxScope.Connection.ID)
    case response(Draft)
    case existing(Draft, restoring: Bool = false)
  }

  func composer(
    _ source: DraftSource, profile owner: String, window: Bool,
    expand: ((DraftRevision) async throws -> Void)?
  ) async throws -> ComposerModel {
    guard MacRuntime.shared.mail === self, profiles[owner] != nil else { throw DraftFailure.stale }
    let senders = identities.filter { $0.profile == owner && $0.available }.map {
      Draft.Sender(connection: $0.id, address: $0.address)
    }
    let draft: Draft
    let restoring: Bool
    switch source {
    case .existing(let saved, let recover):
      // The repository checks Profile ownership even after the From mailbox is removed.
      draft = saved
      restoring = recover
    case .response(let response):
      guard
        senders.contains(where: {
          $0.connection == response.connection && $0.address == response.from
        })
      else { throw DraftFailure.unavailable }
      draft = try await refresh.drafts.create(response, profile: owner).draft
      restoring = false
    case .new(let connection):
      guard let identity = identities.first(where: { $0.profile == owner && $0.id == connection }),
        identity.available || identity.chosen
      else { throw DraftFailure.unavailable }
      let sender = Draft.Sender(connection: connection, address: identity.address)
      draft = try await refresh.drafts.create(sender.message(), profile: owner).draft
      restoring = false
    }
    let editor = try await refresh.drafts.open(id: draft.id, profile: owner, restoring: restoring)
    guard MacRuntime.shared.mail === self, editor.value == draft else { throw DraftFailure.stale }
    return ComposerModel(
      session: editor, senders: senders, assistance: assistance, window: window, expand: expand
    ) {
      [weak self] revision in
      guard let self, MacRuntime.shared.mail === self else { throw DraftFailure.stale }
      let entry = try await self.refresh.outbox.admit(revision, profile: owner)
      guard MacRuntime.shared.mail === self else { return }
      let app = UnwiredMac.shared
      var targets = app.inboxes.filter { $0.mail === self && $0.inbox?.profile == owner }
      if targets.isEmpty {
        let target = app.make(.inbox)
        target.select(owner)
        target.show()
        targets = [target]
      }
      for target in targets { target.inbox?.outgoing?.admitted(entry) }
    }
  }

  func place(token: String) throws -> Data? {
    guard MacRuntime.shared.mail === self else { throw MailboxFailure.invalidated }
    return try places.place(token: token)
  }

  func savePlace(_ data: Data, token: String) throws {
    guard MacRuntime.shared.mail === self else { throw MailboxFailure.invalidated }
    try places.savePlace(data, token: token)
  }
}

#if PILOT_TESTING
  import MailScenarios

  func designConnections(trace: PilotTrace, identifier: String, design: String) async throws
    -> [InboxConnection]
  {
    // Earlier synthetic caches have Lisbon read or archived, Revolut unread and no attachments.
    let empty = design == "no-mail"
    let name = identifier + (empty ? ".design-no-mail-v2" : ".design-v7")
    let directory = URL.applicationSupportDirectory.appending(path: name)
    try await createDirectory(directory)
    var connections = [InboxConnection]()
    // One synthetic account shares its Mail Assistance settings, as a signed-in one does.
    let models = DesignAssistance(accountID: MacInboxFixture.personal.scope.account.id)
    let assistance = AssistanceSettings(models, model: models, translation: models)
    for (index, fixture) in MacInboxFixture.allCases.enumerated() {
      if fixture == .work && design == "empty" { continue }
      let provider = try fixture.provider(trace: trace, directory: directory, empty: empty)
      let store = PilotMailbox(
        provider: provider, directory: directory, identifier: name, slot: index)
      let seed = try fixture.seed(trace: trace, empty: empty)
      try await store.prepare(seed: seed.document, bodies: seed.bodies)
      await store.reconnect()
      let movable = fixture == .personal && design == "1"
      let worker =
        movable
        ? MailboxWorker(
          mailbox: DesignGmail(store, scope: provider.scope), profile: fixture.rawValue)
        : MailboxWorker(mailbox: store, profile: fixture.rawValue)
      connections.append(
        InboxConnection(address: fixture.address, worker: worker, assistance: assistance) {
          await store.reconnect()
        })
      // The frames' Personal Profile also has an iCloud mailbox that takes moved messages.
      if movable {
        let icloud = DesignICloud(trace: trace)
        let worker = MailboxWorker(mailbox: icloud, profile: fixture.rawValue)
        try await worker.refresh()
        connections.append(
          InboxConnection(address: icloud.address, worker: worker, assistance: assistance) {
            try? await worker.refresh()
          })
      }
    }
    return connections
  }

  /// The design Gmail mailbox, which also serves a message's source so it can move to iCloud.
  private actor DesignGmail: CachedBodyStore, GmailTransport, GmailSource {
    nonisolated let scope: MailboxScope
    private let store: PilotMailbox

    init(_ store: PilotMailbox, scope: MailboxScope) {
      self.store = store
      self.scope = scope
    }

    func read() async throws(MailboxFailure) -> MailboxDocument { try await store.read() }

    func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
      -> MailboxRevision
    { try await store.commit(document: document, expectedRevision: expectedRevision) }

    func body(id: String, readOnly: Bool) async throws -> String? {
      try await store.body(id: id, readOnly: readOnly)
    }

    func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
      try await store.request(request)
    }

    func source(id: String) async throws -> Data {
      struct Body: Decodable { let text: String? }
      let text = try await body(id: id, readOnly: true).flatMap {
        try JSONDecoder().decode(Body.self, from: Data($0.utf8)).text
      }
      return Data(
        "Message-ID: <\(id)@design.example>\r\nFrom: design@example.test\r\n\r\n\(text ?? "")\r\n"
          .utf8)
    }

    func save(name: String, bytes: Data, message: String, protecting: Set<String>)
      throws(MailboxFailure) -> String
    { throw .unavailable }

    func discard(_ file: String) {}
  }
#endif
