import MailDomain
import MailEngine
import SwiftUI

/// The Drafts and Outbox of one Mail Profile, which every host shows.
/// A window owns selection only. Admission, recovery and Undo use the account's one repository.
@Observable public final class Outgoing {
  enum Folder { case drafts, outbox }
  enum Action { case edit, retry, delete, undo, check, open }
  /// A step that could lose or repeat a message asks first.
  public struct Question {
    public let title, detail, action: String
    public let destructive: Bool
  }

  let profile: String
  let outbox: OutboxProcessor
  private let readReminders: (String) async -> [Draft.ID: DraftReminder]
  private let notificationsAllowed: () async -> Bool
  private let senders: () -> [Draft.Sender]
  let catalog: InterfaceCatalog
  let open: (Draft) -> Void
  /// Opens a Draft that Try Again returned and Send then refused.
  public var openRefused: (Draft, any Error) -> Void = { _, _ in }
  public var confirm: (Question) async -> Bool = { _ in false }
  public var openNotificationSettings: () -> Void = {}
  /// Opens the message whose invitation a response answers.
  var openInvitation: (OutboxEntry, String) -> Void = { _, _ in }
  @ObservationIgnored var announce: (String) -> Void = {
    // The pressed button changes, and VoiceOver's new focus would cut this short.
    var text = AttributedString($0)
    text.accessibilitySpeechAnnouncementPriority = .high
    AccessibilityNotification.Announcement(text).post()
  }
  /// Whether the window still shows this Profile. One it left says nothing more.
  public var isCurrent: () -> Bool = { true }
  private(set) var drafts = [Draft]()
  private var warnings = Set<Draft.ID>()
  private(set) var reminders = [Draft.ID: DraftReminder]()
  private(set) var notificationsOff = false
  private(set) var nextReminder: Date?
  var draftBadge: Int { warnings.count }
  private(set) var entries = [OutboxEntry]()
  var outboxEmptied: (() -> Void)?
  /// Whether a search covers the Outbox, which keeps its place until the search ends.
  var covered = false {
    didSet { if !covered && emptied { leaveOutbox() } }
  }
  /// Whether its last message left meanwhile. A message that comes later does not bring it back.
  private(set) var emptied = false
  /// Told whether a folder now stands in for the reader.
  var coversReader: ((Bool) -> Void)?
  var folder: Folder? {
    didSet {
      guard folder != oldValue else { return }
      selection = nil
      emptied = false
      coversReader?(folder != nil)
      if folder == .drafts { outbox.repository.requestSync() }
    }
  }
  var selection: Draft.ID?
  private var refusal: (entry: OutboxEntry, action: Action)?
  /// The action that storage refused. Its Try Again needs the message in the list.
  var refused: (entry: OutboxEntry, action: Action)? {
    refusal.flatMap { entries.contains($0.entry) ? $0 : nil }
  }
  var undoRefused: Set<Draft.ID> { outbox.undoRefused }
  /// Whether storage refused Undo and the person can still ask again.
  func refusedUndo(_ entry: OutboxEntry) -> Bool {
    undoRefused.contains(entry.id) && outbox.shown(entry).state == .waiting
  }
  private(set) var working = Set<Draft.ID>()
  /// Whether an action on the message runs. Every window shows a check of Sent.
  func busy(_ entry: OutboxEntry) -> Bool {
    working.contains(entry.id) || outbox.checking.contains(entry.id)
  }
  private(set) var failed = false
  /// Whether a read has settled. Nothing can be counted before.
  private(set) var settled = false
  private var generation = 0

  init(
    profile: String, outbox: OutboxProcessor,
    reminders: @escaping (String) async -> [Draft.ID: DraftReminder] = { _ in [:] },
    notificationsAllowed: @escaping () async -> Bool = { true },
    senders: @escaping () -> [Draft.Sender] = { [] },
    catalog: InterfaceCatalog, open: @escaping (Draft) -> Void
  ) {
    self.profile = profile
    self.outbox = outbox
    readReminders = reminders
    self.notificationsAllowed = notificationsAllowed
    self.senders = senders
    self.catalog = catalog
    self.open = open
  }

  #if os(macOS)
    public convenience init(
      profile: String, runtime: RefreshCoordinator, senders: MacSenders? = nil,
      catalog: InterfaceCatalog,
      open: @escaping (Draft) -> Void
    ) {
      self.init(
        profile: profile, outbox: runtime.outbox, reminders: runtime.reminders,
        notificationsAllowed: runtime.notificationsAllowed,
        senders: { senders?.offered(in: profile) ?? [] }, catalog: catalog,
        open: open)
    }
  #endif

