import Accessibility
import Foundation
import MailDomain
import MailEngine
import SwiftUI

/// Keep the organizer clock separate from the device clock, including date changes.
struct InvitationTime {
  let when: String
  let organizerTime: String?

  init(
    start: MeetingTime, end: MeetingTime?, zone: String?, name: String,
    catalog: InterfaceCatalog, device: TimeZone = .autoupdatingCurrent,
    weeklyStarts: [Double]? = nil, year: Bool = true, includeDay: Bool = true
  ) {
    let first = Date(timeIntervalSince1970: start.at / 1000)
    let last = end.map { Date(timeIntervalSince1970: $0.at / 1000) }
    let local = Date.FormatStyle(locale: catalog.locale, timeZone: start.allDay ? .gmt : device)
    func day(_ date: Date, _ style: Date.FormatStyle) -> String {
      let day = style.weekday(.abbreviated).day().month(.abbreviated)
      return date.formatted(year ? day.year() : day)
    }
    func range(_ a: String, _ b: String) -> String {
      catalog.text("invitation.dateRange", values: ["start": a, "end": b])
    }
    func describe(_ style: Date.FormatStyle, includeDay: Bool) -> String {
      func time(_ date: Date) -> String { catalog.clock(date, zone: style.timeZone) }
      func instant(_ date: Date) -> String {
        catalog.text("invitation.dateTime", values: ["date": day(date, style), "time": time(date)])
      }
      guard let last else { return includeDay ? instant(first) : time(first) }
      if day(first, style) != day(last, style) { return range(instant(first), instant(last)) }
      return catalog.text(
        includeDay ? "invitation.timeRange" : "invitation.times",
        values: ["date": day(first, style), "start": time(first), "end": time(last)])
    }
    if start.allDay {
      // DATE endpoints are exclusive UTC calendar days.
      let from = day(first, local)
      let through = day(last?.addingTimeInterval(-86400) ?? first, local)
      when = catalog.text(
        "invitation.allDay", values: ["date": from == through ? from : range(from, through)])
      organizerTime = nil
      return
    }
    when =
      Self.weekly(first, last, starts: weeklyStarts, catalog: catalog, device: device)
      ?? describe(local, includeDay: includeDay)
    // CLDR maps aliases to one zone, but keeps cities with the same offset distinct.
    func clock(_ id: String) -> String {
      let key = Locale.identifier(.bcp47, from: "en@timezone=" + id)
      if key == "en-u-tz-gmt" { return "en-u-tz-utc" }
      return key.hasPrefix("en-u-tz-") ? key : id
    }
    guard let zone, let remote = TimeZone(identifier: zone), clock(zone) != clock(device.identifier)
    else {
      organizerTime = nil
      return
    }
    func place(_ id: String) -> String {
      guard !id.hasPrefix("Etc/"), let city = id.split(separator: "/").last else { return id }
      return String(city).replacing("_", with: " ")
    }
    let other = Date.FormatStyle(locale: catalog.locale, timeZone: remote)
    let sameDay = [first, last ?? first].allSatisfy {
      day($0, local) == day(first, local) && day($0, other) == day(first, local)
    }
    organizerTime = catalog.text(
      "invitation.organizerTime",
      values: [
        "yours": place(device.identifier), "name": name, "place": place(zone),
        "when": describe(other, includeDay: !sameDay),
      ])
  }

  // Name the weekday only if every meeting keeps the same local day and time. A clock
  // change in one zone can move some of them, so otherwise the first date is shown.
  private static func weekly(
    _ first: Date, _ last: Date?, starts: [Double]?, catalog: InterfaceCatalog, device: TimeZone
  ) -> String? {
    guard let starts else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = device
    func wall(_ date: Date) -> DateComponents {
      calendar.dateComponents([.weekday, .hour, .minute], from: date)
    }
    let length = last?.timeIntervalSince(first) ?? 0
    let end = first.addingTimeInterval(length)
    guard calendar.isDate(first, inSameDayAs: end),
      starts.allSatisfy({
        let start = Date(timeIntervalSince1970: $0 / 1000)
        return wall(start) == wall(first) && wall(start.addingTimeInterval(length)) == wall(end)
      }), let weekday = wall(first).weekday
    else { return nil }
    let day = catalog.text(
      "invitation.weekdays_" + ["SU", "MO", "TU", "WE", "TH", "FR", "SA"][weekday - 1])
    let start = catalog.clock(first, zone: device)
    guard let last else {
      return catalog.text("invitation.dateTime", values: ["date": day, "time": start])
    }
    return catalog.text(
      "invitation.timeRange",
      values: ["date": day, "start": start, "end": catalog.clock(last, zone: device)])
  }
}

/// What the card says about the meeting, apart from the response to it.
struct InvitationSummary {
  let heading: String
  let organizer: String
  let firstName: String
  let time: InvitationTime
  // Which part of a series this is, and which meetings a response answers.
  let repeats: String?
  let scope: String?
  // An update that names no one meeting is unanswerable even when it cancels.
  let cancelled: Bool

  init(
    _ event: MessageReader.Event, catalog: InterfaceCatalog, device: TimeZone = .autoupdatingCurrent
  ) {
    cancelled = event.cancelled && !event.ambiguous
    organizer = event.organizerName ?? event.organizer
    // “Fischer, Lena” puts the given name after the comma.
    firstName =
      event.organizerName.flatMap { name in
        let given = name.firstIndex(of: ",").map { name[name.index(after: $0)...] } ?? name[...]
        return given.split(whereSeparator: \.isWhitespace).first.map(String.init)
      } ?? event.organizer
    time = InvitationTime(
      start: event.start, end: event.end, zone: event.timeZone, name: firstName,
      catalog: catalog, device: device, weeklyStarts: event.weeklyStarts)
    let one = event.recurrence != nil && !event.ambiguous
    heading = catalog.text(
      cancelled
        ? "invitation.cancelledBy" : one ? "invitation.fromOneMeeting" : "invitation.from",
      values: ["name": organizer])
    let style = Date.FormatStyle(
      locale: catalog.locale, timeZone: event.start.allDay ? .gmt : device
    ).day().month(.abbreviated)
    let first = Date(timeIntervalSince1970: event.start.at / 1000)
    if one {
      repeats = catalog.text("invitation.oneMeeting")
      scope = catalog.text(
        "invitation.oneMeetingDetail",
        values: ["date": first.formatted(style.weekday(.abbreviated))])
    } else if !event.ambiguous, let starts = event.weeklyStarts, let end = starts.last {
      let last = Date(timeIntervalSince1970: end / 1000)
      let sameYear = Self.year(first, device) == Self.year(last, device)
      repeats = catalog.text(
        "invitation.everyWeek",
        values: [
          "start": first.formatted(sameYear ? style : style.year()),
          "end": last.formatted(style.year()),
        ])
      scope = catalog.text("invitation.seriesDetail")
    } else {
      repeats = nil
      scope = nil
    }
  }

