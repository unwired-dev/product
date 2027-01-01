import Foundation
import MailDomain
import Testing

@testable import MailEngine
@testable import MailPresentation

/// The Outbox of iPhone's and iPad's windows over one synthetic account.
@MainActor private struct OutboxWindows {
  let vault = DeliveryFixture()
  let scenes = MobileScenes()

  /// A window over the app's one `outbox`. Without it, the app starts again.
  func open(_ outbox: OutboxProcessor? = nil, at place: MobileScene.Place? = nil) async throws
    -> (MobileScene, Outgoing)
  {
    let worker = MailboxWorker(mailbox: vault.server, profile: "personal")
    let outbox = outbox ?? vault.reopen()
    let scene = MobileScene(
      connections: [InboxConnection(address: "from@example.org", worker: worker) {}],
      drafts: outbox.repository, outbox: outbox, catalog: InterfaceCatalog())
    scenes.insert(scene)
    if let place { scene.restore(place) }
    let outgoing = try #require(scene.outgoing)
    // Until its first read settles, the Outbox does not claim to hold nothing.
    #expect(outgoing.summary.isEmpty)
    await outgoing.reload()
    return (scene, outgoing)
  }

  /// Sends one message, whose Undo time ends before the provider answers.
  func send(into answer: Submission) async throws {
    vault.answer = answer
    vault.time = try await vault.admit().sendAt + 1
    _ = try await vault.run()
  }
}

@Test(.hangLimit) @MainActor func aSendThatFailsAfterUndoWaitsInTheMobileOutbox() async throws {
  let windows = OutboxWindows()
  let (empty, none) = try await windows.open()
  #expect(!none.offersOutbox)
  empty.retire()

  try await windows.send(into: .tooLarge)
  let (scene, outgoing) = try await windows.open()
  let entry = try #require(outgoing.entries.first)
  #expect(outgoing.offersOutbox && entry.state == .failed && entry.problem == .tooLarge)
  #expect(outgoing.actions(entry) == [.edit, .retry, .delete])
  #expect(scene.shownOutbox == nil)
  scene.navigate(.outbox)
  #expect(scene.shownOutbox === outgoing)

  // A search lists matching mail instead, and the Outbox returns after it.
  scene.navigate(.search)
  #expect(scene.shownOutbox == nil)
  scene.searching = false
  #expect(scene.shownOutbox === outgoing)

  // The app starts again where it was.
  let place = try #require(scene.place)
  scene.retire()
  let (reopened, listed) = try await windows.open(at: place)
  #expect(reopened.shownOutbox === listed && listed.entries == [entry])

  await listed.perform(.edit, on: entry)
  try await waitUntil { reopened.composer != nil }
  #expect(reopened.composer?.draft.to == entry.draft.to)
  // The Outbox leaves with its last message.
  try await waitUntil { !listed.offersOutbox }
  #expect(reopened.shownOutbox == nil)
  #expect(reopened.destination == .allInboxes)
}

@Test(.hangLimit, arguments: [Outgoing.Action.edit, .retry, .delete]) @MainActor
func theMobileOutboxAsksBeforeItRepeatsAnUncertainMessage(_ action: Outgoing.Action) async throws {
  let windows = OutboxWindows()
  try await windows.send(into: .unknown)
  let (scene, outgoing) = try await windows.open()
  scene.navigate(.outbox)
  let entry = try #require(outgoing.entries.first)
  #expect(entry.state == .unknown)

  func perform(answering answer: Bool) async throws {
    let performing = Task { await outgoing.perform(action, on: entry) }
    try await waitUntil { scene.question != nil }
    #expect(scene.question?.destructive == (action == .delete))
    scene.answerQuestion(answer)
    _ = await performing.value
    #expect(scene.question == nil)
  }

  try await perform(answering: false)
  #expect(outgoing.entries == [entry] && windows.vault.submissions.count == 1)
  try await perform(answering: true)
  #expect(!outgoing.entries.contains(entry) && windows.vault.submissions.count == 1)
  switch action {
  case .edit: try await waitUntil { scene.composer?.draft.to == entry.draft.to }
  // The new attempt has its own Undo time.
  case .retry: #expect(outgoing.entries.map(\.state) == [.waiting])
  case .delete: #expect(!outgoing.offersOutbox && scene.composer == nil)
  case .undo, .check, .open: Issue.record("Not an action of a message")
  }
}

@Test(.hangLimit) @MainActor func aClosedWindowAnswersNoToItsOutboxQuestion() async throws {
  let windows = OutboxWindows()
  try await windows.send(into: .unknown)
  var (scene, outgoing): (MobileScene?, Outgoing) = try await windows.open()
  let entry = try #require(outgoing.entries.first)
  let performing = Task { await outgoing.perform(.retry, on: entry) }
  try await waitUntil { scene?.question != nil }
  scene = nil
  _ = await performing.value
  #expect(try await windows.vault.reopen().list(profile: "personal") == [entry])
}

