import MailDomain

/// What the form for a saved mailbox's new password asks and says on every platform.
extension IMAPRepair {
  /// Only these providers have a name here. Both require an app-specific password, which signs in
  /// to both of their servers.
  private var provider: String? {
    switch setup.host {
    case "imap.mail.me.com": "imap.providers.icloud"
    case "imap.fastmail.com": "imap.providers.fastmail"
    default: nil
    }
  }

  public var asksForSMTPPassword: Bool {
    switch (setup.host, setup.smtpHost) {
    case ("imap.mail.me.com", "smtp.mail.me.com"), ("imap.fastmail.com", "smtp.fastmail.com"):
      separateSMTPPassword
    default: true
    }
  }

  public func title(_ catalog: InterfaceCatalog) -> String {
    catalog.text(provider ?? "imap.providers.other")
  }

  /// The servers stay as they are, so the notes name them.
  public func notes(_ catalog: InterfaceCatalog) -> [String] {
    [
      provider.map { catalog.text("imap.appPassword", values: ["provider": catalog.text($0)]) },
      catalog.text("imap.review", values: ["host": setup.host, "port": String(setup.port)]),
      catalog.text(
        "imap.sendingReview." + (setup.startTLS ? "starttls" : "tls"),
        values: ["host": setup.smtpHost, "port": String(setup.smtpPort)]),
    ].compactMap(\.self)
  }
}

/// How signing in to a mail server ended, as its form shows it.
public enum IMAPSignInOutcome: Equatable {
  case connected, cancelled
  case failed(String)

  /// `provider` is the Product Sign-In of the account that asked.
  public init(
    _ result: Result<SessionState, any Error>, provider: ProductProvider, catalog: InterfaceCatalog
  ) {
    var reason = "failed"
    var options = [String: String]()
    var key = "imap.failure."
    switch result {
    // The first connection reports a refusal as its setup reason instead of throwing.
    case .success(.account(let after)):
      guard let setupReason = after.setupReason else { self = .connected; return }
      reason = setupReason
      // Product Sign-In could not be confirmed, so no mail server was contacted.
      if reason == "unavailable" || reason == "interrupted" {
        key = "registration.mailboxNeeded."
        options["provider"] = catalog.text("providers." + provider.rawValue)
      }
    case .success: self = .connected; return
    case .failure(SessionFailure.invalidIdentity), .failure(SessionFailure.busy),
      .failure(SessionFailure.locked):
      self = .failed(catalog.text("registration.setupFailed"))
      return
    case .failure(let failure): reason = (failure as? SessionFailure)?.rawValue ?? reason
    }
    if reason == SessionFailure.cancelled.rawValue { self = .cancelled; return }
    let message = catalog.text(key + reason, values: options)
    self = .failed(message == key + reason ? catalog.text("imap.failure.failed") : message)
  }
}
