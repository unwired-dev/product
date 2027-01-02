#if REGISTRATION || PILOT_TESTING
  import AppleAdapters
  import AuthenticationServices
  import MailDomain
  import MailEngine
  import MailPresentation
  import SwiftUI
  import UserNotifications
  #if PILOT_TESTING
    import MailScenarios
  #endif

  #if REGISTRATION
    private var catalog: InterfaceCatalog { ApplicationSession.shared.catalog }
  #else
    private let catalog = InterfaceCatalog()
  #endif

  func text(_ key: String, _ values: [String: String] = [:], count: Int? = nil) -> String {
    catalog.text(key, count: count, values: values)
  }

  var interfaceLocale: Locale { catalog.locale }

  /// The shared clock, which leaves the hour unpadded.
  func clock(_ date: Date, zone: TimeZone = .current) -> String { catalog.clock(date, zone: zone) }
  func clock(_ date: Date, on day: Date.FormatStyle) -> String { catalog.clock(date, on: day) }

  // A pushed Settings page can remain visible while its parent is offscreen.
  // Resolve the shared palette against the visible control's current traits.
  @dynamicMemberLookup
  struct AccountColors {
    subscript(dynamicMember key: KeyPath<MailColors, Color> & Sendable) -> Color {
      Color(
        uiColor: UIColor { @Sendable traits in
          let palette = MailColors(scheme: traits.userInterfaceStyle == .dark ? .dark : .light)
          return UIColor(palette[keyPath: key])
        })
    }
  }

  struct QuietButton: ButtonStyle {
    let colors: AccountColors
    let regular: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      let height: CGFloat = regular ? 32 : 36
      return configuration.label
        .foregroundStyle(enabled ? colors.primary : colors.disabledText)
        .padding(.horizontal, 14).padding(.vertical, 4).frame(minHeight: height)
        .background(
          enabled ? colors.quiet : colors.disabledFill, in: .rect(cornerRadius: regular ? 7 : 6)
        )
        .opacity(configuration.isPressed ? 0.6 : 1)
        .touchTarget(height: height)
    }
  }

  // The frames fade a disabled default button, where the system turns it grey.
  private struct AccentButton: ButtonStyle {
    let colors: AccountColors
    var regular = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      configuration.label
        .padding(.horizontal, regular ? 14 : 16).frame(minHeight: regular ? 32 : 44)
        .background(colors.accent, in: .rect(cornerRadius: regular ? 8 : 22))
        .compositingGroup()
        .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
        .padding(.vertical, 6).contentShape(.rect).padding(.vertical, -6)
    }
  }

  // A page behind another page cannot show an alert, so only the visible one does.
  private struct PageStatus: ViewModifier {
    let busy: Bool
    @Binding var failed: Bool
    let retry: () -> Void
    var failureMessage = text("registration.setupFailed")
    @State private var visible = false

    func body(content: Content) -> some View {
      content
        .disabled(busy)
        .overlay {
          if busy {
            ProgressView(text("registration.connecting")).padding().background(
              .regularMaterial, in: .rect(cornerRadius: 16))
          }
        }
        // Closing the page does not clear the failure, so the next page shows it.
        .alert(
          failureMessage,
          isPresented: Binding(get: { failed && visible }, set: { _ in })
        ) {
          Button(text("common.retry")) {
            failed = false
            retry()
          }
          Button(text("common.cancel"), role: .cancel) { failed = false }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
  }

  private struct RemovalDialog: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let action: String
    let message: String
    let perform: () -> Void

    func body(content: Content) -> some View {
      content.confirmationDialog(title, isPresented: $isPresented) {
        Button(action, role: .destructive, action: perform)
      } message: {
        Text(message)
      }
    }
  }

  #if REGISTRATION
    private struct SeparateStorage: View {
      private let session = ApplicationSession.shared
      @State private var confirming = false
      @State private var choosing = false

      var body: some View {
        if session.mobile.startupFailure != nil && AppleSession.canSeparate {
          Button(text("native.separateStorage")) { confirming = true }
            .disabled(choosing)
            .alert(text("native.separateTitle"), isPresented: $confirming) {
              Button(text("native.separateStorage")) {
                choosing = true
                Task {
                  defer { choosing = false }
                  await session.useSeparateStorage()
                }
              }
              Button(text("common.cancel"), role: .cancel) {}
            } message: {
              Text(text("native.separateWarning"))
            }
        }
      }
    }
  #endif

  /// A whole window with one way on. The frames center it on the screen, not in its safe area.
  struct MobileRetry: View {
    let title: String
    let symbol: String
    var message: String?
    let retry: () -> Void
    @ScaledMetric(relativeTo: .title3) private var symbolSize: CGFloat = 29

    var body: some View {
      let colors = AccountColors()
      let pad = UIDevice.current.userInterfaceIdiom == .pad
      GeometryReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            Image(systemName: symbol).font(.system(size: symbolSize))
              .frame(minWidth: 36, minHeight: pad ? 33 : 36)
              .accessibilityHidden(true)
            Text(title).font(pad ? .headline : .title3.weight(.semibold))
              .accessibilityAddTraits(.isHeader)
              .padding(.top, 20)
            if let message {
              Text(message).font(.subheadline)
                .lineHeight(.multiple(factor: (pad ? 18.0 : 20) / 15))
                .frame(maxWidth: 300).padding(.top, pad ? 7 : 6)
            }
            Button(action: retry) {
              Text(text("common.retry")).font(.footnote).foregroundStyle(colors.primary)
                .padding(.horizontal, pad ? 12 : 16).frame(minHeight: 44)
                .background(colors.quiet, in: .rect(cornerRadius: MailRadius.control))
            }
            .buttonStyle(.plain).padding(.top, pad ? 30 : 28)
            #if REGISTRATION
              SeparateStorage().padding(.top, MailSpacing.l)
            #endif
          }
          .multilineTextAlignment(.center).foregroundStyle(colors.secondary)
          .padding(.horizontal, MailSpacing.xxl)
          .padding(.top, max(0, proxy.safeAreaInsets.bottom - proxy.safeAreaInsets.top))
          .padding(.bottom, max(0, proxy.safeAreaInsets.top - proxy.safeAreaInsets.bottom))
          .frame(maxWidth: .infinity, minHeight: proxy.size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
      }
      .background(colors.content.ignoresSafeArea())
    }
  }

  private struct AccountNotice: View {
    let message: String
    let symbol: String
    let tint: Color
    let regular: Bool

    var body: some View {
      accountGroup(nil, regular: regular) {
        HStack(alignment: .top, spacing: regular ? 9 : 10) {
          Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
          Text(message).lineHeight(regular ? nil : .multiple(factor: 22 / 17))
            .fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, regular ? 11.5 : 13)
      }
      .font(regular ? .subheadline : .body)
      .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
  }

  private struct ReplacementButton: ButtonStyle {
    let prominent: Bool
    let regular: Bool
    @Environment(\.isEnabled) private var enabled
    private let colors = AccountColors()

    func makeBody(configuration: Configuration) -> some View {
      let height: CGFloat = regular ? 32 : 50
      return configuration.label
        .font((regular ? Font.subheadline : .footnote).weight(prominent ? .semibold : .regular))
        .foregroundStyle(
          !enabled ? colors.disabledText : prominent ? colors.accentOnFill : colors.primary
        )
        .padding(.horizontal, 14).padding(.vertical, 4)
        .frame(maxWidth: regular ? nil : .infinity, minHeight: height)
        .background(
          !enabled ? colors.disabledFill : prominent ? colors.accent : colors.quiet,
          in: .rect(cornerRadius: regular ? 7 : 25)
        )
        .opacity(configuration.isPressed ? 0.6 : 1)
        .touchTarget(height: height)
    }
  }

  private struct RecoveryKeyReplacementForm: View {
    let replacement: RecoveryKeyReplacement.Key
    @Binding var entry: String
    let regular: Bool
    let confirm: () -> Void
    let cancel: () -> Void
    @Environment(\.scenePhase) private var phase
    @FocusState private var focused: Bool
    private let colors = AccountColors()

    var body: some View {
      let reach: CGFloat = regular ? 6 : 0
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if replacement.unconfirmed {
            AccountNotice(
              message: text("recoveryKeyReplacement.unconfirmed"),
              symbol: "exclamationmark.triangle.fill", tint: colors.warning, regular: regular
            ).padding(.bottom, regular ? 9 : 10)
          }
          note(text("recoveryKeyReplacement.proposal")).fontWeight(.semibold)
            .accessibilityAddTraits(.isHeader)
          accountGroup(nil, regular: regular) {
            Text(replacement.key).font((regular ? Font.headline : .body).weight(.medium))
              .lineHeight(.multiple(factor: (regular ? 23.0 : 24) / 17))
              .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
              .accessibilityLabel(replacement.key.replacing("-", with: ", "))
              // The app switcher keeps a picture of an inactive scene.
              .opacity(phase == .active ? 1 : 0)
              .frame(maxWidth: .infinity).padding(.vertical, regular ? 9 : 12)
          }.padding(.vertical, 7)
          note(text("recoveryKeyReplacement.prompt"))
          // The tap only widens the field’s target to 44pt; the field keeps its own trait.
          // swiftlint:disable:next accessibility_trait_for_button
          accountGroup(nil, regular: regular) {
            TextField("", text: $entry).accessibilityLabel(text("revocation.label"))
              .textInputAutocapitalization(.characters).autocorrectionDisabled()
              .focused($focused).frame(minHeight: regular ? 32 : 50)
          }
          .padding(.vertical, reach).contentShape(.rect).onTapGesture { focused = true }
          .padding(.vertical, -reach)
          .overlay {
            if replacement.mismatch {
              RoundedRectangle(cornerRadius: regular ? 12 : 16)
                .strokeBorder(colors.destructive, lineWidth: 1.5)
            }
          }
          .padding(.top, regular ? 14 : 20).padding(.bottom, 7)
          if replacement.mismatch {
            note(text("revocation.mismatch"), colors.destructive)
          } else {
            note(text("revocation.label"))
          }
          actions.padding(.top, regular ? 9 : 31)
        }
        .font(regular ? .subheadline : .body)
        .padding(.horizontal, regular ? 0 : 16).padding(.top, regular ? 0 : 8)
        .padding(.bottom, 24)
      }
      .background(colors.content.ignoresSafeArea()).privacySensitive()
    }

    private func note(_ value: String, _ color: Color? = nil) -> some View {
      Text(value).font(regular ? .footnote : .subheadline)
        .lineHeight(.multiple(factor: regular ? 15.0 / 13 : 18.0 / 15))
        .foregroundStyle(color ?? colors.secondary)
        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, regular ? 14 : 16)
    }

    @ViewBuilder private var actions: some View {
      let confirmation = Button(
        text(replacement.unconfirmed ? "common.retry" : "recoveryKeyConfirmation.confirm")
      ) {
        // The keyboard would cover the answer and Try Again.
        focused = false
        confirm()
      }
      .buttonStyle(ReplacementButton(prominent: true, regular: regular))
      .disabled(entry.isEmpty)
      let cancellation = Button(text("common.cancel"), role: .cancel, action: cancel)
        .buttonStyle(ReplacementButton(prominent: false, regular: regular))
      if regular {
        HStack(spacing: 9) {
          cancellation; confirmation
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
      } else {
        VStack(spacing: 10) {
          confirmation; cancellation
        }
      }
    }
  }

  private struct ReadingSettings: View {
    let profiles: [(id: String, name: String)]
    let model: MarkReadSettings?
    let regular: Bool
    @AppStorage("UnwiredMessageZoom") private var zoom = 100
    @AppStorage("UnwiredFitWideMessages") private var fitWide = true
    private let colors = AccountColors()

    var body: some View {
      let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
      VStack(alignment: .leading, spacing: regular ? 22 : 24) {
        accountGroup(text("reading.appText"), regular: regular) {
          LabeledContent(text("reading.textSize")) {
            Text(text("reading.followsSystem")).foregroundStyle(colors.secondary)
          }.settingsRow(regular: regular)
        }
        VStack(alignment: .leading, spacing: regular ? 9 : 10) {
          accountGroup(text("reading.received"), regular: regular) {
            LabeledContent(text("reading.zoom_" + device)) {
              let percent = MessageZoom(zoom).percent
              PopUp(
                title: text("reading.zoom_" + device),
                value: text("reading.percent", ["value": percent.formatted()]),
                selection: Binding(get: { percent }, set: { zoom = $0 }), regular: regular
              ) {
                ForEach(MessageZoom.levels, id: \.self) { value in
                  Text(text("reading.percent", ["value": value.formatted()])).tag(value)
                }
              }
            }.settingsRow(regular: regular)
            Divider()
            Toggle(text("reading.fitWide_" + device), isOn: $fitWide)
              .tint(colors.accent).frame(minHeight: regular ? 51 : 56)
          }
          Text(text("reading.footer_" + device)).font(regular ? .footnote : .subheadline)
            .lineHeight(.multiple(factor: regular ? 16 / 13 : 18.2 / 15))
            .foregroundStyle(colors.secondary).padding(.horizontal, regular ? 14 : 16)
        }
        if let model {
          VStack(alignment: .leading, spacing: regular ? 9 : 10) {
            accountGroup(text("message.markRead"), regular: regular) {
              ForEach(profiles, id: \.id) { profile in
                if profile.id != profiles.first?.id { Divider() }
                MarkReadRow(
                  name: profile.name, row: model.row(profile.id), catalog: catalog, regular: regular
                )
              }
            }
            MarkReadFooter(rows: profiles.map { model.row($0.id) }, catalog: catalog)
              .lineHeight(.multiple(factor: regular ? 16 / 13 : 18.2 / 15))
              .font(regular ? .footnote : .subheadline)
              .foregroundStyle(colors.secondary).padding(.horizontal, regular ? 14 : MailSpacing.l)
          }
        }
      }
    }
  }

  private struct RemoteContentGroup: View {
    let regular: Bool
    private let settings = RemoteContentSettings.shared

    var body: some View {
      accountGroup(text("remoteContent.title"), regular: regular) {
        SettingsRow(title: text("settings.remoteContent"), icon: "photo", regular: regular) {
          PopUp(
            title: text("settings.remoteContent"),
            value: text("remoteContent.policies." + settings.policy.rawValue),
            selection: Binding(get: { settings.policy }, set: { settings.choose($0) }),
            regular: regular
          ) {
            ForEach([RemoteContentSettings.Policy.ask, .never, .always], id: \.self) {
              Text(text("remoteContent.policies." + $0.rawValue)).tag($0)
            }
          }
        }
        Divider()
        // The iPhone frames leave this row without a symbol.
        SettingsRow(
          title: text("settings.trackingPixels"), icon: regular ? "eye" : nil,
          detail: text("settings.trackingPixelsDetail"), regular: regular
        ) { Text(text("settings.alwaysBlocked")) }
        Divider()
        SettingsRow(
          title: text("settings.attachmentDownloads"), icon: "paperclip", regular: regular
        ) { Text(text("settings.whenOpened")) }
      }
    }
  }

  private struct AssistanceGroup: View {
    let regular: Bool
    let profiles: [(id: String, name: String)]
    let enabled: (String) -> Bool
    let setEnabled: (Bool, String) -> Void
    let check: () async -> AssistanceFailure?
    var active = "default"
    @State private var choice: String?
    @State private var availability: String?
    private var profile: String { choice ?? active }
    @Environment(\.scenePhase) private var phase
    private let colors = AccountColors()

    var body: some View {
      let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
      VStack(alignment: .leading, spacing: regular ? 8 : 10) {
        HStack(spacing: regular ? 10 : 9) {
          Text(text("mailAssistance.title"))
            .font(regular ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
            .foregroundStyle(colors.secondary).accessibilityAddTraits(.isHeader)
          Label(text("settings.onDevice"), systemImage: "cpu")
            .labelStyle(.titleAndIcon).labelIconToTitleSpacing(4)
            .font(.caption.weight(.semibold)).foregroundStyle(colors.onDevice)
        }.frame(minHeight: regular ? 16 : 20).padding(.leading, regular ? 14 : 16)
        accountGroup(nil, regular: regular) {
          Toggle(isOn: Binding(get: { enabled(profile) }, set: { setEnabled($0, profile) })) {
            VStack(alignment: .leading, spacing: 2) {
              Text(text("mailAssistance.title"))
              Text(text("mailAssistance.detail_" + device)).font(.footnote)
                .lineHeight(regular ? nil : .multiple(factor: 18 / 13))
                .foregroundStyle(colors.secondary)
            }
          }
          .tint(colors.accent).settingsRow(detail: true, regular: regular)
          Divider()
          SettingsRow(title: text("mailAssistance.profileTitle"), regular: regular) {
            if profiles.count > 1 {
              Picker(
                text("mailAssistance.profileTitle"),
                selection: Binding(get: { profile }, set: { choice = $0 })
              ) {
                ForEach(profiles, id: \.id) { Text($0.name).tag($0.id) }
              }.labelsHidden().pickerStyle(.menu).tint(colors.primary)
            } else {
              Text(profiles.first?.name ?? "")
            }
          }
          Divider()
          SettingsRow(title: text("settings.availability"), regular: regular) {
            Text(availability ?? text("mailAssistance.checking"))
              .multilineTextAlignment(.trailing)
          }
        }
        Text(text("mailAssistance.footer")).font(regular ? .footnote : .subheadline)
          .foregroundStyle(colors.secondary).padding(.horizontal, regular ? 14 : 16)
      }
      .task(id: phase) {
        guard phase == .active else { return }
        switch await check() {
        case nil: availability = text("mailAssistance.available_" + device)
        case .notReady: availability = text("summary.model-not-ready")
        case let reason? where [.ineligible, .disabled, .locale, .language].contains(reason):
          availability = text("mailAssistance." + reason.rawValue)
        default: availability = text("mailAssistance.unavailable")
        }
      }
    }
  }

  extension Bool {
    /// Opens a page only while `allowed`, through a binding that SwiftUI can compare.
    fileprivate subscript(while allowed: Bool) -> Bool {
      get { self && allowed }
      set { self = newValue }
    }
  }

  struct MobileAccount: View {
    #if REGISTRATION
      let anchor: UIView
    #endif
    let state: SessionState
    let firstMailbox: (MailboxScope) -> Void
    let retry: () -> Void
    #if REGISTRATION
      private var microsoft: Bool {
        Bundle.main.object(forInfoDictionaryKey: "UnwiredMicrosoftClientID") != nil
      }
      private var session: ApplicationSession { .shared }
    #else
      private let microsoft = true
      @State private var sampleAssistance = true
    #endif
    @Environment(MobileScene.self) private var scene: MobileScene?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.scenePhase) private var phase
    @State private var busy = false
    @State private var failed = false
    @State private var failureKey = "registration.setupFailed"
    @State private var signingOut = false
    // The new account's Recovery Key, which must be confirmed before this device signs out.
    @State private var unconfirmedKey: UnconfirmedKey?
    // Each sign-out has its own, so a check that a cancelled one started cannot finish the next.
    private struct UnconfirmedKey: Identifiable {
      let id = UUID()
      let key: String
      var checking = false
    }
    private enum Provider: String, Identifiable {
      case gmail, icloud, microsoft, other
      var id: Self { self }
    }
    private struct SetupStep: Identifiable {
      let provider: Provider?
      var id: Provider? { provider }
    }
    @State private var selected = Provider.gmail
    @State private var addingIMAP: Provider?
    @State private var repairingIMAP: IMAPRepair?
    @State private var imapFailure: String?
    @State private var recovery = ""
    @State private var emptyRecovery = false
    @AccessibilityFocusState private var recoveryError: Bool
    @State private var deleting = false
    @State private var removing: MailboxRemoval?
    /// Why the last mailbox removal changed nothing.
    @State private var removalFailure: String?
    #if PILOT_TESTING
      @State private var page: Page? = QuietSample.selected == nil ? nil : .notifications
      @State private var refused = UserDefaults.standard.string(forKey: "RefusedMailbox").flatMap {
        MailboxScope.Connection.ID(rawValue: $0)
      }
    #else
      @State private var page: Page?
      /// The mailbox whose password entry Email Accounts scrolls to.
      @State private var refused: MailboxScope.Connection.ID?
    #endif
    @State private var query = ""
    @State private var ruleEditor: RuleEditor?
    @State private var languageOverride = catalog.override
    @State private var trusted: [TrustedDeviceSummary]?
    @State private var rosterFailure: SessionFailure?
    @State private var selectedDevice: String?
    @State private var confirmRemoval = false
    @State private var removalNotice: String?
    @State private var supersededRemoval: String?
    @State private var removalEntry = ""
    @State private var proposal: (device: String, proposal: String, submitted: Bool)?
    @State private var replacement = RecoveryKeyReplacement()
    @State private var verification: AliasVerificationModel?
    @State private var storagePage: StoragePage?
    /// Error Reporting is open, in Settings or from Welcome.
    @State private var reporting = false
    @State private var managingCalendar = false
    @State private var signingIn = false
    #if PILOT_TESTING
      @State private var sampleStorage = ScenarioStorage.model()
    #endif
    private var storage: StorageModel? {
      #if REGISTRATION
        session.mobile.storage
      #else
        sampleStorage
      #endif
    }
    private var regular: Bool { size == .regular && UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
      Group {
        if UIDevice.current.userInterfaceIdiom == .pad, case .account(let account) = state,
          !account.pendingDevice, account.mailboxes.isEmpty
        {
          // One sheet at a time: a mail server's form takes the place of the providers. A narrow
          // window keeps the sheet, and with it what the form holds.
          SetupBackdrop(profile: profileName(account), catalog: catalog)
            .sheet(
              item: Binding(
                get: { SetupStep(provider: addingIMAP) },
                set: { if $0 == nil { addingIMAP = nil } })
            ) { step in
              Group {
                if let provider = step.provider {
                  imapSheet(provider)
                } else if regular {
                  connect(account).interactiveDismissDisabled()
                } else {
                  NavigationStack { connect(account) }.interactiveDismissDisabled()
                }
              }.modifier(status)
                .sheet(isPresented: $reporting) {
                  InstallationPrivacy(catalog: catalog, regular: regular)
                }
                .sheet(isPresented: $managingCalendar) {
                  SetupPage(title: Page.calendar.title, catalog: catalog, regular: regular) {
                    calendars(account)
                  }
                }
            }
        } else {
          Group {
            if inPhoneStack { content } else { NavigationStack { content } }
          }
          .modifier(status)
          .sheet(item: $addingIMAP) { imapSheet($0) }
          .sheet(item: $repairingIMAP) { repair in
            IMAPPasswordSheet(repair: repair, regular: regular, busy: busy, failure: imapFailure) {
              repairIMAP(repair, password: $0, smtpPassword: $1)
            }
          }
        }
      }
      .sheet(item: $verification) { model in
        AliasVerificationSheet(model: model, regular: regular).onDisappear {
          model.close()
          Task { if await model.settled() { await scene?.refreshSenders() } }
        }
      }
      .interactiveDismissDisabled(busy)
      .onChange(of: phase) {
        if phase != .active { recovery = ""; removalEntry = ""; replacement.entry = "" }
      }
      .onChange(of: page) {
        if page != .account {
          selectedDevice = nil
          replacement.leave()
        }
        if page != .privacy {
          storagePage = nil
          reporting = false
        }
      }
      .onChange(of: state, initial: true) {
        // An interrupted sign-in continues where it stopped.
        switch state {
        case .interrupted: signingIn = true
        case .signedOut: break
        default: signingIn = false
        }
      }
      #if REGISTRATION
        // Sign In offers the recovery from a failed start.
        .onChange(of: session.mobile.startupFailure, initial: true) { _, failure in
          if failure != nil { signingIn = true }
        }
      #endif
      .onChange(of: selectedDevice) {
        confirmRemoval = false
        removalEntry = ""
      }
      #if REGISTRATION
        .onChange(of: session.mobile.firstRecoveryKey) { dropReplacedKey() }
        .onChange(of: session.mobile.replacements) { closeReplacedRepair() }
        // The question names messages, which a move to a Profile that this device cannot read hides.
        .onChange(of: session.mobile.assignments) { before, now in
          if let id = removing?.id, before[id] != now[id] { removing = nil }
        }
        .onChange(of: state) { closeReplacedRepair() }
      #endif
      .onChange(of: state) { before, now in
        guard !sameAccount(before, now) else { return }
        if case .account = now {} else { repairingIMAP = nil }
        failed = false
        recovery = ""
        emptyRecovery = false
        signingOut = false
        unconfirmedKey = nil
        deleting = false
        removing = nil
        removalFailure = nil
        trusted = nil
        rosterFailure = nil
        selectedDevice = nil
        removalNotice = nil
        supersededRemoval = nil
        proposal = nil
        replacement.reset()
        verification = nil
        page = nil
        reporting = false
      }
    }

    // Restoration and renewal update mailbox access and sign-in providers. That must not close
    // a page, hide its failure or refuse a command.
    // Another device may have removed the mailbox that `removing` names, which finishes the same way.
    private func sameAccount(
      _ before: SessionState?, _ now: SessionState?,
      removing: MailboxScope.Connection.ID? = nil
    ) -> Bool {
      guard case .account(let before) = before, case .account(let now) = now else {
        return before == now
      }
      return before.account == now.account && before.pendingDevice == now.pendingDevice
        && before.setupReason == now.setupReason
        && before.mailboxes.map(\.id).filter { $0 != removing }
          == now.mailboxes.map(\.id).filter { $0 != removing }
    }

    private func imapSheet(_ provider: Provider) -> some View {
      IMAPSetupSheet(
        icloud: provider == .icloud, regular: regular, busy: busy, failure: imapFailure
      ) { connectIMAP($0) }
    }

    private var status: PageStatus {
      var status = PageStatus(busy: busy, failed: $failed) {
        // Closing Settings would drop a key the person may have written down.
        if replacement.shown != nil, case .account(let account) = state {
          // Leaving the app clears the entry, so the person types it again first.
          if !replacement.entry.isEmpty { replaceRecoveryKey(account) }
        } else {
          retry()
        }
      }
      status.failureMessage = text(failureKey)
      #if REGISTRATION
        if let failure = session.mobile.startupFailure {
          status.failureMessage = text("native.startup." + failure.rawValue)
        }
      #endif
      return status
    }

    // Elsewhere the root wraps the stack, so it covers the pushed pages too.
    private func pushed<Content: View>(_ content: Content) -> some View {
      Observed {
        if inPhoneStack { content.modifier(status) } else { content }
      }
    }

    private var inPhoneStack: Bool {
      scene != nil && size == .compact && UIDevice.current.userInterfaceIdiom == .phone
    }

    private var signedOut: Bool {
      switch state {
      case .signedOut, .interrupted: true
      default: false
      }
    }

    private var settingUp: Bool {
      guard case .account(let account) = state else { return false }
      return account.pendingDevice || account.mailboxes.isEmpty
    }

    // Signing in replaces Welcome and closes these pages in one update. A destination that goes
    // away with Welcome leaves its page on screen, so the ZStack holds both. A Group would pass
    // them on to the view that goes away.
    private var content: some View {
      ZStack { root }
        .navigationDestination(isPresented: $signingIn[while: signedOut]) { pushed(signIn) }
        .navigationDestination(isPresented: $reporting[while: signedOut || settingUp]) {
          Observed { installationPrivacy(signedOut: signedOut) }
        }
        .navigationDestination(isPresented: $managingCalendar[while: settingUp]) {
          if case .account(let account) = state { Observed { installationCalendar(account) } }
        }
    }

    @ViewBuilder private var root: some View {
      switch state {
      case .signedOut, .interrupted:
        Welcome(regular: regular) {
          signingIn = true
        } privacy: {
          reporting = true
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        // Welcome is dark in both appearances, so its status bar is too.
        .preferredColorScheme(signingIn || reporting ? nil : .dark)
      case .removing(let removal, let acknowledged):
        if acknowledged || removal == .revoked {
          MobileRetry(title: text("registration.setupFailed"), symbol: "lock", retry: retry)
        } else {
          let deleting = removal == .deletion
          let key = deleting ? "deletion" : "sign-out"
          MobileRetry(
            title: text("registration.removalPending." + key), symbol: "person.crop.circle",
            message: text("accountRemoval." + key)
          ) {
            perform { coordinator in
              if deleting { return try await coordinator.deleteAccount() }
              return try await coordinator.signOut()
            }
          }
        }
      case .account(let account):
        if account.pendingDevice {
          pending(account)
        } else if account.mailboxes.isEmpty {
          connect(account)
        } else {
          settings(account).onAppear {
            if scene?.showSendingIdentities == true {
              scene?.showSendingIdentities = false
              refused = scene?.settingsMailbox
              page = .mailboxes
            }
          }
        }
      }
    }

    @ScaledMetric(relativeTo: .title2) private var signInTitleSize: CGFloat = 25

    private var signIn: some View {
      GeometryReader { proxy in
        HStack(spacing: 0) {
          if regular {
            VStack(alignment: .leading, spacing: 10) {
              Spacer()
              Circle().fill(MailColors.brandSeal).frame(
                width: 14, height: 14)
              Text(text("onboarding.brand.name")).font(.system(size: signInTitleSize))
              Text(text("onboarding.brand.tagline")).font(.subheadline)
                .foregroundStyle(MailColors.brandOnDeep.opacity(0.7))
            }
            .foregroundStyle(MailColors.brandOnDeep)
            .padding(.horizontal, min(64, proxy.size.width * 0.053))
            .padding(.bottom, min(117, proxy.size.height * 0.15))
            .frame(width: min(460, proxy.size.width * 0.38), alignment: .leading)
            .background(MailColors.brandDeep, in: .rect(cornerRadius: 24))
            .padding(.leading, 16).padding(.vertical, 16)
            .ignoresSafeArea(edges: .bottom)
          }
          ScrollView {
            VStack(alignment: .leading, spacing: regular ? 14 : 12) {
              VStack(alignment: .leading, spacing: regular ? 14 : 10) {
                Text(text("onboarding.signIn.heading")).font(
                  regular ? .system(size: signInTitleSize) : .largeTitle.bold()
                )
                .foregroundStyle(colors.primary).accessibilityAddTraits(.isHeader)
                Text(text("onboarding.signIn.description")).font(bodyFont).foregroundStyle(
                  colors.secondary)
              }.padding(.horizontal, regular ? 0 : 8)
              if case .interrupted = state {
                Button(text("common.retry"), action: retry)
              }
              #if REGISTRATION
                if let failure = session.mobile.startupFailure {
                  Text(text("native.startup." + failure.rawValue)).font(.footnote)
                    .foregroundStyle(colors.secondary)
                  Button(text("common.retry"), action: retry)
                  SeparateStorage()
                }
              #endif
              if !regular { Spacer(minLength: 44) }
              AppleButton(dark: scheme == .dark, regular: regular) {
                perform { try await $0.signIn(.apple) }
              }
              .id(scheme).frame(height: regular ? 46 : 52)
              .frame(maxWidth: regular ? 368 : .infinity).padding(.top, regular ? 32 : 0)
              Button {
                perform { try await $0.signIn(.google) }
              } label: {
                Text(text("onboarding.signIn.continueWith", ["provider": text("providers.google")]))
                  .font(regular ? .subheadline : .headline)
                  .foregroundStyle(colors.primary)
                  .frame(maxWidth: regular ? 368 : .infinity, minHeight: regular ? 46 : 52)
                  .background(
                    regular ? colors.quiet : .clear,
                    in: .rect(cornerRadius: regular ? 7 : 26)
                  )
                  .overlay(RoundedRectangle(cornerRadius: regular ? 7 : 26).stroke(.quaternary))
              }.buttonStyle(.plain)
              Text(text("onboarding.signIn.finePrint")).font(.footnote)
                .foregroundStyle(colors.secondary)
                .multilineTextAlignment(regular ? .leading : .center)
                .frame(maxWidth: regular ? 368 : .infinity, alignment: regular ? .leading : .center)
                .padding(.top, regular ? 28 : 0)
            }
            .frame(
              maxWidth: regular ? 393 : .infinity,
              minHeight: regular ? 0 : max(0, proxy.size.height - 75), alignment: .leading
            )
            // The iPad's Back floats over the first 60pt; the bottom matches to keep the centre.
            .padding(.horizontal, 16).padding(.top, regular ? 76 : 36).padding(
              .bottom, regular ? 84 : 39
            )
            .frame(maxWidth: .infinity, minHeight: proxy.size.height)
          }.padding(.leading, regular ? 9 : 0)
            .overlay(alignment: .topLeading) {
              if regular {
                back(text("errorReporting.backToWelcome")) { signingIn = false }
                  .padding(.leading, 25).padding(.top, 16)
              }
            }
        }
      }.background(colors.content.ignoresSafeArea())
        .toolbarVisibility(regular ? .hidden : .automatic, for: .navigationBar)
    }

    /// Setup has no Settings yet, but this installation's reporting choice needs none.
    private var setupPrivacy: some View {
      Button {
        reporting = true
      } label: {
        Text(Page.privacy.title).foregroundStyle(colors.ink)
          .frame(minHeight: 44).contentShape(.rect)
      }.buttonStyle(.plain)
    }

    /// A Calendar grant outlives the last mailbox, and Settings opens only with one.
    @ViewBuilder private func setupCalendar(_ account: AccountSession) -> some View {
      if account.lastMailboxRemoved {
        Button {
          managingCalendar = true
        } label: {
          Text(Page.calendar.title).foregroundStyle(colors.ink)
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
      }
    }

    /// Calendar before Settings has a Product Account's pages.
    private func installationCalendar(_ account: AccountSession) -> some View {
      let title = Page.calendar.title
      return ScrollView {
        VStack(alignment: .leading, spacing: 24) { calendars(account) }.font(bodyFont)
          .padding(.horizontal, 16).padding(.top, 21).padding(.bottom, 24)
      }
      .background(colors.content.ignoresSafeArea())
      .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .principal) { MobileAccountTitle(title) } }
    }

    /// Privacy & Data before Settings has a Product Account's pages.
    @ViewBuilder private func installationPrivacy(signedOut: Bool) -> some View {
      let title = Page.privacy.title
      if regular {
        columns(bottom: 8) {
          back(text(signedOut ? "errorReporting.backToWelcome" : "onboarding.back")) {
            reporting = false
          }
          destination(.privacy, selected: true, radius: 7).font(bodyFont)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isSelected)
        } detail: {
          Text(title).font(.headline).foregroundStyle(colors.primary)
            .accessibilityAddTraits(.isHeader).frame(minHeight: 44)
          reportingPage(signedOut: signedOut)
        }.toolbarVisibility(.hidden, for: .navigationBar)
      } else {
        reportingPage(signedOut: signedOut)
          .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
          .toolbar { ToolbarItem(placement: .principal) { MobileAccountTitle(title) } }
      }
    }

    private func reportingPage(signedOut: Bool = false) -> some View {
      ScrollView {
        ReportingPage(catalog: catalog, regular: regular, signedOut: signedOut).font(bodyFont)
          .padding(.horizontal, regular ? 0 : 16).padding(.top, regular ? 12 : 21)
          .padding(.bottom, 24)
      }.background(colors.content.ignoresSafeArea())
    }

    /// The iPad's Settings sidebar beside one page.
    private func columns<Sidebar: View, Detail: View>(
      bottom: CGFloat = 18, @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail
    ) -> some View {
      HStack(alignment: .top, spacing: 27) {
        VStack(alignment: .leading, spacing: 5, content: sidebar)
          .padding(.horizontal, 9).padding(.vertical, 7).frame(width: 249)
          .frame(maxHeight: .infinity, alignment: .top)
          .glassEffect(.regular.tint(colors.glassTint), in: .rect(cornerRadius: 22))
        VStack(alignment: .leading, spacing: 12, content: detail)
          .frame(maxWidth: .infinity, maxHeight: .infinity).tint(colors.ink)
      }.padding(.leading, 8).padding(.trailing, 32).padding(.top, 8).padding(.bottom, bottom)
        .ignoresSafeArea(.container, edges: .bottom)
        .background(colors.content.ignoresSafeArea())
    }

    #if PILOT_TESTING
      static func fixture(_ mode: String, retry: @escaping () -> Void = {}) -> MobileAccount {
        if mode == "signout" || mode == "deletion" {
          return MobileAccount(
            state: .removing(mode == "signout" ? .signOut : .deletion, acknowledged: false),
            firstMailbox: { _ in }, retry: {})
        }
        let mailboxes: [SessionMailbox] =
          switch mode {
          case "settings", "removal-pending":
            [
              .init(id: "gmail", consent: .gmail, access: .verified),
              .init(id: "icloud", consent: nil, access: .verified),
              .init(id: "work", consent: .microsoft, access: .authorizationRequired),
            ]
          case "password":
            [
              .init(id: "gmail", consent: .gmail, access: .verified),
              .init(id: "icloud", consent: nil, access: .authorizationRequired),
              .init(id: "imap", consent: nil, access: .authorizationRequired),
              .init(id: "offline", consent: nil, access: .cached),
            ]
          case "alias": [.init(id: "offline", consent: nil, access: .verified)]
          default: []
          }
        let pending = ["pending", "pending-removal"].contains(mode)
        let provider: ProductProvider = pending ? .google : .apple
        let account = AccountSession(
          id: "pilot", provider: provider, providers: [.apple, .google],
          pendingDevice: pending, mailboxes: mailboxes, lastMailboxRemoved: mode == "removed",
          mailboxRemovalPending: ["removal-pending", "pending-removal"].contains(mode),
          setupReason: nil)
        return MobileAccount(
          state: mode == "signin" ? .signedOut(nil) : .account(account),
          firstMailbox: { _ in }, retry: retry)
      }
    #endif

    private func enrollment(_ account: AccountSession) -> String? {
      guard phase == .active else { return nil }
      #if REGISTRATION
        return try? session.adapter?.backupPrompt(account: account.account).enrollment
      #else
        return "G5Q3 9HKN QE6F ZPF8 5X28 F5PK TQFV WD1D 1KPD YKGB P96N 9NWF DGEH QWWF"
      #endif
    }

    private func displayedCode(_ code: String) -> String {
      let groups = code.split { $0 == "-" || $0.isWhitespace }
      let count = regular ? 6 : 2
      return stride(from: 0, to: groups.count, by: count).map {
        groups.dropFirst($0).prefix(count).joined(separator: " ")
      }.joined(separator: "\n")
    }

    private func enrollmentField<Content: View>(_ key: String, @ViewBuilder label: () -> Content)
      -> some View
    {
      VStack(alignment: .leading, spacing: 7) {
        Text(text(key + ".title")).font(.subheadline.weight(.semibold))
          .foregroundStyle(colors.secondary).padding(.horizontal, 16).accessibilityAddTraits(
            .isHeader)
        label().frame(maxWidth: .infinity, minHeight: regular ? 44 : 50)
          .padding(.horizontal, 16).background(
            colors.quiet, in: .rect(cornerRadius: regular ? 10 : 16))
        Text(text(key + ".description")).font(regular ? .footnote : .subheadline)
          .lineHeight(regular ? .multiple(factor: 16 / 13) : .normal)
          .foregroundStyle(colors.secondary).padding(.horizontal, 16)
          .frame(minHeight: regular ? 48 : 90, alignment: .top)
      }
    }

    private func approvalButton(_ key: String, action: @escaping () -> Void) -> some View {
      Button(action: action) {
        Text(text(key)).font(.footnote.weight(.semibold)).foregroundStyle(colors.accentOnFill)
          .frame(maxWidth: .infinity, minHeight: regular ? 44 : 50)
          .background(colors.accent, in: .rect(cornerRadius: regular ? 7 : 25))
      }.buttonStyle(.plain)
    }

    private func pending(_ account: AccountSession) -> some View {
      let code = enrollment(account)
      return ScrollView {
        VStack(alignment: .leading, spacing: regular ? 20 : 10) {
          Text(text("registration.devicePending.title")).font(.largeTitle.bold())
            .foregroundStyle(colors.primary)
            .accessibilityAddTraits(.isHeader)
            .frame(minHeight: regular ? 45 : 41)
          Text(
            text(
              code == nil
                ? "registration.devicePending.retry" : "registration.devicePending.approval")
          )
          .foregroundStyle(colors.secondary)
          Text(
            text(
              "registration.account", ["provider": text("providers." + account.provider.rawValue)])
          )
          .foregroundStyle(colors.secondary).padding(.top, regular ? 1 : 18)
          if let code {
            enrollmentField("privateSync.enrollment-pending") {
              Text(displayedCode(code)).font(.title2.weight(.medium)).lineSpacing(3)
                .foregroundStyle(colors.primary)
                .multilineTextAlignment(.center).privacySensitive().fixedSize(
                  horizontal: false, vertical: true
                )
                .frame(minHeight: regular ? 109 : 227)
            }
          }
          approvalButton("enrollment.check") {
            perform { try await $0.synchronize(for: account.account) }
          }
          enrollmentField("recovery") {
            SecureField(
              "", text: $recovery,
              prompt: Text(text("recovery.label")).foregroundStyle(colors.secondary)
            )
            .accessibilityLabel(text("recovery.label")).font(bodyFont)
            .onChange(of: recovery) { if !recovery.isEmpty { emptyRecovery = false } }
            .autocorrectionDisabled().textInputAutocapitalization(.never)
          }
          approvalButton("recovery.unlock") {
            let entry = recovery
            recovery = ""
            emptyRecovery = entry.isEmpty
            guard !entry.isEmpty else {
              recoveryError = true
              return
            }
            perform { try await $0.synchronize(.recover(entry), for: account.account) }
          }
          if emptyRecovery {
            Text(text("recovery.rejected")).font(.footnote).foregroundStyle(colors.destructive)
              .accessibilityFocused($recoveryError)
              .onAppear { recoveryError = true }
          }
          Label(text("recovery.lost"), systemImage: "info.circle").labelIconToTitleSpacing(5)
            .font(regular ? .subheadline : .footnote).foregroundStyle(colors.secondary)
            .lineHeight(.multiple(factor: regular ? 18 / 15 : 16 / 13))
            .padding(regular ? 14 : 12).background(colors.quiet, in: .rect(cornerRadius: 10))
          unfinishedRemoval(account)
          removal(plain: regular).font(bodyFont)
          setupPrivacy.font(bodyFont)
        }
        .frame(maxWidth: regular ? 420 : .infinity, alignment: .leading)
        .padding(.horizontal, 24).padding(.top, regular ? 65 : 64).padding(.bottom, 32)
        .frame(maxWidth: .infinity)
      }.background(colors.content.ignoresSafeArea()).toolbarVisibility(.hidden, for: .navigationBar)
    }

    // The dialogs stay on their buttons: on iPhone the Settings root is off screen behind a page,
    // and a dialog attached there does not open.
    private var signOutDialog: RemovalDialog {
      RemovalDialog(
        isPresented: $signingOut, title: text("accountRemoval.signOut"),
        action: text("accountRemoval.signOut"), message: text("accountRemoval.signOutConfirm")
      ) {
        do { unconfirmedKey = try firstRecoveryKey().map { UnconfirmedKey(key: $0) } } catch {
          failed = true; return
        }
        if unconfirmedKey == nil { perform { try await $0.signOut() } }
      }
    }

    // Setup asks for it after the first mailbox, so leaving before that asks for it here.
    private func firstRecoveryKey() throws -> String? {
      guard case .account(let account) = state, !account.pendingDevice, account.mailboxes.isEmpty
      else { return nil }
      #if REGISTRATION
        return try session.adapter?.firstRecoveryKey(account: account.account)
      #else
        return RecoveryKeyStep.sample
      #endif
    }

    // Another device can replace the key while the step shows it. A successful check also ends the
    // key, and then its own step signs out.
    private func dropReplacedKey() {
      guard let step = unconfirmedKey, !step.checking else { return }
      do { if try firstRecoveryKey() != step.key { unconfirmedKey = nil } } catch {}
    }

    private var window: UIWindow? {
      #if REGISTRATION
        anchor.window
      #else
        UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }
          .first
      #endif
    }

    private func recoveryKeyStep(_ step: UnconfirmedKey, _ account: AccountSession) -> some View {
      RecoveryKeyStep(key: step.key, catalog: catalog, window: { window }) { command in
        #if REGISTRATION
          guard let window else { throw SessionFailure.unavailable }
          unconfirmedKey?.checking = true
          do {
            _ = try await session.perform(in: window) {
              try await $0.synchronize(command, for: account.account)
            }
          } catch {
            if unconfirmedKey?.id == step.id {
              unconfirmedKey?.checking = false
              dropReplacedKey()
            }
            throw error
          }
        #endif
        // Cancel, or another account, ends the sign-out while the key is checked.
        guard unconfirmedKey?.id == step.id else { return }
        unconfirmedKey = nil
        perform { try await $0.signOut() }
      }
      .overlay(alignment: .topLeading) {
        Button(text("common.cancel")) { unconfirmedKey = nil }
          .buttonStyle(.glass).controlSize(.large).environment(\.colorScheme, .dark)
          .padding(.horizontal, 16).padding(.top, 4)
      }
    }

    private var deletionDialog: RemovalDialog {
      RemovalDialog(
        isPresented: $deleting, title: text("accountRemoval.delete"),
        action: text("accountRemoval.deletePermanently"),
        message: text("accountRemoval.deleteConfirm")
      ) { perform { try await $0.deleteAccount() } }
    }

    // The system's bordered fill is darker than the frames' quiet button.
    private func quiet(_ title: String, action: @escaping () -> Void) -> some View {
      Button(title, action: action).buttonStyle(QuietButton(colors: colors, regular: regular))
    }

    private func removal(plain: Bool) -> some View {
      group {
        if plain {
          Button {
            signingOut = true
          } label: {
            Text(text("settings.signOut")).foregroundStyle(colors.primary)
              .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading).contentShape(.rect)
          }.buttonStyle(.plain).modifier(signOutDialog)
        } else {
          HStack {
            Text(text("settings.signOut"))
            Spacer()
            quiet(text("settings.signOutButton")) { signingOut = true }.modifier(signOutDialog)
          }.frame(minHeight: regular ? 55 : 62)
        }
        Divider()
        Button(role: .destructive) {
          deleting = true
        } label: {
          Text(text("settings.delete")).foregroundStyle(colors.destructive)
            .frame(minHeight: 44).contentShape(.rect)
        }.modifier(deletionDialog).settingsRow(regular: regular)
      }
    }

    private enum Page: String, Hashable {
      case account, mailboxes, profiles, reading, calendar, signatures, templates, rules,
        notifications,
        appearance,
        privacy, language
      var title: String { text("settings.destinations." + rawValue) }
      var icon: String {
        switch self {
        case .account: "person.crop.circle"
        case .mailboxes: "at"
        case .profiles: "person.crop.rectangle.stack"
        case .reading: "text.book.closed"
        case .calendar: "calendar"
        case .signatures: "signature"
        case .templates: "doc.on.doc"
        case .rules: "arrow.triangle.branch"
        case .appearance: "paintbrush"
        case .notifications: "bell"
        case .privacy: "hand.raised"
        case .language: "translate"
        }
      }
    }

    private let colors = AccountColors()
    private var bodyFont: Font { regular ? .subheadline : .body }
    private var scopes: [MailboxScope] {
      #if REGISTRATION
        guard case .account(let current) = state else { return [] }
        return session.refresh?.workers.map(\.scope).filter { $0.account == current.account } ?? []
      #else
        return []
      #endif
    }

    private func group<Content: View>(_ key: String? = nil, @ViewBuilder content: () -> Content)
      -> some View
    {
      accountGroup(key, regular: regular, content: content)
    }

    private func card(_ account: AccountSession, detail: Bool) -> some View {
      let plain = regular && !detail
      let contact: String?
      let name: String
      #if REGISTRATION
        contact = try? session.adapter?.contactEmail(account: account.account)
        name = detail ? text("settings.productAccount") : contact ?? text("settings.productAccount")
      #else
        contact = "mara.novak@icloud.com"
        name = "Mara Novak"
      #endif
      let diameter: CGFloat = detail ? (regular ? 55 : 62) : (regular ? 37 : 52)
      let provider = text("providers." + account.provider.rawValue)
      let subtitle =
        detail
        // The sentence joins a line here, so it drops its full stop.
        ? [
          contact,
          text("registration.account", ["provider": provider]).trimmingCharacters(
            in: .punctuationCharacters),
        ].compactMap { $0 }.joined(separator: " · ")
        : (regular ? Page.account.title : text("settings.accountPrivateSync"))
      return HStack(spacing: detail ? (regular ? 17 : 18) : (regular ? 12 : 14)) {
        Circle().fill(colors.monogram).frame(width: diameter, height: diameter)
          .overlay {
            #if PILOT_TESTING
              Text(verbatim: "MN").font(
                (detail ? (regular ? .body : .title3) : bodyFont).weight(.semibold)
              )
              .foregroundStyle(MailColors.brandOnDeep)
            #else
              Image(systemName: "person.fill").foregroundStyle(MailColors.brandOnDeep)
            #endif
          }.dynamicTypeSize(.large).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(name).font(
            regular
              ? (detail ? .headline : .subheadline.weight(.semibold)) : .title3.weight(.semibold)
          ).foregroundStyle(colors.primary)
          Text(subtitle).font(detail ? .subheadline : .footnote).foregroundStyle(colors.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if !regular && !detail {
          Image(systemName: "chevron.right").accessibilityHidden(true).font(.caption)
            .foregroundStyle(colors.secondary)
        }
      }.padding(.horizontal, detail ? (regular ? 18 : 21) : (regular ? 9 : 16))
        .frame(minHeight: detail ? (regular ? 88 : 104) : (regular ? 51 : 76))
        .background(
          plain ? (page == .account ? colors.selection : .clear) : colors.quiet,
          in: .rect(cornerRadius: regular ? 11 : (detail ? 16 : 22))
        )
        .contentShape(Rectangle()).privacySensitive()
    }

    @ViewBuilder private func settings(_ account: AccountSession) -> some View {
      if regular {
        columns {
          back(text("settings.backToMail")) { dismiss() }
          HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.footnote).accessibilityHidden(true)
            TextField(
              text("search.placeholder"), text: $query,
              prompt: Text(text("search.placeholder")).foregroundStyle(colors.secondary)
            ).foregroundStyle(colors.primary).autocorrectionDisabled()
          }.font(.subheadline).foregroundStyle(colors.secondary).padding(.horizontal, 10).frame(
            minHeight: 32
          ).background(
            colors.quiet, in: .rect(cornerRadius: 10))
          destinations(account).padding(.top, 6)
        } detail: {
          let selected = page ?? .privacy
          let device = selected == .account ? selectedSummary : nil
          let replacing = selected == .account ? replacement.shown : nil
          let stored = selected == .privacy ? storagePage : nil
          let reported = selected == .privacy && reporting
          let title =
            replacing == nil
            ? device?.name ?? stored?.title
              ?? (reported ? text("errorReporting.title") : selected.title)
            : text("recoveryKeyReplacement.title")
          HStack(spacing: 10) {
            if device != nil || replacing != nil || stored == .mailboxes {
              Button {
                if stored == .mailboxes {
                  storagePage = .export
                } else if replacing == nil {
                  selectedDevice = nil
                } else {
                  replacement.dismiss()
                }
              } label: {
                Image(systemName: "chevron.left").font(.footnote.weight(.semibold))
                  .foregroundStyle(colors.primary).frame(width: 32, height: 32)
                  .background(colors.quiet, in: .circle)
                  .padding(6).contentShape(.rect).padding(-6)
                  // The chevron keeps its size while the title grows, so it stays in the circle.
                  .dynamicTypeSize(.large).accessibilityLabel(text("settings.back"))
              }
            }
            Text(title).font(.headline).foregroundStyle(colors.primary)
              .accessibilityAddTraits(.isHeader)
            Spacer()
            MobileAccountTitle(title).frame(maxWidth: 300)
          }.frame(minHeight: 44)
          if let replacing {
            replacementForm(replacing, account)
          } else if let device {
            deviceDetail(device, account)
          } else if let stored, let storage {
            StoragePageContent(page: stored, model: storage, regular: regular) {
              storagePage = $0
            }.id(stored)
          } else if reported {
            reportingPage()
          } else {
            detail(selected, account).id(selected).padding(.top, selected == .account ? 0 : 12)
          }
        }
      } else {
        destinations(account)
          .navigationTitle(text("settings.title")).navigationBarTitleDisplayMode(.inline)
          .toolbar {
            if !inPhoneStack {
              ToolbarItem(placement: .topBarLeading) {
                back(text("settings.backToMail")) { dismiss() }
              }
            }
            ToolbarItem(placement: .principal) { MobileAccountTitle(text("settings.title")) }
          }
          .navigationDestination(item: $page) { destination in
            pushed(detail(destination, account))
              .tint(colors.ink)
              .navigationTitle(destination.title).navigationBarTitleDisplayMode(.inline)
              .toolbar {
                ToolbarItem(placement: .principal) { MobileAccountTitle(destination.title) }
              }
              .navigationDestination(item: $selectedDevice) { id in
                if let device = trusted?.first(where: { $0.id == id }) {
                  pushed(deviceDetail(device, account))
                    .navigationTitle(device.name).navigationBarTitleDisplayMode(.inline)
                }
              }
              .navigationDestination(item: $storagePage) { stored in
                if let storage {
                  pushed(StoragePages(page: stored, model: storage)).tint(colors.ink)
                }
              }
              .navigationDestination(isPresented: $reporting) {
                let title = text("errorReporting.title")
                pushed(reportingPage()).tint(colors.ink)
                  .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                  .toolbar { ToolbarItem(placement: .principal) { MobileAccountTitle(title) } }
              }
              .navigationDestination(
                isPresented: Binding(
                  get: { replacement.shown != nil }, set: { if !$0 { replacement.dismiss() } })
              ) {
                if let shown = replacement.shown {
                  let title = text("recoveryKeyReplacement.title")
                  pushed(replacementForm(shown, account))
                    .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                    .navigationBarBackButtonHidden(busy)
                    .toolbar { ToolbarItem(placement: .principal) { MobileAccountTitle(title) } }
                }
              }
          }
      }
    }

    private func back(_ label: String, action: @escaping () -> Void) -> some View {
      Button(action: action) {
        Image(systemName: "chevron.left").frame(width: 44, height: 44)
          .foregroundStyle(colors.primary).dynamicTypeSize(.large)
      }.accessibilityLabel(label).buttonStyle(.plain).glassEffect(
        .regular.tint(colors.glassTint), in: Circle())
    }

    private func destination(_ row: Page, selected: Bool, radius: CGFloat = 10) -> some View {
      HStack(spacing: regular ? 10 : 12) {
        Image(systemName: row.icon)
          .font(regular && row == .language ? .footnote : .subheadline)
          .accessibilityHidden(true)
          .frame(width: regular ? 18 : 24).foregroundStyle(colors.ink)
          // The icon keeps its size while the name grows, as in Mailboxes.
          .dynamicTypeSize(.large)
        Text(row.title).fontWeight(selected ? .semibold : .regular)
          .foregroundStyle(colors.primary)
        Spacer()
        if !regular {
          Disclosure(regular: regular)
        }
      }.frame(minHeight: regular ? 32 : 52).padding(.horizontal, regular ? 9 : 16)
        .background(selected ? colors.selection : .clear, in: .rect(cornerRadius: radius))
        .contentShape(Rectangle())
    }

    private func destinations(_ account: AccountSession) -> some View {
      let sections: [(String, [Page])] = [
        ("accounts", [.mailboxes, .profiles]), ("mail", [.reading, .calendar]),
        ("composing", [.signatures, .templates]),
        ("automation", [.rules, .notifications]),
        ("application", [.appearance, .language, .privacy]),
      ]
      return ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if query.isEmpty || Page.account.title.localizedCaseInsensitiveContains(query) {
            Button {
              page = .account
            } label: {
              card(account, detail: false)
            }
            .accessibilityAddTraits(page == .account ? .isSelected : [])
          }
          ForEach(sections, id: \.0) { section in
            let rows = section.1.filter {
              query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
            }
            if !rows.isEmpty {
              if regular {
                Text(text("settings.sections." + section.0)).font(.footnote.weight(.semibold))
                  .foregroundStyle(colors.secondary).padding(.leading, 9)
                  .padding(.top, 2).padding(.bottom, -5)
              }
              VStack(spacing: 0) {
                ForEach(rows, id: \.self) { row in
                  if !regular && row != rows.first { Divider().padding(.horizontal, 16) }
                  let selected = regular && (page ?? .privacy) == row
                  Button {
                    page = row
                    // Most iPad pages inside an area have no Back; the area's row returns to it.
                    storagePage = nil
                    reporting = false
                  } label: {
                    destination(row, selected: selected)
                  }.accessibilityAddTraits(selected ? .isSelected : [])
                }
              }.background(regular ? Color.clear : colors.quiet, in: .rect(cornerRadius: 22))
            }
          }
        }.buttonStyle(.plain).font(bodyFont).padding(.horizontal, regular ? 0 : 16).padding(
          .top, regular ? 0 : 8)
      }.background(regular ? Color.clear : colors.content)
    }

    @ViewBuilder private func detail(_ page: Page, _ account: AccountSession) -> some View {
      if page == .notifications {
        let profile = scene?.activeProfile ?? "default"
        MobileNotifications(
          account: account, scopes: scopes, profile: profile, profiles: profiles(account),
          regular: regular
        )
        .id(profile)
      } else {
        let reveal =
          page == .mailboxes
          ? account.mailboxes.first { $0.id == refused }.map(current)?.access : nil
        ScrollViewReader { proxy in
          ScrollView {
            VStack(alignment: .leading, spacing: regular ? 20.7 : 24) {
              switch page {
              case .account: devices(account)
              case .mailboxes: emailAccounts(account)
              case .appearance:
                AppearancePage(
                  catalog: catalog, regular: regular,
                  list: writing(account)?.list(scene?.activeProfile ?? "default"))
              case .signatures:
                if let model = writing(account) {
                  SignaturesPage(
                    model: model, catalog: catalog, regular: regular,
                    identities: scene?.signatureIdentities ?? []
                  ) { command in
                    #if REGISTRATION
                      guard let window = anchor.window else { throw SessionFailure.unavailable }
                      _ = try await session.perform(in: window) {
                        try await $0.synchronize(command, for: account.account)
                      }
                    #endif
                  }.id(ObjectIdentifier(model))
                }
              case .templates:
                if let model = writing(account) {
                  TemplatesPage(
                    model: model, catalog: catalog, regular: regular,
                    profiles: templateProfiles(account)
                  ).id(ObjectIdentifier(model))
                }
              case .rules:
                if let model = writing(account) {
                  RulesPage(
                    writing: model, catalog: catalog, regular: regular,
                    profiles: templateProfiles(account).map {
                      .init(
                        id: $0.id, name: $0.name, connections: scene?.connections(in: $0.id) ?? [])
                    }, editing: $ruleEditor
                  ).id(ObjectIdentifier(model))
                }
              case .calendar: calendars(account)
              case .reading:
                #if REGISTRATION
                  let model = session.markReadSettings(for: account.account)
                  let readingProfiles = profiles(account)
                #else
                  let model = sampleReading
                  // The pilot mailbox worker opens Personal messages under "personal".
                  let readingProfiles = profiles(account).map {
                    (id: $0.id == "default" ? "personal" : $0.id, name: $0.name)
                  }
                #endif
                ReadingSettings(profiles: readingProfiles, model: model, regular: regular)
              case .profiles:
                group(Page.profiles.title) {
                  ForEach(profiles(account), id: \.id) { profile in
                    Label(profile.name, systemImage: "person.crop.circle").frame(minHeight: 52)
                  }
                }
              case .privacy: privacy(account)
              case .language:
                group(Page.language.title) {
                  languageRow(text("language.systemDefault"), code: nil)
                  ForEach(catalog.languages, id: \.code) { language in
                    languageRow(language.name, code: language.code)
                  }
                }
              case .notifications: EmptyView()
              }
            }.font(bodyFont).padding(.horizontal, regular ? 0 : 16)
              .padding(.top, regular ? 0 : (page == .account ? 8 : 21)).padding(.bottom, 24)
          }.background(colors.content.ignoresSafeArea()).privacySensitive()
            .task(id: page == .mailboxes && phase == .active) {
              if page == .mailboxes && phase == .active { await scene?.refreshSenders() }
            }
            // The password entry can appear below its row after the mailbox was checked again.
            .task(id: reveal) {
              guard let reveal, let refused else { return }
              proxy.scrollTo(refused, anchor: .center)
              // At large text sizes the row alone can fill the screen.
              proxy.scrollTo("password.\(refused)", anchor: .center)
              if reveal == .authorizationRequired { self.refused = nil }
            }
        }
      }
    }

    private func languageRow(_ title: String, code: String?) -> some View {
      Button {
        catalog.override = code
        languageOverride = catalog.override
      } label: {
        HStack {
          Text(title)
          Spacer()
          if languageOverride == code { Image(systemName: "checkmark").accessibilityHidden(true) }
        }.frame(minHeight: 52).contentShape(Rectangle())
      }.accessibilityAddTraits(languageOverride == code ? .isSelected : [])
    }

    private func writing(_ account: AccountSession) -> WritingSettings? {
      #if REGISTRATION
        guard let adapter = session.adapter else { return nil }
        return session.writingSettings(for: account.account, adapter: adapter)
      #else
        return sampleWriting
      #endif
    }

    @ViewBuilder private func calendars(_ account: AccountSession) -> some View {
      #if REGISTRATION
        let calendars = session.calendars(for: account.account)
        // Mailboxes that need sign-in have no window, and still belong to their Profile. Nil when
        // that cannot be read.
        let assigned = session.adapter.flatMap { adapter in
          try? account.mailboxes.map { try adapter.assignedProfile($0.id) }
        }
      #else
        let calendars: Calendars? = MobileWindow.calendars
        let assigned = scene?.openProfiles
      #endif
      if let calendars {
        CalendarSettings(
          calendars: calendars,
          profiles: templateProfiles(account).map {
            .init(
              id: $0.id, name: $0.name, address: scene?.calendarAddress(in: $0.id),
              opens: assigned?.contains($0.id) != false)
          }, catalog: catalog, regular: regular, present: signInCalendar)
      }
    }

    private func signInCalendar(_ signIn: @MainActor () async throws -> Void) async throws {
      #if REGISTRATION
        guard let window = anchor.window else { throw SessionFailure.unavailable }
        try await session.perform(in: window) { _ in try await signIn() }
      #else
        try await signIn()
      #endif
    }

    private func templateProfiles(_ account: AccountSession) -> [(id: String, name: String)] {
      #if REGISTRATION
        profiles(account)
      #else
        profiles(account).map { ($0.id == "default" ? "personal" : $0.id, $0.name) }
      #endif
    }

    private func profiles(_ account: AccountSession) -> [(id: String, name: String)] {
      #if REGISTRATION
        return [("default", text("profiles.primary"))]
          + session.mobile.profiles.filter { $0.id != "default" }.map { ($0.id, $0.name) }
      #else
        return [("default", "Personal"), ("work", "Work")]
      #endif
    }

    private func profileName(_ account: AccountSession) -> String {
      profiles(account).first?.name ?? text("profiles.primary")
    }

    private func privacy(_ account: AccountSession) -> some View {
      VStack(alignment: .leading, spacing: regular ? 20.7 : 23) {
        ReportingGroup(catalog: catalog, regular: regular) {
          // The iPad shows this page unselected. A narrow window pushes Error Reporting from it.
          page = .privacy
          reporting = true
        }
        RemoteContentGroup(regular: regular)
        #if REGISTRATION
          if let assistance = session.assistance, assistance.accountID == account.account.id {
            AssistanceGroup(
              regular: regular, profiles: profiles(account),
              enabled: { assistance.enabled(profile: $0) },
              setEnabled: { enabled, profile in
                do { try assistance.setEnabled(enabled, profile: profile) } catch { failed = true }
              }, check: assistance.unavailability,
              active: scene?.activeProfile ?? "default")
          }
        #else
          AssistanceGroup(
            regular: regular, profiles: [("default", "Personal")],
            enabled: { _ in sampleAssistance }, setEnabled: { on, _ in sampleAssistance = on },
            check: { nil })
        #endif
        if let storage {
          StorageGroup(model: storage, regular: regular) { storagePage = $0 }
        }
      }
    }

    private func caption(_ title: String, _ detail: String, warning: Bool = false) -> some View {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).lineHeight(regular ? nil : .multiple(factor: 22 / 17))
        Text(detail).font(.footnote).lineHeight(regular ? nil : .multiple(factor: 18 / 13))
          .foregroundStyle(warning ? colors.warning : colors.secondary)
      }.settingsRow(detail: true, regular: regular)
    }

    private func deviceSymbol(_ device: TrustedDeviceSummary) -> String {
      switch device.kind {
      case "iphone": "iphone"
      case "ipad": "ipad"
      case "mac": "laptopcomputer"
      default: "laptopcomputer.and.iphone"
      }
    }

    private func activity(_ device: TrustedDeviceSummary) -> String {
      if device.current {
        return text(
          UIDevice.current.userInterfaceIdiom == .pad
            ? "revocation.thisIpad" : "revocation.thisIphone")
      }
      guard let activeAt = device.activeAt else {
        let added = Date(timeIntervalSince1970: device.registeredAt / 1000)
        return text(
          "revocation.added",
          ["date": added.formatted(Date.FormatStyle(date: .abbreviated, locale: interfaceLocale))])
      }
      let date = Date(timeIntervalSince1970: activeAt / 1000)
      let calendar = Calendar.autoupdatingCurrent
      let today = calendar.isDateInToday(date)
      if today || calendar.isDateInYesterday(date) {
        return text(
          today ? "revocation.lastActiveToday" : "revocation.lastActiveYesterday",
          ["time": clock(date)])
      }
      return text(
        "revocation.lastActive",
        ["date": date.formatted(.relative(presentation: .named).locale(interfaceLocale))])
    }

    private var selectedSummary: TrustedDeviceSummary? {
      trusted?.first { $0.id == selectedDevice }
    }

    private func deviceRow(_ key: String, _ value: String) -> some View {
      SettingsRow(title: text("revocation." + key), regular: regular) {
        Text(value).multilineTextAlignment(.trailing)
      }
    }

    private func deviceDetail(_ device: TrustedDeviceSummary, _ account: AccountSession)
      -> some View
    {
      let name = ["name": device.name]
      let currentProposal = proposal?.device == device.id
      return ScrollView {
        VStack(alignment: .leading, spacing: regular ? 20 : 26) {
          if regular || !currentProposal {
            group {
              HStack(spacing: 16) {
                Image(systemName: deviceSymbol(device)).font(.title2)
                  .frame(width: 60, height: 60).background(colors.content, in: Circle())
                  // The symbol keeps its size while the name grows, so it stays in the circle.
                  .dynamicTypeSize(.large).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                  Text(device.name).font(regular ? .headline : .title3.weight(.semibold))
                  if let kind = device.kind, ["iphone", "ipad", "mac"].contains(kind) {
                    Text(text("revocation.kind_" + kind)).font(.subheadline).foregroundStyle(
                      colors.secondary)
                  }
                }
              }.padding(.horizontal, 2).frame(minHeight: regular ? 87 : 92)
            }
            group {
              if device.current {
                deviceRow("status", text("revocation.currentDevice"))
                Divider()
              }
              let added = Date(timeIntervalSince1970: device.registeredAt / 1000)
              deviceRow(
                "addedLabel",
                added.formatted(Date.FormatStyle(date: .abbreviated, locale: interfaceLocale)))
              if !device.current, let active = device.activeAt {
                Divider()
                deviceRow(
                  "lastActiveLabel",
                  clock(
                    Date(timeIntervalSince1970: active / 1000),
                    on: Date.FormatStyle(date: .abbreviated)))
              }
            }
          }
          if device.current {
            Text(
              text(
                UIDevice.current.userInterfaceIdiom == .pad
                  ? "revocation.signOutIpad" : "revocation.signOutIphone")
            )
            .font(.footnote).foregroundStyle(colors.secondary)
          } else if currentProposal, let proposal {
            removalForm(device.name, account, id: proposal.proposal, submitted: proposal.submitted)
          } else if proposal == nil {
            if device.activeAt == nil {
              Text(text("revocation.notReported")).font(.footnote).foregroundStyle(colors.secondary)
            }
            group {
              Button(role: .destructive) {
                confirmRemoval = true
              } label: {
                Text(text("settings.remove")).foregroundStyle(colors.destructive)
              }.accessibilityLabel(text("revocation.remove", name)).settingsRow(regular: regular)
            }
          }
          if let removalNotice {
            Text(removalNotice).font(.footnote).foregroundStyle(colors.warning)
          }
        }.font(bodyFont).padding(.horizontal, regular ? 0 : 16)
          .padding(.top, regular ? 0 : 8).padding(.bottom, 24)
      }
      .background(colors.content.ignoresSafeArea()).privacySensitive()
      .alert(text("revocation.confirmTitle", name), isPresented: $confirmRemoval) {
        Button(text("revocation.cancel"), role: .cancel) {}
        Button(text("revocation.remove", name), role: .destructive) {
          removeDevice(.revoke(device: device.id), account)
        }
      } message: {
        Text(text("revocation.confirmPhone", name))
      }
    }

    private func removalKey(_ account: AccountSession, id: String) -> String? {
      #if REGISTRATION
        guard phase == .active, let adapter = session.adapter,
          (try? adapter.preparedRemoval(account: account.account))?.proposal == id
        else { return nil }
        return try? adapter.backupPrompt(account: account.account).recovery
      #else
        return nil
      #endif
    }

    @ViewBuilder private func removalForm(
      _ deviceName: String, _ account: AccountSession,
      id: String, submitted: Bool
    ) -> some View {
      let name = ["name": deviceName]
      if let key = removalKey(account, id: id) {
        VStack(alignment: .leading, spacing: 10) {
          Text(text("revocation.proposal", name)).font(.footnote.weight(.semibold))
          group {
            Text(key).font(.body.monospaced()).fixedSize(horizontal: false, vertical: true)
              .accessibilityLabel(key.replacing("-", with: ", ")).padding(
                .vertical, 12)
          }
          Text(text("revocation.prompt", name)).font(.footnote).foregroundStyle(colors.secondary)
          group {
            TextField(text("revocation.label"), text: $removalEntry)
              .textInputAutocapitalization(.characters).autocorrectionDisabled().frame(
                minHeight: 44)
          }
          let actions =
            regular ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
          actions {
            Button(role: .destructive) {
              removeDevice(
                .confirmRevocation(removalEntry, proposal: id) { current in
                  removalNotice = text(current ? "revocation.removed" : "revocation.superseded")
                }, account)
            } label: {
              Text(text("revocation.remove", name)).frame(
                maxWidth: regular ? nil : .infinity, minHeight: 44)
            }.buttonStyle(.borderedProminent)
              // White text needs the Light red in both appearances.
              .tint(MailColors(scheme: .light).destructive).disabled(removalEntry.count != 4)
            if !submitted {
              Button(text("revocation.cancel"), role: .cancel) {
                removeDevice(.cancelRevocation(proposal: id), account)
              }.frame(minHeight: 44)
            }
          }
        }
      } else if phase == .active {
        Button(text("common.retry")) { selectedDevice = nil }
      }
    }

    private func removeDevice(_ command: SessionCoordinator.SyncCommand, _ account: AccountSession)
    {
      #if REGISTRATION
        guard !busy, let window = anchor.window, let adapter = session.adapter else { return }
        busy = true
        let target = proposal?.device
        removalNotice = nil
        removalEntry = ""
        Task {
          defer { busy = false }
          do {
            let result = try await session.perform(in: window) { coordinator in
              guard sameAccount(try adapter.state(), state) else {
                throw SessionFailure.invalidIdentity
              }
              return try await coordinator.synchronize(command, for: account.account)
            }
            guard sameAccount(result, state) else { retry(); return }
            proposal = try adapter.preparedRemoval(account: account.account)
            if selectedDevice == nil {
              await loadDevices(account)
            } else if case .cancelRevocation = command {
              selectedDevice = nil
            } else if proposal?.device != selectedDevice {
              selectedDevice = nil
            }
          } catch {
            guard sameAccount(try? adapter.state(), state) else { retry(); return }
            proposal = try? adapter.preparedRemoval(account: account.account)
            switch (command, error) {
            case (_, SessionFailure.cancelled): return
            case (.revoke, SyncFailure.changed): selectedDevice = nil
            case (.confirmRevocation, SyncFailure.rejected):
              removalNotice = text("revocation.mismatch")
            case (.confirmRevocation(_, let shown, _), SyncFailure.changed):
              if selectedDevice == nil { await loadDevices(account) }
              if let proposal, proposal.device == target, shown != proposal.proposal {
                if trusted?.contains(where: { $0.id == proposal.device }) == true {
                  selectedDevice = proposal.device
                }
                removalNotice = text("revocation.renewed")
              } else {
                selectedDevice = nil
              }
            case (.confirmRevocation, _) where proposal == nil:
              removalNotice = text("revocation.prepare-failed")
            case (.confirmRevocation, _): removalNotice = text("revocation.unconfirmed")
            case (.cancelRevocation(let shown), _):
              if proposal?.proposal == shown, proposal?.submitted == false {
                removalNotice = text("revocation.cancel-failed")
              } else {
                selectedDevice = nil
              }
            default: removalNotice = text("revocation.prepare-failed")
            }
          }
        }
      #else
        removalNotice = text("revocation.prepare-failed")
      #endif
    }

    private func replacementForm(
      _ shown: RecoveryKeyReplacement.Key, _ account: AccountSession
    ) -> some View {
      RecoveryKeyReplacementForm(
        replacement: shown, entry: $replacement.entry, regular: regular
      ) {
        replaceRecoveryKey(account)
      } cancel: {
        replacement.dismiss()
      }
    }

    // Shows a new key, or the one a lost reply left unconfirmed, then sends only a confirmed one.
    private func replaceRecoveryKey(_ account: AccountSession) {
      let shown = replacement.shown
      #if REGISTRATION
        guard !busy, let window = anchor.window, let adapter = session.adapter else { return }
        busy = true
        let command = replacement.command { replacement.prepare($0, revision: $1) }
        Task {
          defer { busy = false }
          do {
            let result = try await session.perform(in: window) { coordinator in
              guard sameAccount(try adapter.state(), state) else {
                throw SessionFailure.invalidIdentity
              }
              return try await coordinator.synchronize(command, for: account.account)
            }
            guard sameAccount(result, state) else {
              replacement.reset()
              retry()
              return
            }
            replacement.succeed(visible: page == .account)
          } catch {
            guard sameAccount(try? adapter.state(), state) else {
              replacement.reset()
              retry()
              return
            }
            let removal = try? adapter.preparedRemoval(account: account.account)
            report(
              replacement.fail(
                error, awaiting: shown.flatMap { try? adapter.awaitsReplacement($0.key) },
                removalPrepared: removal != nil))
          }
        }
      #else
        // The pilot loses the first reply, so Try Again can finish the sample replacement.
        let entry = replacement.entry
        _ = replacement.command { _, _ in }
        if let shown, entry.uppercased() != "4NYQ" || !shown.unconfirmed {
          let error: any Error =
            entry.uppercased() == "4NYQ" ? SessionFailure.offline : SyncFailure.rejected
          report(replacement.fail(error, awaiting: true, removalPrepared: false))
          return
        }
        if shown == nil {
          replacement.prepare(
            "T8WN-3KQ5-ZR2D-H6VB-9PXE-M4CJ-W7FA-2LTN-Q5RG-8DHK-X3MV-6BZP-4NYQ", revision: 1)
        }
        replacement.succeed(visible: true)
      #endif
    }

    private func report(_ outcome: RecoveryKeyReplacement.Outcome) {
      switch outcome {
      case .kept(let notice?): AccessibilityNotification.Announcement(text(notice)).post()
      case .kept, .cancelled: break
      case .failed: failed = true
      }
    }

    @ViewBuilder private func devices(_ account: AccountSession) -> some View {
      card(account, detail: true)
      if replacement.replaced {
        AccountNotice(
          message: text("recoveryKeyReplacement.replaced"), symbol: "checkmark.circle.fill",
          tint: colors.ink, regular: regular
        ).padding(.top, regular ? -11 : -14)
      }
      if let proposal, trusted?.contains(where: { $0.id == proposal.device }) != true,
        rosterFailure != nil || trusted != nil
      {
        removalForm(
          text("revocation.device"), account, id: proposal.proposal, submitted: proposal.submitted)
      }
      if let supersededRemoval, selectedDevice == nil {
        Text(text("revocation.superseded")).foregroundStyle(colors.secondary)
          .task(id: phase) {
            #if REGISTRATION
              guard phase == .active, !Task.isCancelled else { return }
              _ = try? session.adapter?.supersededRemoval(
                account: account.account, acknowledging: supersededRemoval)
            #endif
          }
      } else if let removalNotice, selectedDevice == nil {
        Text(removalNotice).foregroundStyle(colors.secondary)
      }
      VStack(alignment: .leading, spacing: 10) {
        group(text("revocation.title")) {
          if let trusted {
            ForEach(trusted) { device in
              if device.id != trusted.first?.id { Divider() }
              Button {
                removalNotice = nil
                selectedDevice = device.id
              } label: {
                HStack(spacing: 12) {
                  Image(systemName: deviceSymbol(device)).font(regular ? .caption : .footnote)
                    .symbolRenderingMode(.monochrome)
                    .frame(minWidth: regular ? 20 : 24).foregroundStyle(colors.ink)
                  caption(device.name, activity(device))
                  Spacer()
                  Disclosure(
                    value: device.current ? text("revocation.currentDevice") : nil,
                    regular: regular)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityHint(text("revocation.showsDetails"))
            }
          } else if let rosterFailure {
            let renew = rosterFailure == .staleAuthentication
            let title =
              renew
              ? text(
                "registration.signInAgain",
                ["provider": text("providers." + account.provider.rawValue)])
              : text("common.retry")
            Button(title) { Task { await loadDevices(account, renew: renew) } }.frame(minHeight: 52)
              .foregroundStyle(colors.ink)
          } else {
            ProgressView().frame(minHeight: 52)
          }
        }.task(id: selectedDevice) { if selectedDevice == nil { await loadDevices(account) } }
        Text(text("revocation.footer")).font(regular ? .footnote : .subheadline)
          .foregroundStyle(colors.secondary).padding(.horizontal, regular ? 14 : 16)
      }
      group(text("recovery.label")) {
        HStack(spacing: 12) {
          Image(systemName: "key").font(regular ? .caption2 : .footnote).accessibilityHidden(true)
            .frame(minWidth: regular ? 20 : 24)
            .foregroundStyle(colors.ink)
          caption(text("recovery.label"), text("recoveryKeyReplacement.detail"))
          Spacer(minLength: 0)
          quiet(text("recoveryKeyReplacement.replace")) { replaceRecoveryKey(account) }
            // The device list holds the sign-in window until it settles.
            .disabled(trusted == nil && rosterFailure == nil)
        }
      }.padding(.top, regular ? 0 : 1)
      let other: ProductProvider = account.provider == .apple ? .google : .apple
      if !account.providers.contains(other) {
        Button(text("signInMethods.link", ["provider": text("providers." + other.rawValue)])) {
          perform { try await $0.link(other) }
        }
      }
      VStack(alignment: .leading, spacing: 10) {
        removal(plain: false)
        Text(text("accountRemoval.mailboxesSeparate"))
          .font(regular ? .footnote : .subheadline).foregroundStyle(colors.secondary)
          .padding(.horizontal, regular ? 14 : 16)
      }.padding(.top, 2)
    }

    private func loadDevices(_ account: AccountSession, renew: Bool = false) async {
      trusted = nil
      rosterFailure = nil
      #if REGISTRATION
        supersededRemoval = try? session.adapter?.supersededRemoval(account: account.account)
        guard let window = anchor.window else { rosterFailure = .unavailable; return }
        do {
          var devices: [TrustedDeviceSummary]?
          let current = try await session.perform(in: window) { coordinator in
            devices = try await coordinator.devices(for: account.account, renew: renew).trusted
            guard let state = try session.adapter?.state() else { throw SessionFailure.unavailable }
            return state
          }
          guard sameAccount(current, state), !Task.isCancelled else { return }
          trusted = devices
          proposal = try session.adapter?.preparedRemoval(account: account.account)
        } catch {
          guard !Task.isCancelled else { return }
          rosterFailure = error as? SessionFailure ?? .unavailable
          proposal = try? session.adapter?.preparedRemoval(account: account.account)
        }
      #else
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        let now = Date.now.timeIntervalSince1970 * 1000
        trusted = [
          .init(
            id: "mac", name: "Mara’s MacBook Pro", kind: "mac", registeredAt: 1791676800000,
            activeAt: now - 3600000, current: false),
          .init(
            id: "phone", name: "Mara’s iPhone", kind: "iphone", registeredAt: 1791676800000,
            activeAt: tablet ? now - 3600000 : nil, current: !tablet),
          .init(
            id: "pad", name: "iPad Air", kind: "ipad", registeredAt: 1791676800000,
            activeAt: tablet ? nil : now - 259200000, current: tablet),
        ]
      #endif
    }

    private func mailboxDetails(_ mailbox: SessionMailbox, _ account: AccountSession) -> (
      address: String, provider: String, profile: String, status: String
    ) {
      #if REGISTRATION
        let adapter = session.adapter
        let scope = scopes.first { $0.connection.id == mailbox.id }
        let address =
          scope.flatMap { try? adapter?.identity(in: $0).address }
          ?? (try? adapter?.mailboxAddress(mailbox.id))
        let provider = session.providerName(mailbox, address: address ?? "")
        let profile = scope?.profile ?? (try? adapter?.assignedProfile(mailbox.id))
        let name = profiles(account).first { $0.id == profile }?.name ?? ""
        return (address ?? provider, provider, name, accessStatus(mailbox, provider))
      #else
        switch mailbox.id {
        case "gmail": return ("mara.novak@gmail.com", "Gmail", "Personal", "Synced just now")
        case "icloud":
          return (
            "mara.novak@icloud.com", "iCloud Mail", "Personal",
            mailbox.access == .verified ? "Synced 2 min ago" : accessStatus(mailbox, "iCloud Mail")
          )
        case "imap": return ("mara@novak.cz", "IMAP", "Personal", accessStatus(mailbox, "IMAP"))
        case "offline":
          return ("mara@example.test", "IMAP", "Personal", accessStatus(mailbox, "IMAP"))
        default: return ("mara.novak@northwind.cz", "Microsoft 365", "Work", "Needs sign-in")
        }
      #endif
    }

    private func accessStatus(_ mailbox: SessionMailbox, _ provider: String) -> String {
      let imap = mailbox.consent == nil ? "imap-" : ""
      return switch mailbox.access {
      case .verified: text("mailboxes.states.connected")
      case .cached: text("mailboxes.states.\(imap)cached", ["provider": provider])
      case .authorizationRequired:
        text("mailboxes.states.\(imap)authorization", ["provider": provider])
      case .unverified: text("registration.connecting")
      }
    }

    /// Adds what the running mailboxes learned since the saved access was last verified.
    private func current(_ mailbox: SessionMailbox) -> SessionMailbox {
      #if REGISTRATION
        SessionMailbox(
          id: mailbox.id, consent: mailbox.consent,
          access: session.mobile.runtime?.access(mailbox) ?? mailbox.access)
      #else
        mailbox
      #endif
    }

    /// Nil where a new password alone cannot repair the mailbox.
    private func imapRepair(_ mailbox: SessionMailbox) -> IMAPRepair? {
      guard mailbox.access == .authorizationRequired, mailbox.consent == nil else { return nil }
      #if REGISTRATION
        return try? session.adapter?.imapRepair(mailbox.id)
      #else
        let icloud = mailbox.id == "icloud"
        return IMAPRepair(
          id: mailbox.id, profile: "personal",
          setup: icloud
            ? .iCloud(address: "mara.novak@icloud.com")
            : IMAPSetup(
              address: "mara@novak.cz", host: "imap.example.test", port: 993, username: "",
              smtpHost: "smtp.example.test", smtpPort: 465, startTLS: false, smtpUsername: "mara"),
          separateSMTPPassword: !icloud)
      #endif
    }

    private func enterPassword(_ repair: IMAPRepair, inRow: Bool) -> some View {
      mailboxAction(
        "settings.enterPassword", label: "mailboxes.enterPassword", address: repair.setup.address,
        color: colors.ink, inRow: inRow
      ) {
        imapFailure = nil
        repairingIMAP = repair
      }.id("password.\(repair.id)")
    }

    /// A push button in the mailbox's row, or a row of its own below it.
    @ViewBuilder private func mailboxAction(
      _ title: String, label: String, address: String, color: Color, inRow: Bool,
      action: @escaping () -> Void
    ) -> some View {
      Group {
        if inRow {
          quiet(text(title), action: action)
        } else {
          Button(action: action) {
            Text(text(title)).foregroundStyle(color)
              .frame(maxWidth: .infinity, alignment: .leading)
              .settingsRow(regular: false).contentShape(.rect)
          }.buttonStyle(.plain)
        }
      }.accessibilityLabel(text(label, ["address": address]))
    }

    /// The mailbox's Profile, when this window can show its Outbox.
    private func outboxProfile(_ mailbox: MailboxScope.Connection.ID) -> String? {
      #if REGISTRATION
        let profile = try? session.adapter?.assignedProfile(mailbox)
      #else
        let profile: String? = "personal"
      #endif
      guard let profile, scene?.showsOutbox(in: profile) == true else { return nil }
      return profile
    }

    private func askToRemove(_ mailbox: SessionMailbox, _ account: AccountSession) {
      let data = mailboxDetails(mailbox, account)
      let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
      Task {
        #if REGISTRATION
          let profile = session.mobile.assignments[mailbox.id]
          let unsent = await session.unsent(mailbox.id, for: account.account)
          // The mailbox can move or go while its messages are read.
          guard let profile, session.mobile.assignments[mailbox.id] == profile else { return }
          guard let unsent else {
            removalFailure = MailboxRemoval.unchecked(
              address: data.address, device: device, catalog: catalog)
            return
          }
        #else
          let unsent = (try? await MobileWindow.drafts.unsent(of: mailbox.id)) ?? UnsentMail([])
        #endif
        removing = MailboxRemoval(
          mailbox, address: data.address, provider: data.provider, unsent: unsent,
          opensOutbox: outboxProfile(mailbox.id) != nil, device: device, catalog: catalog)
      }
    }

    private func remove(_ removal: MailboxRemoval, _ account: AccountSession) {
      perform(
        {
          try await $0.removeMailbox(removal.id, discarding: removal.unsent, for: account.account)
        }, removing: removal.id, interrupting: true
      ) { result in
        guard case .failure(let error) = result else { return true }
        removalFailure = removal.failure(error)
        // Its messages changed while the question was open.
        if removalFailure == nil,
          let mailbox = account.mailboxes.first(where: { $0.id == removal.id })
        {
          askToRemove(mailbox, account)
        }
        return false
      } unreadable: {
        #if REGISTRATION
          session.mobile.uncheckedRemoval = (removal.failures, account.account)
        #endif
      }
    }

    @ViewBuilder private func emailAccounts(_ account: AccountSession) -> some View {
      group(text("settings.mailboxConnections")) {
        ForEach(account.mailboxes.map(current), id: \.id) { mailbox in
          let data = mailboxDetails(mailbox, account)
          let repair = mailbox.access == .authorizationRequired
          let password = imapRepair(mailbox)
          // On iPhone an IMAP mailbox, or one that waits for sign-in, has its actions in rows of
          // their own, so the address keeps the row's width.
          let below = !regular && (mailbox.consent == nil || repair)
          // Beside the button there is no room for a status that asks for nothing.
          let quietStatus = regular ? !repair : !below && mailbox.access == .verified
          let remove = mailboxAction(
            "settings.remove", label: "mailboxes.remove", address: data.address,
            color: colors.destructive, inRow: !below
          ) { askToRemove(mailbox, account) }
          HStack(spacing: 12) {
            Image(systemName: "at").font(regular ? .caption : bodyFont).accessibilityHidden(true)
              .frame(minWidth: regular ? 20 : 24)
              .foregroundStyle(colors.ink)
            caption(
              // Break a long address after the @ instead of hyphenating its domain.
              data.address.replacing("@", with: "@\u{200B}"),
              [data.provider, data.profile, quietStatus ? "" : data.status]
                .filter { !$0.isEmpty }.joined(separator: " · "), warning: repair
            ).frame(maxWidth: .infinity, alignment: .leading)
            if repair, let provider = mailbox.consent, provider != .microsoft || microsoft {
              quiet(text("mailboxes.signIn")) {
                perform { try await $0.authorize(provider, connection: mailbox.id) }
              }.accessibilityHint(data.address)
            } else if regular, let password {
              enterPassword(password, inRow: true)
            } else if regular && !repair {
              Text(data.status).fontWeight(.medium).foregroundStyle(colors.secondary)
            }
            if !below { remove }
          }
          colors.separator.frame(height: 1)
          if below {
            if let password {
              enterPassword(password, inRow: false)
              colors.separator.frame(height: 1)
            }
            remove
            colors.separator.frame(height: 1)
          }
        }
        NavigationLink {
          pushed(connect(account))
        } label: {
          HStack(spacing: 12) {
            if regular {
              Image(systemName: "plus").font(.title3).frame(minWidth: 20).accessibilityHidden(true)
            }
            Text(text("mailboxes.addConnection"))
          }.foregroundStyle(colors.ink).settingsRow(regular: regular)
        }
        #if REGISTRATION
          if scopes.isEmpty {
            Button(text("common.retry"), action: retry).foregroundStyle(colors.ink)
          }
        #endif
      }
      .alert(
        removing?.title ?? "",
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        presenting: removing
      ) { removal in
        if removal.offersReview, let profile = outboxProfile(removal.id) {
          Button(text("mailboxes.removal.review")) { scene?.showOutbox(in: profile) }
        }
        Button(removal.action, role: .destructive) { remove(removal, account) }
        Button(text("common.cancel"), role: .cancel) {}
      } message: {
        Text($0.message)
      }
      .alert(
        removalFailure ?? "",
        isPresented: Binding(
          get: { removalFailure != nil }, set: { if !$0 { removalFailure = nil } })
      ) {}
      if let notice = account.removalNotice {
        group {
          Text(text(notice)).foregroundStyle(colors.warning)
            .settingsRow(detail: true, regular: regular)
          colors.separator.frame(height: 1)
          finishRemoval(account).foregroundStyle(colors.ink).settingsRow(regular: regular)
        }
      }
      if let scene { Observed { sendingSettings(scene, account) } }
    }

    /// For the setup pages, where no Email Accounts page can say it.
    @ViewBuilder private func unfinishedRemoval(_ account: AccountSession) -> some View {
      if let notice = account.removalNotice {
        Text(text(notice)).font(.callout).foregroundStyle(colors.warning)
        finishRemoval(account).foregroundStyle(colors.ink).frame(minHeight: 44)
      }
    }

    private func finishRemoval(_ account: AccountSession) -> some View {
      Button(text("common.retry")) {
        // The notice stays until the removal has finished.
        perform(
          { try await $0.finishRemoval(for: account.account) }, interrupting: true
        ) { _ in false }
      }
    }

    @ViewBuilder private func sendingSettings(_ scene: MobileScene, _ account: AccountSession)
      -> some View
    {
      let choices = scene.sendingConnections
      let revision = scene.senderRevision
      if let current = scene.profileSender {
        let selected = choices.first { $0.sender == current }
        let title = text("mailboxes.defaultConnection")
        group(text("mailboxes.sending")) {
          HStack {
            caption(
              title,
              regular
                ? text("mailboxes.defaultDetail")
                : text("mailboxes.defaultAddress", ["address": current.address]))
            Spacer(minLength: 0)
            PopUp(
              title: title,
              value: regular ? current.address : selected?.provider ?? current.address,
              selection: Binding(
                get: { selected?.scope },
                set: { scope in
                  guard let scope else { return }
                  scene.chooseDefault(scope, replacing: revision) { command in
                    perform { try await $0.synchronize(command, for: account.account) }
                  }
                }), regular: regular
            ) {
              if selected == nil { Text(current.address).tag(MailboxScope?.none).disabled(true) }
              ForEach(choices, id: \.scope) { choice in
                VStack {
                  Text(choice.sender.address.replacing("@", with: "@\u{200B}"))
                  Text(scene.senderDescription(choice.sender))
                }
                .tag(Optional(choice.scope))
                .disabled(
                  !account.mailboxes.contains {
                    $0.id == choice.sender.connection && $0.access == .verified
                  })
              }
            }
            .disabled(choices.isEmpty)
          }
        }
      }
      let aliases = choices.flatMap { choice in
        choice.aliases.map { (sender: $0, primary: choice.sender.address) }
      }
      let connections = AliasVerificationModel.connections(choices, mailboxes: account.mailboxes)
      VStack(alignment: .leading, spacing: 10) {
        if !aliases.isEmpty || !connections.isEmpty {
          group(text("mailboxes.identities")) {
            ForEach(aliases.indices, id: \.self) { index in
              if index != 0 { Divider() }
              HStack {
                caption(
                  aliases[index].sender.address,
                  text("mailboxes.aliasOf", ["address": aliases[index].primary]))
                Spacer()
                Text(text("mailboxes.verified")).foregroundStyle(colors.secondary)
              }
            }
            if !connections.isEmpty {
              if !aliases.isEmpty { Divider() }
              HStack {
                Text(text("aliasVerification.row"))
                Spacer(minLength: 0)
                quiet(text("aliasVerification.open")) {
                  verifyAlias(with: connections, scene, account)
                }
              }.frame(minHeight: regular ? 55 : 62)
            }
          }
        }
        Text(text("mailboxes.allowSending")).font(regular ? .footnote : .subheadline)
          .foregroundStyle(colors.secondary).padding(.horizontal, regular ? 14 : 16)
      }
    }

    private func verifyAlias(
      with connections: [AliasVerificationModel.Connection], _ scene: MobileScene,
      _ account: AccountSession
    ) {
      #if REGISTRATION
        guard let adapter = session.adapter else { return }
        let service = AccountAliases(adapter: adapter) { [session, anchor] in
          guard let window = anchor.window else { throw SessionFailure.unavailable }
          _ = try await session.perform(in: window) {
            try await $0.renewSignIn(for: account.account)
          }
        }
      #else
        let service = ScenarioAliases()
      #endif
      verification = AliasVerificationModel(connections: connections, service: service) {
        scene.add($0, in: $1)
      }
    }

    private func connect(_ account: AccountSession) -> some View {
      // Without a mailbox the only way back is out of the account.
      let first = account.mailboxes.isEmpty
      let sheet = first && regular
      let form = VStack(alignment: .leading, spacing: 12) {
        let profile = profileName(account)
        Text(regular ? text("mailboxes.addTo", ["profile": profile]) : text("mailboxes.addTitle"))
          .font(regular ? .title3 : .largeTitle.bold()).foregroundStyle(colors.primary)
          .padding(.bottom, regular ? 6 : 0)
          .accessibilityAddTraits(.isHeader)
        Text(
          regular
            ? text("mailboxes.addChoose") : text("mailboxes.addDescription", ["profile": profile])
        )
        .font(regular ? .subheadline : .body).foregroundStyle(colors.secondary)
        if let reason = account.setupReason {
          let key = "registration.mailboxNeeded." + reason
          let detail = text(key, ["provider": text("providers." + account.provider.rawValue)])
          Text(detail == key ? text("registration.setupFailed") : detail).font(.callout)
        }
        if first { unfinishedRemoval(account) }
        VStack(spacing: 0) {
          provider(.gmail)
          provider(.icloud)
          if microsoft { provider(.microsoft) }
          provider(.other)
        }
        .background(sheet ? colors.content : regular ? .clear : colors.quiet)
        .clipShape(.rect(cornerRadius: regular ? 11 : 20))
        .padding(regular ? 1 : 0)
        .overlay {
          if regular { RoundedRectangle(cornerRadius: 12).strokeBorder(colors.separator) }
        }
        .padding(.top, regular ? 8 : 16)
        if account.provider == .google && first {
          Button(text("registration.chooseMailbox")) {
            perform { try await $0.authorize(.gmail, chooseAccount: true) }
          }
        }
        if first && ["unavailable", "interrupted"].contains(account.setupReason) {
          Button {
            perform { try await $0.signIn(account.provider) }
          } label: {
            Text(
              text(
                "registration.signInAgain",
                ["provider": text("providers." + account.provider.rawValue)])
            )
            .frame(minHeight: 44).contentShape(.rect)
          }
        }
        if regular {
          HStack(spacing: 10) {
            if first {
              // Its touch target must not make the framed row taller.
              setupPrivacy.padding(.vertical, -6)
              setupCalendar(account).padding(.vertical, -6).padding(.leading, MailSpacing.s)
              Spacer(minLength: 0)
              quiet(text("common.cancel")) { signingOut = true }.modifier(signOutDialog)
            }
            Button {
              choose(selected)
            } label: {
              Text(text("mailboxes.continue")).padding(.horizontal, 3)
            }
            .fontWeight(.semibold).buttonStyle(.borderedProminent)
            .tint(colors.accent).buttonBorderShape(.roundedRectangle(radius: 7))
          }
          .font(.subheadline).padding(.top, 7)
          .frame(maxWidth: .infinity, alignment: .trailing)
        } else if first {
          setupCalendar(account)
          setupPrivacy
        }
      }.tint(colors.ink)
      return Group {
        if sheet {
          SetupSheet { form.padding(.horizontal, 32).padding(.top, 32).padding(.bottom, 8) }
        } else {
          ScrollView {
            form.frame(maxWidth: 510, alignment: .leading).padding(24)
              .padding(.top, first ? 10 : 0)
              .frame(maxWidth: .infinity)
          }.defaultScrollAnchor(regular ? .center : .top, for: .alignment)
            .background(colors.content.ignoresSafeArea())
            .toolbar {
              if first {
                ToolbarItem(placement: .topBarLeading) {
                  Group {
                    // A narrow iPad window keeps the sheet.
                    if UIDevice.current.userInterfaceIdiom == .pad {
                      Button(text("common.cancel")) { signingOut = true }
                    } else {
                      Button(text("onboarding.back"), systemImage: "chevron.left") {
                        signingOut = true
                      }
                      .topBarGlass()
                    }
                  }.modifier(signOutDialog)
                }
              }
            }
        }
      }
      .fullScreenCover(item: $unconfirmedKey) { recoveryKeyStep($0, account) }
    }

    private func choose(_ provider: Provider) {
      switch provider {
      case .gmail: perform { try await $0.authorize(.gmail) }
      case .microsoft: perform { try await $0.authorize(.microsoft) }
      case .icloud, .other:
        imapFailure = nil
        addingIMAP = provider
      }
    }

    private func connectIMAP(_ form: IMAPForm) {
      guard case .account(let account) = state, let setup = form.setup else { return }
      let login = AppleSession.imapLogin(
        setup, password: form.password,
        smtpPassword: form.smtpPassword.isEmpty ? nil : form.smtpPassword)
      signInIMAP(account) { try await $0.connectIMAP(login, for: account.account) }
    }

    private func repairIMAP(_ repair: IMAPRepair, password: String, smtpPassword: String) {
      #if REGISTRATION
        guard case .account(let account) = state else { return }
        let login = AppleSession.imapLogin(repair, password: password, smtpPassword: smtpPassword)
        signInIMAP(account) { try await $0.repairIMAP(login, for: account.account) }
      #else
        // The pilot's server takes a moment, then refuses every password.
        imapFailure = nil
        busy = true
        Task {
          try? await Task.sleep(for: .seconds(3))
          busy = false
          imapFailure = text("imap.failure.imap-refused")
        }
      #endif
    }

    #if REGISTRATION
      /// A form whose mailbox was removed, or added again, names servers that are no longer its own.
      private func closeReplacedRepair() {
        guard let repair = repairingIMAP, let adapter = session.adapter else { return }
        do {
          if try adapter.imapRepair(repair.id) != repair { repairingIMAP = nil }
        } catch {}  // A locked device cannot tell.
      }
    #endif

    private func signInIMAP(
      _ before: AccountSession,
      _ operation: @escaping (SessionCoordinator) async throws -> SessionState
    ) {
      imapFailure = nil
      perform(operation) { result in
        switch IMAPSignInOutcome(result, provider: before.provider, catalog: catalog) {
        case .connected:
          addingIMAP = nil
          repairingIMAP = nil
          return true
        case .cancelled: return false
        case .failed(let message):
          imapFailure = message
          return false
        }
      }
    }

    private func provider(_ provider: Provider) -> some View {
      let symbol =
        switch provider {
        case .gmail: "envelope"
        case .icloud: "icloud"
        case .microsoft: "building.2"
        case .other: "at"
        }
      let key = "onboarding.providers." + provider.rawValue
      let device = key + (regular ? ".detail_ipad" : ".detail_iphone")
      let detail = text(device) == device ? text(key + ".detail") : text(device)
      let chosen = regular && selected == provider
      return Button {
        if regular { selected = provider } else { choose(provider) }
      } label: {
        HStack(spacing: 14) {
          Image(systemName: symbol).fontWeight(.semibold)
            .foregroundStyle(chosen ? colors.accent : colors.primary)
            .frame(minWidth: regular ? 32 : 36, minHeight: regular ? 32 : 36)
            .background(
              chosen ? colors.accentOnFill : regular ? colors.quiet : colors.content,
              in: .rect(cornerRadius: regular ? 7 : 9)
            )
            .overlay {
              RoundedRectangle(cornerRadius: 9).strokeBorder(regular ? .clear : colors.rule)
            }
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: regular ? 2 : 4) {
            Text(text(key + ".name")).fontWeight(regular ? .semibold : .regular)
            Text(detail).font(.footnote)
              .foregroundStyle(chosen ? colors.accentOnFill : colors.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading)
          if !regular {
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(colors.secondary)
              .accessibilityHidden(true)
          }
        }.font(bodyFont).foregroundStyle(chosen ? colors.accentOnFill : colors.primary)
          .padding(.horizontal, 16).frame(minHeight: regular ? 61 : 66)
          .background(chosen ? colors.accent : .clear)
          .overlay(alignment: .top) {
            if provider != .gmail { colors.separator.frame(height: 1) }
          }
          .contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func perform(
      _ operation: @escaping (SessionCoordinator) async throws -> SessionState,
      removing: MailboxScope.Connection.ID? = nil, interrupting: Bool = false,
      settled: ((Result<SessionState, any Error>) -> Bool)? = nil,
      unreadable: (() -> Void)? = nil
    ) {
      #if REGISTRATION
        guard !busy else { return }
        failureKey = "registration.setupFailed"
        guard let window = anchor.window else { failed = true; return }
        busy = true
        Task {
          defer { busy = false }
          do {
            let result = try await session.perform(in: window, interrupting: interrupting) {
              coordinator in
              // Another window may have changed accounts while restoration was finishing.
              guard sameAccount(try session.adapter?.state(), state, removing: removing) else {
                throw SessionFailure.invalidIdentity
              }
              return try await operation(coordinator)
            }
            if case .account(let before) = state, before.mailboxes.isEmpty,
              case .account(let after) = result, after.account == before.account,
              after.mailboxes.count == 1, let mailbox = after.mailboxes.first,
              mailbox.access != .authorizationRequired, let adapter = session.adapter,
              let profile = try? adapter.assignedProfile(mailbox.id),
              let store = try? adapter.mailbox(
                account: after.account, connection: mailbox.id, profile: profile)
            {
              firstMailbox(store.scope)
            }
            // A sign-out returns to Sign In. The state read again below no longer names it.
            if result == .signedOut(.signOut) { signingIn = true }
            // `retry` closes Settings, and with it the form that shows a refusal.
            // A second attempt compares against this state before restoration finishes.
            if settled?(.success(result)) ?? true {
              retry()
            } else {
              session.mobile.update(session)
            }
          } catch {
            if let settled {
              if case .account(let before) = state,
                case .account(let now) = try? session.adapter?.state(),
                now.account == before.account
              {
                _ = settled(.failure(error))
                session.mobile.update(session)
                closeReplacedRepair()
              } else {
                addingIMAP = nil
                repairingIMAP = nil
                unreadable?()
                retry()
              }
            } else if session.adapter == nil, session.mobile.startupFailure != nil {
              failed = true
            } else if (error as? SessionFailure) == .cancelled
              || !sameAccount(try? session.adapter?.state(), state)
            {
              retry()
            } else {
              if case SessionFailure.removalUnpublished = error {
                failureKey = "accountRemoval.unpublished"
              }
              failed = true
            }
          }
        }
      #else
        // The isolated pilot has no registration, provider or delivery capabilities.
        // Its sign-in only moves the `signin` fixture on, as a real one does through `retry`.
        if case .signedOut = state { return retry() }
        if let settled { _ = settled(.failure(SessionFailure.unavailable)) } else { failed = true }
      #endif
    }
  }

  private struct IMAPSetupSheet: View {
    let icloud: Bool
    let regular: Bool
    let busy: Bool
    let failure: String?
    let connect: (IMAPForm) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var form: IMAPForm
    @State private var separate = false
    private let colors = AccountColors()

    init(
      icloud: Bool, regular: Bool, busy: Bool, failure: String?,
      connect: @escaping (IMAPForm) -> Void
    ) {
      self.icloud = icloud
      self.regular = regular
      self.busy = busy
      self.failure = failure
      self.connect = connect
      _form = State(initialValue: IMAPForm(icloud: icloud))
    }

    private var title: String { text(icloud ? "imap.providers.icloud" : "imap.providers.other") }
    private var ownSender: Bool { separate || !form.servers.smtpUsername.isEmpty }

    var body: some View {
      FormSheet(title: title, regular: regular, busy: busy) {
        Text(
          icloud
            ? text("imap.appPassword", ["provider": title]) : text("imap.enterSettings")
        ).font(.subheadline).foregroundStyle(colors.secondary)
          .lineHeight(regular ? .multiple(factor: 18.0 / 15) : nil)
          .padding(.horizontal, regular ? 0 : 8)
        group(nil) {
          row("imap.emailAddress") {
            TextField(
              "", text: Binding(get: { form.address }, set: { form.enter(address: $0) })
            ).keyboardType(.emailAddress).textContentType(.emailAddress)
              .accessibilityLabel(text("imap.emailAddress"))
          }
          divider
          row("imap.password") {
            SecureField("", text: $form.password).textContentType(.password)
              .accessibilityLabel(text("imap.password"))
          }
        }
        if !icloud {
          group("imap.incoming") {
            server(\.host, \.port, label: "imap.host", port: "imap.port")
            divider
            row("imap.usernameLabel") {
              TextField("", text: field(\.username), prompt: Text(form.address))
                .textContentType(.username).accessibilityLabel(text("imap.username"))
            }
            divider
            row("imap.securityLabel") {
              Text(text("imap.security.tls")).accessibilityLabel(text("imap.securityLabel"))
                .accessibilityValue(text("imap.security.tls"))
            }
          }
          group("imap.outgoing") {
            server(\.smtpHost, \.smtpPort, label: "imap.smtpHost", port: "imap.smtpPort")
            divider
            row("imap.securityLabel", boxed: false) {
              menu(
                text("imap.smtpSecurity"),
                value: text(form.startTLS ? "imap.security.starttls" : "imap.security.tls"),
                Binding(
                  get: { form.startTLS },
                  set: {
                    form.edit(\.startTLS, $0)
                  })
              ) {
                Text(text("imap.security.tls")).tag(false)
                Text(text("imap.security.starttls")).tag(true)
              }
            }
            divider
            row("imap.usernameLabel", boxed: false) {
              menu(
                text("imap.outgoing") + ", " + text("imap.usernameLabel"),
                value: text(ownSender ? "imap.otherUsername" : "imap.sameAsIncoming"),
                Binding(
                  get: { ownSender },
                  set: {
                    separate = $0
                    if !$0 {
                      form.edit(\.smtpUsername, "")
                      form.smtpPassword = ""
                    }
                  })
              ) {
                Text(text("imap.sameAsIncoming")).tag(false)
                Text(text("imap.otherUsername")).tag(true)
              }
            }
            if ownSender {
              divider
              row("imap.usernameLabel") {
                TextField(
                  "",
                  text: Binding(
                    get: { form.servers.smtpUsername },
                    set: {
                      // Keep this row while its text is cleared to type another name.
                      separate = true
                      form.edit(\.smtpUsername, $0)
                    }), prompt: Text(text("imap.sameAsIncoming"))
                ).textContentType(.username).accessibilityLabel(text("imap.smtpUsername"))
              }
              divider
              row("imap.password") {
                SecureField(
                  "", text: $form.smtpPassword, prompt: Text(text("imap.sameAsIncoming"))
                ).textContentType(.password).accessibilityLabel(text("imap.smtpPassword"))
              }
            }
          }
        }
        if !icloud, let domain = form.foundDomain {
          Label(
            text("imap.found", ["domain": domain]),
            systemImage: regular ? "checkmark" : "checkmark.circle.fill"
          ).font(.footnote).foregroundStyle(colors.secondary)
            .padding(.horizontal, regular ? 12 : 16).padding(.vertical, regular ? 9 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(regular ? colors.quiet : .clear, in: .rect(cornerRadius: 10))
        }
        if let failure { IMAPFailure(message: failure, regular: regular) }
      } extra: {
        Button(text("onboarding.back")) { dismiss() }
          .buttonStyle(QuietButton(colors: colors, regular: true))
      } confirm: {
        IMAPSignIn(regular: regular, busy: busy, enabled: form.setup != nil) {
          // A sender whose fields are hidden signs in as the incoming account.
          if !ownSender { form.smtpPassword = "" }
          connect(form)
          form.password = ""
          form.smtpPassword = ""
        }
      }
      .task(id: form.lookup == nil ? nil : form.address) {
        guard form.lookup != nil else { return }
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        #if REGISTRATION
          let found = await AppleSession.discover(form)
          // The address or a server may have changed while the lookup ran.
          guard !Task.isCancelled, form.lookup != nil, found.address == form.address else { return }
          let passwords = (form.password, form.smtpPassword)
          form = found
          (form.password, form.smtpPassword) = passwords
        #endif
      }
    }

    @ViewBuilder private var divider: some View {
      if !regular { Divider().padding(.leading, 16) }
    }

    private func field(_ path: WritableKeyPath<IMAPForm.Servers, String>) -> Binding<String> {
      Binding(get: { form.servers[keyPath: path] }, set: { form.edit(path, $0) })
    }

    private func group<Content: View>(
      _ title: String?, @ViewBuilder content: () -> Content
    ) -> some View {
      IMAPGroup(title: title, regular: regular, content: content)
    }

    private func row<Content: View>(
      _ title: String, boxed: Bool = true, @ViewBuilder content: () -> Content
    ) -> some View {
      FormRow(title: text(title), regular: regular, boxed: boxed, content: content)
    }

    private func menu<Content: View>(
      _ title: String, value: String, _ selection: Binding<Bool>,
      @ViewBuilder content: () -> Content
    ) -> some View {
      FormMenu(
        title: title, value: value, regular: regular, selection: selection, content: content)
    }

    private func server(
      _ host: WritableKeyPath<IMAPForm.Servers, String>,
      _ port: WritableKeyPath<IMAPForm.Servers, String>, label: String, port portLabel: String
    ) -> some View {
      row("imap.server", boxed: false) {
        // The iPhone port field reaches the divider to keep a 44 pt target.
        HStack(spacing: regular ? 12 : 0) {
          FormBox(
            shown: regular,
            content: TextField("", text: field(host)).keyboardType(.URL)
              .accessibilityLabel(text(label)))
          if !regular { Divider().frame(height: 22) }
          FormBox(
            shown: regular,
            content: TextField("", text: field(port)).keyboardType(.numberPad)
              .multilineTextAlignment(regular ? .leading : .trailing)
              .foregroundStyle(regular ? colors.primary : colors.secondary)
              .accessibilityLabel(text(portLabel))
              .frame(minWidth: regular ? 54 : 44, alignment: regular ? .leading : .trailing)
          ).fixedSize(horizontal: true, vertical: false)
        }
      }
    }
  }

  // A new password for a saved IMAP mailbox. Its servers stay as they are, so the notes name them.
  private struct IMAPPasswordSheet: View {
    let repair: IMAPRepair
    let regular: Bool
    let busy: Bool
    let failure: String?
    let connect: (_ password: String, _ smtpPassword: String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var password = ""
    @State private var smtpPassword = ""
    private let colors = AccountColors()

    var body: some View {
      let setup = repair.setup
      FormSheet(title: repair.title(catalog), regular: regular, busy: busy) {
        Text(text("imap.description")).font(.subheadline).foregroundStyle(colors.secondary)
          .lineHeight(regular ? .multiple(factor: 18.0 / 15) : nil)
          .padding(.horizontal, regular ? 0 : 8).offset(y: regular ? 0 : -2)
        IMAPGroup(title: nil, regular: regular) {
          FormRow(title: text("imap.emailAddress"), regular: regular) {
            Text(setup.address).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
              .truncationMode(.middle)
              // No language, so that a wrapped address gets no hyphen.
              .typesettingLanguage(.init(languageCode: .unavailable))
              .accessibilityLabel(text("imap.emailAddress")).accessibilityValue(setup.address)
          }
          if !regular { colors.separator.frame(height: 1).padding(.leading, 16) }
          // The row appears again when a large text size stacks it, which must not take the focus
          // from the other password.
          FormRow(
            title: text("imap.password"), regular: regular,
            focuses: password.isEmpty && smtpPassword.isEmpty
          ) {
            SecureField("", text: $password).textContentType(.password)
              .accessibilityLabel(text("imap.password"))
          }
        }
        if repair.asksForSMTPPassword {
          IMAPGroup(title: "imap.outgoing", regular: regular) {
            FormRow(title: text("imap.password"), regular: regular) {
              SecureField("", text: $smtpPassword, prompt: Text(text("imap.sameAsIncoming")))
                .textContentType(.password).accessibilityLabel(text("imap.smtpPassword"))
            }
          }
        }
        if let failure { IMAPFailure(message: failure, regular: regular) }
        VStack(alignment: .leading, spacing: regular ? 14 : 8) {
          ForEach(repair.notes(catalog), id: \.self) { Text($0) }
        }
        .font(.footnote).lineHeight(.multiple(factor: (regular ? 16 : 18) / 13))
        .foregroundStyle(colors.secondary).padding(.horizontal, regular ? 0 : 16)
        .padding(.bottom, regular ? 3 : 0)
      } extra: {
        Button(text("onboarding.back")) { dismiss() }
          .buttonStyle(QuietButton(colors: colors, regular: true))
      } confirm: {
        IMAPSignIn(regular: regular, busy: busy, enabled: !password.isEmpty) {
          connect(password, smtpPassword)
          password = ""
          smtpPassword = ""
        }
      }
    }
  }

  private struct IMAPGroup<Content: View>: View {
    let title: String?
    let regular: Bool
    @ViewBuilder let content: Content
    private let colors = AccountColors()

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        if let title {
          Text(text(title)).font(.footnote.weight(regular ? .semibold : .regular))
            .foregroundStyle(colors.secondary)
            .padding(.leading, regular ? formLabels + 12 : 16)
            .accessibilityAddTraits(.isHeader)
        }
        VStack(spacing: 0) { content }
          .background(regular ? .clear : colors.quiet, in: .rect(cornerRadius: 22))
      }
    }
  }

  private struct IMAPFailure: View {
    let message: String
    let regular: Bool

    var body: some View {
      Text(message).font(.footnote).foregroundStyle(AccountColors().destructive)
        .padding(.horizontal, regular ? 0 : 16)
        .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
  }

  private struct IMAPSignIn: View {
    let regular: Bool
    let busy: Bool
    let enabled: Bool
    let action: () -> Void
    private let colors = AccountColors()

    var body: some View {
      if busy, !regular {
        spinner
      } else {
        let button = Button(action: action) {
          // The system otherwise picks a dark label on the accent.
          Text(text("imap.signIn")).fontWeight(.semibold)
            .foregroundStyle(enabled ? colors.accentOnFill : colors.disabledText)
            .padding(.horizontal, regular && enabled ? 2 : 0)
        }.tint(colors.accent).disabled(!enabled)
        Group {
          if regular, !enabled {
            // The system would fade the disabled label below the token's contrast.
            button.buttonStyle(QuietButton(colors: colors, regular: true))
          } else {
            button
          }
        }
        // The hidden button keeps Cancel in its place beside the spinner.
        .opacity(busy ? 0 : 1).overlay { if busy { spinner } }
      }
    }

    private var spinner: some View {
      ProgressView().accessibilityLabel(text("imap.connecting"))
    }
  }

  // A page pushed on iPhone is built in its destination's closure, which does not redraw when a
  // model it read changes. A view of its own does. It also keeps an `if` from being the page's
  // root, where SwiftUI on iOS 27.0 can update the stack without end and freeze the app.
  private struct Observed<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
  }

  struct FormPresentation: ViewModifier {
    let regular: Bool
    var width: CGFloat = 598
    let height: CGFloat
    // The space below the form that the system left out.
    @State private var missing: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    private let colors = AccountColors()

    func body(content: Content) -> some View {
      let ideal = regular ? height + missing : height
      content
        // A scroll view has no ideal height, so the fitted sheet takes the form's.
        .frame(idealWidth: regular ? width : nil, idealHeight: ideal)
        .presentationSizing(.form.fitted(horizontal: regular, vertical: true))
        // The system adds the 20pt of its home indicator to the height of an iPad sheet, but not
        // while the iPad rotates. Then the sheet has exactly the height it asked for. A lower
        // sheet does not fit the window, which says nothing about those 20pt.
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          guard regular, $0 > ideal - 0.5 else { return }
          missing = $0 < ideal + 0.5 ? 20 : 0
        }
        .presentationCornerRadius(regular ? 25.3 : nil)
        .presentationBackground {
          if regular {
            // The frame's glass shows the dimmed page through it. The sheet's own glass does not.
            // In Dark the frame's last fill is opaque.
            Color.clear.glassEffect(.regular.tint(colors.glassTint), in: .rect)
              .overlay(scheme == .dark ? colors.panel : colors.sheetGlassShade)
          } else {
            colors.content
          }
        }
    }
  }

  // The iPad sheet that adds the first mailbox.
  private struct SetupSheet<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 430

    var body: some View {
      ScrollView {
        content.onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          height = $0
        }
      }
      .scrollBounceBehavior(.basedOnSize)
      .modifier(FormPresentation(regular: true, width: 575, height: height))
    }
  }

  // The sheet of a short form: a bar on iPhone, a title and a row of buttons on iPad.
  private struct FormSheet<Content: View, Extra: View, Confirm: View>: View {
    let title: String
    let regular: Bool
    var busy = false
    // The iPhone bar's glass would show behind a faded button.
    var faded = false
    @ViewBuilder let content: Content
    // The iPad row's leading button.
    @ViewBuilder let extra: Extra
    @ViewBuilder let confirm: Confirm
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var height: CGFloat = 590
    @State private var typing = false
    private let colors = AccountColors()

    var body: some View {
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            if regular {
              Text(title).font(.headline).lineHeight(.multiple(factor: 23.0 / 17))
                .accessibilityAddTraits(.isHeader)
            }
            content
            if regular {
              ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions }
                VStack(alignment: .leading, spacing: 12) { actions }
              }.buttonBorderShape(.roundedRectangle(radius: 8)).padding(.top, 6)
            }
          }
          .font(regular ? .subheadline : .body).foregroundStyle(colors.primary)
          .autocorrectionDisabled().textInputAutocapitalization(.never)
          .padding(.horizontal, regular ? 28 : 16).padding(.top, regular ? 28 : 14)
          // The iPad sheet adds its own safe area below the buttons.
          .padding(.bottom, regular ? 8 : 14)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            height = $0
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        // On iPad the keyboard covers part of the form, so scrolling to the rest must keep it open.
        .scrollDismissesKeyboard(regular ? .interactively : .immediately)
        // The system only brings a focused field's text above the keyboard, not the box around it.
        .contentMargins(.bottom, regular && typing ? 20 : nil, for: .scrollContent)
        .onReceive(
          NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
        ) { _ in
          typing = true
        }
        .onReceive(
          NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
        ) { _ in
          typing = false
        }
        .disabled(busy).background(regular ? .clear : colors.content)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(regular ? .hidden : .automatic, for: .navigationBar)
        .toolbar {
          ToolbarItem(placement: .principal) {
            Text(title).font(.headline).foregroundStyle(colors.primary)
              .accessibilityAddTraits(.isHeader)
          }
          ToolbarItem(placement: .topBarLeading) {
            Button(text("onboarding.back"), systemImage: "chevron.left") { dismiss() }
              .topBarGlass().disabled(busy)
          }
          ToolbarItem(placement: .topBarTrailing) {
            confirm.buttonStyle(.glassProminent)
          }.sharedBackgroundVisibility(faded ? .hidden : .automatic)
        }
      }
      .tint(colors.ink).interactiveDismissDisabled(busy).privacySensitive()
      .presentationDragIndicator(regular ? .hidden : .visible)
      .modifier(FormPresentation(regular: regular, height: height))
    }

    @ViewBuilder private var actions: some View {
      extra
      Spacer(minLength: 0)
      Button(text("common.cancel")) { dismiss() }
        .buttonStyle(QuietButton(colors: colors, regular: true))
      confirm.buttonStyle(.borderedProminent)
    }
  }

  // The iPad form's label column.
  private let formLabels: CGFloat = 149

  private struct FormRow<Content: View>: View {
    let title: String
    let regular: Bool
    // The server row boxes its two fields itself, and a menu’s box is part of its target.
    var boxed = true
    var invalid = false
    var focuses = false
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let content = Group {
        if boxed {
          FormBox(shown: regular, invalid: invalid, focuses: focuses, content: content)
        } else {
          content
        }
      }
      ViewThatFits(in: .horizontal) {
        if !typeSize.isAccessibilitySize {
          HStack(spacing: 12) {
            Text(title).fixedSize()
              .frame(
                minWidth: regular ? formLabels : 124, alignment: regular ? .trailing : .leading
              )
              .accessibilityHidden(true)
            content.frame(minWidth: 150, idealWidth: 150, maxWidth: .infinity, alignment: .leading)
          }
        }
        VStack(alignment: .leading, spacing: 4) {
          Text(title).accessibilityHidden(true)
          content.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 8)
      }.padding(.horizontal, regular ? 0 : 16).frame(minHeight: regular ? 44 : 48)
    }
  }

  private struct FormMenu<Value: Hashable, Content: View>: View {
    let title: String
    let value: String
    let regular: Bool
    let selection: Binding<Value>
    @ViewBuilder let content: Content
    private let colors = AccountColors()

    var body: some View {
      Menu {
        Picker(title, selection: selection) { content }
      } label: {
        HStack {
          Text(value).multilineTextAlignment(.leading)
          Spacer(minLength: 8)
          Image(systemName: "chevron.down").font(.caption2)
            .foregroundStyle(colors.secondary)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, regular ? 10 : 0).frame(minHeight: 36)
        .background(regular ? colors.content : .clear, in: .rect(cornerRadius: 8))
        .overlay {
          RoundedRectangle(cornerRadius: 8)
            .strokeBorder(regular ? colors.rule : .clear, lineWidth: MailScale.ipadList)
        }
        .frame(minHeight: 44).contentShape(Rectangle())
      }
      .tint(colors.primary).accessibilityLabel(title).accessibilityValue(value)
    }
  }

  // An iPad field's box, with the focus ring the form draws.
  private struct FormBox<Content: View>: View {
    let shown: Bool
    var invalid = false
    // Focused when it appears, on iPad.
    var focuses = false
    let content: Content
    @FocusState private var focused: Bool

    var body: some View {
      let colors = AccountColors()
      if shown {
        // The tap only widens the field’s target to 44pt; the field keeps its own trait.
        // swiftlint:disable:next accessibility_trait_for_button
        content.focused($focused).padding(.horizontal, 10)
          .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
          .background(colors.content, in: .rect(cornerRadius: 8))
          .overlay {
            RoundedRectangle(cornerRadius: 8)
              .strokeBorder(
                invalid ? colors.destructive : focused ? colors.accent : colors.rule,
                lineWidth: invalid || focused ? 2 : MailScale.ipadList)
          }
          .frame(minHeight: 44).contentShape(Rectangle()).onTapGesture { focused = true }
          .onAppear { if focuses { focused = true } }
      } else {
        // The tap only widens the field’s target to 44pt; the field keeps its own trait.
        // swiftlint:disable:next accessibility_trait_for_button
        content.focused($focused).frame(minHeight: 44)
          .contentShape(Rectangle()).onTapGesture { focused = true }
      }
    }
  }

  #if REGISTRATION
    private struct AccountAliases: AliasVerifying {
      let adapter: AppleSession
      let renew: () async throws -> Void

      func send(to alias: String, in scope: MailboxScope) async throws -> any AliasCode {
        try await adapter.verifyAlias(alias, in: scope)
      }
      func renewSignIn() async throws { try await renew() }
    }
  #endif

  private struct AliasVerificationSheet: View {
    @Bindable var model: AliasVerificationModel
    let regular: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    private let colors = AccountColors()

    private var status: String? { model.status.map { text($0, ["address": model.alias]) } }

    var body: some View {
      FormSheet(
        title: text("aliasVerification.title"), regular: regular,
        faded: !enabled && model.step != .verifying
      ) {
        Text(
          text(
            model.sent ? "aliasVerification.enterCode" : "aliasVerification.intro",
            ["address": model.alias])
        ).font(.subheadline).foregroundStyle(colors.secondary)
          .padding(.horizontal, regular ? 0 : 8)
        VStack(spacing: 0) {
          address
          if !regular { Divider().padding(.leading, 16) }
          if model.sent { code } else { connection }
        }.background(regular ? .clear : colors.quiet, in: .rect(cornerRadius: 22))
        if let status { note(status) }
        VStack(alignment: .leading, spacing: regular ? 14 : 8) {
          if !model.sent { Text(text("aliasVerification.hint")) }
          Text(text("aliasVerification.privacy_" + device))
        }
        .font(.footnote).lineHeight(regular ? nil : .multiple(factor: 18 / 13))
        .foregroundStyle(colors.secondary).padding(.horizontal, regular ? 0 : 16)
        if model.sent, !regular {
          HStack {
            Text(text("aliasVerification.resendPrompt"))
            Spacer(minLength: 8)
            resend
          }
          .padding(.horizontal, 16).frame(minHeight: 62)
          .background(colors.quiet, in: .rect(cornerRadius: 22))
        }
      } extra: {
        if model.sent { resend }
      } confirm: {
        confirm
      }
      .onChange(of: model.finished) { dismiss() }
      .onChange(of: status) {
        // Verify clears an error, which brings back "Sent", but no message went out.
        guard let status, model.step != .verifying else { return }
        AccessibilityNotification.Announcement(status).post()
      }
    }

    private var device: String {
      UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    private var address: some View {
      FormRow(title: text("aliasVerification.address"), regular: regular) {
        if model.step == .address {
          TextField("", text: $model.address).keyboardType(.emailAddress)
            .textContentType(.emailAddress).submitLabel(.send).onSubmit(model.send)
            .accessibilityLabel(text("aliasVerification.address"))
        } else {
          Text(model.alias).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .truncationMode(.middle)
            // No language, so that a wrapped address gets no hyphen.
            .typesettingLanguage(.init(languageCode: .unavailable))
            .accessibilityLabel(text("aliasVerification.address"))
            .accessibilityValue(model.alias)
        }
      }
    }

    private var connection: some View {
      FormRow(title: text("aliasVerification.sendWith"), regular: regular, boxed: false) {
        FormMenu(
          title: text("aliasVerification.sendWith"),
          value: model.connection.map { regular ? name($0) : $0.provider } ?? "",
          regular: regular, selection: $model.scope
        ) {
          ForEach(model.connections, id: \.scope) { Text(name($0)).tag($0.scope) }
        }.disabled(model.busy)
      }
    }

    private func name(_ connection: AliasVerificationModel.Connection) -> String {
      connection.provider + " · " + connection.address
    }

    private var code: some View {
      FormRow(
        title: text("aliasVerification.code"), regular: regular, invalid: model.rejected,
        focuses: true
      ) {
        // The iPad number pad floats over the sheet and takes the first tap on Verify.
        TextField("", text: $model.entry)
          .keyboardType(regular ? .numbersAndPunctuation : .numberPad)
          .textContentType(.oneTimeCode).onSubmit(model.verify).disabled(!model.canVerify)
          .accessibilityLabel(text("aliasVerification.code"))
      }
    }

    private var enabled: Bool { model.sent ? model.canVerify : model.canSend }

    private func note(_ status: String) -> some View {
      let failed = model.failure != nil
      return HStack(alignment: .firstTextBaseline, spacing: 8) {
        if model.step == .sending {
          ProgressView().controlSize(.small).frame(width: regular ? 16 : 18)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            .accessibilityHidden(true)
        } else if !regular {
          Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .font(failed ? .subheadline : .footnote).frame(width: 18)
            .dynamicTypeSize(.large).accessibilityHidden(true)
        }
        Text(status).lineHeight(regular ? nil : .multiple(factor: 18 / 13))
          .fixedSize(horizontal: false, vertical: true)
      }
      .font(.footnote).foregroundStyle(failed ? colors.destructive : colors.secondary)
      .padding(.horizontal, regular ? 0 : 16)
    }

    private var resend: some View {
      Button(text("aliasVerification.resend"), action: model.send)
        .buttonStyle(QuietButton(colors: colors, regular: regular)).disabled(!model.canSend)
    }

    @ViewBuilder private var confirm: some View {
      if model.step == .verifying {
        ProgressView().accessibilityLabel(text("aliasVerification.verify"))
      } else {
        let button = Button {
          if model.sent { model.verify() } else { model.send() }
        } label: {
          // The system otherwise picks a dark label on the accent.
          Text(text(model.sent ? "aliasVerification.verify" : "aliasVerification.send"))
            .fontWeight(.semibold).foregroundStyle(colors.accentOnFill)
        }.tint(colors.accent).disabled(!enabled)
        if regular || !enabled {
          // The iPhone bar would otherwise wrap the label.
          button.buttonStyle(AccentButton(colors: colors, regular: regular)).fixedSize()
        } else {
          button
        }
      }
    }
  }

  private struct AppleButton: UIViewRepresentable {
    let dark: Bool
    let regular: Bool
    let action: () -> Void
    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
      ASAuthorizationAppleIDButton(type: .signIn, style: dark ? .white : .black)
    }
    func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
      button.cornerRadius = regular ? 7 : 26
      button.addAction(UIAction(identifier: .init("signIn")) { _ in action() }, for: .touchUpInside)
    }
  }

  private struct MobileNotifications: View {
    let account: AccountSession
    let scopes: [MailboxScope]
    let profile: String
    let profiles: [(id: String, name: String)]
    let regular: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    #if PILOT_TESTING
      @State private var badge = "inbox"
    #else
      @AppStorage("dev.unwired.notification-badge") private var badge = "off"
    #endif
    @AppStorage("dev.unwired.notification-sound") private var sound = "default"
    @AppStorage("dev.unwired.notification-previews") private var previews = true
    @State private var permission: UNAuthorizationStatus?
    @State private var failed = false
    @State private var requesting = false
    private var allowed: Bool { permission == .authorized || permission == .provisional }

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: regular ? 22 : 24) {
          accountGroup(text("notifications.onThisDevice"), regular: regular) {
            authorization
            Divider()
            deviceChoices
          }
          QuietGroups(
            account: account.account, profile: profile, profiles: profiles, regular: regular,
            allowed: permission.map { _ in allowed }, failed: $failed
          ).id(profiles.map(\.id))
          #if REGISTRATION
            accountGroup(text("notifications.perMailbox"), regular: regular) {
              if scopes.isEmpty { Text(text("notifications.noMailboxes")).padding(.vertical) }
              ForEach(scopes, id: \.self) { scope in
                if scope != scopes.first { Divider() }
                let mailbox = account.mailboxes.first { $0.id == scope.connection.id }
                let session = ApplicationSession.shared
                let address = try? session.adapter?.identity(in: scope).address
                let provider = session.providerName(mailbox, address: address ?? "")
                MailboxNotifications(scope: scope, provider: provider, request: request).padding(
                  .vertical, 10)
              }
            }
            Text(text("notifications.perMailboxDetail")).font(.footnote).foregroundStyle(
              AccountColors().secondary)
          #endif
        }.padding(.horizontal, regular ? 0 : 16).padding(.top, regular ? 0 : 21).padding(
          .bottom, 24)
      }.background(MailColors(scheme: scheme).content)
        .font(regular ? .subheadline : .body).tint(AccountColors().accent)
        .disabled(requesting)
        #if REGISTRATION
          .task(id: phase) {
            if phase == .active {
              permission = await UNUserNotificationCenter.current().notificationSettings()
                .authorizationStatus
            }
          }
          .onChange(of: allowed) { reconcile() }
          .onChange(of: badge) { reconcile() }
          .onChange(of: previews) {
            Task {
              if !previews { await AppleSession.withdrawReminderPreviews() }
              await ApplicationSession.shared.refresh?.updateNotifications()
            }
          }
        #else
          .onAppear {
            permission = .authorized
          }
        #endif
        .alert(text("notifications.changeFailed"), isPresented: $failed) {
          Button(text("common.ok")) {}
        }
    }

    private var authorization: some View {
      LabeledContent(text("notifications.authorization")) {
        if allowed {
          Text(text("notifications.allowed")).foregroundStyle(AccountColors().secondary)
        } else if permission == .notDetermined {
          Button(text("notifications.allow")) { Task { await request() } }
            .foregroundStyle(AccountColors().ink)
        } else if permission != nil {
          Button(text("notifications.openSettings")) {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
              openURL(url)
            }
          }.foregroundStyle(AccountColors().ink)
        } else {
          ProgressView()
        }
      }.settingsRow(regular: regular)
    }

    private var deviceChoices: some View {
      Group {
        Toggle(
          text("notifications.shortBadge"),
          isOn: Binding(get: { badge == "inbox" }, set: { badge = $0 ? "inbox" : "off" })
        )
        .accessibilityLabel(text("notifications.badge"))
        .frame(minHeight: regular ? 50 : 56)
        Divider()
        Toggle(
          text("notifications.shortSound"),
          isOn: Binding(get: { sound != "none" }, set: { sound = $0 ? "default" : "none" })
        )
        .accessibilityLabel(text("notifications.sound"))
        .frame(minHeight: regular ? 50 : 56)
        Divider()
        LabeledContent(text("notifications.lockScreen")) {
          PopUp(
            title: text("notifications.lockScreen"),
            value: text(previews ? "notifications.senderAndSubject" : "notifications.newMail"),
            selection: $previews, regular: regular
          ) {
            Text(text("notifications.senderAndSubject")).tag(true)
            Text(text("notifications.newMail")).tag(false)
          }
          .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
        }.settingsRow(regular: regular)
      }.disabled(!allowed)
    }

    private func reconcile() {
      #if REGISTRATION
        Task { await ApplicationSession.shared.refresh?.updateNotifications() }
      #endif
    }

    private func request() async {
      #if REGISTRATION
        guard !requesting else { return }
        requesting = true
        defer { requesting = false }
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
          do { _ = try await center.requestAuthorization(options: [.alert, .sound, .badge]) } catch
          { failed = true }
        }
        permission = await center.notificationSettings().authorizationStatus
      #endif
    }
  }

  #if REGISTRATION
    private struct MailboxNotifications: View {
      let scope: MailboxScope
      let provider: String
      let request: () async -> Void
      @State private var choice: (address: String, enabled: Bool, version: Int)?
      @State private var failed = false
      @State private var busy = false

      var body: some View {
        VStack(alignment: .leading) {
          if let choice {
            Toggle(
              text("notifications.mailbox", ["provider": provider, "address": choice.address]),
              isOn: Binding(
                get: { choice.enabled },
                set: { enabled in
                  Task { await update((enabled, choice.version)) }
                })
            )
            .privacySensitive()
          } else if !failed {
            LabeledContent(provider) { ProgressView() }
          }
          if failed {
            Text(text("notifications.changeFailed")).font(.footnote)
            Button(text("common.retry")) { Task { await update() } }
          }
        }
        .disabled(busy)
        .task { await update() }
      }

      private func update(_ change: (enabled: Bool, version: Int)? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
          if change?.enabled == true { await request() }
          guard let adapter = ApplicationSession.shared.adapter else {
            throw SessionFailure.unavailable
          }
          choice = try await adapter.notificationChoice(in: scope, change: change)
          failed = false
        } catch {
          failed = true
        }
      }
    }
  #endif
#endif