  /// Drafts that need attention come first, each group with its newest edit first.
  var groups: (attention: [Draft], others: [Draft]) {
    (
      drafts.filter { warnings.contains($0.id) }, drafts.filter { !warnings.contains($0.id) }
    )
  }

  /// The Outbox has no place while it is empty. One that could not be read is not empty.
  var offersOutbox: Bool { !entries.isEmpty || failed }

  var selectedDraft: Draft? { drafts.first { $0.id == selection } }
  var selectedEntry: OutboxEntry? { entries.first { $0.id == selection } }

  func overdue(_ reminder: DraftReminder) -> Bool { reminder.due <= .now }

  public func reload() async {
    generation += 1
    let request = generation
    do {
      let saved = try await outbox.repository.list(profile: profile)
      let pending = try await outbox.list(profile: profile)
      let reminders = saved.isEmpty ? [:] : await readReminders(profile)
      let allowed = await notificationsAllowed()
      guard generation == request, !Task.isCancelled else { return }
      drafts = saved.map(\.draft).sorted { $0.updatedAt > $1.updatedAt }
      warnings = outbox.draftWarnings(drafts, senders: senders())
      self.reminders = reminders.filter { id, _ in drafts.contains { $0.id == id } }
      for (id, reminder) in self.reminders where overdue(reminder) { warnings.insert(id) }
      nextReminder = self.reminders.values.filter { !overdue($0) }.map(\.due).min()
      notificationsOff = !allowed
      entries = pending
      outbox.undoRefused.subtract(pending.filter { $0.state != .waiting }.map(\.id))
      outbox.unconfirmed.subtract(pending.filter { $0.state != .unknown }.map(\.id))
      if refused == nil { refusal = nil }
      if pending.isEmpty && folder == .outbox && !outbox.retrying {
        if covered { emptied = true } else { leaveOutbox() }
      }
      failed = false
      settled = true
    } catch {
      guard generation == request, !Task.isCancelled else { return }
      drafts = []
      warnings = []
      reminders = [:]
      nextReminder = nil
      entries = []
      refusal = nil
      failed = true
      settled = true
    }
  }

  public func showOutbox() {
    folder = .outbox
    // Its last message may have left meanwhile.
    Task { await reload() }
  }

  private func leaveOutbox() {
    emptied = false
    // The window leaves its view first, so the reader it had does not come back meanwhile.
    outboxEmptied?()
    folder = nil
  }

  public func admitted(_ entry: OutboxEntry) {
    generation += 1
    drafts.removeAll { $0.id == entry.id }
    warnings.remove(entry.id)
    if !entries.contains(where: { $0.id == entry.id }) { entries.append(entry) }
    failed = false
  }

  func actions(_ entry: OutboxEntry) -> [Action] {
    // An invitation response or unsubscribe request was never a Draft, so it has no Edit.
    guard entry.editable else {
      let next: [Action] =
        switch outbox.shown(entry).state {
        case .waiting: [.undo]
        case .unknown: [.check]
        case .queued, .sending, .filing, .failed: []
        }
      return entry.invitation?.message == nil ? next : next + [.open]
    }
    return switch entry.state {
    case .waiting, .queued: [.edit]
    // The device that claimed this message may have sent it.
    case .failed: entry.problem == .claimed ? [.edit, .delete] : [.edit, .retry, .delete]
    case .unknown: [.edit, .retry, .delete]
    case .sending, .filing: []
    }
  }

