import MailDomain

extension MailboxWorker {
  /// One mail server's answer to a search. It stays in memory, so mail outside every saved view
  /// keeps the last labels this device learned of it.
  struct Found: Sendable {
    typealias Shown = (message: InboxMessage, imap: IMAPState.Message?)

    private struct Match {
      var message: InboxMessage
      let place: String?
      // What this device had saved of the message when the labels above were read.
      var saved: GmailHistory.Change?
      var gone = false
    }
    private var matches = [Match]()
    // What this device had saved of an IMAP match counts only once it changes, as above.
    private var imap = [(match: IMAPState.Message, saved: IMAPState.Message?)]()
    private var folders = [IMAPState.Folder]()
    let limited: Bool
    let revision: MailboxRevision

    init(
      _ rows: [InboxMessage], saved state: InboxState, limited: Bool, revision: MailboxRevision
    ) {
      let saved = state.saved(Set(rows.map(\.id)))
      matches = rows.map { .init(message: $0, place: state.place(of: $0), saved: saved[$0.id]) }
      self.limited = limited
      self.revision = revision
    }

    init(
      imap rows: [IMAPState.Message], folders: [IMAPState.Folder], saved state: IMAPState,
      limited: Bool, revision: MailboxRevision
    ) {
      imap = rows.map { ($0, state.saved($0)) }
      self.folders = folders
      self.limited = limited
      self.revision = revision
    }

    /// The matches with this device's own changes. Without `moved`, a match that has left the
    /// place where the search found it is not shown until it returns.
    mutating func rows(in state: InboxState, moved: Bool = true) -> [Shown] {
      if var current = state.imap {
        // Project this search with its own LIST, retaining the saved queue and relocations.
        current.folders = folders
        for index in imap.indices {
          if let saved = current.saved(imap[index].match), saved != imap[index].saved {
            imap[index] = (saved, saved)
          }
        }
        return imap.compactMap { entry in
          current.visible([entry.match]).first.map { ($0, entry.match) }
        }
      }
      let saved = state.saved(Set(matches.map(\.message.id)))
      var shown = [Shown]()
      for index in matches.indices {
        // Saved history can be folded away later, so its last word is kept here.
        if let change = saved[matches[index].message.id], change != matches[index].saved {
          matches[index].saved = change
          matches[index].gone = change.message == nil
          if let message = change.message { matches[index].message = message }
        }
        let match = matches[index]
        guard !match.gone, !state.moving(match.message.id) else { continue }
        let message = state.project(match.message)
        if moved || state.place(of: message) == match.place { shown.append((message, nil)) }
      }
      return shown
    }
  }
}

extension IMAPState {
  fileprivate func saved(_ match: Message) -> Message? {
    cache(match.folder)?.messages.first { $0.id == match.id }
  }
}

extension InboxState {
  /// What this device last saved of each message. One without a message has left the saved mail.
  fileprivate func saved(_ ids: Set<String>) -> [String: GmailHistory.Change] {
    var found = [String: GmailHistory.Change]()
    func add(_ change: GmailHistory.Change) {
      if ids.contains(change.id), found[change.id]?.message == nil { found[change.id] = change }
    }
    for message in messages + (views ?? []).flatMap(\.messages) {
      add(.init(id: message.id, message: message))
    }
    for history in [history].compactMap(\.self) + (graphHistory?.folders ?? []).map(\.history) {
      let last = Dictionary(history.changes.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
      last.values.forEach(add)
    }
    return found
  }

  fileprivate func place(of message: InboxMessage) -> String? {
    isGraph ? message.labels.first : ["INBOX", "SPAM", "TRASH"].first(where: message.inView)
  }
}
