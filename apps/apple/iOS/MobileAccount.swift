#if REGISTRATION
  import AppleAdapters
  import AuthenticationServices
  import MailDomain
  import MailEngine
  import MailPresentation
  import SwiftUI
  import UserNotifications

  private func text(_ key: String, _ values: [String: String] = [:]) -> String {
    ApplicationSession.shared.catalog.text(key, values: values)
  }

  struct MobileAccount: View {
    let state: SessionState?
    let firstMailbox: (MailboxScope) -> Void
    let retry: () -> Void
    private var microsoft: Bool { Bundle.main.object(forInfoDictionaryKey: "UnwiredMicrosoftClientID") != nil }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.scenePhase) private var phase
    @State private var anchor = UIView()
    @State private var busy = false
    @State private var failed = false
    @State private var signingOut = false
    @State private var selected = ConsentProvider.gmail
    @State private var recovery = ""

    private var regular: Bool { size == .regular }
    private var session: ApplicationSession { .shared }

    var body: some View {
      NavigationStack {
        Group {
          switch state {
          case nil:
            unavailable(text("locked.title"), text("locked.description"))
          case .signedOut, .interrupted:
            signIn
          case .removing(let removal, let acknowledged):
            if acknowledged || removal == .revoked {
              unavailable(text("registration.setupFailed"), "")
            } else {
              let deleting = removal == .deletion
              let key = deleting ? "deletion" : "sign-out"
              ContentUnavailableView {
                Label(text("registration.removalPending." + key), systemImage: "person.crop.circle")
              } description: {
                Text(text("accountRemoval." + key))
              } actions: {
                Button(text("common.retry")) {
                  perform { coordinator in
                    if deleting { return try await coordinator.deleteAccount() }
                    return try await coordinator.signOut()
                  }
                }
              }
            }
          case .account(let account):
            if account.pendingDevice {
              pending(account)
            } else if account.mailboxes.isEmpty {
              connect(account)
            } else {
              settings(account)
            }
          }
        }
      }
      .background(WindowAnchor(view: anchor))
      .disabled(busy)
      .overlay {
        if busy {
          ProgressView(text("registration.connecting")).padding().background(.regularMaterial, in: .rect(cornerRadius: 16))
        }
      }
      .alert(text("registration.setupFailed"), isPresented: $failed) {
        Button(text("common.retry"), action: retry)
        Button(text("common.cancel"), role: .cancel) {}
      }
      .confirmationDialog(text("accountRemoval.signOut"), isPresented: $signingOut) {
        Button(text("accountRemoval.signOut"), role: .destructive) { perform { try await $0.signOut() } }
      } message: { Text(text("accountRemoval.signOutConfirm")) }
      .interactiveDismissDisabled(busy)
      .onChange(of: state) {
        recovery = ""
        signingOut = false
      }
    }

    private func unavailable(_ title: String, _ detail: String) -> some View {
      ContentUnavailableView {
        Label(title, systemImage: "lock")
      } description: { Text(detail) } actions: { Button(text("common.retry"), action: retry) }
    }

    private var signIn: some View {
      GeometryReader { proxy in
        HStack(spacing: 0) {
          if regular {
            VStack(alignment: .leading, spacing: 10) {
              Spacer()
              Circle().fill(Color(red: 194/255, green: 65/255, blue: 42/255)).frame(width: 14, height: 14)
              Text(text("onboarding.brand.name")).font(.title2)
              Text(text("onboarding.brand.tagline")).font(.subheadline)
            }
            .foregroundStyle(.white).padding(48)
            .frame(width: min(460, proxy.size.width * 0.38), alignment: .leading)
            .background(Color(red: 21/255, green: 23/255, blue: 27/255), in: .rect(cornerRadius: 24))
            .padding(16)
          }
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              Text("Sign in to Unwired").font(regular ? .title2 : .largeTitle.bold()).accessibilityAddTraits(.isHeader)
              Text(text("onboarding.signIn.description")).foregroundStyle(.secondary)
              if case .interrupted = state {
                Button(text("common.retry"), action: retry)
              }
              Spacer(minLength: 44)
              AppleButton(dark: scheme == .dark, regular: regular) { perform { try await $0.signIn(.apple) } }
                .id(scheme).frame(height: regular ? 46 : 52)
              Button {
                perform { try await $0.signIn(.google) }
              } label: {
                Text("Continue with Google").font(.headline)
                  .frame(maxWidth: .infinity, minHeight: regular ? 46 : 52)
                  .background(regular ? Color(uiColor: .secondarySystemBackground) : .clear,
                    in: .rect(cornerRadius: regular ? 7 : 26))
                  .overlay(RoundedRectangle(cornerRadius: regular ? 7 : 26).stroke(.quaternary))
              }.buttonStyle(.plain)
              Text(text("onboarding.signIn.finePrint")).font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(regular ? .leading : .center)
                .padding(.top, regular ? 28 : 0)
            }
            .frame(maxWidth: regular ? 368 : .infinity, minHeight: regular ? 0 : max(0, proxy.size.height - 126))
            .padding(.horizontal, 24).padding(.top, regular ? 24 : 90).padding(.bottom, 36)
            .frame(maxWidth: .infinity, minHeight: proxy.size.height)
          }
        }
      }
    }

    private func pending(_ account: AccountSession) -> some View {
      Form {
        Section {
          if phase == .active, let code = try? session.adapter?.backupPrompt(account: account.account).enrollment {
            Text(text("registration.devicePending.approval"))
            Text(code).font(.title.monospaced()).privacySensitive()
          } else {
            Text(text("registration.devicePending.retry"))
          }
          Button(text("enrollment.check")) { perform { try await $0.synchronize(for: account.account) } }
        }
        Section(text("recovery.title")) {
          SecureField(text("recovery.label"), text: $recovery)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
          Button(text("recovery.unlock")) {
            let entry = recovery
            recovery = ""
            perform { try await $0.synchronize(.recover(entry), for: account.account) }
          }.disabled(recovery.isEmpty)
        }
        signOut
      }.navigationTitle(text("registration.devicePending.title"))
    }

    private var signOut: some View {
      Button(text("accountRemoval.signOut"), role: .destructive) { signingOut = true }
    }

    private func settings(_ account: AccountSession) -> some View {
      let scopes = session.refresh?.workers.map(\.scope).filter { $0.account == account.account } ?? []
      return Form {
        Section {
          Text(text("registration.account", ["provider": text("providers." + account.provider.rawValue)]))
          let other: ProductProvider = account.provider == .apple ? .google : .apple
          if !account.providers.contains(other) {
            Button(text("signInMethods.link", ["provider": text("providers." + other.rawValue)])) {
              perform { try await $0.link(other) }
            }
          }
        }
        Section(text("mailboxes.title")) {
          ForEach(account.mailboxes, id: \.id) { mailbox in
            if mailbox.access == .authorizationRequired, let provider = mailbox.consent, provider != .microsoft || microsoft {
              let name = text("mailProviders." + provider.rawValue)
              let drafts = try? session.adapter?.drafts(account: account.account) as? any DeliveryOperations
              let address = try? drafts?.sender(mailbox.id)?.address
              let title = address.map { text("mailboxes.allow", ["provider": name, "address": $0]) }
                ?? text("common.allowAccess", ["provider": name])
              Button(title) { perform { try await $0.authorize(provider, connection: mailbox.id) } }
                .privacySensitive()
            }
          }
          if scopes.isEmpty { Button(text("common.retry"), action: retry) }
          NavigationLink(text("mailboxes.addTitle")) { connect(account) }
          NavigationLink(text("settings.destinations.notifications")) {
            MobileNotifications(account: account, scopes: scopes)
          }
        }
        if let assistance = session.assistance, assistance.accountID == account.account.id {
          let profiles = (try? session.adapter?.profiles(account: account.account.id)) ?? []
          Section {
            assistanceToggle(assistance, profile: "default", name: text("profiles.primary"))
            ForEach(profiles, id: \.id) { profile in
              assistanceToggle(assistance, profile: profile.id, name: profile.name)
            }
          } header: { Text(text("mailAssistance.title")) }
            footer: { Text(text("mailAssistance.description")) }
        }
        signOut
      }
      .navigationTitle(text("inbox.account"))
      .toolbar {
        if !scopes.isEmpty {
          ToolbarItem(placement: .principal) { MobileAccountTitle(text("inbox.account")) }
          ToolbarItem(placement: .confirmationAction) { Button(text("common.done")) { dismiss() } }
        }
      }
    }

    private func assistanceToggle(_ settings: AssistanceSettings, profile: String, name: String) -> some View {
      Toggle(text("mailAssistance.profile", ["name": name]), isOn: Binding(
        get: { settings.enabled(profile: profile) },
        set: { enabled in
          do { try settings.setEnabled(enabled, profile: profile) }
          catch { failed = true }
        }))
    }

    private func connect(_ account: AccountSession) -> some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text(text("mailboxes.addTitle")).font(regular ? .title2 : .largeTitle.bold()).accessibilityAddTraits(.isHeader)
          Text(text("mailboxes.addChoose")).foregroundStyle(.secondary)
          if let reason = account.setupReason {
            let key = "registration.mailboxNeeded." + reason
            let detail = text(key, ["provider": text("providers." + account.provider.rawValue)])
            Text(detail == key ? text("registration.setupFailed") : detail).font(.callout)
          }
          VStack(spacing: 0) {
            provider(.gmail)
            if microsoft { Divider(); provider(.microsoft) }
          }
          .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 20))
          .padding(.top, 16)
          if regular {
            Button(text("mailboxes.continue")) { perform { try await $0.authorize(selected) } }
              .buttonStyle(.borderedProminent).frame(maxWidth: .infinity, alignment: .trailing)
          }
          if account.provider == .google && account.mailboxes.isEmpty {
            Button(text("registration.chooseMailbox")) { perform { try await $0.authorize(.gmail, chooseAccount: true) } }
          }
          if account.mailboxes.isEmpty {
            Button(text("registration.signInAgain", ["provider": text("providers." + account.provider.rawValue)])) {
              perform { try await $0.signIn(account.provider) }
            }
            signOut
          }
        }
        .frame(maxWidth: 510, alignment: .leading).padding(24)
      }.defaultScrollAnchor(regular ? .center : .top, for: .alignment)
    }

    private func provider(_ provider: ConsentProvider) -> some View {
      let gmail = provider == .gmail
      let key = "onboarding.providers." + (gmail ? "gmail" : "microsoft")
      return Button {
        if regular { selected = provider } else { perform { try await $0.authorize(provider) } }
      } label: {
        HStack(spacing: 14) {
          Image(systemName: gmail ? "envelope" : "building.2").frame(width: 32)
          VStack(alignment: .leading, spacing: 4) {
            Text(text(key + ".name"))
            Text(text(key + ".detail")).font(.footnote).foregroundStyle(.secondary)
          }
          Spacer()
          if !regular || selected == provider {
            Image(systemName: regular ? "checkmark" : "chevron.right").accessibilityHidden(true)
          }
        }.padding(16).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityAddTraits(regular && selected == provider ? .isSelected : [])
    }

    private func perform(_ operation: @escaping (SessionCoordinator) async throws -> SessionState) {
      guard !busy, let window = anchor.window else { return }
      busy = true
      Task {
        defer { busy = false }
        do {
          let result = try await session.perform(in: window) { coordinator in
            // Another window may have changed accounts while restoration was finishing.
            guard let current = try session.adapter?.state(), current == state else {
              throw SessionFailure.invalidIdentity
            }
            return try await operation(coordinator)
          }
          if case .account(let before) = state, before.mailboxes.isEmpty,
            case .account(let after) = result, after.account == before.account,
            after.mailboxes.count == 1, let mailbox = after.mailboxes.first,
            mailbox.access != .authorizationRequired, let adapter = session.adapter,
            let store = try? adapter.mailbox(account: after.account, connection: mailbox.id,
              profile: adapter.assignedProfile(mailbox.id)) {
            firstMailbox(store.scope)
          }
          retry()
        } catch SessionFailure.cancelled {
          retry()
        } catch {
          if (try? session.adapter?.state()) != state { retry() }
          else { failed = true }
        }
      }
    }
  }

  private struct WindowAnchor: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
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
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @AppStorage("dev.unwired.notification-badge") private var badge = "off"
    @AppStorage("dev.unwired.notification-sound") private var sound = "default"
    @AppStorage("dev.unwired.notification-previews") private var previews = true
    @State private var permission: UNAuthorizationStatus?
    @State private var failed = false
    @State private var requesting = false
    private var allowed: Bool { permission == .authorized || permission == .provisional }

    var body: some View {
      Form {
        Section(text("notifications.onThisDevice")) {
          LabeledContent(text("notifications.authorization")) {
            if allowed {
              Text(text("notifications.allowed"))
            } else if permission == .notDetermined {
              Button(text("notifications.allow")) { Task { await request() } }
            } else if permission != nil {
              Button(text("notifications.openSettings")) {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
              }
            } else { ProgressView() }
          }
          Group {
            Toggle("Badge", isOn: Binding(get: { badge == "inbox" }, set: { badge = $0 ? "inbox" : "off" }))
              .accessibilityLabel(text("notifications.badge"))
            Toggle("Sound", isOn: Binding(get: { sound != "none" }, set: { sound = $0 ? "default" : "none" }))
              .accessibilityLabel(text("notifications.sound"))
            Picker("Lock Screen", selection: $previews) {
              Text("Sender and Subject").tag(true)
              Text(text("notifications.newMail")).tag(false)
            }
          }.disabled(!allowed)
        }
        Section {
          if scopes.isEmpty { Text(text("notifications.noMailboxes")) }
          ForEach(scopes, id: \.self) { scope in
            let mailbox = account.mailboxes.first { $0.id == scope.connection.id }
            let provider = text("mailProviders." + (mailbox?.consent?.rawValue ?? "imap"))
            MailboxNotifications(scope: scope, provider: provider, request: request)
          }
        } header: { Text(text("notifications.perMailbox")) }
          footer: { Text(text("notifications.perMailboxDetail")) }
      }
      .navigationTitle(text("settings.destinations.notifications")).navigationBarTitleDisplayMode(.inline)
      .disabled(requesting)
      .task(id: phase) {
        if phase == .active { permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
      }
      .onChange(of: allowed) { reconcile() }
      .onChange(of: badge) { reconcile() }
      .onChange(of: previews) {
        Task {
          if !previews { await AppleSession.withdrawReminderPreviews() }
          await ApplicationSession.shared.refresh?.updateNotifications()
        }
      }
      .alert(text("notifications.changeFailed"), isPresented: $failed) { Button(text("common.ok")) {} }
    }

    private func reconcile() {
      Task { await ApplicationSession.shared.refresh?.updateNotifications() }
    }

    private func request() async {
      guard !requesting else { return }
      requesting = true
      defer { requesting = false }
      let center = UNUserNotificationCenter.current()
      if await center.notificationSettings().authorizationStatus == .notDetermined {
        do { _ = try await center.requestAuthorization(options: [.alert, .sound, .badge]) }
        catch { failed = true }
      }
      permission = await center.notificationSettings().authorizationStatus
    }
  }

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
          Toggle(text("notifications.mailbox", ["provider": provider, "address": choice.address]),
            isOn: Binding(get: { choice.enabled }, set: { enabled in
              Task { await update((enabled, choice.version)) }
            }))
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
        guard let adapter = ApplicationSession.shared.adapter else { throw SessionFailure.unavailable }
        choice = try await adapter.notificationChoice(in: scope, change: change)
        failed = false
      } catch {
        failed = true
      }
    }
  }
#endif
