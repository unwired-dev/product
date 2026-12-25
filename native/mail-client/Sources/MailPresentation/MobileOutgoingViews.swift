#if os(iOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  /// The Outbox in place of the message list. iPhone's rows say everything and carry their
  /// actions. iPad's open in the reader, as on the Mac.
  struct MobileOutbox: View {
    let model: Outgoing
    let compact: Bool
    /// The room the list leaves to end above iPhone's search bar.
    let end: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type

    private var catalog: InterfaceCatalog { model.catalog }
    private var colors: MailColors { MailColors(scheme: scheme) }
    private var scale: CGFloat { compact ? 1 : MailScale.ipadList }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        if !compact {
          VStack(alignment: .leading, spacing: 1) {
            Text(catalog.text("outbox.heading")).font(MailType.ipadList.title3Emphasized)
              .frame(minHeight: 23).padding(.top, 7).accessibilityAddTraits(.isHeader)
            Text(model.summary).font(MailType.ipadList.subheadline)
              .foregroundStyle(colors.secondary)
          }
          .padding(.horizontal, 14 * scale).padding(.bottom, 11)
        }
        if model.failed {
          ContentUnavailableView {
            Label(catalog.text("outbox.heading"), systemImage: "exclamationmark.triangle")
          } description: {
            Text(catalog.text("outbox.listFailed"))
          } actions: {
            Button(catalog.text("outbox.tryAgain")) { Task { await model.reload() } }
          }
        } else {
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(model.entries, id: \.id) { entry in
                if compact { phoneRow(entry) } else { padRow(entry) }
              }
            }
            .padding(.horizontal, compact ? MailSpacing.l : 6 * scale)
            .padding(.top, compact ? MailSpacing.xl : 0)
          }
          .contentMargins(.bottom, end, for: .scrollContent)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .foregroundStyle(colors.primary)
      .background(colors.content.ignoresSafeArea())
    }

    private func recipients(_ entry: OutboxEntry) -> String {
      catalog.text("message.to", values: ["recipients": model.recipients(entry.draft)])
    }

    private func spoken(_ entry: OutboxEntry) -> String {
      catalog.text(
        "outbox.rowLabel",
        values: [
          "subject": model.title(entry.draft), "recipients": recipients(entry),
          "status": model.status(entry),
        ])
    }

    private func button(
      _ label: String, _ action: Outgoing.Action, _ entry: OutboxEntry, selected: Bool = false
    ) -> some View {
      Button(catalog.text(label)) { Task { await model.perform(action, on: entry) } }
        .buttonStyle(
          OutboxCapsule(
            height: compact ? 44 : 32, inset: compact ? MailSpacing.l : MailSpacing.m * scale,
            ink: selected ? colors.accentOnFill : colors.primary,
            fill: selected ? colors.selectedQuiet : colors.quiet)
        )
        .font(.subheadline.weight(.semibold))
        .disabled(model.working.contains(entry.id))
    }

    private func phoneRow(_ entry: OutboxEntry) -> some View {
      let actions = model.actions(entry)
      let heading =
        type.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        : AnyLayout(HStackLayout(spacing: MailSpacing.s))
      let (symbol, tint) =
        switch entry.state {
        case .failed: ("exclamationmark.triangle.fill", colors.destructive)
        case .unknown: ("info.circle", colors.warning)
        case .waiting, .queued, .sending, .filing: ("clock", colors.secondary)
        }
      return VStack(alignment: .leading, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          heading {
            Text(recipients(entry)).font(.headline).lineHeight(.multiple(factor: 22 / 17))
              .lineLimit(type.isAccessibilitySize ? nil : 1)
              .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
              Image(systemName: symbol).font(.caption2).foregroundStyle(tint).frame(minWidth: 16)
              Text(model.mark(entry))
                .foregroundStyle(entry.state == .failed ? tint : colors.secondary)
            }
            .fixedSize()
          }
          .frame(minHeight: 22)
          Text(model.title(entry.draft)).lineLimit(type.isAccessibilitySize ? nil : 1)
          Text(model.status(entry)).foregroundStyle(colors.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(spoken(entry))
        if !actions.isEmpty {
          FlowLayout(spacing: MailSpacing.s, lineSpacing: MailSpacing.s) {
            button(entry.state == .waiting ? "outbox.undo" : "outbox.edit", .edit, entry)
            if actions.contains(.retry) { button("outbox.tryAgain", .retry, entry) }
            if actions.contains(.delete) { button("outbox.delete", .delete, entry) }
          }
        }
      }
      .font(.subheadline).lineHeight(.multiple(factor: 20 / 15))
      .padding(.leading, 18).padding(.top, 18).padding(.bottom, MailSpacing.m + 1)
      .overlay(alignment: .bottom) { colors.rule.frame(height: 1) }
    }

    private func padRow(_ entry: OutboxEntry) -> some View {
      let selected = model.selection == entry.id
      let secondary = selected ? colors.accentOnFill : colors.secondary
      return HStack(spacing: MailSpacing.s) {
        Button {
          model.selection = entry.id
        } label: {
          VStack(alignment: .leading, spacing: 2 * scale) {
            HStack {
              Text(recipients(entry))
              Spacer(minLength: 0)
              HStack(spacing: 5) {
                if entry.draft.attachments?.isEmpty == false {
                  Image(systemName: "paperclip").font(.caption2).accessibilityHidden(true)
                }
                Text(model.mark(entry)).font(MailType.ipadList.subheadline)
              }
              .foregroundStyle(secondary).layoutPriority(1)
            }
            Text(model.title(entry.draft))
            Text(model.status(entry)).foregroundStyle(secondary)
          }
          .lineLimit(type.isAccessibilitySize ? nil : 1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(spoken(entry))
        .accessibilityAddTraits(selected ? .isSelected : [])
        if entry.state == .waiting, !model.actions(entry).isEmpty {
          button("outbox.undo", .edit, entry, selected: selected)
        }
      }
      .font(MailType.ipadList.body)
      .foregroundStyle(selected ? colors.accentOnFill : colors.primary)
      // The message list's unread dot leaves this much before its text.
      .padding(.leading, 2 * MailSpacing.s * scale + 6).padding(.trailing, MailSpacing.m * scale)
      .padding(.vertical, 7 * scale).frame(minHeight: 68 * scale)
      .background(
        selected ? colors.accent : .clear, in: .rect(cornerRadius: MailRadius.row * scale)
      )
      .padding(.bottom, 1)
      .overlay(alignment: .bottom) { if !selected { colors.rule.frame(height: 1) } }
    }
  }

  /// iPad's reader of an outgoing message, headed by why it has not left.
  struct MobileOutboxReader: View {
    let model: Outgoing
    let entry: OutboxEntry
    let narrow: Bool
    @ScaledMetric private var subjectSize: CGFloat = 23
    @Environment(\.colorScheme) private var scheme

    private var catalog: InterfaceCatalog { model.catalog }
    private var colors: MailColors { MailColors(scheme: scheme) }

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Text(model.title(entry.draft)).font(.system(size: subjectSize, weight: .bold))
            .accessibilityAddTraits(.isHeader)
          HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
              Text(entry.draft.from).font(.subheadline.weight(.semibold))
              Text(
                catalog.text("message.to", values: ["recipients": model.recipients(entry.draft)])
              ).foregroundStyle(colors.secondary)
            }
            Spacer(minLength: 0)
            if let tried = model.tried(entry) {
              Text(tried).foregroundStyle(colors.secondary).fixedSize()
            }
          }
          .font(.footnote).padding(.top, 20).padding(.bottom, 15)
          colors.rule.frame(height: 1).padding(.bottom, 18)
          if [.failed, .unknown, .queued].contains(entry.state) { notice }
          VStack(alignment: .leading, spacing: 20) {
            ForEach(Outgoing.paragraphs(entry.draft.body), id: \.self) { Text($0.text) }
          }
          .font(.body).lineSpacing(4).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, narrow ? 23 : 46).padding(.top, 28).padding(.bottom, 80)
      }
      .foregroundStyle(colors.primary)
      .background(colors.content.ignoresSafeArea())
    }

    private var notice: some View {
      let waits = entry.state == .queued
      let actions = model.actions(entry)
      return VStack(alignment: .leading, spacing: 3) {
        if !waits {
          Label {
            Text(catalog.text(entry.state == .failed ? "outbox.notSent" : "outbox.notice.unknown"))
              .fontWeight(.medium)
          } icon: {
            Image(systemName: "exclamationmark.triangle.fill").imageScale(.small)
              .foregroundStyle(colors.warning)
          }
          .labelReservedIconWidth(15).labelIconToTitleSpacing(6)
        }
        Text(model.status(entry)).foregroundStyle(colors.secondary)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        if !actions.isEmpty {
          FlowLayout(spacing: 9, lineSpacing: MailSpacing.m) {
            button("outbox.editDraft", .edit)
            if actions.contains(.retry) { button("outbox.tryAgain", .retry) }
            if actions.contains(.delete) { button("outbox.delete", .delete) }
          }
          .padding(.top, 3).disabled(model.working.contains(entry.id))
        }
      }
      .font(.subheadline)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(13.8)
      .background(colors.quiet, in: .rect(cornerRadius: 11.5))
      .padding(.bottom, 20)
    }

    private func button(_ label: String, _ action: Outgoing.Action) -> some View {
      Button(catalog.text(label)) { Task { await model.perform(action, on: entry) } }
        .buttonStyle(
          OutboxCapsule(height: 32, inset: 13.8, ink: colors.primary, fill: colors.track)
        )
        .fontWeight(.semibold)
    }
  }

  /// Says that storage refused an Outbox action, which leaves the message where it was.
  struct OutboxRefusal: View {
    let model: Outgoing?
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let shown = model?.refused?.entry.id
      let layout =
        type.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: MailSpacing.s))
        : AnyLayout(HStackLayout(spacing: 26))
      ZStack {
        if let model, let refused = model.refused {
          layout {
            // A Label would keep the symbol on the first of iPhone's two lines.
            HStack(spacing: 10) {
              Image(systemName: "exclamationmark.triangle.fill").frame(minWidth: 22)
                .accessibilityHidden(true)
              Text(text(refused, model))
            }
            .font(.subheadline).foregroundStyle(colors.primary)
            .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
            Button(model.catalog.text("outbox.tryAgain")) {
              Task { await model.perform(refused.action, on: refused.entry) }
            }
            .foregroundStyle(scheme == .light ? colors.ink : colors.primary).fixedSize()
          }
          .fontWeight(.semibold)
          .padding(.leading, MailSpacing.l).padding(.trailing, MailSpacing.xl)
          .padding(.vertical, MailSpacing.s)
          .frame(minHeight: compact ? 64 : 48)
          // Untinted glass is lighter than the search bar in Dark, where the frames draw them alike.
          .glassEffect(
            .regular.tint(scheme == .dark ? colors.glassTint : nil), in: .rect(cornerRadius: 24)
          )
          .padding(.horizontal, MailSpacing.l).padding(.bottom, MailSpacing.m)
          .transition(.opacity)
        }
      }
      .animation(.easeOut(duration: shown == nil ? 0.15 : 0.2), value: shown)
      .onChange(of: shown) {
        guard let model, let refused = model.refused else { return }
        var spoken = AttributedString(
          refused.action == .delete
            ? text(refused, model)
            : model.catalog.text(
              compact ? "outbox.refusedShort" : "outbox.refused", values: subject(refused, model)))
        spoken.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(spoken).post()
      }
    }

    private typealias Refused = (entry: OutboxEntry, action: Outgoing.Action)

    private func subject(_ refused: Refused, _ model: Outgoing) -> [String: String] {
      ["subject": model.title(refused.entry.draft)]
    }

    private func text(_ refused: Refused, _ model: Outgoing) -> String {
      let key =
        refused.action == .delete
        ? "outbox.notDeleted" : compact ? "outbox.notReturnedShort" : "outbox.notReturned"
      return model.catalog.text(key, values: subject(refused, model))
    }
  }

  private struct OutboxCapsule: ButtonStyle {
    let height, inset: CGFloat
    let ink, fill: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      configuration.label.foregroundStyle(ink)
        .padding(.horizontal, inset).padding(.vertical, MailSpacing.xs)
        .frame(minHeight: height).background(fill, in: .capsule)
        .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
        .touchTarget(height: height)
    }
  }
#endif
