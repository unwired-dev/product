import Foundation
import MailDomain
@testable import MailEngine
@testable import MailPresentation
@testable import MessageEditor
import Testing

// The provider can finish after cancellation, just like a suspended system call.
@MainActor final class AssistanceFixture: AssistanceStore, MailAssistanceEngine, MailTranslation {
  let accountID = "account"
  var allowed = Set<String>()
  var failSave = false
  var storeFailure: MailboxFailure?
  var unavailable: AssistanceFailure?
  var translationFailure: AssistanceFailure?
  var failLanguages = false
  var inputs = [String]()
  var translations = [String]()
  var answer = "Preview"
  var checks = 0
  var holdCheck = false
  var holdResponse = false
  var pending: CheckedContinuation<Void, Never>?
  var cancelled = false
  var settings: AssistanceSettings { AssistanceSettings(self, model: self, translation: self) }

  func enabled(profile: String, mailbox: MailboxScope?) throws -> Bool {
    if let storeFailure { throw storeFailure }
    return allowed.contains(profile)
  }
  func saveAssistance(enabling profile: String?, withdrawing: Set<String>) throws {
    if failSave { throw AssistanceFailure.unavailable }
    allowed.subtract(withdrawing)
    if let profile { allowed.insert(profile) }
  }

  func checkAvailability() async throws {
    checks += 1
    if holdCheck { await pause() }
    if let unavailable { throw unavailable }
  }

  private func pause() async {
    await withCheckedContinuation { pending = $0 }
    cancelled = Task.isCancelled
  }

  func resume() {
    pending?.resume()
    pending = nil
  }

  func generate(_ input: String) async throws -> String {
    inputs.append(input)
    if holdResponse { await pause() }
    return answer
  }

  func languages() async -> [TranslationLanguage] {
    [TranslationLanguage(code: failLanguages ? "" : "de", name: "German")]
  }
  func translate(_ text: String, to target: String) async throws -> (source: String, text: String) {
    translations.append(text)
    if let translationFailure { throw translationFailure }
    return ("en", "  Hallo  ")
  }
}

@Test(.hangLimit) @MainActor func assistanceConsentAndAvailability() async throws {
  let fixture = AssistanceFixture()
  let settings = fixture.settings
  let scope = MailboxScope(
    account: "account", connection: "home", epoch: "1", generation: "g", profile: "personal")
  let reader = settings.session(profile: "personal", mailbox: scope)
  let panel = settings.session(profile: "personal")
  let local = ReaderBody(plainText: "Hello", rich: nil)
  reader.message(subject: "", body: local)
  #expect(reader.state == .idle && fixture.inputs.isEmpty)
  try settings.setEnabled(true, profile: "personal")
  #expect(!settings.enabled(profile: "work") && !settings.enabled(profile: "work", mailbox: scope))
  let other = MailboxScope(
    account: "other", connection: "home", epoch: "1", generation: "g", profile: "personal")
  #expect(!settings.enabled(profile: "personal", mailbox: other))
  fixture.unavailable = .notReady
  reader.message(subject: "", body: local)
  await reader.task?.value
  #expect(reader.state == .failed(.notReady) && fixture.inputs.isEmpty)
  for failure in [AssistanceFailure.notInstalled, .unsupportedPair, .sameLanguage, .unidentified] {
    fixture.translationFailure = failure
    reader.message(subject: "", body: local, translateTo: "de")
    await reader.task?.value
    #expect(reader.state == .failed(failure))
  }
  fixture.translationFailure = nil
  reader.languages()
  await reader.task?.value
  #expect(reader.state == .languages([TranslationLanguage(code: "de", name: "German")]))
  reader.message(subject: "", body: local, translateTo: "de")
  await reader.task?.value
  guard case .preview(let preview) = reader.state else {
    Issue.record("Translation needs no generative model"); return
  }
  #expect(preview.text == "Hallo" && preview.source == "en" && preview.target == "de")
  fixture.unavailable = nil
  fixture.holdCheck = true
  panel.checkAvailability()
  let checking = panel.task
  try await waitUntil { fixture.pending != nil }
  fixture.failSave = true
  #expect(throws: AssistanceFailure.unavailable) {
    try settings.setEnabled(false, profile: "personal")
  }
  #expect(!reader.enabled && reader.state == .idle && panel.state == .idle)
  fixture.failSave = false
  try settings.setEnabled(true, profile: "personal")
  fixture.resume()
  await checking?.value
  #expect(fixture.cancelled && panel.state == .idle && reader.state == .idle)
  reader.message(subject: "", body: local)
  let request = reader.task
  try await waitUntil { fixture.pending != nil }
  reader.cancel()
  fixture.resume()
  await request?.value
  #expect(fixture.inputs.isEmpty && reader.state == .idle)
  fixture.failSave = true
  #expect(throws: AssistanceFailure.unavailable) {
    try settings.setEnabled(false, profile: "personal")
  }
  settings.retire()
  let fresh = AssistanceSettings(fixture, model: fixture, translation: fixture, replacing: settings)
  #expect(!fresh.enabled(profile: "personal"))
  fixture.failSave = false
  try fresh.setEnabled(true, profile: "work")
  #expect(fixture.allowed == ["work"])
  try fresh.setEnabled(true, profile: "personal")
  #expect(fresh.enabled(profile: "personal") && !reader.enabled)
}

