import AppleAdapters
import MailDomain
import MailEngine
import MailPresentation
import SwiftUI

#if PILOT_TESTING
  import MailScenarios

  #if !DEBUG
    #error("The synthetic pilot requires a Debug build")
  #endif

  // Mock Settings has no registration or network. Its choices last for this pilot session.
  let sampleWriting = WritingSettings(
    sample:
      PreferenceStore(ScenarioPreferences(), account: MacInboxFixture.personal.scope.account))
  let sampleReading = MarkReadSettings(
    PreferenceStore(ScenarioPreferences(), account: MacInboxFixture.personal.scope.account))

  extension [UnsentMail.Message] {
    /// What the pilot's Settings tells before it removes Gmail.
    static let sample = [
      UnsentMail.Message(id: "1", subject: "Re: Invoice 2026-114", outcome: .uncertain),
      .init(id: "2", subject: "Q3 budget", outcome: .waiting),
      .init(id: "3", subject: "Lunch on Friday", outcome: .waiting),
    ]
  }

  /// The approved frames' rules.
  private var sampleRules: [MailRule] {
    var receipts = MailRule()
    receipts.name = "Receipts"
    receipts.conditions = [
      .init(value: "@alza.cz"), .init(value: "@apple.com"),
      .init(field: .subject, value: "Receipt"),
    ]
    receipts.actions = [.move(to: "Receipts"), .read]
    var school = MailRule()
    school.name = "School newsletters"
    school.conditions = [.init(value: "@zsvinohrady.cz")]
    school.actions = [.label("Kids’ School")]
    var replies = MailRule()
    replies.name = "Calendar replies"
    replies.enabled = false
    replies.conditions = [.init(field: .subject, match: .begins, value: "Accepted:")]
    replies.actions = [.archive, .read]
    return [receipts, school, replies]
  }

  /// `-DeviceCalendarFixture device` adds to the real calendars of the device.
  @MainActor func sampleCalendars() -> Calendars {
    if let update = InvitationUpdateSample.current, update != .arrives,
      let store = try? ScenarioInvitationEvents(update)
    {
      return Calendars(
        ScenarioCalendars(profile: "personal"),
        invitations: InvitationCalendar(
          ScenarioDeviceCalendars(.allowed, after: update), store: store))
    }
    let fixture = UserDefaults.standard.string(forKey: "DeviceCalendarFixture")
    let device: any DeviceCalendarOperations =
      fixture == "device" ? AppleDeviceCalendars() : ScenarioDeviceCalendars()
    return Calendars(
      ScenarioCalendars(profile: "personal"),
      invitations: InvitationCalendar(
        device, store: fixture == "copied" ? .copied : ScenarioInvitationEvents()))
  }

  // Every window awaits the same bootstrap. The vault, workers and provider outlive scenes.
  @MainActor private var workers: Task<[InboxConnection], any Error>?

  @MainActor func pilotConnections() async throws -> [InboxConnection] {
    if let workers { return try await workers.value }
    let pending = Task {
      let connections = try await bootstrap()
      #if os(iOS)
        let settings =
          Bundle.main.object(forInfoDictionaryKey: "UnwiredMobileFixtures") as? String == "settings"
      #else
        let settings = ProcessInfo.processInfo.environment["UNWIRED_MAC_DESIGN"] == "1"
      #endif
      if settings {
        if let sender = connections.compactMap(WritingSettings.Identity.init).first {
          try await sampleWriting.save(
            Draft.paragraphs("Mara Novak\nProduct designer · +420 602 123 456\nnovak.studio"),
            for: sender, replacing: nil
          ) { _ in }
        }
        let shelf = sampleWriting.shelf("personal")
        for (name, subject, body) in [
          ("Lease follow-up", "Lease follow-up", "Hi {First Name},\nThank you for your time."),
          (
            "Invoice reminder", "Invoice {number} — friendly reminder",
            "Hi {First Name},\nJust a quick reminder that invoice {number} was due on {date}. You can pay it here: payment link.\nThank you!"
          ),
          ("Out of Office", "Out of Office", "Thank you for your message."),
        ] {
          _ = try await shelf.save(
            name: name, subject: subject, body: Draft.paragraphs(body), replacing: nil)
        }
        for rule in sampleRules { _ = await sampleWriting.rules("personal").save(rule) }
      }
      return connections
    }
    workers = pending
    do { return try await pending.value } catch {
      workers = nil
      throw error
    }
  }

  private func bootstrap() async throws -> [InboxConnection] {
    #if os(macOS)
      PerformanceProbe.record("bootstrap")
    #endif
    guard let identifier = Bundle.main.bundleIdentifier, identifier.hasPrefix("dev.unwired.mock.")
    else { throw MailboxFailure.unavailable }
    let directory = URL.applicationSupportDirectory.appending(path: identifier)
    try await createDirectory(directory)
    if ProcessInfo.processInfo.environment["UNWIRED_LIFECYCLE_PATH"] != nil {
      var connections = [InboxConnection]()
      for (index, fixture) in PerformanceInbox.allCases.enumerated() {
        let store = PilotMailbox(
          provider: fixture, directory: directory, identifier: identifier, slot: index)
        if try await store.needsSeed(messageIDs: fixture.messageIDs) {
          let seed = try fixture.seed()
          try await store.prepare(seed: seed.document, bodies: seed.bodies)
        }
        connections.append(
          InboxConnection(
            address: fixture.address,
            worker: MailboxWorker(mailbox: store, profile: "personal", readsOpenedViews: false)
          ) {})
      }
      #if os(macOS)
        return [InboxConnection(readOnlyInboxes: connections)] + connections
      #else
        return connections
      #endif
    }
    #if os(iOS)
      let mode = Bundle.main.object(forInfoDictionaryKey: "UnwiredMobileFixtures") as? String
      if mode == nil, let sample = MobileWindow.mode,
        ["invitation", "removal", "response", "unsubscribe"].contains(sample)
      {
        // Its mailboxes stay apart from the interactive pilot's, which has the same identifier.
        let name = [identifier, sample, InvitationUpdateSample.current?.rawValue]
          .compactMap(\.self).joined(separator: ".")
        let folder = URL.applicationSupportDirectory.appending(path: name)
        // Its Outbox is in memory, so an earlier launch's answer must not stay either.
        if sample == "response" { try? FileManager.default.removeItem(at: folder) }
        try await createDirectory(folder)
        return try await MobileWindow.fixtures(
          mode: sample, directory: folder, identifier: name)
      }
      if let mode, mode != "move" {
        return try await MobileWindow.fixtures(
          mode: mode, directory: directory, identifier: identifier)
      }
    #endif
    guard let url = Bundle.main.url(forResource: "archive-v1", withExtension: "json")
    else { throw MailboxFailure.unavailable }
    let trace = try await readTrace(url)
    #if os(iOS)
      if mode == "move" {
        return try await moveConnections(trace: trace, directory: directory, identifier: identifier)
      }
      if mode == nil, MobileWindow.mode == "folder" {
        let name = identifier + ".folder"
        let folder = URL.applicationSupportDirectory.appending(path: name)
        try await createDirectory(folder)
        return try await moveConnections(
          trace: trace, directory: folder, identifier: name, filed: true)
      }
    #endif
    #if os(macOS)
      let environment = ProcessInfo.processInfo.environment
      // Xcode previews take no launch settings, so they show the design's mail.
      let previewing = environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
      if environment["UNWIRED_MAC_DESIGN"] == "invitation" {
        let update = InvitationUpdateSample.current
        let name = [identifier, "design-invitation", update?.rawValue]
          .compactMap(\.self).joined(separator: ".")
        let folder = URL.applicationSupportDirectory.appending(path: name)
        try await createDirectory(folder)
        let fixture = MobileMailbox.gmail
        let seed = try fixture.seed(tablet: true, sample: .invitation, update: update)
        let store = PilotMailbox(
          provider: try fixture.provider(
            account: "mac-invitation", directory: folder, unread: seed.unread),
          directory: folder, identifier: name, slot: 0)
        try await store.prepare(seed: seed.document, bodies: seed.bodies)
        await store.reconnect()
        return [
          InboxConnection(
            address: fixture.address,
            worker: MailboxWorker(mailbox: store, profile: "personal", readsOpenedViews: false)
          ) { await store.reconnect() }
        ]
      }
      if let design = environment["UNWIRED_MAC_DESIGN"] ?? (previewing ? "1" : nil),
        [
          "1", "sign-in", "removal", "removal-pending", "thread", "empty", "no-mail", "delivery",
          "selection", "original-offline",
        ].contains(
          design)
          || MacRecoveryFixture(rawValue: design) != nil
      {
        return try await designConnections(trace: trace, identifier: identifier, design: design)
      }
    #endif
    let seed = try trace.seed()
    var result = [InboxConnection]()
    for (index, scenario) in trace.cases.enumerated() {
      let provider = try trace.provider(for: scenario, directory: directory)
      let mailbox = PilotMailbox(
        provider: provider, directory: directory, identifier: identifier, slot: index)
      try await mailbox.prepare(seed: seed.document, bodies: seed.bodies)
      let worker = MailboxWorker(
        mailbox: mailbox, profile: "personal", now: trace.clock(), readsOpenedViews: false)
      // Only the interactive pilot follows Settings. Design and performance fixtures
      // above keep their seeded read state.
      result.append(
        InboxConnection(
          address: await mailbox.address, worker: worker, readOnOpen: sampleReading.readOnOpen
        ) {
          await mailbox.reconnect()
          try? await worker.reconnect()
        })
    }
    return result
  }

  #if os(iOS)
    /// The iPhone and iPad Move picker frames' Personal Profile: Gmail with Receipts and Travel,
    /// and an iCloud mailbox that takes moved messages. A filed message is in the saved history of
    /// iCloud's Family folder, as after the app has downloaded it.
    private func moveConnections(
      trace: PilotTrace, directory: URL, identifier: String, filed: Bool = false
    ) async throws -> [InboxConnection] {
      let fixture = MacInboxFixture.personal
      let provider = try fixture.provider(trace: trace, directory: directory)
      let store = PilotMailbox(
        provider: provider, directory: directory, identifier: identifier, slot: 0)
      let seed = try fixture.seed(trace: trace)
      try await store.prepare(seed: seed.document, bodies: seed.bodies)
      await store.reconnect()
      let icloud = DesignICloud(trace: trace, filed: filed)
      let destination = MailboxWorker(mailbox: icloud, profile: fixture.rawValue)
      try await destination.refresh()
      if filed { while try await destination.backfillStep() {} }
      let worker = MailboxWorker(
        mailbox: DesignGmail(store, scope: provider.scope), profile: fixture.rawValue)
      return [
        InboxConnection(address: fixture.address, worker: worker) {
          await store.reconnect()
          try? await worker.reconnect()
        },
        InboxConnection(address: icloud.address, worker: destination) {
          try? await destination.refresh()
          try? await destination.reconnect()
        },
      ]
    }
  #endif

  /// The design Gmail mailbox, which also serves a message's source so it can move to iCloud.
  actor DesignGmail: CachedBodyStore, GmailTransport, GmailSource {
    nonisolated let scope: MailboxScope
    private let store: PilotMailbox
    private let lisbon: String?
    private let offline: Bool

    init(
      _ store: PilotMailbox, scope: MailboxScope, lisbon: String? = nil, offline: Bool = false
    ) {
      self.store = store
      self.scope = scope
      self.lisbon = lisbon
      self.offline = offline
    }

    func read() async throws(MailboxFailure) -> MailboxDocument { try await store.read() }

    func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
      -> MailboxRevision
    { try await store.commit(document: document, expectedRevision: expectedRevision) }

    func body(id: String, readOnly: Bool) async throws -> String? {
      try await store.body(id: id, readOnly: readOnly)
    }

    func savedBodies(_ ids: [String]) async throws -> Set<String> {
      try await store.savedBodies(ids)
    }

    func bodies(_ ids: [String]) async throws -> [String?] { try await store.bodies(ids) }

    func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
      try await store.request(request)
    }

    func source(id: String) async throws -> Data {
      if offline {
        // Long enough to capture the download before it fails.
        try await Task.sleep(for: .seconds(6))
        throw MailboxFailure.unavailable
      }
      if id == lisbon { return Data(MacInboxFixture.lisbonSource.utf8) }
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

  // The pilot target defaults to the main actor; its file reads and writes run off it.
  @concurrent nonisolated func createDirectory(_ directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  @concurrent nonisolated private func readTrace(_ url: URL) async throws -> PilotTrace {
    try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: url))
  }
