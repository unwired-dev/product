import MailDomain
import MailEngine
import MailPresentation
import Testing

@MainActor struct RecoveryKeyConfirmationTests {
  @Test func wrongEntryIsBlamedUntilTheNextTry() {
    var model = RecoveryKeyConfirmation()
    #expect(model.command() == nil)
    model.entry = "4nyq"
    guard case .confirmBackup("4nyq") = model.command() else {
      Issue.record("Wrong command")
      return
    }
    #expect(model.command() == nil)
    model.finish(SyncFailure.rejected)
    #expect(model.failure == .mismatch && model.entry == "4nyq")
    #expect(model.ready)
    _ = model.command()
    #expect(model.failure == nil)
  }

  @Test(
    arguments: [
      (SessionFailure.cancelled, nil), (.busy, .failed), (.unavailable, .failed),
    ] as [(SessionFailure, RecoveryKeyConfirmation.Failure?)])
  func otherFailuresDoNotBlameTheEntry(
    error: SessionFailure, failure: RecoveryKeyConfirmation.Failure?
  ) {
    var model = RecoveryKeyConfirmation()
    model.entry = "4NYQ"
    _ = model.command()
    model.finish(error)
    #expect(model.failure == failure && model.ready)
  }
}
