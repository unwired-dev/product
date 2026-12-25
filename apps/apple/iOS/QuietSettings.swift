#if REGISTRATION || PILOT_TESTING
  import AppleAdapters
  import MailDomain
  import MailEngine
  import MailPresentation
  import Network
  import SwiftUI
  #if PILOT_TESTING
    import MailScenarios
  #endif

  struct QuietGroups: View {
    private typealias Row = QuietSettings.Row
    let account: MailboxScope.Account
    let profile: String
    let profiles: [(id: String, name: String)]
    let regular: Bool
    // Nil until the system reports the permission.
    let allowed: Bool?
    @Binding var failed: Bool
    @State private var model: QuietSettings?
    @State private var offline = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var device: PreferenceStore.Device {
      UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
    }

    var body: some View {
      VStack(alignment: .leading, spacing: regular ? 22 : 24) {
        if let model {
          let schedule = [
            Row(.quietEnabled, profile: profile), Row(.quietStart, profile: profile),
            Row(.quietEnd, profile: profile),
          ]
          let interruptions = profiles.map { Row(.quietUntil, profile: $0.id) }
          group("notifications.quietSchedule", rows: schedule, model: model)
          group("notifications.interruptions", rows: interruptions, model: model, sample: true)
        }
      }
      .privacySensitive()
      .animation(reduceMotion ? nil : .default, value: model?.resolved)
      .task(id: phase) {
        guard phase == .active else { return }
        if model == nil {
          do {
            #if REGISTRATION
              guard let adapter = ApplicationSession.shared.adapter else {
                throw SessionFailure.unavailable
              }
              let store = PreferenceStore(adapter, account: account, device: device)
            #else
              let store = try await QuietSample.store(
                account: account, profile: profile, device: device)
            #endif
            model = QuietSettings(
              store: store, profile: profile, profiles: profiles.map(\.id)
            ) {
              #if REGISTRATION
                await ApplicationSession.shared.refresh?.updateNotifications()
              #endif
            }
          } catch { if !Task.isCancelled { failed = true } }
        }
        await model?.load()
      }
      .onChange(of: model?.failed) {
        if model?.failed == true { failed = true; model?.failed = false }
      }
      #if REGISTRATION
        .task {
          for await path in NWPathMonitor() { offline = path.status == .unsatisfied }
        }
        .onReceive(NotificationCenter.default.publisher(for: PreferenceStore.inboxChanged)) { _ in
          Task { await model?.load() }
        }
      #endif
    }

    private func name(_ row: Row) -> String {
      switch row.field {
      case .quietStart: text("notifications.starts")
      case .quietEnd: text("notifications.ends")
      case .quietUntil: profiles.first { $0.id == row.profile }?.name ?? ""
      default: text("notifications.quietSchedule")
      }
    }

    private func group(
      _ title: String, rows: [Row], model: QuietSettings, sample: Bool = false
    ) -> some View {
      let conflicts = rows.filter { model.selection($0)?.competing != nil }
      return VStack(alignment: .leading, spacing: regular ? 22 : 24) {
        ForEach(conflicts) { row in
          if let conflict = conflict(row, model: model) {
            QuietConflictCard(conflict: conflict, regular: regular) { choice in
              model.choose(choice, for: row, observed: conflict.selection, offline: offline)
            }.disabled(model.saving(row))
              .padding(.top, regular ? -13 : -14)
          }
        }
        accountGroup(text(title), regular: regular) {
          ForEach(rows) { row in
            if row != rows.first { Divider() }
            if let conflict = conflict(row, model: model) {
              conflict.versions(regular: regular)
            } else if let selection = model.selection(row), let value = model.value(row) {
              QuietControl(
                name: name(row), value: value, pending: model.waiting(row), regular: regular
              ) { choice in
                model.choose(choice, for: row, observed: selection, offline: offline)
              }
              .disabled(allowed != true || model.saving(row))
            }
          }
          if sample {
            SampleNotification(allowed: allowed, regular: regular)
              .overlay(alignment: .top) { AccountColors().separator.frame(height: 1) }
          }
        }
      }
    }

    private func conflict(_ row: Row, model: QuietSettings) -> QuietConflict? {
      guard let selection = model.selection(row), let other = selection.competing,
        let edit = selection.edit, let otherEdit = selection.otherEdit
      else { return nil }
      return QuietConflict(
        name: name(row), selection: selection, other: other, edit: edit, otherEdit: otherEdit,
        device: device)
    }
  }

  private struct SampleNotification: View {
    let allowed: Bool?
    let regular: Bool
    @AppStorage("dev.unwired.notification-previews") private var previews = true
    @State private var failed = false

    var body: some View {
      // The iPhone frames leave this row without a symbol.
      SettingsRow(
        title: text("notifications.previewSample"), icon: regular ? "bell" : nil,
        detail: allowed == false ? text("notifications.previewNotAllowed") : nil, regular: regular
      ) {
        Button(text("notifications.preview")) { Task { await post() } }
          .buttonStyle(QuietButton(colors: AccountColors(), regular: regular))
          .disabled(allowed != true)
          .accessibilityLabel(text("notifications.previewSample"))
      }
      .frame(minHeight: regular ? 55 : 62)
      .alert(text("notifications.sampleFailed"), isPresented: $failed) {
        Button(text("common.ok")) {}
      }
    }

    // The banner is the confirmation.
    private func post() async {
      do {
        try await AppleSession.postSample(
          title: previews ? text("notifications.sampleSender") : "",
          body: text(previews ? "notifications.sampleSubject" : "notifications.newMail"))
      } catch { failed = true }
    }
  }

  private func wallTime(_ minutes: Int) -> Date {
    Date(timeIntervalSince1970: Double(minutes * 60))
  }

  private func quietValue(
    _ value: PreferenceStore.Choice, regular: Bool, comparing: Bool = false
  ) -> String {
    switch value {
    case .quietEnabled(let enabled):
      return text(enabled ? "notifications.enabled" : "notifications.disabled")
    case .quietStart(let minutes), .quietEnd(let minutes):
      var style = Date.FormatStyle.dateTime.hour().minute().locale(interfaceLocale)
      style.timeZone = .gmt
      return wallTime(minutes).formatted(style)
    case .quietUntil(let until):
      guard let until else { return text("notifications.quiet") }
      let end = Date(timeIntervalSince1970: until / 1000)
      if end <= .now {
        guard comparing, until > 0 else { return text("notifications.notify") }
        let time = end.formatted(
          .dateTime.day().month().year().hour().minute().locale(interfaceLocale))
        return text("notifications.quietUntil", ["time": time])
      }
      let time = end.formatted(
        .dateTime.weekday(regular ? .abbreviated : .wide).hour().minute().locale(interfaceLocale))
      return text("notifications.quietUntil", ["time": time])
    default: return ""
    }
  }

  private struct QuietControl: View {
    let name: String
    let value: PreferenceStore.Choice
    let pending: Bool
    let regular: Bool
    let choose: (PreferenceStore.Choice) -> Void
    private let colors = AccountColors()

    var body: some View {
      let waiting = pending ? text("notifications.waiting") : nil
      switch value {
      case .quietEnabled(let enabled):
        Toggle(isOn: Binding(get: { enabled }, set: { choose(.quietEnabled($0)) })) {
          HStack(spacing: MailSpacing.m) {
            if !regular {
              Image(systemName: "clock").foregroundStyle(colors.ink)
                .frame(minWidth: 24).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
              Text(name)
              Text(text("notifications.quietScheduleDetail"))
                .font(.footnote).foregroundStyle(colors.secondary)
                .fixedSize(horizontal: false, vertical: true)
              if let waiting { Text(waiting).font(.footnote).foregroundStyle(colors.secondary) }
            }
          }
        }.frame(minHeight: regular ? 61 : 86)
      case .quietStart(let minutes), .quietEnd(let minutes):
        SettingsRow(title: name, detail: waiting, regular: regular) {
          // A fixed date and zone keep every local minute selectable on a clock-change day.
          let date = Binding<Date>(
            get: { wallTime(minutes) },
            set: { newDate in
              let time = Calendar(identifier: .gregorian).dateComponents(in: .gmt, from: newDate)
              if let hour = time.hour, let minute = time.minute {
                let next = hour * 60 + minute
                if next != minutes {
                  choose(value == .quietStart(minutes) ? .quietStart(next) : .quietEnd(next))
                }
              }
            })
          DatePicker(name, selection: date, displayedComponents: .hourAndMinute)
            .labelsHidden().environment(\.timeZone, .gmt).datePickerStyle(.compact)
        }
      case .quietUntil(let until):
        Menu {
          QuietMenu(name: name, until: until, regular: regular) { end in
            choose(.quietUntil(end.timeIntervalSince1970 * 1000))
          }
        } label: {
          SettingsRow(
            title: name, icon: "person.crop.rectangle.stack", detail: waiting, regular: regular
          ) {
            Text(quietValue(value, regular: regular))
          }
        }.buttonStyle(.plain)
      default: EmptyView()
      }
    }
  }

  private struct QuietMenu: View {
    let name: String
    let until: Double?
    let regular: Bool
    let choose: (Date) -> Void

    var body: some View {
      let now = Date.now
      let end = until.map { Date(timeIntervalSince1970: $0 / 1000) }
      let calendar = Calendar.current
      Section {
        Button(text(regular ? "notifications.oneHour_ipad" : "notifications.oneHour")) {
          choose(.now.addingTimeInterval(3600))
        }
        if let evening = calendar.nextDate(
          after: now, matching: DateComponents(hour: 18), matchingPolicy: .nextTime)
        {
          Button(
            text(
              "notifications.until", ["time": evening.formatted(date: .omitted, time: .shortened)])
          ) {
            choose(evening)
          }
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
          let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow)
        {
          Button(text(regular ? "notifications.tomorrow_ipad" : "notifications.tomorrow")) {
            choose(morning)
          }
        }
        if let end, end > now {
          let time = end.formatted(.dateTime.weekday(.wide).hour().minute().locale(interfaceLocale))
          Toggle(text("notifications.until", ["time": time]), isOn: .constant(true))
        }
      } header: {
        Text(text("notifications.quiet"))
      }
      if end.map({ $0 > now }) ?? true {
        Section {
          Button(text("notifications.endQuiet"), role: .destructive) {
            choose(Date(timeIntervalSince1970: 0))
          }
        } header: {
          Text(text("notifications.quietDetail", ["profile": name]))
        }
      }
    }
  }

  private struct QuietConflict {
    let name: String
    let selection: QuietSettings.Selection
    let other: QuietSettings.Choice
    let edit: PreferenceStore.Edit
    let otherEdit: PreferenceStore.Edit
    let device: PreferenceStore.Device

    var title: String {
      switch other {
      case .quietStart: text("notifications.startConflict")
      case .quietEnd: text("notifications.endConflict")
      case .quietUntil: text("notifications.quietConflict", ["profile": name])
      default: text("notifications.scheduleConflict")
      }
    }

    var localName: String {
      text(device == .ipad ? "revocation.thisIpad" : "revocation.thisIphone")
    }

    var otherName: String {
      guard let kind = otherEdit.device else { return text("notifications.otherDevice") }
      return text("revocation.kind_" + kind.rawValue)
    }

    @ViewBuilder func versions(regular: Bool) -> some View {
      version(otherName, choice: other, edit: otherEdit, regular: regular)
      if case .quietUntil = other { Divider() }
      version(
        text("notifications.local_" + device.rawValue), choice: selection.choice,
        edit: edit, regular: regular)
    }

    @ViewBuilder private func version(
      _ device: String, choice: QuietSettings.Choice,
      edit: PreferenceStore.Edit, regular: Bool
    ) -> some View {
      let date = edit.date.formatted(
        .dateTime.weekday().day().month(.abbreviated).locale(interfaceLocale))
      let time = edit.date.formatted(.dateTime.hour().minute().locale(interfaceLocale))
      let changed = text(
        edit.offline ? "notifications.changedOffline" : "notifications.changed",
        ["date": date, "time": time])
      let title = text("notifications.version", ["field": name, "device": device])
      let profile: Bool = if case .quietUntil = choice { true } else { false }
      let row = SettingsRow(
        title: title, icon: profile ? "person.crop.rectangle.stack" : nil,
        detail: changed, regular: regular
      ) {
        Text(quietValue(choice, regular: false, comparing: true))
          .multilineTextAlignment(.trailing)
          .fixedSize(horizontal: false, vertical: true)
      }
      if profile && !regular {
        row.labeledContentStyle(QuietVersionStyle())
      } else {
        row
      }
    }
  }

  /// On iPhone the change date wraps before the Profile's Quiet value.
  private struct QuietVersionStyle: LabeledContentStyle {
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeBody(configuration: Configuration) -> some View {
      if typeSize.isAccessibilitySize {
        VStack(alignment: .leading) {
          configuration.label
          configuration.content
        }
      } else {
        HStack(spacing: MailSpacing.m) {
          configuration.label.frame(minWidth: 122, alignment: .leading)
          configuration.content.layoutPriority(1)
        }
      }
    }
  }

  private struct QuietConflictCard: View {
    let conflict: QuietConflict
    let regular: Bool
    let choose: (QuietSettings.Choice) -> Void
    private let colors = AccountColors()

    var body: some View {
      HStack(alignment: .top, spacing: regular ? 11 : 10) {
        Image(systemName: regular ? "exclamationmark.triangle.fill" : "clock.arrow.circlepath")
          .font(regular ? .subheadline : .body)
          .foregroundStyle(regular ? colors.warning : colors.secondary)
          .frame(width: regular ? 21 : 24, height: regular ? 21 : 24).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: MailSpacing.m) {
          VStack(alignment: .leading, spacing: 2) {
            if regular {
              Text(conflict.title).fontWeight(.semibold).foregroundStyle(colors.primary)
                .lineHeight(.multiple(factor: 19 / 15))
                .accessibilityAddTraits(.isHeader)
            } else {
              FilledText(
                text: conflict.title, style: .body,
                font: .systemFont(ofSize: 17, weight: .semibold),
                lineHeight: 22, color: colors.primary, isHeader: true)
            }
            Text(text("notifications.conflictDetail")).font(.footnote)
              .lineHeight(.multiple(factor: (regular ? 17 : 18) / 13))
              .foregroundStyle(colors.secondary)
          }.fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: regular ? 38 : nil, alignment: .topLeading)
          if regular {
            VStack(alignment: .leading, spacing: 9) { actions }
          } else {
            ViewThatFits(in: .horizontal) {
              HStack(spacing: MailSpacing.s) { actions }.fixedSize()
              VStack(alignment: .leading, spacing: MailSpacing.s) { actions }
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, MailSpacing.l).padding(.vertical, regular ? 15 : 16)
      .background(colors.quiet, in: .rect(cornerRadius: regular ? 12 : 22))
    }

    @ViewBuilder private var actions: some View {
      keep(conflict.localName, choice: conflict.selection.choice, primary: true)
      keep(conflict.otherName, choice: conflict.other, primary: false)
    }

    private func keep(_ name: String, choice: QuietSettings.Choice, primary: Bool) -> some View {
      Button {
        choose(choice)
      } label: {
        Text(text("notifications.keep", ["device": name]))
          .font(.subheadline.weight(regular && !primary ? .regular : .semibold))
          .foregroundStyle(primary ? colors.accentOnFill : colors.primary)
          .padding(.horizontal, regular ? 14 : 16)
          .frame(minHeight: regular ? 32 : 40)
          .background(
            primary ? colors.accent : colors.quiet,
            in: .rect(cornerRadius: regular ? 7 : 20)
          )
          .touchTarget(height: regular ? 32 : 40)
      }.buttonStyle(.plain)
    }
  }
#endif

#if PILOT_TESTING
  /// The Settings pilot uses the same local queue and merge as the registered app.
  enum QuietSample {
    static var selected: String? { UserDefaults.standard.string(forKey: "QuietFixture") }

    static func store(
      account: MailboxScope.Account, profile: String, device: PreferenceStore.Device
    ) async throws
      -> PreferenceStore
    {
      let sync = ScenarioPreferences.Sync()
      let here = ScenarioPreferences(sync: sync)
      let calendar = Calendar.current
      let date =
        calendar.date(from: DateComponents(year: 2025, month: 11, day: 8, hour: 10, minute: 12))
        ?? .now
      let stamp = date.timeIntervalSince1970 * 1000
      let local = PreferenceStore(here, account: account, device: device, now: { stamp + 180_000 })
      let mac = PreferenceStore(
        ScenarioPreferences(sync: sync), account: account, device: .mac, now: { stamp })
      let monday =
        calendar.nextDate(
          after: .now, matching: DateComponents(hour: 8, weekday: 2),
          matchingPolicy: .nextTime) ?? .now
      try await local.selection(.quietEnabled, profile: profile, setting: .quietEnabled(true))
      try await local.synchronize(.inbox, profile: profile)
      let expired = selected == "expired"
      if selected == "profile" || selected == "schedule" || selected == "menu" || selected == nil
        || expired
      {
        try await mac.selection(
          .quietUntil, profile: "work",
          setting: .quietUntil(expired ? stamp + 3_600_000 : monday.timeIntervalSince1970 * 1000))
        try await mac.synchronize(.inbox, profile: "work")
      }
      if selected == "schedule" {
        try await mac.selection(.quietEnd, profile: profile, setting: .quietEnd(420))
        try await mac.synchronize(.inbox, profile: profile)
      }
      if ["pending", "schedule", "confirmed"].contains(selected ?? "") {
        try await local.selection(
          .quietEnd, profile: profile, setting: .quietEnd(450), offline: true)
      }
      if ["pending", "profile", "confirmed", "expired"].contains(selected ?? "") {
        try await local.selection(
          .quietUntil, profile: "work", setting: .quietUntil(expired ? stamp + 7_200_000 : 0),
          offline: true)
      }
      here.offline = selected == "pending"
      if !here.offline {
        for id in [profile, "work"] { try await local.synchronize(.inbox, profile: id) }
      }
      return PreferenceStore(here, account: account, device: device)
    }
  }
#endif
