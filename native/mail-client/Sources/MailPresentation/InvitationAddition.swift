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
    case place(InvitationCalendar.Place)
    /// The chosen calendar was removed or takes no events.
    case unavailable(calendar: String)
    case failed
  }

  /// What the person is asked before anything is added.
  struct Choice {
    let calendars: [DeviceCalendar]
    var selected: DeviceCalendar.ID
  }

  private(set) var state: State?
  private(set) var busy = false
  var choice: Choice?
  /// The calendar that did not save the event, for Try Again.
  @ObservationIgnored private var refused: DeviceCalendar.ID?
  @ObservationIgnored private let announce: (String) -> Void

  init(announce: @escaping (String) -> Void = InvitationResponse.announcement) {
    self.announce = announce
  }

  func follow(_ reader: MessageReader, in calendar: InvitationCalendar?) async {
    guard let calendar else { return }
    let changes = await calendar.changes()
    await refresh(reader, in: calendar)
    for await _ in changes { await refresh(reader, in: calendar) }
  }

  /// A failure stays until the meeting is in a calendar or the person acts again.
  func refresh(_ reader: MessageReader, in calendar: InvitationCalendar) async {
    guard !busy else { return }
    // What cannot be read says nothing yet. Adding reads it again before it changes a calendar.
    let place = (try? await calendar.place(of: reader)) ?? .nowhere
    guard !busy, !Task.isCancelled else { return }
    if place == .nowhere, state == .failed { return }
    if place == .nowhere, case .unavailable = state { return }
    state = .place(place)
  }

  /// Asks for permission the first time, and then for the calendar.
  func begin(_ reader: MessageReader, in calendar: InvitationCalendar, catalog: InterfaceCatalog)
    async
  {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    let access = await calendar.requestAccess()
    do {
      let place = try await calendar.place(of: reader)
      guard access == .on, place == .nowhere else {
        return end(.place(access == .on ? place : .accessOff), reader, catalog)
      }
    } catch { return end(.failed, reader, catalog) }
    let (calendars, preferred) = await calendar.calendars()
    guard let first = calendars.first(where: { $0.id == preferred }) ?? calendars.first else {
      return end(.failed, reader, catalog)
    }
    choice = Choice(calendars: calendars, selected: first.id)
  }

  /// Adds to the calendar the person chose, or to the one that failed before.
  func add(_ reader: MessageReader, in calendar: InvitationCalendar, catalog: InterfaceCatalog)
    async
  {
    guard !busy, let id = choice?.selected ?? refused, let invitation = reader.invitation else {
      return
    }
    let name = choice?.calendars.first { $0.id == id }?.title
    busy = true
    choice = nil
    refused = nil
    defer { busy = false }
    do {
      let place = try await calendar.add(
        reader, titled: invitation.summary ?? catalog.text("invitation.untitled"), to: id)
      end(.place(place), reader, catalog)
    } catch DeviceCalendarFailure.accessOff {
      end(.place(.accessOff), reader, catalog)
    } catch DeviceCalendarFailure.calendarUnavailable {
      end(name.map(State.unavailable) ?? .failed, reader, catalog)
    } catch {
      refused = id
      end(.failed, reader, catalog)
    }
  }

  /// Try Again keeps the calendar, unless none was there to choose.
  func retry(_ reader: MessageReader, in calendar: InvitationCalendar, catalog: InterfaceCatalog)
    async
  {
    if refused == nil {
      await begin(reader, in: calendar, catalog: catalog)
    } else {
      await add(reader, in: calendar, catalog: catalog)
    }
  }

  private func end(_ state: State, _ reader: MessageReader, _ catalog: InterfaceCatalog) {
    self.state = state
    guard let event = reader.invitation else { return }
    let organizer = InvitationSummary(event, catalog: catalog).organizer
    if let notice = notice(organizer: organizer, catalog: catalog) {
      announce(notice.spoken(catalog))
    }
  }

  func notice(organizer: String, catalog: InterfaceCatalog) -> InvitationNotice? {
    func text(_ key: String, _ values: [String: String] = [:]) -> String {
      catalog.text("invitation.calendar." + key, values: values)
    }
    return switch state {
    case nil: nil
    case .place(.nowhere):
      .init("calendar.badge.plus", .accent, text("absent"), text("absentDetail"))
    case .place(.accessOff):
      .init("lock.fill", .quiet, text("accessOff"), text("accessOffDetail"))
    case .place(.added(let calendar, _, here: true)):
      .init(
        "calendar", .accent, text("added", ["calendar": calendar.title]),
        text("addedDetail", ["name": organizer]))
    case .place(.added(let calendar, _, here: false)):
      .init(
        "calendar", .accent, text("already", ["calendar": calendar.title]), text("alreadyDetail"))
    case .unavailable(let calendar):
      .init(
        "exclamationmark.triangle.fill", .warning, text("unavailable", ["calendar": calendar]),
        text("unavailableDetail"))
    case .failed:
      .init(
        "exclamationmark.triangle.fill", .destructive, text("failed"), text("failedDetail"))
    }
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
      popover.padding(MailSpacing.l).frame(width: 300).presentationBackground(colors.panel)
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
        .presentationDetents([.medium, .large]).calendarSheet(colors)
      } else {
        ViewThatFits(in: .vertical) {
          popover.padding(MailSpacing.l)
          ScrollView { popover.padding(MailSpacing.l) }
        }
        .frame(width: 340)
        .background { ArrowlessPopover(above: nil, gap: MailSpacing.s) }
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
      Picker(selection: $choice.selected) {
        ForEach(accounts, id: \.name) { account in
          Section(account.name) {
            ForEach(account.calendars) { Text($0.title).tag($0.id) }
          }
        }
      } label: {
        Text(text("calendar")).foregroundStyle(colors.secondary)
      }
      .pickerStyle(.menu).fixedSize()
    #else
      HStack(spacing: MailSpacing.s) {
        Text(text("calendar")).font(sheet ? .body : .subheadline)
          .frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
        Menu {
          // A picker in a menu drops the titles of its sections.
          ForEach(accounts, id: \.name) { account in
            Section(account.name) {
              ForEach(account.calendars) { calendar in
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
          .font(.system(.body, weight: .semibold)).foregroundStyle(colors.ink)
          .frame(minHeight: 44).contentShape(.rect)
        }
        .accessibilityLabel(text("calendar")).accessibilityValue(chosen)
      }
    #endif
  }

  private var chosen: String {
    choice.calendars.first { $0.id == choice.selected }?.title ?? ""
  }

  /// Two accounts can each have a calendar with the same title.
  private var accounts: [(name: String, calendars: [DeviceCalendar])] {
    let order = KeyPathComparator(\DeviceCalendar.title, comparator: .localizedStandard)
    return Dictionary(grouping: choice.calendars.sorted(using: order), by: \.account)
      .sorted(using: KeyPathComparator(\.key, comparator: .localizedStandard))
      .map { ($0.key, $0.value) }
  }
}