#endif

#if REGISTRATION
  import AuthenticationServices
  import os

  // Keep the initiating window stable between the two link prompts. All windows share
  // one coordinator and one registration, even when the first scene closes.
  @MainActor final class ApplicationSession {
    static let shared = ApplicationSession()
    private var window: ASPresentationAnchor?
    let reporting = errorReporting.policy
    let catalog = InterfaceCatalog()
    private(set) var adapter: AppleSession?
    private var coordinator: SessionCoordinator?
    // Gmail's waits outlive the runtime that found them.
    private let gmailWaits = GmailWaits()
    private static let logger = Logger(subsystem: "dev.unwired.mail", category: "startup")
    private var writing: (account: MailboxScope.Account, model: WritingSettings)?

    func writingSettings(for account: MailboxScope.Account, adapter: AppleSession)
      -> WritingSettings
    {
      if let writing, writing.account == account { return writing.model }
      let model = WritingSettings(
        preferences: PreferenceStore(adapter, account: account),
        templates: TemplateStore(adapter, account: account), signature: adapter.signature)
      writing = (account, model)
      return model
    }

    private var reading: (account: MailboxScope.Account, model: MarkReadSettings)?

    func markReadSettings(for account: MailboxScope.Account) -> MarkReadSettings? {
      if let reading, reading.account == account { return reading.model }
      guard let adapter else { return nil }
      let model = MarkReadSettings(PreferenceStore(adapter, account: account))
      reading = (account, model)
      return model
    }

    private var calendars: (account: MailboxScope.Account, model: Calendars)?
    /// Stays when the deletion of the account is refused, because it knows what it could not record.
    private var invitations: InvitationCalendar?

    /// One for the account, whichever mailboxes it has. A new one would judge how old its events are
    /// by the device's clock.
    func calendars(for account: MailboxScope.Account) -> Calendars? {
      if let calendars, calendars.account == account { return calendars.model }
      guard let adapter, let operations = try? adapter.calendars(account: account)
      else { return nil }
      let invitations =
        invitations
        ?? InvitationCalendar(AppleDeviceCalendars(), store: adapter.invitationEvents)
      self.invitations = invitations
      let model = Calendars(operations, invitations: invitations)
      calendars = (account, model)
      return model
    }

    private func openInstallation() async {
      guard adapter == nil else { return }
      #if os(iOS)
        var signedOut = false
      #endif
      do {
        let opened = try await AppleSession(
          window: { [weak self] in self?.window },
          signedOut: {
            #if os(iOS)
              signedOut = true
              if adapter == nil { mobile.showSignIn() }
            #endif
          },
          withdrawNotifications: { [weak self] connection in
            self?.refresh?.retire()
            self?.refresh = nil
            AppleSession.withdrawNotifications(connection)
            if let connection {
              if let invitations = self?.invitations {
                Task { await invitations.forget(connection) }
              }
              return
            }
            self?.calendars = nil
            self?.coordinator?.accountEnded()
            // Losing the account, also from another device, turns reporting off right after this
            // call. An open page then shows it.
            Task { errorReporting.refresh() }
          })
        guard adapter == nil else { return }
        adapter = opened
        // A removal question must not name the messages of a mailbox that this device may no longer
        // show, and restoration can still wait on a provider.
        opened.onProfilesChanged { [weak self] in
          #if os(iOS)
            guard let self else { return }
            mobile.updateAssignments(self)
          #else
            self?.profilesChanged?()
          #endif
        }
        #if os(iOS)
          mobile.startupFailure = nil
        #else
          startupFailure = nil
        #endif
        coordinator = SessionCoordinator(opened, waits: gmailWaits)
        // An inactive app tries again at its next activation or push instead.
        Task {
          for await connection in gmailWaits.ended where active {
            // Gmail may have refused the grant meanwhile, so it is verified again first.
            Task { await retry(connection, automatic: true) }
          }
        }
      } catch {
        guard adapter == nil else { return }
        let failure = error as? AppleSession.StartupFailure ?? .unexpected
        #if os(iOS)
          guard UIApplication.shared.isProtectedDataAvailable else { mobile.lock(); return }
          mobile.openFailed(failure, signedOut: signedOut)
        #else
          startupFailure = failure
          refreshChanged?()
        #endif
        Self.logger.error("Could not open installation: \(failure.rawValue, privacy: .public)")
        reporting.record(SessionFailure.unavailable)
      }
    }

    #if os(iOS)
      func useSeparateStorage() async {
        guard adapter == nil, mobile.startupFailure != nil else { return }
        do {
          try await AppleSession.useSeparateStorage()
          AppleSession.withdrawNotifications(nil)
          mobile.startupFailure = nil
          reactivate()
        } catch {
          guard adapter == nil else { return }
          guard UIApplication.shared.isProtectedDataAvailable else { mobile.lock(); return }
          mobile.openFailed(.keychain, signedOut: mobile.state == .signedOut(nil))
          reporting.record(SessionFailure.unavailable)
        }
      }
    #else
      /// Why the installation did not open. The next attempt replaces it when it ends.
      private(set) var startupFailure: AppleSession.StartupFailure?

      func useSeparateStorage() async {
        guard adapter == nil, startupFailure != nil else { return }
        do {
          try await AppleSession.useSeparateStorage()
          // The person already chose to sign in, so Welcome has nothing to add.
          for host in UnwiredMac.shared.inboxes { host.welcomed = true }
        } catch  where AppleSession.canSeparate {
          startupFailure = error as? AppleSession.StartupFailure ?? .unexpected
          refreshChanged?()
          reporting.record(SessionFailure.unavailable)
          return
        } catch {
          // An open that ended meanwhile settled the storage. Opening again shows its result.
        }
        reactivate()
        await activation.finish()
      }
    #endif

    private(set) var assistance: AssistanceSettings?

    private func refreshAssistance() {
      defer { refreshChanged?() }
      guard let adapter else { return }
      let state: SessionState
      do { state = try adapter.state() } catch {
        // A locked Keychain doesn't prove the account changed. Keep the settings for the next
        // refresh. Every read checks the account again, so assistance stays off until then.
        assistance?.cancel()
        reporting.record(error)
        return
      }
      guard case .account(let session) = state, !session.pendingDevice else {
        reading = nil
        writing = nil
        calendars = nil
        if case .signedOut = state { invitations = nil }
        assistance?.retire()
        assistance = nil
        return
      }
      // Profiles or connections can be gone, also where no mailbox opens a window.
      calendars(for: session.account)?.clean()
      if let assistance, assistance.accountID == session.account.id {
        do { return try assistance.refresh() } catch MailboxFailure.invalidated {} catch {
          reporting.record(error)
          return
        }
      }
      assistance?.retire()
      if assistance?.accountID != session.account.id { assistance = nil }
      let models = AppleAssistance()
      do {
        assistance = AssistanceSettings(
          try adapter.assistance(account: session.account), model: models, translation: models,
          replacing: assistance)
      } catch { reporting.record(error) }
    }

    private var restoration: Task<Void, Never>?
    private lazy var activation = makeActivation()
    // Closures written in the property's initial value can lose the main actor (#4911).
    private func makeActivation() -> ForegroundActivation {
      ForegroundActivation(
        prepare: { [self] in
          let prepared = await prepare(restoring: $0)
          #if os(iOS)
            publish()
          #else
            refreshAssistance()
          #endif
          return prepared != nil
        }, runtime: { [self] in refresh },
        // The vault renews only watches due for refresh, including on the warm poll path.
        observed: { [self] in await registerPush() },
        finishSending: { [self] in await coordinator?.finishSending() })
    }
    private var poller: Task<Void, Never>?
    private(set) var active = false
    #if os(iOS)
      let mobile = MobileInstallation()
    #endif
    var refreshChanged: (() -> Void)?
    #if os(macOS)
      var profilesChanged: (() -> Void)?
    #endif
    private(set) var refresh: RefreshCoordinator? {
      didSet {
        if refresh == nil { gmailWaits.close() }
        #if os(iOS)
          if let refresh { mobile.scenes.save(in: refresh.drafts) } else { mobile.update(self) }
        #endif
        guard refreshChanged != nil else { return }
        // A push can replace workers outside activation. Publish a matching account context.
        if refresh == nil { refreshChanged?() } else { refreshAssistance() }
      }
    }
    private var token: Data?

    func registered(_ token: Data) {
      self.token = token
      if refresh != nil { Task { await registerPush() } }
    }

    // A failed step stays due, so the next activation registers again.
    private func registerPush() async {
      // Renewing watches asks Gmail, so all of them wait while Gmail pauses one mailbox.
      if case .account(let session) = try? adapter?.state(),
        gmailWaits.paused(in: session.account)
      {
        return
      }
      do { try await adapter?.registerPush(token) } catch { reporting.record(error) }
    }

    /// The catalog key of a mailbox's provider.
    static func providerKey(_ mailbox: SessionMailbox?, address: String) -> String {
      InboxConnection.providerKey(mailbox?.consent?.rawValue ?? "imap", address: address)
    }

    func stores(_ session: AccountSession, _ adapter: AppleSession) throws -> [AppleMailbox] {
      try session.mailboxes.filter { $0.access != .authorizationRequired }.map {
        try adapter.mailbox(
          account: session.account, connection: $0.id, profile: adapter.assignedProfile($0.id))
      }
    }

    private var offersRecoveryKey = false

    /// A sync can drop the unconfirmed first Recovery Key and leave every worker as it was.
    private func refreshRecoveryKey() {
      #if os(iOS)
        // Locking empties the Keychain cache. The activation after unlocking checks again.
        guard UIApplication.shared.isProtectedDataAvailable else { return }
      #endif
      var offers = false
      do {
        if case .account(let session) = try adapter?.state() {
          offers = try adapter?.firstRecoveryKey(account: session.account) != nil
        }
      } catch { return }  // A failed read does not prove that the key is gone.
      guard offers != offersRecoveryKey else { return }
      offersRecoveryKey = offers
      #if os(iOS)
        publish()
      #endif
      refreshChanged?()
    }

    /// Brings the runtime up to date with the mailboxes that the session can open.
    private func open(
      _ session: AccountSession, _ adapter: AppleSession, _ coordinator: SessionCoordinator
    ) throws {
      let account = session.account
      let stores = try stores(session, adapter)
      if refresh?.matches(account: account, scopes: stores.map(\.scope)) == true { return }
      let outbox = try coordinator.outbox {
        try DraftRepository(adapter.drafts(account: account))
      }
      let policy = NotificationPolicy(
        adapter, account: account, drafts: outbox.repository, failed: reporting.record
      ) { [catalog] in
        catalog.text($0, values: $1)
      }
      let kept = refresh?.reusable ?? []
      let workers = stores.map { store in
        kept.first { $0.scope == store.scope }
          ?? MailboxWorker(
            mailbox: store, profile: store.assignment,
            quarantined: store.scope.profile == nil,
            arrived: {
              await policy.arrived($0, in: store.scope)
            },
            rules: {
              try await PreferenceStore(adapter, account: account)
                .currentRules(profile: store.assignment)
            }, waits: gmailWaits)
      }
      gmailWaits.keep(stores.map(\.scope))
      refresh = RefreshCoordinator(
        outbox: outbox, workers: workers, replacing: refresh,
        refusals: coordinator.refusals,
        invitations: calendars(for: account)?.invitations, hold: adapter.holdDelivery,
        release: adapter.releaseDelivery, route: adapter.pushRoute,
        // Publishing Profiles can end this Outbox, which would lose a provider's answer.
        deliverable: { [weak self] in
          while let settings = self?.settings { await settings.value }
        },
        refreshReminderPreferences: {
          await policy.refreshReminderPreferences { profile in
            try await PreferenceStore(adapter, account: account).synchronize(
              .inbox, profile: profile)
          }
        }, reconcile: policy.reconcile,
        reminders: policy.reminders,
        notificationsAllowed: policy.allowed)
    }

    private func prepare(
      routed: MailboxScope.Connection.ID? = nil, restoring: Bool = false, verifying: Bool = false
    ) async -> RefreshCoordinator? {
      await openInstallation()
      guard let adapter, let coordinator, window == nil else { return nil }
      while let restoration { await restoration.value }
      guard !Task.isCancelled, window == nil else { return nil }
      if !restoring, !verifying, let refresh, case .account(let session) = try? adapter.state(),
        !session.pendingDevice,
        session.mailboxes.allSatisfy({
          (routed != nil && routed != $0.id) || $0.access == .verified
            || $0.access == .authorizationRequired
        }), let stores = try? stores(session, adapter),
        refresh.isWarm(
          account: session.account, scopes: stores.map(\.scope), routed: routed != nil)
      {
        return refresh
      }
      restoration = Task { [self] in
        defer {
          // Set before anyone who waits for this restoration can start delivery.
          if restoring, active { synchronizeSettings() }
          restoration = nil
        }
        guard
          case .account(let session) = try? await coordinator.restore(
            routed: routed, resuming: refresh != nil),
          !session.pendingDevice
        else {
          refresh?.retire()
          refresh = nil
          return
        }
        do {
          try open(session, adapter, coordinator)
        } catch {
          reporting.record(error)
          refresh?.retire()
          refresh = nil
        }
      }
      await restoration?.value
      #if os(iOS)
        // Work outside activation can replace the runtime under a window.
        if let refresh, mobile.runtime !== refresh { publish() }
      #endif
      // Not left to the caller, whose time can end or whose request can be refused.
      refresh?.continueForeground { self.active }
      refreshRecoveryKey()
      return refresh
    }

    private var settings: Task<Void, Never>?
    private var settingsDue = false

    /// Runs after the mailboxes open with the saved settings. An activation during a pass starts
    /// another one after it, which sends the edits made since.
    private func synchronizeSettings() {
      refresh?.pauseDelivery()
      settingsDue = true
      guard settings == nil else { return }
      settings = Task {
        defer { settings = nil }
        // Publishing holds the session gate during its network waits, so saved mail reads first.
        await refresh?.updateNotifications()
        while settingsDue {
          settingsDue = false
          guard let adapter, let account = currentAccount else { return }
          try? await PreferenceStore(adapter, account: account).retryPending()
          // The account can end meanwhile, and its settings with it.
          if currentAccount == account {
            let model = writingSettings(for: account, adapter: adapter)
            for profile in ["default"]
              + ((try? adapter.profiles(account: account.id)) ?? []).map(\.id)
            {
              _ = model.shelf(profile)
            }
            Task { await model.refresh() }
            if let reading, reading.account == account { await reading.model.refresh() }
          }
          // Publishing can show that another device moved a mailbox, which needs a new runtime. As
          // the old one loses its Outbox, its activation first ends, outside this pass.
          // It also has no more use for background time.
          if refresh?.outbox.isCurrent == false { refresh?.expire() }
          if active, stale {
            Task {
              await activation.finish()
              if stale { refreshForeground(restoring: false) }
            }
            continue
          }
          if active {
            #if os(iOS)
              publish()
            #else
              refreshAssistance()
            #endif
          }
          // Alerts that are already scheduled follow the new Quiet Schedule, also in the background.
          await refresh?.updateNotifications()
        }
      }
    }

    private var currentAccount: MailboxScope.Account? {
      guard case .account(let session) = try? adapter?.state(), !session.pendingDevice else {
        return nil
      }
      return session.account
    }

    #if os(iOS)
      /// Gives windows the current runtime. They must not show a newly quarantined mailbox, so a
      /// suspended app hides outdated ones until it activates.
      private func publish() {
        guard active else {
          if mobile.runtime !== refresh { mobile.conceal() }
          return
        }
        refreshAssistance()
        mobile.update(self)
      }
    #endif

    func activate() {
      #if os(iOS)
        if UIApplication.shared.isProtectedDataAvailable { mobile.unlock() }
      #endif
      active = true
      if poller == nil {
        poller = RefreshCoordinator.polling { [weak self] in
          self?.refreshForeground(restoring: false)
        }
      }
      refreshForeground(restoring: true)
    }

    /// Replaces an activation that may already have prepared an outdated runtime.
    func reactivate() {
      activation.cancel()
      activate()
    }

    /// Whether the runtime misses a new password. After another change it cannot keep its Outbox, so
    /// a running activation first waits for the answers to the messages that it is sending.
    private var outdated: Bool { refresh?.outbox.isCurrent == true && stale }

    /// Whether the runtime was made for other mailboxes or Profiles than the saved ones.
    private var stale: Bool {
      guard let refresh, let adapter,
        case .account(let session) = try? adapter.state(),
        let stores = try? stores(session, adapter)
      else { return false }
      return !refresh.matches(account: session.account, scopes: stores.map(\.scope))
    }

    #if os(iOS)
      var showsRemovedMailbox: Bool {
        guard let runtime = mobile.runtime, case .account(let session) = try? adapter?.state()
        else { return false }
        return runtime.workers.contains { worker in
          !session.mailboxes.contains { $0.id == worker.scope.connection.id }
        }
      }
    #endif

    private func refreshForeground(restoring: Bool) {
      guard active, window == nil else { return }
      guard !activation.isRunning else {
        // It can be waiting for a settings pass that already exchanged the file edited since.
        if restoring, settings != nil { synchronizeSettings() }
        return
      }
      if restoring { Task { await errorReporting.flush() } }
      activation.start(restoring: restoring)
    }

    func suspend(locked: Bool = false) {
      active = false
      poller?.cancel()
      poller = nil
      activation.cancel()
      refresh?.suspend()
      if locked { refresh?.lock() }
    }

    func wake(route: String?) async -> RefreshCoordinator.Result {
      let unopened = adapter == nil
      await openInstallation()
      let id = route.flatMap { adapter?.pushRoute($0) }
      if route != nil && id == nil {
        // The Mac can still show that the installation did not open.
        if unopened, adapter != nil { refreshChanged?() }
        return .ignored
      }
      guard let refresh = await prepare(routed: id) else { return .failed }
      return await refresh.handleWake(route.map(RefreshCoordinator.Wake.push) ?? .background)
    }

    /// A person's attempt for one connection, or the `automatic` one after its wait. Only its own
    /// access is confirmed again, if automatic or if a start without a network left it unconfirmed.
    func retry(_ id: MailboxScope.Connection.ID, automatic: Bool = false) async {
      let current = await prepare(routed: id, verifying: automatic)
      #if os(iOS)
        publish()
      #endif
      guard let current else { return }
      // This attempt replaced the runtime, which has not taken over delivery and the others yet.
      if active, !current.active {
        await current.takeOver(except: id)
        // Another mailbox's attempt can replace it again meanwhile.
        if let refresh, refresh !== current { return await retry(id, automatic: automatic) }
      }
      await current.retry(id, automatic: automatic)
    }

    func deliver() async -> Bool {
      // A pass that the app left running can still end the current runtime's Outbox.
      await settings?.value
      guard !active, let refresh = await prepare(), !Task.isCancelled, !active else { return false }
      return await refresh.resumeDelivery(foreground: false)
    }

    func perform(
      _ action: RefreshCoordinator.Action, account: String,
      connection: MailboxScope.Connection.ID, epoch: String, message: String
    ) async {
      guard let refresh = await prepare(routed: connection), !Task.isCancelled else { return }
      do {
        try await refresh.perform(
          action, account: account, connection: connection, epoch: epoch, message: message)
      } catch { reporting.record(error) }
    }

    /// The messages that removing the mailbox discards. Nil when they cannot be read.
    func unsent(_ connection: MailboxScope.Connection.ID, for account: MailboxScope.Account) async
      -> UnsentMail?
    {
      do { return try await coordinator?.unsent(connection, for: account) } catch {
        reporting.record(error)
        return nil
      }
    }

    /// An `interrupting` operation, a mailbox's removal, does not wait for the providers of others.
    func perform<Value>(
      in anchor: ASPresentationAnchor, interrupting: Bool = false,
      _ operation: (SessionCoordinator) async throws -> Value
    ) async throws -> Value {
      await openInstallation()
      // Both hold the session gate at times, which would refuse the command.
      func finishRunning() async {
        while let running = restoration ?? settings { await running.value }
      }
      if interrupting, let coordinator {
        await coordinator.interruptingProviders(finishRunning)
      } else {
        await finishRunning()
      }
      try Task.checkCancellation()
      guard window == nil else { throw SessionFailure.busy }
      guard let coordinator else { throw SessionFailure.unavailable }
      window = anchor
      defer {
        refreshAssistance()
        window = nil
        // The providers of the mailboxes that stay may not answer the restoration that follows.
        var reopened = false
        if interrupting, active, refresh == nil || stale, let adapter,
          case .account(let session) = try? adapter.state(), !session.pendingDevice,
          session.mailboxes.allSatisfy({ $0.access != .unverified })
        {
          reopened = (try? open(session, adapter, coordinator)) != nil
        }
        #if os(iOS)
          if reopened { publish() }
          if showsRemovedMailbox { mobile.conceal() }
        #endif
        // A running activation can still serve the mailboxes from before the operation.
        if active {
          if outdated {
            reactivate()
          } else {
            activation.restart { [self] in
              active && window == nil && (reopened || refresh == nil || stale)
            }
            activate()
          }
        }
      }
      return try await operation(coordinator)
    }
  }
#endif
