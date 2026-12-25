#if REGISTRATION || PILOT_TESTING || os(macOS)
  import AppleAdapters
  import MailDomain
  import MailEngine
  import MailPresentation
  import SwiftUI
  #if PILOT_TESTING
    import MailScenarios
  #endif

  /// This installation's one error reporting choice, with or without a Product Account.
  #if PILOT_TESTING
    let errorReporting = ReportingSettings(
      ReportingPolicy(ScenarioReporting(UserDefaults.standard.string(forKey: "ReportingFixture"))))
  #else
    let errorReporting = ReportingSettings(ReportingPolicy(AppleReporting()))
  #endif

  /// The first group of Privacy & Data, which opens the choice.
  struct ReportingGroup: View {
    let catalog: InterfaceCatalog
    let regular: Bool
    let open: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let title = catalog.text("errorReporting.title")
      let value = errorReporting.state.map {
        catalog.text($0.enabled ? "errorReporting.statusOn" : "errorReporting.statusOff")
      }
      Card(title: title, regular: regular) {
        Button(action: open) {
          #if os(iOS)
            SettingsRow(title: title, regular: regular) {
              Disclosure(value: value, regular: regular)
            }.frame(minHeight: 52)
          #else
            HStack(spacing: MailSpacing.s) {
              Text(title)
              Spacer()
              if let value {
                Text(value).fontWeight(.medium).foregroundStyle(MailColors(scheme: scheme).rowValue)
              }
              Image(systemName: "chevron.right").font(.body.weight(.semibold))
                .frame(width: 8).foregroundStyle(MailColors(scheme: scheme).rowChevron)
                .accessibilityHidden(true)
            }.frame(minHeight: 40).contentShape(.rect)
          #endif
        }.buttonStyle(.plain)
      }
      .onAppear { errorReporting.refresh() }
    }
  }

  /// Turns error reporting on or off and deletes this installation's uploaded reports.
  struct ReportingPage: View {
    let catalog: InterfaceCatalog
    let regular: Bool
    var signedOut = false
    /// What the open confirmation asks about.
    @State private var confirming: ReportingState?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var reporting: ReportingSettings { errorReporting }
    private var colors: MailColors { MailColors(scheme: scheme) }

    #if os(iOS)
      private var groupSpacing: CGFloat { regular ? 21.5 : 21 }
      private var spacing: CGFloat { regular ? 7 : MailSpacing.s }
      private var inset: CGFloat { regular ? 14 : 16 }
      private var shareHeight: CGFloat { regular ? 52 : 56 }
      private let rowHeight: CGFloat = 52
    #else
      private let groupSpacing = MailSpacing.s
      private let spacing = MailSpacing.s
      private let inset = MailSpacing.m
      private let shareHeight: CGFloat = 44
      private let rowHeight: CGFloat = 40
    #endif

    private func text(_ key: String) -> String { catalog.text("errorReporting." + key) }

    var body: some View {
      let deletion = reporting.state?.deletion ?? .idle
      VStack(alignment: .leading, spacing: groupSpacing) {
        group("title") {
          card { share }
          note(shareNote)
        }
        group("whatIsShared") { note(text("sharedDetails")) }
        group("uploaded") {
          if deletion.outstanding || deletion == .complete {
            card { Text(text(deletion.rawValue + "Title")).frame(minHeight: rowHeight) }
            note(text(deletion.rawValue + "Description"))
            if deletion.outstanding { card { check(deletion) } }
          } else {
            card { delete(available: reporting.state != nil && deletion != .missing) }
            if deletion != .missing { note(text("deleteExplanation")) }
            note(text("missing"))
          }
        }
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: deletion)
      .onAppear { reporting.refresh() }
      .onChange(of: deletion) {
        guard deletion.outstanding || deletion == .complete else { return }
        AccessibilityNotification.Announcement(text(deletion.rawValue + "Title")).post()
      }
      // Another window can change the choice under an open confirmation.
      .onChange(of: reporting.state?.generation) { confirming = nil }
      .alert(
        text("confirmTitle"),
        isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
        presenting: confirming
      ) { observed in
        Button(text("confirmDelete"), role: .destructive) {
          Task { await reporting.deleteReports(observed: observed) }
        }
        Button(catalog.text("common.cancel"), role: .cancel) {}
      } message: { _ in
        Text(text("confirmMessage"))
      }
    }

    private var shareNote: String {
      guard let state = reporting.state else { return text("unavailable") }
      if reporting.refused {
        return catalog.text(
          "remoteContent.notSaved",
          values: [
            "setting": text("title"), "choice": text(state.enabled ? "statusOn" : "statusOff"),
          ])
      }
      return text(state.enabled ? "on" : signedOut ? "signedOut" : "off")
    }

    private var share: some View {
      #if os(iOS)
        let title = text(regular ? "share" : "share_iphone")
      #else
        let title = text("share")
      #endif
      let choice = Toggle(
        title,
        isOn: Binding(
          get: { reporting.state?.enabled == true },
          set: {
            reporting.setEnabled($0)
            // Every refused attempt says so, also one after another.
            if reporting.refused { AccessibilityNotification.Announcement(shareNote).post() }
          }))
      let available = reporting.state?.deletion.outstanding == false
      return HStack {
        Text(title).opacity(available ? 1 : 0.45).accessibilityHidden(true)
        Spacer()
        #if os(iOS)
          // The system draws the switch 2pt past its frame.
          choice.labelsHidden().tint(colors.accent).padding(.trailing, 2)
        #else
          // The switch brightens its tint against the card.
          choice.labelsHidden().toggleStyle(.switch)
            .tint(colors.accent.mix(with: .black, by: scheme == .light ? 0.125 : 0.02))
        #endif
      }
      .frame(minHeight: shareHeight)
      .disabled(!available)
    }

    private func delete(available: Bool) -> some View {
      Button(role: .destructive) {
        confirming = reporting.state
      } label: {
        // A disabled plain button halves its label. The frames show 45%.
        row(text("delete")).foregroundStyle(colors.destructive).opacity(available ? 1 : 0.9)
      }
      .buttonStyle(.plain).disabled(!available)
    }

    private func check(_ deletion: DeletionPhase) -> some View {
      let action =
        deletion == .pending && regular ? "pendingAction_regular" : deletion.rawValue + "Action"
      return Button {
        Task { await reporting.flush() }
      } label: {
        HStack {
          row(text(reporting.checking ? "checking" : action))
          if reporting.checking { ProgressView().controlSize(.small).accessibilityHidden(true) }
        }.foregroundStyle(colors.ink)
      }
      .buttonStyle(.plain).disabled(reporting.checking)
    }

    private func row(_ title: String) -> some View {
      Text(title).frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
        .contentShape(.rect)
    }

    private func group<Content: View>(_ key: String, @ViewBuilder content: () -> Content)
      -> some View
    {
      VStack(alignment: .leading, spacing: spacing) {
        Text(text(key))
          #if os(iOS)
            .font((regular ? Font.footnote : .subheadline).weight(.semibold))
            .frame(minHeight: regular ? nil : 20)
          #else
            .font(.subheadline.weight(.semibold)).frame(height: 24, alignment: .bottom)
          #endif
          .foregroundStyle(colors.secondary).padding(.leading, inset)
          .accessibilityAddTraits(.isHeader)
        content()
      }
    }

    @ViewBuilder private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View
    {
      #if os(iOS)
        accountGroup(nil, regular: regular, content: content)
      #else
        content().frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, inset)
          .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
      #endif
    }

    private func note(_ value: String) -> some View {
      Group {
        #if os(iOS)
          FilledText(
            text: value, style: regular ? .footnote : .subheadline, lineHeight: regular ? 16 : 20,
            color: colors.secondary)
        #else
          Text(value).font(.subheadline).foregroundStyle(colors.secondary)
            .fixedSize(horizontal: false, vertical: true)
        #endif
      }
      .padding(.leading, inset)
      #if os(iOS)
        // The Mac's wider caption tracking needs the room to break lines as the frames do.
        .padding(.trailing, inset)
      #endif
    }
  }
#endif