@Test(.hangLimit) @MainActor func anUnreadableMobileOutboxIsNotEmpty() async throws {
  let windows = OutboxWindows()
  try await windows.send(into: .tooLarge)
  let (scene, outgoing) = try await windows.open()
  scene.navigate(.outbox)
  let entry = try #require(outgoing.entries.first)
  windows.vault.profileFailure = .unavailable
  // The refused action and the read after it both fail, and only the list's Try Again helps.
  await outgoing.perform(.edit, on: entry)
  #expect(outgoing.failed && outgoing.offersOutbox && scene.shownOutbox === outgoing)
  #expect(outgoing.summary.isEmpty && outgoing.refused == nil)
  windows.vault.profileFailure = nil
  await outgoing.reload()
  #expect(!outgoing.failed && outgoing.entries.count == 1 && scene.shownOutbox === outgoing)
}

@Test(.hangLimit) @MainActor func aRefusedMobileTryAgainOpensTheDraftWithTheReason() async throws {
  let windows = OutboxWindows()
  try await windows.send(into: .tooLarge)
  let (scene, outgoing) = try await windows.open()
  scene.navigate(.outbox)
  let entry = try #require(outgoing.entries.first)
  windows.vault.access = .authorizationRequired
  await outgoing.perform(.retry, on: entry)
  try await waitUntil { scene.composer != nil }
  #expect(scene.composer?.draft.to == entry.draft.to && scene.composer?.problem != nil)
  #expect(windows.vault.submissions.count == 1)
}

@Test(.hangLimit) @MainActor func aSearchKeepsItsPlaceUntilItEndsAsTheOutboxEmpties() async throws {
  let windows = OutboxWindows()
  try await windows.send(into: .tooLarge)
  let (scene, outgoing) = try await windows.open()
  let mailbox = scene.destination
  #expect(mailbox != .allInboxes)
  scene.navigate(.outbox)
  scene.navigate(.search)
  let entry = try #require(outgoing.entries.first)
  let performing = Task { await outgoing.perform(.delete, on: entry) }
  try await waitUntil { scene.question != nil }
  scene.answerQuestion(true)
  _ = await performing.value
  #expect(scene.searching && !outgoing.offersOutbox && scene.destination == mailbox)
  #expect(scene.place?.view == nil && scene.place?.unifiedProfile != nil)

  // A message that another window sends meanwhile does not bring the Outbox back.
  _ = try await windows.vault.admit()
  await outgoing.reload()
  #expect(outgoing.offersOutbox)
  scene.searching = false
  #expect(scene.shownOutbox == nil && scene.destination == .allInboxes)
}

@Test(.hangLimit) @MainActor func anOutboxThatEmptiedBeforeItOpensGivesWayToAllInboxes()
  async throws
{
  let windows = OutboxWindows()
  try await windows.send(into: .tooLarge)
  let (scene, outgoing) = try await windows.open()
  let entry = try #require(outgoing.entries.first)
  let performing = Task { await outgoing.perform(.delete, on: entry) }
  try await waitUntil { scene.question != nil }
  scene.answerQuestion(true)
  _ = await performing.value
  #expect(!outgoing.offersOutbox && scene.destination != .allInboxes)
  // An open composer can hold the choice until its message is gone.
  scene.navigate(.outbox)
  try await waitUntil { scene.shownOutbox == nil }
  #expect(scene.destination == .allInboxes)
}

@Test(.hangLimit) @MainActor func aRefusedTryAgainReachesOtherWindowsAfterItsOwnCloses()
  async throws
{
  let windows = OutboxWindows()
  try await windows.send(into: .tooLarge)
  // A sync would make the windows read again later.
  let outbox = OutboxProcessor(
    DraftRepository(windows.vault, automaticSync: false), delivery: windows.vault,
    now: { windows.vault.time })
  let runtime = RefreshCoordinator(
    outbox: outbox, workers: [], hold: { _ in false }, release: {}, route: { _ in nil },
    reconcile: { _ in })
  runtime.outgoingChanged = { windows.scenes.outgoingChanged() }
  defer { runtime.retire() }
  var (closing, retried): (MobileScene?, Outgoing) = try await windows.open(outbox)
  let (scene, other) = try await windows.open(outbox)
  scene.navigate(.outbox)
  let entry = try #require(retried.entries.first)
  windows.vault.primaryAddress = "primary@example.org"
  windows.vault.verifiedAliases = []
  windows.vault.onAliases = {
    // The commit that took the message out makes this window read again.
    try? await waitUntil { other.entries.isEmpty }
    #expect(scene.shownOutbox === other)
    closing = nil
  }
  await retried.perform(.retry, on: entry)
  #expect(closing == nil)
  try await waitUntil { scene.shownOutbox == nil }
  #expect(scene.destination == .allInboxes)
}

