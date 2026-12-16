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

  // Every window awaits the same bootstrap. The vault, workers and provider outlive scenes.
  @MainActor private var workers: Task<[InboxConnection], any Error>?

  @MainActor private func connections() async throws -> [InboxConnection] {
    if let workers { return try await workers.value }
    let pending = Task { try await bootstrap() }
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
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if ProcessInfo.processInfo.environment["UNWIRED_LIFECYCLE_PATH"] != nil {
      var stores = [PilotMailbox]()
      var connections = [InboxConnection]()
      for (index, fixture) in PerformanceInbox.allCases.enumerated() {
        let store = PilotMailbox(provider: fixture, directory: directory, identifier: identifier, slot: index)
        if try await store.needsSeed(messageIDs: fixture.messageIDs) {
          let seed = try fixture.seed()
          try await store.prepare(seed: seed.document, bodies: seed.bodies)
        }
        stores.append(store)
        connections.append(InboxConnection(
          address: fixture.address, worker: MailboxWorker(mailbox: store, profile: "personal")) {})
      }
      let all = MailboxWorker(mailbox: PerformanceUnion(stores), profile: "personal")
      return [InboxConnection(address: "All Inboxes", worker: all) {}] + connections
    }
    guard let url = Bundle.main.url(forResource: "archive-v1", withExtension: "json")
    else { throw MailboxFailure.unavailable }
    let trace = try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: url))
    let seed = try trace.seed()
    var result = [InboxConnection]()
    for (index, scenario) in trace.cases.enumerated() {
      let provider = try trace.provider(for: scenario, directory: directory)
      let mailbox = PilotMailbox(
        provider: provider, directory: directory, identifier: identifier, slot: index)
      try await mailbox.prepare(seed: seed.document, bodies: seed.bodies)
      let worker = MailboxWorker(mailbox: mailbox, profile: "personal", now: trace.clock())
      result.append(
        InboxConnection(address: await mailbox.address, worker: worker) {
          await mailbox.reconnect()
        })
    }
    return result
  }
#endif

#if REGISTRATION
  import AuthenticationServices
  import UserNotifications

  // Keep the initiating window stable between the two link prompts. All windows share
  // one coordinator and one registration, even when the first scene closes.
  @MainActor final class ApplicationSession {
    static let shared = ApplicationSession()
    private var window: ASPresentationAnchor?
    let reporting = ReportingPolicy(AppleReporting())
    let catalog = InterfaceCatalog()
    private lazy var adapter = try? AppleSession(
      window: { [weak self] in self?.window },
      withdrawNotifications: { _ in
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
      })
    private lazy var coordinator = adapter.map { SessionCoordinator($0) }

    private(set) var assistance: AssistanceSettings?

    private func refreshAssistance() {
      guard let adapter, let state = try? adapter.state() else {
        // A locked Keychain doesn't prove the account changed. Keep any unsaved withdrawals.
        assistance?.retire()
        return
      }
      guard case .account(let session) = state, !session.pendingDevice else {
        assistance?.retire()
        assistance = nil
        return
      }
      if let assistance, assistance.accountID == session.account.id, assistance.refresh() { return }
      assistance?.retire()
      let models = AppleAssistance()
      if let store = try? adapter.assistance(account: session.account) {
        assistance = AssistanceSettings(store, model: models, translation: models, replacing: assistance)
      }
    }

    private var restoration: Task<Void, Never>?
    private var restorePending = false

    func activate() {
      Task { try? await reporting.flush() }
      restorePending = true
      guard restoration == nil, window == nil, let coordinator else { return }
      restoration = Task {
        while restorePending {
          restorePending = false
          // A locked Keychain can be retried on the next activation.
          if case .account(let session) = try? await coordinator.restore(), !session.pendingDevice,
            let adapter
          {
            let store = PreferenceStore(adapter, account: session.account)
            try? await store.retryPending()
          }
          refreshAssistance()
        }
        restoration = nil
      }
    }

    func perform(in anchor: ASPresentationAnchor,
      _ operation: (SessionCoordinator) async throws -> SessionState
    ) async throws -> SessionState {
      while let restoration { await restoration.value }
      try Task.checkCancellation()
      guard window == nil else { throw SessionFailure.busy }
      guard let coordinator else { throw SessionFailure.unavailable }
      window = anchor
      defer {
        refreshAssistance()
        window = nil
        if restorePending { activate() }
      }
      return try await operation(coordinator)
    }
  }
#endif

struct PilotScene: Scene {
  #if REGISTRATION
    @Environment(\.scenePhase) private var phase
  #endif

  var body: some Scene {
    WindowGroup {
      #if PILOT_TESTING
        PilotWindow()
      #elseif REGISTRATION
        Color.clear
          .onOpenURL { _ = AppleSession.handleRedirect($0) }
          .onChange(of: phase, initial: true) {
            if phase == .active { ApplicationSession.shared.activate() }
          }
      #else
        // No production account is admitted during the pilot.
        EmptyView()
      #endif
    }
    #if os(macOS)
      .defaultSize(width: 1280, height: 800)
      .windowToolbarStyle(.unified(showsTitle: false))
    #endif
  }
}

#if PILOT_TESTING
  private struct PilotWindow: View {
    @State private var mailboxes: [InboxConnection] = []
    @State private var unavailable = false

    var body: some View {
      Group {
        if !mailboxes.isEmpty {
          InboxView(connections: mailboxes) { rich, fallback in
            IsolatedDocument(rich: rich, fallback: fallback)
          }
        } else if unavailable {
          ContentUnavailableView {
            Label("Inbox Unavailable", systemImage: "lock")
          } actions: {
            Button("Try Again") { unavailable = false }
          }
        } else {
          ProgressView().task {
            do { mailboxes = try await connections() } catch { unavailable = true }
          }
        }
      }
    }
  }
#endif
