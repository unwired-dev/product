import MailEngine
import MailPresentation
import SwiftUI

struct CommandPanel: View {
  @Bindable var host: DesktopWindow
  let height: CGFloat
  @State private var search = ""
  @State private var selected: String?
  @State private var hovered: String?
  @FocusState private var focused: Bool
  @Environment(\.colorScheme) private var scheme
  private var catalog: InterfaceCatalog { UnwiredMac.shared.catalog }
  private var colors: MailColors { MailColors(scheme: scheme) }

  private struct Entry {
    let id, section, title, hint, symbol: String
    var detail: String?
    var disabled = false
    var destructive = false
    var picker = false
    let run: () -> Void
  }

  private static let symbols = [
    "drafts.send": "paperplane", "commands.attach": "paperclip", "commands.copies": "person.2",
    "drafts.discardDraft": "trash", "native.reply": "arrowshape.turn.up.left",
    "native.replyAll": "arrowshape.turn.up.left.2", "native.forward": "arrowshape.turn.up.right",
    "native.archive": "archivebox", "native.delete": "trash", "commands.move": "folder",
    "message.markRead": "envelope.open", "message.markUnread": "envelope.badge",
    "contextMenu.pin": "pin", "contextMenu.unpin": "pin.slash",
    "gmailActions.label.star": "star", "gmailActions.label.unstar": "star.slash",
    "native.zoomIn": "plus.magnifyingglass", "native.zoomOut": "minus.magnifyingglass",
    "native.actualSize": "1.magnifyingglass", "native.newMessage": "square.and.pencil",
    "commands.search": "magnifyingglass", "native.allInboxes": "tray.2", "drafts.heading": "doc",
    "contextMenu.spam": "xmark.bin", "contextMenu.restore": "tray.and.arrow.down",
    "native.settingsTitle": "gearshape", "commands.inbox": "tray",
    "reading.showOriginal": "doc", "snooze.action": "clock", "snooze.end": "tray.and.arrow.down",
  ]

  @State private var stale = false
  @State private var moved = false

