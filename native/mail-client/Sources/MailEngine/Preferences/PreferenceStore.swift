import Foundation
import MailDomain

/// One Profile's part of a local document that holds every Profile.
protocol ProfileRecord {
  /// Takes in the synced record and returns the one to publish, or nil if it holds everything.
  mutating func merge(_ text: String?) throws -> String?
  func encoded() throws -> String
}

// Bound to the account that opened Settings. Never infer the owner from a later session.
@MainActor public struct PreferenceStore {
  public static let inboxChanged = Notification.Name("PreferenceStore.inboxChanged")

  public struct QuietSchedule: Equatable, Sendable {
    public var enabled = false
    public var start = 22 * 60
    public var end = 7 * 60

    public init() {}

    // Compare wall-clock minutes on both sides of a clock change. Matching
    // endpoints cover the full day, and the end of a shorter period is exclusive.
    public func contains(_ instant: Date, calendar: Calendar = .current) -> Bool {
      guard enabled else { return false }
      let minute =
        calendar.component(.hour, from: instant) * 60 + calendar.component(.minute, from: instant)
      return start < end ? (start..<end).contains(minute) : minute >= start || minute < end
    }
  }

  public enum Field: Hashable, Sendable {
    case density, groupByThread, previewLines, markRead, hiddenSuggestion(String)
    case quietEnabled, quietStart, quietEnd, quietUntil
    case importantCategories, mailViewSlots

    var file: PreferenceFile {
      switch self {
      case .markRead: .reading
      case .hiddenSuggestion: .compose
      default: .inbox
      }
    }

    var key: String {
      switch self {
      case .density: "density"
      case .groupByThread: "groupByThread"
      case .previewLines: "previewLines"
      case .markRead: "markRead"
      case .hiddenSuggestion(let address): "hiddenSuggestion:" + address.lowercased()
      case .quietEnabled: "quietEnabled"
      case .quietStart: "quietStart"
      case .quietEnd: "quietEnd"
      case .quietUntil: "quietUntil"
      case .importantCategories: "importantCategories"
      case .mailViewSlots: "mailViewSlots"
      }
    }
  }

  public enum Choice: Equatable, Sendable {
    case density(Density), groupByThread(Bool), previewLines(Int), markRead(Reading), hidden(Bool)
    case quietEnabled(Bool), quietStart(Int), quietEnd(Int), quietUntil(Double?)
    case importantCategories(Set<SystemCategory>), mailViewSlots([SystemCategory])
    public enum Density: String, Sendable { case comfortable, compact }
    public enum Reading: String, Sendable { case immediately, afterTwoSeconds, manually }

    var value: Any {
      switch self {
      case .density(let density): density.rawValue
      case .markRead(let timing): timing.rawValue
      case .groupByThread(let value), .hidden(let value): value
      case .previewLines(let lines): lines
      case .quietEnabled(let value): value
      case .quietStart(let minutes), .quietEnd(let minutes): minutes
      case .quietUntil(let instant): instant.map { $0 as Any } ?? NSNull()
      case .importantCategories(let categories): categories.map(\.rawValue).sorted()
      case .mailViewSlots(let categories): categories.map(\.rawValue)
      }
    }
  }

  /// Only the device kind travels inside the encrypted Quiet field. Older edits lack it.
  public enum Device: String, Sendable { case iphone, ipad, mac }

  public struct Edit: Equatable, Sendable {
    public let device: Device?
    public let date: Date
    public let offline: Bool

    fileprivate init?(_ record: Object?) {
      guard let at = record?["at"] as? Double else { return nil }
      device = (record?["deviceKind"] as? String).flatMap(Device.init)
      date = Date(timeIntervalSince1970: at / 1000)
      offline = record?["offline"] as? Bool == true
    }
  }

  public struct Selection: Equatable, Sendable {
    public let edit: Edit?
    public let otherEdit: Edit?
    public let choice: Choice
    public let pending: Bool
    public let competing: Choice?

    /// Confirmation removes the local pending and offline markers while a control can
    /// still be open. A conflict decision always requires the exact displayed pair.
    public func acceptsEdit(from displayed: Self) -> Bool {
      self == displayed
        || (displayed.pending && !pending && displayed.competing == nil && competing == nil
          && choice == displayed.choice && edit?.date == displayed.edit?.date)
    }
  }

