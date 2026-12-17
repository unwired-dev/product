import Foundation

extension SessionVault {
  public func pushRoute(_ hint: String) throws -> String? {
    let lookup = try store.mailboxRoutes(now: Date.now.timeIntervalSince1970 * 1000)
    return (lookup["routes"] as? [String: String])?[hint]
  }

  public func registerPush(_ token: Data?, topic: String) async throws {
    await beginRestoration()
    defer { endCommand() }
    if let token { store.wakes.device = PushDevice(token: token) }
    try await store.pushDeviceChanged(
      device: store.wakes.device, topic: topic,
      now: Date.now.timeIntervalSince1970 * 1000)
  }

  public func holdDelivery(_ expire: @escaping @MainActor () -> Void) -> Bool {
    DeliveryExecution.shared.hold { released in if !released { expire() } }
    return DeliveryExecution.shared.held
  }

  public func releaseDelivery() { DeliveryExecution.shared.release() }
}
