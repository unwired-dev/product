import Foundation
import MailDomain
import Observation

/// Shared by the windows of one admitted account. A failed withdrawal stays effective until reload.
@MainActor @Observable public final class AssistanceSettings {
  private let store: any AssistanceStore
  fileprivate let model: any MailAssistanceEngine
  fileprivate let translation: any MailTranslation
  private var withdrawn = Set<String>()
  private var retired = false
  private let sessions = NSHashTable<AssistanceSession>.weakObjects()

  public init(
    _ store: any AssistanceStore, model: any MailAssistanceEngine, translation: any MailTranslation,
    replacing previous: AssistanceSettings? = nil
  ) {
    self.store = store
    self.model = model
    self.translation = translation
    if let previous, previous.accountID == store.accountID { withdrawn = previous.withdrawn }
    previous?.retire()
  }

  public var accountID: String { store.accountID }

  /// A store that cannot be read counts as off. `unavailability` and `refresh` tell the two apart.
  public func enabled(profile: String, mailbox: MailboxScope? = nil) -> Bool {
    guard !retired, !withdrawn.contains(profile) else { return false }
    if let mailbox, mailbox.account.id != accountID || mailbox.profile != profile { return false }
    return (try? store.enabled(profile: profile, mailbox: mailbox)) == true
  }

  /// Nil means the choice can be read and the on-device models can run now. Nothing is sent to them.
  public func unavailability() async -> AssistanceFailure? {
    guard !retired, (try? store.enabled(profile: "default", mailbox: nil)) != nil else {
      return .unavailable
    }
    do { try await model.checkAvailability() } catch {
      return error as? AssistanceFailure ?? .unavailable
    }
    return nil
  }

  public func setEnabled(_ enabled: Bool, profile: String) throws {
    // A withdrawal holds even when it cannot be saved, so a replacement can still save it.
    if !enabled {
      withdrawn.insert(profile)
      for session in sessions.allObjects where session.profile == profile { session.cancel() }
    }
    guard !retired else { throw AssistanceFailure.unavailable }
    do { try store.saveAssistance(enabling: enabled ? profile : nil, withdrawing: withdrawn) } catch
    { throw AssistanceFailure.unavailable }
    withdrawn.removeAll()
  }

  /// Throws `invalidated` when a changed registration or Profile projection requires a fresh vault
  /// handle. Any other failure ends the running requests and keeps this handle for the next refresh.
  public func refresh() throws {
    guard !retired else { throw MailboxFailure.invalidated }
    do { _ = try store.enabled(profile: "default", mailbox: nil) } catch {
      if error as? MailboxFailure == .invalidated { retire() } else { cancel() }
      throw error
    }
    for session in sessions.allObjects where !session.canRetainResult { session.cancel() }
  }

  public func cancel() {
    for session in sessions.allObjects { session.cancel() }
  }

  public func retire() {
    retired = true
    cancel()
  }

  public func session(
    profile: String, mailbox: MailboxScope? = nil,
    current: @escaping @MainActor () -> Bool = { true }
  ) -> AssistanceSession {
    let session = AssistanceSession(self, profile: profile, mailbox: mailbox, current: current)
    sessions.add(session)
    return session
  }
}

