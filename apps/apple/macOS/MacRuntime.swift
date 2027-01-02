import AppleAdapters
import Foundation
import MailDomain
import MailEngine
import MailPresentation
import Observation

@MainActor @Observable final class MacRuntime {
  static let shared = MacRuntime()
  private init() {}
  private(set) var mail: MacMail? {
    // Each window follows only once SwiftUI tells it. Until then its reader must open no link.
    willSet {
      if newValue !== mail { UnwiredMac.shared.windows.forEach { $0.inbox?.closeReader() } }
    }
  }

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
            draftScopes: draftScopes,
            aliases: MacInboxFixture.seedsDrafts(for: scopes)
              ? ["personal": ["mara@novak.cz"]] : [:]
          )
          // Synthetic mail has no Private Sync service. Its local Drafts are the source of truth.
          let repository = DraftRepository(storage, automaticSync: false)
          let design = ProcessInfo.processInfo.environment["UNWIRED_MAC_DESIGN"]
          let delivery = design == "delivery" || design == "selection"
          if delivery, try await storage.read().document == nil {
            for draft in MacInboxFixture.drafts {
              _ = try await repository.create(draft, profile: "personal")
            }
            let outbox =
              design == "selection"
              ? MacInboxFixture.selectionOutbox : try await MacInboxFixture.outbox(storage)
            for draft in outbox {
              let saved = try await repository.create(draft, profile: "personal")
              _ = try await repository.outbox().admit(saved, profile: "personal")
            }
          } else if design == "removal", try await storage.read().document == nil {
            for message in [UnsentMail.Message].sample {
              let draft = Draft.scenario(
                message.subject ?? "", uncertain: message.outcome == .uncertain,
                from: MacInboxFixture.personal.address, of: "personal")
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
              address: connection.address,
              chosen: worker.scope.connection.id == "personal" ? connection.address : nil)
          }
          let created = MacMail(
            refresh: refresh, connections: connections, identities: identities,
            profiles: samples(
              profiles,
              // The frames' Work account waits for sign-in, which the synthetic Gmail cannot.
              accounts: MacInboxFixture.seedsDrafts(for: scopes)
                ? designAccounts
                : zip(workers, connections).map { worker, connection in
                  .init(
                    mailbox: .init(
                      id: worker.scope.connection.id,
                      consent: worker.provider == "imap" ? nil : .gmail, access: .verified),
                    address: connection.address, profile: worker.scope.profile ?? "personal",
                    provider: "mailProviders." + worker.provider)
                }),
            startupProfile: "personal", places: storage.places, reading: sampleReading,
            writing: sampleWriting,
            collections: storage, calendars: sampleCalendars(),
            assistance: sampleAssistance)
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
      session.profilesChanged = {
        for host in UnwiredMac.shared.windows { host.checkRemovalAlert() }
      }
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
      session.profilesChanged = nil
      session.suspend(locked: true)
    #endif
    mail = nil
  }

  #if PILOT_TESTING
    private var designAccounts: [MacProfiles.Account] {
      let refused = ProcessInfo.processInfo.environment["UNWIRED_MAC_DESIGN"] == "sign-in"
      let imap = refused ? SessionMailbox.Access.authorizationRequired : .verified
      if ProcessInfo.processInfo.environment["UNWIRED_MAC_DESIGN"] == "removal-pending" {
        return []
      }
      return [
        .init(
          mailbox: .init(id: "personal", consent: .gmail, access: .verified),
          address: MacInboxFixture.personal.address, profile: "personal",
          provider: "mailProviders.gmail"),
        .init(
          mailbox: .init(id: "icloud", consent: nil, access: imap),
          address: "mara.novak@icloud.com", profile: "personal", provider: "imap.providers.icloud"),
      ]
        + (refused
          ? [
            .init(
              mailbox: .init(id: "imap", consent: nil, access: imap), address: "mara@novak.cz",
              profile: "personal", provider: "mailProviders.imap")
          ] : []) + [
          .init(
            mailbox: .init(id: "work", consent: .microsoft, access: .authorizationRequired),
            address: "mara.novak@northwind.cz", profile: "work",
            provider: "mailProviders.microsoft-graph")
        ]
    }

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
    private(set) var registration = MacRegistration.opening
    private(set) var startupFailure: AppleSession.StartupFailure?
    private(set) var canSeparate = false
    /// Settings then offers only what needs no Product Account. A pending removal offers nothing
    /// but its retry.
    var settingUp: Bool {
      switch registration {
      case .setup(.removing): false
      case .setup: true
      default: false
      }
    }
    var signedOut: Bool {
      switch registration {
      case .setup(.signedOut), .setup(.interrupted): true
      default: false
      }
    }
    var accessEnded: Bool {
      if case .setup(.removing) = registration { true } else { signedOut }
    }
    // A renewed code, or a confirmed or replaced backup, need not change the account snapshot.
    private(set) var setupRevision = 0

    private func update() {
      defer { for host in UnwiredMac.shared.windows { host.checkRemovalAlert() } }
      let session = ApplicationSession.shared
      startupFailure = session.startupFailure
      canSeparate = startupFailure != nil && AppleSession.canSeparate
      registration = MacRegistration { try session.adapter?.state() }
      MailboxSignIn.shared.closeReplacedRepair()
      switch registration {
      case .inbox, .setup(.account), .setup(.removing):
        // The next sign-out starts at Welcome.
        for host in UnwiredMac.shared.inboxes { host.welcomed = nil }
      default: break
      }
      guard case .inbox(let current) = registration else {
        replaceMail(nil)
        if case .setup(let state) = registration {
          switch state {
          case .account: setupRevision += 1
          case .signedOut, .interrupted, .removing:
            unsaved = []
            drafts = nil
            for host in UnwiredMac.shared.inboxes { host.signedOut() }
          }
          // AppKit can restore several old Inbox windows. Only one may enter setup or
          // inherit the newly connected account.
          for host in UnwiredMac.shared.inboxes.dropFirst() { host.window.close() }
          // The vault ends the session, which leads here, before it asks the server.
          if case .removing = state {
            for host in UnwiredMac.shared.windows where host.kind == .settings {
              host.window.close()
            }
          }
        }
        return
      }
      setupRevision += 1
      do {
        guard let refresh = session.refresh, let adapter = session.adapter,
          refresh.matches(
            account: current.account, scopes: try session.stores(current, adapter).map(\.scope))
        else {
          // A grant publishes the new account before activation creates its workers.
          if UnwiredMac.shared.inboxes.first?.registering == true
            || MailboxSignIn.shared.signingIn != nil
            || UnwiredMac.shared.windows.contains(where: { $0.removing != nil })
          {
            registration = .opening
          }
          replaceMail(nil)
          return
        }
        // Activation and reconnect both publish the refreshed session, including when workers are reused.
        let account = current.account
        let list: [ProfileDetails] =
          [("default", "", nil, nil, false, nil)] + (try adapter.profiles(account: account.id))
        let identities = try? adapter.macWindows(account: account).identities
        // Accounts that wait for sign-in have no worker.
        let accounts = try current.mailboxes.map { mailbox in
          let profile = try adapter.assignedProfile(mailbox.id)
          let address =
            identities?.first { $0.id == mailbox.id }?.address
            ?? (try? adapter.mailboxAddress(mailbox.id)) ?? ""
          let provider = ApplicationSession.providerKey(mailbox, address: address)
          return MacProfiles.Account(
            mailbox: mailbox, address: address.isEmpty ? session.catalog.text(provider) : address,
            profile: profile, provider: provider)
        }
        if let mail, mail.refresh === refresh, mail.assistance === session.assistance {
          // A new Default Sending Identity keeps the workers, windows and Drafts.
          mail.senders.update(identities)
          Task { await mail.senders.refresh() }
          mail.adopt(list, accounts: accounts)
          mail.synchronizeCollections()
          return
        }
        guard let reading = session.markReadSettings(for: account),
          let calendars = session.calendars(for: account)
        else {
          throw MailboxFailure.invalidated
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
          let identity = try adapter.identity(in: worker.scope)
          return InboxConnection(
            address: try windows.address(worker.scope), worker: worker,
            canSend: identity.canSend, imapHost: identity.imapHost, smtpHost: identity.smtpHost,
            assistance: session.assistance,
            readOnOpen: reading.readOnOpen
          ) { [weak self] in
            self?.mail?.synchronizeCollections()
            await session.retry(worker.scope.connection.id)
            // The retry can recover the access that the mailbox's aliases need.
            Task { await self?.mail?.senders.refresh(worker.scope) }
          }
        }
        // Drafts from removed mailboxes still belong to the Default Profile.
        replaceMail(
          MacMail(
            refresh: refresh, connections: connections, identities: windows.identities,
            profiles: profiles, startupProfile: "default",
            places: windows.places, reading: reading,
            writing: session.writingSettings(for: account, adapter: adapter),
            collections: try adapter.collections(account: account),
            calendars: calendars, assistance: session.assistance))
        refresh.drafts.adopt(unsaved, replacing: drafts)
        unsaved = []
        drafts = refresh.drafts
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
    @ObservationIgnored private var drafts: DraftRepository?

    /// Saves that text before the app quits. Waits for a removal's synchronization, whose requests
    /// have a time limit. False when some of it is still only in memory.
    func saveUnsaved() async -> Bool {
      // The synchronization that a save waits for can end the access of its repository.
      for _ in 1...3 {
        guard let held = drafts else { return true }
        let saved = await held.finishAdopting()
        // The next runtime can have taken the text over meanwhile.
        guard held === drafts else { continue }
        if saved, unsaved.isEmpty { return true }
        guard mail == nil, let adapter = ApplicationSession.shared.adapter,
          let state = try? adapter.state()
        else { return false }
        // The account that the text belongs to ended.
        guard case .account(let session) = state else { return true }
        // A pending device keeps the account but cannot save.
        guard !session.pendingDevice,
          let next = try? DraftRepository(adapter.drafts(account: session.account))
        else { return false }
        next.keepAssets(of: held)
        next.adopt(unsaved, replacing: held)
        unsaved = []
        drafts = next
      }
      return false
    }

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
  let senders: MacSenders
  let profiles: MacProfiles
  let writing: WritingSettings
  let reading: MarkReadSettings?
  let calendars: Calendars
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
    startupProfile: String, places: MacWindowPlaces, reading: MarkReadSettings?,
    writing: WritingSettings,
    collections: any CollectionOperations, calendars: Calendars,
    assistance: AssistanceSettings? = nil
  ) {
    collectionOperations = collections
    self.refresh = refresh
    self.connections = connections
    senders = MacSenders(
      connections: connections, identities: identities, outbox: refresh.outbox)
    self.profiles = profiles
    profiles.access = refresh.access
    self.reading = reading
    self.calendars = calendars
    self.writing = writing
    fallback = startupProfile
    self.places = places
    self.assistance = assistance
    refresh.outgoingChanged = { [weak self] in self?.version += 1 }
    senders.changed = { [weak self] in self?.sendersChanged() }
    Task { [senders] in await senders.refresh() }
    openCollections()
  }

  private func sendersChanged() {
    for window in UnwiredMac.shared.windows where window.mail === self {
      guard let profile = window.profile else { continue }
      window.composer?.senders = senders.offered(in: profile)
    }
    version += 1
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

  func profile(_ connection: InboxConnection) -> String {
    connection.workers.first?.scope.profile ?? "personal"
  }

  /// The Google address that a Profile's calendar sign-in suggests.
  func calendarAddress(in id: String) -> String? {
    connections.first { profile($0) == id && $0.workers.first?.provider == "gmail" }?.address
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
    /// A new message, or a reply or forward with its quote.
    case new(Draft)
    case existing(Draft, restoring: Bool = false)
  }

  func composer(
    _ source: DraftSource, profile owner: String, window: Bool,
    expand: ((DraftRevision) async throws -> Void)?
  ) async throws -> ComposerModel {
    guard MacRuntime.shared.mail === self, profiles[owner] != nil else { throw DraftFailure.stale }
    let draft: Draft
    let restoring: Bool
    switch source {
    case .existing(let saved, let recover):
      // The repository checks Profile ownership even after the From mailbox is removed.
      draft = saved
      restoring = recover
    case .new(let message):
      let sender = Draft.Sender(connection: message.connection, address: message.from)
      // An address that cannot send now still opens, and From explains why Send is blocked.
      guard senders.recognized(in: owner).contains(sender) else { throw DraftFailure.unavailable }
      draft = try await refresh.drafts.create(
        writing.signing(message, in: connections, isAlias: senders.isAlias), profile: owner
      ).draft
      restoring = false
    }
    let editor = try await refresh.drafts.open(id: draft.id, profile: owner, restoring: restoring)
    // A sync while the question was open can change the sender that a recovered Draft returns to.
    guard MacRuntime.shared.mail === self, restoring || editor.value == draft else {
      refresh.drafts.takeBack(editor.retire())
      throw DraftFailure.stale
    }
    let composer = ComposerModel(
      session: editor, senders: senders.offered(in: owner), assistance: assistance, window: window,
      expand: expand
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
    let catalog = UnwiredMac.shared.catalog
    composer.use(writing, profile: owner, connections: connections, isAlias: senders.isAlias)
    composer.senderMenu = (
      { [profiles] in profiles.name(owner) }, { [senders] in senders.detail($0, catalog: catalog) }
    )
    return composer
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

  /// One synthetic account shares its Mail Assistance settings, as a signed-in one does.
  private let sampleAssistance: AssistanceSettings = {
    let models = DesignAssistance(accountID: MacInboxFixture.personal.scope.account.id)
    return AssistanceSettings(models, model: models, translation: models)
  }()

  func designConnections(trace: PilotTrace, identifier: String, design: String) async throws
    -> [InboxConnection]
  {
    // Earlier synthetic caches have Lisbon read or archived, Revolut unread and no attachments.
    let empty = design == "no-mail"
    let thread = design == "thread"
    let recovery = MacRecoveryFixture(rawValue: design)
    let cache =
      recovery.map { $0.rawValue + "-v4" } ?? (empty ? "no-mail-v3" : thread ? "thread" : "v10")
    let name = identifier + ".design-" + cache
    let directory = URL.applicationSupportDirectory.appending(path: name)
    try await createDirectory(directory)
    var connections = [InboxConnection]()
    for (index, fixture) in MacInboxFixture.allCases.enumerated() {
      if fixture == .work && design == "empty" { continue }
      let provider = try fixture.provider(
        trace: trace, directory: directory, empty: empty, recovery: recovery)
      let store = PilotMailbox(
        provider: provider, directory: directory, identifier: name, slot: index)
      var seed = try fixture.seed(trace: trace, empty: empty)
      if fixture == .personal, let recovery { seed = try recovery.blocking(seed) }
      if fixture == .personal, thread {
        seed = try ScenarioThread.filling(seed, address: fixture.address)
      }
      try await store.prepare(seed: seed.document, bodies: seed.bodies)
      await store.reconnect()
      let offline = design == "original-offline"
      let movable =
        fixture == .personal
        && (["1", "sign-in"].contains(design) || thread || offline || recovery != nil)
      let worker =
        movable
        ? MailboxWorker(
          mailbox: DesignGmail(
            store, scope: provider.scope, lisbon: trace.target, offline: offline),
          profile: fixture.rawValue, readsOpenedViews: false)
        : MailboxWorker(mailbox: store, profile: fixture.rawValue, readsOpenedViews: false)
      connections.append(
        InboxConnection(address: fixture.address, worker: worker, assistance: sampleAssistance) {
          await store.reconnect()
          try? await worker.reconnect()
        })
      // The frames' Personal Profile also has an iCloud mailbox that takes moved messages.
      if movable {
        let icloud = DesignICloud(trace: trace, interrupted: recovery?.interruptsICloud == true)
        let mailbox: any MailboxStore
        if recovery == nil {
          mailbox = icloud
        } else {
          let stored = StoredICloud(
            icloud, directory: directory, identifier: name, slot: MacInboxFixture.allCases.count)
          try await stored.prepare()
          mailbox = stored
        }
        let worker = MailboxWorker(mailbox: mailbox, profile: fixture.rawValue)
        try await worker.refresh()
        if design == "sign-in" {
          await icloud.refuse()
          try? await worker.refresh()
        }
        connections.append(
          InboxConnection(address: icloud.address, worker: worker, assistance: sampleAssistance) {
            try? await worker.refresh()
            try? await worker.reconnect()
          })
      }
    }
    return connections
  }

  /// The design iCloud mailbox with its document, and so its queue, in the encrypted store.
  private actor StoredICloud: IMAPBodyStore {
    nonisolated let scope: MailboxScope
    nonisolated let isIMAP = true
    nonisolated let imapChoices: [String: String] = [:]
    private let server: DesignICloud
    private let store: PilotMailbox

    // The pilot store also carries Gmail requests, which an IMAP worker never sends.
    private nonisolated struct NoGmail: GmailTransport {
      let scope: MailboxScope
      func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
        throw .invalidated
      }
    }

    init(_ server: DesignICloud, directory: URL, identifier: String, slot: Int) {
      self.server = server
      scope = server.scope
      store = PilotMailbox(
        provider: NoGmail(scope: server.scope), directory: directory, identifier: identifier,
        slot: slot)
    }

    func prepare() async throws {
      try await store.prepare(seed: server.seed(), bodies: [:])
      await store.reconnect()
    }

    func read() async throws(MailboxFailure) -> MailboxDocument { try await store.read() }

    func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
      -> MailboxRevision
    { try await store.commit(document: document, expectedRevision: expectedRevision) }

    func imap(_ request: IMAPRequest, session: IMAPSession.ID?) async throws -> Data {
      try await server.imap(request, session: session)
    }

    func closeIMAP(_ session: IMAPSession.ID) async { await server.closeIMAP(session) }

    func source() async throws -> any MessageSource { await server.source() }
  }
#endif
