import MailDomain

/// Synthetic Mail Assistance for the Mac design pilot: enabled for the Personal Profile on this
/// device, with a fixed summary of the Lisbon message. Every other request fails. Nothing runs
/// until the person chooses Summarize.
@MainActor
public final class DesignAssistance: AssistanceStore, MailAssistanceEngine,
  MailTranslation
{
  public let accountID: String
  private var enabled: Set<String> = [MacInboxFixture.personal.rawValue]

  public init(accountID: String) { self.accountID = accountID }

  public func enabled(profile: String, mailbox: MailboxScope?) -> Bool {
    enabled.contains(profile)
  }

  public func saveAssistance(enabling profile: String?, withdrawing: Set<String>) {
    enabled.subtract(withdrawing)
    if let profile { enabled.insert(profile) }
  }

  public nonisolated func checkAvailability() async throws {}

  public nonisolated func generate(_ input: String) async throws -> String {
    guard input.contains("Lisbon weekend") else { throw AssistanceFailure.unavailable }
    return "Flights are booked for Friday 23 October at 07:05. Ana reserved the apartment in "
      + "Alfama. She needs you to book Saturday dinner before Wednesday."
  }

  public nonisolated func languages() async -> [TranslationLanguage] { [] }

  public nonisolated func translate(_ text: String, to target: String) async throws -> (
    source: String, text: String
  ) { throw AssistanceFailure.unavailable }
}