@Test(.hangLimit) @MainActor func lockedStoreStopsAssistanceWithoutRetiringIt()
  async throws
{
  let fixture = AssistanceFixture()
  fixture.allowed = ["personal", "work"]
  let settings = fixture.settings
  let scope = MailboxScope(
    account: "account", connection: "home", epoch: "1", generation: "g", profile: "personal")
  let session = settings.session(profile: "personal", mailbox: scope)
  #expect(await settings.unavailability() == nil)
  fixture.holdResponse = true
  session.message(subject: "", body: ReaderBody(plainText: "Hello", rich: nil))
  let request = session.task
  try await waitUntil { fixture.pending != nil }
  fixture.storeFailure = .locked
  #expect(throws: MailboxFailure.locked) { try settings.refresh() }
  fixture.resume()
  await request?.value
  #expect(fixture.cancelled && session.state == .idle && !session.enabled)
  #expect(await settings.unavailability() == .unavailable)
  fixture.storeFailure = nil
  try settings.refresh()
  #expect(session.enabled && settings.enabled(profile: "work"))

  fixture.storeFailure = .invalidated
  #expect(throws: MailboxFailure.invalidated) { try settings.refresh() }
  fixture.storeFailure = nil
  #expect(!settings.enabled(profile: "personal"))
  // An open settings page can still withdraw. The replacement honors and saves it.
  #expect(throws: AssistanceFailure.unavailable) {
    try settings.setEnabled(false, profile: "personal")
  }
  let fresh = AssistanceSettings(fixture, model: fixture, translation: fixture, replacing: settings)
  #expect(!fresh.enabled(profile: "personal") && fresh.enabled(profile: "work"))
  try fresh.setEnabled(true, profile: "work")
  #expect(fixture.allowed == ["work"])
}

@Test @MainActor func assistanceBoundsAndReplyPrivacy() async throws {
  let fixture = AssistanceFixture()
  fixture.allowed = ["personal"]
  let scope = MailboxScope(
    account: "account", connection: "home", epoch: "1", generation: "g", profile: "personal")
  let reader = fixture.settings.session(profile: "personal", mailbox: scope)
  let long = String(repeating: "\"👋\n", count: 2100)
  reader.message(subject: "\"body\":", body: ReaderBody(plainText: long, rich: nil))
  await reader.task?.value
  guard case .preview(let summary) = reader.state else { Issue.record("Missing summary"); return }
  #expect(summary.omitted)
  let summaryJSON = try #require(fixture.inputs.last)
  #expect(summaryJSON.utf16.count <= 6000 && !summaryJSON.contains("�"))
  let composer = fixture.settings.session(profile: "personal")
  let sender = Draft.Sender(
    connection: "home", address: "me@example.org", signature: Draft.paragraphs("secret"))
  var draft = sender.response(
    .reply, message: "one", subject: "secret",
    headers: ["from": "Pat <pat@example.org>"], received: "Sunday", readable: "When?")
  draft.enter("Secret <bcc@example.org>", in: .bcc, finish: true)
  draft.quoted = Draft.paragraphs(
    "When? pat@example.org " + String(repeating: "private", count: 1000) + "@example.org")
  draft.body = Draft.paragraphs("Yes")
  composer.draft(draft, selection: 0..<0, action: .reply)
  await composer.task?.value
  guard case .preview(let reply) = composer.state else {
    Issue.record("Missing suggestion"); return
  }
  let json = try #require(fixture.inputs.last)
  let fields = try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
  #expect(
    reply.omitted
      && fields == [
        "operation": "reply", "authoredText": "Yes", "recipientNames": "Pat", "quotedText": "When?",
      ])
  draft.body = Draft.paragraphs(long)
  composer.draft(draft, selection: 0..<0, action: .edit(.rewrite))
  #expect(composer.state == .failed(.tooLong) && fixture.inputs.count == 2)
  fixture.answer = "```json\n{\"authoredText\":\"echo\"}\n```"
  composer.draft(draft, selection: 0..<0, action: .generate("Lunch?"))
  await composer.task?.value
  #expect(composer.state == .failed(.unavailable))
  #expect(fixture.inputs.last == #"{"operation":"generate","prompt":"Lunch?"}"#)
}

