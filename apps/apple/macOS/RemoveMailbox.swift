import AppKit
import MailDomain
import MailEngine
import MailPresentation

extension DesktopWindow {
  /// Asks first. The person can review the messages that removing would discard instead.
  func removeMailbox(_ account: MacProfiles.Account) {
    guard !blocked, removing == nil, let mail else { return }
    let catalog = UnwiredMac.shared.catalog
    // Its subjects must go with its mail, also when it moved to a Profile that this Mac cannot read.
    let listed = { [weak mail] in
      guard let mail, mail === MacRuntime.shared.mail else { return false }
      #if REGISTRATION
        // The saved Profile, as the listed one changes only once restoration ends.
        guard let adapter = ApplicationSession.shared.adapter else { return false }
        do { return try adapter.assignedProfile(account.id) == account.profile } catch {
          return false
        }
      #else
        return true
      #endif
    }
    Task {
      #if REGISTRATION
        guard case .inbox(let current) = MacRuntime.shared.registration else { return }
        guard let unsent = await ApplicationSession.shared.unsent(account.id, for: current.account)
        else {
          return await explainRemoval(
            MailboxRemoval.unchecked(address: account.address, device: "Mac", catalog: catalog),
            while: listed)
        }
      #elseif PILOT_TESTING
        let gmail = account.id.rawValue == "personal"
        let unsent = UnsentMail(gmail ? .sample : [], reviewable: gmail)
      #else
        let unsent = UnsentMail([])
      #endif
      guard !blocked, listed() else { return }
      let removal = MailboxRemoval(
        account.mailbox, address: account.address, provider: catalog.text(account.provider),
        unsent: unsent, opensOutbox: account.profile != nil, device: "Mac", catalog: catalog)
      let alert = NSAlert()
      alert.messageText = removal.title
      alert.informativeText = removal.message
      // The alert puts the first button last in a row and first in a stack, as the frames have it.
      alert.addButton(withTitle: catalog.text("common.cancel")).keyEquivalent = "\u{1b}"
      // Return must not remove a mailbox.
      let remove = alert.addButton(withTitle: removal.action)
      remove.keyEquivalent = ""
      remove.hasDestructiveAction = true
      if removal.offersReview {
        alert.addButton(withTitle: catalog.text("mailboxes.removal.review")).keyEquivalent = ""
      }
      removalAlert = (alert, listed)
      let answer = await alert.beginSheetModal(for: window)
      removalAlert = nil
      guard !closed else { return }
      if answer == .alertThirdButtonReturn, let profile = account.profile {
        return showOutbox(in: profile, of: mail)
      }
      guard answer == .alertSecondButtonReturn else { return }
      #if REGISTRATION
        // Keeps the window open for a failure.
        registering = true
        removing = account.id
        defer {
          registering = false
          removing = nil
        }
        do {
          _ = try await ApplicationSession.shared.perform(in: window, interrupting: true) {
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

  var unfinishedRemoval: AccountSession? {
    #if REGISTRATION
      MacRuntime.shared.registration.unfinishedRemoval
    #else
      ProcessInfo.processInfo.environment["UNWIRED_MAC_DESIGN"] == "removal-pending"
        ? AccountSession(
          id: "pilot", provider: .google, providers: [], pendingDevice: false, mailboxes: [],
          mailboxRemovalPending: true, setupReason: nil) : nil
    #endif
  }

  /// Tries the rest of an earlier removal again. Settings says so until it has finished.
  func finishRemoval(of account: MailboxScope.Account) {
    #if REGISTRATION
      guard !blocked, !registering else { return }
      registering = true
      Task {
        defer { registering = false }
        do {
          _ = try await ApplicationSession.shared.perform(in: window, interrupting: true) {
            try await $0.finishRemoval(for: account)
          }
        } catch { ApplicationSession.shared.reporting.record(error) }
      }
    #endif
  }

  private func explainRemoval(_ failure: String, while allowed: (() -> Bool)? = nil) async {
    let allowed = allowed ?? { [weak self] in self?.accessEnded == false }
    guard !closed, allowed(), window.attachedSheet == nil else { return }
    let failed = NSAlert()
    failed.messageText = failure
    removalAlert = (failed, allowed)
    await failed.beginSheetModal(for: window)
    removalAlert = nil
  }

  /// Takes down an address and subjects that this Mac may not show any more.
  func checkRemovalAlert() {
    guard let removalAlert, !removalAlert.allowed() else { return }
    window.endSheet(removalAlert.alert.window, returnCode: .cancel)
  }

  private var accessEnded: Bool {
    #if REGISTRATION
      MacRuntime.shared.accessEnded
    #else
      false
    #endif
  }

  private func showOutbox(in profile: String, of mail: MacMail) {
    let app = UnwiredMac.shared
    // A window with an open question or sheet can show nothing else.
    let free = app.inboxes.filter { !$0.blocked }
    let target = free.first { $0.profile == profile } ?? free.first ?? app.make(.inbox)
    target.show()
    Task {
      let covered = target.composer.map { $0.placement(compact: false) != .dock } ?? false
      if target.profile != profile || covered {
        guard await target.finishDraft(), target.mail === mail else { return }
      }
      if target.profile != profile { target.select(profile) }
      guard target.profile == profile else { return }
      target.inbox?.outgoing?.showOutbox()
    }
  }
}