  /// Returns whether storage confirmed that Undo took the request back.
  @discardableResult func perform(_ action: Action, on entry: OutboxEntry) async -> Bool {
    guard actions(entry).contains(action), entries.contains(entry), !busy(entry),
      working.insert(entry.id).inserted
    else { return false }
    refusal = nil
    if let question = question(action, entry), await !confirm(question) {
      working.remove(entry.id)
      return false
    }
    var undone = false
    let uncertain = entry.state == .unknown
    // The card says how its own Undo ends in its own words.
    let inOutbox = folder == .outbox
    do {
      switch action {
      case .edit:
        let draft = try await outbox.undo(
          entry, profile: profile, acknowledgingUnknown: uncertain)
        // The composer marks the address to correct.
        if let reason = uncarried(entry) { openRefused(draft, reason) } else { open(draft) }
      case .retry:
        let (draft, next) = try await outbox.retry(
          entry, profile: profile, acknowledgingUnknown: uncertain)
        switch next {
        case .success(let next):
          // The person may have moved on while Send checked the message.
          if folder == .outbox, selection == entry.id { selection = next.id }
        case .failure(let reason) where reason is UnconfirmedSend:
          // The Draft opens only if storage still has it. Otherwise the Outbox lists the message.
          guard let saved = try? await outbox.repository.list(profile: profile) else {
            say(catalog.text("drafts.sendRefused.conflict"))
            break
          }
          if saved.contains(where: { $0.draft == draft }) {
            openRefused(draft, DraftFailure.unavailable)
          }
        case .failure(let reason):
          // A missing mailbox is refused first, which must not hide the recipients to correct.
          if !(reason is UncarriedAddress), let known = uncarried(entry), known != .sender {
            openRefused(draft, known)
          } else {
            openRefused(draft, reason)
          }
        }
      case .delete:
        try await outbox.delete(
          entry, profile: profile, acknowledgingUnknown: uncertain)
      case .undo:
        try await outbox.undoRequest(entry, profile: profile)
        undone = true
        outbox.undoRefused.remove(entry.id)
        if inOutbox { say(catalog.text("outbox.undone", values: ["subject": title(entry)])) }
      case .check:
        // Another window can check again before this one has read its list.
        let found = await outbox.check(entry)
        await reload()
        if found == .confirmed {
          say(catalog.text("outbox.inSent", values: ["subject": title(entry)]))
        } else {
          // The check answers also when the list can't be read or another window emptied it.
          let left = entries.first { $0.id == entry.id } ?? entry
          say(left.state == .unknown && found == .inconclusive ? unconfirmed(left) : standing(left))
        }
      case .open:
        if let message = entry.invitation?.message {
          openInvitation(entry, message)
        }
      }
    } catch {
      if action == .undo {
        outbox.undoRefused.remove(entry.id)
        // Only storage can say that the response still waits. This window's list can be older.
        let result: String
        switch try? await outbox.standing(entry) {
        case .held(let left):
          // One whose Undo has ended cannot repeat it.
          if outbox.shown(left).state == .waiting { outbox.undoRefused.insert(entry.id) }
          result = status(left)
        case .sent: result = catalog.text("outbox.inSent", values: ["subject": title(entry)])
        case .removed:
          undone = true
          result = catalog.text("outbox.undone", values: ["subject": title(entry)])
        case nil: result = catalog.text("outbox.listFailed")
        }
        if inOutbox { say(result) }
      } else {
        refusal = (entry, action)
      }
    }
    working.remove(entry.id)
    await reload()
    return undone
  }

  private func say(_ text: String) {
    if isCurrent() { announce(text) }
  }

  private func question(_ action: Action, _ entry: OutboxEntry) -> Question? {
    guard entry.state == .unknown else {
      guard action == .delete else { return nil }
      // The device that claimed this message may have sent it.
      let detail = entry.problem == .claimed ? "unknown.deleting" + suffix(entry) : "deleteDetail"
      return Question(
        title: catalog.text("outbox.deleteTitle"), detail: catalog.text("outbox." + detail),
        action: catalog.text("outbox.delete"), destructive: true)
    }
    let detail: String, label: String
    switch action {
    case .edit: (detail, label) = ("confirming", "outbox.unknown.editAnyway")
    case .retry: (detail, label) = ("retrying", "outbox.unknown.sendAgain")
    case .delete: (detail, label) = ("deleting", "outbox.delete")
    case .undo, .check, .open: return nil
    }
    return Question(
      title: catalog.text("outbox.notice.unknown"),
      detail: catalog.text("outbox.unknown." + detail + suffix(entry)),
      action: catalog.text(label), destructive: action == .delete)
  }

  private func suffix(_ entry: OutboxEntry) -> String {
    switch outbox.provider(entry) {
    case .gmail: ""
    case .imap: "_imap"
    case .microsoft: "_microsoft"
    case nil: "_unlisted"
    }
  }

  /// Where a message stands, in the words every client shares (`outbox-copy.ts`).
  func status(_ entry: OutboxEntry) -> String {
    if refusedUndo(entry) { return catalog.text("outbox.invitation.undoRefused") }
    return outbox.unconfirmed.contains(entry.id) ? unconfirmed(entry) : standing(entry)
  }

  private func unconfirmed(_ entry: OutboxEntry) -> String {
    catalog.text("outbox.unknown.unconfirmed" + suffix(entry))
  }

