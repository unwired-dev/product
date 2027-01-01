import AppleAdapters
import Foundation
@testable import MailDomain
@testable import MailEngine
@testable import MailPresentation
import MailScenarios
@testable import PrivateInbox
import Synchronization
import Testing

private let sender = Draft.Sender(
  connection: "home", address: "me@example.org", signature: Draft.paragraphs("Me"))

@Test func slashCommandEditsOnlyItsBlockAndPreservesStyledText() throws {
  let prefix = "👋\n  "
  var body = Draft.paragraphs(prefix + "/hea")
  body[1].kind = .heading2
  var suffix = try #require(Draft.paragraphs("Invoice").first?.spans?.first)
  suffix.marks = [.bold]
  let caret = body.text.utf16.count
  body[1].spans?.append(suffix)
  let query = try #require(SlashQuery(body, selection: caret..<caret))
  #expect(query.matches("Heading 2"))
  #expect(!query.matches("Subheading"))
  #expect(query.range.lowerBound == prefix.utf16.count)
  let original = body
  try query.apply(to: &body, kind: .heading2)
  #expect(body.text == prefix + "Invoice")
  #expect(body[0] == original[0])
  #expect(body[1].kind == .heading2)
  #expect(body[1].spans?.last == suffix)
  #expect(throws: DraftFailure.invalid) { try query.apply(to: &body, kind: .quote) }
  #expect(body.text == prefix + "Invoice")
  body = original
  try query.apply(to: &body, kind: .quote)
  #expect(body[1].kind == .quote)
  #expect(body[1].spans?.last == suffix)
  body = original
  try query.apply(to: &body, kind: nil)
  #expect(body[1].kind == .heading2)
  #expect(body.text == prefix + "Invoice")
}

@Test func slashCommandStylesSubsequentTypingWithoutAddingALine() throws {
  var body = Draft.paragraphs("/he")
  let query = try #require(SlashQuery(body, selection: 3..<3))
  try query.apply(to: &body, kind: .heading1)
  #expect(body.text.isEmpty)
  #expect(query.range.lowerBound == 0)
  body = try body.editing("Invoice")
  #expect(body.count == 1)
  #expect(body.first?.kind == .heading1)
  #expect(body.text == "Invoice")
}

@Test @MainActor func slashHighlightStaysWithItsCommandWhileRowsFilter() throws {
  let directory = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let catalog = InterfaceCatalog(directory: directory, defaults: defaults, preferred: { ["en"] })
  func menu(_ typed: String) throws -> SlashMenu {
    let caret = typed.utf16.count
    let query = try #require(SlashQuery(Draft.paragraphs(typed), selection: caret..<caret))
    return try #require(
      SlashMenu(
        query, writing: WritingCommand.groups.flatMap(\.self), catalog: catalog, caret: .zero))
  }
  func highlighted(_ menu: SlashMenu) -> [String] {
    menu.rows.filter { $0.id == menu.highlight }.map(\.title)
  }
  let all = try menu("/")
  #expect(Set(all.rows.map(\.id)).count == all.rows.count)
  #expect(all.highlight == nil && all.choice == all.rows[0].id)

  var headings = try menu("/hea")
  headings.highlight = headings.rows[1].id
  #expect(highlighted(headings) == ["Heading 2"])
  let filtered = try menu("/heading 2")
  #expect(filtered.rows.count == 1 && filtered.highlight == headings.highlight)
  #expect(highlighted(filtered) == ["Heading 2"])

  // The same highlight names the same row wherever a filter leaves it.
  headings = all
  headings.highlight = try menu("/shorten").highlight
  #expect(highlighted(headings) == ["Shorten Text"])
}

#if os(macOS)
  @Test @MainActor func macPreviewParagraphsKeepTheirIdentityAroundAnEdit() {
    let before = Outgoing.paragraphs(Draft.paragraphs("Hi\n\nThanks\n\nThanks"))
    #expect(before.map(\.text) == ["Hi", "Thanks", "Thanks"])
    #expect(Set(before).count == 3)
    let after = Outgoing.paragraphs(Draft.paragraphs("Hi\n\nNew\nline\n\nThanks\n\nThanks"))
    #expect(after.map(\.text) == ["Hi", "New\nline", "Thanks", "Thanks"])
    #expect(after.filter(before.contains) == before)
  }
#endif

@Test func slashCommandsIgnoreCodeAndNonemptySelections() throws {
  var body = Draft.paragraphs("/  li")
  let query = try #require(SlashQuery(body, selection: 5..<5))
  #expect(query.matches("Numbered List"))
  #expect(!query.matches("Outline"))
  #expect(SlashQuery(Draft.paragraphs("/👋"), selection: 2..<2) == nil)
  #expect(SlashQuery(body, selection: 1..<5) == nil)
  #expect(SlashQuery(Draft.paragraphs("a/b"), selection: 3..<3) == nil)
  body[0].kind = .code
  #expect(SlashQuery(body, selection: 5..<5) == nil)
  body[0].kind = .paragraph
  body[0].spans?[0].marks = [.code]
  #expect(SlashQuery(body, selection: 5..<5) == nil)
}

@Test func receivingAliasUsesOnlyVisibleAddressesOfTheSelectedMailbox() {
  let alias = Draft.Sender(connection: "home", address: "alias@example.org")
  let other = Draft.Sender(connection: "away", address: "away@example.org")
  let headers = ["to": "away@example.org", "cc": "My group: Name <ALIAS@example.org>;"]
  #expect(sender.receiving(headers, among: [other, alias]) == alias)
  #expect(sender.receiving(headers, among: [other]) == sender)
  #expect(sender.receiving(["to": sender.address, "cc": alias.address], among: [alias]) == sender)
  #expect(
    sender.receiving(["bcc": alias.address, "from": alias.address], among: [alias]) == sender)
}

@Test func replyKeepsAnotherIdentityInTheSameProfile() {
  let headers = ["from": "other@example.org", "to": "me@example.org, guest@example.org"]
  func addresses(_ kind: Draft.Response.Kind) -> [String] {
    sender.response(
      kind, message: "one", subject: "lunch", headers: headers, received: "Sunday",
      readable: "When?", identities: ["OTHER@example.org"]
    ).to.map(\.address)
  }
  #expect(addresses(.reply) == ["other@example.org"])
  #expect(addresses(.replyAll) == ["guest@example.org"])
}

@Test func replyAllAndForwardKeepTheReceivingMailboxAndSeparateCorrespondence() throws {
  let headers = [
    "from": "List <list@example.org>", "reply-to": "\"Novak, Mara\" <mara@example.org>",
    "to": "Me <me@example.org>, group: Ana <ana@example.org>;",
    "cc": "ANA@example.org, b@example.net",
    "message-id": "<bad..id@x> <" + String(repeating: "a", count: 998) + "@x> <m@example.org>",
    "references": "(<fake@example.org>) <first@example.org>",
  ]
  let reply = sender.response(
    .replyAll, message: "one", thread: "thread", subject: "Re: lunch",
    headers: headers, received: "Sunday", readable: "When?")
  #expect(reply.to.map(\.address) == ["mara@example.org", "ana@example.org"])
  #expect(reply.cc.map(\.address) == ["b@example.net"])
  #expect(reply.response?.references == ["<first@example.org>", "<m@example.org>"])
  #expect(reply.response?.thread?.connection == "home")
  #expect(reply.subject == "Re: lunch" && reply.body.text.isEmpty)
  #expect(reply.quoted?.last?.kind == .quote)
  let international = sender.response(
    .reply, message: "one", subject: "lunch",
    headers: ["from": "other@example.org", "reply-to": "josé@example.org"], received: "Sunday",
    readable: "When?")
  #expect(international.to.map(\.address) == ["josé@example.org"])
  let malformed = sender.response(
    .reply, message: "one", subject: "lunch",
    headers: [
      "from": "List (members, hidden@example.org", "message-id": "(hidden <hidden@example.org>",
    ],
    received: "Sunday", readable: "When?")
  #expect(malformed.to.isEmpty && malformed.response?.inReplyTo == nil)
  #expect(malformed.quoted?.text.contains("List (members") == true)
  var forward = sender.response(
    .forward, message: "one", thread: "thread", subject: "lunch",
    headers: headers, received: "Sunday", readable: "When?")
  #expect(forward.response?.thread == nil && forward.response?.references == nil)
  #expect(forward.to.isEmpty && forward.cc.isEmpty && forward.subject == "Fwd: lunch")
  #expect(forward.quoted?.text.hasSuffix("When?") == true)
  forward.enter("\"Novak, Mara\" <mara@example.org>; next@", in: .to, finish: false)
  #expect(forward.enter("MARA@example.org", in: .bcc, finish: true) == .duplicate)
  #expect(forward[entry: .to] == "next@" && forward.bcc.isEmpty)
  forward.changeSender(.init(connection: "work", address: "work@example.org"))
  #expect(forward.signature == nil)
  var body = Draft.paragraphs("Hi {First ")
  body[0].spans?[0].marks = [.bold]
  body[0].spans?.append(
    contentsOf: Draft.paragraphs("Name}\n! {{Full Name}} {My Name}").flatMap { $0.spans ?? [] })
  body += Draft.paragraphs("\nRegards")
  let template = try Draft.Template(id: "intro", name: "Intro", subject: "Hello", body: body)
  try forward.insert(template, at: 0)
  #expect(forward.subject == "Fwd: lunch")
  #expect(forward.body[0].spans?.map(\.text) == ["Hi Mara", "! {{Full Name}} {My Name}"])
  #expect(forward.body[0].spans?.last?.marks == nil)
  #expect(forward.body.text == "Hi Mara! {{Full Name}} {My Name}\n\nRegards")
  body[1].spans = nil
  #expect(throws: DraftFailure.invalid) {
    try Draft.Template(id: "malformed", name: "Malformed", subject: "", body: body)
  }
  let edit = try forward.body.editing("Hi Mara!\n👋")
  #expect(edit.first?.spans?.first?.marks == [.bold] && edit.text == "Hi Mara!\n👋")
}

@Test func formattingChangesOnlyTheSelectedTextAndBlocks() throws {
  var body = Draft.paragraphs("One two\nThree")
  body = body.toggling(.bold, in: 4..<10)
  #expect(body[0].spans?.map(\.marks) == [nil, [.bold]])
  #expect(body[1].spans?.map(\.text) == ["Th", "ree"])
  #expect(body.marks(in: 4..<10) == [.bold] && body.marks(in: 3..<10).isEmpty)
  #expect(body.toggling(.bold, in: 4..<10) == Draft.paragraphs("One two\nThree"))
  let list = body.toggling(.numbered, in: 0..<9)
  #expect(list.map(\.kind) == [.numbered, .numbered] && list.listNumbers == [1, 2])
  #expect(list.toggling(.numbered, in: 0..<9) == body)
  // A block that starts where the selection ends is not selected.
  let title = Draft.paragraphs("A\nTitle")
  #expect(title.toggling(.bulleted, in: 0..<2).map(\.kind) == [.bulleted, .paragraph])
  #expect(title.toggling(.bulleted, in: 2..<2).map(\.kind) == [.paragraph, .bulleted])
  #expect(title.toggling(.bulleted, in: 0..<3).map(\.kind) == [.bulleted, .bulleted])
  // The style before the caret continues, and a new line keeps the list but not a heading.
  let typed = try list.typing(
    "One two!\n\nThree", replacing: nil, style: list.typingStyle(at: 7..<7))
  #expect(typed.map(\.kind) == [.numbered, .numbered, .numbered])
  #expect(typed[0].spans?.last?.text == "two!" && typed[0].spans?.last?.marks == [.bold])
  let heading = Draft.paragraphs("Title").toggling(.heading1, in: 0..<0)
  let after = try heading.typing(
    "Title\n", replacing: NSRange(location: 5, length: 0), style: Draft.Span(""))
  #expect(after.map(\.kind) == [.heading1, .paragraph])
  let before = try heading.typing(
    "\nTitle", replacing: NSRange(location: 0, length: 0), style: Draft.Span(""))
  #expect(before.map(\.kind) == [.paragraph, .heading1])
}

@Test func linksOpenAtTheCaretAndRejectUnsafeDestinations() throws {
  let body = Draft.paragraphs("See the plan")
  #expect(body.link(at: 5..<5) == nil)
  let chosen = try #require(body.link(at: 8..<12))
  #expect(chosen.text == "plan" && chosen.destination.isEmpty)
  let linked = try body.linking(chosen, text: "new plan", to: "https://example.org/plan")
  #expect(linked.text == "See the new plan")
  let link = try #require(linked.link(at: 10..<10))
  #expect(link.range == 8..<16 && link.destination == "https://example.org/plan")
  // Text typed after a link is not part of it.
  #expect(linked.typingStyle(at: 16..<16).link == nil)
  #expect(linked.typingStyle(at: 10..<10).link == link.destination)
  #expect(try linked.linking(link, text: link.text, to: nil).text == linked.text)
  // Two spellings of one character have different lengths, and the link keeps the new one.
  let accent = Draft.paragraphs("\u{e9}x")
  let spelled = try accent.linking(
    try #require(accent.link(at: 0..<1)), text: "e\u{301}", to: "https://example.org/")
  #expect(spelled.text.utf16.count == 3)
  #expect(try linked.linking(link, text: link.text, to: nil).link(at: 10..<10) == nil)
  for refused in ["", " ", "a\nb", "a\u{2028}b", "a\u{fffc}b", "\u{fffc}\u{301}"] {
    #expect(!DraftLink.accepts(text: refused))
    #expect(throws: DraftFailure.self) {
      try body.linking(chosen, text: refused, to: "https://example.org/plan")
    }
  }
  #expect(DraftLink.destination(" mailto:ana@example.org ") == "mailto:ana@example.org")
  for unsafe in ["javascript:alert(1)", "example.org", "https://", "https:///x", "https://a b"] {
    #expect(DraftLink.destination(unsafe) == nil)
  }
}