  private static func year(_ date: Date, _ zone: TimeZone) -> Int {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.component(.year, from: date)
  }
}

/// The card's status row: what happened and what the person can do next.
struct InvitationNotice: Equatable {
  enum Tone { case quiet, accent, warning, destructive }
  let icon: String
  let tone: Tone
  let title, detail: String

  init(_ icon: String, _ tone: Tone = .quiet, _ title: String, _ detail: String) {
    self.icon = icon
    self.tone = tone
    self.title = title
    self.detail = detail
  }

  func spoken(_ catalog: InterfaceCatalog) -> String {
    catalog.text("invitation.spokenNotice", values: ["title": title, "detail": detail])
  }
}

/// What a window gives the invitation card of its open message.
protocol InvitationHost: AnyObject {
  var inbox: InboxModel { get }
  var outbox: OutboxProcessor? { get }
  var outgoing: Outgoing? { get }
  var readerMailbox: InboxConnection? { get }
  var catalog: InterfaceCatalog { get }
  /// Whether the app has Settings to open.
  var hasSettings: Bool { get }
  func showsSignIn(to mailbox: InboxConnection) -> Bool
  func startSignIn(to mailbox: InboxConnection)
  func openOutbox()
}

extension MobileScene: InvitationHost {
  func showsSignIn(to mailbox: InboxConnection) -> Bool {
    offersSignIn(after: .authorizationRequired, to: mailbox)
  }
  func startSignIn(to mailbox: InboxConnection) { signIn(to: mailbox) }
  func openOutbox() { navigate(.outbox) }
}

#if os(macOS)
  extension MacInbox: InvitationHost {
    var inbox: InboxModel { model }
    var outbox: OutboxProcessor? { outgoing?.outbox }
    var hasSettings: Bool { signIn != nil }
    var readerMailbox: InboxConnection? {
      guard let scope = model.selection?.thread.scope else { return nil }
      return connections.first { $0.id == scope }
    }
    func showsSignIn(to mailbox: InboxConnection) -> Bool {
      offersSignIn(after: .authorizationRequired, to: mailbox)
    }
    func startSignIn(to mailbox: InboxConnection) {
      signIn?.start(mailbox.worker.scope.connection.id)
    }
    func openOutbox() {
      outgoing?.folder = .outbox
      endSearch()
      // Its last message may have left since the card was read.
      Task { await outgoing?.reload() }
    }
  }
#endif

extension InboxConnection {
  private static func reviewed(_ host: String) -> String? {
    switch host {
    case "imap.mail.me.com", "smtp.mail.me.com": "icloud"
    case "imap.fastmail.com", "smtp.fastmail.com": "fastmail"
    default: nil
    }
  }
  /// The reviewed provider whose mail server sends the response. Incoming mail can use another.
  var reviewedProvider: String? {
    smtpHost.map(Self.reviewed) ?? (isICloud ? "icloud" : nil)
  }
  /// The provider as the invitation card names it: by the server that sends, if it has one,
  /// because an address at a provider can use other servers.
  func invitationProvider(_ catalog: InterfaceCatalog) -> String {
    if let reviewedProvider { return catalog.text("invitation.providers." + reviewedProvider) }
    return smtpHost == nil
      ? providerLabel ?? providerName(catalog) : catalog.text("mailProviders.imap")
  }
  /// The mailbox as a refused sign-in names it. Either of its servers can refuse the password, so
  /// a reviewed provider is named only where both are its own.
  func signInProvider(_ catalog: InterfaceCatalog) -> String {
    let hosts = [imapHost, smtpHost].compactMap(\.self)
    guard let first = hosts.first else { return invitationProvider(catalog) }
    guard let name = Self.reviewed(first), hosts.allSatisfy({ Self.reviewed($0) == name }) else {
      return catalog.text("mailProviders.imap")
    }
    return catalog.text("invitation.providers." + name)
  }
}

@Observable final class InvitationResponse {
  private(set) var status: InvitationStatus?
  private(set) var busy = false
  private(set) var failure: DeliveryFailure?
  // The choice being sent, or, with a failure, the one that is known not to have left this device.
  private(set) var choice: InvitationChoice?
  // Gmail, Microsoft and IMAP mailboxes describe some outcomes differently.
  private(set) var provider: DeliveryProvider?
  // The unknown response an open alert asks to send again.
  var asking: InvitationRecord?
  // What the card said when it was last read, so that VoiceOver hears each change once.
  @ObservationIgnored private var said: InvitationNotice?
  // Counts the person's actions. Each one makes a new read due and replaces one under way.
  private var actions = 0
  /// Counts the reads that reached the card, also those that left the status as it was.
  private(set) var reads = 0
  @ObservationIgnored private let announce: (String) -> Void

  init(
    status: InvitationStatus? = nil, provider: DeliveryProvider? = nil,
    announce: @escaping (String) -> Void = InvitationResponse.announcement
  ) {
    self.status = status
    self.provider = provider
    self.announce = announce
  }

  nonisolated static func announcement(_ text: String) {
    // The pressed button or the alert closes, and VoiceOver's new focus would cut this short.
    var text = AttributedString(text)
    text.accessibilitySpeechAnnouncementPriority = .high
    AccessibilityNotification.Announcement(text).post()
  }

  /// The Outbox still has work to do for this response.
  var underWay: Bool {
    guard failure == nil, case .pending(let entry) = status else { return false }
    return entry.state != .failed && entry.state != .unknown
  }