  let vault: any PreferenceOperations
  let account: String
  let now: () -> Double
  private let device: Device?

  public init(
    _ vault: any PreferenceOperations, account: MailboxScope.Account,
    device: Device? = nil,
    now: @escaping () -> Double = { (Date().timeIntervalSince1970 * 1000).rounded(.down) }
  ) {
    self.vault = vault
    self.account = account.id
    self.now = now
    self.device = device
  }

  /// The Profile's Mail Views. Change one with `selection`, through `.importantCategories` or
  /// `.mailViewSlots`. The selected view is device state and is never saved here.
  public func mailViews(profile: String) async throws -> MailViews {
    let local = try await localPreferences(.inbox, profile: profile)
    let document = try WorkflowPreferences(local.document, profile: profile)
    guard
      case .importantCategories(let important) =
        try Self.selection(.importantCategories, in: document).choice,
      case .mailViewSlots(let slots) = try Self.selection(.mailViewSlots, in: document).choice
    else { throw SyncFailure.rejected }
    return MailViews(important: important, configurable: slots)
  }

  // Independent fields let edits to different controls merge across devices.
  private static func schedule(_ fields: Fields, competing: Bool = false) throws -> QuietSchedule {
    var schedule = QuietSchedule()
    for field in [Field.quietEnabled, .quietStart, .quietEnd] {
      guard let record = fields[field.key] else { continue }
      let version = try version(record, competing: competing)
      switch field.decode(version["value"]) {
      case .quietEnabled(let value): schedule.enabled = value
      case .quietStart(let value): schedule.start = value
      case .quietEnd(let value): schedule.end = value
      default: throw SyncFailure.rejected
      }
    }
    return schedule
  }

  private static func version(_ record: Object, competing: Bool) throws -> Object {
    guard competing, let conflict = record["conflict"] else { return record }
    guard let other = conflict as? Object else { throw SyncFailure.rejected }
    return other
  }

  public func quietSchedule(profile: String) async throws -> QuietSchedule {
    let local = try await localPreferences(.inbox, profile: profile)
    return try Self.schedule(WorkflowPreferences(local.document, profile: profile).fields)
  }

  public func editSchedule(profile: String, from old: QuietSchedule, to new: QuietSchedule)
    async throws
  {
    try await vault.acquirePreferences(account: account, profile: profile)
    defer { vault.endPreferences() }
    let local = try await vault.open(.inbox, account: account)
    var document = try WorkflowPreferences(local.document, profile: profile)
    guard try Self.schedule(document.fields) == old else { throw SyncFailure.changed }
    for (field, changed) in [
      (Field.quietEnabled, new.enabled != old.enabled), (.quietStart, new.start != old.start),
      (.quietEnd, new.end != old.end),
    ] where changed && document.fields[field.key]?["conflict"] != nil {
      throw SyncFailure.changed
    }
    guard (0..<1440).contains(new.start), (0..<1440).contains(new.end) else {
      throw SyncFailure.rejected
    }
    if new.enabled != old.enabled {
      document.choose(Field.quietEnabled.key, value: new.enabled, at: now(), device: device)
    }
    if new.start != old.start {
      document.choose(Field.quietStart.key, value: new.start, at: now(), device: device)
    }
    if new.end != old.end {
      document.choose(Field.quietEnd.key, value: new.end, at: now(), device: device)
    }
    try await vault.save(
      .inbox, account: account, revision: local.revision, document: document.encoded())
    NotificationCenter.default.post(name: Self.inboxChanged, object: vault)
  }

  private static func permitsInterruption(_ fields: Fields, at instant: Date) -> Bool {
    // A competing version substitutes *all* disputed fields together. Mixing endpoints
    // would silence the gap between two disjoint schedules.
    for competing in [false, true] {
      guard let schedule = try? schedule(fields, competing: competing),
        !schedule.contains(instant)
      else { return false }
      if let field = fields[Field.quietUntil.key] {
        guard let version = try? version(field, competing: competing),
          case .quietUntil(let end?) = Field.quietUntil.decode(version["value"]),
          end <= instant.timeIntervalSince1970 * 1000
        else { return false }
      }
    }
    return true
  }

