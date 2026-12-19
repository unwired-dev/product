#if os(macOS)
  import Foundation
  import MailDomain
  import PrivateInbox

  public struct MacIdentity {
    public let profile, address: String
    public let id: MailboxScope.Connection.ID
    public let available, chosen: Bool

    public init(
      profile: String, id: MailboxScope.Connection.ID, address: String, available: Bool,
      chosen: Bool
    ) {
      self.profile = profile
      self.id = id
      self.address = address
      self.available = available
      self.chosen = chosen
    }
  }

  extension AppleSession {
    public func macWindows(account: MailboxScope.Account) throws -> (
      places: MacWindowPlaces, identities: [MacIdentity], address: (MailboxScope) throws -> String
    ) {
      let access = try read { try vault.drafts(account: account.id) }
      let identities = try access.sendingIdentities().map {
        MacIdentity(
          profile: $0.profile, id: try Self.connection($0.id), address: $0.address,
          available: $0.available,
          chosen: $0.chosen)
      }
      return (
        MacWindowPlaces(open: access.windowPlaces, commit: access.saveWindowPlaces), identities,
        { scope in
          guard scope.account == account,
            try access.profile(scope.connection.id.rawValue) == scope.profile
          else { throw MailboxFailure.invalidated }
          return try access.receivingAddress(
            connection: scope.connection.id.rawValue,
            generation: scope.generation, epoch: scope.connection.epoch)
        }
      )
    }
  }

  /// Keep the maintained profile-windows document readable on rollback.
  @MainActor public struct MacWindowPlaces {
    let open: () throws -> (revision: Int, document: String?)
    let commit: (String, Int) throws -> Void

    private func read() throws -> (Int, [[String: Any]]) {
      let (revision, document) = try open()
      guard let document else { return (revision, []) }
      guard
        let root = try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any],
        let places = root["places"] as? [Any]
      else { throw MailboxFailure.invalidated }
      return (revision, places.compactMap { $0 as? [String: Any] })
    }

    public func place(token: String) throws -> Data? {
      guard !token.isEmpty,
        let row = try read().1.first(where: { $0["window"] as? String == token }),
        let place = row["place"] as? [String: Any]
      else { return nil }
      return try JSONSerialization.data(withJSONObject: place)
    }

    public func savePlace(_ data: Data, token: String) throws {
      guard !token.isEmpty,
        let place = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let profile = place["profile"] as? String, !profile.isEmpty, place["view"] is [String: Any]
      else { throw MailboxFailure.invalidated }
      let (revision, places) = try read()
      let earlier = places.first { $0["window"] as? String == token }
      if let old = earlier?["place"] as? NSDictionary, old.isEqual(to: place) { return }
      var updated = places.filter { $0["window"] as? String != token }
      updated.append(["window": token, "place": place])
      let encoded = try JSONSerialization.data(withJSONObject: ["places": Array(updated.suffix(32))]
      )
      try commit(String(decoding: encoded, as: UTF8.self), revision)
    }
  }
#endif
