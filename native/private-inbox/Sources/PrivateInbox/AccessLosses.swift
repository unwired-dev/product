import Foundation
import Synchronization

/// Hears at once when any operation finds that this device has no access to a connection's mail,
/// also when the caller of that operation does not learn why it failed.
public final class AccessLosses: Sendable {
  private let observers = Mutex([@Sendable () -> Void]())

  public func observe(_ observer: @escaping @Sendable () -> Void) {
    observers.withLock { $0.append(observer) }
  }

  fileprivate func report() {
    for observer in observers.withLock({ $0 }) { observer() }
  }
}

extension RegistrationStore {
  struct AccessHandle {
    let connection: String
    weak var losses: AccessLosses?
  }

  func accessLosses(of connection: String) -> AccessLosses {
    let losses = AccessLosses()
    accessHandles.removeAll { $0.losses == nil }
    accessHandles.append(.init(connection: connection, losses: losses))
    return losses
  }

  /// Without a connection, the device has lost access to all of them.
  func loseAccess(to connection: String? = nil) {
    for handle in accessHandles where connection == nil || handle.connection == connection {
      handle.losses?.report()
    }
  }

  /// An error that names no connection tells only of a device that is locked or removed.
  func loseAccess(to connection: String? = nil, after error: any Error) {
    switch error {
    case PrivateInboxError.locked, GmailMailboxAccess.AuthorizationFailure.deviceRevoked:
      loseAccess()
    case PrivateInboxError.mailboxInvalidated, RegistrationError.gmailUnavailable,
      RegistrationError.declined, RegistrationError.invalidIdentity, ImapFailure.authentication,
      GmailMailboxAccess.AuthorizationFailure.grantRefused:
      if let connection { loseAccess(to: connection) }
    default:
      // Google refused to renew the grant.
      if let connection, (error as NSError).domain == "org.openid.appauth.oauth_token" {
        loseAccess(to: connection)
      }
    }
  }

  /// Asks the connection's provider, and tells of a refusal at once: the caller can then wait for the
  /// gate for as long as a sign-in stays open. A refusal counts even when a closed reader or the
  /// connection cuts its text off. The token endpoint refuses a grant with 400.
  func asking<Value>(
    _ connection: String,
    cutOff refuses: @escaping @Sendable (Int) -> Bool = { [400, 401, 403].contains($0) },
    _ work: () async throws -> Value
  ) async throws -> Value {
    do {
      return try await GmailTransport.$cutOff.withValue({ [weak self] status in
        if refuses(status) { self?.loseAccess(to: connection) }
      }) { try await work() }
    } catch {
      loseAccess(to: connection, after: error)
      throw error
    }
  }

  /// A renewed grant can leave out the mail. The next request then fails, if one still follows.
  private func renewed(_ grant: MailboxGrant, _ connection: String) {
    if !grant.readsMail { loseAccess(to: connection) }
  }

  func renewedMicrosoft(
    _ connection: String, credential: Data
  ) async throws -> MicrosoftMailIdentity {
    try await asking(connection) {
      let identity = try await microsoftProvider().refresh(credential)
      renewed(.microsoft(identity), connection)
      return identity
    }
  }

  /// Another account's grant is a refusal too.
  func renewedGoogle(
    _ connection: String, credential: Data, subject: String
  ) async throws -> GoogleRegistrationIdentity {
    try await asking(connection) {
      let identity = try await provider.refresh(credential)
      guard identity.subject == subject else { throw RegistrationError.invalidIdentity }
      renewed(.google(identity), connection)
      return identity
    }
  }

  /// One request for mail. `refuses` gets no text when the answer was cut off.
  func mailReply(
    _ connection: String, refuses: @escaping @Sendable (Int, Data?) -> Bool,
    _ request: () async throws -> (Int, Data)
  ) async throws -> (Int, Data) {
    try await asking(connection, cutOff: { refuses($0, nil) }) {
      let (status, data) = try await request()
      if refuses(status, data) { loseAccess(to: connection) }
      return (status, data)
    }
  }

  func refused(_ connection: String) -> RegistrationError {
    loseAccess(to: connection)
    return .gmailUnavailable
  }
}

/// The registration's Keychain. Any use of it can be the first to find the device locked.
@MainActor struct RegistrationKeychain {
  let store: RegistrationStore

  func read(_ account: String) throws -> Data? { try use { try $0.read(account) } }
  func save(_ data: Data, account: String) throws {
    try use { try $0.save(data, account: account) }
  }
  func remove(_ account: String) throws { try use { try $0.remove(account) } }

  func use<Value>(_ work: (DeviceKeychain) throws -> Value) throws -> Value {
    do { return try work(store.keychain) } catch {
      store.loseAccess(after: error)
      throw error
    }
  }
}

extension RegistrationStore {
  var keys: RegistrationKeychain { .init(store: self) }
}