#if os(macOS)
  import AppKit
  import SwiftUI

  @Test func pickedFilesRespectContainerAndReadThroughEOF() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "picked")
    let bytes = Data(repeating: 42, count: (1 << 20) + 1)
    try bytes.write(to: file)
    #expect(try RegistrationStore.pickedBytes(file) == bytes)
    #expect(throws: PrivateInboxError.unavailable) { try RegistrationStore.pickedBytes(directory) }
    let link = directory.appending(path: "alias")
    try FileManager.default.createSymbolicLink(
      at: link, withDestinationURL: URL(fileURLWithPath: #filePath))
    #expect(throws: PrivateInboxError.unavailable) { try RegistrationStore.pickedBytes(link) }
  }

  @MainActor private func openComposer(
    _ vault: DraftFixture, draft: Draft = sender.message(),
    senders: [Draft.Sender] = [sender], templates: [Draft.Template] = [],
    assistance: AssistanceSettings? = nil,
    admit: @escaping (DraftRevision) async throws -> Void = { _ in Issue.record("Unexpected Send") }
  ) async throws -> ComposerModel {
    _ = NSApplication.shared
    let repository = DraftRepository(vault)
    _ = try await repository.create(draft, profile: "personal")
    let session = try await repository.open(id: draft.id, profile: "personal")
    let model = ComposerModel(
      session: session, senders: senders, templates: templates, assistance: assistance,
      admit: admit)
    model.editor.mount()
    return model
  }

  @Test(.hangLimit, arguments: [false, true], [false, true]) @MainActor
  func mobileDefaultSignatureAcrossAuthorization(alias: Bool, refresh: Bool) async throws {
    _ = NSApplication.shared
    let vault = DeliveryFixture()
    let profile = "personal"
    let primary = Draft.Sender(connection: "locked", address: "from@example.org")
    let chosen =
      alias ? Draft.Sender(connection: primary.connection, address: "alias@example.org") : primary
    let active = InboxConnection(
      address: "active@example.org", worker: MailboxWorker(mailbox: vault.server, profile: profile)
    ) {}
    let drafts = DraftRepository(vault)
    let signature = Draft.paragraphs("Thanks")
    let encoded = String(decoding: try JSONEncoder().encode(signature), as: UTF8.self)
    let settings = WritingSettings(
      preferences: PreferenceStore(ScenarioPreferences(), account: vault.server.scope.account),
      templates: TemplateFixture().store
    ) { _, address in
      #expect(!alias && address == primary.address)
      return (encoded, 1)
    }
    func scene(_ connections: [InboxConnection]) -> MobileScene {
      let scene = MobileScene(
        connections: connections, drafts: drafts, outbox: nil, catalog: InterfaceCatalog(),
        writing: settings)
      scene.updateDefaults([profile: chosen], revisions: [:], aliasProfiles: alias ? [profile] : [])
      scene.navigate(.allInboxes)
      return scene
    }
    let before = scene([active])
    before.open()
    // Sync changes the default after choosing From but before Draft creation runs.
    if refresh { before.updateDefaults([profile: active.sender], revisions: [profile: "new"]) }
    try await waitUntil { !before.opening }
    let initial = try #require(before.composer)
    #expect(initial.draft.from == chosen.address && initial.draft.signature == nil)
    #expect(initial.signatureUnavailable == !alias)
    #expect((initial.draft.signaturePending == true) == !alias)
    let id = initial.draft.id
    before.retire()

    let mailbox = IMAPFixture(account: vault.accountID, connection: primary.connection.rawValue)
    let unlocked = InboxConnection(
      address: primary.address, worker: MailboxWorker(mailbox: mailbox, profile: profile)
    ) {}
    let after = scene([active, unlocked])
    defer { after.retire() }
    after.open(id: id)
    try await waitUntil { !after.opening }
    let reopened = try #require(after.composer)
    #expect(!reopened.signatureUnavailable && reopened.draft.signaturePending == nil)
    #expect(reopened.draft.signature == (alias ? nil : signature))
  }

  @Test @MainActor func defaultAliasStaysUnsignedThroughMailboxAuthorization() async throws {
    let vault = DeliveryFixture()
    let scope = vault.server.scope
    let primary = Draft.Sender(connection: scope.connection.id, address: "from@example.org")
    let senders = MacSenders(
      connections: [],
      identities: [
        MacIdentity(
          profile: "personal", id: primary.connection, address: primary.address,
          available: false, chosen: "alias@example.org")
      ])
    let alias = try #require(senders.defaultSender(in: "personal"))
    let settings = WritingSettings(
      preferences: PreferenceStore(ScenarioPreferences(), account: scope.account),
      templates: TemplateFixture().store
    ) { _, _ in
      Issue.record("An alias must not read the primary signature")
      return (nil, nil)
    }
    let draft = settings.signing(alias.message(), in: [], isAlias: senders.isAlias)
    #expect(draft.signaturePending == nil && draft.signature == nil)
    let pending = settings.signing(primary.message(), in: [], isAlias: senders.isAlias)
    #expect(pending.signaturePending == true)
    let model = try await openComposer(vault, draft: draft, senders: [])
    model.use(settings, profile: "personal", connections: [], isAlias: senders.isAlias)
    #expect(!model.signatureUnavailable)

    let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
    let connections = [InboxConnection(address: primary.address, worker: worker) {}]
    let authorized = MacSenders(
      connections: connections,
      identities: [
        MacIdentity(
          profile: "personal", id: primary.connection, address: primary.address,
          chosen: alias.address, previousAliases: [alias.address])
      ])
    let session = try await DraftRepository(vault).open(id: draft.id, profile: "personal")
    let reopened = ComposerModel(session: session, senders: [primary, alias]) { _ in
      Issue.record("Unexpected Send")
    }
    reopened.use(
      settings, profile: "personal", connections: connections, isAlias: authorized.isAlias)
    reopened.retrySignature()
    #expect(!reopened.signatureUnavailable && reopened.draft.signaturePending == nil)
    #expect(reopened.draft.from == alias.address && reopened.draft.signature == nil)

    // An old primary that later becomes an alias cannot settle a pending primary lookup.
    authorized.update([
      MacIdentity(
        profile: "personal", id: primary.connection, address: alias.address,
        previousAliases: [primary.address])
    ])
    let changed = InboxConnection(address: alias.address, worker: worker) {}
    #expect(authorized.isAlias(primary))
    let unsigned = try settings.signed(primary, in: [changed], isAlias: authorized.isAlias)
    #expect(!unsigned.confirmedAbsent)
    #expect(throws: SyncFailure.changed) {
      try settings.signed(primary, in: [changed], pending: true, isAlias: authorized.isAlias)
    }
  }

  @Test(arguments: [false, true]) @MainActor
  func senderUndoDoesNotReviveASettledSignatureLookup(retry: Bool) async throws {
    let vault = DeliveryFixture()
    let scope = vault.server.scope
    let primary = Draft.Sender(connection: scope.connection.id, address: "from@example.org")
    let alias = Draft.Sender(connection: primary.connection, address: "alias@example.org")
    let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
    let connections = [InboxConnection(address: primary.address, worker: worker) {}]
    var readable = false
    let settings = WritingSettings(
      preferences: PreferenceStore(ScenarioPreferences(), account: scope.account),
      templates: TemplateFixture().store
    ) { _, _ in
      guard readable else { throw SyncFailure.changed }
      return (nil, nil)
    }
    let model = try await openComposer(
      vault, draft: settings.signing(primary.message(), in: connections), senders: [primary, alias])
    model.use(settings, profile: "personal", connections: connections)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 440, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = model.editor.view
    let undo = try #require(model.editor.view.undoManager)
    #expect(model.draft.signaturePending == true)
    model.choose(alias)
    #expect(model.draft.signaturePending == nil && !model.signatureUnavailable)
    readable = !retry
    model.choose(primary)
    if retry {
      #expect(model.draft.signaturePending == true)
      readable = true
      model.retrySignature()
    }
    #expect(model.draft.signaturePending == nil && !model.signatureUnavailable)
    undo.undo()
    #expect(model.draft.from == primary.address && model.draft.signaturePending == nil)
    #expect(!model.signatureUnavailable)
    undo.redo()
    #expect(model.draft.from == primary.address && model.draft.signaturePending == nil)
    readable = false
    model.choose(alias)
    model.choose(primary)
    #expect(model.draft.signaturePending == true && model.signatureUnavailable)
  }

  // The template menu's rows name their template, so a row inserts it wherever the list puts it.
  @Test @MainActor func templateRowsKeepTheirTemplateWhenTheListChanges() async throws {
    let first = try Draft.Template(
      id: "first", name: "Follow-up", subject: "First", body: Draft.paragraphs("One"))
    let second = try Draft.Template(
      id: "second", name: "Follow-up", subject: "Second", body: Draft.paragraphs("Two"))
    // Second moves from last to first, and First goes.
    for templates in [[first, second], [second]] {
      let model = try await openComposer(DraftFixture(), templates: templates)
      model.insert(try #require(model.templates.first { $0.id == second.id }))
      #expect(model.draft.subject == "Second" && model.draft.body.text == "Two")
    }
  }

  @Test @MainActor func composerDecidesTitleRecipientsDropsAndImports() async throws {
    let vault = DraftFixture()
    vault.picked = Data("plan".utf8)
    let model = try await openComposer(vault)
    let catalog = InterfaceCatalog()
    let newMessage = catalog.text("drafts.newMessage")
    #expect(model.needsRecipient && model.title(in: .dock, catalog: catalog) == newMessage)
    model.edit { $0.subject = "Plans" }
    #expect(model.title(in: .dock, catalog: catalog) == newMessage)
    let reply = sender.response(
      .replyAll, message: "one", thread: nil, subject: "Plans", headers: [:], received: "Sunday",
      readable: "When?")
    model.edit { $0.response = reply.response }
    #expect(model.title(in: .dock, catalog: catalog) == catalog.text("message.replyAll"))
    #expect(model.title(in: .window, catalog: catalog) == newMessage)
    model.enter("guest@example.org", in: .to, finish: true)
    #expect(!model.needsRecipient)
    let file = URL(filePath: "/tmp/plan.pdf")
    let remote = try #require(URL(string: "https://example.org/plan.pdf"))
    #expect(model.accepts(dropped: [file]))
    #expect(!model.accepts(dropped: []) && !model.accepts(dropped: [remote]))
    #expect(!model.accepts(dropped: Array(repeating: file, count: 21)))
    #expect(ComposerModel.asset(URL(filePath: "/tmp/notes.zzz")).type == "application/octet-stream")
    await model.imported(.failure(CocoaError(.fileReadNoPermission)))
    #expect(model.notice == .attachment)
    await model.imported(.success(file))
    let added = try #require(model.draft.attachments?.first)
    #expect(model.draft.attachments?.count == 1 && added.type == "application/pdf")
    #expect(added.state == .complete && model.notice == nil)
    model.tearDown()
  }

  @Test @MainActor func aPhotoStaysVisibleWhileItLoadsAndWhenItFails() async throws {
    let model = try await openComposer(DraftFixture())
    model.enter("guest@example.org", in: .to, finish: true)
    let photo = ComposerModel.asset(URL(filePath: "/Photo.heic"))
    await model.attach(photo) {
      #expect(model.draft.attachments == [photo] && model.sendProblem == .attachment)
      return (name: "IMG_1.jpeg", bytes: Data([1]))
    }
    let added = try #require(model.draft.attachments?.first)
    #expect(added.name == "IMG_1.jpeg" && added.type == "image/jpeg" && added.state == .complete)
    #expect(model.sendProblem == nil)
    let failed = ComposerModel.asset(URL(filePath: "/Photo.heic"))
    await model.attach(failed) { () -> (name: String?, bytes: Data) in
      throw DraftFailure.unavailable
    }
    let kept = try #require(model.draft.attachments?.last)
    #expect(kept.id == failed.id && kept.state == .failed && model.sendProblem == .attachment)
    model.remove(kept)
    #expect(model.sendProblem == nil)
    let large = ComposerModel.asset(URL(filePath: "/Photo.heic"))
    await model.attach(large) { () -> (name: String?, bytes: Data) in throw DraftFailure.tooLarge }
    let refused = try #require(model.draft.attachments?.last)
    #expect(refused.id == large.id && refused.reason == "too-large")
    #expect(shippedCatalog().detail(refused).contains("too large"))
  }

  @Test(arguments: [true, false]) @MainActor
  func aRemovedPhotoLetsTheComposerClose(whileLoading: Bool) async throws {
    let vault = DraftFixture()
    let model = try await openComposer(vault)
    let photo = ComposerModel.asset(URL(filePath: "/Photo.heic"))
    func discard() async {
      if let listed = model.draft.attachments?.first { model.remove(listed) }
      await model.perform(.discard)
    }
    if !whileLoading { vault.beforeStore = discard }
    await model.attach(photo) {
      if whileLoading { await discard() }
      return (name: "IMG_2.jpeg", bytes: Data([2]))
    }
    #expect(model.closed && model.problem == nil && model.draft.attachments == nil)
  }

  @Test @MainActor func formatBarFollowsTheEditorAndItsUndo() async throws {
    let model = try await openComposer(DraftFixture())
    let (editor, view) = (model.editor, model.editor.view)
    let window = NSWindow()
    window.contentView = view
    defer { model.tearDown() }
    func type(_ text: String) { view.insertText(text, replacementRange: view.selectedRange()) }
    type("Plans ")
    editor.toggle(.bold)
    #expect(model.format.marks == [.bold])
    type("now")
    #expect(model.draft.body[0].spans?.map(\.text) == ["Plans ", "now"])
    #expect(model.draft.body[0].spans?.last?.marks == [.bold] && model.format.marks == [.bold])
    type("\n")
    editor.choose(.bulleted)
    type("First")
    type("\n")
    #expect(model.draft.body.map(\.kind) == [.paragraph, .bulleted, .bulleted])
    #expect(model.format.kind == .bulleted && view.markers.count == 2)
    // Return in an empty item ends the list without adding a line.
    type("\n")
    #expect(model.draft.body.map(\.kind) == [.paragraph, .bulleted, .paragraph])
    #expect(model.format.kind == .paragraph && view.string == "Plans now\nFirst\n")
    // Choosing a list again turns it off, and Command-B works while the body has focus.
    view.setSelectedRange(NSRange(location: 2, length: 0))
    editor.toggle(.numbered)
    #expect(model.draft.body[0].kind == .numbered && model.format.kind == .numbered)
    editor.toggle(.numbered)
    #expect(model.draft.body[0].kind == .paragraph && model.format.kind == .paragraph)
    window.makeFirstResponder(view)
    let bold = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "b",
        charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11))
    #expect(window.performKeyEquivalent(with: bold) && model.format.marks == [.bold])
    #expect(window.performKeyEquivalent(with: bold) && model.format.marks.isEmpty)
    view.setSelectedRange(NSRange(location: 0, length: 5))
    let plain = model.draft.body
    // The test runs in one event, whose changes AppKit would undo together.
    let undo = try #require(view.undoManager)
    undo.removeAllActions()
    editor.toggle(.italic)
    #expect(model.format.marks == [.italic] && model.draft.body != plain)
    undo.undo()
    #expect(model.draft.body == plain && view.string == plain.text)
    undo.removeAllActions()
    let link = try #require(model.format.link)
    editor.link(link, of: plain, text: "Plan", to: "https://example.org/")
    #expect(view.string == "Plan now\nFirst\n")
    #expect(model.draft.body[0].spans?.first?.link == "https://example.org/")
  }

  @Test @MainActor func formatMenuIndentsTheSelectedListItemsWithinThreeLevels() async throws {
    final class KeyWindow: NSWindow {
      var key = true
      override var isKeyWindow: Bool { key }
    }
    var draft = sender.message()
    draft.enter("guest@example.org", in: .to, finish: true)
    draft.body = Draft.paragraphs("Intro\nOne\nTwo\nEnd")
    for index in 1...2 { draft.body[index].kind = .bulleted }
    let vault = DraftFixture()
    var sent: DraftRevision?
    let model = try await openComposer(vault, draft: draft) { sent = $0 }
    let view = model.editor.view
    let window = KeyWindow()
    window.contentView = view
    window.makeFirstResponder(view)
    let menu = NSMenu()
    for action in [
      #selector(ListIndentCommands.increaseIndent), #selector(ListIndentCommands.decreaseIndent),
    ] {
      menu.addItem(withTitle: "", action: action, keyEquivalent: "").target = view
    }
    func enabled() -> [Bool] {
      menu.update()
      return menu.items.map(\.isEnabled)
    }
    func levels() -> [Int?] { model.draft.body.map(\.indent) }
    func select(_ range: Range<Int>) { view.setSelectedRange(NSRange(range)) }
    // Neither works outside a list.
    select(2..<2)
    #expect(enabled() == [false, false])
    // A selection moves only its list items, and stops where the last one's line starts.
    select(2..<10)
    #expect(enabled() == [true, false])
    menu.performActionForItem(at: 0)
    #expect(levels() == [nil, 1, nil, nil] && enabled() == [true, true])
    // An item at the last or first level holds back the others.
    select(7..<11)
    #expect(enabled() == [true, false])
    menu.performActionForItem(at: 0)
    #expect(levels() == [nil, 2, 1, nil] && enabled() == [false, true])
    view.doCommand(by: #selector(NSResponder.insertTab))
    #expect(levels() == [nil, 2, 1, nil] && view.string == draft.body.text)
    view.doCommand(by: #selector(NSResponder.insertBacktab))
    #expect(levels() == [nil, 1, nil, nil])
    view.doCommand(by: #selector(NSResponder.insertTab))
    #expect(levels() == [nil, 2, 1, nil])
    // One Undo and one Redo step. The test runs in one event, whose changes AppKit joins.
    let undo = try #require(view.undoManager)
    undo.removeAllActions()
    menu.performActionForItem(at: 1)
    #expect(levels() == [nil, 1, nil, nil])
    undo.undo()
    #expect(levels() == [nil, 2, 1, nil] && !undo.canUndo)
    undo.redo()
    #expect(levels() == [nil, 1, nil, nil])
    undo.undo()
    // The body needs focus and an editable Draft.
    window.key = false
    #expect(enabled() == [false, false])
    window.key = true
    model.editor.lock(true)
    #expect(enabled() == [false, false])
    model.editor.lock(false)
    // The levels are saved, open again and are sent.
    await model.perform(.send)
    let stored = try await DraftRepository(vault).open(id: draft.id, profile: "personal")
    #expect(stored.value.body.map(\.indent) == [nil, 2, 1, nil])
    #expect(sent?.draft.body == stored.value.body)
  }

  @Test @MainActor func reopenedDraftShowsItsFormatAndWholeListNumbers() async throws {
    var draft = sender.message()
    draft.body = Draft.paragraphs(Array(repeating: "Item", count: 100).joined(separator: "\n"))
    for index in draft.body.indices {
      draft.body[index].kind = .numbered
      draft.body[index].spans?[0].marks = [.bold]
    }
    let model = try await openComposer(DraftFixture(), draft: draft)
    defer { model.tearDown() }
    // Mounting tells the format bar after the view update.
    for _ in 0..<1000 where model.format.kind == .paragraph { await Task.yield() }
    #expect(model.format.kind == .numbered && model.format.marks == [.bold])
    let view = model.editor.view
    let marker = try #require(view.markers.last)
    let attributes = try #require(view.textStorage).attributes(
      at: marker.offset, effectiveRange: nil)
    let font = try #require(attributes[.font] as? NSFont)
    let style = try #require(attributes[.paragraphStyle] as? NSParagraphStyle)
    let width = NSAttributedString(string: marker.text, attributes: [.font: font]).size().width
    #expect(marker.text == "100." && style.headIndent >= width + 6)
  }

  @Test @MainActor func composedPastedAndDeletedTextKeepsTheBlocksAroundIt() async throws {
    let model = try await openComposer(DraftFixture())
    let (editor, view) = (model.editor, model.editor.view)
    let window = NSWindow()
    window.contentView = view
    defer { model.tearDown() }
    func reset(_ body: [Draft.Block], select range: NSRange) {
      model.edit { $0.body = body }
      editor.replace(body: body, caret: 0)
      view.setSelectedRange(range)
    }
    var start = Draft.paragraphs("ab\nTitle")
    start[0].spans?[0].marks = [.bold]
    start[1].kind = .heading1
    // A dead key marks text before it commits, and the commit replaces the mark.
    reset(start, select: NSRange(location: 2, length: 0))
    view.setMarkedText(
      "´", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.hasMarkedText() && model.draft.body == start)
    view.insertText("é", replacementRange: view.markedRange())
    #expect(model.draft.body.map(\.kind) == [.paragraph, .heading1])
    #expect(model.draft.body[0].spans?.map(\.text) == ["abé"])
    #expect(model.draft.body[0].spans?.first?.marks == [.bold])
    // A cancelled composition removes the text it replaced, and the next edit starts afresh.
    reset(start, select: NSRange(location: 3, length: 5))
    let none = NSRange(location: NSNotFound, length: 0)
    view.setMarkedText(
      "n", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
    view.setMarkedText(
      "", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
    #expect(view.string == "ab\n" && model.draft.body.text == view.string)
    view.setSelectedRange(NSRange(location: 0, length: 0))
    view.insertText("x", replacementRange: view.selectedRange())
    #expect(model.draft.body.map(\.kind) == [.paragraph, .heading1])
    #expect(model.draft.body[0].spans?.map(\.text) == ["xab"])
    // A style chosen at the caret survives a composition that a click ends.
    reset(Draft.paragraphs("ab"), select: NSRange(location: 2, length: 0))
    editor.toggle(.italic)
    view.setMarkedText(
      "c", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
    view.unmarkText()
    #expect(model.draft.body[0].spans?.map(\.marks) == [nil, [.italic]])
    // The format bar shows the style that typing uses, also after a deletion.
    reset(Draft.paragraphs("ab"), select: NSRange(location: 2, length: 0))
    editor.toggle(.bold)
    view.deleteBackward(nil)
    #expect(view.string == "a" && model.format.marks.isEmpty)
    view.insertText("x", replacementRange: view.selectedRange())
    #expect(model.draft.body[0].spans?.map(\.text) == ["ax"])
    // The first pasted line takes the kind of the block it replaces.
    reset(start, select: NSRange(location: 3, length: 5))
    view.insertText("A\r\nB", replacementRange: view.selectedRange())
    #expect(view.string == "ab\nA\nB" && model.draft.body.text == view.string)
    #expect(model.draft.body.map(\.kind) == [.paragraph, .heading1, .paragraph])
    // A pasted image character has no image, also when a mark combines with it.
    reset(Draft.paragraphs("ab"), select: NSRange(location: 2, length: 0))
    view.insertText("c\u{fffc}\u{301}", replacementRange: view.selectedRange())
    #expect(!view.string.unicodeScalars.contains("\u{fffc}"))
    #expect(model.draft.body.text.utf8.elementsEqual(view.string.utf8) && model.problem == nil)
    // Deleting a whole line keeps the kind of the next one.
    reset(start, select: NSRange(location: 0, length: 3))
    view.deleteBackward(nil)
    #expect(model.draft.body.map(\.kind) == [.heading1] && view.string == "Title")
    // Delete before a list item's text removes its marker, and keeps its text.
    var item = Draft.paragraphs("Item")
    item[0].kind = .bulleted
    reset(item, select: NSRange(location: 0, length: 0))
    view.doCommand(by: #selector(NSResponder.deleteBackward))
    #expect(model.draft.body.map(\.kind) == [.paragraph] && view.string == "Item")
  }

  @Test @MainActor func draftCommandsUseOnlyTheirOwnEditorAndConfirmDeletion() async throws {
    let vault = DraftFixture()
    let editor = try await openComposer(vault)
    let other = try await openComposer(vault)
    #expect(!editor.allows(.send))
    editor.run(.copies)
    #expect(editor.copies && !editor.allows(.copies))
    #expect(!other.copies)
    editor.run(.attach)
    #expect(editor.picking && !other.picking)
    editor.run(.discard)
    #expect(!editor.confirmingDiscard)
    editor.picking = false
    editor.run(.discard)
    #expect(editor.confirmingDiscard && !editor.closed)
    #expect(!other.confirmingDiscard)
    #expect(try await DraftRepository(vault).list(profile: "personal").count == 2)
  }

  @Test @MainActor func reopenedDraftKeepsRemovedSenderUntilExplicitReplacement() async throws {
    let replacement = Draft.Sender(connection: "other", address: "another@example.org")
    var draft = sender.message()
    draft.enter("guest@example.org", in: .to, finish: true)
    let model = try await openComposer(DraftFixture(), draft: draft, senders: [replacement])
    #expect(model.draft.from == sender.address && model.sendProblem == .sender)
    model.choose(replacement)
    #expect(model.draft.from == replacement.address && model.canSend)
    model.tearDown()
  }

  @Test @MainActor func unsuccessfulWindowReturnLeavesTheDraftEditable() async throws {
    let vault = DraftFixture()
    let model = try await openComposer(vault)
    model.editor.view.string = "Last native edit"
    var received: DraftSession?
    var attempts = 0
    var occupied = false
    await model.returnToInbox(prepare: { !occupied }) { saved in
      attempts += 1
      if attempts == 1 { throw DraftFailure.unavailable }
      let target = try await DraftRepository(vault).open(id: saved.draft.id, profile: "personal")
      #expect(target.value == saved.draft)
      received = target
    }
    #expect(!model.closed && model.editor.view.isEditable)
    model.editor.view.string = "Edited after refusal"
    model.editor.changed()
    #expect(model.draft.body.text == "Edited after refusal")
    try #require(model.notice == .save(.save))
    occupied = true
    await model.retrySave()
    let stored = try await DraftRepository(vault).list(profile: "personal")
    #expect(stored.first?.draft.body.text == "Last native edit" && attempts == 1)
    try #require(model.notice == .save(.save) && model.editor.view.isEditable)
    // Quit asks first. Cancel keeps the editor and the return it still owes.
    await model.perform(.close)
    #expect(model.question)
    model.keepEditing()
    try #require(model.notice == .save(.save))
    occupied = false
    await model.retrySave()
    #expect(model.closed && received?.value.body.text == "Edited after refusal")
  }

  @Test @MainActor func blockedReturnOffersRetryButCancellationStaysSilent() async throws {
    let vault = DraftFixture()
    let model = try await openComposer(vault)
    model.edit { $0.subject = "Returning" }
    await model.returnToInbox(prepare: { false }) { _ in Issue.record("Returned after Cancel") }
    #expect(model.notice == nil && !model.closed)
    var blocked = true
    var received: Draft?
    await model.returnToInbox(prepare: {
      if blocked { throw DraftFailure.busy }
      return true
    }) { received = $0.draft }
    #expect(model.notice == .save(.save) && model.editor.view.isEditable && received == nil)
    blocked = false
    await model.retrySave()
    #expect(model.closed && received?.subject == "Returning")
  }

  @Test @MainActor func assistanceCannotInsertBeforeReadOnlyTable() async throws {
    let fixture = AssistanceFixture()
    fixture.allowed = ["personal"]
    var draft = sender.message()
    draft.body = Draft.paragraphs("Intro")
    let table = #"{"kind":"table","rows":[[{"blocks":[{"kind":"paragraph","spans":[]}]}]]}"#
    draft.body.append(try JSONDecoder().decode(Draft.Block.self, from: Data(table.utf8)))
    let model = try await openComposer(DraftFixture(), draft: draft, assistance: fixture.settings)
    let session = try #require(model.assistance)
    #expect(!model.editor.view.isEditable)
    model.editor.view.setSelectedRange(NSRange(location: 0, length: 0))
    model.assist(.generate("Greeting"))
    await session.task?.value
    if case .preview(let preview) = session.state { model.accept(preview) }
    #expect(!session.enabled)
    #expect(fixture.inputs.isEmpty)
    #expect(model.draft == draft)
    model.tearDown()
  }

  @Test @MainActor func immediateCloseThenSaveReadsNativeInputAndRefusalKeepsEditing() async throws
  {
    let vault = DraftFixture()
    let model = try await openComposer(vault)
    // Set the control directly, before any textDidChange notification can reach the journal.
    let view = model.editor.view
    view.string = "Last character!"
    await model.perform(.close)
    #expect(model.question && !model.closed && model.draft.body.text == view.string)
    model.keepEditing()
    model.enter("bad@", in: .cc)
    await model.perform(.save)
    #expect(model.problem == .recipient && view.isEditable && model.draft[entry: .cc] == "bad@")
    model.enter("Mara <mara@example.org>", in: .cc)
    vault.beforeCommit = { throw DraftFailure.unavailable }
    await model.perform(.save)
    #expect(model.problem == .save(.save) && view.isEditable && !model.closed)
    view.string += " corrected"
    vault.refuseForget = true
    await model.perform(.save)
    let stored = try #require(
      try await DraftRepository(vault).list(profile: "personal").first?.draft)
    #expect(stored.body.text == "Last character! corrected" && stored.cc.first?.name == "Mara")
    #expect(model.closed && model.session.closed && vault.recovery.isEmpty)
  }

  @Test @MainActor func refusedDiscardRetriesDeletionWithoutPublishingEdits() async throws {
    let vault = DraftFixture()
    let model = try await openComposer(vault)
    model.editor.view.string = "Never publish"
    vault.beforeCommit = { throw DraftFailure.unavailable }
    await model.perform(.discard)
    guard case .save(let retry) = model.problem else { Issue.record("No retry"); return }
    #expect(retry == .discard && !model.closed)
    await model.perform(retry)
    #expect(model.closed && vault.recovery.isEmpty)
    #expect(try await DraftRepository(vault).list(profile: "personal").isEmpty)
  }

  @Test @MainActor func aRefusedAddressIsMarkedWhenItsMailboxIsGoneToo() async throws {
    let vault = DeliveryFixture()
    let draft = try vault.draft()
    let model = try await openComposer(vault, draft: draft, senders: [])
    model.explainRefusedSend(UncarriedAddress.recipients([draft.to[0].address]))
    #expect(model.problem == .sender && model.cannotCarry(draft.to[0]))
  }

  @Test @MainActor func sendMarksTheAddressThatSMTPCannotCarry() async throws {
    let vault = DeliveryFixture()
    vault.provider = .imap
    let long = String(repeating: "a", count: 65) + "@example.org"
    vault.uncarried = [long]
    var draft = try vault.draft()
    draft.cc = [.init(long, name: "Pat")]
    let sender = Draft.Sender(connection: draft.connection, address: draft.from)
    let outbox = vault.reopen()
    let model = try await openComposer(vault, draft: draft, senders: [sender]) {
      _ = try await outbox.admit(
        DraftRevision(
          source: outbox.repository.source, matchesEdit: true, number: $0.number, draft: $0.draft),
        profile: "personal")
    }
    await model.perform(.send)
    #expect(model.problem == .address && !model.closed)
    #expect(model.cannotCarry(draft.cc[0]) && !model.cannotCarry(draft.to[0]))
    model.edit { $0.subject = "Still marked" }
    #expect(model.cannotCarry(draft.cc[0]))
    // Another mailbox may reach it.
    model.edit { $0.connection = "other" }
    #expect(!model.cannotCarry(draft.cc[0]))
    model.edit { $0.connection = draft.connection }
    vault.uncarried = [draft.from]
    await model.perform(.send)
    #expect(model.problem == .sender && !model.cannotCarry(draft.cc[0]))
    #expect(try await outbox.repository.read().document.drafts == [model.draft])
    vault.uncarried = []
    await model.perform(.send)
    #expect(model.closed)
  }

  @Test(arguments: [true, false]) @MainActor
  func aSendWithoutAnAnswerFromStorageSaysItMayHaveBeenSent(saved: Bool) async throws {
    let vault = DeliveryFixture()
    let draft = try vault.draft()
    let sender = Draft.Sender(connection: draft.connection, address: draft.from)
    let outbox = vault.reopen()
    defer { outbox.pause() }
    await outbox.resume()
    var silent = true
    let model = try await openComposer(vault, draft: draft, senders: [sender]) {
      if silent {
        silent = false
        vault.lostWrite = saved
        vault.interrupt = { _ in
          vault.interrupt = nil
          vault.beforeRead = { throw DraftFailure.unavailable }
          return true
        }
      }
      _ = try await outbox.admit(
        DraftRevision(
          source: outbox.repository.source, matchesEdit: true, number: $0.number, draft: $0.draft),
        profile: "personal")
    }
    await model.perform(.send)
    #expect(model.notice == .moved && !model.closed && model.canSend)
    // Sending again sends a message that was not saved, and never repeats one that was.
    await model.perform(.send)
    #expect(model.closed == !saved && model.notice == (saved ? .moved : nil))
    vault.time += 10_000
    await outbox.processDue()
    #expect(vault.submissions.count == 1)
  }

  @Test @MainActor func sendReadsFinalInputOnlyOnceAndRejectsLateAcknowledgements() async throws {
    let vault = DraftFixture()
    let international = Draft.Sender(connection: "home", address: "josé@example.org")
    let unsupported = try await openComposer(
      vault, draft: international.message(), senders: [international])
    unsupported.enter("a@example.org", in: .to)
    #expect(unsupported.sendProblem == .address)
    await unsupported.perform(.send)
    #expect(unsupported.problem == .address && !unsupported.closed)
    var submissions = [DraftRevision]()
    let model = try await openComposer(vault) { saved in
      submissions.append(saved)
      if submissions.count == 1 { throw DraftFailure.unavailable }
    }
    model.enter("bad@", in: .bcc)
    #expect(model.sendProblem == .recipient)
    model.enter("a@example.com", in: .to)
    #expect(model.waitingField == .bcc)
    model.enter("", in: .to)
    model.enter("josé@example.org", in: .bcc)
    #expect(model.sendProblem == .address)
    model.enter("a@example.org", in: .bcc)
    #expect(model.sendProblem == nil)
    let cancelled = DraftAsset(name: "removed", type: "text/plain")
    await model.attach(cancelled) {
      #expect(model.sendProblem == .attachment)
      model.remove(cancelled)
      return Data([1])
    }
    #expect(model.draft.attachments == nil && vault.stored.isEmpty)
    let file = DraftAsset(name: "agenda", type: "text/plain")
    await model.attach(file) { Data([42]) }
    model.editor.view.string = "Before refusal"
    await model.perform(.send)
    #expect(submissions.first?.draft.body.text == "Before refusal")
    #expect(submissions.first?.draft.attachments?.first?.state == .complete)
    #expect(model.problem == .send && model.editor.view.isEditable)
    model.editor.view.string = "Edited!"
    await model.perform(.send)
    await model.perform(.send)
    #expect(
      submissions.count == 2 && submissions.last?.draft.body.text == "Edited!" && model.closed)
    let other = try await openComposer(vault)
    other.enter("a@example.org", in: .to)
    other.editor.view.string = "Closing"
    vault.beforeCommit = { other.editor.unmount() }
    await other.perform(.send)
    await other.perform(.send)
    #expect(!other.editor.view.isEditable)
  }

  @Test(arguments: [false, true]) @MainActor
  func sharedCorrectionSurvivesEmptyClose(afterTeardown: Bool) async throws {
    let vault = DraftFixture()
    let repository = DraftRepository(vault)
    let original = sender.message()
    _ = try await repository.create(original, profile: "personal")
    func open() async throws -> ComposerModel {
      let session = try await repository.open(id: original.id, profile: "personal")
      let model = ComposerModel(session: session, senders: [sender]) { _ in
        Issue.record("Unexpected Send")
      }
      model.editor.mount()
      return model
    }
    let first = try await open()
    var correction = original
    correction.subject = "Keep this correction"
    if afterTeardown {
      weak var released: DraftSession?
      do {
        let peer = try await open()
        released = peer.session
        try peer.session.edit(correction)
        try await peer.session.checkpoint()
        peer.editor.unmount()
      }
      #expect(released == nil)
      await first.perform(.close)
      #expect(first.closed)
      let restored = try await DraftRepository(vault).open(
        id: original.id, profile: "personal", restoring: true)
      #expect(restored.value == correction)
      return
    }
    let second = try await open()
    for editor in [first, second] {
      try editor.session.edit(correction)
      try await editor.session.checkpoint()
    }
    first.edit { $0.subject += " and keep typing" }
    try second.session.edit(original)
    try await second.session.checkpoint()
    await second.perform(.close)
    #expect(second.closed && !first.closed)
    #expect(try await DraftRepository(vault).recovered(profile: "personal") == [correction])
    try first.session.edit(original)
    await first.perform(.close)
    #expect(first.closed && vault.recovery.isEmpty)
    #expect(try await repository.list(profile: "personal").isEmpty)
  }

  // Adding a mailbox replaces the repository and invalidates the old one's access.
  @Test @MainActor func unsavedTextSurvivesRepositoryReplacement() async throws {
    let retired = DraftFixture()
    let model = try await openComposer(retired)
    model.edit { $0.subject = "Checkpointed" }
    try await model.session.checkpoint()
    let vault = DraftFixture()
    vault.document = retired.document
    vault.recovery = retired.recovery
    let repository = DraftRepository(vault)
    model.edit { $0.subject = "Newer subject" }
    model.editor.view.string = "Last input"
    retired.invalidated = true
    let unsaved = try #require(model.retire())
    #expect(model.retire() == nil && !model.editor.view.isEditable)
    repository.adopt([unsaved])
    let offered = try await repository.recovered(profile: "personal")
    #expect(offered.map(\.subject) == ["Newer subject"])
    #expect(offered.map(\.body.text) == ["Last input"])
    let restored = try await repository.open(
      id: model.draft.id, profile: "personal", restoring: true)
    #expect(try await restored.save().draft.body.text == "Last input")
    #expect(vault.recovery.isEmpty)
  }

  // Storage can refuse an autosave after the last keystroke, so activation has to repeat it.
  @Test(.hangLimit) @MainActor func activationRetriesRefusedAutosaves() async throws {
    let vault = DeliveryFixture()
    let inbox = try await openComposer(vault)
    let repository = inbox.session.repository
    let other = sender.message()
    _ = try await repository.create(other, profile: "personal")
    let window = ComposerModel(
      session: try await repository.open(id: other.id, profile: "personal"), senders: [sender],
      window: true
    ) { _ in Issue.record("Unexpected Send") }
    window.editor.mount()
    let runtime = RefreshCoordinator(
      outbox: try repository.outbox(), workers: [], hold: { _ in false }, release: {},
      route: { _ in nil }, reconcile: { _ in })
    defer { runtime.retire() }

    vault.journalFailures = [SessionFailure.locked, SessionFailure.locked]
    inbox.edit { $0.subject = "Inbox window" }
    window.edit { $0.subject = "Own window" }
    try await waitUntil { vault.journalFailures.isEmpty }
    #expect(vault.recovery.isEmpty)
    // The editor holds this text, but its delegate has not reported it.
    inbox.editor.view.string = "Last input"

    runtime.becomeActive()
    try await waitUntil { vault.recovery.count == 2 }
    let relaunched = DraftRepository(vault)
    let restored = try await relaunched.open(
      id: inbox.draft.id, profile: "personal", restoring: true)
    #expect(restored.value.subject == "Inbox window" && restored.value.body.text == "Last input")
    #expect(
      try await relaunched.open(id: other.id, profile: "personal", restoring: true).value.subject
        == "Own window")
  }

  // The due autosave runs on its own, and must have the text that only the editor holds.
  @Test(.hangLimit) @MainActor func activationAddsEditorTextToADueAutosave() async throws {
    let vault = DeliveryFixture()
    let model = try await openComposer(vault)
    model.edit { $0.subject = "Edited" }
    model.editor.view.string = "Last input"
    model.session.repository.retryAutosaves()
    try await waitUntil { !vault.recovery.isEmpty }
    let recovered = try await DraftRepository(vault).recovered(profile: "personal")
    #expect(recovered.map(\.subject) == ["Edited"] && recovered.map(\.body.text) == ["Last input"])
  }

  @MainActor private func twoWindows(_ vault: DraftFixture) async throws
    -> (repository: DraftRepository, first: DraftSession, second: DraftSession)
  {
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    return (
      repository, try await repository.open(id: draft.id, profile: "personal"),
      try await repository.open(id: draft.id, profile: "personal")
    )
  }

  @MainActor private func edit(_ window: DraftSession, _ subject: String) throws {
    var draft = window.value
    draft.subject = subject
    try window.edit(draft)
  }

  /// What an activation does for this window alone.
  @MainActor private func retryAutosave(_ window: DraftSession) async throws {
    for editor in await window.repository.editorsToRetry() where editor === window {
      try await editor.checkpoint(retrying: true)
    }
  }

  @MainActor private func recovered(_ vault: DraftFixture) async throws -> [String] {
    try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
  }

  // The record can be the only copy of the other text, also when its window is gone.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRetryLeavesTheRecordOfAnotherWindow(gone: Bool) async throws {
    let vault = DeliveryFixture()
    var windows: (repository: DraftRepository, first: DraftSession?, second: DraftSession) =
      try await twoWindows(vault)
    let second = windows.second
    try edit(try #require(windows.first), "Unique")
    try await windows.first?.checkpoint()
    weak let first = windows.first
    if gone { windows.first = nil }
    #expect((first == nil) == gone)
    vault.refusedTexts = ["Temporary"]
    try edit(second, "Temporary")
    await #expect(throws: SessionFailure.locked) { try await second.checkpoint() }
    vault.refusedTexts = []
    try await retryAutosave(second)
    #expect(try await recovered(vault) == ["Unique"])
    try edit(second, second.base.subject)
    try await second.checkpoint()
    #expect(try await recovered(vault) == ["Unique"])
  }

  // The other window's write starts after the retry has read the records, or is still running. The
  // retry reads them twice: for its refused edit, and to decide.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRetryGivesWayToAWriteOfAnotherWindow(running: Bool) async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    vault.journalFailures = [SessionFailure.locked]
    try edit(second, "Older")
    try? await second.checkpoint()
    try edit(first, "Typed")
    if running {
      // The write lands after the retry has read the records.
      var read = false
      vault.beforeJournal = { try await waitUntil { read } }
      let writing = Task { try await first.checkpoint() }
      try await waitUntil { vault.beforeJournal == nil }
      vault.afterRecoveries = {
        vault.afterRecoveries = {
          read = true
          try await waitUntil { !vault.recovery.isEmpty }
        }
      }
      try await retryAutosave(second)
      try await writing.value
    } else {
      vault.afterRecoveries = {
        vault.afterRecoveries = { try await first.checkpoint() }
      }
      try await retryAutosave(second)
    }
    #expect(vault.beforeJournal == nil && vault.afterRecoveries == nil)
    #expect(try await recovered(vault) == ["Typed"])
  }

  // A retry here would end the due autosave and then leave the record alone.
  @Test(.hangLimit) @MainActor func activationKeepsADueAutosave() async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    try edit(first, "Earlier")
    try await first.checkpoint()
    let token = vault.recovery[first.value.id]?.token
    try edit(second, "Typed")
    try await retryAutosave(second)
    try await waitUntil { vault.recovery[first.value.id]?.token != token }
    #expect(try await recovered(vault) == ["Typed"])
  }

  // The due autosave would only have removed the undone edit, so it may not write the new text.
  @Test(.hangLimit) @MainActor func editorTextAfterAnUndoLeavesTheRecordOfAnotherWindow()
    async throws
  {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    try edit(first, "Unique")
    try await first.checkpoint()
    let model = ComposerModel(session: second, senders: [sender]) { _ in }
    model.editor.mount()
    let subject = model.draft.subject
    model.edit { $0.subject = "Undone" }
    model.edit { $0.subject = subject }
    model.editor.view.string = "Last input"
    try await retryAutosave(second)
    #expect(model.draft.body.text == "Last input")
    // Longer than an autosave takes.
    try await Task.sleep(for: .seconds(2.5))
    #expect(try await recovered(vault) == ["Unique"])
  }

  // Both windows typed the recorded text. A sync moves them to a conflict copy, whose record is new.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRetryKeepsSharedTextAfterAMove(duringRetry: Bool) async throws {
    let vault = DeliveryFixture()
    let (repository, first, second) = try await twoWindows(vault)
    repository.autosaveDelay = .seconds(600)
    for window in [second, first] {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    vault.refusedTexts = ["Only first"]
    try edit(first, "Only first")
    try? await first.checkpoint()
    let original = first.base
    let copy = original.copyForConflict()
    if duringRetry {
      // The first read looks for the refused edit, the second one decides on the retry.
      vault.afterRecoveries = {
        vault.afterRecoveries = { repository.follow(original, to: copy) }
      }
    } else {
      repository.follow(original, to: copy)
      vault.refusedTexts = ["Only first", "Shared"]
      try? await first.checkpoint()
      try? await second.checkpoint()
    }
    vault.refusedTexts = []
    try await retryAutosave(first)
    #expect(vault.afterRecoveries == nil && first.value.id == copy.id)
    #expect(try await recovered(vault) == ["Shared"])
  }

  // Storage kept the retried edit, so the window still has to remove that record.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRetryWithoutAReplyIsNotOfferedAgain(saved: Bool) async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    vault.journalFailures = [SessionFailure.locked]
    try edit(first, "Superseded")
    try? await first.checkpoint()
    vault.loseJournalReply = true
    await #expect(throws: SessionFailure.locked) { try await retryAutosave(first) }
    #expect(vault.recovery.count == 1)
    if saved {
      try edit(second, "Other")
      _ = try await second.save()
      #expect(try await first.save().draft.conflict == true)
    } else {
      try edit(first, first.base.subject)
      try await first.close()
    }
    #expect(vault.recovery.isEmpty)
  }

  // The window does not know the token of its earlier record. Another window can have replaced it.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRetryRecognizesItsOwnRecordWithoutAReply(replaced: Bool) async throws {
    let vault = DeliveryFixture()
    var windows: (repository: DraftRepository, first: DraftSession, second: DraftSession?) =
      try await twoWindows(vault)
    let first = windows.first
    vault.loseJournalReply = true
    try edit(first, "Earlier")
    try? await first.checkpoint()
    if replaced {
      try edit(try #require(windows.second), "Other")
      try await windows.second?.checkpoint()
      windows.second = nil
    }
    vault.refusedTexts = ["Latest"]
    try edit(first, "Latest")
    try? await first.checkpoint()
    vault.refusedTexts = []
    try await retryAutosave(first)
    #expect(try await recovered(vault) == [replaced ? "Other" : "Latest"])
  }

  // The record has the refused text, but another window wrote it later and is gone.
  @Test(.hangLimit) @MainActor func aRetryLeavesTheSameTextOfAWindowThatIsGone() async throws {
    let vault = DeliveryFixture()
    var windows: (repository: DraftRepository, first: DraftSession, second: DraftSession?) =
      try await twoWindows(vault)
    let first = windows.first
    vault.refusedTexts = ["Same"]
    try edit(first, "Same")
    try? await first.checkpoint()
    vault.refusedTexts = ["Latest"]
    try edit(try #require(windows.second), "Same")
    try await windows.second?.checkpoint()
    windows.second = nil
    try edit(first, "Latest")
    try? await first.checkpoint()
    vault.refusedTexts = []
    try await retryAutosave(first)
    #expect(try await recovered(vault) == ["Same"])
  }

  // The reply of the first write is lost, and the next write is refused before storage can be read.
  @Test(.hangLimit) @MainActor func aRetryRecognizesItsRecordAfterMoreRefusals() async throws {
    let vault = DeliveryFixture()
    let (_, first, _) = try await twoWindows(vault)
    vault.loseJournalReply = true
    try edit(first, "First")
    try? await first.checkpoint()
    vault.refusedTexts = ["Latest"]
    vault.afterRecoveries = { throw SessionFailure.locked }
    try edit(first, "Latest")
    try? await first.checkpoint()
    #expect(vault.afterRecoveries == nil)
    vault.refusedTexts = []
    try await retryAutosave(first)
    #expect(try await recovered(vault) == ["Latest"])
  }

  // A Save removes the record it knows, but the other window still needs this one.
  @Test(.hangLimit) @MainActor func aSaveKeepsASharedRecordWithoutAReply() async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    try edit(second, "Shared")
    try await second.checkpoint()
    vault.loseJournalReply = true
    try edit(first, "Shared")
    try? await first.checkpoint()
    try edit(first, "Different")
    _ = try await first.save()
    #expect(try await recovered(vault) == ["Shared"])
    #expect(second.changed)
  }

  // Each time, the app stops right after the commit, before the cleanup removes any record.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aSaveKeepsOnlyASharedRecord(shared: Bool) async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    try edit(second, shared ? "Shared" : "Other")
    try await second.checkpoint()
    try edit(first, "Shared")
    try await first.checkpoint()
    try edit(first, "Different")
    vault.refuseForget = true
    _ = try await first.save()
    #expect(try await recovered(vault) == (shared ? ["Shared"] : []))
    _ = try await second.save()
    #expect(try await recovered(vault).isEmpty)
  }

  @Test(.hangLimit) @MainActor func aRetryIgnoresTheSameTextInAnotherDraft() async throws {
    let vault = DeliveryFixture()
    let (repository, first, _) = try await twoWindows(vault)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    for window in [first, other] {
      try edit(window, "Meeting")
      try await window.checkpoint()
    }
    vault.refusedTexts = ["Meeting tomorrow"]
    try edit(first, "Meeting tomorrow")
    try? await first.checkpoint()
    vault.refusedTexts = []
    try await retryAutosave(first)
    #expect(try await recovered(vault).sorted() == ["Meeting", "Meeting tomorrow"])
  }

  // The retry finds the record while only its own window has that text. The other one types it later.
  @Test(.hangLimit) @MainActor func aSaveKeepsARecordThatIsSharedLater() async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    vault.loseJournalReply = true
    try edit(first, "Shared")
    try? await first.checkpoint()
    try await retryAutosave(first)
    vault.refusedTexts = ["Shared"]
    try edit(second, "Shared")
    try? await second.checkpoint()
    vault.refusedTexts = []
    try edit(first, "Different")
    _ = try await first.save()
    #expect(try await recovered(vault) == ["Shared"])
    #expect(second.changed)
  }

  // The windows started from different versions, so a sync moves only one to the conflict copy.
  @Test(.hangLimit) @MainActor func aRetryKeepsSharedTextAfterOneWindowMoved() async throws {
    let vault = DeliveryFixture()
    let (repository, first, saved) = try await twoWindows(vault)
    try edit(saved, "Newer")
    _ = try await saved.save()
    try await saved.close()
    let second = try await repository.open(id: first.value.id, profile: "personal")
    for window in [second, first] {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    vault.refusedTexts = ["Only first", "Shared"]
    try edit(first, "Only first")
    try? await first.checkpoint()
    let copy = second.base.copyForConflict()
    repository.follow(second.base, to: copy)
    try? await second.checkpoint()
    #expect(first.value.id != copy.id && second.value.id == copy.id)
    vault.refusedTexts = ["Shared"]
    try await retryAutosave(first)
    #expect(vault.recovery.values.map(\.document).filter { $0.contains("Shared") }.count == 1)
  }

  // Both windows edit the conflict copy that a sync or a Save of the first one made.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRetryKeepsSharedTextOfAConflictCopy(saved: Bool) async throws {
    let vault = DeliveryFixture()
    var (repository, first, second) = try await twoWindows(vault)
    if saved {
      try edit(second, "Newer")
      _ = try await second.save()
      try edit(first, "Copy")
      _ = try await first.save()
      second = try await repository.open(id: first.value.id, profile: "personal")
    } else {
      repository.follow(first.base, to: first.base.copyForConflict())
    }
    #expect(first.value.conflict == true && second.value.id == first.value.id)
    for window in [first, second] {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    vault.refusedTexts = ["Only second"]
    try edit(second, "Only second")
    try? await second.checkpoint()
    vault.refusedTexts = []
    try await retryAutosave(second)
    #expect(vault.recovery.values.map(\.document).filter { $0.contains("Shared") }.count == 1)
  }

  // The other window's own record of the text had no reply, and its next edit is refused.
  @Test(.hangLimit) @MainActor func aRetryKeepsTextThatAnotherWindowRecordedWithoutAReply()
    async throws
  {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    vault.loseJournalReply = true
    try edit(second, "Shared")
    try? await second.checkpoint()
    vault.refusedTexts = ["Only second", "Only first"]
    try edit(second, "Only second")
    try? await second.checkpoint()
    try edit(first, "Shared")
    try await first.checkpoint()
    try edit(first, "Only first")
    try? await first.checkpoint()
    vault.refusedTexts = []
    try await retryAutosave(first)
    #expect(try await recovered(vault) == ["Shared"])
  }

  // The window knows of the record only because it looked for it, so Close works as without it.
  @Test(.hangLimit) @MainActor func aCloseDoesNotFailOnARecordWithoutAReply() async throws {
    let vault = DeliveryFixture()
    let (_, first, _) = try await twoWindows(vault)
    vault.loseJournalReply = true
    try edit(first, "Earlier")
    try? await first.checkpoint()
    vault.beforeForget = { throw SessionFailure.locked }
    try await first.close()
    #expect(vault.beforeForget == nil && first.closed)
  }

  // The device locks while the encrypted store writes the first record. The app stops before the
  // records can be read again.
  @Test(.hangLimit) @MainActor func anUndoneEditIsNotOfferedAfterALockDuringItsFirstAutosave()
    async throws
  {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let device = LockableDevice()
    let repository = try device.launch(directory)
    repository.autosaveDelay = .seconds(600)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "default")
    let window = try await repository.open(id: draft.id, profile: "default")

    device.lockAfterNextRecord(in: directory)
    try edit(window, "Undone")
    try? await window.checkpoint()
    #expect(device.locked)
    device.locked = false
    #expect(
      try await device.launch(directory).recovered(profile: "default").map(\.subject)
        == ["Undone"])
    try edit(window, window.base.subject)
    device.locked = true
    await #expect(throws: SessionFailure.locked) { try await repository.vault.recoveries() }
    try await window.close()
    #expect(window.closed)

    // A record that cannot be removed stays hidden and does not stop other Drafts.
    device.locked = false
    let records = directory.appending(path: "composer-recovery").path
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: records)
    let relaunched = try device.launch(directory)
    #expect(try await relaunched.recovered(profile: "default").isEmpty)
    _ = try await relaunched.create(sender.message(), profile: "default")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: records)
    #expect(try await device.launch(directory).recovered(profile: "default").isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: records).isEmpty)
  }

  // The device locks while it replaces the record with the same text from another window.
  @Test(.hangLimit) @MainActor func aSaveKeepsASharedRecordWrittenBeforeALock() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let device = LockableDevice()
    let repository = try device.launch(directory)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "default")
    let first = try await repository.open(id: draft.id, profile: "default")
    let second = try await repository.open(id: draft.id, profile: "default")
    try edit(second, "Shared")
    try await second.checkpoint()

    device.lockAfterNextRecord(in: directory)
    try edit(first, "Shared")
    await #expect(throws: SessionFailure.locked) { try await first.checkpoint() }
    device.locked = false
    try edit(first, "Different")
    _ = try await first.save()
    #expect(
      try await device.launch(directory).recovered(profile: "default").map(\.subject)
        == ["Shared"])
    #expect(second.changed)
  }

  // Storage refuses to remove the record of an undone edit. The other window types the same text
  // later, and storage refuses its record.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func activationRemovesTheRecordOfAnUndoneEdit(shared: Bool) async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    try edit(first, "Undone")
    try await first.checkpoint()
    vault.refuseForget = true
    try edit(first, first.base.subject)
    await #expect(throws: DraftFailure.unavailable) { try await first.checkpoint() }
    vault.refuseForget = false
    if shared {
      vault.refusedTexts = ["Undone"]
      try edit(second, "Undone")
      try? await second.checkpoint()
    }
    try await retryAutosave(first)
    #expect(try await recovered(vault) == (shared ? ["Undone"] : []))
  }

  // The person types the undone text again while the retry removes its record.
  @Test(.hangLimit) @MainActor func aRetryRecordsAnUndoneEditThatReturnsMeanwhile() async throws {
    let vault = DeliveryFixture()
    let (repository, window, _) = try await twoWindows(vault)
    repository.autosaveDelay = .seconds(600)
    try edit(window, "Returned")
    try await window.checkpoint()
    vault.refuseForget = true
    try edit(window, window.base.subject)
    await #expect(throws: DraftFailure.unavailable) { try await window.checkpoint() }
    vault.refuseForget = false
    vault.beforeForget = { try edit(window, "Returned") }
    try await retryAutosave(window)
    #expect(vault.beforeForget == nil)
    #expect(try await recovered(vault) == ["Returned"])
  }

  // The retry of an undone edit only cleans up. The other window has no record of the copy yet.
  @Test(.hangLimit) @MainActor func aRetryAfterAnUndoKeepsSharedTextFromBeforeAMove() async throws {
    let vault = DeliveryFixture()
    let (repository, first, second) = try await twoWindows(vault)
    for window in [second, first] {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    repository.follow(first.base, to: first.base.copyForConflict())
    vault.refusedTexts = ["Shared"]
    try? await second.checkpoint()
    vault.beforeForget = { throw SessionFailure.locked }
    try edit(first, first.base.subject)
    try? await first.checkpoint()
    #expect(vault.recovery.count == 1)
    vault.beforeForget = nil
    try await retryAutosave(first)
    #expect(second.changed && vault.recovery.count == 1)
  }

  // The cleanup of an undone edit leaves the shared record to the other window, also on activation.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aSaveAfterAnUndoAndARetryKeepsSharedText(typed: Bool) async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    for window in [second, first] {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    try edit(first, first.base.subject)
    if typed {
      first.collectText = {
        first.value.subject == "Typed" || (try? edit(first, "Typed")) != nil
      }
    }
    try await retryAutosave(first)
    #expect(first.changed == typed)
    // Longer than an autosave takes.
    try await Task.sleep(for: .seconds(2.5))
    try edit(first, "Different")
    _ = try await first.save()
    #expect(try await recovered(vault) == ["Shared"])
    #expect(second.changed)
  }

  // The window types its text again before the cleanup of the undo is due, so it still needs the
  // record.
  @Test(.hangLimit) @MainActor func aRetryDoesNotCleanUpAnUndoEarly() async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    try edit(first, "Shared")
    try await first.checkpoint()
    vault.refusedTexts = ["Shared"]
    try edit(second, "Shared")
    try? await second.checkpoint()
    vault.refusedTexts = []
    try edit(first, first.base.subject)
    // The editor has the text already. It reports only a change that the retry did not collect.
    let report = { first.value.subject == "Shared" || (try? edit(first, "Shared")) != nil }
    first.collectText = report
    let retry = Task { try await retryAutosave(first) }
    // Shorter than an autosave takes.
    try await Task.sleep(for: .seconds(0.5))
    #expect(report())
    try await retry.value
    // Longer than an autosave takes.
    try await Task.sleep(for: .seconds(2.5))
    try edit(second, "Different")
    _ = try await second.save()
    #expect(first.changed)
    #expect(try await recovered(vault) == ["Shared"])
  }

  // The other window waits for the cleanup of an undo. Only its editor can have the shared text.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func retriesKnowTheTextOfEveryEditor(shared: Bool) async throws {
    let vault = DeliveryFixture()
    let (repository, first, second) = try await twoWindows(vault)
    try edit(first, "Shared")
    try await first.checkpoint()
    vault.refusedTexts = ["Latest"]
    try edit(first, "Latest")
    try? await first.checkpoint()
    vault.refusedTexts = []
    try edit(second, "Undone")
    try edit(second, second.base.subject)
    var collected = false
    second.collectText = {
      collected = true
      return !shared || (try? edit(second, "Shared")) != nil
    }
    repository.retryAutosaves()
    try await waitUntil { collected }
    // Time for the retries to write.
    try await Task.sleep(for: .seconds(0.5))
    #expect(try await recovered(vault) == [shared ? "Shared" : "Latest"])
  }

  @Test(.hangLimit) @MainActor func retriesKnowTheTextOfAnEditorOpenedMeanwhile() async throws {
    let vault = DeliveryFixture()
    let (repository, first, second) = try await twoWindows(vault)
    try edit(first, "Shared")
    try await first.checkpoint()
    vault.refusedTexts = ["Latest"]
    try edit(first, "Latest")
    try? await first.checkpoint()
    vault.refusedTexts = []
    try edit(second, "Undone")
    try edit(second, second.base.subject)
    repository.retryAutosaves()
    // The retries wait for the cleanup of the undo now.
    try await Task.sleep(for: .seconds(0.1))
    let third = try await repository.open(id: first.value.id, profile: "personal")
    third.collectText = { (try? edit(third, "Shared")) != nil }
    while let cleanup = second.cleanup { await cleanup.value }
    // Time for the retries to write.
    try await Task.sleep(for: .seconds(0.5))
    #expect(try await recovered(vault) == ["Shared"])
    #expect(third.value.subject == "Shared")
  }

  // The window opens while the retry reads the records, after it collected the text of the others.
  // After an undo, its text waits for the cleanup, so the retry leaves the record alone.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRetryKnowsTheTextOfAnEditorOpenedDuringIt(undone: Bool) async throws {
    let vault = DeliveryFixture()
    let (repository, first, _) = try await twoWindows(vault)
    try edit(first, "Shared")
    try await first.checkpoint()
    vault.refusedTexts = ["Latest"]
    try edit(first, "Latest")
    try? await first.checkpoint()
    vault.refusedTexts = []
    var third: DraftSession?
    vault.afterRecoveries = {
      vault.afterRecoveries = nil
      let opened = try await repository.open(id: first.value.id, profile: "personal")
      if undone {
        try edit(opened, "Undone")
        try edit(opened, opened.base.subject)
      }
      opened.collectText = { [weak opened] in (try? opened.map { try edit($0, "Shared") }) != nil }
      third = opened
    }
    try await retryAutosave(first)
    #expect(vault.afterRecoveries == nil)
    #expect(try await recovered(vault) == ["Shared"])
    #expect(third?.changed == !undone)
  }

  // The retry removes its record from before a move, unless another editor has that text.
  // Storage can have kept that record without a reply.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRetryAfterAMoveKeepsTextThatOnlyAnEditorHolds(replied: Bool) async throws {
    let vault = DeliveryFixture()
    let (repository, first, second) = try await twoWindows(vault)
    vault.loseJournalReply = !replied
    try edit(first, "Shared")
    try? await first.checkpoint()
    #expect(vault.recovery.count == 1)
    repository.follow(first.base, to: first.base.copyForConflict())
    vault.refusedTexts = ["Latest"]
    try edit(first, "Latest")
    try? await first.checkpoint()
    vault.refusedTexts = []
    let report = { [weak second] in (try? second.map { try edit($0, "Shared") }) != nil }
    vault.beforeJournal = { [weak second] in second?.collectText = report }
    try await retryAutosave(first)
    #expect(vault.beforeJournal == nil && second.changed)
    #expect(vault.recovery.values.map(\.document).filter { $0.contains("Shared") }.count == 1)
  }

  // While a composer returns to the Inbox, its Draft refuses the text that only its editor holds.
  @Test(.hangLimit) @MainActor func aRetryWaitsForAnEditorThatCannotReportItsText() async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    try edit(first, "Shared")
    try await first.checkpoint()
    vault.refusedTexts = ["Latest"]
    try edit(first, "Latest")
    try? await first.checkpoint()
    vault.refusedTexts = []
    let model = ComposerModel(session: second, senders: [sender]) { _ in }
    model.editor.mount()
    model.editor.view.string = "Only in the editor"
    await model.returnToInbox(prepare: {
      try await retryAutosave(first)
      return false
    }) { _ in }
    #expect(try await recovered(vault) == ["Shared"])
    try await retryAutosave(first)
    #expect(model.draft.body.text == "Only in the editor")
    #expect(try await recovered(vault) == ["Latest"])
  }

  // The person typed the recorded text again, but only the editor has it, because the composer is
  // returning to the Inbox. That can happen before the retry, while it reads the records, or while
  // it writes after a move.
  @Test(.hangLimit, arguments: ["before", "read", "move"]) @MainActor
  func aRetryKeepsTheRecordOfTextThatItsOwnEditorCannotReport(when: String) async throws {
    let vault = DeliveryFixture()
    let (repository, first, _) = try await twoWindows(vault)
    let model = ComposerModel(session: first, senders: [sender]) { _ in }
    model.editor.mount()
    model.editor.view.string = "Kept"
    #expect(model.collectText())
    try await first.checkpoint()
    if when == "move" { repository.follow(first.base, to: first.base.copyForConflict()) }
    model.editor.view.string = "Temporary"
    #expect(model.collectText())
    vault.journalFailures = [SessionFailure.locked]
    try? await first.checkpoint()
    let restore = { model.editor.view.string = "Kept" }
    await model.returnToInbox(prepare: {
      switch when {
      case "read": vault.afterRecoveries = restore
      case "move": vault.beforeJournal = restore
      default: restore()
      }
      try await retryAutosave(first)
      return false
    }) { _ in }
    #expect(model.editor.view.string == "Kept")
    #expect(vault.recovery.values.contains { $0.document.contains("Kept") })
  }

  enum Move: CaseIterable { case none, before, beforeAndRefused }

  // The person types the recorded text again while the retry reads the records or writes.
  @Test(.hangLimit, arguments: [false, true], Move.allCases) @MainActor
  func aRetryKeepsTextThatIsRestoredMeanwhile(writing: Bool, move: Move) async throws {
    let vault = DeliveryFixture()
    let (repository, first, _) = try await twoWindows(vault)
    repository.autosaveDelay = .seconds(600)
    try edit(first, "Kept")
    try await first.checkpoint()
    if move != .none { repository.follow(first.base, to: first.base.copyForConflict()) }
    vault.journalFailures = [SessionFailure.locked]
    try edit(first, "Temporary")
    try? await first.checkpoint()
    let restore = {
      if move == .beforeAndRefused { vault.refusedTexts = ["Kept"] }
      try edit(first, "Kept")
    }
    if writing { vault.beforeJournal = restore } else { vault.afterRecoveries = restore }
    try await retryAutosave(first)
    #expect(vault.beforeJournal == nil && vault.afterRecoveries == nil)
    // Before the autosave of the restored text is due.
    #expect(vault.recovery.values.contains { $0.document.contains("Kept") })
  }

  // The person types while the retry reads the records, or while it writes and the other window
  // records its text right after. Only the due autosave may replace that record.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func typingDuringARetryLeavesTheRecordOfAnotherWindow(writing: Bool) async throws {
    let vault = DeliveryFixture()
    let (repository, first, second) = try await twoWindows(vault)
    repository.autosaveDelay = .seconds(600)
    try edit(second, "Old")
    try await second.checkpoint()
    try edit(first, "Unique")
    if writing {
      vault.journalFailures = [SessionFailure.locked]
      try edit(second, "Refused")
      try? await second.checkpoint()
      vault.beforeJournal = {
        try edit(second, "Typed")
        vault.afterRecoveries = { try await first.checkpoint() }
      }
    } else {
      // This window still has the text of its own record, which the other window replaces.
      try await first.checkpoint()
      vault.afterRecoveries = { try edit(second, "Typed") }
    }
    try await retryAutosave(second)
    #expect(vault.beforeJournal == nil && vault.afterRecoveries == nil)
    #expect(second.value.subject == "Typed")
    #expect(try await recovered(vault) == ["Unique"])
  }

  // Both windows typed the recorded text before a move, and the other one has no newer record.
  @Test(.hangLimit) @MainActor func typingDuringARetryKeepsSharedTextFromBeforeAMove() async throws
  {
    let vault = DeliveryFixture()
    let (repository, first, second) = try await twoWindows(vault)
    repository.autosaveDelay = .seconds(600)
    for window in [first, second] {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    repository.follow(first.base, to: first.base.copyForConflict())
    vault.refusedTexts = ["Shared", "Refused"]
    try? await first.checkpoint()
    try edit(second, "Refused")
    try? await second.checkpoint()
    vault.refusedTexts = []
    vault.beforeJournal = { try edit(second, "Typed") }
    try await retryAutosave(second)
    #expect(vault.beforeJournal == nil && first.changed)
    let documents = vault.recovery.values.map(\.document)
    #expect(documents.contains { $0.contains("Shared") })
    #expect(documents.contains { $0.contains("Typed") })
  }

  // The editor can report its text only when the retry reads the records. That is no new typing.
  @Test(.hangLimit) @MainActor func lateEditorTextLeavesTheRecordOfAnotherWindow() async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    try edit(first, "Unique")
    try await first.checkpoint()
    vault.journalFailures = [SessionFailure.locked]
    try edit(second, "Refused")
    try? await second.checkpoint()
    var reports = false
    second.collectText = {
      reports && (second.value.subject == "Late" || (try? edit(second, "Late")) != nil)
    }
    vault.afterRecoveries = { reports = true }
    try await retryAutosave(second)
    #expect(second.value.subject == "Late")
    // Longer than an autosave takes.
    try await Task.sleep(for: .seconds(2.5))
    #expect(try await recovered(vault) == ["Unique"])
  }

  // New typing has its own autosave, which may replace the record of another window.
  @Test(.hangLimit) @MainActor func aRetryKeepsTheAutosaveOfNewTyping() async throws {
    let vault = DeliveryFixture()
    let (repository, first, second) = try await twoWindows(vault)
    try edit(first, "Other")
    try await first.checkpoint()
    let token = vault.recovery[first.value.id]?.token
    vault.refusedTexts = ["Refused"]
    try edit(second, "Refused")
    try? await second.checkpoint()
    let editors = await repository.editorsToRetry()
    #expect(editors.contains { $0 === second })
    try edit(second, "New typing")
    try await second.checkpoint(retrying: true)
    try await waitUntil { vault.recovery[first.value.id]?.token != token }
    #expect(try await recovered(vault) == ["New typing"])
  }

  // Both windows typed a recorded text that is gone, so nothing is left to protect.
  @Test(.hangLimit) @MainActor func aRetryWritesWhenTheSharedRecordIsGone() async throws {
    let vault = DeliveryFixture()
    let (repository, first, second) = try await twoWindows(vault)
    let third = try await repository.open(id: first.value.id, profile: "personal")
    for window in [first, second] {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    try edit(third, "Third")
    try await third.checkpoint()
    _ = try await third.save()
    try await third.close()
    #expect(vault.recovery.isEmpty)
    vault.refusedTexts = ["One", "Two"]
    try edit(first, "One")
    try? await first.checkpoint()
    try edit(second, "Two")
    try? await second.checkpoint()
    vault.refusedTexts = []
    try await retryAutosave(first)
    try await retryAutosave(second)
    #expect(vault.recovery.values.map(\.document).filter { $0.contains("One") }.count == 1)
  }

  // Another window can have typed the recorded text too, and then needs that record.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRetryReplacesOnlyItsOwnEarlierText(shared: Bool) async throws {
    let vault = DeliveryFixture()
    let (_, first, second) = try await twoWindows(vault)
    try edit(first, "Earlier")
    try await first.checkpoint()
    if shared { try edit(second, "Earlier") }
    vault.journalFailures = [SessionFailure.locked]
    try edit(first, "Latest")
    try? await first.checkpoint()
    try await retryAutosave(first)
    #expect(try await recovered(vault) == [shared ? "Earlier" : "Latest"])
  }

  // A locked Keychain drops the runtime and then reuses the same repository. A mailbox change
  // replaces it.
  @Test(arguments: [ComposerModel.Action.discard, .save], [false, true]) @MainActor
  func retiredEditorKeepsNothingAfterItsActionFinishes(
    _ action: ComposerModel.Action, replaced: Bool
  ) async throws {
    let vault = DraftFixture()
    let model = try await openComposer(vault)
    model.edit { $0.subject = "Edited" }
    try await model.session.checkpoint()
    model.edit { $0.subject = "Edited again" }
    let repository = replaced ? DraftRepository(vault) : model.session.repository
    var offered: Task<[Draft], any Error>?
    vault.beforeCommit = {
      repository.adopt([model.retire()].compactMap(\.self))
      offered = Task { try await repository.recovered(profile: "personal") }
      // Hold the action open long enough for an answer that does not wait for it.
      for _ in 0..<100 { await Task.yield() }
    }
    await model.perform(action)
    #expect(try await #require(offered).value.isEmpty)
    #expect(vault.recovery.isEmpty)
    #expect(
      try await repository.list(profile: "personal").map(\.draft.subject)
        == (action == .save ? ["Edited again"] : []))
  }

  @Test(arguments: [false, true]) @MainActor
  func failedDiscardOffersTheLastCheckpoint(replaced: Bool) async throws {
    let vault = DraftFixture()
    let model = try await openComposer(vault)
    model.edit { $0.subject = "Checkpointed" }
    try await model.session.checkpoint()
    let repository = replaced ? DraftRepository(vault) : model.session.repository
    vault.beforeCommit = {
      repository.adopt([model.retire()].compactMap(\.self))
      throw DraftFailure.unavailable
    }
    await model.perform(.discard)
    #expect(
      try await repository.recovered(profile: "personal").map(\.subject) == ["Checkpointed"])
  }

  @Test @MainActor func retiredEditorsOfferTheNewestEditOrTheLastCheckpoint() async throws {
    let vault = DraftFixture()
    let model = try await openComposer(vault)
    let repository = model.session.repository
    let other = try await repository.open(id: model.draft.id, profile: "personal")
    var older = other.value
    older.subject = "Older"
    older.updatedAt -= 1
    try other.edit(older)
    model.edit { $0.subject = "Newest" }
    let edits = [try #require(model.retire()), try #require(other.retire(older))]
    repository.adopt(edits)
    #expect(try await repository.recovered(profile: "personal").map(\.subject) == ["Newest"])

    let restored = try await repository.open(
      id: model.draft.id, profile: "personal", restoring: true)
    var next = restored.value
    next.subject = "Too late"
    vault.refuseJournal = true
    repository.adopt([try #require(restored.retire(next))])
    #expect(try await repository.recovered(profile: "personal").map(\.subject) == ["Newest"])
  }

  @Test @MainActor func undoRetiresCheckpointWhileUnchangedPeerStaysOpen() async throws {
    let vault = DraftFixture()
    let repository = DraftRepository(vault)
    let original = sender.message()
    _ = try await repository.create(original, profile: "personal")
    let peer = try await repository.open(id: original.id, profile: "personal")
    let editor = try await repository.open(id: original.id, profile: "personal")
    var correction = original
    correction.subject = "Undone"
    try editor.edit(correction)
    try await editor.checkpoint()
    try editor.edit(original)
    _ = try await editor.save()
    #expect(try await DraftRepository(vault).recovered(profile: "personal").isEmpty)
    #expect(!peer.closed)
  }

  @Test @MainActor func unchangedSendCannotAdoptAnotherWindowsContent() async throws {
    let vault = DraftFixture()
    let repository = DraftRepository(vault)
    var draft = sender.message()
    draft.enter("one@example.org", in: .to, finish: true)
    _ = try await repository.create(draft, profile: "personal")
    let session = try await repository.open(id: draft.id, profile: "personal")
    let model = ComposerModel(session: session, senders: [sender]) { _ in
      Issue.record("Unexpected Send")
    }
    model.editor.mount()
    model.edit { $0.subject = "Temporarily edited" }
    try await session.checkpoint()
    weak var released: DraftSession?
    do {
      let peer = try await repository.open(id: draft.id, profile: "personal")
      released = peer
      draft.subject = "Changed by another window"
      draft.body = Draft.paragraphs("Private")
      draft.to = []
      draft.enter("two@example.org", in: .to, finish: true)
      try peer.edit(draft)
      _ = try await peer.save()
      draft.subject = "Newer unsaved edits"
      try peer.edit(draft)
      try await peer.checkpoint()
    }
    #expect(released == nil)
    model.edit { $0.subject = "" }
    await model.perform(.expand)
    #expect(model.draft.to.first?.address == "one@example.org" && model.draft.body.text.isEmpty)
    await model.perform(.send)
    #expect(!model.closed && model.editor.view.isEditable && model.draft.subject.isEmpty)
    let restored = try await DraftRepository(vault).open(
      id: draft.id, profile: "personal", restoring: true)
    #expect(restored.value == draft)
  }

  @Test @MainActor func slashCommandPreservesIdenticalLinkedSuffixThroughUndo() async throws {
    var draft = sender.message()
    draft.body = Draft.paragraphs("1")
    draft.body[0].spans?[0].link = "https://example.org/one"
    let model = try await openComposer(DraftFixture(), draft: draft)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 440, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let editor = model.editor
    window.contentView = editor.view
    for (offset, character) in ["/", "1"].enumerated() {
      editor.view.string = editor.text.prefix(offset) + character + editor.text.dropFirst(offset)
      editor.changed(replacing: NSRange(location: offset, length: 0))
    }
    let undo = try #require(editor.view.undoManager)
    undo.removeAllActions()
    let previous = model.draft.body
    let query = try #require(SlashQuery(previous, selection: 2..<2))
    model.edit { try query.apply(to: &$0.body, kind: .heading1) }
    editor.replace(body: previous, caret: 0)
    #expect(model.draft.body[0].spans == draft.body[0].spans)
    undo.undo()
    #expect(editor.text == "/11")
    #expect(model.draft.body[0].spans?.last == draft.body[0].spans?.first)
  }

  @Test(arguments: [false, true]) @MainActor
  func templateInsertionUsesTheLatestNativeTextForCaretAndUndo(multiline: Bool) async throws {
    var draft = sender.message()
    draft.body = Draft.paragraphs("Details")
    let model = try await openComposer(DraftFixture(), draft: draft)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 440, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let body = model.editor.view
    window.contentView = body
    // The control has already changed before its delegate delivers the edit.
    body.string = "Hi 👋B"
    body.setSelectedRange(NSRange(location: 5, length: 0))
    let text = multiline ? "X\nY" : "..."
    model.insert(
      try Draft.Template(id: "end", name: "End", subject: "", body: Draft.paragraphs(text)))
    #expect(body.string == (multiline ? "Hi 👋\nX\nY\nB" : "Hi 👋...B"))
    #expect(body.selectedRange().location == (multiline ? 9 : 8))
    body.undoManager?.undo()
    #expect(body.string == "Hi 👋B" && body.selectedRange().location == 5)
    body.undoManager?.redo()
    body.insertText("!", replacementRange: body.selectedRange())
    #expect(body.string == (multiline ? "Hi 👋\nX\nY!\nB" : "Hi 👋...!B"))
  }

  @Test @MainActor func macBodyReturnsToTheTextSizeWhenDisplayOptionsChange() async throws {
    let model = try await openComposer(DraftFixture())
    let body = model.editor.view
    let font = try #require(body.font)
    // The frames' 15pt at the default text size.
    if NSFont.preferredFont(forTextStyle: .body).pointSize == NSFont.systemFontSize {
      #expect(font.pointSize == 15)
    }
    body.font = .systemFont(ofSize: font.pointSize + 5)
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    #expect(body.font == font)
  }

  @Test @MainActor func fieldsHaveNamesInTheAccessibilityTree() async throws {
    var draft = sender.message()
    draft.enter("ana@example.org", in: .to, finish: true)
    let model = try await openComposer(DraftFixture(), draft: draft)
    defer { model.tearDown() }
    model.showCopies()
    // SwiftUI builds the accessibility tree once something reads a launched app through this API.
    NSApp.finishLaunching()
    var role: CFTypeRef?
    AXUIElementCopyAttributeValue(
      AXUIElementCreateApplication(getpid()), kAXRoleAttribute as CFString, &role)
    try #require(role as? String == kAXApplicationRole)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 650, height: 600),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = NSHostingView(
      rootView: Color.clear.composer(
        .constant(model), readerWidth: 600, catalog: shippedCatalog()
      ) { _ in })
    window.orderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    func names(in element: Any) -> [String?] {
      guard let element = element as? any NSAccessibilityProtocol else { return [] }
      if element.accessibilityRole() == .textField { return [element.accessibilityLabel()] }
      return (element.accessibilityChildren() ?? []).flatMap(names)
    }
    #expect(names(in: window) == ["Signature for me@example.org", "Subject", "To", "Cc", "Bcc"])
  }

  @Test @MainActor func recipientFieldsAddAndRemoveRecipients() async throws {
    var draft = sender.message()
    for name in ["ana", "ben"] {
      draft.enter(name + "@example.org", in: .to, finish: true)
    }
    let drafts = DraftFixture()
    let model = try await openComposer(drafts, draft: draft)
    defer { model.tearDown() }
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 650, height: 600),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let content = NSHostingView(
      rootView: Color.clear.composer(
        .constant(model), readerWidth: 600, catalog: shippedCatalog()
      ) { _ in })
    window.contentView = content
    window.orderFront(nil)
    // Only the focus needs this. Other tests change selections while it waits, which clears a
    // choice, so nothing waits between choosing a recipient and Delete.
    func settle() async throws {
      content.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(50))
    }
    func delete() throws {
      window.sendEvent(
        try #require(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)))
      content.layoutSubtreeIfNeeded()
    }
    func fields(in view: NSView) -> [NSTextField] {
      view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields(in: $0) }
    }
    func people() -> [String] { model.draft.to.map { String($0.address.prefix(3)) } }
    try await settle()
    // The signature and Subject come before To, whose recipients start where Subject does.
    let entries = fields(in: content)
    let rows = entries.map { $0.convert($0.bounds, to: nil) }
    try #require(rows.count == 4)
    let first = NSPoint(x: rows[1].minX + 6, y: rows[2].midY)
    func clickFirst() throws {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        window.sendEvent(
          try #require(
            NSEvent.mouseEvent(
              with: type, location: first, modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
              context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
      }
      content.layoutSubtreeIfNeeded()
    }
    window.makeFirstResponder(entries[2])
    try await settle()
    try clickFirst()
    #expect(people() == ["ana", "ben"])
    try delete()
    #expect(people() == ["ben"])
    // With no text and no choice, Delete first chooses the last recipient.
    try delete()
    #expect(people() == ["ben"])
    try delete()
    #expect(people().isEmpty)
    // Selecting the typed text after a recipient takes Delete back to the text.
    model.enter("ben@example.org", in: .to, finish: true)
    model.enter("new", in: .to)
    try await settle()
    try clickFirst()
    let text = try #require(window.firstResponder as? NSTextView)
    text.setSelectedRange(NSRange(location: 0, length: 2))
    try delete()
    #expect(people() == ["ben"] && model.draft[entry: .to] == "w")
    // An address that becomes a recipient leaves the field, not only the Draft, so the next one
    // is not read as a duplicate. Only one window has the focus, so this shares the test above.
    text.selectAll(nil)
    model.showCopies()
    try await settle()
    for (index, role) in Draft.Field.allCases.enumerated() {
      let field = try #require(fields(in: content).suffix(3).dropFirst(index).first)
      window.makeFirstResponder(field)
      try await settle()
      let editor = try #require(field.currentEditor() as? NSTextView)
      func insert(_ text: String) {
        editor.insertText(text, replacementRange: editor.selectedRange())
      }
      func shows(_ text: String) async throws {
        try await waitUntil {
          content.layoutSubtreeIfNeeded()
          return editor.string == text
        }
      }
      for (name, end, whole) in [
        ("typed", ",", false), ("pasted", ",", true), ("return", "", true),
      ] {
        let address = "\(name)@\(role.rawValue.lowercased()).example"
        for part in whole ? [address + end] : (address + end).map(String.init) {
          insert(part)
          // Slow typing lets the view update between keys. Every other case here is fast.
          if !whole { try await settle() }
        }
        if end.isEmpty { editor.insertNewline(nil) }
        try await shows("")
        #expect(model.draft[keyPath: role.recipients].last?.address == address)
        #expect(model.notices[role] == nil, "\(role) \(name)")
        #expect(field.currentEditor() === editor && window.firstResponder === editor)
      }
      insert(try #require(model.draft[keyPath: role.recipients].last).address)
      editor.insertNewline(nil)
      try await shows("")
      #expect(model.notices[role] == .duplicate, "\(role) duplicate at Return")
      // A busy app can receive more edits before the view updates: here "x" is replaced, the "t"
      // of the third address is refused at first, and text follows a duplicate and Return held down.
      // The last address starts with the one before it.
      var quick = ["first", "second", "third", "fourth"].map {
        "\($0)@\(role.rawValue.lowercased()).example"
      }
      quick.append(quick[3] + "s")
      insert(quick[0])
      #expect(model.notices[role] == nil, "\(role) typing after a duplicate at Return")
      insert(",x")
      editor.setSelectedRange(NSRange(location: editor.selectedRange().location - 1, length: 1))
      insert(quick[1] + ",")
      #expect(model.notices[role] == nil, "\(role) replaced")
      drafts.profileFailure = .locked
      insert("t")
      drafts.profileFailure = nil
      insert(quick[2].dropFirst() + ",")
      insert(quick[0] + ",")
      #expect(model.notices[role] == .duplicate)
      insert(quick[3])
      #expect(model.notices[role] == nil, "\(role) after a duplicate")
      try await shows(quick[3])
      for _ in 1...2 { editor.insertNewline(nil) }
      #expect(model.notices[role] == nil, "\(role) after two Returns")
      insert(quick[4] + ",")
      try await shows("")
      #expect(model.draft[keyPath: role.recipients].suffix(5).map(\.address) == quick)
      #expect(model.notices[role] == nil, "\(role) quick")
    }
  }

  @Test @MainActor func nativeUndoAndPlainPasteStayWithTheFocusedComposer() async throws {
    let vault = DraftFixture()
    var draft = sender.message()
    draft.enter("one@example.org", in: .to, finish: true)
    let model = try await openComposer(vault, draft: draft)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 650, height: 600),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let catalog = shippedCatalog()
    let body = model.editor.view
    window.contentView = NSHostingView(
      rootView: Color.clear.composer(
        .constant(model), readerWidth: 600, catalog: catalog
      ) { _ = $0.window?.makeFirstResponder($0) })
    window.contentView?.layoutSubtreeIfNeeded()
    #expect(body.window === window)
    #expect(body.accessibilityLabel() == catalog.text("drafts.body"))
    #expect(window.makeFirstResponder(body))
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.setString("<img src='https://invalid.example/tracker'>", forType: .html)
    pasteboard.setString("Safe text", forType: .string)
    #expect(body.readSelection(from: pasteboard))
    #expect(model.draft.body.text == "Safe text" && model.draft.assets.isEmpty)
    try await model.session.checkpoint()
    window.setContentSize(NSSize(width: 440, height: 500))
    #expect(window.firstResponder === body)
    body.undoManager?.undo()
    #expect(model.draft.body.text.isEmpty)
    vault.beforeRead = { throw DraftFailure.unavailable }
    await model.perform(.save)
    #expect(model.problem == .save(.save) && body.isEditable)
    #expect(try await DraftRepository(vault).recovered(profile: "personal").isEmpty)
    model.insert(
      try Draft.Template(
        id: "intro", name: "Intro", subject: "Welcome", body: Draft.paragraphs("Hello")))
    #expect(body.string == "Hello" && model.draft.subject == "Welcome")
    body.undoManager?.undo()
    #expect(body.string.isEmpty && model.draft.subject.isEmpty)
    model.choose(.init(connection: "work", address: "b@example.org"))
    #expect(model.draft.signature == nil)
    body.undoManager?.undo()
    #expect(
      model.draft.signature == sender.signature && model.draft.connection == sender.connection)
    var linked = Draft.paragraphs("Details")
    linked[0].spans?[0].link = "https://example.org"
    linked[0].spans?[0].marks = [.bold]
    model.insert(try Draft.Template(id: "details", name: "Details", subject: "Plan", body: linked))
    body.undoManager?.removeAllActions()
    body.setSelectedRange(NSRange(location: 0, length: 7))
    body.deleteBackward(nil)
    #expect(model.draft.body.text.isEmpty)
    body.undoManager?.undo()
    await model.perform(.save)
    #expect(try await DraftRepository(vault).list(profile: "personal").first?.draft.body == linked)
  }
