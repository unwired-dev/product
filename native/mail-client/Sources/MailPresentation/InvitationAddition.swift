import Accessibility
import MailDomain
import MailEngine
import SwiftUI

extension EnvironmentValues {
  /// Adds the open account's invitations to this device's calendars. Nil hides the offer.
  @Entry public var invitationCalendar: InvitationCalendar?
}

/// Whether the open invitation is in a calendar of this device, and the addition under way.
@Observable final class InvitationAddition {
  enum State: Equatable {
    /// A newer version of the meeting was answered, so this one is not offered.
    case older
    case place(InvitationCalendar.Place)
    /// The chosen calendar was removed or takes no events.
    case unavailable(calendar: String)
    case failed(Failure)
    /// The mailbox was removed from Unwired, so what the organizer changes is no longer applied.
    case kept(calendar: String, event: DeviceEvent.ID, meeting: Double?)
  }

  enum Failure: String {
    case unsaved = "failedDetail"
    case noCalendar = "noCalendarDetail"
    /// Unwired could not tell what was added or answered before, or could not record the event.
    case unfinished = "unfinishedDetail"
  }

  private struct AnsweredNewer: Error {}

  /// What the person is asked before anything is added.
  struct Choice {
    let calendars: [DeviceCalendar]
    var selected: DeviceCalendar.ID
    var calendar: DeviceCalendar? { calendars.first { $0.id == selected } }
  }

  private(set) var state: State?
  private(set) var busy = false
  var update: InvitationCalendar.Update? {
    if case .place(.update(let update)) = state { update } else { nil }
  }
  /// The calendars changed during an action, so what they have is read after it.
  @ObservationIgnored private var changed = false
  /// Counts the reads of what the calendars have. Only the latest one reaches the card.
  @ObservationIgnored private var reads = 0
  var choice: Choice?
  /// The calendar that did not save the event, for Try Again.
  @ObservationIgnored private var refused: DeviceCalendar?
  @ObservationIgnored private let announce: (String) -> Void

  init(announce: @escaping (String) -> Void = InvitationResponse.announcement) {
    self.announce = announce
  }

  /// Nothing reads before the card's status is read once, because both can ask the mail server for
  /// the same message, and the first read keeps it.
  func followChanges(
    _ reader: MessageReader, in calendar: InvitationCalendar?, for host: any InvitationHost,
    after response: InvitationResponse
  ) async {
    guard let calendar else { return }
    for await _ in await calendar.changes() where response.reads > 0 {
      await refresh(reader, in: calendar, for: host)
    }
  }

  /// Reads after each read of the card's status: what was answered decides whether this version
  /// can be added.
  func follow(
    _ reader: MessageReader, in calendar: InvitationCalendar?, for host: any InvitationHost,
    after response: InvitationResponse
  ) async {
    guard let calendar else { return }
    for await reads in Observations({ response.reads }) where reads > 0 {
      await refresh(reader, in: calendar, for: host)
    }
  }

  /// A failure stays until the meeting is in a calendar or the person acts again. An invitation that
  /// no calendar can take shows no section, so nothing is read for it.
  func refresh(
    _ reader: MessageReader, in calendar: InvitationCalendar, for host: any InvitationHost
  ) async {
    guard let event = reader.invitation, event.changesCalendar else { return }
    guard !busy else { return changed = true }
    reads += 1
    let read = reads
    let place: InvitationCalendar.Place?
    var failure: (any Error)?
    do { place = try await calendar.place(of: reader) } catch {
      place = nil
      failure = error
    }
    // Also for a copy that someone forwarded, whose status says nothing about answers. Finding them
    // can download a message, and a cancellation is not offered.
    let answered = event.cancelled ? false : try? await host.outbox?.answeredNewer(reader)
    guard !Task.isCancelled, read == reads else { return }
    guard !busy else { return changed = true }
    // Answers that cannot be read do not say that the newer one is gone.
    let older = answered ?? (state == .older)
    // The person can no longer choose, such as after Settings took the access away.
    if place?.offers != true || older { choice = nil }
    // A newer version can have been answered elsewhere, but the calendar has one here.
    if case .update(.older) = place {} else if older { return state = .older }
    // What cannot be read says nothing, neither that the meeting is in a calendar nor that it is
    // in none. Nor did a failure add nothing once another window saved the event.
    guard let place else {
      switch (failure, state?.event) {
      case (let failure as MailboxFailure, let (calendar, event, meeting)?)
      where failure == .invalidated:
        state = .kept(calendar: calendar, event: event, meeting: meeting)
      case (is InvitationCalendar.Unverified, _): state = nil
      default:
        switch state {
        case .place: state = nil
        case nil, .older, .unavailable, .failed, .kept: break
        }
      }
      return
    }
    if place.offers {
      switch state {
      case .failed, .unavailable: return
      case nil, .older, .place, .kept: break
      }
    }
    state = .place(place)
  }