  static func permittedReminders(_ alerts: [ReminderAlert], preferences: String?) -> [ReminderAlert]
  {
    guard let preferences else { return alerts }
    var byProfile = [String: Fields]()
    return alerts.filter { alert in
      if byProfile[alert.profile] == nil {
        byProfile[alert.profile] = try? WorkflowPreferences(preferences, profile: alert.profile)
          .fields
      }
      guard let fields = byProfile[alert.profile] else { return false }
      return permitsInterruption(
        fields, at: Date(timeIntervalSince1970: Double(alert.dueAt) / 1000))
    }
  }

  private static func shown(_ fields: Fields, connection: MailboxScope.Connection.ID) -> Bool {
    guard let section = fields["sectionShown:" + connection.rawValue] else { return true }
    guard let value = section["value"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID()
    else { return false }
    return value.boolValue && section["conflict"] == nil
  }

  package func visibleInboxes(_ workers: [MailboxWorker], profile: String) async throws
    -> [MailboxWorker]
  {
    let local = try await localPreferences(.inbox, profile: profile)
    return try Self.visibleInboxes(
      workers, account: account, profile: profile, document: local.document)
  }

  static func visibleInboxes(
    _ workers: [MailboxWorker], account: String, profile: String, document: String?
  ) throws
    -> [MailboxWorker]
  {
    let fields = try WorkflowPreferences(document, profile: profile).fields
    return workers.filter {
      $0.scope.account.id == account && $0.owner.profile == profile
        && shown(fields, connection: $0.scope.connection.id)
    }
  }

  // Either copy can contain a hide the other device has not seen yet. Nil means hidden; a copy
  // that cannot be read throws.
  static func interruptions(
    _ rules: NotificationRules, profile: String, connection: MailboxScope.Connection.ID
  ) throws
    -> (@MainActor (Date) -> Bool)?
  {
    do {
      let local = try WorkflowPreferences(rules.local, profile: profile).fields
      var copies = [local]
      if let published = rules.published {
        let record = try WorkflowPreferences.object(published)
        guard record["profile"] as? String == profile else { throw SyncFailure.rejected }
        copies.append(try WorkflowPreferences.checked(record))
      }
      guard copies.allSatisfy({ shown($0, connection: connection) }) else { return nil }
      return { instant in copies.allSatisfy { permitsInterruption($0, at: instant) } }
    } catch { throw SyncFailure.rejected }
  }

  public func profiles() throws -> [ProfileDetails] { try vault.profiles(account: account) }

  /// A field that another device also changed keeps its conflict unless `settling` names it.
  @discardableResult public func saveProfile(
    editing original: ProfileDetails? = nil, name: String, color: String?, icon: String?,
    settling: Set<String> = []
  ) async throws -> String {
    let id = original?.id
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw SyncFailure.rejected }
    try await vault.acquirePreferences(account: account, profile: id ?? "default")
    defer { vault.endPreferences() }
    if let original {
      guard let current = try profiles().first(where: { $0.id == original.id }), current == original
      else { throw SyncFailure.changed }
    } else {
      // Any other failure leaves the new Profile saved here, to publish later.
      do { try await vault.requireProfileSupport() } catch SyncFailure.upgradeRequired {
        throw SyncFailure.upgradeRequired
      } catch {}
    }
    let profile = id ?? UUID().uuidString.lowercased()
    try vault.editProfile(
      account: account, profile: (profile, name, color, icon, true, nil), creating: id == nil,
      settling: settling)
    return profile
  }

  public func publishProfiles() async throws {
    try await vault.acquirePreferences(account: account, profile: "default")
    defer { vault.endPreferences() }
    try await vault.publishProfiles()
  }

  public func badges(profile: String, setting enabled: Bool? = nil) throws -> Bool {
    try vault.beginPreferences(account: account, profile: profile)
    defer { vault.endPreferences() }
    if let enabled { vault.setBadges(enabled, profile: profile) }
    return vault.badges(profile: profile)
  }

