import MailDomain
import MailEngine
import MailPresentation
import Testing

@MainActor private final class Codes: AliasVerifying {
  final class Code: AliasCode {
    var replies: [Result<AliasOutcome, SessionFailure>] = []
    var entries = [String]()
    var canceled = false
    var waits: CheckedContinuation<Void, Never>?
    var held = false

    func verify(_ code: String) async throws -> AliasOutcome {
      entries.append(code)
      if held { await withCheckedContinuation { waits = $0 } }
      return try replies.removeFirst().get()
    }
    func cancel() { canceled = true }
  }

  var sends: [Result<Code, SessionFailure>] = []
  var requests = [String]()
  var renewals = 0
  var renewal: SessionFailure?
  var onSend: (() -> Void)?

  func send(to alias: String, in scope: MailboxScope) async throws -> any AliasCode {
    requests.append(alias + " " + scope.connection.id.rawValue)
    onSend?()
    return try sends.removeFirst().get()
  }
  func renewSignIn() async throws {
    renewals += 1
    if let renewal { throw renewal }
  }
}

@MainActor struct AliasVerificationTests {
  private let codes = Codes()
  private let icloud = AliasVerificationModel.Connection(
    scope: MailboxScope(
      account: "account", connection: "icloud", epoch: "epoch", generation: "current",
      profile: "default"),
    address: "mara@icloud.com", provider: "iCloud Mail")

  private func sheet(_ verified: @escaping (Draft.Sender, MailboxScope) -> Void = { _, _ in })
    throws -> AliasVerificationModel
  {
    let model = try #require(
      AliasVerificationModel(connections: [icloud], service: codes, verified: verified))
    model.address = " studio@novak.cz "
    return model
  }

  private func send(_ model: AliasVerificationModel) async -> Codes.Code {
    let code = Codes.Code()
    codes.sends.append(.success(code))
    model.send()
    await model.task?.value
    return code
  }

  @Test func matchingCodeListsTheAlias() async throws {
    var listed = [String]()
    let model = try sheet { listed.append($0.address + " " + $1.connection.id.rawValue) }
    codes.onSend = { #expect(model.step == .sending && !model.canSend) }
    let code = await send(model)
    #expect(codes.requests == ["studio@novak.cz icloud"])
    #expect(model.status == "aliasVerification.sent" && !model.rejected && !model.finished)
    #expect(model.step == .code && model.canVerify)
    model.verify()
    #expect(model.step == .code && code.entries.isEmpty, "An empty entry must not use an attempt")
    code.replies = [.success(.mismatch), .success(.verified)]
    model.entry = "481920"
    model.verify()
    #expect(model.step == .verifying && !model.canVerify)
    await model.task?.value
    #expect(model.failure == .mismatch && model.canVerify && listed.isEmpty)
    #expect(model.status == "aliasVerification.mismatch" && model.rejected)
    model.entry = "481 921"
    model.verify()
    #expect(model.failure == nil)
    await model.task?.value
    #expect(code.entries == ["481920", "481921"])
    #expect(listed == ["studio@novak.cz icloud"] && model.finished)
    let unanswered = await model.settled()
    #expect(!unanswered)
  }

  @Test(arguments: [AliasOutcome.expired, .exhausted])
  func deadCodeNeedsANewMessage(outcome: AliasOutcome) async throws {
    let model = try sheet()
    let first = await send(model)
    first.replies = [.success(outcome)]
    model.entry = "481920"
    model.verify()
    await model.task?.value
    #expect(model.failure == (outcome == .expired ? .expired : .exhausted))
    #expect(!model.canVerify && model.canSend)
    let second = await send(model)
    #expect(model.failure == nil && model.entry.isEmpty && model.canVerify)
    _ = await send(model)
    #expect(second.canceled, "Send Again must stop the earlier code")
  }

  @Test func addressMustBeAnotherSendableAddress() throws {
    let model = try sheet()
    #expect(model.canSend)
    for address in ["", "studio", "MARA@icloud.com", "a@b.cz\r\nBcc: c@d.cz"] {
      model.address = address
      #expect(!model.canSend)
      model.send()
    }
    #expect(codes.requests.isEmpty)
    #expect(AliasVerificationModel(connections: [], service: codes) { _, _ in } == nil)
  }

  @Test func onlySignedInConnectionsOtherThanGmailCanSend() {
    let choices = ["gmail", "icloud", "work", "old"].map { id in
      (
        scope: MailboxScope(
          account: "account", connection: .init(stringLiteral: id), epoch: "epoch",
          generation: "current", profile: "default"),
        sender: Draft.Sender(connection: .init(stringLiteral: id), address: id + "@novak.cz"),
        provider: id, aliases: [Draft.Sender]()
      )
    }
    let connections = AliasVerificationModel.connections(
      choices,
      mailboxes: [
        .init(id: "gmail", consent: .gmail, access: .verified),
        .init(id: "icloud", consent: nil, access: .verified),
        .init(id: "work", consent: .microsoft, access: .verified),
        .init(id: "old", consent: .microsoft, access: .authorizationRequired),
      ])
    #expect(connections.map(\.address) == ["icloud@novak.cz", "work@novak.cz"])
  }

  @Test func failedMessageReturnsToTheAddress() async throws {
    let model = try sheet()
    codes.sends = [.failure(.offline)]
    model.send()
    await model.task?.value
    #expect(model.step == .address && model.failure == .notSent && model.canSend)
    #expect(model.alias == "studio@novak.cz")
  }

  @Test func expiredSignInIsRenewedOnceForTheMessageAndTheSave() async throws {
    var listed = 0
    let model = try sheet { _, _ in listed += 1 }
    codes.sends = [.failure(.staleAuthentication)]
    let code = await send(model)
    #expect(codes.renewals == 1 && model.step == .code)
    code.replies = [.failure(.staleAuthentication), .success(.verified)]
    model.entry = "481920"
    model.verify()
    await model.task?.value
    #expect(codes.renewals == 2 && listed == 1)
    codes.sends = [.failure(.staleAuthentication)]
    codes.renewal = .cancelled
    model.send()
    await model.task?.value
    #expect(model.step == .address && model.failure == nil, "A canceled sign-in is no failure")
  }

  @Test func lostReplyKeepsTheCodeAndReadsTheAliasesAgain() async throws {
    var listed = 0
    let model = try sheet { _, _ in listed += 1 }
    let code = await send(model)
    code.replies = [.failure(.offline), .success(.verified)]
    model.entry = "481920"
    model.verify()
    await model.task?.value
    #expect(
      model.failure == .notSaved && !model.rejected && !model.finished && model.entry == "481920"
        && model.canVerify)
    let unanswered = await model.settled()
    #expect(unanswered)
    model.verify()
    await model.task?.value
    let settled = await model.settled()
    #expect(listed == 1 && !settled)
  }

  @Test func closingCancelsAMessageStillBeingSentAndAnEnteredCode() async throws {
    let sending = try sheet()
    codes.onSend = { sending.close() }
    let late = await send(sending)
    #expect(late.canceled && !sending.canVerify)
    codes.onSend = nil

    var listed = 0
    let model = try sheet { _, _ in listed += 1 }
    let code = await send(model)
    code.held = true
    code.replies = [.failure(.unavailable)]
    model.entry = "481920"
    model.verify()
    while code.waits == nil { await Task.yield() }
    model.close()
    #expect(code.canceled && model.entry.isEmpty)
    code.waits?.resume()
    let unanswered = await model.settled()
    #expect(unanswered && listed == 0)
    model.send()
    #expect(codes.requests.count == 2)
  }
}