  /// The card's response needs reading each second: it is on its way, or it left the Outbox and a
  /// read that failed since kept it on the card.
  func follows(_ outgoing: Outgoing?) -> Bool {
    if underWay { return true }
    guard failure == nil, case .pending(let entry) = status, let outgoing, outgoing.settled,
      !outgoing.failed
    else { return false }
    return !outgoing.entries.contains { $0.id == entry.id }
  }

  /// When Undo ends, or the distant past without one.
  var undoEnds: Date {
    guard case .pending(let entry) = status, entry.state == .waiting else { return .distantPast }
    return Date(timeIntervalSince1970: entry.sendAt / 1000)
  }

  /// The Outbox is handing the response over.
  var sending: Bool {
    guard failure == nil, case .pending(let entry) = status else { return false }
    return entry.state == .sending || entry.state == .filing
  }

  // A response keeps its own outcome, and a read must not replace the card under its open alert.
  private var free: Bool { !busy && choice == nil && asking == nil }

  /// What the status was read from.
  private struct Reading: Equatable {
    let counts: [Int?]
    let answers: [OutboxEntry]
    /// An Outbox that can be read again can say what a failed read left open.
    let failed: Bool
  }

  /// Reads the status, and again after each commit to the mailbox, change to an answer in the
  /// Outbox and action. One read ends before the next begins. A read stays due until one that
  /// began later reaches the card, so what changes while the card is not free is read as soon as
  /// it is.
  func refresh(reader: MessageReader, in host: any InvitationHost) async {
    let changes = Observations { () -> Reading? in
      guard self.free else { return nil }
      // Another window can answer, or take the answer back.
      let answers = host.outgoing?.entries.filter { $0.invitation != nil } ?? []
      let failed = host.outgoing?.failed == true
      // A row with a revision refuses reads until its reader has followed the commit. The Inbox's
      // first page lists rows without one, whose reader follows nothing.
      let inbox = host.inbox, row = inbox.selected
      guard let row, row.readerRevision == nil else {
        return Reading(
          counts: [self.actions, inbox.readings], answers: answers, failed: failed)
      }
      let coverage = inbox.snapshot?.coverage.first { $0.scope == row.id.thread.scope }
      return Reading(
        counts: [self.actions, inbox.readings, coverage?.revision], answers: answers,
        failed: failed)
    }
    var seen: Reading?
    for await change in changes {
      guard let change, change != seen else { continue }
      if await reread(reader: reader, in: host) { seen = change }
    }
  }

  /// Leaves the card as it is until the status is known, so that the person can act meanwhile.
  /// Returns whether the read reached the card.
  private func reread(reader: MessageReader, in host: any InvitationHost) async -> Bool {
    guard free, host.inbox.presentation === reader.current else { return false }
    let started = actions
    let next = await Result { try await current(reader: reader, in: host) }
    guard actions == started, asking == nil, !Task.isCancelled,
      host.inbox.presentation === reader.current
    else { return false }
    let before = status
    switch next {
    case .success(let next):
      failure = nil
      status = next
    case .failure(let error):
      // A read that another commit overtook says nothing about the status already shown.
      let reason = error as? DeliveryFailure
      guard reason != nil || status == nil else { return false }
      failure = reason ?? .locked
    }
    reads += 1
    speak(reader: reader, in: host, after: before)
    return true
  }

  private func current(
    reader: MessageReader, in host: any InvitationHost
  ) async throws -> InvitationStatus {
    if let outbox = host.outbox {
      // A failed read keeps the provider of the status that the card still shows.
      defer { provider = outbox.deliveryProvider(reader) ?? provider }
      return try await outbox.invitationStatus(reader)
    }
    // The local transcript can read invitations but never submit or queue a reply.
    try await reader.requireCurrent()
    guard let mailbox = host.readerMailbox, let event = reader.invitation else {
      return .unavailable
    }
    return mailbox.canSend && event.invites(mailbox.address) ? .unanswered : .unavailable
  }

  /// Shows the Outbox's progress while a response is on its way.
  func follow(reader: MessageReader, in host: any InvitationHost) async {
    while follows(host.outgoing), (try? await Task.sleep(for: .seconds(1))) != nil {
      guard !busy, let outbox = host.outbox else { continue }
      let next = await Result { try await outbox.invitationStatus(reader) }
      guard !busy, !Task.isCancelled, host.inbox.presentation === reader.current else { continue }
      let before = status
      do { status = try next.get() } catch { failure = error as? DeliveryFailure ?? .locked }
      speak(reader: reader, in: host, after: before)
    }
  }

  /// A change that the person did not make here. Where they took the response back or checked it,
  /// that window says how it ended, so this one shows it in silence.
  private func speak(
    reader: MessageReader, in host: any InvitationHost, after before: InvitationStatus?
  ) {
    let told =
      switch (before, status) {
      case (_, .pending(let entry)): host.outgoing?.refusedUndo(entry) == true
      case (.pending(let entry), _): host.outbox?.handled.contains(entry.id) == true
      default: false
      }
    if told { said = notice(reader: reader, in: host) }
    speak(reader: reader, in: host, acted: false)
  }

  /// VoiceOver hears how each action of the person's ends, also when that changes nothing, and
  /// any other change, but not what the card opens with. `ended` says first what the card no
  /// longer shows.
  private func speak(
    reader: MessageReader, in host: any InvitationHost, acted: Bool, ended: String? = nil
  ) {
    guard host.inbox.presentation === reader.current,
      let notice = notice(reader: reader, in: host)
    else { return }
    if acted || said != nil && said != notice,
      host.outbox?.claim(
        announcement: [notice.title, notice.detail], about: reader, acted: acted) != false
    {
      announce([ended, notice.spoken(host.catalog)].compactMap(\.self).joined(separator: " "))
    }
    said = notice
  }

