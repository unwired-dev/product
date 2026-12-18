#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  extension EnvironmentValues {
    @Entry var catalog: InterfaceCatalog?
  }

  /// Summarize, then its on-device Summary card. Without assistance it takes no place.
  struct MessageSummary: View {
    let model: InboxModel
    let id: String
    let colors: MailColors
    @Environment(\.catalog) private var catalog

    var body: some View {
      if let assistance = model.assistance {
        let text = catalog ?? InterfaceCatalog()
        let state = assistance.state
        Group {
          switch state {
          case .idle:
            if assistance.enabled {
              Button(text.text("summary.summarize")) { model.assist(message: id) }
                .buttonStyle(.borderless).foregroundStyle(colors.accent)
                .accessibilityLabel(text.text("summary.summarizeLabel"))
                .frame(minHeight: 28)
            }
          case .working:
            card(text) {
              HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                  .accessibilityLabel(text.text("summary.progress"))
                Text(text.text("summary.summarizing")).foregroundStyle(colors.secondary)
                Button(text.text("common.cancel")) { model.dismissAssistance() }
                  .buttonStyle(.borderless).foregroundStyle(colors.accent)
                  .accessibilityLabel(text.text("summary.cancelLabel"))
              }
              .font(.subheadline)
            }
          case .preview(let preview):
            card(text, dismiss: true) {
              Text(preview.text).font(.body).foregroundStyle(colors.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
              if preview.omitted {
                Text(text.text("summary.omitted")).font(.subheadline)
                  .foregroundStyle(colors.secondary)
              }
              Text(text.text("summary.disclosure")).font(.subheadline)
                .foregroundStyle(colors.secondary)
            }
          case .failed(let failure):
            card(text, marker: false, dismiss: true) {
              Text(text.text(Self.message(failure))).font(.subheadline)
                .foregroundStyle(colors.secondary)
              if failure != .ineligible && failure != .refused && failure != .language {
                Button(text.text("common.retry")) { model.assist(message: id) }
                  .buttonStyle(.borderless).foregroundStyle(colors.accent)
                  .accessibilityLabel(text.text("summary.summarizeAgainLabel"))
              }
            }
          case .available, .languages: EmptyView()
          }
        }
        .padding(.bottom, 16)
        .onChange(of: state) { _, next in
          switch next {
          case .preview(let preview):
            AccessibilityNotification.Announcement(
              text.text("summary.title") + "\n" + preview.text
            ).post()
          case .failed(let failure):
            AccessibilityNotification.Announcement(text.text(Self.message(failure))).post()
          default: break
          }
        }
      }
    }

    private static func message(_ failure: AssistanceFailure) -> String {
      switch failure {
      case .ineligible, .disabled, .notReady, .locale, .language, .refused:
        "summary." + failure.rawValue
      default: "summary.failed"
      }
    }

    private func card(
      _ text: InterfaceCatalog, marker: Bool = true, dismiss: Bool = false,
      @ViewBuilder content: () -> some View
    ) -> some View {
      VStack(alignment: .leading, spacing: 4) {
        if marker {
          Label(
            text.text("common.onDeviceMarker", values: ["kind": text.text("summary.title")]),
            systemImage: "cpu"
          )
          .labelStyle(OnDeviceMarker())
          .font(.caption).fontWeight(.medium).foregroundStyle(colors.onDevice)
        }
        content()
      }
      .textSelection(.enabled)
      .padding(12)
      .padding(.trailing, marker ? 0 : 18)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(colors.onDeviceSurface, in: .rect(cornerRadius: 10))
      .overlay(alignment: .topTrailing) {
        if dismiss {
          Button(text.text("summary.dismiss"), systemImage: "xmark") {
            model.dismissAssistance()
          }
          .labelStyle(.iconOnly).buttonStyle(.borderless)
          .font(.system(size: 9)).foregroundStyle(colors.secondary)
          .frame(width: 28, height: 28).contentShape(.rect)
          .accessibilityLabel(text.text("summary.dismissLabel"))
          .padding(.top, 4.5).padding(.trailing, 2.5)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(text.text("summary.region"))
    }
  }

  /// The cinnabar `cpu` seal sits 4pt before its label.
  private struct OnDeviceMarker: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      HStack(spacing: 4) {
        configuration.icon
        configuration.title
      }
    }
  }
#endif
