import Foundation
import MailDomain

extension MailboxWorker {
  /// One revision for the requested windows, history, overlays and saved bodies.
  func saved(_ view: MailView, in inbox: Inbox, query: SavedQuery?, pins: Set<String>) async throws
    -> MailboxProjection
  {
    let (base, state, initial) = try await savedState(view, in: inbox)
    var coverage = initial
    let folders = coverage.folders
    if coverage.dropped && query != nil { throw MailboxFailure.invalidated }
    let scan = query != nil || view == .pins
    var candidates = [String: Row]()
    let store = mailbox as? any GmailHistoryStore
    if let current = state.imap {
      let progress = current.progress
      (coverage.downloaded, coverage.total, coverage.complete) = progress
      for folder in folders {
        let cache = current.cache(folder)
        var saved = [String: IMAPState.Message]()
        if scan, let pass = current.history?.first(where: { $0.folder.utf8.elementsEqual(folder.utf8) }),
          cache == nil || pass.uidValidity == cache?.uidValidity {
          for index in pass.segments.indices {
            try Task.checkCancellation()
            do {
              guard let store else { throw MailboxFailure.unavailable }
              for row in try await pass.page(index, from: store) { saved[row.id] = row }
            } catch MailboxFailure.unavailable, is DecodingError { coverage.failedFolders.insert(folder) }
          }
        }
        for row in cache?.messages ?? [] { saved[row.id] = row }
        for original in saved.values {
          guard let row = current.visible([original]).first else { continue }
          candidates[row.id] = Row(window: inbox.id, message: row, imap: original, folder: folder,
            searchRevision: base.revision.number)
        }
      }
    } else {
      if let history = state.graphHistory {
        (coverage.downloaded, coverage.total, coverage.complete) = history.progress(limited: state.labelsLimited == true)
      } else if let history = state.history {
        coverage.downloaded = history.current.segments.reduce(0) { $0 + $1.count }
        coverage.total = history.total
        coverage.complete = history.current.complete == true
      }
      func include(_ message: InboxMessage, folder: String?) {
        guard message.left != true, view == .pins || folders.contains(where: message.inView) else { return }
        candidates[message.id] = Row(window: inbox.id, message: message, folder: folder,
          searchRevision: base.revision.number)
      }
      var changed = [String: Set<String>]()
      if scan {
        var histories: [(GmailHistory, String?)] = []
        if let history = state.history { histories.append((history, nil)) }
        for pass in state.graphHistory?.folders ?? [] where folders.contains(pass.folder) {
          histories.append((pass.history, pass.folder))
        }
        for (history, folder) in histories {
          // Search the replacement pass and out-of-page changes before they are scrollable.
          var saved = [String: InboxMessage]()
          for segment in (history.previous?.segments ?? []) + history.current.segments {
            try Task.checkCancellation()
            do {
              guard let store else { throw MailboxFailure.unavailable }
              for row in try await segment.read(from: store) { saved[row.id] = row }
            } catch MailboxFailure.unavailable, is DecodingError { coverage.failedFolders.insert(folder ?? "ALL_MAIL") }
          }
          changed[folder ?? "ALL_MAIL"] = Set(history.changes.map(\.id))
          for change in history.changes { saved[change.id] = change.message }
          for row in saved.values { include(state.project(row), folder: folder) }
        }
      }
      // A folder delta may reach the history before its cached window.
      func includeCached(_ rows: [InboxMessage], folder: String) {
        // Gmail records a move to Spam or Trash as a departure from All Mail.
        let key = state.isGraph || folder == "TRASH" || folder == "SPAM" ? folder : "ALL_MAIL"
        let overlaid = changed[key]
        for row in rows where overlaid?.contains(row.id) != true { include(row, folder: folder) }
      }
      for saved in state.views ?? [] where !state.isGraph || folders.contains(saved.label) {
        includeCached(saved.messages.map(state.project), folder: saved.label)
      }
      includeCached(state.projected, folder: "INBOX")
    }

    var result = MailboxProjection()
    for row in candidates.values {
      let message = row.message
      if view == .pins && (!pins.contains(row.pinKey) || message.draft == true || message.labels.contains("DRAFT")) {
        continue
      }
      var available: Bool?
      if let query {
        try Task.checkCancellation()
        guard query.selects(message) else { continue }
        var body: String?
        do {
          body = try await cachedBody(message.id, readOnly: true)?.searchable
          available = body != nil
          coverage.checkedBodies += 1
          if body != nil { coverage.savedBodies += 1 }
        } catch let error as MailboxFailure where error != .unavailable { throw error }
        catch { coverage.bodyFailure = true }
        guard query.matches(message, body: body) else { continue }
      }
      result.rows.append(.init(row, scope: scope, profile: owner.profile, savedBody: available))
    }
    if scan {
      let fresh = try await mailbox.read()
      guard fresh.revision == base.revision, fresh.cacheOnly == base.cacheOnly else { throw MailboxFailure.conflict }
    }
    if !coverage.failedFolders.isEmpty || folders.isEmpty || coverage.dropped || state.labelsLimited == true
      || state.isGraph && !Set(folders).isSubset(of: (state.graphHistory?.folders ?? []).map(\.folder))
      || graph == nil && imap == nil && (folders.contains("SPAM") || folders.contains("TRASH")) {
      coverage.complete = false
    }
    result.coverage = [coverage]
    return result
  }
}
