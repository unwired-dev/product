import MailDomain

/// `gmail` or `graph` is what the provider sent, unless the body was already saved.
struct BodyAhead {
  let body: CachedBody
  var gmail: GmailReader.Received?
  var graph: GraphReader.Received?
  var saved = true
  /// Whether a reader has nothing to show yet: no text, invitation or files, or only a part of
  /// the text.
  var blank = false
}

extension MailboxWorker {
  /// Reads the text of one recent Inbox message, so that its row lists what its reader shows
  /// before anyone opens it. Shares the lane of `backfillStep`. False once no body is left to read
  /// until the next synchronization. Throws when the provider refuses the sign-in, or Microsoft
  /// asks to wait.
  package func prefetchStep() async throws -> Bool {
    guard bodiesDue != nil, imap == nil, mailbox is any WritableBodyStore else { return false }
    // A synchronization waits for the lane, and an open for the account's body reads. So the step
    // waits outside both, and again when another read took its turn meanwhile.
    while true {
      try await BodyReads.shared.turn(scope)
      do {
        return try await reads.background(scope.account.id) {
          let more = try await BodyReads.shared.loadAhead(self.scope, operation: self.prefetch)
          guard let more else { throw TurnTaken() }
          return more
        }
      } catch is TurnTaken {}
    }
  }

  private struct TurnTaken: Error {}

  // Works from the published mailbox. Reading the store asks Unwired's server about this device,
  // which must not learn of single messages.
  private func prefetch() async throws -> Bool {
    guard let instant = bodiesDue, reportedFailure != .authorizationRequired,
      let store = mailbox as? any WritableBodyStore, let published, !latest.cacheOnly
    else { return false }
    let unread = bodyAdmission(published, latest.revision, instant).recent.filter {
      // The preview of a message read before is saved with the mailbox.
      !keepsPreview($0) && readerPreview($0.id) == nil && opening[$0.id] == nil
        && failedBodies[$0.id, default: 0] < 3
    }
    // One message that cannot be read must not keep holding up the others.
    guard
      let next = unread.min(by: {
        (failedBodies[$0.id, default: 0], $1.receivedAt, $0.id)
          < (failedBodies[$1.id, default: 0], $0.receivedAt, $1.id)
      })
    else {
      waits.settle(scope, .bodies)
      await endPrefetch()
      return false
    }
    do {
      try await prefetch(next, at: instant, in: store)
      prefetched += 1
      // An open search or folder reads its mail again, and so asks Unwired's server, each time.
      if prefetched.isMultiple(of: 20) { publishPreviews() }
      return true
    } catch {
      savedTexts.forget(after: error)
      let failure = error as? MailboxFailure
      if case .gmailLimit = failure { waits.limited(scope, .bodies) }
      try Task.checkCancellation()
      if error is GraphReader.Throttled {
        await stop(.unavailable)
        await endPrefetch()
        throw MailboxFailure.unavailable
      }
      if [.unavailable, .invalidated].contains(failure) {
        failedBodies[next.id, default: 0] += 1
      }
      if failure == .authorizationRequired { await needsAuthorization() }
      await endPrefetch()
      if failure == .authorizationRequired { throw error }
      return false
    }
  }

  private func prefetch(
    _ message: InboxMessage, at instant: Int64, in store: any WritableBodyStore
  ) async throws {
    // Whoever opened it meanwhile reads all of it.
    guard opening[message.id] == nil else { return }
    let task = Task { try await readAhead(message, at: instant, in: store) }
    prefetching = (message.id, task)
    defer { prefetching = nil }
    let read = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    guard read.saved else { throw MailboxFailure.unavailable }
  }