/// One explicit request per reader, composer or Settings panel. No input cache or transcript.
@MainActor @Observable public final class AssistanceSession {
  public struct Preview: Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let omitted: Bool
    public let source, target: String?
    let range: Range<Int>?
    package let details: DraftDetailCheck?
  }

  public enum State: Equatable, Sendable {
    case idle, working, available, languages([TranslationLanguage]), preview(Preview), failed(
      AssistanceFailure)
  }

  fileprivate let profile: String
  private let settings: AssistanceSettings
  private let mailbox: MailboxScope?
  private let current: @MainActor () -> Bool

  // Only an edit tool can leave a dropped-result or Undo notice. The notice
  // retains the tool, never the text or the discarded preview.
  package struct Rewrite: Equatable {
    package enum Phase: Equatable {
      case working, failed(AssistanceFailure), preview(Preview), dropped, applied
    }

    package let id = UUID()
    package let tool: WritingTool
    package let phase: Phase
  }

  private var review: Rewrite?

  // A dropped notice has no draft content. Preserve it across rejected native
  // input, but still require a matching editor for every new request.
  var editorCurrent: @MainActor () -> Bool = { true }

  fileprivate var canRetainResult: Bool {
    (review?.phase == .dropped || editorCurrent()) && authorized
  }

  package var rewrite: Rewrite? {
    if review != nil && !canRetainResult { cancel() }
    return review
  }

  private func reviewResult(for tool: WritingTool) {
    switch result {
    case .working: review = Rewrite(tool: tool, phase: .working)
    case .failed(let reason): review = Rewrite(tool: tool, phase: .failed(reason))
    case .preview(let preview): review = Rewrite(tool: tool, phase: .preview(preview))
    default: review = nil
    }
  }

  package func draftChanged(bodyChanged: Bool) {
    let previous = review
    cancel()
    guard bodyChanged, let previous else { return }
    switch previous.phase {
    case .working, .preview: review = Rewrite(tool: previous.tool, phase: .dropped)
    case .dropped: review = previous
    case .failed, .applied: break
    }
  }

  package func applied(_ tool: WritingTool) {
    guard enabled else { return }
    review = Rewrite(tool: tool, phase: .applied)
  }

  private var result = State.idle {
    didSet {
      if let tool = review?.tool { reviewResult(for: tool) }
    }
  }
  @ObservationIgnored private(set) var task: Task<Void, Never>?

  fileprivate init(
    _ settings: AssistanceSettings, profile: String, mailbox: MailboxScope?,
    current: @escaping @MainActor () -> Bool
  ) {
    self.settings = settings
    self.profile = profile
    self.mailbox = mailbox
    self.current = current
  }

  isolated deinit { task?.cancel() }

  private var authorized: Bool { current() && settings.enabled(profile: profile, mailbox: mailbox) }
  public var enabled: Bool { editorCurrent() && authorized }

  public var state: State {
    if result != .idle && !enabled { cancel() }
    return result
  }

  public func cancel() {
    task?.cancel()
    task = nil
    result = .idle
  }

  public func checkAvailability() {
    start { [model = settings.model] in
      try await model.checkAvailability()
      return .available
    }
  }

  public func languages() {
    start { [translation = settings.translation] in
      let list = await translation.languages()
      guard list.count <= 500,
        list.allSatisfy({ Self.language($0.code) && (1...100).contains($0.name.utf16.count) })
      else { throw AssistanceFailure.unavailable }
      return .languages(list)
    }
  }

  private static func language(_ code: String) -> Bool {
    code.wholeMatch(of: #/[a-zA-Z]{2,8}(-[a-zA-Z0-9]{1,8}){0,4}/#) != nil
  }

  private func start(_ work: @escaping @MainActor () async throws -> State) {
    cancel()
    guard enabled else { return }
    result = .working
    task = Task { [weak self] in
      guard !Task.isCancelled, self?.enabled == true else {
        if !Task.isCancelled { self?.cancel() }
        return
      }
      let next: State
      do { next = try await work() } catch is CancellationError {
        next = .idle
      } catch AssistanceFailure.cancelled { next = .idle } catch {
        next = .failed(error as? AssistanceFailure ?? .unavailable)
      }
      guard !Task.isCancelled, let self else { return }
      task = nil
      result = enabled ? next : .idle
    }
  }

  package func message(subject: String, body: ReaderBody, translateTo target: String? = nil) {
    guard mailbox != nil else { return }
    request { try .message(subject: subject, body: body, target: target) }
  }

  package func draft(_ draft: Draft, selection: Range<Int>, action: DraftAssistance) {
    request { try .draft(draft, selection: selection, action: action) }
    if case .edit(let tool) = action { reviewResult(for: tool) }
  }

  private func request(_ capture: () throws -> AssistanceInput) {
    cancel()
    guard enabled else { return }
    let input: AssistanceInput
    do {
      input = try capture()
      guard input.text.utf16.count <= AssistanceInput.limit else { throw AssistanceFailure.tooLong }
    } catch {
      result = .failed(error as? AssistanceFailure ?? .unavailable)
      return
    }
    start { [weak self, model = settings.model, translation = settings.translation] in
      let text: String
      var source: String?
      if let target = input.target {
        guard Self.language(target) else { throw AssistanceFailure.unsupportedPair }
        let translated = try await translation.translate(input.text, to: target)
        guard Self.language(translated.source), translated.text.utf16.count <= 24000 else {
          throw AssistanceFailure.unavailable
        }
        source = translated.source
        text = translated.text
      } else {
        try await model.checkAvailability()
        guard !Task.isCancelled, self?.enabled == true else { throw CancellationError() }
        text = try await model.generate(input.text)
        guard text.utf16.count <= (input.range == nil ? 4000 : 12000), !Self.jsonObject(text)
        else { throw AssistanceFailure.unavailable }
      }
      guard hasVisibleText(text), !text.unicodeScalars.contains("\u{fffc}") else {
        throw AssistanceFailure.unavailable
      }
      let output = text.trimmingCharacters(in: .whitespacesAndNewlines)
      let details = try await input.checkRewrite(output)
      return .preview(
        Preview(
          id: UUID(), text: output, omitted: input.omitted, source: source, target: input.target,
          range: input.range, details: details))
    }
  }

  private static func jsonObject(_ text: String) -> Bool {
    var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.hasPrefix("```") || value.hasPrefix("~~~") {
      value = value.components(separatedBy: .newlines).dropFirst().dropLast().joined(
        separator: "\n")
    }
    return (try? JSONSerialization.jsonObject(with: Data(value.utf8))) is [String: Any]
  }
}