#endif

#if os(iOS)
  import UIKit
  import SwiftUI

  @Test @MainActor func adaptiveComposerKeepsSelectionAndUndoAcrossIPadWidths() async throws {
    let repository = DraftRepository(DraftFixture())
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let session = try await repository.open(id: draft.id, profile: "personal")
    let model = ComposerModel(session: session, senders: [sender]) { _ in
      Issue.record("Unexpected Send")
    }
    let catalog = shippedCatalog()
    let host = UIHostingController(
      rootView: Color.clear.composer(
        .constant(model), readerWidth: 480, catalog: catalog,
        focus: { _ = $0.becomeFirstResponder() }, sheetGuard: { _ in EmptyView() }))
    // Package tests run without an app, so no scene exists for init(windowScene:).
    @diagnose(DeprecatedDeclaration, as: ignored)
    func sceneless() -> UIWindow { UIWindow(frame: CGRect(x: 0, y: 0, width: 1100, height: 900)) }
    let window = sceneless()
    window.rootViewController = host
    host.traitOverrides.horizontalSizeClass = .regular
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    window.layoutIfNeeded()
    host.view.layoutIfNeeded()
    let view = model.editor.view
    #expect(view.isDescendant(of: host.view) && model.placement(compact: false) == .card)
    view.insertText("Last edit")
    view.selectedRange = NSRange(location: 2, length: 3)
    let undo = try #require(view.undoManager)
    window.frame.size.width = 390
    host.traitOverrides.horizontalSizeClass = .compact
    window.layoutIfNeeded()
    host.view.layoutIfNeeded()
    #expect(view.isDescendant(of: host.view) && model.placement(compact: true) == .full)
    #expect(view.selectedRange == NSRange(location: 2, length: 3) && view.undoManager === undo)
    #expect(view.accessibilityLabel == catalog.text("drafts.body"))
    undo.undo()
    #expect(view.text.isEmpty && model.draft.body.text.isEmpty)
    undo.redo()
    #expect(view.text == "Last edit" && model.draft.body.text == "Last edit")
    await model.perform(.save)
    #expect(try await repository.list(profile: "personal").first?.draft.body.text == "Last edit")
    let next = try await repository.open(id: draft.id, profile: "personal")
    let sheet = ComposerModel(session: next, senders: [sender], compact: true) { _ in }
    #expect(sheet.placement(compact: false) == .sheet)
  }

  @Test(arguments: ["Quarterly plans", "ann@example"])
  @MainActor func resizingTheComposerKeepsItsFieldAndSelection(_ text: String) async throws {
    let repository = DraftRepository(DraftFixture())
    var draft = sender.message()
    draft.subject = "Quarterly plans"
    draft[entry: .to] = "ann@example"
    _ = try await repository.create(draft, profile: "personal")
    let model = ComposerModel(
      session: try await repository.open(id: draft.id, profile: "personal"), senders: [sender]
    ) { _ in }
    defer { model.tearDown() }
    let host = UIHostingController(
      rootView: Color.clear.composer(
        .constant(model), readerWidth: 480, catalog: shippedCatalog(), focus: { _ in },
        sheetGuard: { _ in EmptyView() }))
    @diagnose(DeprecatedDeclaration, as: ignored)
    func sceneless() -> UIWindow { UIWindow(frame: CGRect(x: 0, y: 0, width: 1100, height: 900)) }
    let window = sceneless()
    window.rootViewController = host
    host.traitOverrides.horizontalSizeClass = .regular
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    host.view.layoutIfNeeded()
    func field(in view: UIView) -> UITextField? {
      if let field = view as? UITextField, field.text == text { return field }
      return view.subviews.lazy.compactMap(field(in:)).first
    }
    func selected() -> NSRange? {
      guard let field = field(in: host.view), field.isFirstResponder,
        let range = field.selectedTextRange
      else { return nil }
      return NSRange(
        location: field.offset(from: field.beginningOfDocument, to: range.start),
        length: field.offset(from: range.start, to: range.end))
    }
    try await waitUntil { field(in: host.view) != nil }
    let first = try #require(field(in: host.view))
    #expect(first.becomeFirstResponder())
    // SwiftUI takes the focus up in the next turn of the main queue, which nothing here shows.
    await Task { @MainActor in }.value
    let start = try #require(first.position(from: first.beginningOfDocument, offset: 2))
    first.selectedTextRange = first.textRange(
      from: start, to: try #require(first.position(from: start, offset: 3)))
    var last: UITextField? = first
    for size in [UIUserInterfaceSizeClass.compact, .regular] {
      window.frame.size.width = size == .compact ? 390 : 1100
      host.traitOverrides.horizontalSizeClass = size
      host.view.layoutIfNeeded()
      try await waitUntil {
        field(in: host.view) !== last && selected() == NSRange(location: 2, length: 3)
      }
      last = field(in: host.view)
    }
    #expect(model.draft[entry: .to] == "ann@example" && model.notices[.to] == nil)
  }

  /// A docked keyboard leaves an iPad's reply 340pt, where its format bar takes two lines.
  @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
  @MainActor func aShortDockFitsItsFieldsBetweenItsBars(
    _ size: UIContentSizeCategory
  ) async throws {
    let repository = DraftRepository(DraftFixture())
    var draft = sender.response(
      .replyAll, message: "one", thread: nil, subject: "Plans", headers: [:], received: "Sunday",
      readable: "When?")
    draft[entry: .to] = "ann@example"
    _ = try await repository.create(draft, profile: "personal")
    let model = ComposerModel(
      session: try await repository.open(id: draft.id, profile: "personal"), senders: [sender]
    ) { _ in }
    defer { model.tearDown() }
    let host = UIHostingController(
      rootView: Color.clear.composer(
        .constant(model), readerWidth: 440, catalog: shippedCatalog(), focus: { _ in },
        sheetGuard: { _ in EmptyView() }
      )
      .ignoresSafeArea())
    @diagnose(DeprecatedDeclaration, as: ignored)
    func sceneless() -> UIWindow { UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 340)) }
    let window = sceneless()
    window.rootViewController = host
    host.traitOverrides.horizontalSizeClass = .regular
    host.traitOverrides.preferredContentSizeCategory = size
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    host.view.layoutIfNeeded()
    #expect(model.placement(compact: false) == .dock)
    func field(in view: UIView) -> UITextField? {
      if let field = view as? UITextField, field.text == "ann@example" { return field }
      return view.subviews.lazy.compactMap(field(in:)).first
    }
    try await waitUntil { field(in: host.view) != nil }
    let field = try #require(field(in: host.view))
    #expect(field.becomeFirstResponder())
    let ancestors = sequence(first: field as UIView, next: \.superview)
    let fields = try #require(ancestors.first { $0 is UIScrollView })
    // The bar with From and Send below the fields is 56pt tall.
    try await waitUntil {
      host.view.layoutIfNeeded()
      let frame = fields.convert(fields.bounds, to: window)
      return frame.height >= 60 && frame.maxY <= 340 - 56
    }
  }

  @Test @MainActor func formatControlsFollowTheMobileEditorAndItsUndo() async throws {
    let repository = DraftRepository(DraftFixture())
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let model = ComposerModel(
      session: try await repository.open(id: draft.id, profile: "personal"), senders: [sender]
    ) { _ in }
    defer { model.tearDown() }
    let (editor, view) = (model.editor, model.editor.view)
    editor.mount()
    // The keyboard asks the delegate before it inserts, which `insertText` alone does not.
    func type(_ text: String) {
      let range = NSValue(range: view.selectedRange)
      if editor.textView(view, shouldChangeTextInRanges: [range], replacementText: text) {
        view.insertText(text)
      }
    }
    type("Plans ")
    editor.toggle(.bold)
    #expect(model.format.marks == [.bold])
    type("now")
    #expect(model.draft.body[0].spans?.map(\.text) == ["Plans ", "now"])
    #expect(model.draft.body[0].spans?.last?.marks == [.bold])
    type("\n")
    editor.choose(.bulleted)
    type("First")
    type("\n")
    #expect(model.draft.body.map(\.kind) == [.paragraph, .bulleted, .bulleted])
    // Return in an empty item ends the list without adding a line.
    type("\n")
    #expect(model.draft.body.map(\.kind) == [.paragraph, .bulleted, .paragraph])
    view.selectedRange = NSRange(location: 0, length: 5)
    let plain = model.draft.body
    let undo = try #require(view.undoManager)
    undo.removeAllActions()
    editor.toggle(.italic)
    #expect(model.format.marks == [.italic] && model.draft.body != plain)
    undo.undo()
    #expect(model.draft.body == plain)
    let link = try #require(model.format.link)
    editor.link(link, of: plain, text: "Plan", to: "https://example.org/")
    #expect(view.text == "Plan now\nFirst\n")
    #expect(model.draft.body[0].spans?.first?.link == "https://example.org/")
  }
