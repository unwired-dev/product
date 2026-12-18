import Foundation
import MailDomain
import PrivateInbox

extension AppleSession {
  public func assistance(account: MailboxScope.Account) throws -> some AssistanceStore {
    try read { AppleConsent(accountID: account.id, access: try vault.drafts(account: account.id)) }
  }
}

private struct AppleConsent: AssistanceStore {
  let accountID: String
  let access: DraftAccess

  func enabled(profile: String, mailbox: MailboxScope?) throws -> Bool {
    do {
      return try access.assistanceEnabled(
        profile: profile, connection: mailbox?.connection.id.rawValue,
        generation: mailbox?.generation)
    } catch { throw failure(error) }
  }

  func saveAssistance(enabling profile: String?, withdrawing: Set<String>) throws {
    try access.saveAssistance(enabling: profile, withdrawing: withdrawing)
  }
}

extension AssistanceFailure {
  fileprivate init(_ failure: LocalMailModels.Failure) {
    self =
      switch failure {
      case .ineligible: .ineligible
      case .disabled: .disabled
      case .notReady: .notReady
      case .locale: .locale
      case .language: .language
      case .clarification: .clarification
      case .notInstalled: .notInstalled
      case .unsupportedPair: .unsupportedPair
      case .unidentified: .unidentified
      case .sameLanguage: .sameLanguage
      case .refused: .refused
      case .cancelled: .cancelled
      case .unavailable: .unavailable
      }
  }
}

public struct AppleAssistance: MailAssistanceEngine, MailTranslation {
  public init() {}

  public func checkAvailability() async throws {
    if let reason = LocalMailModels.unavailable() { throw AssistanceFailure(reason) }
  }

  public func generate(_ input: String) async throws -> String {
    guard let fields = try? JSONDecoder().decode([String: String].self, from: Data(input.utf8)),
      let name = fields["operation"], let operation = LocalMailModels.Operation(rawValue: name)
    else { throw AssistanceFailure.unavailable }
    try Task.checkCancellation()
    do { return try await LocalMailModels.generate(operation, input) } catch {
      throw AssistanceFailure(LocalMailModels.failure(error))
    }
  }

  public func languages() async -> [TranslationLanguage] {
    await LocalMailModels.languages().map { TranslationLanguage(code: $0.code, name: $0.name) }
  }

  public func translate(_ text: String, to target: String) async throws -> (
    source: String, text: String
  ) {
    try Task.checkCancellation()
    do {
      return try await LocalMailModels.translation(text, to: Locale.Language(identifier: target))
    } catch {
      throw AssistanceFailure(LocalMailModels.failure(error))
    }
  }
}