  /// Takes a waiting response back out of the Outbox, which lists it until then.
  func undo(_ entry: OutboxEntry, reader: MessageReader, in host: any InvitationHost) async {
    guard !busy, let outgoing = host.outgoing else { return }
    host.outbox?.renewAnnouncement(about: reader)
    actions += 1
    busy = true
    // The card can read the response before this window's list does.
    outgoing.admitted(entry)
    let undone = await outgoing.perform(.undo, on: entry)
    let next = await Result { try await current(reader: reader, in: host) }
    busy = false
    guard host.inbox.presentation === reader.current else { return }
    var ended: String?
    switch next {
    case .success(let next): status = next
    case .failure(let error) where undone:
      // The response has left the Outbox, so the card can't keep showing it there.
      status = nil
      failure = error as? DeliveryFailure ?? .locked
      ended = host.catalog.text("outbox.undone", values: ["subject": outgoing.title(entry)])
    case .failure(let error) where !outgoing.refusedUndo(entry):
      // Nothing says where the response is, so the card claims neither.
      status = nil
      failure = error as? DeliveryFailure ?? .locked
    case .failure: break
    }
    speak(reader: reader, in: host, acted: true, ended: ended)
  }

  /// Cancelling the alert sends nothing, and shows what changed while it was open.
  func cancelRepeat() {
    asking = nil
    actions += 1
  }

  /// Acts for the person. `again` is the unknown response that they agreed to repeat.
  func update(
    reader: MessageReader, in host: any InvitationHost, choice: InvitationChoice? = nil,
    again: InvitationRecord? = nil, check: Bool = false
  ) async {
    guard !busy, host.inbox.presentation === reader.current, host.readerMailbox != nil,
      reader.invitation != nil
    else { return }
    host.outbox?.renewAnnouncement(about: reader)
    actions += 1
    busy = true
    failure = nil
    self.choice = choice
    defer {
      busy = false
      if failure == nil { self.choice = nil }
      speak(reader: reader, in: host, acted: true)
    }
    do {
      let next: InvitationStatus
      if let outbox = host.outbox, choice != nil || check {
        provider = outbox.deliveryProvider(reader) ?? provider
        if let choice {
          next = try await outbox.respond(choice, to: reader, again: again)
        } else {
          next = try await outbox.checkResponse(reader)
        }
      } else {
        next = try await current(reader: reader, in: host)
        guard choice == nil && !check else { throw DeliveryFailure.offline }
      }
      guard host.inbox.presentation === reader.current else { return }
      status = next
    } catch {
      // A check that fails leaves delivery as unknown as it was.
      guard host.inbox.presentation === reader.current, !check else { return }
      let reason = error as? DeliveryFailure
      if let choice, reason == nil || again != nil {
        // Storage can fail after the provider took the response, so its record decides.
        let recorded = try? await host.outbox?.invitationStatus(reader)
        guard host.inbox.presentation === reader.current else { return }
        // The refusal of a repeated response says nothing about the first one, so the card follows
        // the record again.
        if again != nil {
          if let recorded { status = recorded }
          return
        }
        switch recorded {
        case .unknown, .unknownElsewhere, .pending:
          status = recorded
          return
        case .sent(let answer) where answer.choice == choice:
          status = recorded
          return
        case nil: self.choice = nil
        default: break
        }
      }
      failure = reason ?? .locked
    }
  }

  func notice(reader: MessageReader, in host: any InvitationHost) -> InvitationNotice? {
    guard let mailbox = host.readerMailbox, let event = reader.invitation else { return nil }
    return notice(
      event, summary: InvitationSummary(event, catalog: host.catalog), mailbox: mailbox.address,
      provider: mailbox.invitationProvider(host.catalog),
      signIn: mailbox.signInProvider(host.catalog), reviewed: mailbox.reviewedProvider != nil,
      outbox: host.outbox, catalog: host.catalog)
  }

  func notice(
    _ event: MessageReader.Event, summary: InvitationSummary, mailbox: String, provider: String,
    signIn: String? = nil, reviewed: Bool = false, outbox: OutboxProcessor? = nil,
    catalog: InterfaceCatalog
  ) -> InvitationNotice? {
    func text(_ key: String, _ values: [String: String] = [:]) -> String {
      catalog.text("invitation." + key, values: values)
    }
    func label(_ choice: InvitationChoice) -> String { text(choice.label) }
    let warning = "exclamationmark.triangle.fill"
    if event.ambiguous {
      return .init(
        warning, .warning, text("ambiguous"), text("ambiguousDetail", ["name": summary.firstName]))
    }
    if event.cancelled {
      return .init("xmark", .quiet, text("meetingCancelled"), text("meetingCancelledDetail"))
    }
    let imap = self.provider == .imap
    let server = [
      "server": reviewed
        ? text("providerMailServer", ["provider": provider]) : text("mailServer")
    ]
    let variant = self.provider == .microsoft ? "_microsoft" : ""
    let authentication = InvitationNotice(
      warning, .warning, text("authentication" + variant, ["provider": signIn ?? provider]),
      text("authenticationDetail" + variant, ["address": mailbox]))
    let removed = InvitationNotice(
      warning, .destructive, text("refused"), text("removedDetail", ["address": mailbox]))
    let sentFolder = InvitationNotice(
      warning, .destructive, text("refused"), text("sentFolderDetail", ["address": mailbox]))
    switch (failure, choice) {
    case (nil, _): break
    case (.offline, _):
      return .init(
        "wifi.slash", .quiet, text("offline"), text("offlineDetail"))
    case (.authorization, _): return authentication
    case (.mailbox, .some): return removed
    case (.sentFolder, .some): return sentFolder
    case (.refused, .some(let choice)):
      return .init(
        warning, .destructive, text("refused"),
        imap
          ? text("refusedDetail_imap", server)
          : text(
            "refusedDetail",
            ["provider": provider, "choice": label(choice), "name": summary.organizer]))
    case (_, .some):
      return .init(warning, .destructive, text("refused"), text("notSentDetail"))
    case (_, nil):
      return .init(warning, .warning, text("unchecked"), text("uncheckedDetail"))
    }
    switch status {
    case nil: return nil
    case .unanswered:
      return .init(
        "circle", .quiet, text("unanswered"),
        summary.scope ?? text("unansweredDetail", ["name": summary.organizer, "address": mailbox]))
    case .updated(let prior):
      return .init(
        "info.circle", .quiet, text("changedTime", ["name": summary.firstName]),
        text(prior.choice.rawValue + "Earlier"))
    case .older:
      return .init(
        "info.circle", .quiet, text("older"), text("olderDetail"))
    case .sent(let answer):
      // Only a server that answers each response at once has no other time in its record.
      let timed = self.provider == .gmail || self.provider == .microsoft
      let time = (timed ? answer.at : answer.acceptedAt).map {
        catalog.clock(Date(timeIntervalSince1970: $0 / 1000))
      }
      let detail =
        switch (timed, time) {
        case (false, nil): text("sentDetailUntimed_imap", server)
        case (false, let time?): text("sentDetail_imap", server.merging(["time": time]) { $1 })
        case (true, _):
          text(
            "sentDetail", ["provider": provider, "name": summary.organizer, "time": time ?? ""])
        }
      return .init("checkmark.circle.fill", .accent, text(answer.choice.rawValue), detail)
    case .unknown(let answer), .unknownElsewhere(let answer):
      return .init(
        warning, .warning, text("unknown"),
        text("unknownDetail", ["provider": provider, "choice": label(answer.choice)]))
    case .pending(let saved):
      let entry = outbox?.shown(saved) ?? saved
      let choice = entry.invitation.map { label($0.choice) } ?? ""
      switch entry.state {
      case .waiting where outbox?.undoRefused.contains(entry.id) == true:
        return .init(
          warning, .warning, text("undoRefused"), text("undoRefusedDetail", ["choice": choice]))
      case .waiting:
        return .init(
          "clock", .quiet, text("inOutbox"), text("waitingDetail", ["choice": choice]))
      case .queued:
        return .init(
          "clock", .quiet, text("inOutbox"),
          text("queuedDetail", ["choice": choice, "address": mailbox]))
      case .sending, .filing:
        return .init(
          "clock", .quiet, text("inOutbox"),
          text("sendingDetail_imap", ["choice": choice, "address": mailbox]))
      case .unknown:
        return .init(warning, .warning, text("unknown"), text("unknownDetail_imap", server))
      case .failed:
        return switch entry.problem {
        case .authorization where outbox?.signedIn(since: entry) == true:
          .init(warning, .destructive, text("refused"), text("notSentDetail"))
        case .authorization: authentication
        case .mailbox: removed
        case .sentFolder: sentFolder
        case nil, .refused:
          .init(warning, .destructive, text("refused"), text("refusedDetail_imap", server))
        // The server never got to refuse it, such as a response over its size limit.
        default: .init(warning, .destructive, text("refused"), text("notSentDetail"))
        }
      }
    case .receiveOnly:
      return .init(
        "info.circle", .quiet, text("cannotSend"), text("cannotSendDetail", ["address": mailbox]))
    case .unavailable:
      return .init(
        "person.crop.circle.badge.exclamationmark", .quiet, text("elsewhere"),
        text(
          "elsewhereDetail",
          ["name": summary.firstName, "addresses": event.guests.joined(separator: ", ")]))
    }
  }
}