  private var entries: [Entry] {
    guard !stale else { return [] }
    var rows = [Entry]()
    func add(
      _ section: String, _ key: String, _ hint: String = "", words: String? = nil,
      disabled: Bool = false, destructive: Bool = false, picker: Bool = false,
      run: @escaping () -> Void
    ) {
      let title = catalog.text(key)
      let keywords = words.map { catalog.text("commands.keywords." + $0) } ?? ""
      guard matches(title + " " + keywords) else { return }
      rows.append(
        Entry(
          id: key, section: section, title: title, hint: hint,
          symbol: Self.symbols[key] ?? "command",
          disabled: disabled,
          destructive: destructive, picker: picker, run: run))
    }

    if let target = host.moveSelection {
      guard let inbox = host.inbox, target == inbox.selectedID else { return [] }
      let address = inbox.receivingAddress ?? ""
      let gmail = inbox.allows(.goToArchive)
      let section =
        gmail
        ? catalog.text(
          "connectionColors.heading",
          values: [
            "provider": catalog.text("inbox.gmail"), "address": address,
          ]) : address
      let current = catalog.text("commands.inbox")
      if gmail, inbox.selectedMessage?.labels.contains("INBOX") == true, matches(current) {
        rows.append(
          Entry(
            id: "currentInbox", section: section, title: current,
            hint: catalog.text("commands.currentFolder"), symbol: "tray", disabled: true
          ) {})
      }
      for folder in inbox.destinations {
        let isInbox = folder.id == "INBOX"
        let title = isInbox ? current : folder.name
        guard matches(title) else { continue }
        rows.append(
          Entry(
            id: "folder:" + folder.id, section: section, title: title,
            hint: "", symbol: isInbox ? "tray" : "folder"
          ) {
            guard host.inbox === inbox else { return }
            inbox.move(folder, selection: target)
          })
      }
      let archive = catalog.text("native.archive")
      if inbox.canMoveToArchive, matches(archive) {
        rows.append(
          Entry(
            id: "moveToArchive", section: section, title: archive, hint: "", symbol: "archivebox"
          ) {
            guard host.inbox === inbox, inbox.selectedID == target, inbox.canMoveToArchive else {
              return
            }
            host.run(.archive)
          })
      }
      // Then each other connection of the Profile that takes a copy, under its own heading.
      for destination in inbox.moveTargets(for: target) {
        let isInbox = destination.folder.uppercased() == "INBOX"
        let title = isInbox ? current : destination.name
        guard matches(title), let heading = inbox.title(of: destination.scope) else { continue }
        rows.append(
          Entry(
            id: "copy:" + destination.scope.connection.id.rawValue + "/" + destination.folder,
            section: heading, title: title, hint: "", symbol: isInbox ? "tray" : "folder"
          ) {
            guard host.inbox === inbox else { return }
            inbox.move(to: destination, selection: target)
          })
      }
      return rows
    }

    if let editor = host.composer {
      let subject = editor.draft.subject
      let section =
        subject.isEmpty
        ? catalog.text("commands.draft")
        : catalog.text("commands.draftWith", values: ["subject": subject])
      func draft(
        _ command: ComposerModel.Command, _ key: String, _ keywords: String, _ hint: String = ""
      ) {
        guard editor.allows(command) else { return }
        add(section, key, hint, words: keywords, destructive: command == .discard) {
          if host.composer === editor { editor.run(command) }
        }
      }
      draft(.send, "drafts.send", "send", "⌘ " + catalog.text("shortcuts.key.return"))
      draft(.attach, "commands.attach", "attach", "⇧⌘A")
      draft(.copies, "commands.copies", "copies")
      draft(.discard, "drafts.discardDraft", "discard")
    }
    guard host.kind != .composer else { return rows }
    let go = catalog.text("commands.navigation")
    if let inbox = host.inbox {
      let message = inbox.selectedMessage
      let target = inbox.selectedID, picked = inbox.selectedIDs
      let section =
        message.map { catalog.text("commands.selectionWith", values: ["subject": $0.subject]) }
        ?? inbox.selectionCount.map { catalog.text("selection.selected", count: $0) }
        ?? catalog.text("commands.selection")
      let reason = catalog.text(
        message == nil && inbox.selectionCount == nil
          ? "commands.selectConversation" : "commands.unavailable")
      func command(
        _ action: MacInbox.Command, _ key: String, _ hint: String, _ word: String?,
        in group: String? = nil, always: Bool = false, run: (() -> Void)? = nil
      ) {
        // Message commands end with the selection they were opened for. Draft ones do not.
        guard !moved || group != nil else { return }
        let enabled = host.allows(action)
        guard enabled || always else { return }
        // Beside an open Draft the list stays short; typing searches every command.
        if host.composer != nil, search.isEmpty,
          ![.archive, .restore, .toggleRead, .allInboxes].contains(action)
        {
          return
        }
        add(
          group ?? section, key, enabled ? hint : reason, words: word, disabled: !enabled,
          picker: action == .moveTo
        ) {
          guard host.inbox === inbox, host.allows(action),
            group != nil || (inbox.selectedID == target && inbox.selectedIDs == picked)
          else { return }
          if let run { run() } else { host.run(action) }
        }
      }
      command(.reply, "native.reply", "R", "reply", always: true)
      command(.replyAll, "native.replyAll", "⇧R", "replyAll")
      command(.forward, "native.forward", "F", "forward", always: true)
      if inbox.removed == nil {
        command(.archive, "native.archive", "E", "archive", always: true)
      } else {
        command(.restore, "contextMenu.restore", "", "restore", always: true)
      }
      command(.delete, "native.delete", "⌫", "trash")
      command(.moveTo, "commands.move", "V", "move", always: true)
      let unread = inbox.hasUnread
      command(
        .toggleRead, unread ? "message.markRead" : "message.markUnread", "⇧⌘U",
        unread ? "read" : "unread",
        run: target.map { id in { host.toggleRead(id, unread: unread, in: inbox) } })
      command(
        .pin, inbox.pinned ? "contextMenu.unpin" : "contextMenu.pin", "⇧L",
        inbox.pinned ? "unpin" : "pin")
      command(.snooze, "snooze.action", "S", "snooze")
      if inbox.snoozed != nil {
        command(.snooze, "snooze.end", "", "unsnooze", run: { inbox.snooze(nil) })
      }
      let star = inbox.starred ? "unstar" : "star"
      command(
        .star, "gmailActions.label." + star, "", star,
        run: target.map { id in { inbox.star(id, star == "star") } })
      // The frames' full list leaves these out, so only typing finds them.
      if !search.isEmpty {
        command(.spam, "contextMenu.spam", "", "spam")
        command(.showOriginal, "reading.showOriginal", "", "showOriginal")
      }
      // At their limits these stay listed and disabled. Plain text has none of them.
      let zoomable = inbox.zoomable
      command(.zoomIn, "native.zoomIn", "⌘+", "zoomIn", always: zoomable)
      command(.zoomOut, "native.zoomOut", "⌘−", "zoomOut", always: zoomable)
      command(.actualSize, "native.actualSize", "⌘0", "actualSize", always: zoomable)
      let app = catalog.text("commands.app")
      command(.newMessage, "native.newMessage", "⌘N", "compose", in: app)
      command(.search, "commands.search", "⌘F", "search", in: app)
      command(.allInboxes, "native.allInboxes", "⌘1", "inbox", in: go)
      let archive = catalog.text("native.archive")
      let gmail = catalog.text("inbox.gmail")
      if !moved, !search.isEmpty, matches(archive + " " + gmail), let target,
        host.allows(.goToArchive)
      {
        rows.append(
          Entry(
            id: "goToArchive", section: go, title: archive, hint: "", symbol: "archivebox",
            detail: gmail
          ) {
            guard host.inbox === inbox, inbox.selectedID == target else { return }
            host.run(.goToArchive)
          })
      }
      command(.drafts, "drafts.heading", "", nil, in: go)
      if host.composer == nil || !search.isEmpty {
        add(go, "native.settingsTitle", "⌘,", words: "account") {
          UnwiredMac.shared.showSettings()
        }
      }
    } else {
      add(go, "commands.inbox", "⇧⌘0", words: "inbox") { UnwiredMac.shared.showInbox() }
    }
    return rows
  }

