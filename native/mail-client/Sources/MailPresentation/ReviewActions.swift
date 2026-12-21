#if os(iOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  struct ReviewActions: View {
    let model: ComposerModel
    let review: AssistanceSession.Review
    let catalog: InterfaceCatalog
    let regular: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .body) private var largeLabel: CGFloat = 13.4
    private var colors: MailColors { MailColors(scheme: scheme) }

    private struct Action: Identifiable {
      let id: ComposerModel.ReviewAction
      let key: String
      var primary = false
      var disabled = false
    }

    private var actions: [Action] {
      let close = Action(id: .close, key: "assistance.close")
      let keep = Action(
        id: .close,
        key: review.kind == .generate ? "assistance.discard" : "assistance.keepOriginal")
      let retry = Action(id: .retry, key: "common.retry")
      switch review.phase {
      case .working: return [Action(id: .close, key: "common.cancel")]
      case .choosing: return [keep]
      case .failed(.clarification):
        return [Action(id: .editDraft, key: "outbox.editDraft"), close]
      case .failed:
        let dismiss = review.translates ? keep : close
        return review.canRetry ? [retry, dismiss] : [dismiss]
      case .dropped:
        return [
          Action(
            id: .retry, key: "assistance.rewriteAgain",
            disabled: !(model.selectedText ?? hasVisibleText(model.draft.body.text))), close,
        ]
      case .preview(let preview):
        let changed = preview.details?.changes.isEmpty == false
        var result = [
          Action(id: .apply, key: review.acceptKey, primary: !changed),
          Action(id: .close, key: keep.key, primary: changed),
        ]
        if review.canRetry { result.append(Action(id: .retry, key: "common.retry")) }
        return result
      case .applied, .prompt: return []
      }
    }

    var body: some View {
      let items = actions
      ViewThatFits(in: .horizontal) {
        if regular {
          HStack(spacing: 9.2) {
            ForEach(items) { button($0, fullWidth: false) }
          }.fixedSize()
        }
        if !regular && !type.isAccessibilitySize {
          VStack(spacing: MailSpacing.s) {
            if let first = items.first, first.id == .apply {
              button(first, fullWidth: true)
            }
            HStack(spacing: MailSpacing.s) {
              ForEach(items.filter { $0.id != .apply }) { button($0, fullWidth: true) }
            }
          }
        }
        VStack(spacing: MailSpacing.s) {
          ForEach(items) { button($0, fullWidth: true) }
        }
      }
    }

    private func button(_ action: Action, fullWidth: Bool) -> some View {
      let height: CGFloat = type.isAccessibilitySize ? (regular ? 52 : 56) : (regular ? 32.2 : 44)
      return Button {
        model.respond(to: review, with: action.id)
      } label: {
        Text(catalog.text(action.key))
          .font(type.isAccessibilitySize ? .system(size: largeLabel) : .subheadline)
          .fontWeight(regular && !action.primary ? .regular : .semibold)
          .lineHeight(
            .multiple(factor: type.isAccessibilitySize ? 28 / 22 : regular ? 18 / 15 : 20 / 15)
          )
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, regular ? (type.isAccessibilitySize ? 18 : 15) : MailSpacing.s)
          .padding(.vertical, type.isAccessibilitySize ? (regular ? 12 : 14) : 6)
          .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
          .foregroundStyle(action.primary ? colors.accentOnFill : colors.primary)
          .background(
            action.primary ? colors.accent : colors.quiet,
            in: .rect(cornerRadius: regular ? 6.9 : 22)
          )
          .touchTarget(height: height)
      }
      .buttonStyle(.plain)
      .disabled(action.disabled)
      .opacity(action.disabled ? 0.35 : 1)
    }
  }
#endif
