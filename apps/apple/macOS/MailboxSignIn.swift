import AppKit
import MailDomain
import MailPresentation
import SwiftUI
#if REGISTRATION
  import AppleAdapters
  import MailEngine
#endif

/// Gives a connected mailbox its provider's permission or its mail server's password again. The
/// windows share it, because the session runs one command at a time.
@MainActor @Observable final class MailboxSignIn {
  static let shared = MailboxSignIn()
  /// The mailbox whose password form is open in Settings.
  var repair: IMAPRepair?
  /// The mailbox that is signing in.
  private(set) var signingIn: MailboxScope.Connection.ID?
  private(set) var failure: String?

  private func mailbox(_ id: MailboxScope.Connection.ID) -> SessionMailbox? {
    MacRuntime.shared.mail?.profiles.mailboxes.first { $0.id == id }?.mailbox
  }

  /// Whether signing in alone can repair the mailbox.
  func offers(_ id: MailboxScope.Connection.ID) -> Bool {
    guard let mailbox = mailbox(id) else { return false }
    switch mailbox.consent {
    case nil: return imapRepair(mailbox) != nil
    #if REGISTRATION
      case .microsoft:
        return Bundle.main.object(forInfoDictionaryKey: "UnwiredMicrosoftClientID") != nil
    #endif
    default: return true
    }
  }

  func start(_ id: MailboxScope.Connection.ID, in host: DesktopWindow) {
    guard signingIn == nil, let mailbox = mailbox(id) else { return }
    guard repair == nil, let provider = mailbox.consent else {
      UnwiredMac.shared.showMailboxes { [self] in
        // An open form comes forward with what was typed in it.
        guard repair == nil else { return }
        failure = nil
        repair = imapRepair(mailbox)
      }
      return
    }
    #if REGISTRATION
      signingIn = id
      // Keeps the window open, because the provider asks for permission on it.
      host.registering = true
      Task {
        defer { host.registering = false }
        let refused: Bool
        do {
          let state = try await ApplicationSession.shared.perform(in: host.window) {
            // Signing out can close the window while this waits for the session gate.
            guard !host.closed else { throw SessionFailure.cancelled }
            return try await $0.authorize(provider, connection: id)
          }
          // Without another usable mailbox, a refusal is the setup reason instead of an error.
          if case .account(let account) = state, let reason = account.setupReason {
            refused = reason != SessionFailure.cancelled.rawValue
          } else {
            refused = false
          }
        } catch SessionFailure.cancelled { refused = false } catch { refused = true }
        signingIn = nil
        if refused { host.explain("registration.setupFailed") }
      }
    #else
      // The isolated pilot has no registration or provider.
      host.explain("registration.setupFailed")
    #endif
  }

  /// Tries a new password for the open form's `repair`. `window` is the form's own. Returns
  /// whether it started, so that the form keeps what was typed otherwise.
  func enter(
    _ password: String, smtpPassword: String, for repair: IMAPRepair, in window: NSWindow
  ) -> Bool {
    guard signingIn == nil, repair == self.repair else { return false }
    failure = nil
    #if REGISTRATION
      guard case .inbox(let account) = MacRuntime.shared.registration else {
        failure = UnwiredMac.shared.catalog.text("registration.setupFailed")
        return false
      }
      signingIn = repair.id
      let login = AppleSession.imapLogin(repair, password: password, smtpPassword: smtpPassword)
      Task {
        let result: Result<SessionState, any Error>
        do {
          result = .success(
            try await ApplicationSession.shared.perform(in: window) {
              try await $0.repairIMAP(login, for: account.account)
            })
        } catch { result = .failure(error) }
        signingIn = nil
        switch IMAPSignInOutcome(
          result, provider: account.provider, catalog: UnwiredMac.shared.catalog)
        {
        case .connected: self.repair = nil
        case .cancelled: break
        case .failed(let message): failure = message
        }
        closeReplacedRepair()
      }
    #else
      // The pilot's server takes a moment, then refuses every password.
      signingIn = repair.id
      Task {
        try? await Task.sleep(for: .seconds(3))
        signingIn = nil
        failure = UnwiredMac.shared.catalog.text("imap.failure.imap-refused")
      }
    #endif
    return true
  }

  #if REGISTRATION
    private func imapRepair(_ mailbox: SessionMailbox) -> IMAPRepair? {
      try? ApplicationSession.shared.adapter?.imapRepair(mailbox.id)
    }

    /// A form whose mailbox was removed, or added again, names servers that are no longer its own.
    func closeReplacedRepair() {
      guard let repair else { return }
      guard case .setup = MacRuntime.shared.registration else {
        do {
          if try ApplicationSession.shared.adapter?.imapRepair(repair.id) != repair {
            self.repair = nil
          }
        } catch {}  // A locked Keychain cannot tell.
        return
      }
      self.repair = nil
    }
  #elseif PILOT_TESTING
    private func imapRepair(_ mailbox: SessionMailbox) -> IMAPRepair? {
      let icloud = mailbox.id == "icloud"
      return IMAPRepair(
        id: mailbox.id, profile: "personal",
        setup: icloud
          ? .iCloud(address: "mara.novak@icloud.com")
          : IMAPSetup(
            address: "mara@novak.cz", host: "imap.novak.cz", port: 993, username: "",
            smtpHost: "smtp.novak.cz", smtpPort: 465, startTLS: false, smtpUsername: "mara"),
        separateSMTPPassword: !icloud)
    }
  #else
    private func imapRepair(_ mailbox: SessionMailbox) -> IMAPRepair? { nil }
  #endif
}

