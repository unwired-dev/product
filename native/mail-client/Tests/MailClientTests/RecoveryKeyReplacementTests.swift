import MailDomain
import MailEngine
import MailPresentation
import Testing

@MainActor struct RecoveryKeyReplacementTests {
  private func showing(revision: Double? = 1) -> RecoveryKeyReplacementModel {
    let model = RecoveryKeyReplacementModel()
    _ = model.command()
    model.prepare("AAAA-4NYQ", revision: revision)
    model.succeed(visible: true)
    model.entry = "4NYQ"
    return model
  }

  private func sentRevision(_ model: RecoveryKeyReplacementModel) throws -> Double? {
    guard case .replaceRecoveryKey("AAAA-4NYQ", "4NYQ", let revision) = model.command() else {
      throw SessionFailure.unavailable
    }
    return revision
  }

  @Test func unansweredKeyStaysAndOnlyFinishesItsRequest() throws {
    let model = showing()
    #expect(try sentRevision(model) == 1)
    #expect(
      model.fail(SessionFailure.offline, awaiting: true, removalPrepared: false)
        == .kept(notice: nil))
    #expect(model.shown?.unconfirmed == true && model.entry == "4NYQ")
    #expect(try sentRevision(model) == nil)
    #expect(
      model.fail(SessionFailure.cancelled, awaiting: true, removalPrepared: false)
        == .kept(notice: "recoveryKeyReplacement.unconfirmed"))
    model.succeed(visible: true)
    #expect(model.shown == nil && model.replaced && model.entry.isEmpty)
  }

  @Test func wrongEntryKeepsTheKeyAndTheNextTryClearsTheMismatch() throws {
    let model = showing()
    _ = model.command()
    #expect(
      model.fail(SyncFailure.rejected, awaiting: false, removalPrepared: false)
        == .kept(notice: "revocation.mismatch"))
    #expect(model.shown?.mismatch == true && model.shown?.unconfirmed == false)
    #expect(try sentRevision(model) == 1)
    #expect(model.shown?.mismatch == false)
  }

  @Test func supersededKeyIsDropped() {
    let model = showing()
    _ = model.command()
    #expect(
      model.fail(SyncFailure.changed, awaiting: false, removalPrepared: false) == .failed)
    #expect(model.shown == nil && model.entry.isEmpty && !model.replaced)
  }

  @Test func unsentKeyIsNeverCalledUnconfirmed() {
    let model = showing()
    _ = model.command()
    #expect(
      model.fail(SessionFailure.offline, awaiting: false, removalPrepared: false) == .failed)
    #expect(
      model.fail(SessionFailure.cancelled, awaiting: false, removalPrepared: false) == .cancelled)
    #expect(
      model.fail(SessionFailure.backupRequired, awaiting: nil, removalPrepared: true) == .failed)
    #expect(
      model.fail(SessionFailure.unavailable, awaiting: nil, removalPrepared: true) == .failed)
    #expect(model.shown?.unconfirmed == false && model.entry == "4NYQ")
    // An unreadable store may hide a sent key.
    #expect(
      model.fail(SessionFailure.locked, awaiting: nil, removalPrepared: false)
        == .kept(notice: nil))
    #expect(model.shown?.unconfirmed == true)
  }

  @Test func lateAnswerKeepsASentKeyAfterLeavingThePage() {
    let model = showing()
    _ = model.command()
    model.reset()
    #expect(
      model.fail(SessionFailure.offline, awaiting: true, removalPrepared: false)
        == .kept(notice: nil))
    #expect(model.shown?.key == "AAAA-4NYQ" && model.entry.isEmpty)
  }

  @Test func failedPreparationShowsNoKey() {
    let model = RecoveryKeyReplacementModel()
    _ = model.command()
    #expect(
      model.fail(SessionFailure.cancelled, awaiting: nil, removalPrepared: false) == .cancelled)
    #expect(model.fail(SessionFailure.offline, awaiting: nil, removalPrepared: false) == .failed)
    _ = model.command()
    model.prepare("AAAA-4NYQ", revision: 1)
    model.succeed(visible: false)
    #expect(model.shown == nil && !model.replaced)
  }
}
