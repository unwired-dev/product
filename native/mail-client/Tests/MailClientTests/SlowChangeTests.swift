import Foundation
import MailDomain
import Testing

@testable import MailEngine
@testable import MailPresentation

// A change has two waits: this device saves it, then the provider replies. Only the first holds
// back the next command.
@MainActor @Suite(.hangLimit) struct SlowChangeTests {
  private let gmail = Gmail(count: 3)

  private func open(query: String = "") async throws -> (InboxModel, Task<Void, Never>) {
    await gmail.find([])
    let worker = await gmail.worker()
    try await worker.refresh()
    let model = InboxModel(workers: [worker])
    let observing = Task { await model.observe(profile: "personal", query: query) }
    try await waitUntil { ids(model) == ["3", "2", "1"] }
    return (model, observing)
  }

  private func ids(_ model: InboxModel) -> [String]? { model.snapshot?.rows.map(\.message.id) }

  private func row(_ id: String, in model: InboxModel) throws -> MailboxProjection.Row {
    try #require(model.snapshot?.rows.first { $0.message.id == id })
  }

  private func holdSave() async -> Gate {
    let gate = Gate()
    await gmail.duringCommit { try? await gate.hold() }
    return gate
  }

  private func holdWrite() async -> Gate {
    let gate = Gate()
    await gmail.duringWrite { try? await gate.hold() }
    return gate
  }

  @Test(arguments: [false, true]) func savingShowsTheArchiveAtOnce(failing: Bool) async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let save = await holdSave()
    defer { save.open() }
    let next = try row("2", in: model)
    model.select(try row("1", in: model).id)
    model.archive()
    #expect(ids(model) == ["3", "2"] && model.selection == nil)
    await save.entered()
    // No command runs on a list that is not saved yet, and none is offered.
    #expect(!model.canArchive(next) && !model.canTrash(next) && !model.canMarkRead(next))
    #expect(!model.canUndo && model.snapshot?.pending == 0)
    try await waitUntil { model.showsSaving }
    #expect(await gmail.effects == 0)
    if failing { await gmail.failCommit() }
    save.open()
    try await waitUntil { !model.saving }
    #expect(!model.showsSaving && model.canArchive(next))
    if failing {
      #expect(ids(model) == ["3", "2", "1"] && model.actionFailed && !model.canUndo)
      #expect(await gmail.effects == 0)
    } else {
      try await waitUntil { await gmail.effects == 1 && model.canUndo }
      #expect(ids(model) == ["3", "2"] && !model.actionFailed)
    }
  }

  @Test func savingShowsTheReadStateAtOnce() async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let save = await holdSave()
    defer { save.open() }
    model.change(.toggleRead, try row("1", in: model).id)
    #expect(try !row("1", in: model).message.unread && model.unread == 2)
    await save.entered()
    save.open()
    try await waitUntil { await !gmail.state("1").contains("UNREAD") && !model.saving }
    #expect(try !row("1", in: model).message.unread && model.unread == 2)
  }

  @Test func undoDoesNotWaitForTheReply() async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let write = await holdWrite()
    defer { write.open() }
    model.change(.archive, try row("1", in: model).id)
    await write.entered()
    try await waitUntil { model.canUndo }
    #expect(ids(model) == ["3", "2"] && model.snapshot?.pending == 1 && !model.showsSaving)
    model.restore()
    try await waitUntil { ids(model) == ["3", "2", "1"] && !model.saving }
    #expect(await gmail.effects == 0)
    write.open()
    try await waitUntil { await gmail.effects == 2 && model.snapshot?.pending == 0 }
    #expect(await gmail.state("1").contains("INBOX"))
    #expect(ids(model) == ["3", "2", "1"] && !model.actionFailed && !model.canUndo)
  }

  // A search lists rows at one saved revision, which the first reply replaces.
  @Test(arguments: ["", "is:unread"], [false, true])
  func aSecondArchiveDuringTheReplyRunsOnce(query: String, replying: Bool) async throws {
    let (model, observing) = try await open(query: query)
    defer { observing.cancel() }
    let write = await holdWrite()
    defer { write.open() }
    let second = try row("2", in: model)
    model.change(.archive, try row("1", in: model).id)
    await write.entered()
    try await waitUntil { model.canArchive(second) }
    if replying { write.open() }
    model.change(.archive, second.id)
    #expect(ids(model) == ["3"])
    if !replying {
      try await waitUntil { model.canUndo && model.snapshot?.pending == 2 }
      #expect(await gmail.effects == 0)
      write.open()
    }
    try await waitUntil { await gmail.effects == 2 && model.snapshot?.pending == 0 }
    try await waitUntil { model.canUndo }
    #expect(await !gmail.state("1").contains("INBOX"))
    #expect(await !gmail.state("2").contains("INBOX"))
    #expect(ids(model) == ["3"] && !model.actionFailed)
    // Undo belongs to the second.
    model.restore()
    try await waitUntil { await gmail.state("2").contains("INBOX") && ids(model) == ["3", "2"] }
    #expect(await !gmail.state("1").contains("INBOX"))
  }

  @Test func aRefusalReturnsOnlyItsOwnMessage() async throws {
    let (model, observing) = try await open()
    defer { observing.cancel() }
    let write = Gate()
    defer { write.open() }
    await gmail.duringWrite { [gmail] in
      try? await write.hold()
      await gmail.failWrite(GmailReply(status: 404, body: ""))
    }
    model.change(.archive, try row("1", in: model).id)
    await write.entered()
    try await waitUntil { model.canUndo }
    model.change(.archive, try row("2", in: model).id)
    try await waitUntil { model.canUndo && model.snapshot?.pending == 2 }
    write.open()
    try await waitUntil { await gmail.effects == 1 && model.snapshot?.pending == 0 }
    try await waitUntil { ids(model) == ["3", "1"] }
    #expect(await gmail.state("1").contains("INBOX"))
    #expect(await !gmail.state("2").contains("INBOX"))
    try await waitUntil { model.canUndo }
  }
}
