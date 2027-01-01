#if os(macOS)
  import SwiftUI

  extension View {
    /// Indents a row for the mark that shows whether it is picked. Nil outside selecting.
    func pickMark(_ chosen: Bool?, colors: MailColors) -> some View {
      padding(.leading, chosen == nil ? 0 : MailSpacing.xxl)
        .overlay(alignment: .leading) {
          if let chosen {
            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
              .symbolRenderingMode(.monochrome)
              .foregroundStyle(chosen ? colors.accent : colors.secondary)
              .font(.system(size: 16)).frame(width: 18).accessibilityHidden(true)
          }
        }
    }
  }

  extension View {
    /// Select at the end of the header of a list that has rows, and Done while selecting. A toolbar
    /// item cannot end at the list's edge, because the reader's column has none.
    func macSelectButton(_ inbox: MacInbox, colors: MailColors) -> some View {
      overlay(alignment: .topTrailing) {
        if inbox.allows(.selectMessages) {
          let selecting = inbox.picked != nil
          Button {
            inbox.run(.selectMessages)
          } label: {
            let title = Text(inbox.catalog.text(selecting ? "selection.done" : "selection.select"))
              .padding(.horizontal, MailSpacing.m).frame(height: 28).contentShape(Capsule())
            if selecting {
              title.fontWeight(.semibold).foregroundStyle(colors.accentOnFill)
                .background(colors.accent, in: Capsule())
            } else {
              title.foregroundStyle(colors.primary).modifier(MacControlGlass())
            }
          }
          .buttonStyle(.plain).font(.body).fixedSize().padding(.top, 18).padding(.trailing, 14)
          .ignoresSafeArea()
        }
      }
    }

    /// Keeps a long list title clear of Select.
    func macListTitle(_ inbox: MacInbox?) -> some View {
      lineLimit(1).frame(maxWidth: inbox?.sidebarShown == false ? 130 : 230, alignment: .leading)
    }
  }

  /// How many rows are picked, in place of the list's own subtitle.
  struct MacSelectionStatus: View {
    let inbox: MacInbox
    let picked: (count: Int, total: Int)

    var body: some View {
      let catalog = inbox.catalog
      let more = picked.count < picked.total
      HStack(spacing: 0) {
        Text(
          catalog.text(
            more ? "selection.status_more" : "selection.status",
            values: [
              "selected": picked.count.formatted(.number.locale(catalog.locale)),
              "total": picked.total.formatted(.number.locale(catalog.locale)),
            ]))
        if more {
          Button(catalog.text("selection.selectAll")) { inbox.run(.selectAll) }
            .buttonStyle(.plain)
        }
      }
    }
  }

  /// Takes the reader's place while selecting.
  struct MacSelectedPane<Actions: View>: View {
    let title: String
    let detail: String
    var status: String?
    /// What VoiceOver says that the selection can do.
    let offers: [String]
    let catalog: InterfaceCatalog
    let colors: MailColors
    @ViewBuilder let actions: Actions
    @Environment(\.controlActiveState) private var active

    var body: some View {
      VStack(spacing: 10) {
        Image(systemName: "tray.2").font(.system(size: 25)).foregroundStyle(colors.secondary)
          .frame(width: 72, height: 72)
          .background(colors.quiet, in: .rect(cornerRadius: MailRadius.window))
          .accessibilityHidden(true)
        Text(title).font(.title2).foregroundStyle(colors.primary)
          .accessibilityAddTraits(.isHeader)
        Text(detail).foregroundStyle(colors.secondary).lineLimit(2)
        if let status { Text(status).foregroundStyle(colors.secondary).lineLimit(2) }
        Group(subviews: actions) { actions in
          if !actions.isEmpty {
            ViewThatFits(in: .horizontal) {
              HStack(spacing: MailSpacing.s) { actions }
              VStack(spacing: MailSpacing.s) { actions }
            }
            .padding(.top, MailSpacing.m)
          }
        }
        Text(catalog.text("selection.hint")).font(.subheadline).foregroundStyle(colors.secondary)
      }
      .multilineTextAlignment(.center).padding(.horizontal, MailSpacing.xxl)
      // The frames center the pane in the space above the Search bar.
      .padding(.bottom, 40)
      // Without its own minimum size, the pane cannot fight a small window's split view over the
      // reader's width, which AppKit ends with a crash.
      .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
      .background(colors.content)
      .ignoresSafeArea()
      .onChange(of: spoken, initial: true) {
        if active == .key { AccessibilityNotification.Announcement(spoken).post() }
      }
    }

    private var spoken: String {
      var key = "selection.announcement"
      var values = ["selection": title, "detail": detail]
      if let status {
        key += "_status"
        values["status"] = status
      }
      if !offers.isEmpty {
        key += "_actions"
        values["actions"] = catalog.list(offers)
      }
      return catalog.text(key, values: values)
    }
  }

  /// A button of the pane, no narrower than the frames draw it.
  struct MacPaneButton: View {
    let inbox: MacInbox
    let command: MacInbox.Command
    let title: String
    var symbol: String?
    let width: CGFloat

    var body: some View {
      Button {
        inbox.run(command)
      } label: {
        HStack(spacing: 6) {
          if let symbol {
            // The frames fit each symbol in a box of its own size.
            Image(systemName: symbol).font(.system(size: command == .pin ? 8.5 : 11))
              .frame(width: command == .pin ? 10 : 14).accessibilityHidden(true)
          }
          Text(title)
        }
        .frame(
          minWidth: width - 2 * MailSpacing.m, alignment: symbol == nil ? .center : .leading)
      }
      .buttonStyle(MacFilledStyle(tone: command == .deleteSelected ? .destructive : .secondary))
      .disabled(!inbox.allows(command))
    }
  }

  extension InterfaceCatalog {
    fileprivate func list(_ names: [String]) -> String {
      names.formatted(.list(type: .and, width: .narrow).locale(locale))
    }
  }

  extension MacInbox {
    var readLabel: String {
      catalog.text(hasUnread ? "message.markRead" : "message.markUnread")
    }
    var pinLabel: String { catalog.text(pinned ? "contextMenu.unpin" : "contextMenu.pin") }

    /// The names of what every picked message takes, in the toolbar's order and then the pane's.
    var selectionOffers: [String] {
      let offers: [(MacInbox.Command, String)] = [
        (.archive, catalog.text("contextMenu.archive")),
        (.delete, catalog.text("native.delete")),
        (.toggleRead, readLabel), (.pin, pinLabel),
      ]
      return offers.filter { allows($0.0) }.map(\.1)
    }
  }

  extension Outgoing {
    /// The name of an action on the picked messages. One that asks first ends in an ellipsis.
    func label(_ action: Action) -> String {
      if folder == .drafts {
        return catalog.text("drafts.selected.deleteAsk", count: chosenDrafts.count)
      }
      let key =
        switch action {
        case .edit where editsOne: asks(.edit) ? "outbox.selected.editAsk" : "outbox.editDraft"
        case .edit: asks(.edit) ? "outbox.selected.moveAsk" : "outbox.selected.move"
        case .retry: asks(.retry) ? "outbox.selected.retryAsk" : "outbox.tryAgain"
        case .delete: "outbox.selected.deleteAsk"
        }
      return catalog.text(key)
    }

    var selectionOffers: [String] { [.edit, .retry, .delete].filter(offers).map(label) }
  }

  /// What the messages picked in a mailbox's list can do together. The toolbar has the removals.
  struct MacSelectedMessages: View {
    let inbox: MacInbox
    let model: InboxModel
    let colors: MailColors

    var body: some View {
      let catalog = inbox.catalog
      let chosen = model.chosen
      let senders = chosen.reduce(into: [String]()) { names, row in
        if !names.contains(row.message.sender) { names.append(row.message.sender) }
      }
      MacSelectedPane(
        title: chosen.isEmpty
          ? catalog.text("selection.selectMessages")
          : catalog.text("selection.selected", count: chosen.count),
        detail: chosen.isEmpty ? catalog.text("selection.clickHint") : catalog.list(senders),
        offers: inbox.selectionOffers, catalog: catalog, colors: colors
      ) {
        if !chosen.isEmpty {
          let unread = inbox.hasUnread, pinned = inbox.pinned
          MacPaneButton(
            inbox: inbox, command: .toggleRead,
            title: inbox.readLabel,
            symbol: unread ? "envelope.open" : "envelope.badge", width: 130)
          MacPaneButton(
            inbox: inbox, command: .pin,
            title: inbox.pinLabel,
            symbol: pinned ? "pin.slash" : "pin", width: 130)
        }
      }
    }
  }

  /// What the picked Drafts or Outbox messages can do together.
  struct MacSelectedOutgoing: View {
    let inbox: MacInbox
    let model: Outgoing
    let colors: MailColors

    var body: some View {
      let catalog = model.catalog
      let drafts = model.folder == .drafts
      let chosen = drafts ? model.chosenDrafts : model.chosenEntries.map(\.draft)
      let title =
        if chosen.isEmpty {
          catalog.text(drafts ? "drafts.selected.start" : "selection.selectMessages")
        } else {
          catalog.text(drafts ? "drafts.selected.title" : "selection.selected", count: chosen.count)
        }
      let detail =
        chosen.isEmpty
        ? catalog.text(drafts ? "drafts.selected.click" : "selection.clickHint")
        : catalog.list(chosen.map(model.recipients))
      MacSelectedPane(
        title: title, detail: detail, status: chosen.isEmpty ? nil : model.selectedDetail,
        offers: model.selectionOffers, catalog: catalog, colors: colors
      ) {
        if model.takes(.edit) {
          MacPaneButton(
            inbox: inbox, command: .moveToDrafts, title: model.label(.edit),
            width: model.editsOne ? 108 : 138)
        }
        if model.takes(.retry) {
          MacPaneButton(
            inbox: inbox, command: .sendAgain, title: model.label(.retry), width: 108)
        }
        if model.takes(.delete) {
          MacPaneButton(
            inbox: inbox, command: .deleteSelected, title: model.label(.delete),
            width: drafts ? 130 : 108)
        }
      }
    }
  }
#endif
