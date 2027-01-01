#if os(macOS)
  import AppKit
  import MailDomain
  import MailEngine
  import SwiftUI

  extension Outgoing {
    private func item(
      _ target: Folder, _ label: String, _ symbol: String, _ count: Int, colors: MailColors
    )
      -> some View
    {
      Button {
        self.folder = target
      } label: {
        HStack {
          Label {
            Text(self.catalog.text(label)).fontWeight(folder == target ? .semibold : .regular)
          } icon: {
            Image(systemName: symbol).frame(width: 16).foregroundStyle(colors.ink)
              .accessibilityHidden(true)
          }.labelIconToTitleSpacing(8)
          Spacer()
          if count > 0 {
            Text(count, format: .number).foregroundStyle(
              target == .drafts ? colors.warning : colors.secondary)
          }
        }.padding(.horizontal, 8).frame(minHeight: 28).contentShape(Rectangle())
          .background(
            folder == target ? colors.selection : .clear,
            in: RoundedRectangle(cornerRadius: 6))
      }.buttonStyle(.plain).accessibilityAddTraits(folder == target ? .isSelected : [])
    }

    func sidebar(colors: MailColors) -> some View {
      item(.drafts, "drafts.heading", "doc", draftBadge, colors: colors)
        .task(id: nextReminder) {
          guard let nextReminder = self.nextReminder else { return }
          do {
            try await Task.sleep(for: .seconds(max(0, nextReminder.timeIntervalSinceNow)))
          } catch { return }
          await self.reload()
        }
    }

    /// Follows Sent while the Profile has a message in it, or while that is unknown.
    @ViewBuilder func outboxRow(colors: MailColors) -> some View {
      if offersOutbox {
        // The list's own subtitle counts the messages while it shows.
        item(
          .outbox, "outbox.heading", "tray.and.arrow.up", folder == .outbox ? 0 : entries.count,
          colors: colors)
      }
    }

    func list(in inbox: MacInbox, colors: MailColors) -> some View {
      MacOutgoingList(inbox: inbox, model: self, colors: colors)
    }

    @ViewBuilder public func refusal(colors: MailColors) -> some View {
      if let refused, let refusedText, folder == .outbox {
        HStack(spacing: 28) {
          Label(
            refusedText, systemImage: "exclamationmark.triangle.fill"
          ).labelIconToTitleSpacing(13).font(.title3).lineLimit(1)
          Button(catalog.text("outbox.tryAgain")) {
            Task { await self.again(refused.action, on: refused.entry) }
          }
          .buttonStyle(.plain).font(.title2).fixedSize()
          .foregroundStyle(colors.scheme == .light ? colors.ink : colors.primary)
        }
        .fontWeight(.semibold).foregroundStyle(colors.primary)
        .padding(.leading, 17).padding(.trailing, 20).frame(minHeight: 48)
        .modifier(MacControlGlass()).padding(.horizontal, 16)
      } else if let partialText {
        Label(partialText, systemImage: "exclamationmark.triangle.fill")
          .labelIconToTitleSpacing(13).font(.title3.weight(.semibold)).lineLimit(1)
          .foregroundStyle(colors.primary)
          .padding(.leading, 17).padding(.trailing, 20).frame(minHeight: 48)
          .modifier(MacControlGlass()).padding(.horizontal, 16)
          .task(id: partial) {
            let shown = self.partial
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self.hideToast(shown)
          }
      }
    }

    @ViewBuilder func detail(in inbox: MacInbox, colors: MailColors) -> some View {
      if selecting != nil {
        MacSelectedOutgoing(inbox: inbox, model: self, colors: colors)
      } else if folder == .drafts, let draft = selectedDraft {
        MacOutgoingReader(model: self, draft: draft, entry: nil, colors: colors).id(draft.id)
      } else if folder == .outbox, let entry = selectedEntry {
        MacOutgoingReader(model: self, draft: entry.draft, entry: entry, colors: colors)
          .id(entry.id)
      } else {
        MacNoThread(colors: colors, catalog: catalog)
      }
    }
  }

  private struct MacOutgoingList: View {
    let inbox: MacInbox
    let model: Outgoing
    let colors: MailColors
    @FocusState private var focused: Bool
    private var catalog: InterfaceCatalog { model.catalog }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Group {
          if let picked = inbox.picked {
            MacSelectionStatus(inbox: inbox, picked: picked)
          } else {
            Text(model.summary)
          }
        }
        .font(.subheadline).foregroundStyle(colors.secondary)
        .padding(.horizontal, 14).padding(.bottom, 9)
        if model.failed {
          Text(
            catalog.text(model.folder == .drafts ? "drafts.listFailed" : "outbox.listFailed")
          ).padding()
          Button(catalog.text("outbox.tryAgain")) { Task { await model.reload() } }.padding()
        } else if model.folder == .drafts && model.drafts.isEmpty {
          ContentUnavailableView(
            catalog.text("drafts.empty"), systemImage: "doc",
            description: Text(catalog.text("drafts.emptyDetail")))
        } else {
          rows
        }
        Spacer(minLength: 0)
      }
      .background(colors.content.ignoresSafeArea())
      .macSelectButton(inbox, colors: colors)
      .navigationSplitViewColumnWidth(340)
      .toolbar {
        ToolbarItem(placement: .navigation) {
          Text(catalog.text(model.folder == .drafts ? "drafts.heading" : "outbox.heading"))
            .font(.title3.weight(.semibold)).padding(.leading, 9).padding(.top, 10)
        }.sharedBackgroundVisibility(.hidden)
      }
    }

    private var rows: some View {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 0) {
            if model.folder == .drafts {
              let groups = model.groups
              if model.notificationsOff && !model.reminders.isEmpty { notificationsOff }
              if !groups.attention.isEmpty {
                heading("drafts.needsAttention", first: true)
                ForEach(groups.attention, id: \.id) { row($0) }
                if !groups.others.isEmpty { heading("drafts.heading", first: false) }
              }
              ForEach(groups.others, id: \.id) { row($0) }
            } else {
              ForEach(model.entries, id: \.id) { entry in
                if entry.editable {
                  row(entry.draft, entry: entry)
                } else {
                  // It cannot be picked, but stays in line with the rows that can.
                  OutboxResponseRow(model: model, entry: entry, compact: false)
                    .padding(.leading, model.selecting == nil ? 0 : MailSpacing.xxl)
                }
              }
            }
          }.padding(.horizontal, 6)
        }
        .focusable().focusEffectDisabled().focused($focused)
        // The scroll view takes the arrows before a move command would see them.
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
          // Shift with an arrow is the window's Extend Selection.
          guard !press.modifiers.contains(.shift), model.selecting == nil,
            let id = adjacent(press.key)
          else { return .ignored }
          model.selection = id
          proxy.scrollTo(id)
          return .handled
        }
        .onKeyPress(.return) {
          guard model.folder == .drafts, let draft = model.selectedDraft else { return .ignored }
          model.open(draft)
          return .handled
        }
        .onChange(of: model.selecting?.last) { _, last in if let last { proxy.scrollTo(last) } }
      }
      // A sent Draft keeps its ID, so the lists must not share rows.
      .id(model.folder)
    }

    private func adjacent(_ arrow: KeyEquivalent) -> Draft.ID? {
      let ids = model.listed
      let index = ids.firstIndex { $0 == model.selection }
      return arrow == .downArrow
        ? index.map { ids[min($0 + 1, ids.count - 1)] } ?? ids.first
        : index.map { ids[max($0 - 1, 0)] } ?? ids.last
    }

    private func heading(_ key: String, first: Bool) -> some View {
      HStack(spacing: 10) {
        colors.rule.frame(height: 1)
        Text(catalog.text(key)).fixedSize().accessibilityAddTraits(.isHeader)
        colors.rule.frame(height: 1)
      }
      .font(.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
      .frame(minHeight: 32).padding(.horizontal, 10)
      .padding(.leading, model.selecting == nil ? 0 : MailSpacing.xxl)
      .padding(.top, first && !model.notificationsOff ? 0 : 4)
    }

    private var notificationsOff: some View {
      VStack(alignment: .leading, spacing: 4) {
        VStack(alignment: .leading, spacing: 2) {
          Text(catalog.text("drafts.notificationsOff.title")).fontWeight(.medium)
            .foregroundStyle(colors.primary)
          Text(catalog.text("drafts.notificationsOff.detail")).foregroundStyle(colors.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Button(action: model.openNotificationSettings) {
          Text(catalog.text("drafts.notificationsOff.open")).fontWeight(.semibold)
            .foregroundStyle(colors.primary).padding(.horizontal, 12).frame(height: 28)
            .background(colors.track, in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding([.horizontal, .top], 12).padding(.bottom, 11)
      .background(colors.quiet, in: .rect(cornerRadius: 10))
    }

    private func row(_ draft: Draft, entry: OutboxEntry? = nil) -> some View {
      let chosen = model.selecting.map { $0.chosen.contains(draft.id) }
      // The mark is part of the button, but not of the row's fill.
      let indent = chosen == nil ? 0 : MailSpacing.xxl
      let selected = model.selection == draft.id
      let secondary = selected ? colors.accentOnFill : colors.secondary
      let reminder = entry == nil ? model.reminders[draft.id] : nil
      return HStack(spacing: 8) {
        Button {
          focused = true
          if chosen != nil {
            return model.toggle(
              draft.id, extending: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
          }
          model.selection = draft.id
          if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount == 2,
            entry == nil
          {
            model.open(draft)
          }
        } label: {
          HStack(alignment: .top, spacing: 6) {
            // Marks a Draft with a reminder, as the frames do.
            Circle().fill(selected ? colors.accentOnFill : colors.unread)
              .frame(width: 8, height: 8).padding(.top, 4).opacity(reminder == nil ? 0 : 1)
            VStack(alignment: .leading, spacing: 1) {
              HStack {
                Text(
                  entry == nil
                    ? model.recipients(draft)
                    : catalog.text("message.to", values: ["recipients": model.recipients(draft)])
                ).fontWeight(reminder == nil ? .regular : .semibold)
                Spacer()
                HStack(spacing: 5) {
                  if entry != nil, draft.attachments?.isEmpty == false {
                    Image(systemName: "paperclip").font(.system(size: 9))
                      .accessibilityLabel(catalog.text("inbox.attachment"))
                  }
                  Text(entry.map(model.mark) ?? model.edited(draft)).font(.subheadline)
                }.foregroundStyle(secondary)
              }
              Text(model.title(draft))
              preview(draft, entry, reminder).foregroundStyle(secondary)
            }
          }
          .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
          .padding(.leading, 8).frame(minHeight: 67, alignment: .top)
          .pickMark(chosen, colors: colors).contentShape(Rectangle())
          .foregroundStyle(selected ? colors.accentOnFill : colors.primary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected || chosen == true ? .isSelected : [])
        .accessibilityActions {
          if entry == nil, chosen == nil {
            Button(catalog.text("outbox.editDraft")) { model.open(draft) }
          }
        }
        if let entry, entry.state == .waiting, !model.actions(entry).isEmpty {
          Button(catalog.text("outbox.undo")) { Task { await model.perform(.edit, on: entry) } }
            .buttonStyle(OutboxButtonStyle(colors: colors, selected: selected))
            .disabled(model.working.contains(entry.id))
        }
      }
      .padding(.trailing, 12)
      .background {
        RoundedRectangle(cornerRadius: 7)
          .fill(selected ? colors.accent : chosen == true ? colors.selection : .clear)
          .padding(.leading, indent)
      }
      // Neighboring picked rows touch, as the frames draw them.
      .padding(.bottom, chosen == true ? 0 : 1)
      .overlay(alignment: .bottom) {
        if !selected && chosen != true {
          colors.rule.frame(height: 1).padding(.leading, indent)
        }
      }
    }

    @ViewBuilder private func preview(
      _ draft: Draft, _ entry: OutboxEntry?, _ reminder: DraftReminder?
    ) -> some View {
      if let entry {
        Text(model.status(entry))
      } else if let reminder {
        HStack(spacing: 4) {
          Image(systemName: "alarm").accessibilityHidden(true)
          Text(model.line(reminder))
        }
      } else {
        Text(draft.body.map(Outgoing.text).joined(separator: " ").replacing("\n", with: " "))
      }
    }
  }

  private struct MacOutgoingReader: View {
    let model: Outgoing
    let draft: Draft
    let entry: OutboxEntry?
    let colors: MailColors
    private var catalog: InterfaceCatalog { model.catalog }

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Text(model.title(draft)).font(.system(size: 20, weight: .bold))
            .padding(.bottom, entry == nil ? 12 : 16)
            .accessibilityAddTraits(.isHeader)
          HStack(alignment: .top, spacing: 10) {
            let to = ["recipients": model.recipients(draft)]
            VStack(alignment: .leading, spacing: 2) {
              if entry == nil {
                Text(catalog.text("message.summaryTo", values: to)).fontWeight(.semibold)
              } else {
                Text(draft.from).fontWeight(.semibold)
                Text(catalog.text("message.to", values: to)).font(.subheadline)
                  .foregroundStyle(colors.secondary)
              }
            }
            Spacer(minLength: 0)
            if let time = entry.map(model.tried) ?? model.editedLine(draft) {
              Text(time).font(.subheadline).foregroundStyle(colors.secondary).fixedSize()
            }
          }
          colors.rule.frame(height: 1).padding(.top, entry == nil ? 14 : 13)
            .padding(.bottom, entry == nil ? 12 : 16)
          if let entry { notice(entry) }
          if entry == nil {
            // A Draft has no text to select here, because a click on it starts editing.
            Button {
              model.open(draft)
            } label: {
              // A Draft without text still needs somewhere to click.
              VStack(alignment: .leading, spacing: 18) {
                ForEach(paragraphs, id: \.self) {
                  FilledText(text: $0.text, color: colors.primary)
                }
              }
              .frame(maxWidth: .infinity, minHeight: 22, alignment: .topLeading)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain).pointerStyle(.horizontalText)
            .accessibilityHint(catalog.text("outbox.editDraft"))
            .accessibilityLabel(
              paragraphs.isEmpty
                ? catalog.text("drafts.body") : paragraphs.map(\.text).joined(separator: "\n"))
          } else {
            text.textSelection(.enabled)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 40).padding(.top, 21).padding(.bottom, 40)
      }
      .foregroundStyle(colors.primary)
    }

    private var paragraphs: [Outgoing.Paragraph] { Outgoing.paragraphs(draft.body) }

    private var text: some View {
      VStack(alignment: .leading, spacing: 18) {
        ForEach(paragraphs, id: \.self) { Text($0.text) }
      }.font(.title3).lineSpacing(4).multilineTextAlignment(.leading)
    }

    /// Why a message has not left, and what the person can do about it.
    @ViewBuilder private func notice(_ entry: OutboxEntry) -> some View {
      if [.failed, .unknown, .queued].contains(entry.state) {
        let waits = entry.state == .queued
        let actions = model.actions(entry)
        HStack(alignment: .top, spacing: 10) {
          Image(systemName: waits ? "clock" : "exclamationmark.triangle.fill")
            .foregroundStyle(waits ? colors.secondary : colors.warning)
            .frame(width: 15, height: 16).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            if !waits {
              Text(
                catalog.text(
                  entry.state == .failed ? "outbox.notSent" : "outbox.notice.unknown")
              ).fontWeight(.semibold)
            }
            Text(model.status(entry)).foregroundStyle(colors.secondary)
              .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if !actions.isEmpty {
              HStack(spacing: 8) {
                button("outbox.editDraft", .edit, entry, waits ? .secondary : .primary)
                if actions.contains(.retry) {
                  button("outbox.tryAgain", .retry, entry, .secondary)
                }
                if actions.contains(.delete) {
                  button("outbox.delete", .delete, entry, .destructive)
                }
              }
              .padding(.top, 6).disabled(model.working.contains(entry.id))
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(colors.quiet, in: .rect(cornerRadius: 10)).padding(.bottom, 16)
      }
    }

    private func button(
      _ label: String, _ action: Outgoing.Action, _ entry: OutboxEntry,
      _ tone: MacFilledStyle.Tone
    ) -> some View {
      Button(catalog.text(label)) { Task { await model.perform(action, on: entry) } }
        .buttonStyle(MacFilledStyle(tone: tone))
    }
  }

  /// Fills each line as the frames do. `Text` moves a word down rather than leave one alone.
  struct FilledText: NSViewRepresentable {
    let text: String
    let color: Color
    var font = NSFont.preferredFont(forTextStyle: .title3)
    var spacing: CGFloat = 4
    /// Zero keeps the font's own.
    var lineHeight: CGFloat = 0

    final class Canvas: NSView {
      var text = NSAttributedString() { didSet { needsDisplay = true } }
      override var isFlipped: Bool { true }
      // The button around the text takes the click.
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      override func draw(_ dirtyRect: NSRect) {
        text.draw(with: bounds, options: .usesLineFragmentOrigin)
      }
    }

    func makeNSView(context: Context) -> Canvas { Canvas() }

    func updateNSView(_ view: Canvas, context: Context) {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakStrategy = []
      paragraph.lineSpacing = spacing
      paragraph.maximumLineHeight = lineHeight
      view.text = NSAttributedString(
        string: text,
        attributes: [
          .font: font, .foregroundColor: NSColor(color),
          .paragraphStyle: paragraph,
        ])
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Canvas, context: Context) -> CGSize? {
      // A bounding rectangle takes a width of 0 as no limit.
      let width = max(proposal.width ?? .greatestFiniteMagnitude, 1)
      let size = nsView.text.boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: .usesLineFragmentOrigin
      ).size
      return CGSize(width: min(size.width.rounded(.up), width), height: size.height.rounded(.up))
    }
  }

  /// A native bezel follows the window, so it has no visible edge on a selected row in Light.
  private struct OutboxButtonStyle: ButtonStyle {
    let colors: MailColors
    let selected: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      configuration.label.lineLimit(1).fixedSize()
        .foregroundStyle(selected ? colors.accentOnFill : colors.primary)
        .padding(.horizontal, 12).padding(.vertical, 4).frame(minHeight: 24)
        .background(selected ? colors.selectedQuiet : colors.quiet, in: .rect(cornerRadius: 6))
        .contentShape(.rect(cornerRadius: 6))
        .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.6 : 1)
    }
  }
#endif