/// The approved Other IMAP Account sheet with a fixed address and only the passwords to enter.
struct MailboxPasswordSheet: View {
  private enum Field { case password, smtpPassword }
  let repair: IMAPRepair
  let host: DesktopWindow
  let catalog: InterfaceCatalog
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var password = ""
  @State private var smtpPassword = ""
  @FocusState private var focus: Field?
  private var model: MailboxSignIn { .shared }
  private var colors: MailColors { MailColors(scheme: scheme) }
  private var busy: Bool { model.signingIn != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: MailSpacing.m) {
      Text(repair.title(catalog)).font(.title3.weight(.semibold)).frame(minHeight: 20)
        .accessibilityAddTraits(.isHeader)
      Text(catalog.text("imap.enterSettings")).foregroundStyle(colors.secondary)
        .fixedSize(horizontal: false, vertical: true)
      // Above the fields, because the system's password suggestions open below a focused one.
      if let failure = model.failure {
        Text(failure).font(.subheadline).foregroundStyle(colors.destructive)
          .fixedSize(horizontal: false, vertical: true)
          .onAppear { AccessibilityNotification.Announcement(failure).post() }
      }
      VStack(alignment: .leading, spacing: MailSpacing.s) {
        row("imap.emailAddress") {
          Text(repair.setup.address).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .truncationMode(.middle).padding(.horizontal, 9)
            // No language, so that a wrapped address gets no hyphen.
            .typesettingLanguage(.init(languageCode: .unavailable))
            .accessibilityLabel(catalog.text("imap.emailAddress"))
            .accessibilityValue(repair.setup.address)
        }
        row("imap.password") {
          field("imap.password", $password, .password)
        }
        if repair.asksForSMTPPassword {
          Text(catalog.text("imap.outgoing")).font(.subheadline.weight(.semibold))
            .foregroundStyle(colors.secondary).frame(height: 20, alignment: .bottom)
            .padding(.leading, 140).accessibilityAddTraits(.isHeader)
          row("imap.password") {
            field(
              "imap.smtpPassword", $smtpPassword, .smtpPassword,
              prompt: catalog.text("imap.sameAsIncoming"))
          }
        }
      }.opacity(busy ? 0.5 : 1)
      VStack(alignment: .leading, spacing: MailSpacing.s) {
        ForEach(repair.notes(catalog), id: \.self) {
          Text($0).fixedSize(horizontal: false, vertical: true)
        }
      }.font(.subheadline).foregroundStyle(colors.secondary)
      HStack(spacing: MailSpacing.s) {
        Spacer()
        Button(catalog.text("common.cancel")) { dismiss() }
          .buttonStyle(SetupButton(inSheet: true)).keyboardShortcut(.cancelAction)
        Button {
          guard
            model.enter(
              password, smtpPassword: smtpPassword, for: repair,
              in: host.window.attachedSheet ?? host.window)
          else { return }
          password = ""
          smtpPassword = ""
        } label: {
          Text(catalog.text("imap.signIn")).fontWeight(.semibold)
        }
        .buttonStyle(SetupButton(fill: colors.accent, inSheet: true))
        .keyboardShortcut(.defaultAction).disabled(password.isEmpty)
        // The hidden button keeps Cancel in its place beside the indicator.
        .pending(busy, label: catalog.text("imap.connecting"))
      }.padding(.top, MailSpacing.s)
    }
    .font(.body).foregroundStyle(colors.primary)
    .disabled(busy).interactiveDismissDisabled(busy)
    .padding(MailSpacing.xxl).frame(width: 520)
    .presentationBackground {
      colors.panel.overlay(colors.sheetGlassShade)
        .overlay(alignment: .top) { glassEdge(from: .top, to: .bottom) }
        .overlay(alignment: .bottom) { glassEdge(from: .bottom, to: .top) }
    }
    .defaultFocus($focus, .password)
    // A refused password is typed again.
    .onChange(of: busy) { if !busy { focus = .password } }
  }

  private func glassEdge(from start: UnitPoint, to end: UnitPoint) -> some View {
    LinearGradient(colors: [colors.sheetGlassEdge, .clear], startPoint: start, endPoint: end)
      .frame(height: 8)
  }

  private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View
  {
    HStack(spacing: 10) {
      Text(catalog.text(title)).frame(width: 130, alignment: .trailing).accessibilityHidden(true)
      content().frame(maxWidth: .infinity, alignment: .leading)
    }.frame(minHeight: 26)
  }

  private func field(
    _ label: String, _ text: Binding<String>, _ field: Field, prompt: String = ""
  ) -> some View {
    SecureField(
      catalog.text(label), text: text, prompt: Text(prompt).foregroundStyle(colors.secondary)
    )
    .labelsHidden().accessibilityLabel(catalog.text(label))
    .textFieldStyle(.plain).textContentType(.password).focused($focus, equals: field)
    .padding(.horizontal, 9).frame(minHeight: 26)
    .background(colors.content, in: .rect(cornerRadius: MailRadius.control))
    .overlay {
      RoundedRectangle(cornerRadius: MailRadius.control)
        .strokeBorder(
          focus == field ? colors.accent : colors.separator, lineWidth: focus == field ? 2 : 1)
    }
  }
}

struct SetupButton: ButtonStyle {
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
