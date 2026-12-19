#if os(macOS)
  /// A mailbox of the account as a sender, with or without access on this Mac.
  public struct MacIdentity: Equatable, Sendable {
    public let profile, address: String
    public let id: MailboxScope.Connection.ID
    public let available: Bool
    /// The Profile's default address when it belongs to this mailbox: its own or an alias.
    public var chosen: String?
    /// Addresses this Mac has seen as aliases, including withdrawn ones.
    public let previousAliases: [String]

    public init(
      profile: String, id: MailboxScope.Connection.ID, address: String, available: Bool = true,
      chosen: String? = nil, previousAliases: [String] = []
    ) {
      self.profile = profile
      self.id = id
      self.address = address
      self.available = available
      self.chosen = chosen
      self.previousAliases = previousAliases
    }
  }
#endif
