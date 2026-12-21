#if PILOT_TESTING
  import MailDomain
  import MailEngine
  import MailPresentation
  import MailScenarios
  import SwiftUI

  // The Inbox shows the mail that the project was generated with. See `--mobile-fixtures`.
  #Preview("Inbox") { MobileWindow() }
  #Preview("Sign In") { MobileAccount.fixture("signin") }
  #Preview("Connect") { MobileAccount.fixture("connect") }
  #Preview("Settings") { MobileWindow(settings: true) }

  #Preview("Rewrite") { WritingPreview(sample: .kept) }
  #Preview("Changed details") { WritingPreview(sample: .changed) }
  #Preview("Clarification") { WritingPreview(sample: .clarification) }
  #Preview("Generating") { WritingPreview(sample: .progress) }
  #Preview("Generated draft") { WritingPreview(sample: .draft) }
  #Preview("Suggested reply") { WritingPreview(sample: .reply) }
  #Preview("Try Again") { WritingPreview(sample: .failed) }

  private enum WritingSample: MailAssistanceEngine, MailTranslation {
    case kept, changed, clarification, progress, draft, reply, failed

    var action: DraftAssistance {
      switch self {
      case .progress, .draft: .generate("Confirm dinner")
      case .reply, .failed: .reply
      default: .edit(.shorten)
      }
    }

    nonisolated func checkAvailability() async throws {}

    nonisolated func generate(_ input: String) async throws -> String {
      switch self {
      case .kept: return "Booked dinner for Saturday at 8 pm."
      case .changed: return "Booked dinner for Friday at 7 pm."
      case .clarification: throw AssistanceFailure.clarification
      case .progress: try await Task.sleep(for: .seconds(60))
      case .failed: throw AssistanceFailure.unavailable
      case .draft, .reply: break
      }
      return "Hi Ana,\nSaturday works for me. I’ll book dinner for 8 pm.\nMara"
    }

    nonisolated func languages() async -> [TranslationLanguage] {
      [.init(code: "de", name: "German"), .init(code: "es", name: "Spanish")]
    }

    nonisolated func translate(_ text: String, to target: String) async throws
      -> (source: String, text: String)
    {
      guard target == "de" else { throw AssistanceFailure.unsupportedPair }
      return ("en", "Ich habe für Samstag um 20 Uhr reserviert.")
    }
  }

  private struct WritingPreview: View {
    let sample: WritingSample
    @State private var model: ComposerModel?
    @Environment(\.horizontalSizeClass) private var size

    var body: some View {
      Color.clear.composer(
        $model, readerWidth: .infinity, catalog: InterfaceCatalog(),
        focus: { _ in Task { model?.assist(sample.action) } },
        sheetGuard: { _ in EmptyView() }
      ).task {
        let store = ScenarioDrafts()
        let repository = DraftRepository(store, automaticSync: false)
        let sender = Draft.Sender(connection: "home", address: "mara@example.org")
        var draft = sender.response(
          .reply, message: "one", subject: "Dinner", headers: ["from": "Ana <ana@example.org>"],
          received: "Today", readable: "Could you book a table for Saturday?")
        draft.body = Draft.paragraphs("I booked dinner for Saturday at 8 pm.")
        let settings = DesignAssistance(accountID: store.accountID)
        do {
          _ = try await repository.create(draft, profile: "personal")
          model = ComposerModel(
            session: try await repository.open(id: draft.id, profile: "personal"),
            senders: [sender],
            assistance: AssistanceSettings(settings, model: sample, translation: sample),
            compact: size == .compact
          ) { _ in throw DraftFailure.unavailable }
        } catch { assertionFailure("Could not open the sample draft") }
      }
    }
  }
#endif
