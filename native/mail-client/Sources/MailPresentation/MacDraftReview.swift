#if os(macOS)
  import MailEngine
  import SwiftUI

  /// A Writing tools request above the Draft's text: its progress, result or failure, then the
  /// notice that an accepted result can be undone.
  struct MacDraftReview: View {
    let model: ComposerModel
    let review: AssistanceSession.Review
    let catalog: InterfaceCatalog
    @Environment(\.colorScheme) private var scheme
    private var colors: MailColors { MailColors(scheme: scheme) }

    var body: some View {
      if review.phase == .applied {
        applied
      } else {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: MailSpacing.xs) {
            Image(systemName: "cpu").accessibilityHidden(true)
            Text(review.marker(catalog)).accessibilityAddTraits(.isHeader)
          }
          .font(.caption).fontWeight(.medium).foregroundStyle(colors.onDevice)
          content
          FlowLayout(spacing: MailSpacing.s, lineSpacing: MailSpacing.s) {
            ForEach(model.actions(for: review)) { action in
              Button(catalog.text(action.key)) { model.respond(to: review, with: action.id) }
                .buttonStyle(MacFilledStyle(tone: action.primary ? .primary : .secondary))
                .disabled(action.disabled)
            }
          }
        }
        .padding(.horizontal, 14).padding(.vertical, MailSpacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.onDeviceSurface, in: .rect(cornerRadius: MailRadius.menu))
        .accessibilityElement(children: .contain)
      }
    }

    @ViewBuilder private var content: some View {
      if review.phase == .working {
        HStack(spacing: MailSpacing.s) {
          ProgressView().controlSize(.small).accessibilityHidden(true)
          Text(review.message(catalog)).foregroundStyle(colors.secondary)
        }
      } else {
        Text(verbatim: review.message(catalog))
          .font(.title3).lineHeight(.multiple(factor: 22 / 15)).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        if case .preview(let preview) = review.phase {
          if let details = preview.details {
            RewriteDetails(details: details, catalog: catalog, regular: true)
          }
          if preview.omitted {
            Text(catalog.text("assistance.omitted")).font(.subheadline)
              .foregroundStyle(colors.secondary)
          }
          if let text = review.disclaimer(preview, catalog: catalog) {
            ReviewNote(symbol: "info.circle", text: text, regular: true)
          }
        }
      }
    }

    private var applied: some View {
      HStack(spacing: MailSpacing.s) {
        Text(review.message(catalog)).frame(maxWidth: .infinity, alignment: .leading)
        Button(catalog.text("drafts.undoWithShortcut")) { model.respond(to: review, with: .undo) }
          .buttonStyle(MacFilledStyle(tone: .secondary))
          .accessibilityLabel(catalog.text("drafts.undo"))
      }
      .padding(MailSpacing.m)
      .background(colors.avatar, in: .rect(cornerRadius: MailRadius.card))
    }
  }
#endif