  /// Asks for permission the first time, and then for the calendar.
  func begin(_ reader: MessageReader, in calendar: InvitationCalendar, for host: any InvitationHost)
    async
  {
    guard !busy else { return }
    // The person chooses anew.
    refused = nil
    await act(on: reader, in: calendar, for: host) {
      let access = await calendar.requestAccess()
      let place = try await calendar.place(of: reader)
      guard access == .on, place.offers else {
        return .place(access == .on ? place : .accessOff)
      }
      // A newer version can have been answered since the card was read.
      if try await host.outbox?.answeredNewer(reader) == true { return .older }
      let (calendars, preferred) = await calendar.calendars()
      guard let first = calendars.first(where: { $0.id == preferred }) ?? calendars.first else {
        return .failed(.noCalendar)
      }
      if host.inbox.presentation === reader.current, reader.keepsInvitation {
        self.choice = Choice(calendars: calendars, selected: first.id)
      }
      return nil
    }
  }

  /// Adds to the calendar the person chose, or to the one that failed before.
  func add(_ reader: MessageReader, in calendar: InvitationCalendar, for host: any InvitationHost)
    async
  {
    guard !busy, let chosen = choice?.calendar ?? refused, let invitation = reader.invitation
    else { return }
    choice = nil
    refused = nil
    await act(on: reader, in: calendar, for: host) {
      do {
        // A newer version can have been answered since the card was read, also while this waits.
        let outbox = host.outbox
        let check: @MainActor @Sendable () async throws -> Void = {
          if try await outbox?.answeredNewer(reader) == true { throw AnsweredNewer() }
        }
        try await check()
        return .place(
          try await calendar.add(
            reader, titled: invitation.summary ?? host.catalog.text("invitation.untitled"),
            to: chosen.id, check: check))
      } catch is AnsweredNewer {
        return .older
      } catch DeviceCalendarFailure.accessOff {
        return .place(.accessOff)
      } catch DeviceCalendarFailure.calendarUnavailable {
        return .unavailable(calendar: chosen.title)
      } catch let error as InvitationCalendar.Unverified {
        throw error
      } catch {
        self.refused = chosen
        return .failed(error as? DeviceCalendarFailure == .notSaved ? .unsaved : .unfinished)
      }
    }
  }

  /// Try Again keeps the calendar, unless none was there to choose.
  func retry(_ reader: MessageReader, in calendar: InvitationCalendar, for host: any InvitationHost)
    async
  {
    if refused == nil {
      await begin(reader, in: calendar, for: host)
    } else {
      await add(reader, in: calendar, for: host)
    }
  }

  /// Shows and says how an action of the person's ends, unless another message or meeting is open
  /// by then.
  private func act(
    on reader: MessageReader, in calendar: InvitationCalendar, for host: any InvitationHost,
    _ action: () async throws -> State?
  ) async {
    guard !busy else { return }
    busy = true
    changed = false
    let ended: State?
    do { ended = try await action() } catch is InvitationCalendar.Unverified {
      // The card can neither claim the event nor say that nothing was added.
      state = nil
      changed = true
      ended = nil
    } catch { ended = .failed(.unfinished) }
    busy = false
    // A read from before the action knows less.
    reads += 1
    guard host.inbox.presentation === reader.current, reader.keepsInvitation else { return }
    if let ended {
      state = ended
      if let event = reader.invitation,
        let notice = notice(
          for: event, mailbox: host.readerMailbox?.address ?? "", catalog: host.catalog)
      {
        announce(notice.spoken(host.catalog))
      }
    }
    if changed { await refresh(reader, in: calendar, for: host) }
  }

