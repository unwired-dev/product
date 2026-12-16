import Foundation
import React

@objc(UnwiredPrivateInbox)
final class UnwiredPrivateInbox: NSObject {
  @objc static func requiresMainQueueSetup() -> Bool { false }

  private func perform(
    _ resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock,
    operation: @escaping @Sendable (PrivateInboxStore) throws -> String
  ) {
    Task { @MainActor in
      do {
        let storage = try await PrivateInboxStore.applicationStore()
        guard storage.isProtectedDataAvailable() else { throw PrivateInboxError.locked }
        let result: Result<String, any Error> = await withCheckedContinuation { continuation in
          PrivateInboxStore.queue.async {
            continuation.resume(returning: Result { try operation(storage) })
          }
        }
        guard storage.isProtectedDataAvailable() else { throw PrivateInboxError.locked }
        resolve(try result.get())
      } catch PrivateInboxError.locked {
        reject("locked", "Private storage is locked.", nil)
      } catch { reject("unavailable", "Private storage could not be opened or saved.", nil) }
    }
  }

  @objc(open:resolver:rejecter:)
  func open(
    _ seed: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform(resolve, reject: reject) { try $0.open(seed: seed) }
  }

  @objc(setUnread:unread:resolver:rejecter:)
  func setUnread(
    _ id: String, unread: Bool, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform(resolve, reject: reject) { try $0.setUnread(id: id, unread: unread) }
  }
}
