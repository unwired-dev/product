#if PILOT_TESTING
  import MailScenarios
#endif
#if REGISTRATION || PILOT_TESTING
  import UserNotifications
  import AppleAdapters
  import MailDomain
  import MailEngine
  import MailPresentation
  import SwiftUI
  import UIKit

  #if REGISTRATION
    /// OS callbacks can precede both the SwiftUI scene and account restoration.
    @Observable final class MobileInstallation {
      private(set) var access = MobileSession.opening {
        didSet { if !ready { scenes.hide() } }
      }
      var state: SessionState? { access.state }
      var ready: Bool { state != nil }
      private(set) var runtime: RefreshCoordinator? {
        didSet {
          guard runtime !== oldValue else { return }
          pins = nil
          recents = nil
          replacements += 1
          scenes.retire(for: runtime?.drafts)
          runtime?.outgoingChanged = { [scenes] in scenes.outgoingChanged() }
        }
      }
      /// A background window can miss a runtime that goes away and returns. It still loads again.
      private(set) var replacements = 0
      let scenes = MobileScenes()
      /// The first Recovery Key until the person confirms it or another device replaces it.
      private(set) var firstRecoveryKey: String?
      /// The key to confirm before the Inbox opens.
      var recoveryKey: String? {
        guard case .account(let current) = state, !current.mailboxes.isEmpty else { return nil }
        return firstRecoveryKey
      }
      struct Sending: Equatable {
        let values: [String: Draft.Sender]
        let aliasProfiles: Set<String>
        let revisions: [String: String]

        init(_ adapter: AppleSession, account: MailboxScope.Account) throws {
          let defaults = try adapter.defaultSenders(account: account)
          aliasProfiles = Set(defaults.filter { $0.value.isAlias }.keys)
          values = defaults.mapValues {
            Draft.Sender(connection: $0.connection, address: $0.address)
          }
          revisions = try adapter.senderRevisions(account: account)
        }
      }
      private(set) var sending: Sending?
      /// Nil when unknown. See `MobileScene.signedOut`.
      private(set) var signedOut: [String: [String]]?
      /// Each mailbox's Profile, also while it waits for sign-in. Nil when this device cannot read it.
      private(set) var assignments = [MailboxScope.Connection.ID: String?]()
      /// The account's Profiles besides the Default Profile. Syncing a new name redraws Settings.
      private(set) var profiles = [ProfileDetails]()
      /// Kept while the device is locked, because an export continues after it.
      private(set) var storage: StorageModel?
      private var storageAccount: MailboxScope.Account?
      private var pins: MobilePins?
      private var recents: RecentSearches?
      private(set) var revision = 0
      private var waiting: [String: MailDestination] = [:]
      /// A mailbox removal that failed while the registration could not be read, which closes
      /// Settings. The next update that reads it tells whether the mailbox is still connected.
      var uncheckedRemoval: (failures: MailboxRemoval.Failures, account: MailboxScope.Account)?
      var removalFailure: String?

      func lock() {
        access = .locked
        firstRecoveryKey = nil
        sending = nil
      }

      func unlock() {
        // Restoration can wait on a provider. Keep mail hidden until it finishes.
        if access == .locked { access = .opening }
      }

      /// Hides an outdated window and keeps its composer until activation updates it.
      func conceal() {
        if ready { access = .opening }
      }

      var startupFailure: AppleSession.StartupFailure?

      func openFailed(_ failure: AppleSession.StartupFailure, signedOut: Bool) {
        startupFailure = failure
        access = signedOut ? .ready(.signedOut(nil)) : .unavailable
      }

      func showSignIn() {
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        access = .ready(.signedOut(nil))
      }

      func update(_ session: ApplicationSession) {
        access = MobileSession(
          protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable
        ) {
          // A failed cache open cannot undo a confirmed empty registration.
          guard let adapter = session.adapter else { return state }
          do { return try adapter.state() } catch {
            session.reporting.record(error)
            throw error
          }
        }
        if access == .locked { lock(); return }
        if let (failures, account) = uncheckedRemoval, let state {
          uncheckedRemoval = nil
          if case .account(let current) = state, current.account == account,
            let mailbox = current.mailboxes.first(where: { $0.id == failures.id })
          {
            // A later restoration can still finish it, so only a settled failure says that it stays.
            let unfinished = session.adapter?.unfinishedRemovals.contains { $0.names(mailbox) }
            removalFailure = failures.text(
              unfinished == false ? SessionFailure.unavailable : SessionFailure.invalidIdentity)
          }
        }
        if case .account(let current) = state {
          firstRecoveryKey = try? session.adapter?.firstRecoveryKey(account: current.account)
        } else {
          firstRecoveryKey = nil
        }
        let listed =
          if case .account(let current) = state {
            (try? session.adapter?.profiles(account: current.account.id)) ?? []
          } else { [ProfileDetails]() }
        if !listed.elementsEqual(profiles, by: ==) { profiles = listed }
        updateAssignments(session)
        if case .account(let current) = state, !current.pendingDevice,
          let refresh = session.refresh, refresh.workers.first?.scope.account == current.account
        {
          runtime = refresh
          sending = session.adapter.flatMap { try? Sending($0, account: current.account) }
          signedOut = try? session.signedOutProviders(current)
          if let pins { Task { await pins.reconnect() } }
        } else {
          runtime = nil
          sending = nil
          switch state {
          case .signedOut, .interrupted, .removing:
            scenes.signOut()
            removalFailure = nil
          case .account(let current) where !current.pendingDevice:
            if let refresh = session.refresh { scenes.save(in: refresh.drafts) }
          default: break
          }
        }
        if let state {
          let account: MailboxScope.Account? =
            if case .account(let current) = state, !current.pendingDevice { current.account } else {
              nil
            }
          if account != storageAccount {
            storage?.close()
            storageAccount = account
            storage = account.map {
              StorageModel(service: AccountStorage(account: $0, session: session))
            }
          }
        }
        // The next runtime can wait for another mailbox's provider.
        if session.showsRemovedMailbox { conceal() }
      }

      func updateAssignments(_ session: ApplicationSession) {
        var assigned = [MailboxScope.Connection.ID: String?]()
        if case .account(let current) = state, !current.pendingDevice {
          for mailbox in current.mailboxes {
            assigned.updateValue(
              try? session.adapter?.assignedProfile(mailbox.id), forKey: mailbox.id)
          }
        }
        if assigned != assignments { assignments = assigned }
      }

      func pins(for account: MailboxScope.Account, using adapter: AppleSession) throws -> MobilePins
      {
        guard let runtime, account == runtime.workers.first?.scope.account else {
          throw SessionFailure.unavailable
        }
        if let pins { return pins }
        let opened = MobilePins(
          vault: try adapter.collections(account: account), workers: runtime.workers)
        pins = opened
        return opened
      }

      func recents(for account: MailboxScope.Account, using adapter: AppleSession) throws
        -> RecentSearches
      {
        guard let runtime, account == runtime.workers.first?.scope.account else {
          throw SessionFailure.unavailable
        }
        if let recents { return recents }
        let opened = RecentSearches(store: try adapter.collections(account: account))
        recents = opened
        return opened
      }

      func enqueue(_ destination: MailDestination, for scene: UIScene?) {
        waiting[scene?.session.persistentIdentifier ?? ""] = destination
        revision += 1
      }

      func take(for identifier: String) -> MailDestination? {
        waiting.removeValue(forKey: identifier) ?? waiting.removeValue(forKey: "")
      }
    }
  #endif

  private struct WindowIdentity: UIViewRepresentable {
    @Binding var identifier: String?
    let view: Probe
    final class Probe: UIView {
      var identify: ((String?) -> Void)?
      override func didMoveToWindow() {
        super.didMoveToWindow()
        identify?(window?.windowScene?.session.persistentIdentifier)
      }
    }

    func makeUIView(context: Context) -> Probe {
      let binding = $identifier
      view.identify = { value in Task { binding.wrappedValue = value } }
      return view
    }
    func updateUIView(_ uiView: Probe, context: Context) {}
  }

  // A window override also updates an already-presented full-screen Settings cover.
  private struct WindowAppearance: UIViewRepresentable {
    @AppStorage("UnwiredAppearance") private var appearance = "system"

    final class Anchor: UIView {
      var style: UIUserInterfaceStyle = .unspecified {
        didSet { apply() }
      }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        apply()
      }

      private func apply() {
        guard let window, window.overrideUserInterfaceStyle != style else { return }
        window.overrideUserInterfaceStyle = style
      }
    }

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) {
      view.style = appearance == "dark" ? .dark : appearance == "light" ? .light : .unspecified
    }
  }

  struct MobileWindow: View {
    @State private var scene: MobileScene?
    @State private var pending: URL?
    @Environment(\.scenePhase) private var phase
    @State private var identifier: String?
    @State private var anchor = WindowIdentity.Probe()
    #if REGISTRATION
      @State private var unavailable = false
      private let session = ApplicationSession.shared
      private var catalog: InterfaceCatalog { session.catalog }
      private var installation: MobileInstallation { session.mobile }
      @State private var repeatLink = false
      @State private var offer: MailboxScope?
      @State private var notificationFailed = false
    #else
      static let mode =
        Bundle.main.object(forInfoDictionaryKey: "UnwiredMobileFixtures") as? String
        ?? UserDefaults.standard.string(forKey: "MobileFixture")
      @State private var signedIn = false
      @State private var unavailable = MobileWindow.mode == "unavailable"
      @State private var offer: MobileMailbox?
      @State private var recoveryKey =
        MobileWindow.mode == "recovery" ? RecoveryKeyStep.sample : nil

      private struct OfflineImages: RemoteImages {
        func image(_ url: URL) async throws(MailboxFailure) -> Data? { nil }
      }

      private let settings: Bool
      private let catalog = InterfaceCatalog()
      private static let store = ScenarioDrafts()
      static let drafts = DraftRepository(store)
      private static let pins = MobilePins()
      private static let recents = RecentSearches(
        mode == "search"
          ? [
            "personal": [
              "lisbon", "lisbon ferry", "Jonas Weber", "boarding pass", "invoice october",
              "terrace alfama", "vinohrady flat handover date", "is:unread", "parking permit",
              "Mum birthday dinner", "car insurance renewal", "subject:receipt",
            ]
          ] : [:])
      static let calendars = sampleCalendars()
      /// Only where a test asks for it, so that the others start in the Inbox.
      private static let places: (any PlaceOperations)? =
        UserDefaults.standard.bool(forKey: "MobilePlaces")
        ? try? pilotPlaces(account: store.accountID) : nil
      private static let scenes = MobileScenes()
      /// Sends for the `outbox`, `removal`, `unsubscribe` and `response` fixtures. The others cannot
      /// send.
      private static var runtime: RefreshCoordinator?

      init(settings: Bool = false) {
        self.settings =
          settings
          || ["settings", "password", "alias", "removal", "removal-pending"].contains(Self.mode)
      }

      static func fixtures(mode: String, directory: URL, identifier: String) async throws
        -> [InboxConnection]
      {
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        let sample = MobileMailbox.Sample(rawValue: mode) ?? .inbox
        let mailboxes: [MobileMailbox] =
          sample == .response
          ? [.icloud]
          : mode == "offer" || (tablet && sample == .search) ? [.gmail] : [.gmail, .icloud]
        var result = [InboxConnection]()
        var stores = [any MailboxStore]()
        for (index, fixture) in mailboxes.enumerated() {
          let seed = try fixture.seed(
            tablet: tablet, sample: sample,
            update: sample == .invitation ? .current : nil)
          let provider = try fixture.provider(
            account: store.accountID, directory: directory, unread: seed.unread)
          let mailbox = PilotMailbox(
            provider: provider, directory: directory, identifier: identifier, slot: index)
          try await mailbox.prepare(seed: seed.document, bodies: seed.bodies)
          stores.append(mailbox)
          let worker = MailboxWorker(
            mailbox: mailbox, profile: "personal", readsOpenedViews: false)
          result.append(
            InboxConnection(
              address: fixture.address, worker: worker,
              providerLabel: fixture == .gmail ? "Gmail" : "iCloud Mail",
              previousAliases: fixture == .gmail ? ["mara@novak.cz"] : []
            ) {
              await mailbox.reconnect()
              try? await worker.reconnect()
            })
        }
        // Only with an Outbox does a card read what was answered.
        let answers = sample == .invitation && InvitationUpdateSample.current != nil
        if answers || ["outbox", "removal", "unsubscribe", "response"].contains(mode) {
          store.senders = stores
          let messages: [Draft] =
            switch mode {
            case "removal":
              [UnsentMail.Message].sample.map {
                .scenario(
                  $0.subject ?? "", uncertain: $0.outcome == .uncertain,
                  from: MobileMailbox.gmail.address, of: MobileMailbox.gmail.rawValue)
              }
            case "outbox": try await store.outbox()
            default: []
            }
          for draft in messages {
            let saved = try await drafts.create(draft, profile: "personal")
            _ = try await drafts.outbox().admit(saved, profile: "personal")
          }
          runtime = RefreshCoordinator(
            outbox: try drafts.outbox(), workers: result.flatMap(\.workers),
            hold: { _ in false }, release: {}, route: { _ in nil }, reconcile: { _ in })
          runtime?.outgoingChanged = { scenes.outgoingChanged() }
          _ = await runtime?.resumeDelivery(foreground: true)
        } else {
          _ = try await drafts.create(store.leaseDraft(tablet: tablet), profile: "personal")
        }
        return result
      }
    #endif

    var body: some View {
      Group {
        if let recoveryKey {
          RecoveryKeyStep(key: recoveryKey, catalog: catalog, window: window, confirm: confirm)
        } else if let scene, unlocked {
          MobileInbox(scene: scene) {
            #if REGISTRATION
              account
            #else
              MobileAccount.fixture(
                Self.mode.flatMap {
                  ["password", "alias", "removal-pending"].contains($0) ? $0 : nil
                } ?? "settings")
            #endif
          } render: { rich, fallback in
            IsolatedDocument(rich: rich, fallback: fallback)
          } focus: {
            $0.focus()
          } sheetGuard: {
            ComposerSheetGuard(close: $0)
          }
          .environment(scene.writing?.list(scene.activeProfile))
          .id(ObjectIdentifier(scene))
        } else if unavailable && unlocked {
          inboxUnavailable
        } else {
          #if REGISTRATION
            account
          #else
            if let mode = Self.mode,
              [
                "signin", "pending", "pending-removal", "connect", "removed", "signout", "deletion",
              ].contains(mode)
            {
              MobileAccount.fixture(signedIn ? "pending" : mode) { signedIn = mode == "signin" }
            } else {
              ProgressView().task(id: placeName) { load() }
            }
          #endif
        }
      }
      .background(WindowAppearance())
      .background(WindowIdentity(identifier: $identifier, view: anchor))
      .onOpenURL { url in
        if ["mailto", "unwired-mail"].contains(url.scheme?.lowercased() ?? "") {
          pending = url
          route()
          return
        }
        #if REGISTRATION
          _ = AppleSession.handleRedirect(url)
        #endif
      }
      .onChange(of: phase) {
        scene?.checkpoint()
        route()
      }
      .onChange(of: scene.map(ObjectIdentifier.init)) { route() }
      .alert(
        catalog.text("notifications.firstMailbox.title"),
        isPresented: Binding(
          get: { offer != nil && scene != nil && unlocked && recoveryKey == nil },
          set: { if !$0 { offer = nil } }
        ), presenting: offer
      ) { scope in
        Button(catalog.text("message.notNow"), role: .cancel) {}
        Button(catalog.text("notifications.firstMailbox.allow")) {
          #if REGISTRATION
            Task { await enableNotifications(scope) }
          #endif
        }
      } message: { _ in
        Text(catalog.text("notifications.firstMailbox.detail"))
      }
      #if REGISTRATION
        .onChange(of: identifier) {
          if scene == nil { load() }
          route()
        }
        .onChange(of: installation.revision) { route() }
        .onChange(of: installation.replacements, initial: true) { load() }
        .onChange(of: installation.sending) {
          let sending = installation.sending
          scene?.updateDefaults(
            sending?.values ?? [:], revisions: sending?.revisions,
            aliasProfiles: sending?.aliasProfiles ?? [])
        }
        .onChange(of: installation.signedOut) { scene?.signedOut = installation.signedOut }
        .onChange(of: installation.ready) { route() }
        .alert(catalog.text("notifications.changeFailed"), isPresented: $notificationFailed) {
          Button(catalog.text("common.ok")) {}
        }
        .alert(catalog.text("registration.linkNeedsMailbox"), isPresented: $repeatLink) {
          Button(catalog.text("common.ok")) {}
        }
        .alert(
          installation.removalFailure ?? "",
          isPresented: Binding(
            get: { installation.removalFailure != nil && unlocked },
            set: { if !$0, unlocked { installation.removalFailure = nil } })
        ) {}
      #endif
    }

    private var inboxUnavailable: some View {
      #if REGISTRATION
        let cause =
          installation.access == .unavailable
          ? installation.startupFailure?.rawValue ?? "account" : "mailbox"
        let message = catalog.text("native.startup." + cause)
      #else
        let message: String? = nil
      #endif
      return MobileRetry(
        title: catalog.text("native.inboxUnavailable"), symbol: "lock", message: message
      ) {
        unavailable = false
        #if REGISTRATION
          if installation.access == .unavailable { session.reactivate() } else { load() }
        #endif
      }
    }

    #if REGISTRATION
      private func enableNotifications(_ scope: MailboxScope) async {
        do {
          guard let runtime = installation.runtime,
            runtime.workers.contains(where: { $0.scope == scope }),
            let adapter = session.adapter
          else { throw SessionFailure.unavailable }
          let choice = try await adapter.notificationChoice(in: scope)
          if !choice.enabled {
            _ = try await adapter.notificationChoice(in: scope, change: (true, choice.version))
          }
          guard installation.runtime === runtime else { return }
          let center = UNUserNotificationCenter.current()
          if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
          }
          await runtime.updateNotifications()
        } catch { notificationFailed = true }
      }

      @ViewBuilder private var account: some View {
        switch installation.access {
        case .opening: ProgressView()
        case .locked:
          MobileRetry(
            title: text("locked.title"), symbol: "lock", message: text("locked.description")
          ) {
            guard UIApplication.shared.isProtectedDataAvailable else { return }
            session.reactivate()
          }
        case .unavailable: inboxUnavailable
        case .ready(let state):
          MobileAccount(anchor: anchor, state: state, firstMailbox: { offer = $0 }) {
            scene?.account = false
            session.activate()
          }
        }
      }
    #endif

    #if REGISTRATION
      private var recoveryKey: String? { installation.recoveryKey }
      private func window() -> UIWindow? { anchor.window }

      // The activation that follows synchronizes the connection.
      private func authorize(_ id: MailboxScope.Connection.ID) {
        guard let window = anchor.window, case .account(let current) = installation.state,
          let provider = current.mailboxes.first(where: { $0.id == id })?.consent
        else { return }
        Task {
          do {
            _ = try await session.perform(in: window) {
              try await $0.authorize(provider, connection: id)
            }
          } catch SessionFailure.cancelled {} catch { session.reporting.record(error) }
          session.mobile.update(session)
        }
      }

      private func signInCalendar(_ signIn: @MainActor () async throws -> Void) async throws {
        guard let window = anchor.window else { throw SessionFailure.unavailable }
        try await session.perform(in: window) { _ in try await signIn() }
      }

      private func confirm(_ command: SessionCoordinator.SyncCommand) async throws {
        guard let window = anchor.window, case .account(let current) = installation.state else {
          throw SessionFailure.unavailable
        }
        _ = try await session.perform(in: window) {
          try await $0.synchronize(command, for: current.account)
        }
        session.mobile.update(session)
      }
    #else
      private func window() -> UIWindow? {
        UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }
          .first
      }

      private func confirm(_ command: SessionCoordinator.SyncCommand) async throws {
        guard case .confirmBackup(let entry) = command, entry.uppercased() == "9GFA" else {
          throw SyncFailure.rejected
        }
        recoveryKey = nil
      }
    #endif

    private var unlocked: Bool {
      #if REGISTRATION
        installation.ready
      #else
        true
      #endif
    }

    /// What this window's place is saved under. Nil until the system names an iPad window.
    private var placeName: String? {
      UIApplication.shared.supportsMultipleScenes ? identifier : "scene"
    }

    private func load() {
      #if REGISTRATION
        if scene != nil { pending = nil }
        let previous = scene
        scene = nil
        unavailable = false
        guard let runtime = installation.runtime, let placeName else { return }
        do {
          guard let adapter = session.adapter, case .account(let active) = installation.state,
            let reading = session.markReadSettings(for: active.account)
          else { return }
          let connections = try runtime.workers.map { worker in
            let identity = try adapter.identity(in: worker.scope)
            let mailbox = active.mailboxes.first { $0.id == worker.scope.connection.id }
            return InboxConnection(
              address: identity.address, worker: worker, canSend: identity.canSend,
              providerLabel: session.providerName(mailbox, address: identity.address),
              previousAliases: identity.previousAliases, imapHost: identity.imapHost,
              smtpHost: identity.smtpHost,
              assistance: session.assistance,
              readOnOpen: reading.readOnOpen
            ) { await session.retry(worker.scope.connection.id) }
          }
          guard let first = runtime.workers.first else { return }
          guard let calendars = session.calendars(for: first.scope.account) else {
            throw SessionFailure.unavailable
          }
          let sending = try MobileInstallation.Sending(adapter, account: first.scope.account)
          let next = MobileScene(
            connections: connections, drafts: runtime.drafts, outbox: runtime.outbox,
            catalog: session.catalog,
            preferences: PreferenceStore(adapter, account: first.scope.account),
            writing: session.writingSettings(for: active.account, adapter: adapter),
            pins: try installation.pins(for: first.scope.account, using: adapter),
            recents: try installation.recents(for: first.scope.account, using: adapter),
            calendars: calendars, calendarSignIn: signInCalendar,
            savePDF: saveMessagePDF, transfer: { AppleRemoteImages() }, window: placeName,
            places: try adapter.windowPlaces(account: first.scope.account), replacing: previous)
          next.authorize = authorize
          next.updateDefaults(
            sending.values, revisions: sending.revisions, aliasProfiles: sending.aliasProfiles)
          next.signedOut = installation.signedOut
          installation.scenes.insert(next)
          scene = next
        } catch {
          session.reporting.record(MailboxFailure.unavailable)
          unavailable = true
        }
      #else
        guard let placeName else { return }
        Task {
          do {
            let mailboxes = try await pilotConnections()
            guard !mailboxes.isEmpty else { throw MailboxFailure.unavailable }
            let next = MobileScene(
              connections: mailboxes, drafts: Self.drafts, outbox: Self.runtime?.outbox,
              catalog: catalog, writing: sampleWriting, pins: Self.pins, recents: Self.recents,
              calendars: Self.calendars, calendarSignIn: { try await $0() }, settings: true,
              savePDF: saveMessagePDF, transfer: { OfflineImages() }, window: placeName,
              places: Self.places)
            Self.scenes.insert(next)
            scene = next
            if settings { scene?.account = true }
            if Self.mode == "offer" { offer = .gmail }
          } catch { unavailable = true }
        }
      #endif
    }

    private func route() {
      guard phase == .active else { return }
      #if REGISTRATION
        guard installation.ready else { return }
        if installation.runtime == nil, pending != nil { pending = nil; repeatLink = true }
        if let scene, let identifier, let destination = installation.take(for: identifier) {
          scene.receive(destination)
        }
      #endif
      if let scene, let pending {
        self.pending = nil
        scene.receive(.link(pending))
      }
    }
  }

  /// Turns a downward swipe on the composer sheet into its Close action, so that it passes the same
  /// final-edit check.
  private struct ComposerSheetGuard: UIViewControllerRepresentable {
    let close: () -> Void

    final class GuardController: UIViewController, UIAdaptivePresentationControllerDelegate {
      var close: () -> Void = {}
      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        parent?.presentationController?.delegate = self
      }
      func presentationControllerShouldDismiss(_ controller: UIPresentationController) -> Bool {
        false
      }
      func presentationControllerDidAttemptToDismiss(_ controller: UIPresentationController) {
        close()
      }
    }

    func makeUIViewController(context: Context) -> GuardController { GuardController() }
    func updateUIViewController(_ controller: GuardController, context: Context) {
      controller.close = close
    }
  }
#endif