  func notice(
    for event: MessageReader.Event, mailbox: String, catalog: InterfaceCatalog
  ) -> InvitationNotice? {
    let summary = InvitationSummary(event, catalog: catalog)
    let organizer = summary.organizer, warning = "exclamationmark.triangle.fill"
    func text(_ key: String, _ values: [String: String] = [:]) -> String {
      catalog.text(
        "invitation.calendar." + key, values: values.merging(["name": summary.firstName]) { $1 })
    }
    return switch state {
    case nil, .older, .place(.cancelled): nil
    case .place(.nowhere):
      .init("calendar.badge.plus", .accent, text("absent"), text("absentDetail"))
    case .place(.accessOff):
      .init("lock.fill", .quiet, text("accessOff"), text("accessOffDetail"))
    case .place(.added(let calendar, _, _, here: true)):
      .init(
        "calendar", .accent, text("added", ["calendar": calendar.title]),
        catalog.text("invitation.calendar.addedDetail", values: ["name": organizer]))
    case .place(.added(let calendar, _, _, here: false)):
      .init(
        "calendar", .accent, text("already", ["calendar": calendar.title]), text("alreadyDetail"))
    case .place(.update(.moved(let moved, _, _))) where moved.meeting != nil:
      .init(
        "calendar", .accent, text("movedOne", ["calendar": moved.calendar.title]),
        text("movedOneDetail"))
    case .place(.update(.moved(let moved, _, let offline))):
      .init(
        "calendar", .accent, text("moved", ["calendar": moved.calendar.title]),
        offline
          ? text("movedOfflineDetail")
          : text(
            "movedDetail",
            [
              "when": InvitationTime(
                start: event.start, end: event.end, zone: nil, name: "", catalog: catalog,
                weeklyStarts: event.weeklyStarts, year: false
              ).when
            ]))
    case .place(.update(.removed(let calendar))):
      .init("minus.circle", .quiet, text("removed", ["calendar": calendar]), text("removedDetail"))
    case .place(.update(.older)):
      .init("info.circle", .quiet, text("newer"), text("newerDetail"))
    case .place(.update(.stranger(let event, _))):
      .init(
        warning, .warning, text("notApplied"),
        catalog.text(
          "invitation.calendar.strangerDetail",
          values: ["name": organizer, "calendar": event.calendar.title]))
    case .place(.update(.deleted)):
      .init("info.circle", .quiet, text("notApplied"), text("deletedDetail"))
    case .place(.update(.accessOff(let calendar, let was))):
      .init(
        "lock.fill", .quiet, text("notApplied"),
        text(
          "waitingDetail",
          ["calendar": calendar, "when": was.shown(beside: event, catalog: catalog)]
        ))
    case .place(.update(.calendarGone(let calendar, _))):
      .init(
        warning, .warning, text("notApplied"), text("calendarGoneDetail", ["calendar": calendar]))
    case .place(.update(.unsaved(let kept, let was))):
      .init(
        warning, .warning, text("notApplied"),
        text(
          event.cancelled ? "unsavedCancellationDetail" : "unsavedDetail",
          ["calendar": kept.calendar.title, "when": was.shown(beside: event, catalog: catalog)]))
    case .unavailable(let calendar):
      .init(
        warning, .warning, text("unavailable", ["calendar": calendar]), text("unavailableDetail"))
    case .failed(let failure):
      .init(warning, .destructive, text("failed"), text(failure.rawValue))
    case .kept(let calendar, _, _):
      .init(
        "info.circle", .quiet, text("kept"),
        text("keptDetail", ["address": mailbox, "calendar": calendar]))
    }
  }
}

extension MessageReader.Event {
  /// Whether a calendar can take the meeting or lose it.
  var changesCalendar: Bool { cancelled ? !ambiguous : fitsCalendar }
}

