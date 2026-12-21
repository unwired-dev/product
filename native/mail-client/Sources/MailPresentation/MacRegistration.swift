import MailDomain

/// The Mac reads registration independently of the mail workers. A failed read never offers
/// a new sign-in, and even a matching set of zero workers cannot finish initial setup.
public enum MacRegistration: Equatable {
  case opening, unavailable
  case setup(SessionState)
  case inbox(AccountSession)

  public init(read: () throws -> SessionState?) {
    do {
      guard let state = try read() else { self = .unavailable; return }
      if case .account(let account) = state, !account.pendingDevice,
        !account.mailboxes.isEmpty || account.lastMailboxRemoved
      {
        self = .inbox(account)
      } else {
        self = .setup(state)
      }
    } catch { self = .unavailable }
  }
}
