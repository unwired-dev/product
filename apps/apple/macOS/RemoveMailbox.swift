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
        let unsent = await ApplicationSession.shared.unsent(account.id, for: current.account)
      #else
        let unsent = UnsentMail(
          waiting: account.id == "personal" ? 2 : 0,
          uncertain: account.id == "personal" ? ["Re: Invoice 2026-114"] : [])
      #endif
      guard !blocked else { return }
      let removal = MailboxRemoval(
        account.mailbox, address: account.address, provider: catalog.text(account.provider),
        profile: account.profile, unsent: unsent, device: "Mac", catalog: catalog)
      let alert = NSAlert()
      alert.messageText = removal.title
      alert.informativeText = removal.message
      let review =
        removal.discards && mail.connections.contains { mail.profile($0) == account.profile }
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
            try await $0.removeMailbox(account.id, for: current.account)
          }
          return
        } catch { ApplicationSession.shared.reporting.record(error) }
      #endif
      guard !closed, window.attachedSheet == nil else { return }
      let failed = NSAlert()
      failed.messageText = removal.failure
      await failed.beginSheetModal(for: window)
    }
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
