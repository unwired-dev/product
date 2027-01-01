#if REGISTRATION || PILOT_TESTING
  import AppleAdapters
  import MailEngine
  import MailPresentation
  import SwiftUI

  /// The last onboarding step: the account's first Recovery Key, confirmed before the Inbox opens.
  struct RecoveryKeyStep: View {
    #if PILOT_TESTING
      static let sample = "K4QF-7M2X-PL9D-W3RT-8NVA-6YCE-Q2HB-5TZK-M8RV-3NWD-J7XC-L4PE-9GFA"
    #endif

    let key: String
    let catalog: InterfaceCatalog
    let window: () -> UIWindow?
    let confirm: (SessionCoordinator.SyncCommand) async throws -> Void

    /// Names the catalog text under `recoveryKeyConfirmation`.
    private enum Notice: String { case copied, saved, saveFailed }

    @State private var confirmation = RecoveryKeyConfirmation()
    @State private var notice: Notice?
    @State private var saving = false
    @State private var reporting = false
    @FocusState private var focused: Bool
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.scenePhase) private var phase

    private var regular: Bool { size == .regular && UIDevice.current.userInterfaceIdiom == .pad }
    private var bodyFont: Font { regular ? .subheadline : .body }
    private var corner: CGFloat { regular ? 7 : 20 }

    private func text(_ key: String) -> String { catalog.text("recoveryKeyConfirmation." + key) }

    var body: some View {
      GeometryReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            heading
            keyWell
            actions
            if let notice {
              line(text(notice.rawValue), color: MailColors.brandOnDeep.opacity(0.8))
            }
            field
            if let failure = confirmation.failure {
              line(text(failure.rawValue), color: MailColors(scheme: .dark).destructive)
            }
            if !regular {
              Spacer(minLength: 0)
              // The link's own height is space enough, and keeps Confirm at the frame's place.
              privacy.padding(.vertical, -7)
            }
            Button(text("confirm"), action: submit)
              .buttonStyle(StepButton(primary: true, regular: regular))
              .disabled(!confirmation.ready)
              .padding(.horizontal, regular ? 0 : -8).padding(.top, regular ? 14.5 : 0)
            if regular { privacy }
          }
          // The iPad's top padding matches the link's height to keep the centre.
          .padding(.horizontal, 24).padding(.top, regular ? 82 : 88).padding(.bottom, 24)
          .frame(maxWidth: regular ? 528 : .infinity, minHeight: proxy.size.height)
          .frame(maxWidth: .infinity)
        }.scrollBounceBehavior(.basedOnSize)
      }
      .ignoresSafeArea(.container, edges: regular ? .vertical : [])
      .background(MailColors.brandDeep.ignoresSafeArea())
      .foregroundStyle(MailColors.brandOnDeep).tint(MailColors.brandOnDeep).privacySensitive()
      // The surface is dark in both appearances, so the status bar and keyboard are too.
      .preferredColorScheme(.dark)
      .onChange(of: phase) { if phase != .active { confirmation.entry = "" } }
      .sheet(isPresented: $reporting) {
        InstallationPrivacy(catalog: catalog, regular: regular)
      }
    }

    /// The Inbox and its Settings wait for this step, but the reporting choice must not.
    private var privacy: some View {
      Button {
        reporting = true
      } label: {
        Text(catalog.text("settings.destinations.privacy")).font(bodyFont)
          .frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
      }.buttonStyle(.plain)
    }

    @ViewBuilder private var heading: some View {
      Image(systemName: "key").font(.system(size: 20)).accessibilityHidden(true)
        .frame(width: 56, height: 56)
        .background(
          regular ? MailColors.brandWell : MailColors.brandOnDeep.opacity(0.1),
          in: .rect(cornerRadius: regular ? 14 : 16))
      FilledText(
        text: catalog.text("privateSync.recovery-key.title"),
        style: regular ? .title2 : .largeTitle,
        font: .systemFont(ofSize: regular ? 25 : 34, weight: regular ? .regular : .bold),
        color: MailColors.brandOnDeep, isHeader: true)
      Text(text("detail")).font(bodyFont)
        .lineHeight(.multiple(factor: regular ? 18.0 / 15 : 22.0 / 17)).opacity(0.8)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var keyWell: some View {
      Text(key.replacing("-", with: "  ")).font((regular ? Font.body : .title2).weight(.medium))
        .tracking(regular ? 1.8 : 2.03)
        .lineHeight(.multiple(factor: regular ? 29.0 / 17 : 34.0 / 22))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(key.replacing("-", with: ", "))
        // The app switcher keeps a picture of an inactive scene.
        .opacity(phase == .active ? 1 : 0)
        // The frames set each line low in its line height.
        .padding(.top, 19.5).padding(.bottom, 12.5)
        .padding(.leading, 21).padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MailColors.brandWell, in: .rect(cornerRadius: regular ? 14 : 20))
        .overlay {
          RoundedRectangle(cornerRadius: regular ? 14 : 20)
            .strokeBorder(MailColors.brandWellBorder, lineWidth: 1)
        }
    }

    private var actions: some View {
      HStack(spacing: 10) {
        Button(text("copy"), action: copy)
        Button(text("saveToFiles"), action: save)
      }.buttonStyle(StepButton(primary: false, regular: regular))
        // The frame's spacing is between the drawn buttons, not their 44pt targets.
        .padding(.vertical, regular ? -1.25 : 0)
    }

    private var field: some View {
      // The tap only widens the field’s target; the field keeps its own trait.
      // swiftlint:disable:next accessibility_trait_for_button
      TextField(
        "", text: $confirmation.entry,
        prompt: Text(text("label")).foregroundStyle(MailColors.brandOnDeep.opacity(0.6))
      )
      .accessibilityLabel(text("label")).accessibilityHint(text("prompt")).font(bodyFont)
      .textInputAutocapitalization(.characters).autocorrectionDisabled()
      .focused($focused).submitLabel(.done).onSubmit(submit)
      .padding(.horizontal, regular ? 15 : 21).frame(minHeight: regular ? 46 : 52)
      .background(MailColors.brandWell, in: .rect(cornerRadius: corner))
      .overlay {
        let mismatch = confirmation.failure == .mismatch
        RoundedRectangle(cornerRadius: corner).strokeBorder(
          mismatch ? MailColors(scheme: .dark).destructive : MailColors.brandWellBorder,
          lineWidth: mismatch ? 1.5 : 1)
      }
      .contentShape(.rect).onTapGesture { focused = true }
    }

    private func line(_ value: String, color: Color) -> some View {
      Text(value).font(.footnote).foregroundStyle(color)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func copy() {
      UIPasteboard.general.setItems(
        [["public.utf8-plain-text": key]],
        options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 120)])
      show(.copied)
    }

    private func save() {
      guard !saving else { return }
      let contents = catalog.text(
        "recoveryKeyConfirmation.file", values: ["recoveryKey": key])
      saving = true
      notice = nil
      Task {
        defer { saving = false }
        do {
          let saved = try await saveRecoveryKey(contents, named: text("fileName")) {
            // First mailbox setup shows this step over other pages.
            var front = window()?.rootViewController
            while let next = front?.presentedViewController { front = next }
            return try await saveToFiles($0, from: front)
          }
          if saved { show(.saved) }
        } catch { show(.saveFailed) }
      }
    }

    private func submit() {
      guard let command = confirmation.command() else { return }
      // The keyboard would cover the answer.
      focused = false
      Task {
        do {
          try await confirm(command)
          confirmation.finish(nil)
        } catch { confirmation.finish(error) }
        if let failure = confirmation.failure { announce(failure.rawValue) }
      }
    }

    private func show(_ notice: Notice) {
      self.notice = notice
      announce(notice.rawValue)
    }

    private func announce(_ key: String) {
      AccessibilityNotification.Announcement(text(key)).post()
    }
  }

  /// Fills each line as the frames do. `Text` moves a word down rather than leave one alone.
  struct FilledText: UIViewRepresentable {
    let text: String
    let style: UIFont.TextStyle
    /// The style's size without its leading when nil, so that `lineHeight` is exact.
    var font: UIFont?
    var lineHeight: CGFloat?
    var tracking: CGFloat = 0
    let color: Color
    var isHeader = false

    func makeUIView(context: Context) -> UILabel {
      let label = UILabel()
      label.numberOfLines = 0
      return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
      let metrics = UIFontMetrics(forTextStyle: style)
      let traits = UITraitCollection(
        preferredContentSizeCategory: .init(context.environment.dynamicTypeSize))
      let font =
        font.map { metrics.scaledFont(for: $0, compatibleWith: traits) }
        ?? .systemFont(
          ofSize: UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).pointSize)
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakStrategy = []
      var attributes: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: UIColor(color), .paragraphStyle: paragraph,
        .tracking: metrics.scaledValue(for: tracking, compatibleWith: traits),
      ]
      if let lineHeight {
        let height = metrics.scaledValue(for: lineHeight, compatibleWith: traits)
        paragraph.minimumLineHeight = height
        paragraph.maximumLineHeight = height
        attributes[.baselineOffset] = (height - font.lineHeight) / 2
      }
      label.attributedText = NSAttributedString(string: text, attributes: attributes)
      label.accessibilityTraits = isHeader ? .header : .staticText
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
      uiView.sizeThatFits(
        CGSize(width: proposal.width ?? .infinity, height: .greatestFiniteMagnitude))
    }
  }

  /// Privacy & Data over a setup step that has no page to push it from.
  struct InstallationPrivacy: View {
    let catalog: InterfaceCatalog
    let regular: Bool

    var body: some View {
      SetupPage(
        title: catalog.text("settings.destinations.privacy"), catalog: catalog, regular: regular
      ) { ReportingPage(catalog: catalog, regular: regular) }
    }
  }

  /// A page of Settings over a setup step.
  struct SetupPage<Content: View>: View {
    let title: String
    let catalog: InterfaceCatalog
    let regular: Bool
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss
    private let colors = AccountColors()

    var body: some View {
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: regular ? 20.7 : 24) { content }
            .font(regular ? .subheadline : .body).padding(16)
        }
        .background(colors.content.ignoresSafeArea())
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .principal) { MobileAccountTitle(title) }
          ToolbarItem(placement: .topBarLeading) {
            Button(catalog.text("onboarding.back"), systemImage: "chevron.left") { dismiss() }
              .topBarGlass()
          }
        }
      }.foregroundStyle(colors.primary).tint(colors.ink)
    }
  }

  private struct StepButton: ButtonStyle {
    let primary: Bool
    let regular: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      let height: CGFloat = primary ? (regular ? 46 : 52) : (regular ? 41.5 : 44)
      configuration.label
        .font(
          (regular ? Font.subheadline : .body).weight(regular && !primary ? .regular : .semibold)
        )
        .multilineTextAlignment(.center).padding(.horizontal, 8)
        .foregroundStyle(
          !primary
            ? MailColors.brandOnDeep
            : enabled ? MailColors.brandDeep : MailColors.brandDisabledInk
        )
        .frame(maxWidth: .infinity, minHeight: height)
        .background(
          primary
            ? enabled ? MailColors.brandOnDeep : MailColors.brandDisabledFill
            : regular ? MailColors.brandWell : MailColors.brandAction,
          in: .rect(cornerRadius: regular ? 7 : height / 2)
        )
        .overlay {
          if primary, !enabled {
            RoundedRectangle(cornerRadius: regular ? 7 : height / 2)
              .strokeBorder(MailColors.brandWellBorder, lineWidth: 1)
          }
        }
        .opacity(configuration.isPressed ? 0.6 : 1)
        .frame(minHeight: 44).contentShape(.rect)
    }
  }
#endif
