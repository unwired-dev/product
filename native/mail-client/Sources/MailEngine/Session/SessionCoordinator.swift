import MailDomain

extension IMAPSetup {
  public static func iCloud(address: String) -> Self {
    Self(
      address: address, host: "imap.mail.me.com", port: 993,
      username: String(address.prefix { $0 != "@" }),
      smtpHost: "smtp.mail.me.com", smtpPort: 587, startTLS: true, smtpUsername: address)
  }
}

extension IMAPLogin {
  @MainActor fileprivate func verify(_ vault: any SessionOperations, account: MailboxScope.Account)
    async throws
  {
    do {
      try await connect(vault, account, setup.username)
    } catch SessionFailure.imapRefused
      where setup == .iCloud(address: setup.address) && setup.username != setup.address
    {
      try Task.checkCancellation()
      try await connect(vault, account, setup.address)
    }
  }
}

// One coordinator per application. Reject a competing interaction instead of queueing a
// second prompt that could run against a different registration.
@MainActor public final class SessionCoordinator {
  private let vault: any SessionOperations
  private let waits: GmailWaits
  public let refusals = RefusedMail()
  private var outbox: OutboxProcessor?

  public init(_ vault: any SessionOperations, waits: GmailWaits = GmailWaits()) {
    self.vault = vault
    self.waits = waits
  }

  /// The account's Outbox, which one with the Drafts from `open` replaces only when its access has
  /// ended. A runtime can end before the next one starts, and only this Outbox knows of an answer
  /// that is still to come. Another one takes over the answers that were not saved, also those still
  /// to come, so that it never offers Try Again for a message being sent.
  public func outbox(_ open: () throws -> DraftRepository) throws -> OutboxProcessor {
    if let outbox, outbox.isCurrent { return outbox }
    let opened = try open().outbox()
    if let outbox {
      opened.keepAnswers(of: outbox)
      opened.repository.keepAssets(of: outbox.repository)
    }
    outbox = opened
    return opened
  }

  /// Waits for the answers to the messages that the account's Outbox is sending, whatever started
  /// that, also after its runtime ended or another Outbox replaced it meanwhile.
  public func finishSending() async {
    var finished: OutboxProcessor?
    while let outbox, outbox !== finished {
      await outbox.finishPass()
      finished = outbox
    }
  }

  /// Forgets what belongs to an account that ended, also when it ended outside a command.
  public func accountEnded() {
    refusals.clear()
    // A request can still wait for its answer, which must not reach the same account's next one.
    outbox?.repository.accountEnded()
    outbox = nil
    vault.unfinishedRemovals = []
    vault.removalsUnread = false
  }

  private func perform(
    queued: Bool = false, interrupting: Bool = false, removing: Removal? = nil,
    _ operation: (SessionState) async throws -> SessionState
  ) async throws -> SessionState {
    // Activation or a mailbox's removal may arrive during a cache write. Only interactive commands
    // compete for a prompt.
    if interrupting {
      await vault.interruptingProviders { await vault.beginRestoration() }
    } else if queued {
      await vault.beginRestoration()
    } else {
      try vault.beginCommand()
    }
    defer {
      // When the registration cannot be read, a mailbox can be gone from it, so it forgets them all.
      // An open message finds its meeting out again.
      var connected = [MailboxScope.Connection.ID]()
      if case .account(let account) = try? vault.state() {
        connected = account.mailboxes.map(\.id)
      }
      outbox?.forgetMeetings(besides: connected)
      vault.endCommand()
    }
    do {
      try Task.checkCancellation()
      let state = try vault.state()
      if case .removing(let pending, let acknowledged) = state {
        if acknowledged { return try await purge(pending) }
        try vault.forgetAccess()
        if pending != removing { return state }
      }
      try await vault.checkRevocation()
      try Task.checkCancellation()
      return try await operation(state)
    } catch SessionFailure.revoked {
      return try await purge(.revoked)
    } catch SessionFailure.deleted {
      return try await purge(.deletion)
    } catch is CancellationError {
      throw SessionFailure.cancelled
    }
  }

