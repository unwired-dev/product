import Foundation
import MailDomain
import MailEngine
import Observation

/// The Verify Alias sheet, from the address to the saved alias. Closing it cancels the attempt.
@Observable public final class AliasVerificationModel: Identifiable {
  public struct Connection: Equatable {
    public let scope: MailboxScope
    public let address: String
    public let provider: String

    public init(scope: MailboxScope, address: String, provider: String) {
      self.scope = scope
      self.address = address
      self.provider = provider
    }
  }

  public enum Step { case address, sending, code, verifying }
  public enum Failure: String {
    case notSent, mismatch, expired, exhausted, notSaved
    /// The catalog key of its message.
    public var message: String { "aliasVerification." + rawValue }
  }

  public let connections: [Connection]
  public var address = ""
  public var scope: MailboxScope
  public var entry = ""
  public private(set) var step = Step.address
  public private(set) var failure: Failure?
  /// The alias is saved and listed, so the sheet can close.
  public private(set) var finished = false
  // A save got no definite answer, so the alias may already be verified.
  private var unanswered = false
  package private(set) var task: Task<Void, Never>?
  private let service: any AliasVerifying
  private let verified: (Draft.Sender, MailboxScope) -> Void
  private var code: (any AliasCode)?
  private var closed = false

  /// Nil without a connection to send with.
  public init?(
    connections: [Connection], service: any AliasVerifying,
    verified: @escaping (Draft.Sender, MailboxScope) -> Void
  ) {
    guard let first = connections.first else { return nil }
    self.connections = connections
    self.service = service
    self.verified = verified
    scope = first.scope
  }

  /// The connections that can send a code. Gmail lists its own accepted aliases instead, and a
  /// connection that needs sign-in cannot send.
  public static func connections(
    _ choices: [(
      scope: MailboxScope, sender: Draft.Sender, provider: String, aliases: [Draft.Sender]
    )], mailboxes: [SessionMailbox]
  ) -> [Connection] {
    choices.filter { choice in
      mailboxes.contains {
        $0.id == choice.scope.connection.id && $0.consent != .gmail && $0.access == .verified
      }
    }.map { Connection(scope: $0.scope, address: $0.sender.address, provider: $0.provider) }
  }

  public var alias: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
  public var busy: Bool { step == .sending || step == .verifying }
  public var connection: Connection? { connections.first { $0.scope == scope } }

  public var canSend: Bool {
    !busy && Draft.Recipient.sendable(alias)
      && alias.lowercased() != connection?.address.lowercased()
  }
  public var canVerify: Bool { step == .code && code != nil }
  /// A message is out, so the sheet asks for its code.
  public var sent: Bool { step == .code || step == .verifying }
  /// The entered code is wrong or no longer works.
  public var rejected: Bool { sent && failure != nil && failure != .notSaved }
  /// The catalog key of the line under the fields.
  public var status: String? {
    if let failure { return failure.message }
    if step == .sending { return "aliasVerification.sending" }
    return sent ? "aliasVerification.sent" : nil
  }

  /// Sends a first or a new code. Any earlier code stops working.
  public func send() {
    guard !closed, canSend else { return }
    let (alias, scope) = (alias, scope)
    code?.cancel()
    code = nil
    entry = ""
    failure = nil
    step = .sending
    task = Task {
      do {
        let sent = try await signedIn { try await service.send(to: alias, in: scope) }
        guard !closed else { return sent.cancel() }
        code = sent
        step = .code
      } catch {
        step = .address
        fail(error, as: .notSent)
      }
    }
  }

  public func verify() {
    let entry = entry.filter { !$0.isWhitespace }
    guard !closed, canVerify, let code, !entry.isEmpty else { return }
    let sender = Draft.Sender(connection: scope.connection.id, address: alias)
    failure = nil
    step = .verifying
    task = Task {
      do {
        let outcome = try await signedIn { try await code.verify(entry) }
        step = .code
        switch outcome {
        case .verified:
          // It is saved, even if the sheet closed before this answer.
          unanswered = false
          verified(sender, scope)
          finished = true
        case .mismatch: failure = .mismatch
        case .expired: stop(.expired)
        case .exhausted: stop(.exhausted)
        }
      } catch {
        step = .code
        unanswered = true
        fail(error, as: .notSaved)
      }
    }
  }

  public func close() {
    closed = true
    task?.cancel()
    code?.cancel()
    code = nil
    entry = ""
  }

  /// Waits for the last request of a closed sheet. True if a save got no definite answer, so the
  /// caller must read the aliases again.
  public func settled() async -> Bool {
    await task?.value
    return unanswered
  }

  private func stop(_ reason: Failure) {
    code = nil
    failure = reason
  }

  private func fail(_ error: any Error, as reason: Failure) {
    if case SessionFailure.cancelled = error { return }
    failure = reason
  }

  private func signedIn<Value>(_ work: () async throws -> Value) async throws -> Value {
    do { return try await work() } catch SessionFailure.staleAuthentication {
      try await service.renewSignIn()
      try Task.checkCancellation()
      return try await work()
    }
  }
}