extension InvitationCalendar.Place {
  /// The person can add the meeting, also again after they deleted it or its calendar.
  var offers: Bool {
    switch self {
    case .nowhere, .update(.deleted), .update(.calendarGone): true
    default: false
    }
  }
}

extension InvitationCalendar.Update {
  /// What the calendar had, when the invitation changes that.
  var was: DeviceEvent? {
    switch self {
    case .moved(_, let was, _), .accessOff(_, let was), .unsaved(_, let was): was
    case .deleted(let was), .calendarGone(_, let was): was
    case .removed, .older, .stranger: nil
    }
  }
}

extension InvitationAddition.State {
  /// The event that a calendar has for the card.
  var event: (calendar: String, id: DeviceEvent.ID, meeting: Double?)? {
    switch self {
    case .place(.added(let calendar, let event, let meeting, _)): (calendar.title, event, meeting)
    case .place(.update(.moved(let event, _, _))), .place(.update(.older(let event))),
      .place(.update(.stranger(let event, _))), .place(.update(.unsaved(let event, _))):
      (event.calendar.title, event.id, event.meeting)
    case .kept(let calendar, let event, let meeting): (calendar, event, meeting)
    default: nil
    }
  }
}

extension DeviceEvent {
  /// The day, with the times when the invitation is on the same one.
  fileprivate func shown(beside event: MessageReader.Event, catalog: InterfaceCatalog) -> String {
    func day(_ time: MeetingTime) -> String {
      Date(timeIntervalSince1970: time.at / 1000).formatted(
        Date.FormatStyle(
          locale: catalog.locale, timeZone: time.allDay ? .gmt : .autoupdatingCurrent
        ).weekday(.abbreviated).day().month(.abbreviated))
    }
    return day(start) == day(event.start)
      ? InvitationTime(
        start: start, end: end, zone: nil, name: "", catalog: catalog, weeklyStarts: starts,
        year: false
      ).when : day(start)
  }
}

/// What Add to Calendar says before it adds anything: a sheet on iPhone, a popover elsewhere.
struct InvitationCalendarPrompt: View {
  @Binding var choice: InvitationAddition.Choice
  let event: MessageReader.Event
  let summary: InvitationSummary
  let catalog: InterfaceCatalog
  let add: () -> Void
  let cancel: () -> Void
  #if os(iOS)
    let sheet: Bool
    private var words: Font { sheet ? .subheadline : .footnote }
    private var factor: CGFloat { sheet ? 20 / 15 : 16 / 13 }
    @ScaledMetric(relativeTo: .body) private var value: CGFloat = 18
  #else
    private let words = Font.body
    private let factor: CGFloat = 16 / 13
  #endif
  @Environment(\.colorScheme) private var scheme
  private var colors: MailColors { MailColors(scheme: scheme) }
  private func text(_ key: String, _ values: [String: String] = [:]) -> String {
    catalog.text("invitation.calendar." + key, values: values)
  }

