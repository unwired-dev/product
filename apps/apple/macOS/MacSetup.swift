#if REGISTRATION
  import AppleAdapters
  import AuthenticationServices
  import MailDomain
  import MailEngine
  import MailPresentation
  import SwiftUI

  private func text(_ key: String, _ values: [String: String] = [:]) -> String {
    UnwiredMac.shared.catalog.text(key, values: values)
  }

  struct MacSetup: View {
    let host: DesktopWindow
    let registration: MacRegistration
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var failure: String?
    private var colors: MailColors { MailColors(scheme: scheme) }

    private var busy: Bool { host.registering }
    private var signingIn: Bool {
      switch registration {
      case .setup(.signedOut), .setup(.interrupted): true
      default: false
      }
    }

    var body: some View {
      Group {
        switch registration {
        case .opening:
          Welcome(opening: true) {}
        case .inbox(let account) where MacRuntime.shared.mail != nil:
          AccountSetup(host: host, account: account, colors: colors, perform: perform)
            .id(account.account)
        case .unavailable:
          StartupFailed(
            cause: MacRuntime.shared.startupFailure?.rawValue ?? "account", colors: colors)
        case .inbox:
          StartupFailed(cause: "mailbox", colors: colors)
        case .setup(let state):
          setup(state)
        }
      }
      .background(MacRuntime.shared.mail == nil ? colors.content : Color.clear)
      .ignoresSafeArea(.container, edges: .top)
      .disabled(busy)
      .overlay {
        if busy && !signingIn {
          ProgressView(text("registration.connecting")).padding()
            .background(.regularMaterial, in: .rect(cornerRadius: MailRadius.window))
        }
      }
      .alert(
        text(failure ?? "registration.setupFailed"),
        isPresented: Binding(
          get: { failure != nil }, set: { if !$0 { failure = nil } })
      ) {}
    }

    @ViewBuilder private func setup(_ state: SessionState) -> some View {
      switch state {
      // An interrupted sign-in continues where it stopped, until Back.
      case .signedOut where host.welcomed != true, .interrupted where host.welcomed == false:
        Welcome(opening: false) {
          withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { host.welcomed = true }
        }
      case .signedOut, .interrupted:
        MacSignIn(state: state, colors: colors) { provider in
          perform { try await $0.signIn(provider) }
        }
      case .account(let account):
        AccountSetup(host: host, account: account, colors: colors, perform: perform)
          .id(account.account)
      case .removing(let operation, let acknowledged):
        let deletion = operation == .deletion
        VStack(alignment: .leading, spacing: MailSpacing.xl) {
          Text(
            text(
              deletion
                ? "registration.removalPending.deletion" : "registration.removalPending.sign-out")
          )
          .font(.largeTitle).foregroundStyle(colors.primary).accessibilityAddTraits(.isHeader)
          Text(text(deletion ? "accountRemoval.deletion" : "accountRemoval.sign-out"))
            .foregroundStyle(colors.secondary).lineHeight(.multiple(factor: 17 / 13))
          Button(text("common.retry")) {
            if acknowledged {
              MacRuntime.shared.start()
            } else {
              perform { deletion ? try await $0.deleteAccount() : try await $0.signOut() }
            }
          }.buttonStyle(SetupButton(fill: colors.accent))
        }
        .frame(width: 420, alignment: .leading).padding(.top, 72)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
    }

    private func perform(_ action: @escaping SetupCommand) {
      guard !busy, host.window.isVisible else { return }
      host.registering = true
      Task {
        defer { host.registering = false }
        let session = ApplicationSession.shared
        do {
          _ = try await session.perform(in: host.window) { coordinator in
            // Restoration can finish while this command waits for the session gate.
            guard host.window.isVisible, UnwiredMac.shared.inboxes.first === host,
              MacRegistration(read: { try session.adapter?.state() }) == registration
            else { throw SessionFailure.cancelled }
            return try await action(coordinator)
          }
        } catch SessionFailure.cancelled {
          return
        } catch SyncFailure.rejected {
          if case .setup(.account(let account)) = registration, account.pendingDevice {
            failure = "recovery.rejected"
          } else {
            failure = "recoveryKeyConfirmation.mismatch"
          }
        } catch {
          failure = "registration.setupFailed"
        }
      }
    }
  }

  private typealias SetupCommand = @MainActor (SessionCoordinator) async throws -> SessionState

  private struct StartupFailed: View {
    let cause: String
    let colors: MailColors
    @State private var confirming = false
    @State private var choosing = false

    var body: some View {
      VStack(spacing: 0) {
        Image(systemName: "tray.2").font(.system(size: 26)).frame(width: 36, height: 33)
          .accessibilityHidden(true)
        Text(text("native.inboxUnavailable")).font(.title3.weight(.semibold))
          .accessibilityAddTraits(.isHeader).padding(.top, 18)
        // The system's tighter tracking needs 254pt to break lines as the frames do at 260pt.
        Text(text("native.startup." + cause)).multilineTextAlignment(.center)
          .lineHeight(.multiple(factor: 16 / 13)).frame(width: 254).padding(.top, 6)
        Button(text("common.retry")) { MacRuntime.shared.start() }
          .padding(.top, 26)
        if choosing || (MacRuntime.shared.startupFailure != nil && AppleSession.canSeparate) {
          Button(text("native.separateStorage")) { confirming = true }
            .padding(.top, MailSpacing.s)
        }
      }
      .buttonStyle(SetupButton(inSheet: true)).disabled(choosing)
      .foregroundStyle(colors.secondary)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .alert(text("native.separateTitle"), isPresented: $confirming) {
        Button(text("native.separateStorage")) {
          choosing = true
          // The person already chose to sign in, so Welcome has nothing to add.
          for host in UnwiredMac.shared.inboxes { host.welcomed = true }
          Task {
            defer { choosing = false }
            await ApplicationSession.shared.useSeparateStorage()
          }
        }
        Button(text("common.cancel"), role: .cancel) {}
      } message: {
        Text(text("native.separateWarning"))
      }
    }
  }

  private struct Welcome: View {
    let opening: Bool
    let proceed: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showStatus = false

    var body: some View {
      GeometryReader { bounds in
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            Circle().fill(MailColors.brandSeal).frame(width: 18, height: 18)
              .accessibilityHidden(true)
            if opening {
              Text(text("onboarding.restoring")).opacity(showStatus ? 0.78 : 0)
                .padding(.top, MailSpacing.xxl)
                .task {
                  do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                  withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { showStatus = true }
                }
            } else {
              Text(text("onboarding.welcome.title")).font(.system(size: 52)).tracking(-1.4)
                .lineHeight(.multiple(factor: 58 / 52)).accessibilityAddTraits(.isHeader)
                .offset(y: -5)
                .padding(.top, MailSpacing.xxl)
              Text(text("onboarding.welcome.description")).opacity(0.78)
                .frame(maxWidth: 500, alignment: .leading)
                .padding(.top, MailSpacing.xl).padding(.bottom, 36)
              point("lock.fill", "assistance")
              point("tray.2", "mailProfiles")
              point("arrow.clockwise", "privateSync")
              Button(text("onboarding.welcome.continue"), action: proceed)
                .buttonStyle(SetupButton(fill: MailColors.brandSeal, width: 160))
                .keyboardShortcut(.defaultAction).padding(.top, 29)
              Button(text("settings.destinations.privacy")) { UnwiredMac.shared.showSettings() }
                .buttonStyle(.plain).font(.body)
                .frame(width: 160, height: 28).contentShape(.rect).padding(.top, MailSpacing.s)
            }
          }
          .font(.title3).foregroundStyle(MailColors.brandOnDeep)
          .frame(maxWidth: 520, alignment: .leading)
          .padding(.leading, bounds.size.width / 8).padding(.trailing, MailSpacing.xxl)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.top, max(52, bounds.size.height * 0.2625)).padding(.bottom, 40)
        }
      }.background(MailColors.brandDeep)
    }

    private func point(_ icon: String, _ key: String) -> some View {
      HStack(spacing: MailSpacing.m) {
        Image(systemName: icon).font(.body).opacity(0.7).accessibilityHidden(true)
        Text(text("onboarding.welcome." + key)).opacity(0.85)
      }.frame(minHeight: 20).padding(.bottom, 14)
    }
  }

  private struct MacSignIn: View {
    let state: SessionState
    let colors: MailColors
    let signIn: (ProductProvider) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    var body: some View {
      GeometryReader { bounds in
        HStack(spacing: 0) {
          VStack(alignment: .leading, spacing: MailSpacing.s) {
            Circle().fill(MailColors.brandSeal).frame(width: 14, height: 14).padding(.bottom, 4)
            Text(text("onboarding.brand.name")).font(.title)
            Text(text("onboarding.brand.tagline")).opacity(0.7)
          }
          .foregroundStyle(MailColors.brandOnDeep)
          .padding(.leading, bounds.size.width / 20).padding(.bottom, bounds.size.height * 0.155)
          .frame(width: bounds.size.width * 0.375, alignment: .leading)
          .frame(maxHeight: .infinity, alignment: .bottom).background(MailColors.brandDeep)
          ScrollView {
            VStack(alignment: .leading, spacing: MailSpacing.m) {
              Text(text("onboarding.signIn.title")).font(.title).foregroundStyle(colors.primary)
                .accessibilityAddTraits(.isHeader)
              Text(text("onboarding.signIn.description"))
              if case .interrupted(.google) = state {
                Button(text("common.retry")) { MacRuntime.shared.start() }
              }
              AppleSignIn(dark: scheme == .dark) { signIn(.apple) }
                .opacity(enabled ? 1 : 0.5)
                .id(scheme).frame(width: 320, height: 40).padding(.top, 28)
              Button(text("onboarding.signIn.continueWith", ["provider": text("providers.google")]))
              {
                signIn(.google)
              }
              .buttonStyle(SetupButton(width: 320, height: 40))
              .overlay(
                RoundedRectangle(cornerRadius: MailRadius.control).strokeBorder(colors.separator))
              Text(text("onboarding.signIn.finePrint")).font(.subheadline)
                .frame(maxWidth: 320, alignment: .leading).padding(.top, 24)
              if !enabled {
                ProgressView(text("registration.connecting")).frame(width: 320)
              }
            }
            .foregroundStyle(colors.secondary).frame(width: 400, alignment: .leading)
            .padding(.top, max(48, (bounds.size.height - 300) / 2)).padding(.bottom, 40)
            .frame(maxWidth: .infinity)
          }
        }
      }
    }
  }

  private struct AppleSignIn: NSViewRepresentable {
    let dark: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    final class Coordinator: NSObject {
      var action: (() -> Void)?
      @objc func signIn() { action?() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: ASAuthorizationAppleIDButton, context: Context
    ) -> CGSize? {
      guard let width = proposal.width, let height = proposal.height else { return nil }
      return CGSize(width: width, height: height)
    }
    func makeNSView(context: Context) -> ASAuthorizationAppleIDButton {
      let button = ASAuthorizationAppleIDButton(type: .signIn, style: dark ? .white : .black)
      button.cornerRadius = MailRadius.control
      button.target = context.coordinator
      button.action = #selector(Coordinator.signIn)
      return button
    }
    func updateNSView(_ button: ASAuthorizationAppleIDButton, context: Context) {
      button.isEnabled = enabled
      context.coordinator.action = action
    }
  }

  private struct SetupButton: ButtonStyle {
    var fill: Color?
    var width: CGFloat?
    var height: CGFloat = 28
    var inSheet = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      let colors = MailColors(scheme: scheme)
      configuration.label
        .font(fill == nil || inSheet ? .body : .body.weight(.semibold))
        .foregroundStyle(
          enabled ? (fill == nil ? colors.primary : colors.accentOnFill) : colors.disabledText
        )
        .padding(.horizontal, inSheet ? MailSpacing.m : 14)
        .frame(width: width).frame(minHeight: height)
        .background(
          enabled ? (fill ?? colors.quiet) : colors.disabledFill,
          in: .rect(cornerRadius: MailRadius.control)
        )
        .opacity(configuration.isPressed ? 0.7 : 1)
    }
  }

  private struct AccountSetup: View {
    let host: DesktopWindow
    let account: AccountSession
    let colors: MailColors
    let perform: (@escaping SetupCommand) -> Void
    @State private var code: String?
    @State private var recoveryKey: String?
    @State private var entry = ""
    @State private var removing: Removal?
    @State private var notice: String?
    @State private var showingBackup = false
    private var provider: [String: String] {
      ["provider": text("providers." + account.provider.rawValue)]
    }

    var body: some View {
      VStack(spacing: 0) {
        if case .inbox = MacRuntime.shared.registration {
          // A first Gmail grant can arrive before the key has been saved. Keep the
          // Inbox usable and the same confirmation within reach in its original window.
          if recoveryKey != nil {
            let label = text("recoveryKeyConfirmation.title")
            Button {
              showingBackup = true
            } label: {
              Label(label, systemImage: "key").labelStyle(.iconOnly)
                .frame(width: 40, height: 40).contentShape(Circle())
            }
            .help(label).buttonStyle(.plain).foregroundStyle(colors.ink).modifier(MacControlGlass())
          }
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: MailSpacing.xl) {
              if account.pendingDevice {
                pending
              } else {
                connect
              }
              if account.setupReason == "unavailable" || account.setupReason == "interrupted" {
                Button(text("registration.signInAgain", provider)) {
                  perform { try await $0.signIn(account.provider) }
                }.buttonStyle(SetupButton(width: 420))
              }
              if let notice { Text(text(notice)).foregroundStyle(colors.secondary) }
              removal
            }
            .font(.body).foregroundStyle(colors.primary)
            .frame(width: 420, alignment: .leading).padding(.vertical, 74)
            .frame(maxWidth: .infinity)
          }
        }
      }
      .sheet(
        isPresented: $showingBackup,
        onDismiss: {
          entry = ""; notice = nil
        }
      ) {
        VStack(alignment: .leading, spacing: MailSpacing.m) {
          HStack {
            Text(text("recoveryKeyConfirmation.title")).font(.title3.weight(.semibold))
            Spacer()
            Button(text("common.cancel")) { showingBackup = false }
              .controlSize(.small).keyboardShortcut(.cancelAction)
          }
          .frame(minHeight: 20)
          if let recoveryKey {
            Text(text("recoveryKeyConfirmation.detail")).foregroundStyle(colors.secondary)
            backup(recoveryKey, inSheet: true)
            if let notice { Text(text(notice)).foregroundStyle(colors.secondary) }
          }
        }
        .padding(MailSpacing.xxl).frame(width: 520).frame(minHeight: 329)
        .presentationBackground { colors.panel.overlay(colors.sheetGlassShade) }
      }
      .onChange(of: host.registering) { if !host.registering { loadPrompt() } }
      .onChange(of: MacRuntime.shared.setupRevision, initial: true) { loadPrompt() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
      ) { event in
        if ownsFocus(event) { loadPrompt() }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)
      ) { event in
        guard ownsFocus(event) else { return }
        code = nil
        recoveryKey = nil
        entry = ""
      }
      .onChange(of: account.pendingDevice) {
        entry = ""; notice = nil
      }
    }

    private func ownsFocus(_ event: Notification) -> Bool {
      guard let window = event.object as? NSWindow else { return false }
      return window === host.window || (showingBackup && window === host.window.attachedSheet)
    }

    private func loadPrompt() {
      guard
        host.window.isKeyWindow
          || (showingBackup && host.window.attachedSheet?.isKeyWindow == true),
        UnwiredMac.shared.inboxes.first === host,
        let adapter = ApplicationSession.shared.adapter,
        (try? adapter.state()) == .account(account)
      else { code = nil; recoveryKey = nil; return }
      code =
        account.pendingDevice ? try? adapter.backupPrompt(account: account.account).enrollment : nil
      recoveryKey =
        account.pendingDevice ? nil : try? adapter.firstRecoveryKey(account: account.account)
      if recoveryKey == nil { showingBackup = false }
    }

    private func title(_ key: String) -> some View {
      Text(text(key)).font(.largeTitle).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var pending: some View {
      title("registration.devicePending.title")
      Text(
        text(
          code == nil ? "registration.devicePending.retry" : "registration.devicePending.approval")
      )
      .foregroundStyle(colors.secondary).lineHeight(.multiple(factor: 17 / 13))
      Text(text("registration.account", provider)).foregroundStyle(colors.secondary)
      if let code {
        group("privateSync.enrollment-pending") {
          Text(code).font(.system(size: 20, weight: .medium)).tracking(0.3)
            .lineHeight(.multiple(factor: 26 / 20)).multilineTextAlignment(.center)
            .privacySensitive().frame(maxWidth: 360)
            .padding(.horizontal, MailSpacing.m).padding(.vertical, MailSpacing.s)
        }
      }
      action("enrollment.check") {
        perform { try await $0.synchronize(for: account.account) }
      }
      group("recovery") { field("recovery.label") }
      action("recovery.unlock") {
        let key = entry
        entry = ""
        guard !key.isEmpty else { notice = "recovery.rejected"; return }
        notice = nil
        perform { try await $0.synchronize(.recover(key), for: account.account) }
      }
      HStack(alignment: .top, spacing: 5) {
        Image(systemName: "info.circle").font(.system(size: 18.75))
          .foregroundStyle(colors.ink).accessibilityHidden(true)
        Text(text("recovery.lost")).lineHeight(.multiple(factor: 17 / 13))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, MailSpacing.m).padding(.vertical, 10)
      .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
    }

    @ViewBuilder private var connect: some View {
      title("registration.mailboxNeeded.title")
      Text(text("mailboxes.addChoose")).foregroundStyle(colors.secondary)
        .lineHeight(.multiple(factor: 17 / 13))
      if let reason = account.setupReason {
        let key = "registration.mailboxNeeded." + reason
        let detail = text(key, provider)
        Text(detail == key ? text("registration.setupFailed") : detail)
          .lineHeight(.multiple(factor: 17 / 13))
      }
      Button {
        perform { try await $0.authorize(.gmail) }
      } label: {
        HStack(spacing: MailSpacing.m) {
          Image(systemName: "envelope").frame(width: 28, height: 28)
            .background(colors.quiet, in: .rect(cornerRadius: MailRadius.control))
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 0) {
            Text(text("onboarding.providers.gmail.name")).fontWeight(.semibold)
            Text(text("onboarding.providers.gmail.detail")).font(.subheadline)
              .foregroundStyle(colors.secondary)
          }
        }
        .padding(.horizontal, 15).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(.rect)
      }.buttonStyle(.plain)
        .overlay(RoundedRectangle(cornerRadius: MailRadius.card).strokeBorder(colors.separator))
      if account.provider == .google {
        Button(text("registration.chooseMailbox")) {
          perform { try await $0.authorize(.gmail, chooseAccount: true) }
        }.buttonStyle(SetupButton(width: 420))
      }
      if let recoveryKey { backup(recoveryKey, inSheet: false) }
    }

    @ViewBuilder private func backup(_ key: String, inSheet: Bool) -> some View {
      let value = Text(key).font(.title3.weight(inSheet ? .semibold : .medium))
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        .privacySensitive().padding(.horizontal, MailSpacing.m)
      if inSheet {
        value.frame(maxWidth: .infinity, minHeight: 52)
          .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
      } else {
        group("privateSync.recovery-key") { value.padding(.vertical, MailSpacing.s) }
      }
      HStack {
        Button(text("recoveryKeyConfirmation.copy")) {
          notice =
            RecoveryKeyOutput.copy(key)
            ? "recoveryKeyConfirmation.copied" : "recoveryKeyConfirmation.copyFailed"
        }
        Button(text("recoveryKeyConfirmation.print")) {
          RecoveryKeyOutput.printKey(
            text("recoveryKeyConfirmation.file", ["recoveryKey": key]),
            in: inSheet ? host.window.attachedSheet ?? host.window : host.window)
        }
      }.buttonStyle(SetupButton(inSheet: inSheet)).frame(maxWidth: .infinity)
      VStack(alignment: .leading, spacing: inSheet ? MailSpacing.m : 6) {
        field("recoveryKeyConfirmation.label", inset: inSheet ? MailSpacing.s : MailSpacing.m)
          .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
        caption("recoveryKeyConfirmation.prompt", inset: inSheet ? 0 : MailSpacing.m)
      }
      action("recoveryKeyConfirmation.confirm", inSheet: inSheet) {
        let suffix = entry
        entry = ""
        guard !suffix.isEmpty else { notice = "recoveryKeyConfirmation.mismatch"; return }
        showingBackup = false
        notice = nil
        perform { try await $0.synchronize(.confirmBackup(suffix), for: account.account) }
      }
      .disabled(inSheet && entry.isEmpty)
      .padding(.top, inSheet ? MailSpacing.s : 0)
    }

    private func field(_ key: String, inset: CGFloat = MailSpacing.m) -> some View {
      SecureField(
        text(key), text: $entry, prompt: Text(text(key)).foregroundStyle(colors.secondary)
      )
      .accessibilityLabel(text(key))
      .textFieldStyle(.plain)
      .padding(.horizontal, inset).frame(minHeight: 28)
    }

    private func caption(_ key: String, inset: CGFloat = MailSpacing.m) -> some View {
      Text(text(key)).font(.subheadline).tracking(-0.1).foregroundStyle(colors.secondary)
        .lineHeight(.multiple(factor: 13 / 11))
        .padding(.horizontal, inset)
    }

    private func group(_ key: String, @ViewBuilder content: () -> some View) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(text(key + ".title")).font(.subheadline.weight(.semibold))
          .foregroundStyle(colors.secondary).padding(.leading, MailSpacing.m)
        content().frame(maxWidth: .infinity)
          .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
        caption(key + ".description")
      }
    }

    private func action(_ key: String, inSheet: Bool = false, _ action: @escaping () -> Void)
      -> some View
    {
      Button(text(key), action: action).buttonStyle(
        SetupButton(fill: colors.accent, inSheet: inSheet)
      )
      .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var removal: some View {
      let deletion = removing == .deletion
      return VStack(alignment: .leading, spacing: 0) {
        HStack {
          Text(text("settings.signOut"))
          Spacer()
          Button(text("settings.signOutButton")) { removing = .signOut }.buttonStyle(SetupButton())
        }.frame(minHeight: 48)
        Divider()
        Button(text("settings.delete"), role: .destructive) { removing = .deletion }
          .buttonStyle(.plain).foregroundStyle(colors.destructive).frame(minHeight: 40)
      }
      .padding(.horizontal, MailSpacing.m)
      .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
      .confirmationDialog(
        text(deletion ? "accountRemoval.delete" : "accountRemoval.signOut"),
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        titleVisibility: .visible
      ) {
        Button(
          text(deletion ? "accountRemoval.deletePermanently" : "accountRemoval.signOut"),
          role: .destructive
        ) {
          perform { deletion ? try await $0.deleteAccount() : try await $0.signOut() }
        }
      } message: {
        Text(text(deletion ? "accountRemoval.deleteConfirm" : "accountRemoval.signOutConfirm"))
      }
    }
  }
#endif
