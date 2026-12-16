public enum AssistanceFailure: String, Error {
  case ineligible = "device-ineligible"
  case disabled = "assistance-disabled"
  case notReady = "model-not-ready"
  case locale = "unsupported-locale"
  case language = "unsupported-language"
  case clarification = "needs-clarification"
  case notInstalled = "not-installed"
  case unsupportedPair = "unsupported-pair"
  case unidentified = "unidentified-language"
  case sameLanguage = "same-language"
  case refused, cancelled, unavailable, tooLong, image, empty
}

public struct TranslationLanguage: Equatable, Sendable {
  public let code, name: String
  public init(code: String, name: String) {
    self.code = code
    self.name = name
  }
}

// No identity, storage, tools or transport are supplied to either model.
public protocol MailAssistanceEngine: Sendable {
  func checkAvailability() async throws
  func generate(_ input: String) async throws -> String
}

public protocol MailTranslation: Sendable {
  func languages() async -> [TranslationLanguage]
  func translate(_ text: String, to target: String) async throws -> (source: String, text: String)
}

@MainActor public protocol AssistanceStore {
  var accountID: String { get }
  func enabled(profile: String, mailbox: MailboxScope?) throws -> Bool
  func saveAssistance(enabling profile: String?, withdrawing: Set<String>) throws
}