  private func purge(_ operation: Removal) async throws -> SessionState {
    try await vault.purge(operation)
    accountEnded()
    return .signedOut(operation)
  }

  public func restore(routed: MailboxScope.Connection.ID? = nil, resuming: Bool = false)
    async throws -> SessionState
  {
    // Waits for the Keychain reads queued at unlock, so that reading the removals, which needs the
    // gate free, makes none on the main actor.
    await vault.beginRestoration()
    vault.endCommand()
    // While they cannot be read, Settings says so and offers to try again.
    let confirmed = (try? await readRemovals()) ?? []
    let restored = try await perform(queued: true) { state in
      if !resuming { try vault.forgetAccess() }
      switch state {
      case .signedOut, .interrupted(.apple): return .signedOut(nil)
      case .interrupted(.google):
        try await reconfirm(.google)
      case .account(let account):
        try await vault.retryCleanup()
        try await finishIfPossible(confirmed)
        do {
          try await reconfirm(account.provider)
        } catch SessionFailure.offline
          where account.mailboxes.contains(where: { $0.access != .authorizationRequired })
        {
          guard case .account(let current) = try vault.state() else { return try vault.state() }
          for mailbox in current.mailboxes where mailbox.access != .authorizationRequired {
            if try !skips(mailbox, of: current, routed: routed) {
              try vault.mark(mailbox, offline: true)
            }
          }
          return try vault.state()
        } catch let failure as SessionFailure
          where [.offline, .unavailable, .invalidIdentity].contains(failure)
        {
          try vault.forgetAccess()
          try vault.pauseSetup("unavailable")
          return try vault.state()
        }
      case .removing: return state
      }
      return try await verifyMailboxes(routed: routed)
    }
    if !confirmed.isEmpty { await settleRemovals() }
    return restored
  }

  private func reconfirm(_ provider: ProductProvider) async throws {
    switch provider {
    case .apple: try await vault.checkApple()
    case .google:
      try await vault.renewGoogle()
      try await vault.establish(replacing: false)
    }
  }

  public func signIn(_ provider: ProductProvider) async throws -> SessionState {
    try await perform { state in
      if case .account(let account) = state, account.provider != provider {
        // Convex checks the saved device proof and expected account, even for a link
        // made elsewhere since this installation last connected.
        _ = try await vault.authenticate(provider, hint: false)
        try await vault.switchIdentity()
      } else {
        let matches = try await vault.authenticate(provider, hint: provider == .google)
        if case .account = state, !matches { throw SessionFailure.invalidIdentity }
        try await vault.establish(replacing: !matches)
      }
      let result = try await verifyMailboxes()
      // The first mailbox is always an explicit choice. Resume consent only when
      // every saved grant needs repair, skipping password-based IMAP connections.
      if case .account(let confirmed) = result,
        confirmed.mailboxes.allSatisfy({ $0.access == .authorizationRequired }),
        let mailbox = confirmed.mailboxes.first(where: { $0.consent != nil }),
        let grant = mailbox.consent
      {
        return try await consent(grant, account: confirmed, connection: mailbox.id, suggest: false)
      }
      return result
    }
  }

  public func link(_ other: ProductProvider) async throws -> SessionState {
    try await perform { state in
      guard case .account(let account) = state, !account.pendingDevice else {
        throw SessionFailure.unavailable
      }
      guard other != account.provider,
        try await vault.authenticate(account.provider, hint: account.provider == .google)
      else { throw SessionFailure.invalidIdentity }
      if try await vault.requestLink(other) {
        _ = try await vault.authenticate(other, hint: false)
        try await vault.completeLink()
      }
      return try vault.state()
    }
  }

  // Only the routed mailbox is confirmed again, and none before the time Gmail named, as that asks
  // Gmail too. A skipped mailbox keeps its access, or opens from its cache if it was not verified.
  private func skips(
    _ mailbox: SessionMailbox, of account: AccountSession, routed: MailboxScope.Connection.ID?
  ) throws -> Bool {
    guard
      (routed != nil && mailbox.id != routed)
        || waits.connections(in: account.account).contains(mailbox.id)
    else { return false }
    if mailbox.access == .unverified { try vault.mark(mailbox, offline: true) }
    return true
  }