#endif

@MainActor func shippedCatalog() -> InterfaceCatalog {
  InterfaceCatalog(
    directory: URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL)
}

/// A signed-in device whose Keychain and recovery records lock together. The records keep their
/// folder entries but cannot be read, as under complete file protection.
private final class LockableDevice: DeviceKeychain.Store {
  private struct State {
    var items = [String: Data]()
    var locked = false
    var folder: URL?
    /// The records before the write that locks the device.
    var records: [URL: Data]?

    mutating func lock(_ locked: Bool) throws {
      self.locked = locked
      for url in try files() {
        try FileManager.default.setAttributes(
          [.posixPermissions: locked ? 0 : 0o600], ofItemAtPath: url.path)
      }
    }

    func files() throws -> [URL] {
      guard let folder, FileManager.default.fileExists(atPath: folder.path) else { return [] }
      return try FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: nil)
    }

    func read() throws -> [URL: Data] {
      try Dictionary(uniqueKeysWithValues: files().map { ($0, try Data(contentsOf: $0)) })
    }
  }

  private let state = Mutex(State())

  var locked: Bool {
    get { state.withLock { $0.locked } }
    set { #expect(throws: Never.self) { try state.withLock { try $0.lock(newValue) } } }
  }

  /// Locks once the store in this directory has written a record.
  func lockAfterNextRecord(in directory: URL) {
    #expect(throws: Never.self) {
      try state.withLock {
        $0.folder = directory.appending(path: "composer-recovery")
        $0.records = try $0.read()
      }
    }
  }

  private var available: Bool {
    state.withLock { state in
      if let records = state.records, (try? state.read()) != records {
        state.records = nil
        #expect(throws: Never.self) { try state.lock(true) }
      }
      return !state.locked
    }
  }

  @MainActor func launch(_ directory: URL) throws -> DraftRepository {
    // Without a copy in memory, as on a locked iPhone.
    let items = DeviceKeychain.Items(self, available: false)
    let store = RegistrationStore(
      keys: DeviceKeychain(service: "registration", items: items), deployment: "", clientID: "",
      provider: NativeGoogleRegistrationProvider(clientID: "", presentation: { nil }),
      mailCache: PrivateInboxStore(
        directory: directory, service: "store", items: items,
        protectedDataAvailable: { self.available }),
      connect: { _, _, _ in throw RegistrationError.unavailable })
    try store.save(
      SavedRegistration(
        deployment: "", clientID: "", deviceIdentifier: "device", subject: "subject",
        identityCredential: Data(),
        product: ProductRegistrationReceipt(
          productAccountId: "account", trustedDeviceId: "device", trustedDeviceCredential: "")))
    let account = MailboxScope.Account(id: "account")
    return DraftRepository(
      try AppleSession(SessionVault(store)).drafts(account: account), automaticSync: false)
  }

  private func withItems<T>(_ work: (inout [String: Data]) throws -> T) throws -> T {
    try state.withLock { state in
      guard !state.locked else { throw PrivateInboxError.locked }
      return try work(&state.items)
    }
  }

  func read(service: String, account: String) throws -> Data? {
    try withItems { $0[service + "/" + account] }
  }
  func accounts(service: String) throws -> [String] { [] }
  func insert(_ data: Data, service: String, account: String) throws {
    try withItems { $0[service + "/" + account] = data }
  }
  func update(_ data: Data, service: String, account: String) throws -> Bool {
    try withItems { items in
      guard items[service + "/" + account] != nil else { return false }
      items[service + "/" + account] = data
      return true
    }
  }
  func remove(service: String, account: String) throws {
    try withItems { $0[service + "/" + account] = nil }
  }
}
