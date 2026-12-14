import MailDomain

package struct ScenarioClock: MailClock {
  package var milliseconds: Int64

  package init(start: Int64) {
    milliseconds = start
  }
}

package struct ArchiveTranscript: ArchiveProvider {
  package enum Reply: String, Decodable {
    case offline, lost, ok
  }

  private enum Mismatch: Error {
    case wrongTarget, unexpectedRequest
  }

  private let target: ArchiveTarget
  private let replies: [Reply]
  private var inInbox = true
  package private(set) var requests = 0
  package private(set) var effects = 0

  package init(target: ArchiveTarget, replies: [Reply]) {
    self.target = target
    self.replies = replies
  }

  package func contains(_ target: ArchiveTarget) throws -> Bool {
    guard target == self.target else { throw Mismatch.wrongTarget }
    return inInbox
  }

  package mutating func apply(_ change: InboxChange, to target: ArchiveTarget) throws {
    guard target == self.target else { throw Mismatch.wrongTarget }
    guard replies.indices.contains(requests) else { throw Mismatch.unexpectedRequest }
    let reply = replies[requests]
    requests += 1
    if reply == .offline { throw ArchiveFailure.unavailable }
    let desired = change == .restore
    if desired != inInbox { effects += 1 }
    inInbox = desired
    if reply == .lost { throw ArchiveFailure.unavailable }
  }
}
