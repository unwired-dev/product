import MailDomain
import MailEngine
import SwiftUI

/// The Drafts and Outbox of one Mail Profile, which every host shows.
/// A window owns selection only. Admission, recovery and Undo use the account's one repository.
@Observable public final class Outgoing {
  enum Folder { case drafts, outbox }
  enum Action { case edit, retry, delete }
  /// A step that could lose or repeat a message asks first.
  public struct Question {
    public let title, detail, action: String
    public let destructive: Bool
  }

  let profile: String
  private let outbox: OutboxProcessor
  private let readReminders: (String) async -> [Draft.ID: DraftReminder]
  private let notificationsAllowed: () async -> Bool
  private let senders: () -> [Draft.Sender]
  let catalog: InterfaceCatalog
  private let show: (Draft) -> Void
  /// Opens a Draft that Try Again returned and Send then refused.
  public var openRefused: (Draft, any Error) -> Void = { _, _ in }
  public var confirm: (Question) async -> Bool = { _ in false }
  /// Tells VoiceOver how an action on picked messages ended. It can name a message, so a window
  /// that has moved to another Profile stays silent.
  public var announce: (String) -> Void = { _ in }
  public var openNotificationSettings: () -> Void = {}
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
      selecting = nil
      held = nil
      picks += 1
      partial = nil
      emptied = false
      coversReader?(folder != nil)
      if folder == .drafts { outbox.repository.requestSync() }
    }
  }
  var selection: Draft.ID?
  /// The Drafts or messages a person picks on the Mac for one action, or nil outside selecting.
  private(set) var selecting: ListSelection<Draft.ID>?
  /// The picked ones while the list cannot be read. The next read picks those still there again.
  @ObservationIgnored private var held: ListSelection<Draft.ID>?
  /// Tells an action that waited whether the person has picked anything else meanwhile.
  @ObservationIgnored private var picks = 0
  /// The picked Drafts as the person saw them.
  @ObservationIgnored private var seen = [Draft.ID: Draft]()
  /// The action on the picked ones that left some of them as they were.
  private(set) var partial: Partial?
  struct Partial: Equatable {
    let folder: Folder
    let action: Action
    let changed, count: Int
    /// The ones left, unless a new selection took their place.
    let left: Set<Draft.ID>
    var toast = true
  }
  private var refusal: (entry: OutboxEntry, action: Action)?
  /// The action that storage refused. Its Try Again needs the message in the list.
  var refused: (entry: OutboxEntry, action: Action)? {
    refusal.flatMap { entries.contains($0.entry) ? $0 : nil }
  }
  private(set) var working = Set<Draft.ID>()
  private(set) var failed = false
  /// Whether a read has settled. Nothing can be counted before.
  private var settled = false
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
    show = open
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

  func open(_ draft: Draft) {
    if let refused = outbox.refusals[draft.id], refused.draft == draft {
      openRefused(draft, refused.reason)
    } else {
      show(draft)
    }
  }

  /// The composer shows why Send refused the Draft. Until then, opening it tries again.
  public func explained(_ draft: Draft.ID) { outbox.refusals[draft] = nil }

  /// Drafts that need attention come first, each group with its newest edit first.
  var groups: (attention: [Draft], others: [Draft]) {
    (
      drafts.filter { warnings.contains($0.id) }, drafts.filter { !warnings.contains($0.id) }
    )
  }

  /// The folder's rows, in list order.
  var listed: [Draft.ID] {
    guard folder == .drafts else { return entries.map(\.id) }
    let groups = groups
    return (groups.attention + groups.others).map(\.id)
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
      if refused == nil { refusal = nil }
      if pending.isEmpty && folder == .outbox && !outbox.retrying {
        if covered { emptied = true } else { leaveOutbox() }
      }
      failed = false
      settled = true
      if let held, !held.chosen.isDisjoint(with: listed) {
        selecting = held
        for draft in drafts where held.chosen.contains(draft.id) && seen[draft.id] == nil {
          seen[draft.id] = draft
        }
      }
      held = nil
      keepSelection()
    } catch {
      guard generation == request, !Task.isCancelled else { return }
      drafts = []
      warnings = []
      reminders = [:]
      nextReminder = nil
      entries = []
      refusal = nil
      held = selecting ?? held
      selecting = nil
      failed = true
      settled = true
    }
  }

  /// Drops the picked rows that left the list, and ends selecting with an empty list.
  private func keepSelection() {
    if listed.isEmpty { selecting = nil } else { selecting?.keep(listed) }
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
    keepSelection()
  }

  func actions(_ entry: OutboxEntry) -> [Action] {
    guard entry.editable else { return [] }
    return switch entry.state {
    case .waiting, .queued: [.edit]
    // The device that claimed this message may have sent it.
    case .failed: entry.problem == .claimed ? [.edit, .delete] : [.edit, .retry, .delete]
    case .unknown: [.edit, .retry, .delete]
    case .sending, .filing: []
    }
  }

  func perform(_ action: Action, on entry: OutboxEntry) async {
    _ = await changes(action, on: entry)
  }

  /// Whether the message changed.
  private func changes(_ action: Action, on entry: OutboxEntry) async -> Bool {
    guard actions(entry).contains(action), entries.contains(entry),
      working.insert(entry.id).inserted
    else { return false }
    refusal = nil
    if let question = question(action, entry), await !confirm(question) {
      working.remove(entry.id)
      return false
    }
    var changed = true
    let uncertain = entry.state == .unknown
    do {
      switch action {
      case .edit:
        open(
          try await outbox.undo(
            entry, profile: profile, acknowledgingUnknown: uncertain))
      case .retry:
        let (draft, next) = try await outbox.retry(
          entry, profile: profile, acknowledgingUnknown: uncertain)
        switch next {
        case .success(let next):
          // The person may have moved on while Send checked the message.
          if folder == .outbox, selection == entry.id { selection = next.id }
        case .failure(let reason):
          changed = false
          openRefused(draft, reason)
        }
      case .delete:
        try await outbox.delete(
          entry, profile: profile, acknowledgingUnknown: uncertain)
      }
    } catch {
      changed = false
      refusal = (entry, action)
    }
    working.remove(entry.id)
    await reload()
    return changed
  }

  #if os(macOS)
    var chosenDrafts: [Draft] {
      guard let selecting, folder == .drafts else { return [] }
      let groups = groups
      return (groups.attention + groups.others).filter { selecting.chosen.contains($0.id) }
    }

    var chosenEntries: [OutboxEntry] {
      guard let selecting, folder == .outbox else { return [] }
      return entries.filter { selecting.chosen.contains($0.id) }
    }

    func pick(_ next: ListSelection<Draft.ID>?) {
      let earlier = selecting == nil ? [:] : seen
      seen = drafts.reduce(into: [:]) {
        if next?.chosen.contains($1.id) == true { $0[$1.id] = earlier[$1.id] ?? $1 }
      }
      picks += 1
      selection = nil
      partial = nil
      held = nil
      selecting = next
    }

    /// Whether every picked message takes the action. Each one with an unknown delivery needs its
    /// own check before it is sent again.
    func takes(_ action: Action) -> Bool {
      if folder == .drafts { return action == .delete && !chosenDrafts.isEmpty }
      let chosen = chosenEntries
      return !chosen.isEmpty && chosen.allSatisfy { actions($0).contains(action) }
        && (action != .retry || chosen.count == 1 || chosen.allSatisfy { $0.state == .failed })
    }

    /// Not while an earlier action still asks or runs.
    func offers(_ action: Action) -> Bool { working.isEmpty && takes(action) }

    /// Whether the action asks before it runs.
    func asks(_ action: Action) -> Bool {
      let chosen = chosenEntries
      return chosen.count == 1 && (action != .edit || editsOne)
        ? question(action, chosen[0]) != nil : question(action, chosen) != nil
    }

    /// Whether the one picked message opens as a Draft, as it does from its reader.
    var editsOne: Bool {
      let chosen = chosenEntries
      return chosen.count == 1 && [.failed, .unknown].contains(chosen[0].state)
    }

    func performSelected(_ action: Action) async {
      guard offers(action) else { return }
      partial = nil
      if folder == .drafts { return await deleteDrafts(chosenDrafts) }
      let chosen = chosenEntries, picked = picks
      if let entry = chosen.first, chosen.count == 1, action != .edit || editsOne {
        let changed = await changes(action, on: entry)
        // A new attempt can keep the ID of the one it repeats.
        if picks == picked {
          leave(changed ? [] : [entry.id])
        }
        // An edited message opens in the composer instead.
        if changed, action != .edit {
          announce(result(of: action, in: .outbox, changed: 1, of: 1))
        } else if refused?.entry == entry, let refusedText {
          announce(refusedText)
        }
        return
      }
      let ids = Set(chosen.map(\.id))
      working.formUnion(ids)
      refusal = nil
      if let question = question(action, chosen), await !confirm(question) {
        working.subtract(ids)
        return
      }
      var left = Set<Draft.ID>(), changed = 0
      var refused: (draft: Draft, reason: any Error)?
      for entry in chosen {
        // A message sent again can keep its ID, and its Undo cannot wait for the others.
        defer { working.remove(entry.id) }
        let uncertain = entry.state == .unknown
        do {
          switch action {
          case .edit:
            _ = try await outbox.undo(entry, profile: profile, acknowledgingUnknown: uncertain)
          case .retry:
            let (draft, next) = try await outbox.retry(
              entry, profile: profile, acknowledgingUnknown: uncertain)
            if case .failure(let reason) = next {
              if refused == nil { refused = (draft, reason) }
              continue
            }
          case .delete:
            try await outbox.delete(entry, profile: profile, acknowledgingUnknown: uncertain)
          }
          changed += 1
        } catch { left.insert(entry.id) }
      }
      await settle(
        action, changed: changed, of: chosen.count, left: left, in: .outbox, picked: picked)
      // The composer says why Send refused it. Any other one waits in Drafts and says so there.
      if let refused { openRefused(refused.draft, refused.reason) }
    }

    /// Try Again beside the action that storage refused. While its message is the one picked, this
    /// also ends selecting, as the pane's button does.
    func again(_ action: Action, on entry: OutboxEntry) async {
      if chosenEntries == [entry], offers(action) {
        await performSelected(action)
      } else {
        await perform(action, on: entry)
      }
    }

    private func deleteDrafts(_ drafts: [Draft]) async {
      let ids = Set(drafts.map(\.id)), picked = picks, seen = drafts.map { self.seen[$0.id] ?? $0 }
      working.formUnion(ids)
      let deleted: Set<Draft.ID>
      if await confirm(question(drafts)) {
        deleted = (try? await outbox.repository.discard(seen, profile: profile)) ?? []
      } else {
        working.subtract(ids)
        return
      }
      working.subtract(ids)
      await settle(
        .delete, changed: deleted.count, of: ids.count, left: ids.subtracting(deleted), in: .drafts,
        picked: picked)
    }

    /// Ends selecting, or picks the ones left again. While the list cannot be read, they wait.
    @discardableResult private func leave(_ left: Set<Draft.ID>) -> Set<Draft.ID> {
      let left = failed ? left : left.intersection(listed)
      var next = selecting ?? held ?? ListSelection()
      next.selectAll(Array(left))
      let kept = left.isEmpty ? nil : next
      if failed { held = kept } else { selecting = kept }
      return left
    }

    /// Ends selecting, or keeps the ones left picked to say so. A selection made meanwhile stays.
    private func settle(
      _ action: Action, changed: Int, of count: Int, left: Set<Draft.ID>, in folder: Folder,
      picked: Int
    ) async {
      await reload()
      let left = picks == picked ? leave(left) : []
      // The pane says that these stayed, so the next Delete is for what they are now.
      for id in left { seen[id] = drafts.first { $0.id == id } }
      if changed < count {
        partial = Partial(
          folder: folder, action: action, changed: changed, count: count, left: left)
      }
      if changed == count || partialText != nil {
        announce(result(of: action, in: folder, changed: changed, of: count))
      }
    }

    /// The toast. When nothing changed, the pane says so for the ones left.
    var partialText: String? {
      guard let partial, partial.toast, partial.changed > 0 || partial.left.isEmpty else {
        return nil
      }
      return result(
        of: partial.action, in: partial.folder, changed: partial.changed, of: partial.count)
    }

    private func result(of action: Action, in folder: Folder, changed: Int, of count: Int)
      -> String
    {
      let key =
        switch (folder, action) {
        case (.drafts, _): "drafts.selected.partial"
        case (_, .edit): "outbox.selected.partial.move"
        case (_, .retry): "outbox.selected.partial.retry"
        case (_, .delete): "outbox.selected.partial.delete"
        }
      return catalog.text(
        key, count: count, values: ["changed": changed.formatted(.number.locale(catalog.locale))])
    }

    /// Says that storage refused an action, and names its message.
    var refusedText: String? {
      refused.map {
        catalog.text(
          $0.action == .delete ? "outbox.notDeleted" : "outbox.notReturned",
          values: ["subject": title($0.entry.draft)])
      }
    }

    /// The pane still says why the ones left are there.
    func hideToast(_ shown: Partial?) { if partial == shown { partial?.toast = false } }

    /// What the pane says about the picked messages, under their names.
    var selectedDetail: String? {
      guard let ids = selecting?.chosen, !ids.isEmpty else { return nil }
      // Some of them can have left the list since.
      if let partial, ids.isSubset(of: partial.left) {
        let key =
          switch (partial.folder, partial.action) {
          case (.drafts, _): "drafts.selected.left"
          case (_, .edit):
            chosenEntries.allSatisfy { [.waiting, .queued].contains($0.state) }
              ? "outbox.selected.left.waiting" : "outbox.selected.left.move"
          case (_, .retry): "outbox.selected.left.retry"
          case (_, .delete): "outbox.selected.left.delete"
          }
        return catalog.text(key, count: ids.count)
      }
      guard folder == .outbox else { return nil }
      let chosen = chosenEntries, count = chosen.count
      func text(_ key: String) -> String { catalog.text("outbox.selected." + key, count: count) }
      let sending = chosen.filter { [.sending, .filing].contains($0.state) }.count
      if sending > 0 {
        if count == 1 { return status(chosen[0]) }
        if sending == count { return catalog.text("outbox.selected.allSending") }
        return catalog.text(
          sending == 1 ? "outbox.selected.sending" : "outbox.selected.sendingSeveral",
          count: count - sending)
      }
      let states = Set(chosen.map(\.state))
      // The device that claimed a message may have sent it.
      if states == [.failed], !chosen.contains(where: { $0.problem == .claimed }) {
        return count == 1 ? status(chosen[0]) : text(count == 2 ? "neitherSent" : "noneSent")
      }
      if states == [.failed], count == 1 { return status(chosen[0]) }
      if states == [.unknown] {
        return count == 1
          ? text("unknown") : text("checkOne", place(of: chosen))
      }
      if states.isSubset(of: [.waiting, .queued]), takes(.edit) {
        return text("stopsSending")
      }
      let parts: [(String, Set<OutboxEntry.State>)] = [
        ("failed", [.failed]), ("waiting", [.waiting, .queued]), ("deliveryUnknown", [.unknown]),
      ]
      let counts = parts.compactMap { key, states -> String? in
        let count = chosen.filter { states.contains($0.state) }.count
        return count == 0 ? nil : catalog.text("outbox.selected.count." + key, count: count)
      }
      return counts.dropFirst().reduce(counts.first) { list, next in
        list.map { catalog.text("outbox.selected.counts", values: ["list": $0, "next": next]) }
      }

      func text(_ key: String, _ values: [String: String]) -> String {
        catalog.text("outbox.selected." + key, count: count, values: values)
      }
    }

    /// Who may have sent the messages and where to check. Messages of several mail providers, or of
    /// mailboxes that are gone, share one wording.
    private func place(of entries: [OutboxEntry]) -> [String: String] {
      let suffixes = Set(entries.map(suffix))
      let several = suffixes.count > 1 || entries.count > 1 && suffixes == ["_unlisted"]
      let suffix = several ? "_several" : suffixes.first ?? ""
      return [
        "provider": catalog.text("outbox.selected.provider" + suffix),
        "place": catalog.text("outbox.selected.place" + suffix),
      ]
    }

    private func question(_ drafts: [Draft]) -> Question {
      let reminded = drafts.filter { reminders[$0.id] != nil }
      return Question(
        title: catalog.text("drafts.selected.deleteTitle", count: drafts.count),
        detail: reminded.isEmpty
          ? catalog.text("drafts.selected.deleteDetail")
          : catalog.text(
            "drafts.selected.deleteReminders", count: reminded.count,
            values: ["subject": title(reminded[0])]),
        action: catalog.text("drafts.selected.delete", count: drafts.count), destructive: true)
    }

    private func question(_ action: Action, _ entries: [OutboxEntry]) -> Question? {
      let count = entries.count
      let unknown = entries.filter {
        $0.state == .unknown || action == .delete && $0.problem == .claimed
      }
      var values = place(of: unknown)
      values["subject"] = unknown.first.map { title($0.draft) }
      func text(_ key: String, _ count: Int = count) -> String {
        catalog.text("outbox.selected." + key, count: count, values: values)
      }
      let every = unknown.count == count
      let detail: String
      switch action {
      case .edit:
        guard !unknown.isEmpty else { return nil }
        let waiting = entries.filter { [.waiting, .queued].contains($0.state) }.count
        let check =
          every
          ? text(count == 2 ? "moveBoth" : "moveAll") : text("moveSome", unknown.count)
        values["check"] = check
        detail = waiting == 0 ? check : text("moveWaiting", waiting)
      case .retry: detail = text("retryDetail")
      case .delete:
        detail =
          unknown.isEmpty
          ? text(count == 2 ? "deleteBoth" : "deleteAll")
          : every
            ? text(count == 2 ? "deleteUnknownBoth" : "deleteUnknownAll")
            : text("deleteUnknownSome", unknown.count)
      }
      let (title, button) =
        switch action {
        case .edit: ("moveTitle", "outbox.selected.move")
        case .retry: ("retryTitle", "outbox.tryAgain")
        case .delete: ("deleteTitle", "outbox.delete")
        }
      return Question(
        title: text(title), detail: detail, action: catalog.text(button),
        destructive: action == .delete)
    }
  #endif

  private func question(_ action: Action, _ entry: OutboxEntry) -> Question? {
    guard entry.state == .unknown else {
      guard action == .delete else { return nil }
      // The device that claimed this message may have sent it.
      let detail = entry.problem == .claimed ? "unknown.deleting" + suffix(entry) : "deleteDetail"
      return Question(
        title: catalog.text("outbox.deleteTitle"), detail: catalog.text("outbox." + detail),
        action: catalog.text("outbox.delete"), destructive: true)
    }
    let (detail, label) =
      switch action {
      case .edit: ("confirming", "outbox.unknown.editAnyway")
      case .retry: ("retrying", "outbox.unknown.sendAgain")
      case .delete: ("deleting", "outbox.delete")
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

  func tried(_ entry: OutboxEntry) -> String? {
    guard [.failed, .unknown].contains(entry.state) else { return nil }
    let date = sent(entry)
    let time = catalog.clock(date)
    return Calendar.current.isDateInToday(date)
      ? catalog.text("outbox.tried", values: ["time": time])
      : catalog.text("outbox.triedOn", values: ["date": day(date), "time": time])
  }
}

#if os(macOS)
  extension Outgoing: SelectableList {
    var selectable: [Draft.ID] { listed }
    var openRow: Draft.ID? { selection }

    private func action(of command: MacInbox.Command) -> Action? {
      switch command {
      case .moveToDrafts: .edit
      case .sendAgain: .retry
      case .deleteSelected: .delete
      default: nil
      }
    }

    /// What the window's commands do while Drafts or the Outbox shows.
    func allows(_ command: MacInbox.Command) -> Bool {
      action(of: command).map(offers) ?? allowsSelecting(command)
    }

    func run(_ command: MacInbox.Command) {
      if let action = action(of: command) {
        // It acts on what is picked now, not on what a read of the list leaves before it starts.
        Task.immediate { await performSelected(action) }
      } else {
        runSelecting(command)
      }
    }
  }
#endif
