import CryptoKit
import Foundation
import MailDomain

// Codable normally ignores unknown fields. Refuse an unsupported record rather than
// silently dropping a newer editor's content on the next save.
func decodeDraftValue<T: Codable>(_ type: T.Type, _ data: Data) throws -> T {
  do {
    let value = try JSONDecoder().decode(type, from: data)
    let original = try JSONSerialization.jsonObject(with: data) as? NSObject
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? NSObject
    guard original == encoded else { throw DraftFailure.invalid }
    return value
  } catch { throw DraftFailure.invalid }
}

struct RecordedText: Hashable {
  let id: Draft.ID
  let digest: Data
}

extension Draft {
  func sameContent(as other: Draft?) -> Bool {
    guard var other else { return false }
    other.updatedAt = updatedAt
    return self == other
  }

  /// Tells the same message without keeping it. Strings with the same characters are equal in Swift
  /// whatever their bytes, so it takes one form of them. It leaves out the sender, because unsaved
  /// text goes back to its Draft's saved one when its own is removed. It also leaves out what the
  /// composer changes around the same text: a shown Bcc field, an address that becomes a recipient,
  /// a recipient's name and the answer about an edited signature.
  var fingerprint: Data? {
    var same = self
    for field in Field.allCases {
      same.enter(same[entry: field], in: field, finish: true)
      same[keyPath: field.recipients] = same[keyPath: field.recipients].map {
        Recipient($0.address, name: nil)
      }
    }
    same.updatedAt = 0
    same.connection = .init(rawValue: "any") ?? connection
    same.from = ""
    if signatureEdit == .unedited { same.signature = nil }
    (same.copies, same.signatureEdit, same.signaturePending) = (nil, nil, nil)
    return same.digest
  }

  /// Tells the same message of this Draft without keeping it, also after a move to a conflict copy.
  var recordedText: RecordedText? {
    var same = self
    same.conflict = nil
    same.id = .init(rawValue: "any") ?? id
    return same.fingerprint.map { RecordedText(id: id, digest: $0) }
  }

  /// A relaunch has this text in a record of the other one. Only what `fingerprint` leaves out differs.
  func sameMessage(as other: Draft?) -> Bool {
    guard let other else { return false }
    return sameText(as: other)
      || recordedText.map { $0.digest == other.recordedText?.digest } == true
  }

  private var digest: Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let encoded = try? encoder.encode(self) else { return nil }
    let text = String(decoding: encoded, as: UTF8.self).precomposedStringWithCanonicalMapping
    return Data(SHA256.hash(data: Data(text.utf8)))
  }

  /// What tells an unsaved text that this stored Draft has. A signature that nobody edited is not text
  /// of its own, so the other one can have any signature, or have kept this one as its text.
  var fingerprints: [Data] {
    var (unsigned, signed) = (self, self)
    unsigned.signature = nil
    signed.signatureEdit = .edited
    return [unsigned.fingerprint, signed.fingerprint].compactMap(\.self)
  }

  /// The same content, also after a move to a conflict copy.
  func sameText(as other: Draft?) -> Bool {
    guard var other else { return false }
    other.id = id
    other.conflict = conflict
    return sameContent(as: other)
  }

  // Close and a discarded recovery remove such a Draft instead of keeping it.
  package var isBlank: Bool {
    assets.isEmpty && quoted == nil && to.isEmpty && cc.isEmpty && bcc.isEmpty && entries == nil
      && (subject + body.text).allSatisfy(\.isWhitespace)
  }

  func copyForConflict(preserving version: Int? = nil) -> Draft {
    var copy = self
    // Keep the maintained v1 ID shape and bound. A shortened root cannot
    // identify its source, so only tag a full ID with the publication it preserves.
    let source = id.rawValue
    let root =
      source.utf16.count > 100 ? source.components(separatedBy: "-conflict-")[0] : source
    let tag = root == source ? version.map { "v\($0)-" } ?? "" : ""
    copy.id = .unique(after: root + "-conflict-" + tag)
    copy.conflict = true
    return copy
  }
}

// A missing updatedAt is an unconfirmed first publication. Later requests retain
// their exact payload alongside the confirmed version until the next pull.
struct DraftBase: Codable, Equatable {
  struct Pending: Codable, Equatable {
    let draft: Draft
    let version: Int
  }
  let id: Draft.ID
  let draft: Draft?
  let version: Int
  let updatedAt: Double?
  var removedHere: Bool?
  var pending: Pending?

  // Tombstones require an explicit JSON null in the maintained format.
  func encode(to encoder: Encoder) throws {
    var fields = encoder.container(keyedBy: CodingKeys.self)
    try fields.encode(id, forKey: .id)
    try fields.encode(draft, forKey: .draft)
    try fields.encode(version, forKey: .version)
    try fields.encodeIfPresent(updatedAt, forKey: .updatedAt)
    try fields.encodeIfPresent(removedHere, forKey: .removedHere)
    try fields.encodeIfPresent(pending, forKey: .pending)
  }

  func validate() throws {
    guard version > 0, version < Int.max, draft == nil || draft?.id == id,
      removedHere == nil || (draft == nil && removedHere == true),
      pending == nil || (pending?.draft.id == id && pending?.version == version + 1)
    else { throw DraftFailure.invalid }
    try draft?.validate()
    try pending?.draft.validate()
  }
}

// The delivery side is local. Preserve its frozen MIME, claim and cleanup fields
// verbatim as JSON values, even when only a sync floor changes.
struct DraftDocument {
  var drafts: [Draft]
  var synced: [DraftBase]
  var delivery: [String: Any]

  init(_ text: String?) throws {
    guard let text else {
      drafts = []
      synced = []
      delivery = ["version": 1]
      return
    }
    guard var fields = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      fields["version"] as? Int == 1, let list = fields.removeValue(forKey: "drafts") as? [Any]
    else { throw DraftFailure.invalid }
    drafts = try decodeDraftValue([Draft].self, JSONSerialization.data(withJSONObject: list))
    if let bases = fields.removeValue(forKey: "synced") {
      guard let bases = bases as? [Any] else { throw DraftFailure.invalid }
      synced = try decodeDraftValue([DraftBase].self, JSONSerialization.data(withJSONObject: bases))
    } else {
      synced = []
    }
    delivery = fields
    guard Set(drafts.map(\.id)).count == drafts.count, Set(synced.map(\.id)).count == synced.count
    else {
      throw DraftFailure.invalid
    }
    for draft in drafts { try draft.validate() }
    for record in synced { try record.validate() }
  }

  /// Another device removed the Draft.
  func removedElsewhere(_ id: Draft.ID) -> Bool {
    synced.contains {
      $0.id == id && $0.draft == nil && $0.updatedAt != nil && $0.removedHere != true
    }
  }

  func encode() throws -> (text: String, keep: [String]) {
    var fields = delivery
    fields["drafts"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(drafts))
    if !synced.isEmpty {
      fields["synced"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(synced))
    }
    var retained = drafts + synced.compactMap { $0.pending?.draft }
    if let outbox = fields["outbox"] {
      guard let entries = outbox as? [[String: Any]] else { throw DraftFailure.invalid }
      for entry in entries {
        guard let value = entry["draft"] as? [String: Any] else { throw DraftFailure.invalid }
        let draft = try decodeDraftValue(Draft.self, JSONSerialization.data(withJSONObject: value))
        try draft.validate()
        retained.append(draft)
      }
    }
    let text = try JSONSerialization.data(withJSONObject: fields)
    return (String(decoding: text, as: UTF8.self), retained.flatMap(\.assets).map(\.id))
  }
}
