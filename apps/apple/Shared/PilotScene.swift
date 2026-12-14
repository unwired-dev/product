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
    guard let url = Bundle.main.url(forResource: "archive-v1", withExtension: "json"),
      let identifier = Bundle.main.bundleIdentifier, identifier.hasPrefix("dev.unwired.mock.")
    else { throw MailboxFailure.unavailable }
    let trace = try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: url))
    let directory = URL.applicationSupportDirectory.appending(path: identifier)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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

struct PilotScene: Scene {
  var body: some Scene {
    WindowGroup {
      #if PILOT_TESTING
        PilotWindow()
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