  /// The address that SMTP cannot carry, also when another problem failed the message first.
  private func uncarried(_ entry: OutboxEntry) -> UncarriedAddress? {
    entry.state == .failed ? outbox.uncarried(entry) : nil
  }

  /// What its saved state says, whatever the last Undo or check found.
  private func standing(_ entry: OutboxEntry) -> String {
    let entry = outbox.shown(entry)
    // The mail server never got the message, so it refused nothing.
    if entry.problem == .refused, let uncarried = uncarried(entry) {
      return catalog.text(
        "drafts.sendRefused." + (uncarried == .sender ? "sender" : "addresses"))
    }
    if entry.invitation != nil {
      switch (entry.state, entry.problem) {
      case (.waiting, _): return catalog.text("outbox.invitation.waiting")
      case (.queued, nil): return catalog.text("outbox.invitation.queued")
      case (.sending, nil): return catalog.text("outbox.invitation.sending")
      case (.failed, nil), (.failed, .refused): return catalog.text("outbox.invitation.refused")
      case (.failed, .authorization) where outbox.signedIn(since: entry):
        return catalog.text("invitation.notSentDetail")
      case (.unknown, _): return catalog.text("outbox.invitation.unknown")
      default: break
      }
    }
    let state = "outbox.state." + entry.state.rawValue
    switch entry.state {
    case .unknown: return catalog.text(state + suffix(entry))
    case .failed: return reason(entry.problem ?? .refused, entry)
    case .queued:
      return entry.problem.map { reason($0, entry) } ?? catalog.text("outbox.state.sending")
    case .filing:
      guard let problem = entry.problem,
        [.offline, .locked, .authorization, .sentFolder].contains(problem)
      else { return catalog.text(state) }
      return catalog.text("outbox.filing." + problem.rawValue)
    case .waiting, .sending: return catalog.text(state)
    }
  }

  private func reason(_ problem: DeliveryFailure, _ entry: OutboxEntry) -> String {
    let suffix = suffix(entry)
    let words =
      switch problem {
      case .offline, .authorization, .tooLarge, .refused: suffix
      // No mail server has its own words for this one.
      case .rateLimited: suffix == "_imap" ? "_unlisted" : suffix
      case .locked, .claimed, .mailbox, .assets, .sentFolder: ""
      }
    let waits = [.offline, .locked, .rateLimited].contains(problem)
    return catalog.text("outbox." + (waits ? "queued." : "failed.") + problem.rawValue + words)
  }

  func title(_ draft: Draft) -> String {
    draft.subject.isEmpty ? catalog.text("drafts.noSubject") : draft.subject
  }

  func title(_ entry: OutboxEntry) -> String {
    guard let invitation = entry.invitation else { return title(entry.draft) }
    return invitation.summary.flatMap { $0.isEmpty ? nil : $0 }
      ?? catalog.text("invitation.untitled")
  }

  /// Whom a message goes to, or which choice an invitation response carries.
  func purpose(_ entry: OutboxEntry) -> String {
    if let invitation = entry.invitation {
      return catalog.text(
        "outbox.invitation.response",
        values: ["choice": catalog.text("invitation." + invitation.choice.label)])
    }
    return catalog.text("message.to", values: ["recipients": recipients(entry.draft)])
  }

  func recipients(_ draft: Draft) -> String {
    let names = (draft.to + draft.cc + draft.bcc).map { $0.name ?? $0.address }
    return names.isEmpty ? catalog.text("drafts.noRecipients") : names.joined(separator: ", ")
  }

  static func text(_ block: Draft.Block) -> String {
    if let spans = block.spans { return spans.map(\.text).joined() }
    return (block.rows ?? []).map { row in
      row.map { $0.blocks.map(text).joined(separator: " ") }.joined(separator: "\t")
    }.joined(separator: "\n")
  }

  struct Paragraph: Hashable {
    let text: String
    /// Tells apart paragraphs with the same text.
    let copy: Int
  }

  /// An empty block is a gap between paragraphs, as in the composer.
  static func paragraphs(_ body: [Draft.Block]) -> [Paragraph] {
    var copies = [String: Int]()
    return body.map(text).split(separator: "").map {
      let text = $0.joined(separator: "\n")
      copies[text, default: 0] += 1
      return Paragraph(text: text, copy: copies[text, default: 0])
    }
  }

  var summary: String {
    // Nothing is known then, so it must not count to 0.
    if failed || !settled { return "" }
    if folder == .drafts {
      let count = catalog.text("drafts.count", count: drafts.count)
      guard !warnings.isEmpty else { return count }
      return catalog.text(
        "drafts.summary",
        values: [
          "drafts": count,
          "attention": catalog.text("outbox.attention", count: warnings.count),
        ])
    }
    return outboxSummary
  }

