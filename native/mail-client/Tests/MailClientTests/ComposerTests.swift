import Foundation
import MailDomain
@testable import MailEngine
@testable import MailPresentation
import MailScenarios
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
  @testable import PrivateInbox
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
    assistance: AssistanceSettings? = nil, automaticSync: Bool = true,
    admit: @escaping (DraftRevision) async throws -> Void = { _ in Issue.record("Unexpected Send") }
  ) async throws -> ComposerModel {
    _ = NSApplication.shared
    let repository = DraftRepository(vault, automaticSync: automaticSync)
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
    #expect(model.closed && model.session.closed)
    #expect(try await vault.recoveries().isEmpty)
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
    let repository = DraftRepository(vault, automaticSync: false)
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
    try await waitUntil { !inbox.session.autosavePending && !window.session.autosavePending }
    #expect(vault.journalFailures.isEmpty)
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

  // Both windows write the Draft's one recovery record.
  @Test(.hangLimit) @MainActor func activationKeepsTheNewestEditOfASharedDraft() async throws {
    let vault = DeliveryFixture()
    let newer = try await openComposer(vault)
    let repository = newer.session.repository
    let id = newer.draft.id
    let older = try await repository.open(id: id, profile: "personal")
    var edit = older.value
    edit.subject = "Older"
    // The clock moves back after this edit, so the newer one has an earlier date.
    edit.updatedAt = Date.now.timeIntervalSince1970 * 1000 + 600_000
    let runtime = RefreshCoordinator(
      outbox: try repository.outbox(), workers: [], hold: { _ in false }, release: {},
      route: { _ in nil }, reconcile: { _ in })
    defer { runtime.retire() }
    try older.edit(edit)
    try await older.checkpoint()
    vault.journalFailures = [SessionFailure.locked]
    newer.edit { $0.subject = "Newest" }
    try await waitUntil { !newer.session.autosavePending }
    #expect(vault.journalFailures.isEmpty)

    // Refused input that the older window's Draft never took stays in its editor.
    let stale = ComposerModel(session: older, senders: [sender]) { _ in }
    stale.editor.mount()
    stale.editor.view.string = "Refused earlier"

    let token = vault.recovery[id]?.token
    runtime.becomeActive()
    try await waitUntil { vault.recovery[id]?.token != token }
    // A write by the older window would have started with the first one.
    await older.settle()
    #expect(older.value.body.text.isEmpty)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Newest"])
    withExtendedLifetime(stale) {}
  }

  // The older window still waits to follow the Draft to its conflict copy.
  @Test(.hangLimit) @MainActor func activationKeepsTheNewestEditOfAMovedDraft() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    let copy = draft.copyForConflict()
    _ = try await repository.create(draft, profile: "personal")
    _ = try await repository.create(copy, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    for (window, subject) in [(older, "Older"), (newer, "Newest")] {
      try edit(window, subject)
      try await window.checkpoint()
    }
    vault.profileFailure = .locked
    repository.follow(draft, to: copy)
    vault.profileFailure = nil
    #expect(newer.value.id == draft.id && older.value.id == draft.id)

    for _ in 0..<2 {
      repository.retryAutosaves()
      await newer.settle()
      await older.settle()
    }
    #expect(newer.value.id == copy.id)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal")
        .first { $0.id == copy.id }?.subject == "Newest")
  }

  @MainActor private func edit(_ window: DraftSession, _ subject: String) throws {
    var edit = window.value
    edit.subject = subject
    try window.edit(edit)
  }

  // Only the newer window follows the move, because the older one started from another version.
  // The move can come before or after its write to the old record has finished.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func activationKeepsTheOldRecordOfAMovedEdit(_ unfinished: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    try edit(newer, "Saved")
    let saved = try await newer.save().draft
    let copy = saved.copyForConflict()
    _ = try await repository.create(copy, profile: "personal")
    vault.journalFailures = [DraftFailure.unavailable]
    try edit(older, "Older")
    try? await older.checkpoint()
    try edit(newer, "Newest")
    let write = try newer.queueCheckpoint()
    if !unfinished { try await write.value }
    repository.follow(saved, to: copy)
    #expect(newer.value.id != draft.id && older.value.id == draft.id)
    if !unfinished {
      vault.journalFailures = [DraftFailure.unavailable]
      try? await newer.checkpoint()
      vault.journalFailures = [DraftFailure.unavailable]
    }
    repository.retryAutosaves()
    await newer.settle()
    await older.settle()
    #expect(vault.journalFailures.isEmpty)
    // A write that had not started goes to the new record, which leaves the old one to the other
    // window.
    #expect(
      try await Set(DraftRepository(vault).recovered(profile: "personal").map(\.subject))
        == (unfinished ? ["Newest", "Older"] : ["Newest"]))
  }

  // Only the older window has to follow the move, so each window then has its own record.
  @Test(.hangLimit) @MainActor func activationMovesAnOlderEditToItsOwnRecord() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    try edit(older, "Saved")
    let saved = try await older.save().draft
    let copy = saved.copyForConflict()
    _ = try await repository.create(copy, profile: "personal")
    try edit(older, "Checkpoint")
    try await older.checkpoint()
    for (window, subject) in [(older, "Older"), (newer, "Newest")] {
      vault.journalFailures = [SessionFailure.locked]
      try edit(window, subject)
      try? await window.checkpoint()
    }
    // This text is older than the other window's edit, so it must not hold that edit back.
    let composer = ComposerModel(session: older, senders: [sender]) { _ in }
    composer.editor.mount()
    composer.editor.view.string = "Refused earlier"
    vault.profileFailure = .locked
    repository.follow(saved, to: copy)
    vault.profileFailure = nil
    #expect(older.value.id == draft.id)

    repository.retryAutosaves()
    await older.settle()
    await newer.settle()
    let recovered = try await DraftRepository(vault).recovered(profile: "personal")
    let moved = recovered.first { $0.id == copy.id }
    #expect(moved?.subject == "Older" && moved?.body.text == "Refused earlier")
    #expect(recovered.first { $0.id == draft.id }?.subject == "Newest")
    withExtendedLifetime(composer) {}
  }

  // Two windows follow the move and the newer one replaces the other's record. Neither needs the
  // original's record afterwards.
  @Test(.hangLimit) @MainActor func activationStoresAnEditAfterOtherWindowsMove() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let left = try await repository.open(id: draft.id, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Saved")
    let saved = try await first.save().draft
    let copy = saved.copyForConflict()
    _ = try await repository.create(copy, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    vault.refusedTexts = ["Left"]
    try edit(left, "Left")
    try? await left.checkpoint()
    for (window, subject) in [(first, "First"), (second, "Second")] {
      try edit(window, subject)
      try await window.checkpoint()
    }
    vault.profileFailure = .locked
    repository.follow(saved, to: copy)
    vault.profileFailure = nil

    for _ in 0..<2 {
      repository.retryAutosaves()
      for window in [first, second, left] { await window.settle() }
      vault.refusedTexts = []
    }
    let recovered = try await DraftRepository(vault).recovered(profile: "personal")
    #expect(recovered.first { $0.id == copy.id }?.subject == "Second")
    #expect(recovered.first { $0.id == draft.id }?.subject == "Left")
  }

  @Test(.hangLimit) @MainActor func activationKeepsTheNewestEditOfAWindowThatIsGone() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    var newer: DraftSession? = try await repository.open(id: draft.id, profile: "personal")
    weak let gone = newer
    try edit(older, "Older")
    try await older.checkpoint()
    try edit(#require(newer), "Newest")
    try await newer?.checkpoint()
    newer = nil
    try await waitUntil { gone == nil }

    repository.retryAutosaves()
    await older.settle()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Newest"])
    // Typing makes this window's edit the newest.
    try edit(older, "Typed later")
    try await older.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
        == ["Typed later"])
  }

  // The moved edit is stored in its copy, so the original's record that stays behind is not needed.
  @Test(.hangLimit) @MainActor func aRecordLeftByAMoveIsReplaced() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    var window: DraftSession? = try await repository.open(id: draft.id, profile: "personal")
    weak let gone = window
    let saved: Draft
    do {
      let moved = try #require(window)
      try edit(moved, "Saved")
      saved = try await moved.save().draft
    }
    let copy = saved.copyForConflict()
    _ = try await repository.create(copy, profile: "personal")
    try edit(older, "Older")
    try edit(#require(window), "Moved")
    try await window?.checkpoint()
    repository.follow(saved, to: copy)
    vault.refuseForget = true
    try await window?.checkpoint()
    _ = try await window?.save()
    try await window?.close(.saved)
    window = nil
    try await waitUntil { gone == nil }
    #expect(vault.recovery[draft.id] != nil)

    try await older.checkpoint()
    let recovered = try await DraftRepository(vault).recovered(profile: "personal")
    #expect(recovered.first { $0.id == draft.id }?.subject == "Older")
  }

  @Test(.hangLimit) @MainActor func aRecordThatCouldNotBeRemovedKeepsTheNewestEdit() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    try edit(older, "Older")
    try edit(newer, "Newest")
    try await newer.checkpoint()
    vault.refuseForget = true
    vault.refusedTexts = ["Newest", "Older"]
    await #expect(throws: DraftFailure.unavailable) { try await newer.close() }
    vault.refuseForget = false
    vault.refusedTexts = ["Newest"]
    try await older.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Newest"])
  }

  // Another window could edit and save the Draft before a second autosave is due.
  @Test(.hangLimit) @MainActor func activationStartsNoAutosaveBehindAnUnfinishedOne() async throws {
    let vault = DeliveryFixture()
    let model = try await openComposer(vault)
    model.edit { $0.subject = "Saving" }
    let write = try model.session.queueCheckpoint()
    model.editor.view.string = "Refused"
    model.session.repository.retryAutosaves()
    #expect(model.draft.body.text.isEmpty)
    try await write.value
    #expect(!model.session.autosavePending)
    // Another window can still keep this one from writing after its text is taken.
    model.session.takeEditorText()
    #expect(model.draft.body.text == "Refused" && !model.session.autosavePending)
    model.session.repository.retryAutosaves()
    await model.session.settle()
    let recovered = try await DraftRepository(vault).recovered(profile: "personal")
    #expect(recovered.map(\.body.text) == ["Refused"])
  }

  // The older window's autosave is due or already queued, so it runs after the retried one.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func activationKeepsTheNewestEditFromAPendingAutosave(_ queued: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    try edit(older, "Older")
    try edit(newer, "Newest")
    vault.journalFailures = [SessionFailure.locked]
    try? await newer.checkpoint()
    #expect(vault.journalFailures.isEmpty && !newer.autosavePending)
    if queued { for _ in 0..<2 { try older.queueCheckpoint() } }
    #expect(older.autosavePending)

    repository.retryAutosaves()
    try await waitUntil { !older.autosavePending && !newer.autosavePending }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Newest"])
    // Without the newer edit, the older one gets the record.
    try await newer.close()
    await older.settle()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Older"])
  }

  // The third window repeats the oldest edit, which then takes over its record. A Save has already
  // used that record, so the oldest edit is stored again. The oldest window can be gone as well.
  @Test(.hangLimit, arguments: [false, true], [false, true]) @MainActor
  func activationStoresAnEditAfterAnotherWindowEnds(_ save: Bool, gone: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    var oldest: DraftSession? = try await repository.open(id: draft.id, profile: "personal")
    weak let window = oldest
    let newer = try await repository.open(id: draft.id, profile: "personal")
    let third = try await repository.open(id: draft.id, profile: "personal")
    vault.refusedTexts = ["Newest"]
    try edit(#require(oldest), "Shared")
    try await oldest?.checkpoint()
    try edit(newer, "Newest")
    try? await newer.checkpoint()
    try edit(third, "Shared")
    try await third.checkpoint()
    if save { _ = try await third.save() } else { try await third.close() }
    await oldest?.settle()
    await newer.settle()
    let stored = try #require(vault.recovery[draft.id]?.document)
    #expect(
      try JSONDecoder().decode(Recovery.self, from: Data(stored.utf8)).version.subject == "Shared")
    if gone {
      oldest = nil
      try await waitUntil { window == nil }
    }

    vault.refusedTexts = []
    repository.retryAutosaves()
    await newer.settle()
    // Nobody could store the text of the window that is gone again.
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
        == [gone && !save ? "Shared" : "Newest"])
    withExtendedLifetime(oldest) {}
  }

  // The first window repeats another window's edit and undoes it, so that window takes over the
  // record. It then goes away with an edit that is newer or older than the remaining window's. The
  // retry keeps it, because nobody could store it again.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRecordTakesThePlaceOfTheEditThatNeedsIt(_ newer: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let left = try await repository.open(id: draft.id, profile: "personal")
    var heir: DraftSession? = try await repository.open(id: draft.id, profile: "personal")
    weak let window = heir
    vault.refusedTexts = ["Left", "Refused"]
    if newer {
      try edit(first, "Shared")
      try await first.checkpoint()
    } else {
      try edit(#require(heir), "Shared")
      try await heir?.checkpoint()
    }
    try edit(left, "Left")
    try? await left.checkpoint()
    if newer {
      vault.journalFailures = [SessionFailure.locked]
      try edit(#require(heir), "Shared")
      try? await heir?.checkpoint()
    } else {
      try edit(first, "Shared")
      try await first.checkpoint()
      try edit(#require(heir), "Refused")
      try? await heir?.checkpoint()
    }
    try edit(first, draft.subject)
    try await first.checkpoint()
    await heir?.settle()
    await left.settle()
    heir = nil
    try await waitUntil { window == nil }

    vault.refusedTexts = []
    repository.retryAutosaves()
    await left.settle()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
        == ["Shared"])
  }

  // The window gets the record of a later edit while its earlier write, and the cleanup of an undone
  // edit, still wait.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aWaitingWriteKeepsALaterRecord(_ undone: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    vault.journalFailures = [SessionFailure.locked]
    try edit(window, "Older")
    try? await window.checkpoint()
    try edit(other, "Shared")
    try await other.checkpoint()
    try edit(other, draft.subject)
    var started = false
    var finish = false
    let slow = Task {
      try await repository.serially {
        started = true
        try await waitUntil { finish }
      }
    }
    try await waitUntil { started }
    var queue = repository.journaling
    repository.retryAutosaves()
    try await waitUntil { repository.journaling != queue }
    queue = repository.journaling
    if undone {
      // The second write waits behind the other window's record, and the cleanup behind that write.
      try window.queueCheckpoint()
      try edit(window, draft.subject)
      try window.queueCheckpoint()
    }
    try edit(window, "Shared")
    try other.queueCheckpoint()
    // Both writes wait now.
    try await waitUntil { repository.journaling != queue }
    finish = true
    try await slow.value
    await window.settle()
    await other.settle()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Shared"])
  }

  // Activation replaces the older window's record. It comes back when the newer edit is undone.
  @Test(.hangLimit) @MainActor func anUndoneEditGivesTheRecordBack() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    try edit(older, "Older")
    try await older.checkpoint()
    vault.journalFailures = [SessionFailure.locked]
    try edit(newer, "Newer")
    try? await newer.checkpoint()
    repository.retryAutosaves()
    await newer.settle()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Newer"])
    // The older edit is written once.
    vault.journalFailures = [nil, DraftFailure.unavailable]
    try edit(newer, draft.subject)
    try await newer.checkpoint()
    await older.settle()
    #expect(vault.journalFailures.count == 1)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Older"])
  }

  // The oldest window takes over the record, so the other edit is now the newest.
  @Test(.hangLimit) @MainActor func anEditIsStoredAfterAnOlderOneTakesTheRecord() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let oldest = try await repository.open(id: draft.id, profile: "personal")
    let middle = try await repository.open(id: draft.id, profile: "personal")
    let newest = try await repository.open(id: draft.id, profile: "personal")
    try edit(oldest, "Shared")
    try await oldest.checkpoint()
    try edit(middle, "Middle")
    try edit(newest, "Shared")
    try await newest.checkpoint()
    try await middle.checkpoint()
    try await newest.close()
    await middle.settle()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Middle"])
  }

  // The newer record goes away while this window is busy with a Discard that then fails.
  @Test(.hangLimit) @MainActor func aFailedDiscardStoresTheEdit() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    try edit(older, "Older")
    try edit(newer, "Newer")
    try await newer.checkpoint()
    try await older.checkpoint()
    vault.beforeCommit = {
      try await newer.close()
      throw DraftFailure.unavailable
    }
    await #expect(throws: DraftFailure.unavailable) { try await older.close(discard: true) }
    await older.settle()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Older"])
  }

  // The first window returns to its stored edit, or another window makes the same edit. Storage
  // refuses that window's own write, but the text is stored, so an older edit must not replace it.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRepeatedEditKeepsTheStoredRecord(_ sameWindow: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    let third = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Stored")
    try await first.checkpoint()
    vault.refusedTexts = ["Stored", "Older"]
    try edit(second, "Older")
    try? await second.checkpoint()
    let last = sameWindow ? first : third
    try edit(last, "Changed")
    try edit(last, "Stored")
    try? await last.checkpoint()
    vault.refusedTexts = ["Stored"]
    try? await second.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Stored"])
  }

  @Test(.hangLimit) @MainActor func anEditRepeatedDuringAWriteKeepsTheStoredRecord() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    let third = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Stored")
    try edit(second, "Older")
    vault.beforeJournal = { try edit(third, "Stored") }
    try await first.checkpoint()
    vault.refusedTexts = ["Stored"]
    try? await third.checkpoint()
    try await second.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Stored"])
  }

  // The oldest and the third window have the edit of the record that the last one gives away.
  @Test(.hangLimit) @MainActor func theNewestWindowTakesOverARecord() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    var windows = [DraftSession]()
    for subject in ["Shared", "Middle", "Shared", "Shared"] {
      let window = try await repository.open(id: draft.id, profile: "personal")
      try edit(window, subject)
      try await window.checkpoint()
      windows.append(window)
    }
    vault.refusedTexts = ["Shared"]
    try edit(windows[3], draft.subject)
    try await windows[3].checkpoint()
    for window in windows { await window.settle() }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Shared"])
  }

  // The second window passes through the first one's edit before it saves another one.
  @Test(.hangLimit) @MainActor func aSaveKeepsTheRecordOfAnotherWindow() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Kept")
    try await first.checkpoint()
    try edit(second, "Kept")
    try await second.checkpoint()
    try edit(second, "Saved")
    vault.refusedTexts = ["Kept"]
    _ = try await second.save()
    await first.settle()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Kept"])
  }

  // The newest window saves a conflict copy, which leaves the original's record to the older one.
  @Test(.hangLimit) @MainActor func aSavedCopyLeavesTheRecordToTheOtherWindow() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    let third = try await repository.open(id: draft.id, profile: "personal")
    try edit(third, "Stored first")
    _ = try await third.save()
    try edit(older, "Older")
    try edit(newer, "Newer")
    try await newer.checkpoint()
    try await older.checkpoint()
    #expect(try await newer.save().draft.id != draft.id)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Older"])
  }

  // The removal after the Save can fail, so the commit itself has to use up the old record.
  @Test(.hangLimit) @MainActor func aSaveAfterAMoveUsesUpTheOldRecord() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    let copy = draft.copyForConflict()
    for version in [draft, copy] { _ = try await repository.create(version, profile: "personal") }
    let window = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Moved")
    try await window.checkpoint()
    repository.follow(draft, to: copy)
    vault.refuseForget = true
    _ = try await window.save()
    #expect(try await vault.recoveries().isEmpty)
    // The next checkpoint removes the file.
    #expect(!vault.recovery.isEmpty)
    vault.refuseForget = false
    try await window.checkpoint()
    #expect(vault.recovery.isEmpty)
  }

  // A Save uses up the record while another window makes the same edit.
  @Test(.hangLimit) @MainActor func anEditRepeatedDuringASaveIsStored() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Shared")
    try await first.checkpoint()
    vault.beforeCommit = { try edit(second, "Shared") }
    _ = try await first.save()
    try await second.checkpoint()
    #expect(try await vault.recoveries().count == 1)
  }

  // The first window closes or undoes the shared edit, and is gone before the other one closes.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aWindowThatEndedDoesNotKeepARecord(_ undone: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    var first: DraftSession? = try await repository.open(id: draft.id, profile: "personal")
    weak let gone = first
    let second = try await repository.open(id: draft.id, profile: "personal")
    for window in [try #require(first), second] {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    if undone {
      try edit(#require(first), draft.subject)
      try await first?.checkpoint()
    } else {
      try await first?.close()
    }
    first = nil
    try await waitUntil { gone == nil }
    try await second.close()
    #expect(vault.recovery.isEmpty)
  }

  // Storage refuses the newest edit, and the first window repeats its stored edit meanwhile.
  @Test(.hangLimit) @MainActor func aRefusedWriteLooksAgainForTheNewestEdit() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let middle = try await repository.open(id: draft.id, profile: "personal")
    let newest = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Kept")
    try await first.checkpoint()
    vault.refusedTexts = ["Middle"]
    try edit(middle, "Middle")
    try? await middle.checkpoint()
    vault.refusedTexts = ["Newest", "Kept"]
    try edit(newest, "Newest")
    vault.beforeJournal = {
      try edit(first, "Temporary")
      try edit(first, "Kept")
    }
    try? await newest.checkpoint()
    try? await first.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Kept"])
  }

  // Unlocking keeps the repository, and the person discards the edit that it offers back.
  @Test(.hangLimit) @MainActor func anEditRepeatedAfterADiscardedRecoveryIsStored() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    var draft = sender.message()
    draft.subject = "Not blank"
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Repeated")
    try await first.checkpoint()
    repository.adopt([try #require(first.retire(first.value))])
    #expect(try await repository.recovered(profile: "personal").map(\.subject) == ["Repeated"])
    try await repository.discardRecovery(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(second, "Repeated")
    try await second.checkpoint()
    #expect(try await vault.recoveries().count == 1)
  }

  // The window stays open and still needs its record when a later write is refused.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aFailedCloseKeepsTheRecord(_ editedBefore: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let peer = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Stored")
    try await window.checkpoint()
    vault.refusedTexts = ["Later"]
    vault.refuseForget = true
    if editedBefore { try edit(window, "Later") }
    await #expect(throws: DraftFailure.unavailable) { try await window.close() }
    vault.refuseForget = false
    if !editedBefore { try edit(window, "Later") }
    try await peer.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Stored"])
  }

  // An unchanged window updates the record while the Save reads, or just before it starts.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aSaveUsesUpTheRecordThatAnotherWindowWrites(_ before: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let peer = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(other, "Other")
    _ = try await other.save()
    try edit(window, "Stored")
    try await window.checkpoint()
    try edit(window, "Saved")
    var write: Task<Void, any Error>?
    if before {
      vault.refusedTexts = ["Saved"]
      try? await window.checkpoint()
      vault.refusedTexts = []
      var writing = false
      var finish = false
      vault.beforeJournal = {
        writing = true
        try await waitUntil { finish }
      }
      write = try peer.queueCheckpoint()
      try await waitUntil { writing }
      Task { finish = true }
    } else {
      vault.beforeRead = { try await peer.checkpoint() }
    }
    vault.beforeCommit = { vault.refuseForget = true }
    _ = try await window.save()
    try await write?.value
    #expect(try await vault.recoveries().isEmpty)
  }

  // The window returns to its stored edit while storage refuses its newer one.
  @Test(.hangLimit) @MainActor func aRefusedWriteKeepsTheEditItsWindowReturnsTo() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Kept")
    try await window.checkpoint()
    vault.refusedTexts = ["Older"]
    try edit(other, "Older")
    try? await other.checkpoint()
    vault.refusedTexts = ["Temporary"]
    try edit(window, "Temporary")
    vault.beforeJournal = { try edit(window, "Kept") }
    try? await window.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Kept"])
  }

  // The other window's autosave finishes while the Save reads. The Save uses up the older record.
  @Test(.hangLimit) @MainActor func aSaveLeavesAnEditStoredDuringIt() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Shared")
    try await window.checkpoint()
    try edit(window, "Saved")
    try edit(other, "Shared")
    vault.beforeRead = {
      try await other.checkpoint()
      vault.refusedTexts = ["Shared"]
    }
    _ = try await window.save()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Shared"])
  }

  // Each window still needs the record when its own Save starts, so the last commit uses it up.
  @Test(.hangLimit) @MainActor func overlappingSavesUseUpTheSharedRecord() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    for window in [first, second] {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    try edit(first, "First")
    try edit(second, "Second")
    vault.refuseForget = true
    vault.beforeRead = { _ = try await second.save() }
    _ = try await first.save()
    #expect(try await vault.recoveries().isEmpty)
  }

  // Storage replaced the record, but the device locked before the reply.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aLostReplyDoesNotKeepAnUndoneEdit(_ unreadable: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Kept")
    try await window.checkpoint()
    vault.loseRecordReply = true
    vault.beforeJournal = { try edit(window, "Kept") }
    try edit(window, "Undone")
    try? await window.checkpoint()
    vault.refuseRecoveries = unreadable
    try await window.checkpoint()
    vault.refuseRecoveries = false
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Kept"])
  }

  // A second write fails before anyone can read which version the first one left.
  @Test(.hangLimit) @MainActor func aLostReplyIsRememberedThroughARefusedWrite() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Kept")
    try await window.checkpoint()
    vault.refuseRecoveries = true
    vault.loseRecordReply = true
    try edit(window, "Undone")
    try? await window.checkpoint()
    vault.refusedTexts = ["Refused"]
    try edit(window, "Refused")
    try? await window.checkpoint()
    vault.refuseRecoveries = false
    try edit(window, "Kept")
    try await window.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Kept"])
  }

  // Nobody can read yet whether storage took the newest edit.
  @Test(.hangLimit) @MainActor func anOlderEditDoesNotReplaceOneWithoutAReply() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    try edit(older, "Older")
    try await older.checkpoint()
    vault.refuseRecoveries = true
    vault.loseRecordReply = true
    try edit(newer, "Newest")
    try? await newer.checkpoint()
    vault.refusedTexts = ["Newest"]
    try? await older.checkpoint()
    vault.refuseRecoveries = false
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Newest"])
  }

  // The Save used up the record, but the device locked before the reply.
  @Test(.hangLimit) @MainActor func anEditIsStoredAfterASaveWithoutAReply() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Shared")
    try await window.checkpoint()
    try edit(window, "Saved")
    try edit(other, "Shared")
    vault.loseCommitReply = true
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    try await other.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Shared"])
  }

  // The Save makes a conflict copy, so nothing else visits the original's record again. The record
  // exists without a reply when the Save starts, and its later removal fails.
  @Test(.hangLimit) @MainActor func aSaveUsesUpARecordWithoutAReply() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(other, "Other")
    _ = try await other.save()
    try await other.close()
    vault.refuseRecoveries = true
    vault.loseRecordReply = true
    try edit(window, "First")
    try? await window.checkpoint()
    vault.refuseRecoveries = false
    try edit(window, "Saved")
    vault.refuseForget = true
    #expect(try await window.save().draft.id != draft.id)
    #expect(try await vault.recoveries().isEmpty)
  }

  // The record can be read only after the Save.
  @Test(.hangLimit) @MainActor func aCloseRemovesARecordWithoutAReply() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(other, "Other")
    _ = try await other.save()
    try await other.close()
    vault.refuseRecoveries = true
    vault.loseRecordReply = true
    try edit(window, "First")
    try? await window.checkpoint()
    try edit(window, "Saved")
    _ = try await window.save()
    vault.refuseRecoveries = false
    try await window.close()
    #expect(vault.recovery.isEmpty)
  }

  // Nobody can read yet that storage took the edit of both windows. One of them types on, and the
  // other one can write the shared edit again before it saves, with or without a reply.
  @Test(.hangLimit, arguments: [(false, false), (true, false), (true, true)]) @MainActor
  func aSaveKeepsASharedRecordWithoutAReply(writtenAgain: Bool, reply: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    vault.refuseRecoveries = true
    try edit(first, "Shared")
    try edit(second, "Shared")
    vault.loseRecordReply = true
    try? await second.checkpoint()
    vault.refusedTexts = ["Shared"]
    try? await first.checkpoint()
    vault.refusedTexts = ["Typed on"]
    try edit(first, "Typed on")
    if writtenAgain {
      vault.loseRecordReply = !reply
      try? await second.checkpoint()
    }
    try? await first.checkpoint()
    vault.refuseRecoveries = false
    try edit(second, "Saved")
    _ = try await second.save()
    try await second.close()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Shared"])
  }

  // Storage becomes readable while the window tries again to store the text it returned to.
  @Test(.hangLimit) @MainActor func aRecordReadBackKeepsTheEditItsWindowReturnedTo() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let newest = try await repository.open(id: draft.id, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    try edit(newest, "Kept")
    try await newest.checkpoint()
    vault.refuseRecoveries = true
    vault.journalFailures = [SessionFailure.locked]
    try edit(older, "Older")
    try? await older.checkpoint()
    try edit(newest, "Temporary")
    try edit(newest, "Kept")
    vault.beforeJournal = {
      vault.refuseRecoveries = false
      throw SessionFailure.locked
    }
    try? await newest.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Kept"])
  }

  // The Save landed, but the device locked before the reply and stayed locked for a while.
  @Test(.hangLimit) @MainActor func activationLeavesTheRecordToAPeerAfterASaveThatLanded()
    async throws
  {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let peer = try await repository.open(id: draft.id, profile: "personal")
    let saving = try await repository.open(id: draft.id, profile: "personal")
    try edit(peer, "Unsaved peer")
    try await peer.checkpoint()
    try edit(saving, "Saved")
    vault.loseCommitReply = true
    vault.refuseReads = true
    vault.refusedTexts = ["Saved"]
    await #expect(throws: SessionFailure.locked) { try await saving.save() }
    vault.refuseReads = false
    vault.refusedTexts = []
    repository.retryAutosaves()
    try await waitUntil { !peer.autosavePending && !saving.autosavePending }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
        == ["Unsaved peer"])
  }

  // The document cannot be read yet, but a record can be written.
  @Test(.hangLimit) @MainActor func anEditWaitsWhileItsSaveIsUnconfirmed() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let peer = try await repository.open(id: draft.id, profile: "personal")
    let saving = try await repository.open(id: draft.id, profile: "personal")
    try edit(peer, "Unsaved peer")
    try await peer.checkpoint()
    try edit(saving, "Saved")
    vault.loseCommitReply = true
    vault.refuseReads = true
    await #expect(throws: SessionFailure.locked) { try await saving.save() }
    try await peer.checkpoint()
    await #expect(throws: SessionFailure.locked) { try await saving.checkpoint() }
    vault.refuseReads = false
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
        == ["Unsaved peer"])
  }

  // Such a Save made a conflict copy, which is not offered again. Later text is.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func activationOffersNoConflictCopyThatLanded(typedOn: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(other, "Other")
    _ = try await other.save()
    try await other.close()
    try edit(window, "Conflict")
    vault.loseCommitReply = true
    vault.refuseReads = true
    vault.refusedTexts = ["Conflict"]
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    if typedOn { try edit(window, "Typed on") }
    vault.refuseReads = false
    vault.refusedTexts = []
    try await window.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
        == (typedOn ? ["Typed on"] : []))
  }

  // The person saved again, and that Save did not reach storage.
  @Test(.hangLimit) @MainActor func aLandedConflictCopyIsRememberedAfterAnotherFailedSave()
    async throws
  {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(other, "Other")
    _ = try await other.save()
    try await other.close()
    try edit(window, "Conflict")
    vault.loseCommitReply = true
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    vault.beforeCommit = { throw SessionFailure.locked }
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    try await window.checkpoint()
    #expect(try await DraftRepository(vault).recovered(profile: "personal").isEmpty)
  }

  // A conflict Save landed without a reply, and the person typed on before they pressed Send or the
  // registration changed.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func textTypedAfterASaveThatLandedIsKept(sending: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(other, "Other")
    _ = try await other.save()
    try edit(window, "Conflict")
    vault.loseCommitReply = true
    vault.refuseReads = true
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    vault.refuseReads = false
    try edit(window, "After save")
    var next = DraftRepository(vault, automaticSync: false)
    if sending {
      await #expect(throws: DraftFailure.stale) { try await window.save(.send) }
    } else {
      let write = try window.queueCheckpoint()
      next = DraftRepository(vault, automaticSync: false)
      next.adopt([window.retire(window.value)].compactMap(\.self), replacing: repository)
      try? await write.value
    }
    #expect(try await next.recovered(profile: "personal").map(\.subject) == ["After save"])
  }

  // Another device changed the Draft too, so the sync moves the saved version to a conflict copy.
  @Test(.hangLimit) @MainActor func activationLeavesTheRecordToAPeerAfterASyncMovesASave()
    async throws
  {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    try await repository.synchronize()
    let peer = try await repository.open(id: draft.id, profile: "personal")
    let saving = try await repository.open(id: draft.id, profile: "personal")
    try edit(peer, "Unsaved peer")
    try await peer.checkpoint()
    try edit(saving, "Local")
    vault.loseCommitReply = true
    vault.refuseReads = true
    vault.refusedTexts = ["Local"]
    await #expect(throws: SessionFailure.locked) { try await saving.save() }
    vault.refuseReads = false
    vault.refusedTexts = []
    var remote = draft
    remote.subject = "Remote"
    remote.updatedAt += 60_000
    let text = String(decoding: try JSONEncoder().encode(remote), as: UTF8.self)
    let version = try #require(vault.cloud[draft.id]).version + 1
    vault.cloud[draft.id] = (draft.id, version, Double(version), text)
    try await repository.synchronize()
    #expect(
      try await Set(repository.list(profile: "personal").map(\.draft.subject))
        == ["Remote", "Local"])
    repository.retryAutosaves()
    try await waitUntil { !peer.autosavePending && !saving.autosavePending }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
        == ["Unsaved peer"])
  }

  @Test(.hangLimit) @MainActor func anUnchangedWindowClosesWhenAPeersRemovalFails() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let unchanged = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Undone")
    try await window.checkpoint()
    try edit(window, draft.subject)
    vault.refuseForget = true
    await #expect(throws: DraftFailure.unavailable) { try await window.checkpoint() }
    try await unchanged.close()
    #expect(unchanged.closed)
  }

  // The document cannot be read, but it cannot have this text.
  @Test(.hangLimit) @MainActor func textTypedAfterAFailedSaveDoesNotWait() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Saved")
    vault.loseCommitReply = true
    vault.refuseReads = true
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    try edit(window, "Typed on")
    try await window.checkpoint()
    vault.refuseReads = false
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
        == ["Typed on"])
  }

  @Test(.hangLimit) @MainActor func aWindowClosesWhileItsSaveIsUnconfirmed() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Saved")
    vault.loseCommitReply = true
    vault.refuseReads = true
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    try await window.close()
    #expect(window.closed)
  }

  // The person typed on after a Save that landed without a reply, and then undid that text.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func undoToASaveThatLandedRemovesTheLaterText(withPeer: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let peer = try await repository.open(id: draft.id, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    if withPeer {
      try edit(peer, "Unsaved peer")
      try await peer.checkpoint()
    }
    try edit(window, "Saved")
    vault.loseCommitReply = true
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    try edit(window, "Undone")
    try await window.checkpoint()
    try edit(window, "Saved")
    try await window.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
        == (withPeer ? ["Unsaved peer"] : []))
  }

  // A later Save replaced the stored text, so the same text is an unsaved edit again.
  @Test(.hangLimit) @MainActor func textOfALandedSaveIsKeptWhenTypedAgainAfterALaterSave()
    async throws
  {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Saved")
    vault.loseCommitReply = true
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    try await window.checkpoint()
    try edit(window, "Later")
    _ = try await window.save()
    try edit(window, "Saved")
    try await window.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Saved"])
  }

  /// Two windows of a Draft whose stored subject is "Report". Only the first one opened that version.
  @MainActor private func windowsOnTwoVersions(_ repository: DraftRepository) async throws
    -> (current: DraftSession, stale: DraftSession)
  {
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let stale = try await repository.open(id: draft.id, profile: "personal")
    let saving = try await repository.open(id: draft.id, profile: "personal")
    try edit(saving, "Report")
    _ = try await saving.save()
    try await saving.close()
    return (try await repository.open(id: draft.id, profile: "personal"), stale)
  }

  // The older window made the same correction that is already saved, and its autosave failed.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func activationKeepsUniqueTextOverTextThatIsSaved(unreadable: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let (current, stale) = try await windowsOnTwoVersions(repository)
    try edit(current, "Unique")
    try await current.checkpoint()
    try edit(stale, "Report")
    vault.refuseReads = true
    vault.journalFailures = [SessionFailure.locked]
    try? await stale.checkpoint()
    vault.journalFailures = []
    vault.refuseReads = unreadable
    repository.retryAutosaves()
    try await waitUntil { !current.autosavePending && !stale.autosavePending }
    vault.refuseReads = false
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  @Test(.hangLimit) @MainActor func activationKeepsUniqueTextOfAWindowThatIsGone() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    var current: DraftSession?
    let stale: DraftSession
    (current, stale) = try await windowsOnTwoVersions(repository)
    try edit(try #require(current), "Unique")
    try await current?.checkpoint()
    weak let gone = current
    current = nil
    try await waitUntil { gone == nil }
    vault.journalFailures = [SessionFailure.locked]
    try edit(stale, "Report")
    try? await stale.checkpoint()
    vault.journalFailures = []
    repository.retryAutosaves()
    try await waitUntil { !stale.autosavePending }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // Its record is only a second copy, so older text of another window can still replace it.
  @Test(.hangLimit) @MainActor func savedTextGivesTheRecordToAnOlderEdit() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let (current, stale) = try await windowsOnTwoVersions(repository)
    vault.refusedTexts = ["Unique"]
    try edit(current, "Unique")
    try? await current.checkpoint()
    try edit(stale, "Report")
    try await stale.checkpoint()
    vault.refusedTexts = []
    repository.retryAutosaves()
    try await waitUntil { !current.autosavePending && !stale.autosavePending }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // The window with the saved text typed on without success, or went away.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRecordOfSavedTextGivesWayToAnOlderEdit(gone: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let current: DraftSession
    var stale: DraftSession?
    (current, stale) = try await windowsOnTwoVersions(repository)
    // Its own autosave is still due when the other window stores the saved text.
    try edit(current, "Unique")
    try edit(try #require(stale), "Report")
    try await stale?.checkpoint()
    if gone {
      weak let window = stale
      stale = nil
      try await waitUntil { window == nil }
    }
    vault.refusedTexts = ["Unique", "Typed on"]
    if let stale {
      try edit(stale, "Typed on")
      try? await stale.checkpoint()
    }
    try? await current.checkpoint()
    vault.refusedTexts = ["Typed on"]
    repository.retryAutosaves()
    try await waitUntil { !current.autosavePending && stale?.autosavePending != true }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // The window replaced its stored text with the saved text. Its peer's edit is still refused.
  @Test(.hangLimit) @MainActor func savedTextReplacesTheWindowsOwnEarlierText() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let (current, stale) = try await windowsOnTwoVersions(repository)
    vault.refusedTexts = ["Unique"]
    try edit(current, "Unique")
    try? await current.checkpoint()
    try edit(stale, "Undone")
    try await stale.checkpoint()
    try edit(stale, "Report")
    try await stale.checkpoint()
    #expect(try await DraftRepository(vault).recovered(profile: "personal").isEmpty)
  }

  // Another Save can replace the stored text later, and then only the record has this edit.
  @Test(.hangLimit) @MainActor func savedTextIsKeptWhenALaterSaveReplacesIt() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let (current, stale) = try await windowsOnTwoVersions(repository)
    try edit(stale, "Report")
    try await stale.checkpoint()
    try edit(current, "Replaced")
    _ = try await current.save()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Report"])
  }

  /// Stores "Report" as the newest version from another device.
  @MainActor private func publishReport(_ draft: Draft, to vault: DeliveryFixture) throws {
    var remote = draft
    remote.subject = "Report"
    let version = try #require(vault.cloud[draft.id]).version + 1
    let text = String(decoding: try JSONEncoder().encode(remote), as: UTF8.self)
    vault.cloud[draft.id] = (draft.id, version, Double(version), text)
  }

  // The first window typed on and storage refuses that, so only the record has its earlier text.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aRetryKeepsTheOnlyCopyWhenASyncStoresTheOtherEdit(duringRetry: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    try await repository.synchronize()
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Unique")
    try await first.checkpoint()
    vault.refusedTexts = ["Report", "Larger"]
    try edit(second, "Report")
    try? await second.checkpoint()
    try edit(first, "Larger")
    try? await first.checkpoint()
    vault.refusedTexts = ["Larger"]
    try publishReport(draft, to: vault)
    if duringRetry { vault.beforeJournal = { try await repository.synchronize() } }
    repository.retryAutosaves()
    try await waitUntil { !first.autosavePending && !second.autosavePending }
    if !duringRetry { try await repository.synchronize() }
    try await repository.confirmRecords()
    try await waitUntil { !first.autosavePending && !second.autosavePending }
    #expect(vault.beforeJournal == nil)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // The Drafts can be read again only when the second window tries. The sync ends during its write.
  @Test(.hangLimit) @MainActor func aSyncDuringARetryGivesTheRecordBack() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    try await repository.synchronize()
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Unique")
    try await first.checkpoint()
    vault.journalFailures = [SessionFailure.locked]
    try edit(second, "Report")
    try? await second.checkpoint()
    vault.journalFailures = []
    try publishReport(draft, to: vault)
    vault.beforeRead = { throw SessionFailure.locked }
    vault.beforeJournal = { try await repository.synchronize() }
    repository.retryAutosaves()
    try await waitUntil { !first.autosavePending && !second.autosavePending }
    #expect(vault.beforeJournal == nil)
    try await repository.confirmRecords()
    try await waitUntil { !first.autosavePending && !second.autosavePending }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // No record exists until this write ends, so the windows do not share one when the sync ends.
  @Test(.hangLimit) @MainActor func aSyncDuringTheFirstWriteStoresTheOtherEdit() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    try await repository.synchronize()
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    vault.refusedTexts = ["Unique", "Report"]
    try edit(first, "Unique")
    try? await first.checkpoint()
    try edit(second, "Report")
    try? await second.checkpoint()
    vault.refusedTexts = []
    try publishReport(draft, to: vault)
    vault.beforeJournal = { try await repository.synchronize() }
    try await first.checkpoint()
    #expect(vault.beforeJournal == nil)
    try await repository.confirmRecords()
    try await waitUntil { !first.autosavePending && !second.autosavePending }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // The first window typed on and storage refuses that. The other window's edit now fits.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func anAutosaveKeepsTheOnlyCopyWhenItIsRefused(saved: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Unique")
    try await first.checkpoint()
    vault.refusedTexts = ["Report", "Larger"]
    try edit(second, "Report")
    try? await second.checkpoint()
    vault.refusedTexts = ["Larger"]
    try edit(first, "Larger")
    try? await first.checkpoint()
    if saved {
      _ = try await second.save()
    } else {
      try edit(second, draft.subject)
      try await second.checkpoint()
    }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  enum Attempt: CaseIterable { case discard, save, checkpoint }

  // Storage refused the second window's edit before, and the person has not typed since.
  @Test(.hangLimit, arguments: Attempt.allCases) @MainActor
  func aFailedDiscardOrSaveKeepsTheOnlyCopy(attempt: Attempt) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Unique")
    try await first.checkpoint()
    vault.refusedTexts = ["Report", "Larger"]
    try edit(second, "Report")
    try? await second.checkpoint()
    try edit(first, "Larger")
    try? await first.checkpoint()
    vault.refusedTexts = ["Larger"]
    if attempt != .checkpoint { vault.beforeCommit = { throw SessionFailure.locked } }
    switch attempt {
    case .discard: try? await second.close(discard: true)
    case .save: _ = try? await second.save()
    case .checkpoint: try? await second.checkpoint()
    }
    #expect(vault.beforeCommit == nil)
    #expect(second.changed && !second.closed)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // The failed Discard ended the autosave that was due, so it stores the new text itself.
  @Test(.hangLimit) @MainActor func aFailedDiscardStoresNewText() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Unique")
    try await first.checkpoint()
    vault.refusedTexts = ["Larger"]
    try edit(first, "Larger")
    try? await first.checkpoint()
    try edit(second, "Report")
    vault.beforeCommit = { throw SessionFailure.locked }
    await #expect(throws: SessionFailure.locked) { try await second.close(discard: true) }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Report"])
  }

  // The stale window typed text that the Draft already has. No window has a record yet.
  @Test(.hangLimit) @MainActor func theFirstRecordSkipsTextThatIsSaved() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let stale = try await repository.open(id: draft.id, profile: "personal")
    let current = try await repository.open(id: draft.id, profile: "personal")
    try edit(current, "Report")
    _ = try await current.save()
    try edit(current, "Unique")
    try edit(stale, "Report")
    vault.refusedTexts = ["Report"]
    try? await stale.checkpoint()
    vault.refusedTexts = []
    try await current.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // The closing window has no edit, and cannot tell whether the Draft has the stale window's text.
  @Test(.hangLimit) @MainActor func closingAnUnchangedWindowKeepsTheOnlyCopy() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let stale = try await repository.open(id: draft.id, profile: "personal")
    let current = try await repository.open(id: draft.id, profile: "personal")
    try edit(current, "Report")
    _ = try await current.save()
    let unchanged = try await repository.open(id: draft.id, profile: "personal")
    try edit(current, "Unique")
    try await current.checkpoint()
    try edit(stale, "Report")
    vault.beforeRead = { throw SessionFailure.locked }
    vault.refusedTexts = ["Report"]
    try? await stale.checkpoint()
    vault.refusedTexts = []
    vault.beforeRead = { throw SessionFailure.locked }
    try await unchanged.close()
    #expect(vault.beforeRead == nil && unchanged.closed)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // Until then, the Draft had the text of the Save, so the window needed no record.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func textOfALandedSaveIsStoredOnceTheDraftIsReplaced(bySync: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    try await repository.synchronize()
    let window = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Unique")
    vault.loseCommitReply = true
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    try await repository.synchronize()
    try await repository.confirmRecords()
    try await waitUntil { !window.autosavePending }
    #expect(try await DraftRepository(vault).recovered(profile: "personal").isEmpty)
    if bySync {
      try publishReport(draft, to: vault)
      try await repository.synchronize()
    } else {
      let other = try await repository.open(id: draft.id, profile: "personal")
      try edit(other, "Report")
      _ = try await other.save()
    }
    try await repository.confirmRecords()
    try await waitUntil { !window.autosavePending }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // The first sync stores the change, but the device locks before the reply.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func aSyncWithoutAReplyGivesTheRecordBack(again: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    try await repository.synchronize()
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Unique")
    try await first.checkpoint()
    try edit(second, "Report")
    try await second.checkpoint()
    try publishReport(draft, to: vault)
    vault.loseCommitReply = true
    vault.refuseReads = again
    await #expect(throws: SessionFailure.locked) { try await repository.synchronize() }
    try await repository.confirmRecords()
    try await waitUntil { !first.autosavePending && !second.autosavePending }
    if again {
      vault.refuseReads = false
      try await repository.synchronize()
      try await repository.confirmRecords()
      try await waitUntil { !first.autosavePending && !second.autosavePending }
    }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // The other window's newer edit cannot replace the only copy, but the window's own text can.
  @Test(.hangLimit) @MainActor func anAutosaveReplacesItsOwnEarlierText() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Unique")
    try await first.checkpoint()
    try edit(first, "Typed on")
    vault.refusedTexts = ["Report"]
    try edit(second, "Report")
    try? await second.checkpoint()
    vault.refusedTexts = []
    try await first.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject)
        == ["Typed on"])
  }

  // The newer edit has the record until a sync stores the same text.
  @Test(.hangLimit) @MainActor func aSyncGivesTheRecordToTheEditThatItDoesNotStore() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    try await repository.synchronize()
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Unique")
    try await first.checkpoint()
    try edit(second, "Report")
    try await second.checkpoint()
    try publishReport(draft, to: vault)
    try await repository.synchronize()
    try await repository.confirmRecords()
    try await waitUntil { !first.autosavePending && !second.autosavePending }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unique"])
  }

  // The other Draft can be discarded, so it does not show that the Save landed.
  @Test(.hangLimit) @MainActor func anotherDraftWithTheSameTextDoesNotReplaceARecord() async throws
  {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    var other = draft
    other.id = .unique(after: "other-")
    other.subject = "Weekly report"
    _ = try await repository.create(draft, profile: "personal")
    _ = try await repository.create(other, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Weekly report")
    vault.beforeCommit = { throw SessionFailure.locked }
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    try await window.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.id) == [draft.id])
  }

  // The peer's own autosave is still due, and storage refuses it.
  @Test(.hangLimit) @MainActor func aSaveKeepsTheRecordOfTextThatAPeerTypedAgain() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let saving = try await repository.open(id: draft.id, profile: "personal")
    let peer = try await repository.open(id: draft.id, profile: "personal")
    for window in [saving, peer] {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    try edit(peer, draft.subject)
    try await peer.checkpoint()
    try edit(saving, "Saved")
    try edit(peer, "Shared")
    vault.refusedTexts = ["Shared"]
    _ = try await saving.save()
    try? await peer.checkpoint()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Shared"])
  }

  // The document can be read again when the second window tries.
  @Test(.hangLimit) @MainActor func aFailedReadForOneDraftDoesNotStopTheRetryOfAnother()
    async throws
  {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let drafts = [sender.message(), sender.message()].enumerated().map { index, draft in
      var draft = draft
      draft.id = .unique(after: "draft-\(index)-")
      return draft
    }
    for draft in drafts { _ = try await repository.create(draft, profile: "personal") }
    let first = try await repository.open(id: drafts[0].id, profile: "personal")
    let second = try await repository.open(id: drafts[1].id, profile: "personal")
    try edit(second, "Unsaved")
    vault.refusedTexts = ["Unsaved"]
    vault.beforeCommit = { throw SessionFailure.locked }
    await #expect(throws: SessionFailure.locked) { try await second.save() }
    vault.refusedTexts = []
    vault.beforeRead = { throw SessionFailure.locked }
    repository.retryAutosaves()
    try await waitUntil { !first.autosavePending && !second.autosavePending }
    #expect(vault.beforeRead == nil)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Unsaved"])
  }

  // Both windows typed the same text, but on different saved versions.
  @Test(.hangLimit) @MainActor func aSaveKeepsTheSameTextOnAnotherVersion() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let saving = try await repository.open(id: draft.id, profile: "personal")
    try edit(saving, "Other version")
    _ = try await saving.save()
    try await saving.close()
    let second = try await repository.open(id: draft.id, profile: "personal")
    vault.refuseRecoveries = true
    vault.loseRecordReply = true
    try edit(first, "Shared")
    try? await first.checkpoint()
    vault.refusedTexts = ["Shared"]
    try edit(second, "Shared")
    try? await second.checkpoint()
    vault.refusedTexts = ["Typed on"]
    try edit(first, "Typed on")
    try? await first.checkpoint()
    vault.refuseRecoveries = false
    try edit(second, "Saved")
    _ = try await second.save()
    try await second.close()
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Shared"])
  }

  @Test(.hangLimit) @MainActor func aCloseIgnoresAFailedRemovalOfAnotherDraft() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    let unrelated = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    _ = try await repository.create(unrelated, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: unrelated.id, profile: "personal")
    try edit(window, "Undone")
    try await window.checkpoint()
    try edit(window, draft.subject)
    vault.refuseForget = true
    try? await window.checkpoint()
    try await other.close()
    #expect(other.closed)
  }

  // The other window reads the record back just before the Save uses it up.
  @Test(.hangLimit) @MainActor func aSaveWithoutAReplyDuringAReadIsRemembered() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Shared")
    try await window.checkpoint()
    vault.refuseRecoveries = true
    vault.refusedTexts = ["Saved"]
    try edit(window, "Saved")
    try? await window.checkpoint()
    var checkpoint: Task<Void, Error>?
    vault.loseCommitReply = true
    vault.beforeCommit = {
      vault.refuseRecoveries = false
      var reading = false
      vault.afterRecoveries = {
        reading = true
        try await waitUntil { !vault.loseCommitReply }
        // The failed Save takes note of the record in the meantime.
        for _ in 0..<100 { await Task.yield() }
      }
      try edit(other, "Shared")
      checkpoint = try other.queueCheckpoint()
      try await waitUntil { reading }
    }
    await #expect(throws: SessionFailure.locked) { try await window.save() }
    try await #require(checkpoint).value
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Shared"])
  }

  // Nobody could read whether storage took the closed window's edit.
  @Test(.hangLimit) @MainActor func aClosedEditWithoutAReplyDoesNotBlockAnOlderOne() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    var newer: DraftSession? = try await repository.open(id: draft.id, profile: "personal")
    try edit(older, "Older")
    vault.refuseRecoveries = true
    vault.loseRecordReply = true
    try edit(#require(newer), "Closed")
    try? await newer?.checkpoint()
    try await newer?.close()
    weak let closed = newer
    newer = nil
    try await waitUntil { closed == nil }
    try await older.checkpoint()
    vault.refuseRecoveries = false
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Older"])
  }

  // The first record of a Draft is written without a reply, and the window undoes its edit.
  @Test(.hangLimit) @MainActor func aFirstRecordWithoutAReplyIsRemovedWithItsEdit() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    vault.loseRecordReply = true
    try edit(window, "Undone")
    try? await window.checkpoint()
    try edit(window, draft.subject)
    try await window.checkpoint()
    #expect(vault.recovery.isEmpty)
  }

  // Storage removed the record without a reply, and the window makes the same edit again.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func anEditIsStoredAgainAfterALostRemovalReply(_ unreadable: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Kept")
    try await window.checkpoint()
    try edit(window, draft.subject)
    vault.loseRecordReply = true
    try? await window.checkpoint()
    try edit(window, "Kept")
    vault.refuseRecoveries = unreadable
    try await window.checkpoint()
    #expect(vault.recovery.count == 1)
  }

  // Another window is still writing the undone edit of the window that closes.
  @Test(.hangLimit) @MainActor func anEmptyCloseWaitsForARunningWrite() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let peer = try await repository.open(id: draft.id, profile: "personal")
    vault.refusedTexts = ["Undone"]
    try edit(window, "Undone")
    try? await window.checkpoint()
    vault.refusedTexts = []
    var writing = false
    var finish = false
    vault.beforeJournal = {
      writing = true
      try await waitUntil { finish }
    }
    let write = try peer.queueCheckpoint()
    try await waitUntil { writing }
    try edit(window, draft.subject)
    _ = peer.retire(peer.value)
    // The record is there only until the write removes it.
    var removing = false
    vault.beforeForget = {
      removing = true
      try await Task.sleep(for: .milliseconds(200))
    }
    // Without the wait, the record arrives after the Close has looked for it.
    vault.beforeCommit = {
      finish = true
      try await waitUntil { removing }
    }
    let close = Task { try await window.close(.empty) }
    for _ in 0..<100 { await Task.yield() }
    finish = true
    try await write.value
    try await close.value
    #expect(try await repository.list(profile: "personal").isEmpty)
    #expect(vault.recovery.isEmpty)
  }

  // Each window has its own edit, and storage refuses them all.
  @Test(.hangLimit) @MainActor func activationTriesEachRefusedEditOnce() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    var windows = [DraftSession]()
    vault.refusedTexts = ["Edit"]
    for index in 0..<3 {
      let window = try await repository.open(id: draft.id, profile: "personal")
      try edit(window, "Edit \(index)")
      try? await window.checkpoint()
      windows.append(window)
    }
    vault.refusedTexts = []
    let refusals = [(any Error)?](repeating: SessionFailure.locked, count: 9)
    vault.journalFailures = refusals
    repository.retryAutosaves()
    for window in windows { await window.settle() }
    #expect(refusals.count - vault.journalFailures.count == windows.count)
  }

  // The commit only marks the record as used up. Its file counts against the storage limit.
  @Test(.hangLimit) @MainActor func aSaveRemovesTheUsedRecord() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Saved")
    try await window.checkpoint()
    _ = try await window.save()
    #expect(vault.recovery.isEmpty)
  }

  // The other window had the same edit and went away without closing.
  @Test(.hangLimit, arguments: [false, true]) @MainActor
  func anEmptyCloseKeepsTheRecordOfAWindowThatIsGone(_ secondEditsFirst: Bool) async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    var second: DraftSession? = try await repository.open(id: draft.id, profile: "personal")
    weak let gone = second
    if secondEditsFirst { try edit(#require(second), "Kept") }
    try edit(first, "Kept")
    try await first.checkpoint()
    if !secondEditsFirst { try edit(#require(second), "Kept") }
    try await second?.checkpoint()
    second = nil
    try await waitUntil { gone == nil }
    try edit(first, draft.subject)
    try await first.close(.empty)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Kept"])
  }

  // The window undoes its edit and repeats it while the removal of its record waits.
  @Test(.hangLimit) @MainActor func aWaitingRemovalKeepsARepeatedEdit() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Kept")
    try await first.checkpoint()
    var started = false
    var finish = false
    let slow = Task {
      try await repository.serially {
        started = true
        try await waitUntil { finish }
      }
    }
    try await waitUntil { started }
    let queue = repository.journaling
    try edit(first, draft.subject)
    let removal = try first.queueCheckpoint()
    try await waitUntil { repository.journaling != queue }
    try edit(first, "Kept")
    vault.refusedTexts = ["Kept"]
    finish = true
    try await slow.value
    try await removal.value
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Kept"])
  }

  // The window with the newest edit also holds text that its editor has not reported.
  @Test(.hangLimit) @MainActor func activationTakesTheTextOfTheNewestWindow() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Older")
    try await first.checkpoint()
    vault.refusedTexts = ["Newest"]
    try edit(second, "Newest")
    try? await second.checkpoint()
    let composer = ComposerModel(session: second, senders: [sender]) { _ in }
    composer.editor.mount()
    composer.editor.view.string = "Last input"
    vault.refusedTexts = []
    repository.retryAutosaves()
    await second.settle()
    let recovered = try await DraftRepository(vault).recovered(profile: "personal")
    #expect(recovered.map(\.subject) == ["Newest"])
    #expect(recovered.map(\.body.text) == ["Last input"])
    withExtendedLifetime(composer) {}
  }

  // Two windows with the same edit need one write, also when activation repeats.
  @Test(.hangLimit) @MainActor func aStoredEditIsNotWrittenAgain() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let first = try await repository.open(id: draft.id, profile: "personal")
    let second = try await repository.open(id: draft.id, profile: "personal")
    try edit(first, "Shared")
    try await first.checkpoint()
    let token = vault.recovery[draft.id]?.token
    try edit(second, "Shared")
    try await second.checkpoint()
    for _ in 0..<3 {
      repository.retryAutosaves()
      await first.settle()
      await second.settle()
    }
    #expect(token != nil && vault.recovery[draft.id]?.token == token)
    try await first.close()
    #expect(vault.recovery[draft.id]?.token == token)
    try await second.close()
    #expect(vault.recovery.isEmpty)
  }

  @Test(.hangLimit) @MainActor func windowsWithTheSameEditCloseTogether() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    var windows = [DraftSession]()
    for _ in 0..<3 {
      windows.append(try await repository.open(id: draft.id, profile: "personal"))
    }
    for window in windows {
      try edit(window, "Shared")
      try await window.checkpoint()
    }
    try edit(windows[2], draft.subject)
    try await windows[2].checkpoint()
    let (left, right) = (windows[0], windows[1])
    // Both closes start before either can hand over its record.
    var started = false
    var finish = false
    let slow = Task {
      try await repository.serially {
        started = true
        try await waitUntil { finish }
      }
    }
    try await waitUntil { started }
    var queue = repository.journaling
    async let first: Void = left.close()
    try await waitUntil { repository.journaling != queue }
    queue = repository.journaling
    async let second: Void = right.close()
    try await waitUntil { repository.journaling != queue }
    finish = true
    try await slow.value
    _ = try await (first, second)
    #expect(vault.recovery.isEmpty)
  }

  // The other window undoes its correction while this one closes, and hands over the record.
  @Test(.hangLimit) @MainActor func aCloseRemovesARecordThatArrivesDuringIt() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Old")
    try await window.checkpoint()
    try edit(other, "Shared")
    try await other.checkpoint()
    try edit(window, "Shared")
    try edit(other, draft.subject)
    vault.beforeForget = { try other.queueCheckpoint() }
    try await window.close()
    await other.settle()
    #expect(vault.beforeForget == nil && vault.recovery.isEmpty)
  }

  @Test(.hangLimit) @MainActor func aCleanupKeepsARecordThatArrivesDuringIt() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let window = try await repository.open(id: draft.id, profile: "personal")
    let other = try await repository.open(id: draft.id, profile: "personal")
    try edit(window, "Old")
    try await window.checkpoint()
    vault.refuseForget = true
    try edit(window, draft.subject)
    try? await window.checkpoint()
    vault.refuseForget = false
    try edit(other, "Shared")
    try await other.checkpoint()
    try edit(other, draft.subject)
    vault.beforeForget = {
      try edit(window, "Shared")
      try other.queueCheckpoint()
    }
    repository.retryAutosaves()
    await window.settle()
    await other.settle()
    // The repeated edit is stored again when its own autosave is due.
    try await window.checkpoint()
    #expect(vault.beforeForget == nil)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Shared"])
  }

  // A refused Save keeps its edit for recovery, after activation has stored a newer one.
  @Test(.hangLimit) @MainActor func activationKeepsTheNewestEditFromARefusedSave() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    try edit(older, "Older")
    try edit(newer, "Newest")
    vault.journalFailures = [SessionFailure.locked]
    try? await newer.checkpoint()
    vault.beforeCommit = {
      repository.retryAutosaves()
      await newer.settle()
      throw DraftFailure.unavailable
    }
    await #expect(throws: DraftFailure.unavailable) { try await older.save() }
    #expect(vault.beforeCommit == nil && vault.journalFailures.isEmpty)
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Newest"])
  }

  // Typing goes on right after activation decided which windows write.
  @Test(.hangLimit) @MainActor func activationKeepsAnEditThatFollowsIt() async throws {
    let vault = DeliveryFixture()
    let repository = DraftRepository(vault, automaticSync: false)
    let draft = sender.message()
    _ = try await repository.create(draft, profile: "personal")
    let newer = try await repository.open(id: draft.id, profile: "personal")
    let older = try await repository.open(id: draft.id, profile: "personal")
    try edit(older, "Older")
    try await older.checkpoint()
    repository.retryAutosaves()
    try edit(newer, "Newest")
    try await waitUntil { !newer.autosavePending && !older.autosavePending }
    #expect(
      try await DraftRepository(vault).recovered(profile: "personal").map(\.subject) == ["Newest"])
  }

  // A locked Keychain drops the runtime and then reuses the same repository. A mailbox change
  // replaces it.
  @Test(arguments: [ComposerModel.Action.discard, .save], [false, true]) @MainActor
  func retiredEditorKeepsNothingAfterItsActionFinishes(
    _ action: ComposerModel.Action, replaced: Bool
  ) async throws {
    let vault = DraftFixture()
    let model = try await openComposer(vault, automaticSync: false)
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

  // A sync's commit would take the failure that is meant for the Discard.
  @Test(arguments: [false, true]) @MainActor
  func failedDiscardOffersTheLastCheckpoint(replaced: Bool) async throws {
    let vault = DraftFixture()
    let model = try await openComposer(vault, automaticSync: false)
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
    let repository = DraftRepository(vault, automaticSync: false)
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
    // A sync could take the failed read that is meant for Save.
    let model = try await openComposer(vault, draft: draft, automaticSync: false)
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

@MainActor private func shippedCatalog() -> InterfaceCatalog {
  InterfaceCatalog(
    directory: URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL)
}
