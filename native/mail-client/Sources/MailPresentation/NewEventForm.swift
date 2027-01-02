import MailDomain
import SwiftUI

/// The sheet that adds an event: full width on iPhone, a centered panel on iPad and the Mac.
struct NewEventForm: View {
  private enum Main { case add, tryAgain, signIn }

  @Bindable var event: NewEvent
  @FocusState private var naming: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var type

  #if os(macOS)
    private let phone = false
    private let scale: CGFloat = 1
    private let note = Font.subheadline
  #else
    private let phone = UIDevice.current.userInterfaceIdiom == .phone
    private let scale = MailScale.ipadList
    private let note = Font.footnote
  #endif
  private var words: Font { phone ? .body : scale == 1 ? MailType.standard.body : .subheadline }

  private var colors: MailColors { MailColors(scheme: scheme) }
  private var page: CalendarPage { event.page }
  private var catalog: InterfaceCatalog { page.catalog }
  private func text(_ key: String, _ values: [String: String] = [:]) -> String {
    catalog.text("calendar.newEvent." + key, values: values)
  }

  private var main: Main {
    event.needsSignIn ? .signIn : event.isUnconfirmed ? .tryAgain : .add
  }

  var body: some View {
    ScrollView {
      Group { if phone { sheet } else { panel } }.disabled(event.isSaving)
    }
    .scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
    .foregroundStyle(colors.primary)
    .interactiveDismissDisabled(event.isSaving)
    .onAppear { naming = true }
    .onChange(of: event.message) {
      if let message = event.message { AccessibilityNotification.Announcement(message).post() }
    }
    #if os(macOS)
      .frame(width: 480).fixedSize(horizontal: false, vertical: true)
      .presentationBackground { colors.panel.overlay(colors.sheetGlassShade) }
    #else
      .calendarSheet(colors)
      .presentationDragIndicator(phone ? .visible : .hidden)
      // A little lower than the largest sheet, it stays inset from the screen's edges.
      .presentationDetents(phone && !type.isAccessibilitySize ? [.fraction(0.985)] : [.large])
      // The panel does not reach the home indicator.
      .ignoresSafeArea(.container, edges: phone ? [] : .bottom)
      .presentationSizing(.form.fitted(horizontal: !phone, vertical: !phone))
    #endif
  }

  // MARK: Layouts

  private var panel: some View {
    VStack(alignment: .leading, spacing: MailSpacing.m * scale) {
      Text(text("title")).font(scale == 1 ? MailType.standard.title3Emphasized : .headline)
        .accessibilityAddTraits(.isHeader)
      fields.background(colors.quiet, in: .rect(cornerRadius: MailRadius.card * scale))
      notes
      HStack(spacing: MailSpacing.s * scale) {
        Spacer(minLength: 0)
        Button(closing) { dismiss() }
          .buttonStyle(PanelButton(primary: false, scale: scale, colors: colors))
          .keyboardShortcut(.cancelAction)
        mainButton
          .buttonStyle(PanelButton(primary: true, scale: scale, colors: colors))
          .keyboardShortcut(.defaultAction)
      }
      .padding(.top, 6 * scale)
    }
    .padding(MailSpacing.xxl * scale)
    #if os(iOS)
      // The system adds the 20pt of its home indicator to the height of an iPad sheet.
      .padding(.bottom, -20)
      // A narrow window leaves it less.
      .frame(idealWidth: 552, maxWidth: 552)
    #endif
  }

  @ViewBuilder private var sheet: some View {
    #if os(iOS)
      VStack(alignment: .leading, spacing: 14) {
        ZStack {
          Text(text("title")).font(.headline).accessibilityAddTraits(.isHeader)
          HStack {
            Button {
              dismiss()
            } label: {
              GlassSymbol(symbol: "xmark", diameter: 44)
            }
            .buttonStyle(.plain).accessibilityLabel(closing)
            Spacer()
            if main == .add {
              mainButton.buttonStyle(.plain)
            } else {
              mainButton.buttonStyle(CalendarButton(tone: .primary, colors: colors))
            }
          }
        }
        // Larger words would run into the buttons.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        fields.background(colors.content, in: .rect(cornerRadius: MailRadius.mailboxGroup))
        notes.padding(.horizontal, MailSpacing.l)
      }
      .padding(.horizontal, MailSpacing.l).padding(.top, 29).padding(.bottom, MailSpacing.l)
    #endif
  }

  /// Closing undoes nothing once the event can have been added.
  private var closing: String {
    catalog.text(event.isUnconfirmed ? "calendar.close" : "common.cancel")
  }

  private var mainButton: some View {
    // A press does what the button said, although the account can change before its task runs.
    let main = main
    return Button {
      Task {
        if main == .signIn { await event.signIn() } else { await event.add() }
      }
    } label: {
      switch main {
      case .add:
        #if os(iOS)
          if phone {
            FilledSymbol(symbol: "checkmark", enabled: event.isValid)
          } else {
            Text(text("add"))
          }
        #else
          Text(text("add"))
        #endif
      case .tryAgain: Text(catalog.text("common.retry"))
      case .signIn: Text(catalog.text("calendar.signIn"))
      }
    }
    .accessibilityLabel(mainName)
    .disabled(main != .signIn && !event.isValid)
    .opacity(event.isSaving ? 0 : 1).accessibilityHidden(event.isSaving)
    .overlay { if event.isSaving { ProgressView().controlSize(phone ? .regular : .small) } }
  }

