package struct ArchiveTarget: Codable, Equatable, Sendable {
  package let account: String
  package let connection: String
  package let generation: String
  package let message: String

  package init(account: String, connection: String, generation: String, message: String) {
    self.account = account
    self.connection = connection
    self.generation = generation
    self.message = message
  }
}

package enum InboxChange: String, Codable, Sendable {
  case archive, restore
}

package protocol ArchiveProvider {
  func contains(_ target: ArchiveTarget) throws -> Bool
  mutating func apply(_ change: InboxChange, to target: ArchiveTarget) throws
}

package protocol MailClock {
  var milliseconds: Int64 { get }
}

package enum ArchiveFailure: Error {
  case unavailable
}