  private func verifyMailboxes(routed: MailboxScope.Connection.ID? = nil) async throws
    -> SessionState
  {
    let state = try await synchronizeIfAvailable()
    guard case .account(let account) = state, !account.pendingDevice else { return state }
    for mailbox in account.mailboxes {
      if try skips(mailbox, of: account, routed: routed) { continue }
      do {
        try await vault.verify(mailbox)
      } catch let failure as SessionFailure {
        switch failure {
        case .cancelled, .locked, .revoked, .deleted: throw failure
        default:
          let cached = mailbox.consent == nil ? failure != .imapRefused : failure == .offline
          try vault.mark(mailbox, offline: cached)
        }
      }
    }
    return try vault.state()
  }

  // Both consent and password setup require the original, admitted Product Account.
  private func confirmSetup(
    _ account: AccountSession, replacing connection: MailboxScope.Connection.ID? = nil
  )
    async throws -> AccountSession?
  {
    do {
      try await reconfirm(account.provider)
    } catch let failure as SessionFailure
      where [.unavailable, .offline, .invalidIdentity].contains(failure)
    {
      if failure == .offline,
        account.mailboxes.contains(where: {
          $0.id != connection && $0.access != .authorizationRequired
        })
      {
        throw failure
      }
      try vault.forgetAccess()
      try vault.pauseSetup(account.provider == .apple ? "unavailable" : "interrupted")
      return nil
    }
    guard case .account(let confirmed) = try vault.state(), !confirmed.pendingDevice,
      confirmed.account == account.account
    else { throw SessionFailure.unavailable }
    return confirmed
  }

  public func connectIMAP(_ login: IMAPLogin, for account: MailboxScope.Account) async throws
    -> SessionState
  {
    try await perform { state in
      guard case .account(let current) = state, current.account == account, !current.pendingDevice
      else {
        throw SessionFailure.invalidIdentity
      }
      try await vault.retryCleanup()
      guard let confirmed = try await confirmSetup(current) else { return try vault.state() }
      do {
        try await login.verify(vault, account: account)
      } catch let failure as SessionFailure {
        guard confirmed.mailboxes.allSatisfy({ $0.access == .authorizationRequired }) else {
          throw failure
        }
        switch failure {
        case .imapRefused, .imapInsecure, .smtpRefused, .smtpInsecure, .cancelled:
          try vault.pauseSetup(failure.rawValue)
        case .offline, .unavailable: try vault.pauseSetup("imap-offline")
        default: throw failure
        }
        return try vault.state()
      }
      return try await synchronizeIfAvailable()
    }
  }

  /// Saves a new password for a connected mailbox. Unlike a first connection's, a refusal is not
  /// kept as the setup reason: the mailbox stays, still waiting for its password.
  public func repairIMAP(_ login: IMAPLogin, for account: MailboxScope.Account) async throws
    -> SessionState
  {
    await readRefusals(account)
    return try await perform { state in
      guard let connection = login.repairs, case .account(let current) = state,
        current.account == account, !current.pendingDevice
      else {
        throw SessionFailure.invalidIdentity
      }
      try await vault.retryCleanup()
      guard try await confirmSetup(current) != nil else { return try vault.state() }
      try await login.connect(vault, account, login.setup.username)
      refusals.answer(connection)
      return try await synchronizeIfAvailable()
    }
  }

  /// Signing in again must answer every refusal from before it, but not one that comes after it.
  /// The first delivery can still be waiting for a server, or a failed restoration left no
  /// runtime, also while a message was being sent. The command holds the installation gate, which
  /// this read needs. If it fails, the mailbox asks once more, as after a relaunch.
  private func readRefusals(_ account: MailboxScope.Account) async {
    if !refusals.followed,
      let saved = try? await DraftDocument(vault.drafts(account: account).read().document).entries,
      !refusals.followed
    {
      refusals.update(saved)
    }
  }

