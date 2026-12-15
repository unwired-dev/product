import Foundation
import MailDomain

// Disposable synthetic files only. The claim contains no message data. The provider
// deliberately accepts duplicates so the replay test would see a second submission.
@MainActor package final class SendTranscript: PilotOutbox {
  package let scope: MailboxScope
  package let device: UUID
  package var authorized = true
  package var loseReply = false
  package var afterClaim: () -> Void = {}
  private let directory: URL

  package init(directory: URL, device: UUID, scope: MailboxScope) {
    self.directory = directory
    self.device = device
    self.scope = scope
  }

  private var entry: URL { directory.appending(path: "outbox.json") }
  private var sent: URL { directory.appending(path: "submissions.json") }

  package func read() throws -> PilotDelivery {
    try JSONDecoder().decode(PilotDelivery.self, from: Data(contentsOf: entry))
  }

  package func save(_ delivery: PilotDelivery) throws {
    try JSONEncoder().encode(delivery).write(to: entry, options: .atomic)
  }

  package func claim(_ id: UUID) throws {
    let claim = directory.appending(path: id.uuidString)
    let owner = Data(device.uuidString.utf8)
    do { try owner.write(to: claim, options: .withoutOverwriting) }
    catch {
      guard try Data(contentsOf: claim) == owner else { throw MailboxFailure.conflict }
    }
    afterClaim()
  }

  package var submissions: [PilotDelivery] {
    get throws {
      guard FileManager.default.fileExists(atPath: sent.path) else { return [] }
      return try JSONDecoder().decode([PilotDelivery].self, from: Data(contentsOf: sent))
    }
  }

  package func submit(_ delivery: PilotDelivery) throws {
    try JSONEncoder().encode(submissions + [delivery]).write(to: sent, options: .atomic)
    if loseReply { throw MailboxFailure.unavailable }
  }
}
