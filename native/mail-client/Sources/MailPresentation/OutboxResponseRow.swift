import MailDomain
import MailEngine
import SwiftUI

/// An invitation response or unsubscribe request in the Outbox: what it answers, where it stands
/// and its actions. It was never a Draft, so it opens no reader and has no Edit.
struct OutboxResponseRow: View {
  let model: Outgoing
  let entry: OutboxEntry
  let compact: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var type

  private var catalog: InterfaceCatalog { model.catalog }
  private var colors: MailColors { MailColors(scheme: scheme) }
  #if os(iOS)
    private var scale: CGFloat { compact ? 1 : MailScale.ipadList }
    private var font: Font { .subheadline }
    private var height: CGFloat { compact ? 42 : 32 }
  #else
    private let scale: CGFloat = 1
    private let font = Font.body
    private let height: CGFloat = 28
  #endif

  private var symbol: (name: String, tint: Color) {
    if model.refusedUndo(entry) {
      return ("exclamationmark.triangle.fill", colors.warning)
    }
    return switch entry.state {
    case .failed: ("exclamationmark.triangle.fill", colors.destructive)
    case .unknown: ("info.circle", colors.warning)
    case .waiting, .queued, .sending, .filing: ("clock", colors.secondary)
    }
  }

  var body: some View {
    // Undo ends at its deadline, also while nothing in the Outbox changes.
    TimelineView(.explicit([.distantPast, Date(timeIntervalSince1970: entry.sendAt / 1000)])) {
      _ in row
    }
  }

  private var row: some View {
    let actions = model.actions(entry)
    let heading =
      type.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
      : AnyLayout(HStackLayout(spacing: MailSpacing.s))
    return VStack(alignment: .leading, spacing: compact ? 10 : 6 * scale) {
      VStack(alignment: .leading, spacing: 2 * scale) {
        heading {
          Text(model.title(entry)).font(compact ? .headline : font.weight(.semibold))
            .lineLimit(type.isAccessibilitySize ? nil : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
          HStack(spacing: 6) {
            Image(systemName: symbol.name).font(.caption2).foregroundStyle(symbol.tint)
              .frame(minWidth: 16)
            Text(model.answered(entry))
              .foregroundStyle(entry.state == .failed ? colors.destructive : colors.secondary)
          }
          .fixedSize()
        }
        Text(model.purpose(entry))
        Text(model.status(entry)).foregroundStyle(colors.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      #if os(iOS)
        .lineHeight(.multiple(factor: 18 / 15))
      #endif
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        catalog.text(
          "outbox.rowLabel",
          values: [
            "subject": model.title(entry), "recipients": model.purpose(entry),
            "status": model.status(entry),
          ])
      )
      .accessibilityValue(model.answered(entry))
      if !actions.isEmpty {
        FlowLayout(spacing: MailSpacing.s, lineSpacing: MailSpacing.s) {
          ForEach(actions, id: \.self) { action in
            Button(label(action)) { Task { await model.perform(action, on: entry) } }
              .fontWeight(.semibold)
              .buttonStyle(
                OutboxCapsule(
                  height: height, inset: compact ? MailSpacing.l : MailSpacing.m,
                  ink: colors.primary, fill: colors.quiet))
          }
        }
        .disabled(model.busy(entry))
      }
    }
    .font(font).foregroundStyle(colors.primary)
    .padding(.horizontal, compact ? 18 : MailSpacing.m * scale)
    .padding(.top, compact ? 18 : 16 * scale).padding(.bottom, MailSpacing.m)
    .overlay(alignment: .bottom) { colors.rule.frame(height: 1) }
  }

  private func label(_ action: Outgoing.Action) -> String {
    switch action {
    case .undo:
      catalog.text(model.refusedUndo(entry) ? "outbox.tryAgain" : "outbox.undo")
    case .check:
      catalog.text(
        model.busy(entry) ? "outbox.unknown.checking" : "outbox.unknown.check")
    default: catalog.text("outbox.invitation.open")
    }
  }
}

struct OutboxCapsule: ButtonStyle {
  let height, inset: CGFloat
  let ink, fill: Color
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.foregroundStyle(ink)
      .padding(.horizontal, inset).padding(.vertical, MailSpacing.xs)
      .frame(minHeight: height).background(fill, in: .capsule)
      .compositingGroup().opacity(!enabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
      #if os(iOS)
        .touchTarget(height: height)
      #else
        .contentShape(.capsule)
      #endif
  }
}
