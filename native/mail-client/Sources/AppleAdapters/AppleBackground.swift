import Foundation
import MailDomain

extension AppleSession {
  public func pushRoute(_ hint: String) -> MailboxScope.Connection.ID? {
    (try? vault.pushRoute(hint)).flatMap(MailboxScope.Connection.ID.init)
  }

  public func registerPush(_ token: Data?) async throws {
    guard let topic = Bundle.main.object(forInfoDictionaryKey: "UnwiredGmailTopic") as? String
    else { return }
    try await run { try await vault.registerPush(token, topic: topic) }
  }

  public func holdDelivery(_ expire: @escaping @MainActor () -> Void) -> Bool {
    vault.holdDelivery(expire)
  }

  public func releaseDelivery() { vault.releaseDelivery() }
}