  var body: some View {
    #if os(macOS)
      // In Light the system's glass shows through the panel.
      // A long title scrolls, because the popover ends at the edge of the screen.
      ScrollView { popover.padding(MailSpacing.l) }.scrollBounceBehavior(.basedOnSize)
        .frame(width: 300)
        .presentationBackground(colors.panel.opacity(scheme == .dark ? 1 : 0.8))
    #else
      if sheet {
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: MailSpacing.s) {
              Button(action: cancel) { GlassSymbol(symbol: "xmark", diameter: 44) }
                .accessibilityLabel(catalog.text("common.cancel"))
              Text(text("title")).font(.headline).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
              Button(action: add) { FilledSymbol(symbol: "checkmark", enabled: true) }
                .accessibilityLabel(text("add"))
            }
            VStack(alignment: .leading, spacing: MailSpacing.m) {
              row.padding(.leading, MailSpacing.l).padding(.trailing, MailSpacing.s)
                .frame(minHeight: 52).background(colors.quiet, in: .rect(cornerRadius: 18))
              details
            }
          }
          .buttonStyle(.plain).padding(.horizontal, MailSpacing.l).padding(.top, 29)
          .padding(.bottom, MailSpacing.l)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(colors.primary)
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .modifier(DarkPresenter(scheme: scheme, fill: colors.panel))
      } else {
        ViewThatFits(in: .vertical) {
          popover.padding(MailSpacing.l)
          ScrollView { popover.padding(MailSpacing.l) }
        }
        .padding(.bottom, MailSpacing.xs).frame(width: 340)
        // The frame lets it cover the button's edge.
        .background { ArrowlessPopover(above: nil, gap: -6) }
        .modifier(DarkPresenter(scheme: scheme, fill: .black.opacity(0.6), overhang: MailSpacing.l))
      }
    #endif
  }

  private var popover: some View {
    VStack(alignment: .leading, spacing: MailSpacing.m) {
      #if os(macOS)
        Text(text("title")).font(.title3.weight(.semibold)).lineHeight(.multiple(factor: 20 / 15))
          .accessibilityAddTraits(.isHeader)
      #else
        Text(text("title")).font(.subheadline.weight(.bold)).accessibilityAddTraits(.isHeader)
      #endif
      row
      details
      HStack(spacing: MailSpacing.s) {
        Spacer(minLength: 0)
        #if os(macOS)
          Button(catalog.text("common.cancel"), action: cancel)
            .buttonStyle(MacFilledStyle(tone: .secondary)).keyboardShortcut(.cancelAction)
          Button(text("add"), action: add)
            .buttonStyle(MacFilledStyle(tone: .primary)).keyboardShortcut(.defaultAction)
        #else
          Button(catalog.text("common.cancel"), action: cancel)
            .buttonStyle(
              OutboxCapsule(height: 36, inset: MailSpacing.l, ink: colors.ink, fill: colors.quiet)
            ).keyboardShortcut(.cancelAction)
          Button(text("add"), action: add)
            .buttonStyle(
              OutboxCapsule(
                height: 36, inset: MailSpacing.l, ink: colors.accentOnFill, fill: colors.accent)
            ).keyboardShortcut(.defaultAction)
        #endif
      }
      #if os(iOS)
        .font(.footnote.weight(.semibold))
      #endif
    }
    .foregroundStyle(colors.primary)
  }

  @ViewBuilder private var details: some View {
    Group {
      Text(
        text(
          "event", ["title": event.summary ?? catalog.text("invitation.untitled"), "when": when])
      )
      .fontWeight(.semibold)
      Text(text("upkeep", ["name": summary.organizer])).foregroundStyle(colors.secondary)
      Text(text("absentDetail")).foregroundStyle(colors.secondary)
    }
    .font(words).lineHeight(.multiple(factor: factor)).fixedSize(horizontal: false, vertical: true)
  }

  private var when: String { summary.time.when }

  private var row: some View {
    #if os(macOS)
      HStack(spacing: MailSpacing.s) {
        Text(text("calendar")).foregroundStyle(colors.secondary).accessibilityHidden(true)
        CalendarPopUp(accounts: accounts, label: text("calendar"), selected: $choice.selected)
      }
    #else
      HStack(spacing: MailSpacing.s) {
        Text(text("calendar")).font(sheet ? .body : .subheadline)
          .frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
        Menu {
          // A picker in a menu drops the titles of its sections.
          ForEach(accounts, id: \.account) { account, calendars in
            Section(account.name) {
              ForEach(calendars) { calendar in
                Toggle(
                  calendar.title,
                  isOn: Binding(
                    get: { choice.selected == calendar.id },
                    set: { _ in choice.selected = calendar.id }))
              }
            }
          }
        } label: {
          HStack(spacing: 3) {
            Text(chosen)
            Image(systemName: "chevron.up.chevron.down").imageScale(.small)
              .accessibilityHidden(true)
          }
          .font(.system(size: value, weight: .semibold)).foregroundStyle(colors.ink)
          .frame(minHeight: 44).contentShape(.rect)
        }
        .accessibilityLabel(text("calendar")).accessibilityValue(chosen)
      }
    #endif
  }

  private var chosen: String { choice.calendar?.title ?? "" }

  private var accounts: [(account: DeviceCalendar.Account, calendars: [DeviceCalendar])] {
    let order = KeyPathComparator(\DeviceCalendar.title, comparator: .localizedStandard)
    return Dictionary(grouping: choice.calendars.sorted(using: order), by: \.account)
      .sorted(using: [
        KeyPathComparator(\.key.name, comparator: .localizedStandard), KeyPathComparator(\.key.id),
      ])
      .map { ($0.key, $0.value) }
  }
}

