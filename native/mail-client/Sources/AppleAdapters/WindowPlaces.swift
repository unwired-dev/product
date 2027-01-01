import Foundation
import MailDomain
import PrivateInbox

/// Keep the maintained profile-windows document readable on rollback.
enum PlaceDocument {
  private static func rows(_ document: String?) throws -> [[String: Any]] {
    guard let document else { return [] }
    guard
      let root = try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any],
      let places = root["places"] as? [Any]
    else { throw MailboxFailure.invalidated }
    return places.compactMap { $0 as? [String: Any] }
  }

  static func place(window: String, in document: String?) throws -> Data? {
    guard !window.isEmpty,
      let row = try rows(document).first(where: { $0["window"] as? String == window }),
      let place = row["place"] as? [String: Any]
    else { return nil }
    return try JSONSerialization.data(withJSONObject: place)
  }

  /// Nil when the window's place is saved already.
  static func saving(_ data: Data, window: String, in document: String?) throws -> String? {
    guard !window.isEmpty,
      let place = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let profile = place["profile"] as? String, !profile.isEmpty, place["view"] is [String: Any]
    else { throw MailboxFailure.invalidated }
    let places = try rows(document)
    let earlier = places.first { $0["window"] as? String == window }
    if let old = earlier?["place"] as? NSDictionary, old.isEqual(to: place) { return nil }
    var updated = places.filter { $0["window"] as? String != window }
    updated.append(["window": window, "place": place])
    let encoded = try JSONSerialization.data(withJSONObject: ["places": Array(updated.suffix(32))])
    return String(decoding: encoded, as: UTF8.self)
  }
}

#if os(iOS)
  extension AppleSession {
    public func windowPlaces(account: MailboxScope.Account) throws -> some PlaceOperations {
      let access = try read { try vault.drafts(account: account.id) }
      return WindowPlaces(open: access.windowPlaces, edit: access.editWindowPlaces)
    }
  }

  private struct WindowPlaces: PlaceOperations {
    let open: () throws -> (revision: Int, document: String?)
    let edit: (@escaping @Sendable (String?) throws -> String?) async throws -> Void

    func place(window: String) throws -> Data? {
      try PlaceDocument.place(window: window, in: open().document)
    }

    func save(_ place: Data, window: String) async throws {
      try await edit { try PlaceDocument.saving(place, window: window, in: $0) }
    }
  }

  #if DEBUG
    /// The synthetic Inbox has no registration. Its places use the real vault.
    @MainActor public func pilotPlaces(account: String) throws -> some PlaceOperations {
      let store = try PilotDraftStore(owner: account)
      return WindowPlaces(open: store.windowPlaces, edit: store.editWindowPlaces)
    }
  #endif
#endif