@Test @MainActor func rewriteKeepsUnselectedParagraph() async throws {
  let fixture = AssistanceFixture()
  fixture.allowed = ["personal"]
  fixture.answer = "Short"
  let composer = fixture.settings.session(profile: "personal")
  var draft = Draft.Sender(connection: "home", address: "me@example.org").message()
  draft.body = Draft.paragraphs("One\nTwo\nKeep")
  draft.body[1].kind = .numbered
  composer.draft(draft, selection: 0..<8, action: .edit(.shorten))
  await composer.task?.value
  guard case .preview(let preview) = composer.state else { Issue.record("Missing rewrite"); return }
  _ = try draft.apply(preview)
  #expect(draft.body == Draft.paragraphs("Short\nKeep"))
}

#if os(macOS)
  import AppKit

  @Test(.hangLimit) @MainActor func composerKeepsTheCapturedRangeAcrossRetry()
    async throws
  {
    _ = NSApplication.shared
    let sender = Draft.Sender(connection: "home", address: "me@example.org")
    var draft = sender.response(
      .reply, message: "one", subject: "Dinner",
      headers: ["from": "Pat <pat@example.org>"], received: "Sunday", readable: "When?")
    draft.body = Draft.paragraphs("A Hello B")
    let repository = DraftRepository(DraftFixture())
    _ = try await repository.create(draft, profile: "personal")
    let editor = try await repository.open(id: draft.id, profile: "personal")
    let fixture = AssistanceFixture()
    fixture.allowed = ["personal"]
    let settings = fixture.settings
    let model = ComposerModel(session: editor, senders: [sender], assistance: settings) {
      _ in
      Issue.record("Unexpected Send")
    }
    let session = try #require(model.assistance)
    let window = NSWindow(
      contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    model.editor.mount()
    let body = model.editor.view
    window.contentView = body
    let undo = try #require(body.undoManager)

    func useAndUndo(_ review: AssistanceSession.Review, expecting: String) throws {
      #expect(model.draft.body == draft.body && !undo.canUndo)
      model.respond(to: review, with: .apply)
      #expect(model.draft.body.text == expecting && body.string == expecting)
      #expect(model.draft.quoted == draft.quoted && model.draft.to == draft.to)
      let applied = try #require(model.review)
      #expect(applied.phase == .applied)
      model.respond(to: applied, with: .undo)
      #expect(model.draft.body == draft.body && body.string == draft.body.text && !undo.canUndo)
    }

    session.prompt(at: 2..<7)
    let prompt = try #require(model.review)
    fixture.unavailable = .unavailable
    session.continueDraft(model.draft, from: prompt, prompt: "Ask about parking")
    await session.task?.value
    let failure = try #require(model.review)
    #expect(failure.phase == .failed(.unavailable))
    session.continueDraft(model.draft, from: prompt, prompt: "Stale prompt")
    fixture.unavailable = nil
    body.setSelectedRange(NSRange(location: 0, length: 0))
    model.respond(to: failure, with: .retry)
    await session.task?.value
    #expect(fixture.inputs == [#"{"operation":"generate","prompt":"Ask about parking"}"#])
    model.respond(to: failure, with: .close)
    try useAndUndo(#require(model.review), expecting: "A HelloPreview B")

    // Lock clears even a finished result before the store starts refusing reads.
    model.assist(.generate("Confirm dinner"))
    await session.task?.value
    let beforeLock = try #require(model.review)
    settings.cancel()
    model.respond(to: beforeLock, with: .retry)
    model.respond(to: beforeLock, with: .apply)
    #expect(session.task == nil && model.review == nil && model.draft.body == draft.body)

    session.chooseLanguage(selection: 2..<7, body: false)
    await session.task?.value
    let chooser = try #require(model.review)
    let german = try #require(chooser.languages.first)
    fixture.translationFailure = .unsupportedPair
    session.continueDraft(model.draft, from: chooser, language: german)
    await session.task?.value
    let unsupported = try #require(model.review)
    #expect(!unsupported.canRetry && unsupported.languages == [german])
    model.respond(to: unsupported, with: .retry)
    #expect(session.task == nil && fixture.translations == ["Hello"])
    fixture.translationFailure = nil
    session.chooseLanguage(selection: 2..<7, body: false)
    await session.task?.value
    session.continueDraft(model.draft, from: chooser, language: german)
    #expect(session.task == nil)
    session.continueDraft(model.draft, from: try #require(model.review), language: german)
    await session.task?.value
    #expect(fixture.translations == ["Hello", "Hello"])
    try useAndUndo(#require(model.review), expecting: "A Hallo B")

    model.assist(.reply)
    await session.task?.value
    try useAndUndo(#require(model.review), expecting: fixture.answer)
    session.prompt(at: 0..<0)
    let old = try #require(model.review)
    model.edit { $0.subject = "Changed" }
    session.continueDraft(model.draft, from: old, prompt: "Stale prompt")
    #expect(session.task == nil && model.review == nil)
  }

  @Test(.hangLimit) @MainActor func rewriteFollowsTheOpenEditor() async throws {
    _ = NSApplication.shared
    let sender = Draft.Sender(connection: "home", address: "me@example.org")
    var draft = sender.message()
    draft.body = Draft.paragraphs("Open example.org/pay")
    draft.body[0].spans?[0].link = "https://example.org/pay"
    let repository = DraftRepository(DraftFixture())
    _ = try await repository.create(draft, profile: "personal")
    let editor = try await repository.open(id: draft.id, profile: "personal")
    let fixture = AssistanceFixture()
    fixture.allowed = ["personal"]
    let settings = fixture.settings
    let model = ComposerModel(session: editor, senders: [sender], assistance: settings) { _ in
      Issue.record("Unexpected Send")
    }
    let session = try #require(model.assistance)
    let window = NSWindow(
      contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    model.editor.mount()
    let body = model.editor.view
    window.contentView = body
    let undo = try #require(body.undoManager)
    fixture.unavailable = .clarification
    model.assist(.edit(.shorten))
    await session.task?.value
    let clarification = try #require(model.review)
    #expect(clarification.phase == .failed(.clarification))
    #expect(model.actions(for: clarification).map(\.id) == [.retry, .close])
    let checks = fixture.checks
    model.respond(to: clarification, with: .retry)
    await session.task?.value
    let again = try #require(model.review)
    #expect(again.phase == .failed(.clarification) && fixture.checks == checks + 1)
    model.respond(to: again, with: .editDraft)
    #expect(model.review == nil && window.firstResponder === body)
    #expect(fixture.inputs.isEmpty && session.task == nil && !undo.canUndo)
    #expect(model.draft == draft)
    fixture.unavailable = nil
    fixture.holdResponse = true
    model.assist(.edit(.shorten))
    let pending = session.task
    try await waitUntil { fixture.pending != nil }
    let working = try #require(model.review)
    model.respond(to: clarification, with: .close)
    #expect(model.review == working)
    body.setMarkedText(
      "New", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: 0, length: body.string.utf16.count))
    model.editor.changed()
    #expect(body.hasMarkedText() && model.draft == draft && !session.enabled)
    let composing = try #require(model.review)
    #expect(composing.phase == .dropped)
    model.respond(to: composing, with: .retry)
    #expect(session.task == nil && model.review == composing)
    body.insertText("New text", replacementRange: body.markedRange())
    model.editor.changed()
    #expect(!body.hasMarkedText() && model.draft.body.text == "New text" && session.enabled)
    #expect(model.review == composing)
    fixture.resume()
    await pending?.value
    let dropped = try #require(model.review)
    #expect(dropped.phase == .dropped && fixture.cancelled)
    model.respond(to: working, with: .close)
    #expect(model.review == dropped)
    fixture.holdResponse = false
    body.setSelectedRange(NSRange(location: 3, length: 1))
    model.respond(to: dropped, with: .retry)
    #expect(model.review == dropped && session.task == nil)
    body.setSelectedRange(NSRange(location: 3, length: 0))
    model.respond(to: dropped, with: .retry)
    await session.task?.value
    let ready = try #require(model.review)
    #expect(ready.kind == .edit(.shorten))
    #expect(fixture.inputs.last == #"{"authoredText":"New text","operation":"shorten"}"#)
    let original = model.draft
    // Finish the typing event before activating the card button.
    if undo.groupingLevel == 1 { undo.endUndoGrouping() }
    model.respond(to: ready, with: .apply)
    #expect(model.draft.body.text == fixture.answer)
    let applied = try #require(model.review)
    #expect(applied.phase == .applied)
    model.respond(to: applied, with: .undo)
    #expect(model.draft.body == original.body && body.string == "New text")
    model.respond(to: ready, with: .apply)
    #expect(model.review == nil && model.draft.body == original.body)
    model.assist(.edit(.friendly))
    await session.task?.value
    let suggestion = try #require(model.review)
    try settings.setEnabled(false, profile: "personal")
    try settings.setEnabled(true, profile: "personal")
    model.respond(to: suggestion, with: .apply)
    #expect(model.review == nil && model.draft.body == original.body)

    model.assist(.edit(.neutral))
    await session.task?.value
    let obsolete = try #require(model.review)
    // An unsupported native insertion cannot enter the Draft. Returning to the
    // old text must not make the earlier suggestion applicable again.
    body.string = "\u{fffc}"
    model.editor.changed()
    let rejected = try #require(model.review)
    #expect(rejected.phase == .dropped && !session.enabled)
    try settings.refresh()
    model.respond(to: rejected, with: .retry)
    #expect(session.task == nil && model.review == rejected)
    body.string = original.body.text
    model.editor.changed()
    model.respond(to: obsolete, with: .apply)
    #expect(model.draft.body == original.body)
    body.string = ""
    model.editor.changed()
    let empty = try #require(model.review)
    #expect(empty.phase == .dropped)
    model.respond(to: empty, with: .retry)
    #expect(model.review == empty && session.task == nil)
    model.tearDown()
    #expect(model.review == nil)
  }

  @Test(.hangLimit) @MainActor func macWritingMenuRunsOnTheBodySelection() async throws {
    _ = NSApplication.shared
    let sender = Draft.Sender(connection: "home", address: "me@example.org")
    var draft = sender.response(
      .reply, message: "one", subject: "Dinner",
      headers: ["from": "Pat <pat@example.org>"], received: "Sunday", readable: "When?")
    draft.body = Draft.paragraphs("A Hello B")
    let repository = DraftRepository(DraftFixture())
    _ = try await repository.create(draft, profile: "personal")
    let editor = try await repository.open(id: draft.id, profile: "personal")
    let fixture = AssistanceFixture()
    fixture.allowed = ["personal"]
    let settings = fixture.settings
    let model = ComposerModel(session: editor, senders: [sender], assistance: settings) { _ in
      Issue.record("Unexpected Send")
    }
    let session = try #require(model.assistance)
    let window = NSWindow(
      contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    model.editor.mount()
    let body = model.editor.view
    window.contentView = body
    let catalogs = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
    let catalog = InterfaceCatalog(directory: catalogs, preferred: { ["en"] })
    fixture.failLanguages = true
    let writing = MacWritingMenu(model: model)
    func menu() -> NSMenu { writing.build(catalog: catalog, scheme: .light) }
    func choose(_ title: String, in menu: NSMenu) {
      let index = menu.indexOfItem(withTitle: title)
      if index < 0 { Issue.record("No \(title)") } else { menu.performActionForItem(at: index) }
    }

    // A submenu that is already open follows the languages as they load, fail and load again.
    body.setSelectedRange(NSRange(location: 2, length: 5))
    let opened = menu()
    let languages = try #require(opened.item(withTitle: "Translate To")?.submenu)
    #expect(languages.items.map(\.title) == ["Loading languages"])
    await writing.loading?.value
    #expect(
      languages.items.map(\.title) == [
        "Translation languages didn’t load. Choose Try Again to load them again.", "Try Again",
      ])
    fixture.failLanguages = false
    choose("Try Again", in: languages)
    await writing.loading?.value
    #expect(languages.items.map(\.title) == ["German"] && model.review == nil)

    #expect(model.offersWriting)
    body.setSelectedRange(NSRange(location: 0, length: 0))
    #expect(
      menu().items.map(\.title) == [
        "Generate a Draft…", "Rewrite", "Suggest Reply", "", "Proofread", "Break into Paragraphs",
        "", "Translate To", "", "Expand Text", "Shorten Text", "", "Make More Friendly",
        "Make More Neutral",
      ])
    #expect(
      menu().items.filter { !$0.isEnabled && !$0.isSeparatorItem }.map(\.title) == ["Translate To"])

    body.setSelectedRange(NSRange(location: 2, length: 5))
    let translate = try #require(menu().item(withTitle: "Translate To"))
    #expect(translate.isEnabled && translate.submenu?.items.map(\.title) == ["German"])
    choose("German", in: try #require(translate.submenu))
    await session.task?.value
    let translated = try #require(model.review)
    #expect(translated.marker(catalog) == "Translation into German · On device")
    #expect(translated.announcement(catalog) == "Translation into German\nHallo")
    #expect(fixture.translations == ["Hello"] && model.draft.body == draft.body)
    model.respond(to: translated, with: .apply)
    #expect(model.draft.body.text == "A Hallo B")
    model.respond(to: try #require(model.review), with: .undo)
    #expect(model.draft.body == draft.body)

    // VoiceOver hears the result and how many details differ, not only that one arrived.
    fixture.answer = "A Hello B at 17:30"
    choose("Shorten Text", in: menu())
    await session.task?.value
    let changed = try #require(model.review)
    #expect(
      changed.announcement(catalog)
        == "Shorten Text\nA Hello B at 17:30\n1 detail differs from your original. "
        + "Compare it before using this rewrite.")
    model.respond(to: changed, with: .close)

    // Escape stops the request first, and only then reaches the composer.
    fixture.holdResponse = true
    choose("Shorten Text", in: menu())
    let pending = session.task
    try await waitUntil { fixture.pending != nil }
    #expect(model.review?.message(catalog) == "Rewriting on this Mac…")
    let escape = #selector(NSResponder.cancelOperation)
    #expect(body.delegate?.textView?(body, doCommandBy: escape) == true)
    #expect(model.review == nil && !model.closed && !model.busy)
    fixture.resume()
    await pending?.value
    #expect(fixture.cancelled && !model.cancelWriting() && model.draft.body == draft.body)

    // An empty body has nothing to rewrite, and withdrawn consent takes the menu away.
    body.setSelectedRange(NSRange(location: 0, length: 9))
    body.insertText("", replacementRange: body.selectedRange())
    #expect(
      menu().items.filter(\.isEnabled).map(\.title).filter { !$0.isEmpty } == [
        "Generate a Draft…", "Suggest Reply",
      ])
    try settings.setEnabled(false, profile: "personal")
    #expect(!model.offersWriting)
  }

  @Test(.hangLimit) @MainActor func assistanceRejectsStaleDraftAndUndo() async throws {
    _ = NSApplication.shared
    let sender = Draft.Sender(connection: "home", address: "me@example.org")
    var draft = sender.message()
    draft.body = Draft.paragraphs("A Hello B")
    draft.body[0].spans?[0].link = "https://example.org/details"
    draft.body[0].spans?[0].marks = [.bold]
    draft.body[0].spans?[0].color = "#124578"
    let repository = DraftRepository(DraftFixture())
    _ = try await repository.create(draft, profile: "personal")
    let editor = try await repository.open(id: draft.id, profile: "personal")
    let fixture = AssistanceFixture()
    fixture.allowed = ["personal"]
    let model = ComposerModel(session: editor, senders: [sender], assistance: fixture.settings) {
      _ in
      Issue.record("Unexpected Send")
    }
    let session = try #require(model.assistance)
    let window = NSWindow(
      contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    model.editor.mount()
    let body = model.editor.view
    window.contentView = body
    body.setSelectedRange(NSRange(location: 1, length: 7))
    model.assist(.translate(to: "de"))
    await session.task?.value
    guard case .preview(let preview) = session.state else {
      Issue.record("Missing translation"); return
    }
    #expect(model.draft == draft)
    model.accept(preview)
    #expect(body.string == "A Hallo B" && model.draft.body.text == body.string)
    var translated = draft.body
    translated[0].spans?[0].text = "A Hallo B"
    #expect(model.draft.body == translated)
    model.edit { $0.subject = "Keep this" }
    body.undoManager?.undo()
    #expect(model.draft.subject == "Keep this" && model.draft.body == draft.body)
    body.undoManager?.redo()
    #expect(model.draft.subject == "Keep this" && model.draft.body == translated)
    body.undoManager?.undo()
    model.accept(preview)
    #expect(model.draft.body == draft.body && body.string == "A Hello B")
    fixture.holdResponse = true
    model.assist(.edit(.rewrite))
    let pending = session.task
    try await waitUntil { fixture.pending != nil }
    model.edit { $0.subject = "Changed" }
    model.edit { $0.subject = "Keep this" }
    fixture.resume()
    await pending?.value
    #expect(session.state == .idle && fixture.cancelled)
    fixture.holdResponse = false
    model.assist(.edit(.proofread))
    await session.task?.value
    guard case .preview(let rewrite) = session.state else {
      Issue.record("Missing rewrite"); return
    }
    body.string = "New native input"
    model.accept(rewrite)
    #expect(
      session.state == .idle && body.string == "New native input" && model.draft.body == draft.body)
    model.tearDown()
  }
#endif

// All Inboxes has no single mailbox. Its summary belongs to the selected message's own.
@Test(.hangLimit) @MainActor func allInboxesSummaryBelongsToTheSelectedMessage()
  async throws
{
  let fixture = AssistanceFixture()
  fixture.allowed = ["personal"]
  let stores = [Gmail(count: 1, profile: "personal"), Gmail(count: 1, profile: "personal")]
  var workers = [MailboxWorker]()
  for store in stores {
    let worker = await store.worker()
    try await worker.refresh()
    workers.append(worker)
  }
  let inbox = InboxModel(workers: workers, assistance: fixture.settings)
  let observing = Task { await inbox.observe(profile: "personal") }
  defer { observing.cancel() }
  func open(_ store: Gmail) async throws -> MailboxProjection.Row {
    try await waitUntil { inbox.snapshot?.rows.count == 2 }
    let row = try #require(
      inbox.snapshot?.rows.first { $0.id.thread.scope == store.scope })
    inbox.select(row.id)
    try await waitUntil { inbox.body != nil }
    return row
  }
  let first = try await open(stores[0])
  #expect(inbox.assistance?.enabled == true && inbox.assistance?.state == .idle)
  fixture.holdResponse = true
  inbox.assist(message: first.message.id)
  let pending = inbox.assistance?.task
  try await waitUntil { fixture.pending != nil }
  // Opening a message in another mailbox forgets the request; its late answer is dropped.
  let second = try await open(stores[1])
  fixture.resume()
  await pending?.value
  #expect(inbox.assistance?.state == .idle)
  fixture.holdResponse = false
  inbox.assist(message: second.message.id)
  await inbox.assistance?.task?.value
  guard case .preview(let preview) = inbox.assistance?.state else {
    Issue.record("No summary for the second mailbox's message")
    return
  }
  #expect(preview.text == "Preview" && fixture.inputs.count == 2)
  inbox.dismissAssistance()
  #expect(inbox.assistance?.state == .idle)
}
