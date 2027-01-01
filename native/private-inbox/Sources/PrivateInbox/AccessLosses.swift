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
      GmailMailboxAccess.AuthorizationFailure.grantRefused:
      if let connection { loseAccess(to: connection) }
    default: break
    }
  }

  func refused(_ connection: String) -> RegistrationError {
    loseAccess(to: connection)
    return .gmailUnavailable
  }
}
