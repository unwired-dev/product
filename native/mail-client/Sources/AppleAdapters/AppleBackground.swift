import Foundation
import MailDomain

extension AppleSession {
  public func pushRoute(_ hint: String) -> String? { try? vault.pushRoute(hint) }

  public func registerPush(_ token: Data? = nil) async {
    guard let topic = Bundle.main.object(forInfoDictionaryKey: "UnwiredGmailTopic") as? String
    else { return }
    try? await vault.registerPush(token, topic: topic)
  }

  public func holdDelivery(_ expire: @escaping @MainActor () -> Void) -> Bool {
    vault.holdDelivery(expire)
  }

  public func releaseDelivery() { vault.releaseDelivery() }
}