  public func authorize(
    _ provider: ConsentProvider, connection: MailboxScope.Connection.ID? = nil,
    chooseAccount: Bool = false
  ) async throws -> SessionState {
    // Without a connection, the person can still choose a connected mailbox's account.
    if case .account(let current) = try? vault.state() { await readRefusals(current.account) }
    return try await perform { state in
      guard case .account(let account) = state, !account.pendingDevice else {
        throw SessionFailure.unavailable
      }
      if let connection {
        guard account.mailboxes.contains(where: { $0.id == connection && $0.consent == provider })
        else { throw SessionFailure.unavailable }
      }
      guard let confirmed = try await confirmSetup(account, replacing: connection) else {
        return try vault.state()
      }
      let suggest =
        provider == .gmail && !chooseAccount && account.mailboxes.isEmpty
        && account.provider == .google
      return try await consent(
        provider, account: confirmed, connection: connection, suggest: suggest)
    }
  }

  private func consent(
    _ provider: ConsentProvider, account: AccountSession, connection: MailboxScope.Connection.ID?,
    suggest: Bool
  ) async throws -> SessionState {
    do {
      let granted = try await vault.consent(provider, connection: connection, suggest: suggest)
      refusals.answer(granted.connection, sends: granted.sends)
    } catch let failure as SessionFailure {
      guard
        !account.mailboxes.contains(where: {
          $0.id != connection && $0.access != .authorizationRequired
        })
      else { throw failure }
      switch failure {
      case .cancelled, .declined: try vault.pauseSetup(failure.rawValue)
      case .mailboxUnavailable:
        try vault.pauseSetup(provider == .gmail ? "gmail-unavailable" : "microsoft-unavailable")
      case .unavailable, .offline: try vault.pauseSetup("interrupted")
      default: throw failure
      }
      return try vault.state()
    }
    return try await synchronizeIfAvailable()
  }

  // The running Outbox, where there is one, also tells its windows what changed.
  private func deliveries(of account: MailboxScope.Account) throws -> DraftRepository {
    if let outbox, outbox.isCurrent { return outbox.repository }
    let opened = try DraftRepository(vault.drafts(account: account))
    if let outbox { opened.keepAssets(of: outbox.repository) }
    return opened
  }

  /// The Outbox messages that removing a mailbox discards.
  public func unsent(_ connection: MailboxScope.Connection.ID, for account: MailboxScope.Account)
    async throws -> UnsentMail
  {
    // Read first, so a mailbox that is connected again meanwhile is asked about again.
    let epoch = try connected(connection, for: account)?.epoch
    let deliveries = try deliveries(of: account)
    // An Outbox whose access ended can still hold answers that are not saved.
    let outbox = outbox
    var unsent = try await interruptingProviders {
      try await deliveries.unsent(of: connection) { outbox?.known($0) ?? $0 }
    }
    unsent.epoch = epoch
    return unsent
  }

  /// A mailbox's removal waits in `work` for other commands, whose providers may not answer.
  public func interruptingProviders<Value>(_ work: () async throws -> Value) async rethrows -> Value
  {
    try await vault.interruptingProviders(work)
  }

  private func connected(
    _ connection: MailboxScope.Connection.ID, for account: MailboxScope.Account
  ) throws -> SessionMailbox? {
    guard case .account(let current) = try vault.state(), current.account == account,
      !current.pendingDevice
    else { throw SessionFailure.invalidIdentity }
    return current.mailboxes.first { $0.id == connection }
  }

  /// Reads the confirmed removals that did not finish. Waits for the installation gate, so never
  /// call it inside a command.
  private func readRemovals() async throws -> [ConfirmedRemoval] {
    guard case .account(let account) = try vault.state(),
      !account.mailboxes.isEmpty || account.pendingDevice
    else {
      vault.removalsUnread = false
      return []
    }
    // `readPendingRemovals` reads those.
    guard !account.pendingDevice else { return [] }
    do {
      let removals = try await deliveries(of: account.account).removals()
      vault.unfinishedRemovals = removals
      vault.removalsUnread = false
      return removals
    } catch {
      vault.removalsUnread = true
      throw error
    }
  }

