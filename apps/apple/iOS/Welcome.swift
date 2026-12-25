#if REGISTRATION || PILOT_TESTING
  import MailPresentation
  import SwiftUI

  /// Where registration starts. Privacy & Data needs no Product Account.
  struct Welcome: View {
    let regular: Bool
    let proceed: () -> Void
    let privacy: () -> Void
    private let ink = MailColors.brandOnDeep

    var body: some View {
      VStack(spacing: 0) {
        GeometryReader { proxy in
          ScrollView {
            content
              .frame(maxWidth: regular ? 598 : 520, alignment: .leading)
              .padding(.horizontal, regular ? 140 : 24).padding(.vertical, 16)
              // The frames set the content below the centre of the space above the actions.
              .padding(.top, regular ? 71 : 180)
              .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .leading)
          }.scrollBounceBehavior(.basedOnSize)
        }
        if !regular {
          VStack(spacing: MailSpacing.m) {
            privacyButton
            continueButton
          }.padding(.horizontal, 16).padding(.bottom, 24)
        }
      }
      .foregroundStyle(ink).background(MailColors.brandDeep.ignoresSafeArea())
    }

    private var content: some View {
      VStack(alignment: .leading, spacing: 0) {
        let seal: CGFloat = regular ? 20.7 : 18
        Circle().fill(MailColors.brandSeal).frame(width: seal, height: seal)
          .accessibilityHidden(true)
        FilledText(
          text: text("onboarding.welcome.title"), style: .largeTitle,
          font: regular ? .systemFont(ofSize: 60) : .systemFont(ofSize: 40, weight: .bold),
          lineHeight: regular ? 67 : 46, tracking: regular ? -1.45 : 0, color: ink, isHeader: true
        ).padding(.top, regular ? 27.6 : 14)
        FilledText(
          text: text("onboarding.welcome.description"), style: .body, lineHeight: regular ? 23 : 22,
          color: ink.opacity(regular ? 0.78 : 0.8)
        ).padding(.top, regular ? 23 : 14)
        VStack(alignment: .leading, spacing: regular ? 16.1 : 14) {
          point(
            "lock.fill",
            UIDevice.current.userInterfaceIdiom == .phone ? "assistancePhone" : "assistance")
          point("tray.2", "mailProfiles")
          point("arrow.clockwise", "privateSync")
        }.padding(.top, regular ? 41.4 : 38)
        if regular {
          VStack(spacing: 0) {
            continueButton
            privacyButton
          }.frame(width: 184).padding(.top, 48.3)
        }
      }
    }

    private func point(_ icon: String, _ key: String) -> some View {
      HStack(spacing: regular ? 13.8 : MailSpacing.m) {
        Image(systemName: icon).font(.subheadline).opacity(0.7).accessibilityHidden(true)
        FilledText(
          text: text("onboarding.welcome." + key), style: regular ? .body : .subheadline,
          lineHeight: regular ? 23 : 20, color: ink.opacity(0.85))
      }
    }

    private var continueButton: some View {
      Button(text("onboarding.welcome.continue"), action: proceed)
        .buttonStyle(BrandButton(regular: regular)).keyboardShortcut(.defaultAction)
    }

    private var privacyButton: some View {
      Button(action: privacy) {
        Text(text("settings.destinations.privacy")).font(regular ? .subheadline : .body)
          .frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
      }.buttonStyle(.plain)
    }
  }

  private struct BrandButton: ButtonStyle {
    let regular: Bool

    func makeBody(configuration: Configuration) -> some View {
      configuration.label.font((regular ? Font.subheadline : .body).weight(.semibold))
        .foregroundStyle(MailColors.brandOnDeep)
        .frame(maxWidth: .infinity, minHeight: regular ? 41.4 : 52)
        .background(MailColors.brandSeal, in: .rect(cornerRadius: regular ? 6.9 : 26))
        .opacity(configuration.isPressed ? 0.6 : 1)
        .touchTarget(height: regular ? 41.4 : 52, edge: .top)
    }
  }
#endif
