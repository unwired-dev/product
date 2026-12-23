#if os(macOS)
  import MailDomain
  import MailEngine
  import Observation

  /// The sending addresses of one account's mailboxes, which all its windows share.
  @Observable public final class MacSenders {
    private typealias ID = MailboxScope.Connection.ID

    private var identities: [MacIdentity]
    private let connections: [InboxConnection]
    private let outbox: OutboxProcessor?
    /// The verified aliases of each mailbox this runtime has read.
    private var aliases: [ID: [Draft.Sender]] = [:]
    /// These can also name withdrawn aliases. They match received mail, but cannot send.
    private var known: [ID: [Draft.Sender]] = [:]
    @ObservationIgnored private var reading: [ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var attempted: Set<ID> = []
    /// Runs after the addresses change, so open composers and Draft warnings follow.
    @ObservationIgnored public var changed: () -> Void = {}

    public init(
      connections: [InboxConnection], identities: [MacIdentity]? = nil,
      outbox: OutboxProcessor? = nil
    ) {
      self.connections = connections
      self.outbox = outbox
      self.identities =
        identities
        ?? connections.compactMap { connection in
          connection.id.map {
            MacIdentity(
              profile: $0.profile ?? "personal", id: $0.connection.id, address: connection.address)
          }
        }
    }

    /// Nil when the identities cannot be read. Only the defaults go then, because another
    /// device may have withdrawn them.
    public func update(_ next: [MacIdentity]?) {
      let next =
        next
        ?? identities.map {
          var identity = $0
          identity.chosen = nil
          return identity
        }
      guard next != identities else { return }
      identities = next
      changed()
    }

    private func primary(_ identity: MacIdentity) -> Draft.Sender {
      Draft.Sender(connection: identity.id, address: identity.address)
    }

    private func remembered(_ identity: MacIdentity) -> [Draft.Sender] {
      known[identity.id]
        ?? identity.previousAliases.map { Draft.Sender(connection: identity.id, address: $0) }
    }

    /// What From lists. Until a read succeeds, a mailbox lists the aliases this Mac
    /// remembers. The Outbox checks the alias again before each send.
    public func offered(in profile: String) -> [Draft.Sender] {
      identities.filter { $0.profile == profile && $0.available }.flatMap {
        [primary($0)] + (aliases[$0.id] ?? remembered($0))
      }
    }

    /// The Profile's own addresses in received mail, including ones that cannot send now.
    public func recognized(in profile: String) -> [Draft.Sender] {
      identities.filter { $0.profile == profile }.flatMap { identity in
        let own = [primary(identity)] + remembered(identity)
        let chosen = identity.chosen.map { Draft.Sender(connection: identity.id, address: $0) }
        return own + [chosen].compactMap(\.self).filter { !own.contains($0) }
      }
    }

    /// The default alias can still open a Draft while its mailbox has no worker.
    public func isAlias(_ sender: Draft.Sender) -> Bool {
      guard let identity = identities.first(where: { $0.id == sender.connection }),
        identity.address != sender.address
      else { return false }
      return identity.chosen == sender.address || remembered(identity).contains(sender)
    }

    /// The mailbox's own address, if it can send.
    func sender(of connection: MailboxScope.Connection.ID) -> Draft.Sender? {
      identities.first { $0.id == connection && $0.available }.map(primary)
    }

    /// The chosen default, even one that cannot send now, so no other address stands in for it.
    func defaultSender(in profile: String) -> Draft.Sender? {
      let own = identities.filter { $0.profile == profile }
      for identity in own {
        if let address = identity.chosen { return .init(connection: identity.id, address: address) }
      }
      return own.first(where: \.available).map(primary)
    }

    public func detail(_ sender: Draft.Sender, catalog: InterfaceCatalog) -> String {
      guard
        let connection = connections.first(where: { $0.id?.connection.id == sender.connection }),
        let identity = identities.first(where: { $0.id == sender.connection })
      else { return "" }
      return catalog.senderDetail(
        provider: catalog.text(
          connection.isICloud
            ? "imap.providers.icloud" : "mailProviders." + (connection.workers[0].provider)),
        alias: sender.address != identity.address,
        standard: sender == defaultSender(in: identity.profile))
    }

    /// Reads the aliases of one mailbox again, or of every mailbox, each at its own pace.
    public func refresh(_ scope: MailboxScope? = nil) async {
      let reads = connections.compactMap(\.id).filter { scope == nil || scope == $0 }
        .compactMap(read)
      for task in reads { await task.value }
    }

    /// Waits for the first read, so a reply does not leave from the wrong address.
    func loaded(_ scope: MailboxScope) async {
      if !attempted.contains(scope.connection.id) { await read(scope)?.value }
    }

    private func read(_ scope: MailboxScope) -> Task<Void, Never>? {
      let id = scope.connection.id
      guard let outbox, sender(of: id) != nil else { return nil }
      if let task = reading[id] { return task }
      let task = Task {
        var answer: (current: [Draft.Sender], known: [Draft.Sender])?
        do {
          answer = try await outbox.aliases(in: scope)
          attempted.insert(id)
        } catch {
          // An unverified mailbox is refused before any request, so the next reply can wait.
          if error as? DraftFailure != .stale { attempted.insert(id) }
        }
        reading[id] = nil
        // A failed read keeps the list.
        guard let answer else { return }
        let before = (aliases[id], known[id])
        aliases[id] = answer.current
        var seen = Set<String>()
        let earlier = identities.first { $0.id == id }.map(remembered) ?? []
        known[id] = (answer.current + answer.known + earlier).filter {
          seen.insert($0.address.lowercased()).inserted
        }
        if before != (aliases[id], known[id]) { changed() }
      }
      reading[id] = task
      return task
    }
  }
#endif