@Test(.hangLimit) @MainActor func aTryAgainThatFindsItsMessageGoneReachesOtherWindows()
  async throws
{
  let windows = OutboxWindows()
  try await windows.send(into: .tooLarge)
  // A sync would make the windows read again later.
  let outbox = OutboxProcessor(
    DraftRepository(windows.vault, automaticSync: false), delivery: windows.vault,
    now: { windows.vault.time })
  let runtime = RefreshCoordinator(
    outbox: outbox, workers: [], hold: { _ in false }, release: {}, route: { _ in nil },
    reconcile: { _ in })
  runtime.outgoingChanged = { windows.scenes.outgoingChanged() }
  defer { runtime.retire() }
  let (scene, other) = try await windows.open(outbox)
  scene.navigate(.outbox)
  let entry = try #require(other.entries.first)
  windows.vault.beforeRead = {
    try await outbox.delete(entry, profile: "personal")
    try await waitUntil { other.entries.isEmpty }
    // Try Again may still bring a message back, so the window waits.
    #expect(scene.shownOutbox === other)
  }
  await #expect(throws: DraftFailure.stale) {
    try await outbox.retry(entry, profile: "personal")
  }
  try await waitUntil { scene.shownOutbox == nil }
  #expect(scene.destination == .allInboxes)
}

@Test(.hangLimit) @MainActor func everyMobileWindowFollowsTheOutbox() async throws {
  let windows = OutboxWindows()
  try await windows.send(into: .tooLarge)
  let (first, changed) = try await windows.open()
  let (second, other) = try await windows.open(first.outbox)
  let entry = try #require(other.entries.first)
  let performing = Task { await changed.perform(.delete, on: entry) }
  try await waitUntil { first.question != nil }
  first.answerQuestion(true)
  _ = await performing.value
  windows.scenes.outgoingChanged()
  try await waitUntil { !other.offersOutbox }
  withExtendedLifetime(second) {}
}

@Test(.hangLimit) @MainActor func draftsOfOtherDevicesArriveWithoutALocalEdit() async throws {
  let windows = OutboxWindows(), vault = windows.vault
  func written(_ subject: String) throws -> Draft {
    var draft = Draft(connection: "personal", from: "from@example.org", updatedAt: 1)
    draft.subject = subject
    return draft
  }
  func elsewhere(_ subject: String) throws {
    let draft = try written(subject)
    let text = String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
    vault.cloud[draft.id] = (draft.id, 1, 1, text)
  }
  // Creating it through the app's own repository would schedule a sync.
  _ = try await DraftRepository(vault, automaticSync: false).create(
    try written("local"), profile: "personal")
  let outbox = vault.reopen()
  let runtime = RefreshCoordinator(
    outbox: outbox, workers: [], hold: { _ in false }, release: {}, route: { _ in nil },
    reconcile: { _ in })
  runtime.outgoingChanged = { windows.scenes.outgoingChanged() }
  defer { runtime.retire() }
  let (scene, outgoing) = try await windows.open(outbox)
  func subjects() -> Set<String> { Set(outgoing.drafts.map(\.subject)) }

  // An offline fetch keeps what this device has, and the next activation tries again.
  try elsewhere("activation")
  let (offline, fail) = AsyncStream.makeStream(of: Void.self)
  let (retry, succeed) = AsyncStream.makeStream(of: Void.self)
  var pulling = false
  var retrying = false
  vault.beforePull = {
    pulling = true
    for await _ in offline { break }
    vault.beforePull = {
      retrying = true
      for await _ in retry { break }
    }
    throw DraftFailure.unavailable
  }
  await runtime.resumeDelivery(foreground: true)
  _ = await runtime.handleWake(.foreground)
  try await waitUntil { pulling }
  // This activation comes before the pass that a suspension interrupted has failed.
  _ = await runtime.handleWake(.foreground)
  fail.yield()
  // The retry pulls only after the failed pass has ended.
  try await waitUntil { retrying }
  await outgoing.reload()
  #expect(subjects() == ["local"])
  succeed.yield()
  try await waitUntil { subjects() == ["local", "activation"] }

  try elsewhere("opening")
  scene.navigate(.drafts)
  #expect(scene.draftList)
  try await waitUntil { subjects().contains("opening") }

  // Mac stays active in the background.
  try elsewhere("inactive Mac")
  runtime.resignActive()
  #expect(runtime.active)
  try await waitUntil { subjects().contains("inactive Mac") }

  try elsewhere("background")
  runtime.suspend()
  try await waitUntil { subjects().contains("background") }

  // The Mac sidebar opens Drafts here.
  try elsewhere("Mac opening")
  outgoing.folder = .drafts
  try await waitUntil { subjects().contains("Mac opening") }
}