  /// The confirmed removals of a Pending Device. Call it inside a command.
  private func readPendingRemovals() async throws -> [ConfirmedRemoval] {
    do {
      vault.unfinishedRemovals = try await vault.pendingRemovals()
      vault.removalsUnread = false
    } catch {
      vault.removalsUnread = true
      // A damaged record never opens again, so what this launch knows is all there is.
      guard case DraftFailure.invalid = error else { throw error }
    }
    return vault.unfinishedRemovals
  }

  /// A Pending Device finishes its own here too, because another device can admit it at any time,
  /// which opens the mailboxes that are still saved.
  private func finish(_ removals: [ConfirmedRemoval]) async throws {
    guard case .account(let account) = try vault.state() else { return }
    let pending = account.pendingDevice
    let named =
      pending
      ? try await readPendingRemovals()
      : removals.filter { account.mailboxes.contains(where: $0.names) }
    var failure: (any Error)?
    for removal in named {
      do {
        try await vault.removeMailbox(removal.connection, pending: pending)
        vault.unfinishedRemovals.removeAll { $0 == removal }
      } catch {
        if Self.endsAccess(error) { throw error }
        failure = error
      }
    }
    if let failure { throw failure }
  }

  /// One that fails stays confirmed. Settings tells of it and offers to try again.
  private func finishIfPossible(_ removals: [ConfirmedRemoval]) async throws {
    do { try await finish(removals) } catch { if Self.endsAccess(error) { throw error } }
  }

  /// Whether the server answered that this device or its account is gone, which purges it.
  private static func endsAccess(_ error: any Error) -> Bool {
    [.revoked, .deleted].contains(error as? SessionFailure)
  }

  /// Tries the rest of a confirmed removal again. Publishing it needs a current Product Sign-In,
  /// which Apple renews only with a prompt.
  public func finishRemoval(for account: MailboxScope.Account) async throws -> SessionState {
    func finish() async throws -> SessionState {
      try await synchronize(.refresh, for: account, interrupting: true)
    }
    do { return try await finish() } catch SessionFailure.staleAuthentication {
      // The server can answer that this device or its account is gone.
      let renewed = try await renewSignIn(for: account)
      guard case .account = renewed else { return renewed }
      return try await finish()
    }
  }

  /// Forgets the confirmed removals that ended.
  private func settleRemovals() async {
    guard case .account(let account) = try? vault.state(), !account.pendingDevice else { return }
    func connected(_ removal: ConfirmedRemoval) -> Bool {
      account.mailboxes.contains(where: removal.names)
    }
    vault.unfinishedRemovals.removeAll { !connected($0) }
    _ = try? await interruptingProviders {
      try await deliveries(of: account.account).update {
        try $0.setRemovals($0.removals.filter(connected))
      }
    }
  }

  /// Takes back the confirmation of a removal that failed. False when storage may still hold it,
  /// because a later restoration then removes the mailbox.
  private func withdraw(_ removal: ConfirmedRemoval, for account: MailboxScope.Account) async
    -> Bool
  {
    guard let deliveries = try? deliveries(of: account) else { return false }
    return await interruptingProviders {
      _ = try? await deliveries.update {
        try $0.setRemovals($0.removals.filter { $0 != removal })
      }
      // Also when the write was refused, as what it was to delete may never have been saved.
      return (try? await deliveries.removals().contains(removal)) == false
    }
  }