extension MessageReader {
  /// Whether the message has a calendar part, also one that Unwired cannot read.
  var showsInvitation: Bool { invitation != nil || unreadableInvitation }
}

extension MessageReader.Event {
  /// The invited addresses. Organizers often list themselves as an attendee too.
  var guests: [String] {
    attendees.filter { $0.lowercased() != organizer.lowercased() }
  }
}

extension InvitationChoice {
  var label: String {
    switch self {
    case .accepted: "accept"
    case .tentative: "maybe"
    case .declined: "decline"
    }
  }
}

/// The open message's meeting, and Accept, Maybe and Decline for the mailbox that it invites. A
/// response leaves only when the person chooses one.
struct InvitationCard: View {
  let reader: MessageReader
  let host: any InvitationHost
  let mailbox: InboxConnection
  let compact: Bool
  #if os(iOS)
    private var inset: CGFloat { 14 }
    private var labelWidth: CGFloat { compact ? 76 : 80 }
    private var font: Font { compact ? .subheadline : .footnote }
    private var heading: Font { .footnote.weight(.semibold) }
    private var titleFont: Font { compact ? .headline : .subheadline.weight(.bold) }
    private var symbol: Font { compact ? .callout : .subheadline }
    private let headingIcon: CGFloat = 20
    private var titleLines: CGFloat { compact ? 22 / 17 : 18 / 15 }
    private let badgeCorners: CGFloat = 8
    private let checkmark = Font.caption2
    private let quiet = Font.Weight.semibold
  #else
    private let inset = MailSpacing.l
    private let labelWidth: CGFloat = 76
    private let font = Font.body
    private let heading = Font.subheadline.weight(.semibold)
    private let titleFont = Font.title3.weight(.semibold)
    private let symbol = Font.title3
    private let headingIcon: CGFloat = 17
    private let titleLines: CGFloat = 20 / 15
    private let badgeCorners: CGFloat = 4
    private let checkmark = Font.caption
    private let quiet = Font.Weight.regular
  #endif
  @State private var response = InvitationResponse()
  @State private var addition = InvitationAddition()
  @Environment(\.invitationCalendar) private var calendar
  @Environment(\.openURL) private var openURL
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var size
  private var colors: MailColors { MailColors(scheme: scheme) }
  private var catalog: InterfaceCatalog { host.catalog }
  private func title(_ key: String, _ values: [String: String] = [:]) -> String {
    catalog.text("invitation." + key, values: values)
  }

