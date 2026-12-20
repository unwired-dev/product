import Foundation
import MailDomain

extension MailboxProjection.Coverage {
  // History progress describes the provider pass. The scrollable pass can be older
  // during replacement. A query may cover less than the provider has downloaded.
  mutating func measure(_ state: InboxState) {
    var covered = true
    if let current = state.imap {
      (downloaded, total, complete) = current.progress
      for folder in folders {
        guard let pass = current.pass(folder) else { covered = false; continue }
        pages = max(pages, pass.segments.count)
      }
    } else if let history = state.graphHistory {
      (downloaded, total, complete) = history.progress(limited: state.labelsLimited == true)
      let selected = history.folders.filter { folders.contains($0.folder) }
      covered = selected.count == folders.count
      pages = selected.map { $0.history.displayed.segments.count }.max() ?? 0
    } else if let history = state.history {
      downloaded = history.current.segments.reduce(0) { $0 + $1.count }
      total = history.total
      complete = history.current.complete == true
      covered = !folders.contains("SPAM") && !folders.contains("TRASH")
      if covered || folders.contains("ALL_MAIL") { pages = history.displayed.segments.count }
    }
    downloading =
      !complete && (state.history != nil || state.graphHistory != nil || state.imap?.history != nil)
    complete =
      complete && covered && !folders.isEmpty && !dropped && failedFolders.isEmpty
      && state.labelsLimited != true
  }
}

extension IMAPState {
  func pass(_ folder: String) -> History? {
    guard let pass = history?.first(where: { $0.folder.utf8.elementsEqual(folder.utf8) }),
      cache(folder).map({ $0.uidValidity == pass.uidValidity }) != false
    else { return nil }
    return pass
  }
}

extension MailboxWorker {
  // Search and paging can hide siblings. Resolve them from the same saved
  // folders as Pins, but group IMAP by conversation rather than by individual UID.
  func spamTargets(_ selection: [MailboxProjection.Row], in inbox: Inbox) async throws -> [Row] {
    for row in selection { try validate(row.source, in: inbox) }
    let threads = Set(selection.map(\.id.thread.thread))
    let result = try await saved(.pins, in: inbox, query: nil, pins: threads, byConversation: true)
    let targets = result.rows.filter(result.canSpam)
    let ids = Set(targets.map(\.id))
    guard result.coverage.first?.failedFolders.isEmpty == true,
      selection.allSatisfy({ ids.contains($0.id) })
    else { throw MailboxFailure.invalidated }
    for row in selection { try validate(row.source, in: inbox) }
    return targets.map(\.source)
  }

  /// One revision for the requested windows, history, overlays and saved bodies.
  func saved(
    _ view: MailView, in inbox: Inbox, query: SavedQuery?, pins: Set<String>,
    pages: Int = 0, previous: MailboxProjection? = nil, byConversation: Bool = false,
    only match: ((InboxMessage) -> Bool)? = nil
  ) async throws
    -> MailboxProjection
  {
    let (base, state, initial) = try await savedState(view, in: inbox)
    var coverage = initial
    if coverage.dropped && query != nil { throw MailboxFailure.invalidated }
    let scan = query != nil || view == .pins
    coverage.revision = base.revision.number
    coverage.revealed = scan ? coverage.pages : min(coverage.pages, pages)
    let candidates = try await savedRows(
      state, window: inbox.id, allFolders: view == .pins,
      scan: scan, previous: previous, coverage: &coverage)
    var result = MailboxProjection()
    for row in candidates.values {
      let message = row.message
      if let match {
        guard match(message) else { continue }
      } else if view == .pins {
        let key = (byConversation ? message.thread?.rawValue : nil) ?? row.pinKey
        guard pins.contains(key), !message.isDraft else { continue }
      }
      var available: Bool?
      if let query {
        try Task.checkCancellation()
        guard query.selects(.init(row, scope: scope, profile: owner.profile)) else { continue }
        var body: String?
        do {
          body = try await cachedBody(message.id, readOnly: true)?.searchable
          available = body != nil
          coverage.checkedBodies += 1
          if body != nil { coverage.savedBodies += 1 }
        } catch let error as MailboxFailure where error != .unavailable {
          throw error
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          coverage.bodyFailure = true
        }
        guard query.matches(message, body: body) else { continue }
      }
      var entry = MailboxProjection.Row(
        row, scope: scope, profile: owner.profile, savedBody: available)
      if query?.unreadOnly == true || match != nil {
        entry.readerRevision = row.searchRevision
      }
      result.rows.append(entry)
    }
    if scan || coverage.revealed > 0 { try await validateScan(base) }
    if !coverage.failedFolders.isEmpty { coverage.complete = false }
    result.coverage = [coverage]
    return result
  }