  @discardableResult public func selection(
    _ field: Field, profile: String, setting choice: Choice? = nil,
    resolving observed: Selection? = nil, offline: Bool = false
  )
    async throws -> Selection
  {
    try await vault.acquirePreferences(account: account, profile: profile)
    defer { vault.endPreferences() }
    let local = try await vault.open(field.file, account: account)
    var document = try WorkflowPreferences(local.document, profile: profile, file: field.file)
    if let choice {
      guard field.decode(choice.value) == choice else { throw SyncFailure.rejected }
      let current = try Self.selection(field, in: document)
      if let observed {
        guard current.acceptsEdit(from: observed) else { throw SyncFailure.changed }
      } else if current.competing != nil {
        throw SyncFailure.changed
      }
      switch field {
      case .quietEnabled, .quietStart, .quietEnd, .quietUntil:
        document.choose(field.key, value: choice.value, at: now(), device: device, offline: offline)
      default:
        document.choose(field.key, value: choice.value, at: now())
      }
      try await vault.save(
        field.file, account: account, revision: local.revision, document: document.encoded())
      if field.file == .inbox {
        NotificationCenter.default.post(name: Self.inboxChanged, object: vault)
      }
    }
    return try Self.selection(field, in: document)
  }

  /// Read the schedule and all Profile interruptions from one local revision.
  public func quietSelections(profile: String, profiles: [String]) async throws
    -> (schedule: [Field: Selection], interruptions: [String: Selection])
  {
    let local = try await localPreferences(.inbox, profile: profile)
    var document = try WorkflowPreferences(local.document, profile: profile)
    var schedule = [Field: Selection]()
    for field in [Field.quietEnabled, .quietStart, .quietEnd] {
      schedule[field] = try Self.selection(field, in: document)
    }
    var interruptions = [String: Selection]()
    for id in profiles {
      if id != document.profile { try document.select(id) }
      interruptions[id] = try Self.selection(.quietUntil, in: document)
    }
    return (schedule, interruptions)
  }

  private static func selection(_ field: Field, in document: WorkflowPreferences) throws
    -> Selection
  {
    let stored = document.fields[field.key]
    let conflict = stored?["conflict"] as? Object
    if stored?["conflict"] != nil {
      guard field.decode(conflict?["value"]) != nil, Edit(conflict) != nil else {
        throw SyncFailure.rejected
      }
    }
    if stored != nil, field.decode(stored?["value"]) == nil { throw SyncFailure.rejected }
    let fallback: Choice
    switch field {
    case .density: fallback = .density(.comfortable)
    case .groupByThread: fallback = .groupByThread(true)
    case .previewLines:
      let primary = document.profiles.first { $0["profile"] as? String == "default" }
      fallback =
        field.decode((primary?["fields"] as? Fields)?[field.key]?["value"]) ?? .previewLines(1)
    case .markRead: fallback = .markRead(.immediately)
    case .hiddenSuggestion: fallback = .hidden(false)
    case .quietUntil: fallback = .quietUntil(0)
    case .quietEnabled: fallback = .quietEnabled(false)
    case .quietStart: fallback = .quietStart(QuietSchedule().start)
    case .quietEnd: fallback = .quietEnd(QuietSchedule().end)
    case .importantCategories: fallback = .importantCategories(MailViews().important)
    case .mailViewSlots: fallback = .mailViewSlots(MailViews().configurable)
    }
    return Selection(
      edit: Edit(stored), otherEdit: Edit(conflict),
      choice: field.decode(stored?["value"]) ?? fallback,
      pending: field == .markRead ? stored?["unpublished"] != nil : stored?["base"] != nil,
      competing: field.decode((stored?["conflict"] as? Object)?["value"]))
  }

