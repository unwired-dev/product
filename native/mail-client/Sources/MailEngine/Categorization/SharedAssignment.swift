import Foundation
import MailDomain

/// One message's Categories as trusted devices exchange them, inside a sealed Private Sync record.
/// A record that names a Category this version does not know does not decode, so it is never
/// overwritten. An incompatible change to this format needs the fence that ADR 0024 describes.
struct SharedAssignment: Codable {
  let system: [SystemCategory]
  let added: [SystemCategory]
  let removed: [String: [UUID]]
  let replaced: [UUID]
  let messageID: String?

  init(_ assignment: CategoryAssignments.Assignment) {
    system = assignment.system.sorted { $0.rawValue < $1.rawValue }
    added = assignment.added.sorted { $0.rawValue < $1.rawValue }
    removed = Dictionary(
      uniqueKeysWithValues: assignment.removed.map { ($0.key.rawValue, $0.value.sorted()) })
    replaced = assignment.replaced.sorted()
    messageID = assignment.messageID
  }

  /// Nil when a removal names an unknown Category.
  var assignment: CategoryAssignments.Assignment? {
    var result = CategoryAssignments.Assignment(
      system: Set(system), added: Set(added), replaced: Set(replaced), messageID: messageID)
    for (name, removals) in removed {
      guard let category = SystemCategory(rawValue: name) else { return nil }
      result.removed[category] = Set(removals)
    }
    return result
  }
}