#if os(iOS)
  /// The frames' sheet and popover are the system's glass in Light, and darker than it in Dark.
  private struct DarkPresenter: ViewModifier {
    let scheme: ColorScheme
    let fill: Color
    /// Covers the edge that the system keeps for the popover's hidden arrow.
    var overhang: CGFloat = 0

    func body(content: Content) -> some View {
      if scheme == .dark {
        content.presentationBackground { fill.padding(-overhang) }
      } else {
        content
      }
    }
  }
#endif

#if os(macOS)
  /// SwiftUI's pop-up is as wide as its longest calendar, and takes no shape, menu width, title
  /// weight or text color.
  private struct CalendarPopUp: NSViewRepresentable {
    let accounts: [(account: DeviceCalendar.Account, calendars: [DeviceCalendar])]
    let label: String
    @Binding var selected: DeviceCalendar.ID

    final class Coordinator: NSObject, NSMenuDelegate {
      var selected: Binding<DeviceCalendar.ID>
      init(_ selected: Binding<DeviceCalendar.ID>) { self.selected = selected }

      @objc func choose(_ button: NSPopUpButton) {
        guard let id = button.selectedItem?.representedObject as? String else { return }
        selected.wrappedValue = id
      }

      // A title with its own color also keeps it on the highlighted row.
      func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for row in menu.items where row.representedObject != nil {
          row.attributedTitle = CalendarPopUp.title(
            row.title, color: row === item ? .selectedMenuItemTextColor : CalendarPopUp.ink)
        }
      }

      func menuDidClose(_ menu: NSMenu) { self.menu(menu, willHighlight: nil) }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selected) }

    private static let font = NSFont.systemFont(
      ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .medium)

    /// A menu draws `textColor` as the fainter label color, and dims a white that is not dynamic.
    private static let ink = NSColor(name: nil) {
      $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black
    }

    private static func title(_ name: String, color: NSColor) -> NSAttributedString {
      NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: color])
    }

    private func button(_ items: [NSMenuItem]) -> NSPopUpButton {
      let button = NSPopUpButton()
      button.font = Self.font
      for item in items { button.menu?.addItem(item) }
      return button
    }

    func makeNSView(context: Context) -> NSPopUpButton {
      let scheme = context.environment.colorScheme
      let items = accounts.flatMap { account, calendars in
        let heading = NSMenuItem.sectionHeader(title: account.name)
        heading.attributedTitle = Self.title(
          account.name, color: NSColor(MailColors(scheme: scheme).menuHeading))
        return [heading]
          + calendars.map {
            let item = NSMenuItem(title: $0.title, action: nil, keyEquivalent: "")
            item.representedObject = $0.id
            item.attributedTitle = Self.title($0.title, color: Self.ink)
            return item
          }
      }
      let button = button(items)
      button.menu?.minimumWidth = 220
      button.menu?.delegate = context.coordinator
      button.borderShape = .capsule
      // The popover's own appearance is vibrant, which dims the title.
      button.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      button.lineBreakMode = .byTruncatingTail
      button.target = context.coordinator
      button.action = #selector(Coordinator.choose)
      button.setAccessibilityLabel(label)
      return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
      context.coordinator.selected = $selected
      button.select(button.itemArray.first { $0.representedObject as? String == selected })
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context)
      -> CGSize?
    {
      let title = nsView.selectedItem?.title ?? ""
      var size = button([NSMenuItem(title: title, action: nil, keyEquivalent: "")])
        .intrinsicContentSize
      size.width = min(size.width, proposal.width ?? .infinity)
      return size
    }
  }
#endif