  // The Mac Settings window has no selected Profile. Its preview length applies to all of them.
  public func setPreviewLines(_ lines: Int) async throws {
    guard (0...3).contains(lines) else { throw SyncFailure.rejected }
    try await vault.acquirePreferences(account: account, profile: "default")
    defer { vault.endPreferences() }
    let local = try await vault.open(.inbox, account: account)
    var document = try WorkflowPreferences(local.document, profile: "default")
    let at = now()
    for profile in ["default"] + (try profiles().map(\.id)) {
      if profile != "default" { try document.select(profile) }
      guard document.fields[Field.previewLines.key]?["conflict"] == nil else {
        throw SyncFailure.changed
      }
      document.choose(Field.previewLines.key, value: lines, at: at)
    }
    try await vault.save(
      .inbox, account: account, revision: local.revision, document: document.encoded())
  }

  /// Publishes the Profiles last. That holds the session gate during its network waits, and opening
  /// saved mail needs the gate. A Profile that publishing learns of then gets its files too.
  /// Reports the first failure, if any.
  public func retryPending() async throws {
    var failure: (any Error)?
    var seen = Set<String>()
    func synchronizeFiles() async {
      do {
        for profile in ["default"] + (try profiles().map(\.id))
        where seen.insert(profile).inserted {
          for file in PreferenceFile.allCases {
            do { try await synchronize(file, profile: profile) } catch SyncFailure.changed {
              failure = failure ?? SyncFailure.changed
            }
          }
        }
      } catch { failure = failure ?? error }
    }
    await synchronizeFiles()
    // One unreadable file must not keep the Profiles from publishing.
    do {
      do { try await publishProfiles() } catch SyncFailure.changed {
        failure = failure ?? SyncFailure.changed
      }
      await synchronizeFiles()
    } catch { failure = failure ?? error }
    if let failure { throw failure }
  }

  // Settings, restoration and background refresh create separate stores. A pull must
  // not confirm a reverted Quiet edit while an earlier push can still overwrite it.
  // Only network synchronization queues here. Local reads and edits stay independent.
  private static var inboxSyncs = [[String]: (line: WaitLine, callers: Int)]()

  public func synchronize(_ file: PreferenceFile, profile: String) async throws {
    guard file == .inbox else { return try await exchange(file, profile: profile) }
    let key = [account, profile]
    let line = Self.inboxSyncs[key]?.line ?? WaitLine()
    Self.inboxSyncs[key, default: (line, 0)].callers += 1
    defer {
      Self.inboxSyncs[key]?.callers -= 1
      if Self.inboxSyncs[key]?.callers == 0 { Self.inboxSyncs[key] = nil }
    }
    try await line.run { try await exchange(file, profile: profile) }
  }

  private func exchange(_ file: PreferenceFile, profile: String) async throws {
    for _ in 0..<5 {
      try Task.checkCancellation()
      // The session gate protects local access. Network waits must allow other commands.
      let local = try await localPreferences(file, profile: profile)
      let remote = try await vault.pull(file, account: account, profile: profile)
      let next: String
      let publish: String?
      var revision = local.revision
      if file == .blocked || file == .rules {
        var record: any ProfileRecord =
          file == .rules
          ? try MailRules(local.document, profile: profile)
          : try BlockedSenders(local.document, profile: profile)
        publish = try record.merge(remote?.document)
        next = try record.encoded()
      } else {
        var document = try WorkflowPreferences(local.document, profile: profile, file: file)
        let change = try document.merge(remote?.document)
        publish = change.publish
        if let sending = change.sending, sending != local.document {
          do {
            revision = try await save(file, profile: profile, revision: revision, document: sending)
          } catch SyncFailure.changed { continue }
        }
        next = try document.encoded()
      }
      if let publish,
        try await !vault.push(
          file, account: account, profile: profile,
          document: publish, over: remote)
      {
        continue
      }
      if next != local.document && (remote != nil || publish != nil) {
        do {
          _ = try await save(file, profile: profile, revision: revision, document: next)
        } catch SyncFailure.changed { continue }
      }
      return
    }
    throw SyncFailure.changed
  }

  private func localPreferences(_ file: PreferenceFile, profile: String) async throws
    -> StoredPreferences
  {
    try await vault.acquirePreferences(account: account, profile: profile)
    defer { vault.endPreferences() }
    return try await vault.open(file, account: account)
  }

