#if os(macOS)
  import Foundation
  import MailDomain
  import PrivateInbox

  extension AppleSession {
    public func macWindows(account: MailboxScope.Account) throws -> (
      places: MacWindowPlaces, identities: [MacIdentity], address: (MailboxScope) throws -> String
    ) {
      let access = try read { try vault.drafts(account: account.id) }
      let identities = try access.sendingIdentities().map {
        MacIdentity(
          profile: $0.profile, id: try Self.connection($0.id), address: $0.address,
          available: $0.available, chosen: $0.chosen, previousAliases: $0.previousAliases)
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

  @MainActor public struct MacWindowPlaces {
    let open: () throws -> (revision: Int, document: String?)
    let commit: (String, Int) throws -> Void

    public func place(token: String) throws -> Data? {
      try PlaceDocument.place(window: token, in: open().document)
    }

    public func savePlace(_ data: Data, token: String) throws {
      let (revision, document) = try open()
      guard let updated = try PlaceDocument.saving(data, window: token, in: document) else {
        return
      }
      try commit(updated, revision)
    }
  }
#endif
