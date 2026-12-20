import MailDomain

/// Only the system's protected-data signal establishes that the device is locked.
public enum MobileSession: Equatable {
  case opening, locked, unavailable
  case ready(SessionState)

  public init(protectedDataAvailable: Bool, read: () throws -> SessionState?) {
    guard protectedDataAvailable else { self = .locked; return }
    do {
      guard let state = try read() else { self = .unavailable; return }
      self = .ready(state)
    } catch { self = .unavailable }
  }

  public var state: SessionState? {
    guard case .ready(let state) = self else { return nil }
    return state
  }
}