  var body: some View {
    if let event = reader.invitation {
      let summary = InvitationSummary(event, catalog: catalog)
      let badge = badge(summary)
      // What someone else than the organizer sent is theirs alone.
      let stranger = stranger
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          let (icon, tone): (String, InvitationNotice.Tone) =
            stranger != nil
            ? ("exclamationmark.triangle.fill", .warning)
            : summary.cancelled ? ("xmark", .quiet) : ("calendar", .accent)
          Image(systemName: icon).font(symbol).foregroundStyle(tint(tone))
            .frame(minWidth: headingIcon).accessibilityHidden(true)
          Text(stranger.map { title("updateFrom", ["address": $0]) } ?? summary.heading)
            .foregroundStyle(colors.secondary)
            .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
          if let badge {
            Text(badge).foregroundStyle(colors.ink)
              .padding(.horizontal, 8).padding(.vertical, 2)
              .background(colors.selection, in: .rect(cornerRadius: badgeCorners))
          }
        }
        .font(heading).accessibilityElement(children: .combine)
        Text(event.summary ?? title("untitled")).font(titleFont)
          .lineHeight(.multiple(factor: titleLines))
          .strikethrough(summary.cancelled && stranger == nil).accessibilityAddTraits(.isHeader)
        details(event, summary)
        if answers {
          colors.separator.frame(height: 1)
          // Undo ends at its deadline, also before the Outbox is read again.
          TimelineView(.explicit([.distantPast, response.undoEnds])) { _ in
            response(event, summary)
          }
        }
        if let calendar, offersCalendar(event),
          let notice = addition.notice(for: event, mailbox: mailbox.address, catalog: catalog)
        {
          colors.separator.frame(height: 1)
          place(notice, event, summary, in: calendar)
        }
      }
      .modifier(surface)
      .task(id: ObjectIdentifier(reader)) {
        await addition.followChanges(reader, in: calendar, for: host, after: response)
      }
      .task(id: ObjectIdentifier(reader)) {
        await addition.follow(reader, in: calendar, for: host, after: response)
      }
      .onReceive(NotificationCenter.default.publisher(for: Self.activation)) { _ in
        // The person can have changed the permission in Settings.
        guard let calendar, response.reads > 0 else { return }
        Task { await addition.refresh(reader, in: calendar, for: host) }
      }
      .task(id: ObjectIdentifier(reader)) { await response.refresh(reader: reader, in: host) }
      .task(id: response.follows(host.outgoing)) { await response.follow(reader: reader, in: host) }
      .tint(colors.primary)
      .alert(
        title("respondAgainTitle"),
        isPresented: Binding(
          get: { response.asking != nil }, set: { if !$0 { response.asking = nil } }),
        presenting: response.asking
      ) { answer in
        Button(title("respondAgainConfirm")) { update(answer.choice, again: answer) }
        Button(catalog.text("common.cancel"), role: .cancel) { response.cancelRepeat() }
      } message: { answer in
        Text(
          title(
            "respondAgainDetail",
            [
              "provider": mailbox.invitationProvider(catalog),
              "choice": title(answer.choice.label), "name": summary.organizer,
            ]))
      }
      // Colors the alert's Cancel, which the system draws opaque. The card keeps the reader's tint.
      .tint(.primary)
    } else if reader.unreadableInvitation {
      VStack(alignment: .leading, spacing: 12) {
        Text(title("heading")).font(heading).foregroundStyle(colors.secondary)
        status(
          .init(
            "exclamationmark.triangle.fill", .warning, title("unreadable"),
            title("unreadableDetail")))
      }
      .modifier(surface)
    }
  }

  private var surface: InvitationSurface {
    InvitationSurface(font: font, inset: inset, compact: compact, color: colors.commandField)
  }

  /// The sender of an update that did not come from the organizer.
  private var stranger: String? {
    if case .stranger(_, let sender) = addition.update { sender } else { nil }
  }

  /// A change that is not the organizer's, or older than what the calendar has, asks for no answer.
  private var answers: Bool {
    switch (addition.update, response.status) {
    case (.stranger, _), (.older, .unanswered), (.older, .updated): false
    default: true
    }
  }

  private func badge(_ summary: InvitationSummary) -> String? {
    if stranger != nil { return nil }
    if summary.cancelled { return title("cancelled") }
    return switch (addition.update, response.status) {
    case (.older, _), (_, .older): title("olderVersion")
    case (.moved, _), (.deleted, _), (.accessOff, _), (.calendarGone, _), (.unsaved, _),
      (_, .updated):
      title("updated")
    default: nil
    }
  }

  private func details(_ event: MessageReader.Event, _ summary: InvitationSummary) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      row("when", summary.time.when, summary.time.organizerTime, summary.repeats, earlier(event))
      if let location = event.location, !location.isEmpty { row("where", location) }
      row("organizer", summary.organizer, event.organizerName == nil ? nil : event.organizer)
      if !event.cancelled, !event.ambiguous, !older, answers {
        if event.invites(mailbox.address) {
          let provider =
            mailbox.canSend ? mailbox.invitationProvider(catalog) : title("receiveOnly")
          row(
            "invited", title("you"),
            title("yourAddress", ["address": mailbox.address, "provider": provider]))
        } else {
          row("invited", event.guests.joined(separator: ", "), title("notYours"))
        }
      }
    }
  }

  private var older: Bool {
    if case .older = response.status { true } else { false }
  }

  /// What an update changed: the answered time, or what the calendar had.
  private func earlier(_ event: MessageReader.Event) -> String? {
    if stranger != nil { return event.cancelled ? nil : title("proposed") }
    guard !event.cancelled else { return nil }
    if case .updated(let prior) = response.status, let start = prior.start {
      let time = InvitationTime(
        start: start, end: prior.end, zone: nil, name: "", catalog: catalog, year: false)
      return title("was", ["when": time.when])
    }
    guard let was = addition.update?.was, was.start != event.start || was.end != event.end
    else { return nil }
    let one = event.recurrence != nil
    let sameDay = Calendar.autoupdatingCurrent.isDate(
      Date(timeIntervalSince1970: was.start.at / 1000),
      inSameDayAs: Date(timeIntervalSince1970: event.start.at / 1000))
    let time = InvitationTime(
      start: was.start, end: was.end, zone: nil, name: "", catalog: catalog,
      weeklyStarts: was.starts, year: false, includeDay: !one || !sameDay)
    return title(one ? "wasOneMeeting" : "was", ["when": time.when])
  }

  private func row(_ key: String, _ value: String, _ lines: String?...) -> some View {
    let label = Text(title(key)).foregroundStyle(colors.secondary)
    let content = VStack(alignment: .leading, spacing: 2) {
      Text(value)
      ForEach(lines.compactMap(\.self), id: \.self) {
        Text($0).foregroundStyle(colors.secondary)
      }
    }
    return Group {
      if size.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 2) {
          label
          content
        }
      } else {
        HStack(alignment: .top, spacing: 8) {
          label.frame(width: labelWidth, alignment: .leading)
          content
        }
      }
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private func response(
    _ event: MessageReader.Event, _ summary: InvitationSummary
  ) -> some View {
    let answerable = !event.cancelled && !event.ambiguous
    if answerable, response.busy || (response.status == nil && response.failure == nil) {
      ProgressView()
    } else {
      VStack(alignment: .leading, spacing: 10) {
        if let notice = response.notice(reader: reader, in: host) {
          status(notice, sending: response.sending)
        }
        if answerable { actions }
      }
    }
  }

  private func symbol(_ icon: String) -> Font {
    #if os(macOS)
      if icon == "calendar.badge.plus" { return .body }
    #endif
    return compact && icon == "clock" ? .subheadline : symbol
  }

  private func status(_ notice: InvitationNotice, sending: Bool = false) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Group {
        if sending {
          ProgressView().controlSize(.small).frame(width: 17)
        } else {
          Image(systemName: notice.icon).font(symbol(notice.icon))
            .foregroundStyle(tint(notice.tone))
        }
      }
      // The frames draw the lock in its own width, and the others in one column.
      .frame(minWidth: notice.icon == "lock.fill" ? nil : 17).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(notice.title).fontWeight(.semibold)
        Text(notice.detail).foregroundStyle(colors.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }

  #if os(iOS)
    private static let activation = UIApplication.didBecomeActiveNotification
    private static let settings = UIApplication.openSettingsURLString
  #else
    private static let activation = NSApplication.didBecomeActiveNotification
    private static let settings =
      "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars"
  #endif

  /// Only a meeting that can still take place, from a mailbox that is still here. Adding does not
  /// depend on the response, and `addition` itself leaves out a version that is not the newest.
  private func offersCalendar(_ event: MessageReader.Event) -> Bool {
    guard event.changesCalendar else { return false }
    if case .kept = addition.state { return true }
    // Until the status is read, a newer version can have been answered.
    guard response.status != nil || response.failure != nil else { return false }
    if response.failure == .mailbox { return false }
    guard case .pending(let entry) = response.status else { return true }
    return entry.state != .failed || entry.problem != .mailbox
  }

  /// Where the meeting is among this device's calendars. The Mac has room for the action beside it.
  private func place(
    _ notice: InvitationNotice, _ event: MessageReader.Event, _ summary: InvitationSummary,
    in calendar: InvitationCalendar
  ) -> some View {
    #if os(macOS)
      let layout = HStackLayout(spacing: MailSpacing.m)
    #else
      let layout = VStackLayout(alignment: .leading, spacing: 10)
    #endif
    return layout {
      status(notice).frame(maxWidth: .infinity, alignment: .leading)
      if acts {
        row { placeAction(in: calendar) }.disabled(addition.busy)
          .popover(isPresented: asking(sheet: false)) { prompt(event, summary, in: calendar) }
          #if os(iOS)
            .sheet(isPresented: asking(sheet: true)) { prompt(event, summary, in: calendar) }
          #endif
      }
    }
  }

  /// Nothing is left to do about an event that is gone or that a stranger wants to change.
  private var acts: Bool {
    switch addition.update {
    case .removed, .stranger: false
    default: true
    }
  }

  @ViewBuilder private func placeAction(in calendar: InvitationCalendar) -> some View {
    switch addition.state {
    case .place(.accessOff), .place(.update(.accessOff)):
      Button(title("calendar.openSettings" + Self.platform)) {
        if let url = URL(string: Self.settings) { openURL(url) }
      }
    case .place(.added), .place(.update(.moved)), .place(.update(.older)),
      .place(.update(.unsaved)), .kept:
      Button(title("calendar.show")) {
        Task {
          if let (_, event, meeting) = addition.state?.event,
            let url = await calendar.link(to: event, meeting: meeting)
          {
            openURL(url)
          }
        }
      }
    case .failed:
      Button(catalog.text("common.retry")) {
        Task { await addition.retry(reader, in: calendar, for: host) }
      }
    default:
      Button(title("calendar.offer")) {
        Task { await addition.begin(reader, in: calendar, for: host) }
      }
    }
  }

  #if os(iOS)
    private static let platform = ""
  #else
    private static let platform = "_mac"
  #endif

  private func asking(sheet: Bool) -> Binding<Bool> {
    Binding(
      get: { addition.choice != nil && sheet == Self.hasSheets(compact) },
      set: { if !$0 { addition.choice = nil } })
  }

  private static func hasSheets(_ compact: Bool) -> Bool {
    #if os(iOS)
      compact
    #else
      false
    #endif
  }

  @ViewBuilder private func prompt(
    _ event: MessageReader.Event, _ summary: InvitationSummary, in calendar: InvitationCalendar
  ) -> some View {
    if let asked = addition.choice {
      // The prompt still reads its choice while it closes, where an unwrapped binding would trap.
      let choice = Binding(
        get: { addition.choice ?? asked },
        set: { if addition.choice != nil { addition.choice = $0 } })
      let add = { _ = Task { await addition.add(reader, in: calendar, for: host) } }
      let cancel = { addition.choice = nil }
      #if os(iOS)
        InvitationCalendarPrompt(
          choice: choice, event: event, summary: summary, catalog: catalog, add: add,
          cancel: cancel, sheet: compact)
      #else
        InvitationCalendarPrompt(
          choice: choice, event: event, summary: summary, catalog: catalog, add: add,
          cancel: cancel)
      #endif
    }
  }

  private func tint(_ tone: InvitationNotice.Tone) -> Color {
    switch tone {
    case .quiet: colors.secondary
    case .accent: colors.ink
    case .warning: colors.warning
    case .destructive: colors.destructive
    }
  }

  @ViewBuilder private var actions: some View {
    switch (response.failure, response.status) {
    case (.mailbox, _) where response.choice != nil: EmptyView()
    case (.authorization, _) where imap && host.showsSignIn(to: mailbox): signInChoices
    case (.authorization, _) where host.showsSignIn(to: mailbox):
      // Signing in does not replace what a response came to, so Try Again stays.
      row {
        Button(title("signIn")) { host.startSignIn(to: mailbox) }
        Button(catalog.text("common.retry")) { update() }
      }
    case (.offline, _), (.authorization, _): retry
    case (.some, _) where response.choice != nil: choices(nil)
    case (.some, _): retry
    case (_, .unanswered), (_, .updated): choices(nil)
    case (_, .sent(let answer)):
      if case .older = addition.update {} else { choices(answer.choice) }
    case (_, .pending(let entry)): pending(entry)
    case (_, .unknown(let answer)): unknown(answer)
    case (_, .unknownElsewhere): unknown(nil)
    case (_, .receiveOnly) where host.hasSettings: mailboxSettings
    default: EmptyView()
    }
  }

  private var imap: Bool { response.provider == .imap }

  // A refused sign-in leaves every choice. The mailbox takes its password in Settings.
  @ViewBuilder private var signInChoices: some View {
    choices(nil)
    mailboxSettings
  }

  private var retry: some View {
    row { Button(catalog.text("common.retry")) { update() } }
  }

  private var mailboxSettings: some View {
    row { Button(title("mailboxSettings")) { host.startSignIn(to: mailbox) } }
  }

  @ViewBuilder private func pending(_ saved: OutboxEntry) -> some View {
    let entry = host.outbox?.shown(saved) ?? saved
    switch entry.state {
    case .failed where entry.problem == .mailbox: EmptyView()
    case .failed
    where entry.problem == .authorization && host.outbox?.signedIn(since: entry) != true
      && host.showsSignIn(to: mailbox):
      signInChoices
    case .failed: choices(nil)
    case .unknown: row { viewInOutbox }
    case .waiting, .queued, .sending, .filing:
      if let choice = entry.invitation?.choice {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) { queued(choice) }
          VStack(spacing: 8) { queued(choice) }
        }
      }
      row {
        // Try Again takes Undo's place once storage refused it.
        if entry.state == .waiting {
          Button(
            catalog.text(
              host.outgoing?.undoRefused.contains(entry.id) == true
                ? "outbox.tryAgain" : "outbox.undo")
          ) { Task { await response.undo(entry, reader: reader, in: host) } }
        }
        viewInOutbox
      }
    }
  }

  private var viewInOutbox: some View {
    Button(title("viewInOutbox")) { host.openOutbox() }
  }

  // The choices while the Outbox has the response. Undo comes before another choice.
  private func queued(_ chosen: InvitationChoice) -> some View {
    ForEach([InvitationChoice.accepted, .tentative, .declined], id: \.self) { choice in
      Button {
      } label: {
        HStack(spacing: 6) {
          if choice == chosen, response.sending { ProgressView().controlSize(.small) }
          Text(title(choice.label)).fontWeight(choice == chosen ? .semibold : quiet)
        }
        #if os(iOS)
          .frame(maxWidth: .infinity)
        #endif
      }
      .modifier(PlainAction(compact: compact, colors: colors))
      .environment(\.isEnabled, choice == chosen)
      .allowsHitTesting(false).focusable(false)
      .accessibilityRespondsToUserInteraction(false)
      .accessibilityAddTraits(choice == chosen ? .isSelected : [])
    }
  }

  private func row(@ViewBuilder _ buttons: () -> some View) -> some View {
    let buttons = buttons()
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { buttons }
      VStack(alignment: .leading, spacing: 8) { buttons }
    }
    .modifier(PlainAction(compact: compact, colors: colors))
  }

  private func unknown(_ answer: InvitationRecord?) -> some View {
    row {
      Button(title("checkAgain")) { update(check: true) }
      if let answer { Button(title("respondAgain")) { response.asking = answer } }
    }
  }

  private func choices(_ chosen: InvitationChoice?) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { buttons(chosen) }
      VStack(spacing: 8) { buttons(chosen) }
    }
    .buttonBorderShape(.capsule)
  }

  private func buttons(_ chosen: InvitationChoice?) -> some View {
    ForEach([InvitationChoice.accepted, .tentative, .declined], id: \.self) { choice in
      #if os(macOS)
        Button {
          update(choice)
        } label: {
          if choice == chosen {
            answered(choice)
          } else {
            Text(title(choice.label)).fontWeight(quiet)
          }
        }
        .buttonStyle(MacFilledStyle(tone: choice == chosen ? .primary : .secondary))
        .accessibilityLabel(title(choice == chosen ? choice.rawValue : choice.label))
        .accessibilityAddTraits(choice == chosen ? .isSelected : [])
      #else
        if choice == chosen {
          Button {
            update(choice)
          } label: {
            answered(choice).fontWeight(.semibold).foregroundStyle(.white)
              .frame(maxWidth: .infinity, minHeight: 22)
          }
          .buttonStyle(.borderedProminent).tint(colors.accent)
          .accessibilityLabel(title(choice.rawValue)).accessibilityAddTraits(.isSelected)
        } else {
          Button {
            update(choice)
          } label: {
            Text(title(choice.label)).fontWeight(quiet).foregroundStyle(colors.ink)
              .frame(maxWidth: .infinity, minHeight: 22)
          }
          .buttonStyle(.borderedProminent).tint(colors.content)
        }
      #endif
    }
  }

  private func answered(_ choice: InvitationChoice) -> some View {
    HStack(spacing: 6) {
      Image(systemName: "checkmark").font(checkmark).accessibilityHidden(true)
      Text(title(choice.label))
    }
  }

  private func update(
    _ choice: InvitationChoice? = nil, again: InvitationRecord? = nil, check: Bool = false
  ) {
    Task {
      await response.update(
        reader: reader, in: host, choice: choice, again: again, check: check)
    }
  }
}

private struct InvitationSurface: ViewModifier {
  let font: Font
  let inset: CGFloat
  let compact: Bool
  let color: Color

  func body(content: Content) -> some View {
    content.frame(maxWidth: .infinity, alignment: .leading)
      .font(font).lineHeight(.multiple(factor: compact ? 20 / 15 : 16 / 13))
      .padding(inset).background(color, in: .rect(cornerRadius: compact ? 18 : 10))
  }
}

/// A card action other than the chosen response.
private struct PlainAction: ViewModifier {
  let compact: Bool
  let colors: MailColors

  func body(content: Content) -> some View {
    #if os(iOS)
      content.fontWeight(.semibold).buttonStyle(
        OutboxCapsule(height: 36, inset: compact ? 14 : 16, ink: colors.ink, fill: colors.content))
    #else
      content.fontWeight(.medium).buttonStyle(MacFilledStyle(tone: .secondary))
    #endif
  }
}