  /// Removes a mailbox from this device, then from the account's other devices. Its Drafts stay.
  /// Offline, the other devices learn of it at a later synchronization. Throws
  /// `DraftFailure.stale` when the person must be asked again, because its Outbox messages are not
  /// the `reviewed` ones or it was connected again since, and `SessionFailure.invalidIdentity` when
  /// it cannot tell whether the mailbox is or stays connected. After any other failure it does.
  public func removeMailbox(
    _ connection: MailboxScope.Connection.ID, discarding reviewed: UnsentMail,
    for account: MailboxScope.Account
  ) async throws -> SessionState {
    do {
      let state = try await discardAndRemove(connection, reviewed, for: account)
      await settleRemovals()
      return state
    } catch {
      // The discard can be saved without its reply.
      outbox?.forgetDiscarded(of: connection)
      guard let mailbox = try? connected(connection, for: account) else {
        // While the registration cannot be read, the confirmation may be saved. Settling forgets it
        // when the mailbox is gone.
        vault.unfinishedRemovals.append(.init(connection: connection, epoch: reviewed.epoch))
        await settleRemovals()
        throw SessionFailure.invalidIdentity
      }
      if error as? DraftFailure == .stale {
        await settleRemovals()
        throw error
      }
      let removal = ConfirmedRemoval(connection: connection, epoch: mailbox.epoch)
      let withdrawn = await withdraw(removal, for: account)
      vault.unfinishedRemovals.removeAll { $0 == removal }
      if !withdrawn { vault.unfinishedRemovals.append(removal) }
      // A restoration may have finished it meanwhile.
      guard withdrawn, (try? connected(connection, for: account)) != nil else {
        throw SessionFailure.invalidIdentity
      }
      throw error
    }
  }

  private func discardAndRemove(
    _ connection: MailboxScope.Connection.ID, _ reviewed: UnsentMail,
    for account: MailboxScope.Account
  ) async throws -> SessionState {
    // A device that another one removed ends here, before its messages or its access are used.
    let current = try await perform(interrupting: true) { $0 }
    guard case .account = current else { return current }
    // Before the removal, so an interruption leaves a mailbox to remove again and not messages
    // without one. The same write confirms the removal, so no window can send meanwhile and the
    // next restoration finishes what was interrupted. It needs the installation gate, which the
    // command below holds.
    let outbox = try self.outbox { try DraftRepository(vault.drafts(account: account)) }
    outbox.live.reopen = { [vault, keepAssets = outbox.repository.keepingAssets] in
      let opened = try DraftRepository(vault.drafts(account: account))
      keepAssets(opened)
      return opened
    }
    _ = try await interruptingProviders {
      try await outbox.repository.update {
        // Another device's removal may have arrived while the person was asked. Settings then offers
        // no second attempt, so what they reviewed goes now and the rest stays.
        let mailbox = try connected(connection, for: account)
        if let mailbox {
          guard mailbox.epoch == reviewed.epoch,
            try $0.unsent(of: connection, known: outbox.known) == reviewed.messages
          else { throw DraftFailure.stale }
        }
        try $0.discardDeliveries(of: connection, reviewed.messages, known: outbox.known)
        // Before the write, as a request could start before its completion is known here.
        outbox.stopSubmitting(from: connection)
        if let mailbox {
          let others = try $0.removals.filter { $0.connection != connection }
          try $0.setRemovals(others + [.init(connection: connection, epoch: mailbox.epoch)])
        }
      }
    }
    outbox.forgetDiscarded(of: connection)
    await outbox.cleanPrepared(of: connection)
    return try await perform(interrupting: true) { _ in
      guard let mailbox = try connected(connection, for: account) else { return try vault.state() }
      guard mailbox.epoch == reviewed.epoch else { throw DraftFailure.stale }
      do { try await vault.removeMailbox(connection, pending: false) } catch {
        // The removal can be saved before a later step fails. Restoration finishes that step.
        guard !Self.endsAccess(error), try connected(connection, for: account) == nil else {
          throw error
        }
      }
      do { return try await synchronizeIfAvailable() } catch let failure as SessionFailure
        where [.locked, .cancelled].contains(failure)
      { return try vault.state() }
    }
  }

