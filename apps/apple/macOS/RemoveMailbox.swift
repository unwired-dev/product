import AppKit
import MailDomain
import MailEngine
import MailPresentation

extension DesktopWindow {
  /// Asks first. The person can review the messages that removing would discard instead.
  func removeMailbox(_ account: MacProfiles.Account) {
    guard !blocked, removing == nil, let mail else { return }
    let catalog = UnwiredMac.shared.catalog
    Task {
      #if REGISTRATION
        guard case .inbox(let current) = MacRuntime.shared.registration else { return }
        guard let unsent = await ApplicationSession.shared.unsent(account.id, for: current.account)
        else {
          return await explainRemoval(
            MailboxRemoval.unchecked(address: account.address, device: "Mac", catalog: catalog))
        }
      #else
        let unsent = UnsentMail(account.id == "personal" ? .sample : [])
      #endif
      guard !blocked else { return }
      let removal = MailboxRemoval(
        account.mailbox, address: account.address, provider: catalog.text(account.provider),
        unsent: unsent, opensOutbox: true, device: "Mac", catalog: catalog)
      let alert = NSAlert()
      alert.messageText = removal.title
      alert.informativeText = removal.message
      let review =
        removal.offersReview
        ? alert.addButton(withTitle: catalog.text("mailboxes.removal.review")) : nil
      review?.keyEquivalent = ""
      // Return must not remove a mailbox.
      let remove = alert.addButton(withTitle: removal.action)
      remove.keyEquivalent = ""
      remove.hasDestructiveAction = true
      alert.addButton(withTitle: catalog.text("common.cancel")).keyEquivalent = "\u{1b}"
      let answer = await alert.beginSheetModal(for: window)
      let choice = answer.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
      guard !closed else { return }
      if review != nil, choice == 0 { return showOutbox(in: account.profile, of: mail) }
      guard choice == (review == nil ? 0 : 1) else { return }
      #if REGISTRATION
        // Keeps the window open for a failure.
        registering = true
        removing = account.id
        defer {
          registering = false
          removing = nil
        }
        do {
          _ = try await ApplicationSession.shared.perform(in: window) {
            try await $0.removeMailbox(
              account.id, discarding: removal.unsent, for: current.account)
          }
          return
        } catch {
          ApplicationSession.shared.reporting.record(error)
          guard let failure = removal.failure(error) else {
            // Its messages changed while the question was open.
            removing = nil
            return removeMailbox(account)
          }
          await explainRemoval(failure)
        }
      #else
        await explainRemoval(removal.failure(SessionFailure.unavailable) ?? "")
      #endif
    }
  }

  private func explainRemoval(_ failure: String) async {
    guard !closed, window.attachedSheet == nil else { return }
    let failed = NSAlert()
    failed.messageText = failure
    await failed.beginSheetModal(for: window)
  }

  private func showOutbox(in profile: String, of mail: MacMail) {
    let app = UnwiredMac.shared
    let target = app.inboxes.first { $0.profile == profile } ?? app.showInbox()
    target.show()
    Task {
      if target.profile != profile {
        guard await target.finishDraft(), target.mail === mail else { return }
        target.select(profile)
      }
      guard target.profile == profile else { return }
      target.inbox?.outgoing?.showOutbox()
    }
  }
}
