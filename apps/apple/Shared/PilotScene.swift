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
  private let workers = Task { () throws -> [InboxView.Connection] in
    guard let url = Bundle.main.url(forResource: "archive-v1", withExtension: "json"),
      let identifier = Bundle.main.bundleIdentifier, identifier.hasPrefix("dev.unwired.mock.")
    else { throw MailboxFailure.unavailable }
    let trace = try JSONDecoder().decode(PilotTrace.self, from: Data(contentsOf: url))
    let directory = URL.applicationSupportDirectory.appending(path: identifier)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let seed = try trace.seed()
    var result = [InboxView.Connection]()
    for (index, scenario) in trace.cases.enumerated() {
      let provider = try trace.provider(for: scenario, directory: directory)
      let mailbox = PilotMailbox(
        provider: provider, directory: directory, identifier: identifier, slot: index)
      try await mailbox.prepare(seed: seed.document, bodies: seed.bodies)
      let worker = MailboxWorker(mailbox: mailbox, profile: "personal", now: trace.clock())
      result.append(
        await InboxView.Connection(address: mailbox.address, worker: worker) {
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
    @State private var mailboxes: [InboxView.Connection] = []
    @State private var unavailable = false

    var body: some View {
      Group {
        if !mailboxes.isEmpty {
          InboxView(connections: mailboxes)
        } else if unavailable {
          ContentUnavailableView("Inbox Unavailable", systemImage: "lock")
        } else {
          ProgressView().task {
            do { mailboxes = try await workers.value } catch { unavailable = true }
          }
        }
      }
    }
  }
#endif
