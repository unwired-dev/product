import MailDomain

extension MailboxWorker {
  /// One mail server's answer to a search. It stays in memory, so mail outside every saved view
  /// keeps the last labels this device learned of it.
  struct Found: Sendable {
    typealias Shown = (message: InboxMessage, imap: IMAPState.Message?)

    private struct Match {
      var message: InboxMessage
      var place: String?
      // What this device had saved of the message when the labels above were read.
      var saved: GmailHistory.Change?
      var gone = false
    }
    private var matches = [Match]()
    // What this device had saved of an IMAP match counts only once it changes, as above.
    private var imap = [(match: IMAPState.Message, saved: IMAPState.Message?)]()
    private var folders = [IMAPState.Folder]()
    private var places = [String: String?]()
    /// Where the server's next page starts.
    enum Next: Sendable { case link(String), folders([IMAPReader.Unread]) }
    private(set) var next: Next?
    /// The links that led to the pages here.
    private(set) var links = Set<String>()
    private(set) var pages = 1
    /// The server ended the search without its last matches, or left a folder out.
    private(set) var cut: Bool
    /// Whether the server has more matches than it sent.
    var limited: Bool { next != nil || cut }
    /// The last commit this answer follows.
    var revision: MailboxRevision

    init(
      _ rows: [InboxMessage], saved state: InboxState, next: String?, cut: Bool,
      revision: MailboxRevision
    ) {
      let saved = state.saved(Set(rows.map(\.id)))
      matches = rows.map { .init(message: $0, place: state.place(of: $0), saved: saved[$0.id]) }
      self.next = next.map(Next.link)
      self.cut = cut
      self.revision = revision
    }

    init(
      imap rows: [IMAPState.Message], folders: [IMAPState.Folder], saved state: IMAPState,
      next: [IMAPReader.Unread], cut: Bool, revision: MailboxRevision
    ) {
      imap = rows.map { ($0, state.saved($0)) }
      self.folders = folders
      self.next = next.isEmpty ? nil : .folders(next)
      self.cut = cut
      self.revision = revision
    }

    /// Adds the server's next page. Mail that arrives between two pages can shift a match onto
    /// both.
    mutating func append(_ page: Found) {
      let known = Set(matches.map(\.message.id) + imap.map(\.match.id))
      matches += page.matches.filter { !known.contains($0.message.id) }
      imap += page.imap.filter { !known.contains($0.match.id) }
      folders = page.folders
      if case .link(let link) = next { links.insert(link) }
      next = page.next
      pages += 1
      cut = cut || page.cut
      if page.revision.number < revision.number { revision = page.revision }
    }

    /// A match stays bound to the place where the search first found it, in saved mail or in an
    /// earlier answer, also when an answer in between did not name it.
    mutating func keepPlaces(
      _ places: inout [String: String?], in view: MailboxProjection.Coverage?
    ) {
      for (match, _) in imap where places[match.id] == nil {
        places.updateValue(match.folder, forKey: match.id)
      }
      self.places = places
      for index in matches.indices {
        let match = matches[index]
        if let place = places[match.message.id] {
          matches[index].place = place
        } else {
          matches[index].place = view.map(match.message.place) ?? match.place
          places.updateValue(matches[index].place, forKey: match.message.id)
        }
      }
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
        // A move gives a message another ID.
        var places = places
        for move in current.relocations ?? [] {
          if let target = move.to, let place = places[move.from] { places[target] = place }
        }
        return imap.compactMap { entry in
          guard !current.lost(entry.match, known: entry.saved != nil) else { return nil }
          if !moved, let place = places[entry.match.id], place != entry.match.folder { return nil }
          return current.visible([entry.match]).first.map { ($0, entry.match) }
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
        if moved || message.stays(at: match.place, graph: state.isGraph) {
          shown.append((message, nil))
        }
      }
      return shown
    }
  }
}

extension IMAPState {
  fileprivate func saved(_ match: Message) -> Message? {
    cache(match.folder)?.messages.first { $0.id == match.id }
  }

  /// Whether the server no longer has the message there, and not just this device's window of it.
  fileprivate func lost(_ match: Message, known: Bool) -> Bool {
    guard let cache = cache(match.folder) else { return false }
    if cache.uidValidity > match.uidValidity { return true }
    if cache.departures?.contains(where: { $0.uid == match.uid }) == true { return true }
    // The window keeps the newest UIDs, so only its oldest can leave it and stay in the folder.
    return known && !cache.messages.contains { $0.id == match.id }
      && (cache.whole == true || cache.messages.contains { $0.uid < match.uid })
  }
}

extension InboxState {
  private var histories: [GmailHistory] {
    [history].compactMap(\.self) + (graphHistory?.folders ?? []).map(\.history)
  }

  /// The messages whose changes a search can still follow.
  var changed: Set<String> { Set(histories.flatMap(\.changes).map(\.id)) }

  /// What this device last saved of each message. One without a message has left the saved mail.
  fileprivate func saved(_ ids: Set<String>) -> [String: GmailHistory.Change] {
    var found = [String: GmailHistory.Change]()
    func add(_ change: GmailHistory.Change) {
      if ids.contains(change.id), found[change.id]?.message == nil { found[change.id] = change }
    }
    for message in messages + (views ?? []).flatMap(\.messages) {
      add(.init(id: message.id, message: message))
    }
    for history in histories {
      let last = Dictionary(history.changes.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
      last.values.forEach(add)
    }
    return found
  }

  fileprivate func place(of message: InboxMessage) -> String? { message.place(graph: isGraph) }
}

extension InboxMessage {
  fileprivate func place(graph: Bool) -> String? {
    graph ? labels.first : ["INBOX", "SPAM", "TRASH"].first(where: inView)
  }

  /// Whether a match is still in the place where the search found it.
  func stays(at place: String?, graph: Bool) -> Bool {
    graph
      ? self.place(graph: true) == place : place.map(inView) ?? (self.place(graph: false) == nil)
  }

  /// Where a search from this view finds the message. In a Gmail label's view that is the label.
  fileprivate func place(in view: MailboxProjection.Coverage) -> String? {
    let label = view.graph ? nil : view.folders.first(where: inView)
    return label ?? place(graph: view.graph)
  }
}

extension MailboxWorker.Row {
  func place(in view: MailboxProjection.Coverage) -> String? {
    imap?.folder ?? message.place(in: view)
  }
}
