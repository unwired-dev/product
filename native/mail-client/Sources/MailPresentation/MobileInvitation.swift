import Accessibility
import Foundation
import MailDomain
import MailEngine
import Observation

/// Keep the organizer clock separate from the device clock, including date changes.
struct InvitationTime {
  let when: String
  let organizerTime: String?

  init(
    start: MeetingTime, end: MeetingTime?, zone: String?, name: String,
    catalog: InterfaceCatalog, device: TimeZone = .autoupdatingCurrent,
    weeklyStarts: [Double]? = nil, year: Bool = true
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
      func time(_ date: Date) -> String { date.formatted(style.hour().minute()) }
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
      ?? describe(local, includeDay: true)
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
    let style = Date.FormatStyle(locale: catalog.locale, timeZone: device).hour().minute()
    guard let last else {
      return catalog.text(
        "invitation.dateTime", values: ["date": day, "time": first.formatted(style)])
    }
    return catalog.text(
      "invitation.timeRange",
      values: ["date": day, "start": first.formatted(style), "end": last.formatted(style)])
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
  @ObservationIgnored private let announce: (String) -> Void

  init(
    status: InvitationStatus? = nil, provider: DeliveryProvider? = nil,
    announce: @escaping (String) -> Void = {
      // The pressed button or the alert closes, and VoiceOver's new focus would cut this short.
      var text = AttributedString($0)
      text.accessibilitySpeechAnnouncementPriority = .high
      AccessibilityNotification.Announcement(text).post()
    }
  ) {
    self.status = status
    self.provider = provider
    self.announce = announce
  }

  /// The Outbox still has work to do for this response.
  var underWay: Bool {
    guard failure == nil, case .pending(let entry) = status else { return false }
    return entry.state != .failed && entry.state != .unknown
  }

  // A response keeps its own outcome, and a read must not replace the card under its open alert.
  private var free: Bool { !busy && choice == nil && asking == nil }

  /// Reads the status, and again after each commit to the mailbox and each action. One read ends
  /// before the next begins. A read stays due until one that began later reaches the card, so what
  /// changes while the card is not free is read as soon as it is.
  func refresh(reader: MessageReader, in scene: MobileScene) async {
    let changes = Observations { () -> [Int?]? in
      guard self.free else { return nil }
      // A row with a revision refuses reads until its reader has followed the commit. The Inbox's
      // first page lists rows without one, whose reader follows nothing.
      let inbox = scene.inbox, row = inbox.selected
      guard let row, row.readerRevision == nil else { return [self.actions, inbox.readings] }
      let coverage = inbox.snapshot?.coverage.first { $0.scope == row.id.thread.scope }
      return [self.actions, inbox.readings, coverage?.revision]
    }
    var seen: [Int?]?
    for await change in changes {
      guard let change, change != seen else { continue }
      if await reread(reader: reader, in: scene) { seen = change }
    }
  }

  /// Leaves the card as it is until the status is known, so that the person can act meanwhile.
  /// Returns whether the read reached the card.
  private func reread(reader: MessageReader, in scene: MobileScene) async -> Bool {
    guard free, scene.inbox.presentation === reader else { return false }
    let started = actions
    let next = await Result { try await current(reader: reader, in: scene) }
    guard actions == started, asking == nil, !Task.isCancelled, scene.inbox.presentation === reader
    else { return false }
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
    speak(reader: reader, in: scene, acted: false)
    return true
  }

  private func current(
    reader: MessageReader, in scene: MobileScene
  ) async throws -> InvitationStatus {
    if let outbox = scene.outbox {
      provider = outbox.deliveryProvider(reader)
      return try await outbox.invitationStatus(reader)
    }
    // The local transcript can read invitations but never submit or queue a reply.
    try await reader.requireCurrent()
    guard let mailbox = scene.readerMailbox, let event = reader.invitation else {
      return .unavailable
    }
    return mailbox.canSend && event.invites(mailbox.address) ? .unanswered : .unavailable
  }

  /// Shows the Outbox's progress while a response is on its way.
  func follow(reader: MessageReader, in scene: MobileScene) async {
    while underWay, (try? await Task.sleep(for: .seconds(1))) != nil {
      guard !busy, let outbox = scene.outbox else { continue }
      let next = await Result { try await outbox.invitationStatus(reader) }
      guard !busy, !Task.isCancelled, scene.inbox.presentation === reader else { continue }
      do { status = try next.get() } catch { failure = error as? DeliveryFailure ?? .locked }
      speak(reader: reader, in: scene, acted: false)
    }
  }

  /// VoiceOver hears how each action of the person's ends, also when that changes nothing, and
  /// any other change, but not what the card opens with.
  private func speak(reader: MessageReader, in scene: MobileScene, acted: Bool) {
    guard scene.inbox.presentation === reader, let mailbox = scene.readerMailbox,
      let event = reader.invitation,
      let notice = notice(
        event, summary: InvitationSummary(event, catalog: scene.catalog), mailbox: mailbox.address,
        provider: mailbox.providerLabel ?? mailbox.address, catalog: scene.catalog)
    else { return }
    if acted || said != nil && said != notice { announce(notice.spoken(scene.catalog)) }
    said = notice
  }

  /// Cancelling the alert sends nothing, and shows what changed while it was open.
  func cancelRepeat() {
    asking = nil
    actions += 1
  }

  /// Acts for the person. `again` is the unknown response that they agreed to repeat.
  func update(
    reader: MessageReader, in scene: MobileScene, choice: InvitationChoice? = nil,
    again: InvitationRecord? = nil, check: Bool = false
  ) async {
    guard !busy, scene.inbox.presentation === reader, scene.readerMailbox != nil,
      reader.invitation != nil
    else { return }
    actions += 1
    busy = true
    failure = nil
    self.choice = choice
    defer {
      busy = false
      if failure == nil { self.choice = nil }
      speak(reader: reader, in: scene, acted: true)
    }
    do {
      let next: InvitationStatus
      if let outbox = scene.outbox, choice != nil || check {
        provider = outbox.deliveryProvider(reader)
        if let choice {
          next = try await outbox.respond(choice, to: reader, again: again)
        } else {
          next = try await outbox.checkResponse(reader)
        }
      } else {
        next = try await current(reader: reader, in: scene)
        guard choice == nil && !check else { throw DeliveryFailure.offline }
      }
      guard scene.inbox.presentation === reader else { return }
      status = next
    } catch {
      // A check that fails leaves delivery as unknown as it was.
      guard scene.inbox.presentation === reader, !check else { return }
      let reason = error as? DeliveryFailure
      if let choice, reason == nil || again != nil {
        // Storage can fail after the provider took the response, so its record decides.
        let recorded = try? await scene.outbox?.invitationStatus(reader)
        guard scene.inbox.presentation === reader else { return }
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

  func notice(
    _ event: MessageReader.Event, summary: InvitationSummary, mailbox: String, provider: String,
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
    let server = ["server": text("mailServer")]
    let variant = self.provider == .microsoft ? "_microsoft" : ""
    let authentication = InvitationNotice(
      warning, .warning, text("authentication" + variant, ["provider": provider]),
      text("authenticationDetail" + variant, ["address": mailbox]))
    let removed = InvitationNotice(
      warning, .destructive, text("refused"), text("removedDetail", ["address": mailbox]))
    switch (failure, choice) {
    case (nil, _): break
    case (.offline, _):
      return .init(
        "wifi.slash", .quiet, text("offline"), text("offlineDetail"))
    case (.authorization, _): return authentication
    case (.mailbox, .some): return removed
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
      let time = Date(timeIntervalSince1970: (answer.at ?? 0) / 1000)
        .formatted(Date.FormatStyle(locale: catalog.locale).hour().minute())
      return .init(
        "checkmark.circle.fill", .accent, text(answer.choice.rawValue),
        imap
          ? text("sentDetail_imap", server.merging(["time": time]) { $1 })
          : text("sentDetail", ["provider": provider, "name": summary.organizer, "time": time]))
    case .unknown(let answer), .unknownElsewhere(let answer):
      return .init(
        warning, .warning, text("unknown"),
        text("unknownDetail", ["provider": provider, "choice": label(answer.choice)]))
    case .pending(let entry):
      let choice = entry.invitation.map { label($0.choice) } ?? ""
      switch entry.state {
      case .waiting, .queued:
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
        case .authorization: authentication
        case .mailbox: removed
        default: .init(warning, .destructive, text("refused"), text("refusedDetail_imap", server))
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

extension MessageReader.Event {
  /// The invited addresses. Organizers often list themselves as an attendee too.
  var guests: [String] {
    attendees.filter { $0.lowercased() != organizer.lowercased() }
  }
}

extension InvitationChoice {
  fileprivate var label: String {
    switch self {
    case .accepted: "accept"
    case .tentative: "maybe"
    case .declined: "decline"
    }
  }
}

#if os(iOS)
  import SwiftUI

  struct MobileInvitation: View {
    let reader: MessageReader
    let scene: MobileScene
    let mailbox: InboxConnection
    let compact: Bool
    @State private var response = InvitationResponse()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    private var colors: MailColors { MailColors(scheme: scheme) }
    private var catalog: InterfaceCatalog { scene.catalog }
    private func title(_ key: String, _ values: [String: String] = [:]) -> String {
      catalog.text("invitation." + key, values: values)
    }

    var body: some View {
      if let event = reader.invitation {
        let summary = InvitationSummary(event, catalog: catalog)
        let badge = badge(summary)
        VStack(alignment: .leading, spacing: 12) {
          HStack(spacing: 8) {
            Image(systemName: summary.cancelled ? "xmark" : "calendar")
              .font(compact ? .callout : .subheadline)
              .foregroundStyle(summary.cancelled ? colors.secondary : colors.ink)
              .frame(minWidth: 20).accessibilityHidden(true)
            Text(summary.heading).foregroundStyle(colors.secondary)
              .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
            if let badge {
              Text(badge).foregroundStyle(colors.ink)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(
                  colors.selection, in: .rect(cornerRadius: 8))
            }
          }
          .font(.footnote.weight(.semibold)).accessibilityElement(children: .combine)
          Text(event.summary ?? title("untitled")).font(
            compact ? .headline : .subheadline.weight(.bold)
          )
          .lineHeight(.multiple(factor: compact ? 22 / 17 : 18 / 15))
          .strikethrough(summary.cancelled).accessibilityAddTraits(.isHeader)
          details(event, summary)
          colors.separator.frame(height: 1)
          response(event, summary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(compact ? .subheadline : .footnote)
        .lineHeight(.multiple(factor: compact ? 20 / 15 : 16 / 13))
        .padding(14).background(colors.commandField, in: .rect(cornerRadius: compact ? 16 : 10))
        .task { await response.refresh(reader: reader, in: scene) }
        .task(id: response.underWay) { await response.follow(reader: reader, in: scene) }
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
                "provider": mailbox.providerLabel ?? mailbox.address,
                "choice": title(answer.choice.label), "name": summary.organizer,
              ]))
        }
        // Colors the alert's Cancel, which the system draws opaque. The card keeps the reader's tint.
        .tint(.primary)
      }
    }

    private func badge(_ summary: InvitationSummary) -> String? {
      if summary.cancelled { return title("cancelled") }
      return switch response.status {
      case .updated: title("updated")
      case .older: title("olderVersion")
      default: nil
      }
    }

    private func details(_ event: MessageReader.Event, _ summary: InvitationSummary) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        row("when", summary.time.when, summary.time.organizerTime, summary.repeats, earlier)
        if let location = event.location, !location.isEmpty { row("where", location) }
        row("organizer", summary.organizer, event.organizerName == nil ? nil : event.organizer)
        if !event.cancelled, !event.ambiguous, !older {
          if event.invites(mailbox.address) {
            let provider =
              mailbox.canSend ? mailbox.providerLabel : title("receiveOnly")
            row(
              "invited", title("you"),
              provider.map { title("yourAddress", ["address": mailbox.address, "provider": $0]) }
                ?? mailbox.address)
          } else {
            row("invited", event.guests.joined(separator: ", "), title("notYours"))
          }
        }
      }
    }

    private var older: Bool {
      if case .older = response.status { true } else { false }
    }

    private var earlier: String? {
      guard case .updated(let prior) = response.status, let start = prior.start else { return nil }
      let time = InvitationTime(
        start: start, end: prior.end, zone: nil, name: "", catalog: catalog, year: false)
      return title("was", ["when": time.when])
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
            label.frame(width: compact ? 76 : 80, alignment: .leading)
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
          if let notice = response.notice(
            event, summary: summary, mailbox: mailbox.address,
            provider: mailbox.providerLabel ?? mailbox.address, catalog: catalog)
          {
            status(notice)
          }
          if answerable { actions }
        }
      }
    }

    private func status(_ notice: InvitationNotice) -> some View {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: notice.icon).font(.subheadline).foregroundStyle(tint(notice.tone))
          .frame(minWidth: compact ? 18 : 17).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(notice.title).fontWeight(.semibold)
          Text(notice.detail).foregroundStyle(colors.secondary)
        }
      }
      .accessibilityElement(children: .combine)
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
      case (.offline, _), (.authorization, _): Button(catalog.text("common.retry")) { update() }
      case (.some, _) where response.choice != nil: choices(nil)
      case (.some, _): Button(catalog.text("common.retry")) { update() }
      case (_, .unanswered), (_, .updated): choices(nil)
      case (_, .sent(let answer)): choices(answer.choice)
      case (_, .pending(let entry)) where entry.state == .failed && entry.problem != .mailbox:
        choices(nil)
      case (_, .unknown(let answer)): unknown(answer)
      case (_, .unknownElsewhere): unknown(nil)
      default: EmptyView()
      }
    }

    private func unknown(_ answer: InvitationRecord?) -> some View {
      let buttons = Group {
        Button(title("checkAgain")) { update(check: true) }
        if let answer { Button(title("respondAgain")) { response.asking = answer } }
      }
      return ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { buttons }
        VStack(alignment: .leading, spacing: 8) { buttons }
      }
      .fontWeight(.semibold)
      .buttonStyle(
        OutboxCapsule(height: 36, inset: compact ? 14 : 16, ink: colors.ink, fill: colors.content))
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
        if choice == chosen {
          Button {
            update(choice)
          } label: {
            Label(title(choice.label), systemImage: "checkmark")
              .fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 22)
          }
          .buttonStyle(.borderedProminent).tint(colors.accent)
          .accessibilityLabel(title(choice.rawValue)).accessibilityAddTraits(.isSelected)
        } else {
          Button {
            update(choice)
          } label: {
            Text(title(choice.label)).fontWeight(.semibold).foregroundStyle(colors.ink)
              .frame(maxWidth: .infinity, minHeight: 22)
          }
          .buttonStyle(.borderedProminent).tint(colors.content)
        }
      }
    }

    private func update(
      _ choice: InvitationChoice? = nil, again: InvitationRecord? = nil, check: Bool = false
    ) {
      Task {
        await response.update(
          reader: reader, in: scene, choice: choice, again: again, check: check)
      }
    }
  }
#endif