  public func signOut() async throws -> SessionState {
    let confirmed: Result<[ConfirmedRemoval], any Error>
    do { confirmed = .success(try await readRemovals()) } catch DraftFailure.invalid {
      // A damaged record never opens again, and the purge below is what deletes it.
      confirmed = .success(vault.unfinishedRemovals)
    } catch { confirmed = .failure(error) }
    return try await perform(removing: .signOut) { state in
      if case .signedOut = state { return state }
      if case .interrupted = state { return try await purge(.signOut) }
      // Only now, as a removed device ends above whether or not they can be read.
      let confirmed = try confirmed.get()
      let identity = try vault.removalIdentity()
      if case .account = state, identity.pending {
        // The purge deletes the only record of it, which only a Trusted Device can publish.
        try await finish(confirmed)
        guard try !vault.removalIdentity().unpublished else {
          throw SessionFailure.removalUnpublished
        }
      }
      if identity.provider == .google {
        try await vault.renewGoogle()
      } else if try await !vault.authenticate(.apple, hint: false) {
        throw SessionFailure.invalidIdentity
      }
      if case .account = state, !identity.pending {
        // The purge deletes the only record of a removal that the other devices do not know of.
        try await finish(confirmed)
        if case .account(let account) = try vault.state(), account.mailboxRemovalPending {
          try await SyncCoordinator(vault: vault).synchronize(.refresh)
          // It also returns when another device's change won, or this version cannot read the record.
          guard try vault.localMailboxes().removals.isEmpty else {
            throw SessionFailure.unavailable
          }
        }
        try await vault.prepareSignOut()
      }
      try await vault.beginRemoval(.signOut)
      try await vault.unregister()
      return try await purge(.signOut)
    }
  }

  public func deleteAccount() async throws -> SessionState {
    try await perform(removing: .deletion) { state in
      let identity = try vault.removalIdentity()
      let provider = identity.appleLinked ? ProductProvider.apple : identity.provider
      let matches = try await vault.authenticate(provider, hint: provider == .google)
      guard matches || provider != identity.provider else { throw SessionFailure.invalidIdentity }
      let retry = state == .removing(.deletion, acknowledged: false)
      if identity.pending && !retry { try await vault.renewMissingProof() }
      try await vault.beginRemoval(.deletion)
      do {
        try await vault.deleteAccount()
      } catch let failure as SessionFailure {
        switch failure {
        case .staleAuthentication, .removalRefused, .appleRequired, .deletionAborted:
          // Refusing this attempt says nothing about a lost earlier reply. Only an
          // explicit abort settles both.
          let kept = !retry || failure == .deletionAborted
          try vault.refusedDeletion(kept: kept, needsApple: failure == .appleRequired)
          throw kept ? failure : SessionFailure.unavailable
        default: throw failure
        }
      }
      return try await purge(.deletion)
    }
  }
}

extension SessionCoordinator {
  public enum SyncCommand {
    case refresh
    case recover(String)
    case confirmBackup(String)
    // Shows a new key that replaces nothing until the person confirms it, or the submitted
    // key of a replacement that is still unanswered, which has no revision.
    case prepareRecoveryKey(present: @MainActor (_ key: String, _ revision: Double?) -> Void)
    // Publishes a new key only over the revision it was prepared at. Without one it only
    // finishes the submitted replacement.
    case replaceRecoveryKey(String, confirmedBy: String, preparedAt: Double?)
    case approve(request: String, code: String)
    case decline(request: String)
    case revoke(device: String)
    case confirmRevocation(String, proposal: String, settled: @MainActor (Bool) -> Void = { _ in })
    case cancelRevocation(proposal: String)
    case move(MailboxScope.Connection, from: String, to: String)
    case signature(MailboxScope, address: String, body: [Draft.Block]?, replacing: Double?)
    case chooseSender(MailboxScope, address: String, replacing: String?)
  }

  public func devices(for account: MailboxScope.Account, renew: Bool = false) async throws -> (
    pending: [String], trusted: [TrustedDeviceSummary]
  ) {
    var devices: (pending: [String], trusted: [TrustedDeviceSummary])?
    _ = try await perform { state in
      guard case .account(let current) = state, current.account == account, !current.pendingDevice
      else { throw SessionFailure.invalidIdentity }
      if renew { try await renewSignIn(current.provider) }
      try vault.beginSync()
      devices = try await vault.roster()
      return state
    }
    guard let devices else { throw SessionFailure.unavailable }
    return devices
  }