  private func save(_ file: PreferenceFile, profile: String, revision: Int, document: String)
    async throws -> Int
  {
    try await vault.acquirePreferences(account: account, profile: profile)
    defer { vault.endPreferences() }
    let saved = try await vault.save(file, account: account, revision: revision, document: document)
    if file == .inbox { NotificationCenter.default.post(name: Self.inboxChanged, object: vault) }
    return saved
  }
}

private extension PreferenceStore.Field {
  func decode(_ value: Any?) -> PreferenceStore.Choice? {
    guard let value else { return nil }
    switch self {
    case .quietUntil:
      if value is NSNull { return .quietUntil(nil) }
      guard let end = value as? NSNumber, CFGetTypeID(end) != CFBooleanGetTypeID(),
        (0...8_640_000_000_000_000).contains(end.doubleValue)
      else { return nil }
      return .quietUntil(end.doubleValue)
    case .quietEnabled:
      guard let flag = value as? Bool, CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
      else { return nil }
      return .quietEnabled(flag)
    case .quietStart, .quietEnd:
      guard let minutes = value as? Int, (0..<1440).contains(minutes),
        CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID()
      else { return nil }
      return self == .quietStart ? .quietStart(minutes) : .quietEnd(minutes)
    case .density:
      return (value as? String).flatMap(PreferenceStore.Choice.Density.init).map { .density($0) }
    case .markRead:
      return (value as? String).flatMap(PreferenceStore.Choice.Reading.init).map { .markRead($0) }
    case .previewLines:
      guard let lines = value as? Int, (0...3).contains(lines),
        CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID()
      else { return nil }
      return .previewLines(lines)
    case .groupByThread, .hiddenSuggestion:
      guard let flag = value as? Bool, CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
      else { return nil }
      return self == .groupByThread ? .groupByThread(flag) : .hidden(flag)
    case .importantCategories, .mailViewSlots:
      guard let names = value as? [String] else { return nil }
      // A Category that only a later version knows is left out.
      let categories = names.compactMap(SystemCategory.init)
      return self == .importantCategories
        ? .importantCategories(Set(categories))
        : .mailViewSlots(MailViews(configurable: categories).configurable)
    }
  }
}

private typealias Object = [String: Any]
private typealias Fields = [String: Object]

// The maintained document also carries Favorites, folder order and future JSON fields.
private struct WorkflowPreferences {
  var profile: String
  var profiles: [Object]
  var fields: Fields

  init(_ text: String?, profile: String, file: PreferenceFile = .inbox) throws {
    self.profile = profile
    let document = try text.map { try Self.object($0) } ?? ["profiles": [Object]()]
    guard let profiles = document["profiles"] as? [Object],
      Set(profiles.compactMap { $0["profile"] as? String }).count == profiles.count
    else { throw SyncFailure.rejected }
    self.profiles = profiles.filter { $0["profile"] as? String != profile }
    fields = try profiles.first { $0["profile"] as? String == profile }.map(Self.checked) ?? [:]
    // An earlier Swift build could have recorded an explicit conflict. The maintained
    // clients compare timestamps for this field and use only unpublished for pending edits.
    if file == .reading, let old = fields["markRead"], old["base"] != nil {
      if let other = old["conflict"] as? Object, try Self.newer(other, than: old) {
        fields["markRead"] = Self.plain(other)
      } else {
        fields["markRead"] = Self.plain(old)
        fields["markRead"]?["unpublished"] = true
      }
    }
  }

  mutating func select(_ id: String) throws {
    profiles.append(["profile": profile, "fields": fields])
    profile = id
    if let index = profiles.firstIndex(where: { $0["profile"] as? String == id }) {
      fields = try Self.checked(profiles.remove(at: index))
    } else {
      fields = [:]
    }
  }

  static func object(_ text: String) throws -> Object {
    guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object
    else { throw SyncFailure.rejected }
    return object
  }

  static func checked(_ object: Object) throws -> Fields {
    guard let fields = object["fields"] as? Fields,
      fields.values.allSatisfy({ $0["value"] != nil && $0["at"] is Double })
    else { throw SyncFailure.rejected }
    return fields
  }

  static func json(_ object: Object) throws -> String {
    String(
      decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
      as: UTF8.self)
  }

