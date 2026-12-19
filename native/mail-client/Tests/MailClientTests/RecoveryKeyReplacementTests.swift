import MailDomain
import MailEngine
import MailPresentation
import Testing

@MainActor struct RecoveryKeyReplacementTests {
  private func showing(revision: Double? = 1) -> RecoveryKeyReplacement {
    var model = RecoveryKeyReplacement()
    _ = model.command { _, _ in }
    model.prepare("AAAA-4NYQ", revision: revision)
    model.succeed(visible: true)
    model.entry = "4NYQ"
    return model
  }

  private func sentRevision(_ model: inout RecoveryKeyReplacement) throws -> Double? {
    let command = model.command { _, _ in }
    guard case .replaceRecoveryKey("AAAA-4NYQ", "4NYQ", let revision) = command else {
      throw SessionFailure.unavailable
    }
    return revision
  }

  @Test func unansweredKeyStaysAndOnlyFinishesItsRequest() throws {
    var model = showing()
    #expect(try sentRevision(&model) == 1)
    #expect(
      model.fail(SessionFailure.offline, awaiting: true, removalPrepared: false)
        == .kept(notice: nil))
    #expect(model.shown?.unconfirmed == true && model.entry == "4NYQ")
    #expect(try sentRevision(&model) == nil)
    #expect(
      model.fail(SessionFailure.cancelled, awaiting: true, removalPrepared: false)
        == .kept(notice: "recoveryKeyReplacement.unconfirmed"))
    _ = model.command { _, _ in }
    model.succeed(visible: true)
    #expect(model.shown == nil && model.replaced && model.entry.isEmpty)
  }

  @Test func wrongEntryKeepsTheKeyAndTheNextTryClearsTheMismatch() throws {
    var model = showing()
    _ = model.command { _, _ in }
    #expect(
      model.fail(SyncFailure.rejected, awaiting: false, removalPrepared: false)
        == .kept(notice: "revocation.mismatch"))
    #expect(model.shown?.mismatch == true && model.shown?.unconfirmed == false)
    #expect(try sentRevision(&model) == 1)
    #expect(model.shown?.mismatch == false)
  }

  @Test func supersededKeyIsDropped() {
    var model = showing()
    _ = model.command { _, _ in }
    #expect(
      model.fail(SyncFailure.changed, awaiting: false, removalPrepared: false) == .failed)
    #expect(model.shown == nil && model.entry.isEmpty && !model.replaced)
  }

  @Test func wrongEntryKeepsAnUnansweredKeyUnconfirmed() throws {
    var model = showing()
    _ = model.command { _, _ in }
    _ = model.fail(SessionFailure.offline, awaiting: true, removalPrepared: false)
    _ = model.command { _, _ in }
    #expect(
      model.fail(SyncFailure.rejected, awaiting: true, removalPrepared: false)
        == .kept(notice: "revocation.mismatch"))
    #expect(model.shown?.unconfirmed == true && model.shown?.mismatch == true)
    #expect(try sentRevision(&model) == nil)
  }

  @Test func savedKeyShownAgainIsUnconfirmed() throws {
    var model = showing(revision: nil)
    #expect(model.shown?.unconfirmed == true)
    #expect(try sentRevision(&model) == nil)
  }

  @Test(arguments: [
    (SessionFailure.offline, Optional(false), false, RecoveryKeyReplacement.Outcome.failed),
    (.cancelled, false, false, .cancelled), (.backupRequired, nil, false, .failed),
    (.unavailable, nil, true, .failed),
  ])
  func unsentKeyIsNeverCalledUnconfirmed(
    error: SessionFailure, awaiting: Bool?, removal: Bool,
    outcome: RecoveryKeyReplacement.Outcome
  ) {
    var model = showing()
    _ = model.command { _, _ in }
    #expect(model.fail(error, awaiting: awaiting, removalPrepared: removal) == outcome)
    #expect(model.shown?.unconfirmed == false && model.entry == "4NYQ")
  }

  @Test func unreadableStoreMayHideASentKey() {
    var model = showing()
    _ = model.command { _, _ in }
    #expect(
      model.fail(SessionFailure.locked, awaiting: nil, removalPrepared: false)
        == .kept(notice: nil))
    #expect(model.shown?.unconfirmed == true)
  }

  @Test func lateAnswerKeepsASentKeyAfterLeavingThePage() {
    var model = showing()
    _ = model.command { _, _ in }
    model.leave()
    #expect(
      model.fail(SessionFailure.offline, awaiting: true, removalPrepared: false)
        == .kept(notice: nil))
    #expect(model.shown?.key == "AAAA-4NYQ" && model.entry.isEmpty)
  }

  @Test func failedPreparationShowsNoKey() {
    var model = RecoveryKeyReplacement()
    _ = model.command { _, _ in }
    #expect(
      model.fail(SessionFailure.cancelled, awaiting: nil, removalPrepared: false) == .cancelled)
    _ = model.command { _, _ in }
    #expect(model.fail(SessionFailure.offline, awaiting: nil, removalPrepared: false) == .failed)
    _ = model.command { _, _ in }
    model.prepare("AAAA-4NYQ", revision: 1)
    model.succeed(visible: false)
    #expect(model.shown == nil && !model.replaced)
  }
}