  /// The saved message with this ID, or the newest saved message of this Thread, in any folder.
  func located(_ id: String, thread: Bool, in inbox: Inbox) async throws -> MailboxProjection.Row? {
    // A move made here gives an IMAP message a new UID in its new folder, and a new Thread when
    // the message had only its UID to name its Thread.
    var ids: Set = [id]
    for relocation in published?.imap?.relocations ?? [] where ids.contains(relocation.from) {
      if let target = relocation.to { ids.insert(target) }
    }
    let found = try await saved(.pins, in: inbox, query: nil, pins: []) {
      thread ? ids.contains($0.thread?.rawValue ?? $0.id) && !$0.isDraft : ids.contains($0.id)
    }
    return found.rows.min(by: MailboxProjection.Row.newer)
  }

  func savedRows(
    _ state: InboxState, window: UUID, allFolders: Bool, scan: Bool,
    previous: MailboxProjection?, coverage: inout MailboxProjection.Coverage
  ) async throws -> [String: Row] {
    let folders = coverage.folders
    var candidates = [String: Row]()
    var start = 0
    if !scan, let previous, let prior = previous.coverage.first,
      prior.revision == coverage.revision,
      prior.revealed > 0, prior.cacheOnly == coverage.cacheOnly, prior.folders == folders,
      prior.failedFolders.isEmpty
    {
      start = min(prior.revealed, coverage.revealed)
      for row in previous.rows { candidates[row.message.id] = row.source }
    }
    let store = mailbox as? any GmailHistoryStore
    if let current = state.imap {
      for folder in folders {
        let cache = current.cache(folder)
        var saved = [String: IMAPState.Message]()
        if let pass = current.pass(folder) {
          for index in pass.segments.indices.prefix(coverage.revealed).dropFirst(start) {
            try Task.checkCancellation()
            do {
              guard let store else { throw MailboxFailure.unavailable }
              for row in try await pass.page(index, from: store) { saved[row.id] = row }
            } catch MailboxFailure.unavailable, is DecodingError {
              coverage.failedFolders.insert(folder)
            }
          }
        }
        for row in cache?.messages ?? [] { saved[row.id] = row }
        for original in saved.values {
          guard let row = current.visible([original]).first else { continue }
          candidates[row.id] = Row(
            window: window, message: row, imap: original, folder: folder,
            searchRevision: coverage.revision)
        }
      }
    } else {
      func include(_ message: InboxMessage, folder: String?) {
        guard message.left != true, !state.moving(message.id),
          allFolders || folders.contains(where: message.inView)
        else {
          return
        }
        candidates[message.id] = Row(
          window: window, message: message, folder: folder,
          searchRevision: coverage.revision)
      }
      var changed = [String: [String: GmailHistory.Change]]()
      if scan || coverage.revealed > 0 {
        var histories: [(GmailHistory, String?)] = []
        if let history = state.history { histories.append((history, nil)) }
        for pass in state.graphHistory?.folders ?? [] where folders.contains(pass.folder) {
          histories.append((pass.history, pass.folder))
        }
        for (history, folder) in histories {
          var saved = [String: InboxMessage]()
          let key = folder ?? "ALL_MAIL"
          if scan {
            // Search both passes and out-of-page changes before they are scrollable.
            for segment in (history.previous?.segments ?? []) + history.current.segments {
              try Task.checkCancellation()
              do {
                guard let store else { throw MailboxFailure.unavailable }
                for row in try await segment.read(from: store) { saved[row.id] = row }
              } catch MailboxFailure.unavailable, is DecodingError {
                coverage.failedFolders.insert(key)
              }
            }
            for change in history.changes { saved[change.id] = change.message }
          } else {
            for index in history.displayed.segments.indices.prefix(coverage.revealed).dropFirst(
              start)
            {
              try Task.checkCancellation()
              do {
                guard let store else { throw MailboxFailure.unavailable }
                for (row, _) in try await history.page(
                  index, from: store, includingNewerChanges: true)
                {
                  saved[row.id] = row
                }
              } catch MailboxFailure.unavailable, is DecodingError {
                coverage.failedFolders.insert(key)
              }
            }
          }
          changed[key] = Dictionary(
            history.changes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
          for row in saved.values { include(state.project(row), folder: folder) }
        }
      }
      // A folder delta may reach the history before its cached window.
      func includeCached(_ rows: [InboxMessage], folder: String) {
        // Gmail records a move to Spam or Trash as a departure from All Mail.
        let key = state.isGraph || folder == "TRASH" || folder == "SPAM" ? folder : "ALL_MAIL"
        let overlaid = changed[key]
        for row in rows {
          if let change = overlaid?[row.id] {
            if let updated = change.message { include(state.project(updated), folder: folder) }
          } else {
            include(row, folder: folder)
          }
        }
      }
      for saved in state.views ?? [] where !state.isGraph || folders.contains(saved.label) {
        includeCached(saved.messages.map(state.project), folder: saved.label)
      }
      includeCached(state.projected, folder: "INBOX")
    }
    return candidates
  }
}