  private var outboxSummary: String {
    let attention = entries.filter { [.failed, .unknown].contains($0.state) }.count
    let waiting = catalog.text("outbox.waiting", count: entries.count - attention)
    guard attention > 0 else { return waiting }
    return catalog.text(
      "outbox.summary",
      values: [
        "waiting": waiting, "attention": catalog.text("outbox.attention", count: attention),
      ])
  }

  /// What VoiceOver says after the Outbox row's name.
  var spokenSummary: String { failed ? catalog.text("outbox.listFailed") : outboxSummary }

  /// The weekday within a week of today, otherwise the date.
  private func day(
    _ date: Date, _ width: Date.FormatStyle.Symbol.Weekday = .abbreviated,
    zone: TimeZone = .current
  ) -> String {
    let calendar = calendar(zone)
    let days =
      calendar.dateComponents(
        [.day], from: calendar.startOfDay(for: .now), to: calendar.startOfDay(for: date)
      ).day ?? 7
    var style = Date.FormatStyle(locale: catalog.locale, timeZone: zone)
    style = abs(days) < 7 ? style.weekday(width) : style.month(.abbreviated).day()
    return date.formatted(style)
  }

  private func calendar(_ zone: TimeZone) -> Calendar {
    var calendar = Calendar.current
    calendar.timeZone = zone
    return calendar
  }

  func edited(_ draft: Draft) -> String {
    let date = Date(timeIntervalSince1970: draft.updatedAt / 1000)
    return Calendar.current.isDateInToday(date) ? catalog.text("inbox.today") : day(date)
  }

  func editedLine(_ draft: Draft) -> String {
    let date = Date(timeIntervalSince1970: draft.updatedAt / 1000)
    if Calendar.current.isDateInToday(date) { return catalog.text("drafts.editedToday") }
    if Calendar.current.isDateInYesterday(date) { return catalog.text("drafts.editedYesterday") }
    return catalog.text("drafts.edited", values: ["date": day(date, .wide)])
  }

  /// An overdue reminder names no city, so its time is this device's.
  func line(_ reminder: DraftReminder) -> String {
    let overdue = overdue(reminder)
    let zone = overdue ? TimeZone.current : reminder.zone
    let clock = catalog.clock(reminder.due, zone: zone)
    let calendar = calendar(zone)
    let when =
      if calendar.isDateInToday(reminder.due) {
        overdue ? clock : catalog.text("drafts.reminder.todayAt", values: ["time": clock])
      } else if calendar.isDateInTomorrow(reminder.due) {
        catalog.text("drafts.reminder.tomorrowAt", values: ["time": clock])
      } else {
        catalog.text(
          "drafts.reminder.dateAt",
          values: ["date": day(reminder.due, zone: zone), "time": clock])
      }
    if overdue { return catalog.text("drafts.reminder.overdue", values: ["when": when]) }
    let city = zone.identifier.split(separator: "/").last.map(String.init) ?? zone.identifier
    return catalog.text(
      "drafts.reminder.upcoming",
      values: ["when": when, "city": city.replacing("_", with: " ")])
  }

  private func sent(_ entry: OutboxEntry) -> Date {
    Date(timeIntervalSince1970: entry.sendAt / 1000)
  }

  /// What an Outbox row shows in place of a time, or the time its first attempt was due.
  func mark(_ entry: OutboxEntry) -> String {
    switch entry.state {
    case .failed: return catalog.text("outbox.mark.failed")
    case .queued: return catalog.text("outbox.mark.queued")
    default:
      let date = sent(entry)
      return Calendar.current.isDateInToday(date) ? catalog.clock(date) : day(date)
    }
  }

  /// When the person chose the response.
  func answered(_ entry: OutboxEntry) -> String {
    let date = Date(timeIntervalSince1970: entry.draft.updatedAt / 1000)
    return Calendar.current.isDateInToday(date) ? catalog.clock(date) : day(date)
  }

  func tried(_ entry: OutboxEntry) -> String? {
    guard [.failed, .unknown].contains(entry.state) else { return nil }
    let date = sent(entry)
    let time = catalog.clock(date)
    return Calendar.current.isDateInToday(date)
      ? catalog.text("outbox.tried", values: ["time": time])
      : catalog.text("outbox.triedOn", values: ["date": day(date), "time": time])
  }
}