  func encoded() throws -> String {
    try Self.json(["profiles": profiles + [["profile": profile, "fields": fields]]])
  }

  static func plain(_ field: Object) -> Object {
    field.filter { $0.key == "value" || $0.key == "at" || $0.key == "deviceKind" }
  }

  mutating func choose(
    _ key: String, value: Any, at: Double,
    device: PreferenceStore.Device? = nil, offline: Bool = false
  ) {
    let old = fields[key]
    let conflict = old?["conflict"] as? Object
    if conflict == nil, let old, (old["value"] as? NSObject)?.isEqual(value) == true { return }
    let base: Any = conflict ?? old?["base"] ?? old.map(Self.plain) ?? NSNull()
    let last = max(old?["at"] as? Double ?? 0, conflict?["at"] as? Double ?? 0)
    fields[key] = ["value": value, "at": max(at, last + 1), "unpublished": true]
    if let device { fields[key]?["deviceKind"] = device.rawValue }
    if offline { fields[key]?["offline"] = true }
    if key != "markRead" {
      fields[key]?["base"] = base
      if conflict == nil { fields[key]?["sent"] = old?["sent"] }
    }
  }

  // The maintained clients republish fields with just their value and timestamp.
  // Dropping the optional device kind does not create another edit.
  private static func sameEdit(_ record: Any?, _ incoming: Object) -> Bool {
    guard let field = record as? Object else { return false }
    return field["at"] as? Double == incoming["at"] as? Double
      && (field["value"] as? NSObject)?.isEqual(incoming["value"]) == true
  }

  private static func newer(_ incoming: Object, than local: Object) throws -> Bool {
    let ours = local["at"] as? Double ?? 0
    let theirs = incoming["at"] as? Double ?? 0
    return try theirs > ours || (theirs == ours && json(plain(incoming)) > json(plain(local)))
  }

  // An acknowledged write whose local save failed settles on the next pull. Keep competing
  // values only in local ciphertext and never publish a conflict or a device's edit history.
  mutating func merge(_ text: String?) throws -> (publish: String?, sending: String?) {
    var remote = Fields()
    if let text {
      let record = try Self.object(text)
      guard record["profile"] as? String == profile else { throw SyncFailure.changed }
      remote = try Self.checked(record).mapValues(Self.plain)
    }
    var outgoing = remote
    var pending = Fields()
    for key in Set(fields.keys).union(remote.keys) {
      let incoming = remote[key]
      guard var local = fields[key] else { fields[key] = incoming; continue }
      let plain = Self.plain(local)
      if let incoming {
        if Self.sameEdit(plain, incoming) {
          fields[key] = incoming["deviceKind"] == nil ? plain : incoming
          continue
        }
        if let base = local["base"], !key.hasPrefix("hiddenSuggestion:") {
          if (plain["value"] as? NSObject)?.isEqual(incoming["value"]) == true {
            fields[key] = incoming
            continue
          }
          let sameBase = Self.sameEdit(base, incoming)
          let ownWrite = Self.sameEdit(local["sent"], incoming)
          if ownWrite { local["base"] = incoming }
          if !sameBase && !ownWrite {
            if incoming["deviceKind"] != nil || !Self.sameEdit(local["conflict"], incoming) {
              local["conflict"] = incoming
            }
            fields[key] = local
            continue
          }
        } else if try Self.newer(incoming, than: plain) {
          fields[key] = incoming
          continue
        }
      }
      // A newer edit can arrive while this push is in flight. Record the exact choice
      // it may encounter on the next pull, without including that history on the wire.
      if local["base"] != nil && !key.hasPrefix("hiddenSuggestion:") {
        local["sent"] = plain
      }
      pending[key] = local
      outgoing[key] = plain
      fields[key] = plain
    }
    guard !NSDictionary(dictionary: remote).isEqual(to: outgoing) else { return (nil, nil) }
    // Keep what the pull already settled, including conflicts. Only the fields
    // awaiting this upload still need their local edit and retry metadata.
    var sending = self
    sending.fields.merge(pending) { _, edit in edit }
    return try (Self.json(["profile": profile, "fields": outgoing]), sending.encoded())
  }
}