  private func renewSignIn(_ provider: ProductProvider) async throws {
    guard try await vault.authenticate(provider, hint: provider == .google)
    else { throw SessionFailure.invalidIdentity }
    try await vault.establish(replacing: false)
  }

  /// Renews an expired Product Sign-In for work that runs outside a command, such as an alias code.
  public func renewSignIn(for account: MailboxScope.Account) async throws -> SessionState {
    try await perform { state in
      guard case .account(let current) = state, current.account == account, !current.pendingDevice
      else { throw SessionFailure.invalidIdentity }
      if current.provider == .google {
        try await reconfirm(.google)
      } else {
        try await renewSignIn(current.provider)
      }
      return try vault.state()
    }
  }

  public func synchronize(_ command: SyncCommand = .refresh, for account: MailboxScope.Account)
    async throws -> SessionState
  {
    try await synchronize(command, for: account, interrupting: false)
  }

  /// `interrupting` keeps the providers of other work from holding up a removal.
  private func synchronize(
    _ command: SyncCommand, for account: MailboxScope.Account, interrupting: Bool
  ) async throws -> SessionState {
    // Confirming opens no prompt, so it waits for a running mailbox request instead of failing.
    let waits = if case .confirmBackup = command { true } else { false }
    var confirmed = [ConfirmedRemoval]()
    if interrupting {
      confirmed = (try? await interruptingProviders { try await readRemovals() }) ?? []
    } else if case .refresh = command {
      confirmed = (try? await readRemovals()) ?? []
    }
    let synchronized = try await perform(queued: waits, interrupting: interrupting) { state in
      guard case .account(let current) = state, current.account == account else {
        throw SessionFailure.invalidIdentity
      }
      try await vault.retryCleanup()
      try await finishIfPossible(confirmed)
      switch command {
      case .prepareRecoveryKey, .revoke:
        guard !current.pendingDevice else { throw SessionFailure.unavailable }
        try await renewSignIn(current.provider)
        guard case .account(let active) = try vault.state(), active.account == account,
          !active.pendingDevice
        else { throw SessionFailure.invalidIdentity }
      case .replaceRecoveryKey(let key, let entry, _):
        guard vault.confirmsRecoveryKey(key, entry) else { throw SyncFailure.rejected }
      case .recover(let entry):
        guard vault.readsAsRecoveryKey(entry) else { throw SyncFailure.rejected }
        if current.provider == .apple {
          try await renewSignIn(.apple)
        } else {
          try await reconfirm(.google)
        }
      case .refresh where current.pendingDevice && current.provider == .google:
        try await reconfirm(.google)
      case .chooseSender(let scope, _, _), .signature(let scope, _, _, _):
        guard !current.pendingDevice, scope.account == account else {
          throw SessionFailure.invalidIdentity
        }
        if current.provider == .google { try await reconfirm(.google) }
      default: break
      }
      let sync = SyncCoordinator(vault: vault)
      do {
        // An expired code also expires its Pending Device credential.
        if case .refresh = command, current.pendingDevice, current.provider == .apple {
          try vault.beginSync()
          try await vault.establish(replacing: false)
        }
        try await sync.synchronize(command)
      } catch SessionFailure.staleAuthentication {
        switch command {
        case .confirmRevocation, .signature, .chooseSender, .replaceRecoveryKey: break
        case .refresh where current.pendingDevice && current.provider == .apple: break
        default: throw SessionFailure.staleAuthentication
        }
        try await renewSignIn(current.provider)
        try await sync.synchronize(command)
      }
      return try vault.state()
    }
    if !confirmed.isEmpty { await settleRemovals() }
    return synchronized
  }

  private func synchronizeIfAvailable() async throws -> SessionState {
    do {
      try await SyncCoordinator(vault: vault).synchronize(.refresh)
    } catch let failure as SessionFailure
      where [.deleted, .revoked, .locked, .cancelled].contains(failure)
    {
      throw failure
    } catch is CancellationError {
      throw SessionFailure.cancelled
    } catch {
      // Local mailbox access survives an unavailable sync. Explicit refresh reports the failure.
    }
    return try vault.state()
  }
}
