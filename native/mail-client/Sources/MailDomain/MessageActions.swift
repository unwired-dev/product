import Foundation

public enum InvitationChoice: String, Codable, Sendable { case accepted, tentative, declined }

public struct MeetingTime: Codable, Hashable, Sendable {
  public let at: Double
  public let allDay: Bool

  package init(_ date: Date, allDay: Bool) {
    self.init(at: (date.timeIntervalSince1970 * 1000).rounded(), allDay: allDay)
  }

  package init(at: Double, allDay: Bool) {
    self.at = at
    self.allDay = allDay
  }
}

public struct UnsubscribeOffer: Sendable, Equatable {
  public enum Method: Sendable, Equatable {
    case oneClick(URL)
    case mail(address: String, subject: String, body: String)
  }
  public let list: String
  public let identity: String?
  public let method: Method

  package init(list: String, identity: String?, method: Method) {
    self.list = list
    self.identity = identity
    self.method = method
  }
}

public enum UnsubscribeOutcome: String, Sendable { case sent, failed, uncertain }

@MainActor public protocol UnsubscribeOperations: DeliveryOperations {
  func requests() async throws -> (revision: Int, document: String?)
  func saveRequests(_ document: String, expected: Int) async throws
  func oneClick(_ url: URL, scope: MailboxScope) async -> UnsubscribeOutcome
}