  private func readAhead(
    _ message: InboxMessage, at instant: Int64, in store: any WritableBodyStore
  ) async throws -> BodyAhead {
    let copy = CachedBody.decode(
      try await (mailbox as? any MailExportSource)?.exportBody(id: message.id), id: message.id)
    let saved = copy.flatMap { graph == nil || $0.draft == false ? $0 : nil }
    var ahead: BodyAhead
    var whole = true
    if let saved {
      ahead = BodyAhead(body: saved)
    } else if let graph {
      guard GraphReader.valid(message.id) else { throw MailboxFailure.invalidated }
      let (body, read) = try await graph.text(message.id)
      ahead = BodyAhead(body: body, graph: read)
    } else {
      try checkGmailLimit(automatic: true)
      let (body, read, complete) = try await gmailRead { try await $0.text(message) }
      ahead = BodyAhead(body: body, gmail: read)
      whole = complete && (body.text != nil || body.html != nil || message.preview.isEmpty)
    }
    let body = ahead.body
    var (shown, complete) = try await body.presentation()
    let empty = shown.rich == nil && shown.plainText.isEmpty
    // Text over the size limit is not shown, but is not empty text.
    let omitted =
      [body.text, body.html].contains { ($0?.utf8.count ?? 0) > 256 * 1024 }
      || ["text/plain", "text/html"].contains { ahead.gmail?.0.omitsText($0) == true }
    whole = whole && !(empty && omitted)
    ahead.blank = !whole || empty && body.calendar == nil && body.files?.isEmpty != false
    guard whole else {
      ahead.saved = false
      return ahead
    }
    // Without its images, a message that shows nothing else falls back to its plain alternative.
    if shown.rich == nil, !complete {
      shown = try await body.presentation(placeholders: true).body
    }
    // An empty Microsoft body is not saved either, but takes the place of a draft's text.
    var kept = saved != nil || graph == nil && ahead.blank
    while !kept {
      try Task.checkCancellation()
      guard let published, !latest.cacheOnly else { return ahead }
      let admission = bodyAdmission(published, latest.revision, instant)
      guard admission.recent.contains(where: message.identifies) else { return ahead }
      do {
        kept = try await admission.save(
          body, whole: !ahead.blank, ahead: true, files: ahead.graph?.0.hasAttachments, in: store)
      } catch MailboxFailure.unavailable {
        ahead.saved = false
        return ahead
      }
      if !kept {
        // Another save came first. Without an answer or from another process, it is not published.
        let (base, state) = try await read()
        publish(state, revision: base.revision, cacheOnly: base.cacheOnly)
      }
    }
    try Task.checkCancellation()
    adoptPreview(shown, of: message, ahead: true)
    return ahead
  }

  private func bodyAdmission(_ state: InboxState, _ revision: Int, _ instant: Int64)
    -> BodyAdmission
  {
    // Microsoft's folders are read one after another, so a message that moves to Junk or Trash
    // meanwhile is listed there and still in the Inbox.
    let removed = Set(
      (state.views ?? []).filter { ["SPAM", "TRASH"].contains($0.label) }.flatMap { view in
        view.messages.filter { $0.inView(view.label) }.map(\.id)
      })
    // History can also learn that a message left the Inbox before its cached row goes.
    let inbox = state.graphHistory?.folders.first { $0.folder == "INBOX" }
    let changes = Dictionary(
      (inbox?.history.changes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    func left(_ row: InboxMessage) -> Bool {
      changes[row.id].map { $0.message == nil } ?? (row.left == true)
    }
    // Search and Categories hear of all the bodies together, at the end, but a search that starts
    // before then must not use the text that one replaced.
    return BodyAdmission(
      revision: .init(scope: scope, number: revision),
      inbox: state.projected.filter { !removed.contains($0.id) && !left($0) }, selected: instant,
      now: instant, changed: { [weak self] in await self?.savedAhead($0) })
  }

  private func savedAhead(_ id: String) {
    forgetText(of: id)
    savesAhead = true
  }

  /// A save, also one that failed, can have evicted a body that an open search lists. Whoever
  /// stops before `prefetchStep` is false calls this, as the next pass can come much later.
  func announceSavesAhead() {
    if savesAhead { bodiesChanged() }
  }

  private func endPrefetch() async {
    bodiesDue = nil
    guard prefetched > 0 else { return announceSavesAhead() }
    prefetched = 0
    // A failed save is made up for by the next commit, or from the saved bodies after a relaunch.
    try? await update { _ in }
    bodiesChanged()
    categorizeSoon()
  }
}