  private var mainName: String {
    switch main {
    case .add: text("add")
    case .tryAgain: catalog.text("common.retry")
    case .signIn: catalog.text("calendar.signIn")
    }
  }

  // MARK: Fields

  private var inset: CGFloat { phone ? MailSpacing.l : MailSpacing.m * scale }

  private var fields: some View {
    VStack(spacing: 0) {
      HStack(spacing: MailSpacing.m) {
        Text(text("name")).frame(
          width: phone && !type.isAccessibilitySize ? 82 : nil, alignment: .leading
        )
        .accessibilityHidden(true)
        if scale == 1, event.isLocked {
          // AppKit draws a disabled field paler than the other values.
          Text(event.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel(text("name")).accessibilityValue(event.title)
        } else {
          TextField(
            text("name"), text: $event.title, prompt: Text(catalog.text("calendar.untitled"))
          )
          .textFieldStyle(.plain).multilineTextAlignment(phone ? .leading : .trailing)
          .focused($naming).submitLabel(.done)
          .foregroundStyle(phone || event.isLocked ? ink : colors.secondary)
          .accessibilityLabel(text("name"))
        }
      }
      .frame(minHeight: phone ? 48 : 40 * scale)
      row("allDay", height: phone ? 56 : 44 * scale) {
        Toggle(text("allDay"), isOn: $event.allDay).labelsHidden().toggleStyle(.switch)
          .tint(colors.accent)
          #if os(macOS)
            // AppKit keeps the thumb of a disabled switch as bright.
            .opacity(event.isLocked ? 0.5 : 1)
          #endif
      }
      row("starts") { picker("starts", $event.start) }
      row("ends") { picker("ends", $event.end) }
      row("calendar") { choice }
    }
    .font(words).foregroundStyle(ink).padding(.horizontal, inset).disabled(event.isLocked)
  }

  private var ink: Color { event.isLocked ? colors.disabledText : colors.primary }

  private func row(
    _ key: String, height: CGFloat? = nil, @ViewBuilder control: () -> some View
  ) -> some View {
    // The largest text leaves no room for a name beside its control.
    let layout =
      type.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: MailSpacing.s))
      : AnyLayout(HStackLayout(spacing: MailSpacing.s))
    return layout {
      Text(text(key)).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
      control().layoutPriority(1)
    }
    .padding(.vertical, type.isAccessibilitySize ? MailSpacing.s : 0)
    .frame(minHeight: height ?? (phone ? 52 : 40 * scale))
    .overlay(alignment: .top) { colors.separator.frame(height: 1) }
  }

  @ViewBuilder private func picker(_ key: String, _ date: Binding<Date>) -> some View {
    if event.isLocked {
      // A disabled system picker has other colors than the other values.
      HStack(spacing: MailSpacing.xs) {
        #if os(macOS)
          Text(
            format(
              date.wrappedValue, .init(date: .numeric, time: event.allDay ? .omitted : .shortened)))
        #else
          capsule(format(date.wrappedValue, .init(date: .abbreviated)))
          if !event.allDay { capsule(format(date.wrappedValue, .init(time: .shortened))) }
        #endif
      }
      .accessibilityElement(children: .ignore).accessibilityLabel(text(key))
      .accessibilityValue(
        format(
          date.wrappedValue,
          .init(date: .abbreviated, time: event.allDay ? .omitted : .shortened)))
    } else {
      #if os(macOS)
        MacDateField(
          name: text(key), date: date, hasTime: !event.allDay, calendar: event.clock,
          color: colors.secondary
        )
        // The field keeps room for the border that it does not draw.
        .padding(.trailing, -3)
      #else
        DatePicker(
          text(key), selection: date,
          displayedComponents: event.allDay ? [.date] : [.date, .hourAndMinute]
        )
        .labelsHidden().datePickerStyle(.compact)
        .environment(\.locale, catalog.locale).environment(\.calendar, event.clock)
        .environment(\.timeZone, event.clock.timeZone)
      #endif
    }
  }

  private func format(_ date: Date, _ style: Date.FormatStyle) -> String {
    var style = style
    style.locale = catalog.locale
    style.calendar = event.clock
    style.timeZone = event.clock.timeZone
    return date.formatted(style)
  }

  #if os(iOS)
    private func capsule(_ value: String) -> some View {
      Text(value).padding(.horizontal, MailSpacing.m).frame(minHeight: 34)
        .background(colors.control, in: .capsule)
    }
  #endif

  // MARK: Calendar

  @ViewBuilder private var choice: some View {
    let chosen = event.calendars.first { $0.id == event.calendar }.map(name) ?? ""
    let label = HStack(spacing: MailSpacing.m * scale) {
      Text(chosen).fontWeight(phone ? .regular : .medium)
        .lineLimit(type.isAccessibilitySize ? nil : 1).truncationMode(.middle)
        .foregroundStyle(phone || event.isLocked ? ink : colors.secondary)
      let size: CGFloat = phone ? 22 : 16 * scale
      Image(systemName: "chevron.up.chevron.down")
        .font(.system(size: phone ? 12.3 : 10 * scale, weight: phone ? .light : .bold))
        .foregroundStyle(colors.primary).frame(width: size, height: size)
        .background(colors.control, in: .circle).opacity(event.isLocked ? 0.5 : 1)
        .accessibilityHidden(true)
    }
    #if os(iOS)
      .frame(minHeight: 44)
    #endif
    .contentShape(.rect)
    if event.isLocked {
      // A disabled menu is paler than the other values.
      label.accessibilityElement(children: .ignore)
        .accessibilityLabel(text("calendar")).accessibilityValue(chosen)
    } else {
      Menu {
        ForEach(page.sources) { source in
          let calendars = event.calendars.filter { $0.id.connection == source.id }
          if !calendars.isEmpty {
            // A picker in a menu drops the titles of its sections.
            Section(catalog.source(source.connection.address)) {
              ForEach(calendars) { calendar in
                Toggle(
                  event.title(of: calendar),
                  isOn: Binding(
                    get: { event.calendar == calendar.id },
                    set: { _ in event.calendar = calendar.id }
                  ))
              }
            }
          }
        }
      } label: {
        label
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
      .accessibilityLabel(text("calendar")).accessibilityValue(chosen)
    }
  }

  /// Calendars of two accounts are told apart by their addresses, also once one is disconnected.
  private func name(_ calendar: PersonalCalendar) -> String {
    let title = event.title(of: calendar)
    let isOnlyAccount = page.sources.map(\.id) == [calendar.id.connection]
    // The ID of an account's own calendar is its address already.
    if title != calendar.name, isOnlyAccount || calendar.id.calendar == calendar.account {
      return title
    }
    return isOnlyAccount
      ? text("calendarName", ["calendar": title])
      : catalog.text(
        "calendar.eventCalendar", values: ["calendar": title, "address": calendar.account])
  }

  // MARK: Notes

  @ViewBuilder private var notes: some View {
    if let message = event.message {
      Text(message).font(phone ? note : words).foregroundStyle(colors.destructive)
        .fixedSize(horizontal: false, vertical: true)
    }
    Text(event.note).font(note).foregroundStyle(colors.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// Cancel and Add below the panel's fields.
private struct PanelButton: ButtonStyle {
  let primary: Bool
  let scale: CGFloat
  let colors: MailColors
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(scale == 1 ? MailType.standard.body : .subheadline)
      .fontWeight(primary ? .semibold : .regular)
      .foregroundStyle(primary ? colors.accentOnFill : colors.primary)
      .padding(.horizontal, MailSpacing.m * scale).frame(minHeight: 28 * scale)
      .background(
        primary ? colors.accent : colors.quiet,
        in: .rect(cornerRadius: MailRadius.control * scale)
      )
      .compositingGroup().opacity(!enabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
      .contentShape(.rect)
      #if os(iOS)
        .touchTarget(height: 28 * scale)
      #endif
  }
}

#if os(macOS)
  /// AppKit's date field without its border, as the other rows' values. A click opens its calendar.
  private struct MacDateField: NSViewRepresentable {
    let name: String
    @Binding var date: Date
    let hasTime: Bool
    let calendar: Calendar
    let color: Color

    func makeCoordinator() -> Coordinator { Coordinator(date: $date) }

    func makeNSView(context: Context) -> NSDatePicker {
      let field = NSDatePicker()
      field.datePickerStyle = .textField
      field.presentsCalendarOverlay = true
      field.isBordered = false
      field.isBezeled = false
      field.drawsBackground = false
      field.font = .systemFont(ofSize: NSFont.systemFontSize)
      field.target = context.coordinator
      field.action = #selector(Coordinator.change)
      field.setAccessibilityLabel(name)
      return field
    }

    func updateNSView(_ field: NSDatePicker, context: Context) {
      context.coordinator.date = $date
      field.locale = calendar.locale
      field.calendar = calendar
      field.timeZone = calendar.timeZone
      field.datePickerElements = hasTime ? [.yearMonthDay, .hourMinute] : .yearMonthDay
      field.textColor = NSColor(color)
      field.isEnabled = context.environment.isEnabled
      if field.dateValue != date { field.dateValue = date }
    }

    func sizeThatFits(_ size: ProposedViewSize, nsView: NSDatePicker, context: Context) -> CGSize? {
      nsView.fittingSize
    }

    final class Coordinator: NSObject {
      var date: Binding<Date>
      init(date: Binding<Date>) { self.date = date }
      @objc func change(_ field: NSDatePicker) { date.wrappedValue = field.dateValue }
    }
  }
#endif