  private func matches(_ text: String) -> Bool {
    func words(_ input: String) -> [Substring] {
      input.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: catalog.locale)
        .split { !$0.isLetter && !$0.isNumber }
    }
    let candidates = words(text)
    return words(search).allSatisfy { term in
      candidates.contains { word in
        guard word.first == term.first else { return false }
        var rest = word
        for letter in term {
          guard let index = rest.firstIndex(of: letter) else { return false }
          rest = rest[rest.index(after: index)...]
        }
        return true
      }
    }
  }

  private func invoke(_ entry: Entry) {
    guard host.palette, !stale, !entry.disabled, host.window.isKeyWindow, !host.blocked else {
      return
    }
    if entry.picker { search = ""; focused = true } else { host.palette = false }
    entry.run()
  }

  private func escape() {
    if host.moveSelection != nil {
      host.moveSelection = nil; search = ""; focused = true
    } else {
      host.palette = false
    }
  }

  private func hint(_ key: String, _ action: String, width: CGFloat) -> some View {
    HStack(spacing: 5) {
      Text(catalog.text("commands.keys." + key)).fontWeight(.medium)
        .frame(minWidth: width, minHeight: 17)
        .background(colors.quiet, in: .rect(cornerRadius: 5))
      Text(catalog.text("commands.keys." + action))
    }
  }

  var body: some View {
    let rows = entries
    let groups = rows.indices.filter { $0 == 0 || rows[$0].section != rows[$0 - 1].section }
    let moving = host.moveSelection != nil
    let gone = stale || moving && host.moveSelection != host.inbox?.selectedID
    let standalone = host.kind == .composer
    let app = catalog.text("commands.app")
    let placeholder = catalog.text(moving ? "commands.chooseFolder" : "commands.placeholder")
    let divider = groups.first {
      $0 > 0 && (rows[$0].section == app || host.composer != nil && !moving)
    }
    let contentHeight = rows.count * 28 + groups.count * 26 + (divider == nil ? 0 : 9)
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Image(systemName: "command").font(.system(size: 11)).frame(width: 14)
          .foregroundStyle(colors.primary).accessibilityHidden(true)
        if moving {
          Text(catalog.text("commands.moveChip")).fontWeight(.semibold)
            .foregroundStyle(colors.accentOnFill)
            .padding(.horizontal, 8).padding(.vertical, 2).background(
              colors.accent, in: .rect(cornerRadius: 5))
        }
        TextField(
          placeholder, text: $search, prompt: Text(verbatim: "")
        )
        .accessibilityLabel(placeholder)
        .textFieldStyle(.plain).tint(colors.primary)
        .background(alignment: .leading) {
          if search.isEmpty {
            Text(placeholder).foregroundStyle(colors.secondary).lineLimit(1)
              .padding(.leading, standalone ? 2 : moving ? 9 : 11).accessibilityHidden(true)
          }
        }
        .focused($focused)
        .onExitCommand(perform: escape)
        .onSubmit { if let entry = rows.first(where: { $0.id == selected }) { invoke(entry) } }
        .onKeyPress(.downArrow) {
          step(rows, by: 1); return .handled
        }
        .onKeyPress(.upArrow) {
          step(rows, by: -1); return .handled
        }
        if !standalone {
          Button(catalog.text("commands.escape"), action: escape).font(
            .system(size: 10, weight: .medium)
          )
          .foregroundStyle(colors.secondary).frame(minWidth: 29, minHeight: 17).background(
            colors.quiet, in: .rect(cornerRadius: 5))
        }
      }
      .padding(.leading, 14).padding(.trailing, 8).frame(
        width: standalone ? 179 : 301, height: standalone ? 32 : 36
      )
      .modifier(MacControlGlass()).overlay(
        Capsule().strokeBorder(colors.focusRing, lineWidth: 3).padding(-3))
      VStack(alignment: .leading, spacing: 0) {
        if moving {
          HStack {
            Button(action: escape) {
              HStack(spacing: 4) {
                Image(systemName: "chevron.left").font(.system(size: 10)).frame(width: 14)
                  .accessibilityHidden(true)
                Text(catalog.text("commands.back"))
              }
            }
            .padding(.horizontal, 8).frame(height: 24).background(
              colors.quiet, in: .rect(cornerRadius: 6))
            Text(catalog.text("commands.moveOne")).fontWeight(.semibold)
            Spacer()
            Text(host.inbox?.selectedMessage?.subject ?? "").font(.system(size: 11))
              .foregroundStyle(colors.secondary).padding(.trailing, 6)
          }.lineLimit(1).padding(.horizontal, 4).frame(height: 28)
          separator
        }
        if rows.isEmpty {
          Text(catalog.text(gone ? "commands.gone" : "commands.empty"))
            .foregroundStyle(colors.secondary)
            .padding(8)
        } else {
          ScrollViewReader { proxy in
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, entry in
                  if groups.contains(i) {
                    if i == divider { separator }
                    Text(entry.section).lineLimit(1).font(.system(size: 11, weight: .semibold))
                      .foregroundStyle(colors.secondary).padding(.horizontal, 10)
                      .padding(.top, 4).frame(height: 26)
                  }
                  row(entry).id(entry.id)
                }
              }
            }
            .frame(height: min(moving ? height - 37 : height, CGFloat(contentHeight)))
            .onChange(of: selected) { if let selected { proxy.scrollTo(selected) } }
          }
        }
        separator
        HStack(spacing: 16) {
          hint("arrows", "select", width: 28)
          hint("return", moving ? "move" : "run", width: 42)
          hint("escape", moving ? "back" : "close", width: 29)
        }.font(.system(size: 10)).foregroundStyle(colors.secondary).padding(.horizontal, 10).frame(
          height: 23)
      }
      .padding(6)
      .background(colors.panel.opacity(scheme == .light ? 0.6 : 0.9), in: .rect(cornerRadius: 12))
      .paletteGlass(cornerRadius: 12)
    }
    .font(.system(size: 13, weight: .regular)).buttonStyle(.plain)
    .foregroundStyle(colors.primary)
    .task {
      // Let the overlay join the window before taking focus from the reader.
      await Task.yield()
      if !Task.isCancelled && host.palette && host.window.isKeyWindow { focused = true }
    }
    // A background edit can make Send available. Only user input may retarget Return.
    .onChange(of: search, initial: true) { selected = rows.first { !$0.disabled }?.id }
    .onChange(of: moving) { selected = rows.first { !$0.disabled }?.id }
    // Folders that arrive after typing highlight the first one, but never retarget a valid choice.
    .onChange(of: host.moveSelection.map { host.inbox?.moveTargets(for: $0) ?? [] }) {
      if !rows.contains(where: { $0.id == selected && !$0.disabled }) {
        selected = rows.first { !$0.disabled }?.id
      }
    }
    .task(id: host.moveSelection) {
      if let selection = host.moveSelection { await host.inbox?.loadMoveTargets(for: selection) }
    }
    .onChange(of: host.inbox?.selectedID) { moved = true }
    .onChange(of: host.inbox?.selectedIDs) { moved = true }
    .onChange(of: host.inbox?.removed) { moved = true }
    .onChange(of: host.inbox.map(ObjectIdentifier.init)) { stale = true }
    .onChange(of: host.composer.map(ObjectIdentifier.init)) { stale = true }
  }

  private func step(_ rows: [Entry], by direction: Int) {
    guard !rows.isEmpty else { return }
    var next = rows.firstIndex { $0.id == selected } ?? (direction > 0 ? -1 : 0)
    for _ in rows {
      next = (next + direction + rows.count) % rows.count
      if !rows[next].disabled { selected = rows[next].id; return }
    }
  }

  private var separator: some View {
    colors.separator.frame(height: 1).padding(.horizontal, 8).frame(height: 9)
  }

  // The disabled command is dimmed, but its explanation must retain full contrast.
  private struct RowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
      configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
    }
  }

  private func row(_ entry: Entry) -> some View {
    let active = entry.id == selected && !entry.disabled
    let spoken = entry.hint
      .replacing("⌘", with: catalog.text("shortcuts.key.command") + " ")
      .replacing("⇧", with: catalog.text("shortcuts.key.shift") + " ")
      .replacing("⌫", with: catalog.text("shortcuts.key.delete"))
    // The frames draw the magnifiers larger than the other symbols.
    let symbol: CGFloat = entry.symbol.hasSuffix(".magnifyingglass") ? 14 : 12
    return Button {
      invoke(entry)
    } label: {
      HStack(spacing: 10) {
        Image(systemName: entry.symbol).resizable().scaledToFit()
          .frame(width: symbol, height: symbol).frame(width: 14)
        Text(entry.title).lineLimit(1).opacity(entry.disabled ? 0.35 : 1)
        if let detail = entry.detail {
          Text(detail).foregroundStyle(active ? colors.accentOnFill : colors.secondary)
        }
        Spacer()
        // The frames use 85% in both appearances, which is below 4.5:1 on the Dark fill.
        Text(entry.hint).font(.system(size: entry.disabled ? 11 : 13))
          .foregroundStyle(
            active ? colors.accentOnFill.opacity(scheme == .light ? 0.85 : 0.91) : colors.secondary)
        if entry.picker && !entry.disabled {
          Image(systemName: "chevron.right").font(.system(size: 10)).frame(width: 14)
            .foregroundStyle(active ? colors.accentOnFill : colors.secondary)
        }
      }
      .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
      .foregroundStyle(
        active
          ? colors.accentOnFill
          : entry.destructive ? colors.destructive : colors.primary
      )
      .background(
        active ? colors.accent : hovered == entry.id ? colors.quiet : .clear,
        in: .rect(cornerRadius: 6))
    }
    .buttonStyle(RowStyle())
    .accessibilityLabel(entry.title)
    .accessibilityValue(spoken)
    .disabled(entry.disabled)
    .onHover { inside in
      if inside && !entry.disabled {
        hovered = entry.id
      } else if hovered == entry.id {
        hovered = nil
      }
    }
    .accessibilityAddTraits(active ? .isSelected : [])
  }
}
