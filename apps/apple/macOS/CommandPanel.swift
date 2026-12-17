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
    "native.zoomIn": "plus.magnifyingglass", "native.zoomOut": "minus.magnifyingglass",
    "native.actualSize": "1.magnifyingglass", "native.newMessage": "square.and.pencil",
    "commands.search": "magnifyingglass", "native.allInboxes": "tray.2", "drafts.heading": "doc",
    "native.settingsTitle": "gearshape", "commands.inbox": "tray",
  ]

  @State private var stale = false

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
      for folder in inbox.destinations where matches(folder.name) {
        rows.append(
          Entry(
            id: "folder:" + folder.id, section: inbox.receivingAddress ?? "", title: folder.name,
            hint: "", symbol: "folder"
          ) {
            guard host.inbox === inbox else { return }
            inbox.move(folder, selection: target)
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
      draft(.send, "drafts.send", "send", "⌘ Return")
      draft(.attach, "commands.attach", "attach")
      draft(.copies, "commands.copies", "copies")
      draft(.discard, "drafts.discardDraft", "discard")
    }
    guard host.kind != .composer else { return rows }
    let go = catalog.text("commands.navigation")
    if let inbox = host.inbox {
      let message = inbox.selectedMessage
      let target = inbox.selectedID
      let section =
        message.map { catalog.text("commands.selectionWith", values: ["subject": $0.subject]) }
        ?? catalog.text("commands.selection")
      let reason = catalog.text(
        message == nil ? "commands.selectConversation" : "commands.unavailable")
      func command(
        _ action: MacInbox.Command, _ key: String, _ hint: String, _ word: String?,
        in group: String? = nil, always: Bool = false
      ) {
        let enabled = host.allows(action)
        guard enabled || always else { return }
        add(
          group ?? section, key, enabled ? hint : reason, words: word, disabled: !enabled,
          picker: action == .moveTo
        ) {
          guard host.inbox === inbox, host.allows(action),
            group != nil || inbox.selectedID == target
          else { return }
          host.run(action)
        }
      }
      command(.reply, "native.reply", "R", "reply", always: true)
      command(.replyAll, "native.replyAll", "⇧R", "replyAll")
      command(.forward, "native.forward", "F", "forward", always: true)
      command(.archive, "native.archive", "E", "archive", always: true)
      command(.delete, "native.delete", "⌫", "trash")
      command(.moveTo, "commands.move", "V", "move", always: true)
      let unread = message?.unread == true
      command(
        .toggleRead, unread ? "message.markRead" : "message.markUnread", "",
        unread ? "read" : "unread")
      command(
        .pin, inbox.pinned ? "contextMenu.unpin" : "contextMenu.pin", "⇧L",
        inbox.pinned ? "unpin" : "pin")
      command(.zoomIn, "native.zoomIn", "⌘+", "zoomIn")
      command(.zoomOut, "native.zoomOut", "⌘−", "zoomOut")
      command(.actualSize, "native.actualSize", "⌘0", "actualSize")
      let app = catalog.text("commands.app")
      command(.newMessage, "native.newMessage", "⌘N", "compose", in: app)
      command(.search, "commands.search", "⌘F", "search", in: app)
      command(.allInboxes, "native.allInboxes", "⌘1", "inbox", in: go)
      let archive = catalog.text("native.archive")
      let gmail = catalog.text("inbox.gmail")
      if !search.isEmpty, matches(archive + " " + gmail), let target, host.allows(.goToArchive) {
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
      add(go, "native.settingsTitle", "⌘,", words: "account") { UnwiredMac.shared.showSettings() }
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

  private func hint(_ key: String, _ action: String) -> some View {
    HStack(spacing: 5) {
      Text(catalog.text("commands.keys." + key)).fontWeight(.medium)
        .padding(.horizontal, 6).frame(height: 17)
        .background(.quaternary, in: .rect(cornerRadius: 4))
      Text(catalog.text("commands.keys." + action))
    }
  }

  var body: some View {
    let rows = entries
    let groups = rows.indices.filter { $0 == 0 || rows[$0].section != rows[$0 - 1].section }
    let moving = host.moveSelection != nil
    let standalone = host.kind == .composer
    let app = catalog.text("commands.app")
    let divider = groups.first { $0 > 0 && rows[$0].section == app }
    let contentHeight = rows.count * 28 + groups.count * 26 + (divider == nil ? 0 : 9)
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Image(systemName: "command").frame(width: 14).foregroundStyle(secondary)
          .accessibilityHidden(true)
        if moving {
          Text(catalog.text("commands.moveChip")).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 2).background(
              accent, in: .rect(cornerRadius: 5))
        }
        TextField(
          catalog.text(moving ? "commands.chooseFolder" : "commands.placeholder"), text: $search
        )
        .textFieldStyle(.plain).tint(.primary)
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
          .foregroundStyle(secondary).padding(.horizontal, 6).frame(height: 17).background(
            .quaternary, in: .rect(cornerRadius: 4))
        }
      }
      .padding(.leading, 14).padding(.trailing, 8).frame(
        width: standalone ? 184 : 301, height: standalone ? 32 : 36
      )
      .glassEffect().overlay(
        Capsule().strokeBorder(.secondary.opacity(0.45), lineWidth: 3).padding(-3))
      VStack(alignment: .leading, spacing: 0) {
        if moving {
          HStack {
            Button(action: escape) {
              Label(catalog.text("commands.back"), systemImage: "chevron.left")
            }
            .padding(.horizontal, 8).frame(height: 24).background(
              .quaternary, in: .rect(cornerRadius: 6))
            Text(catalog.text("commands.moveOne")).fontWeight(.semibold)
            Spacer()
            Text(host.inbox?.selectedMessage?.subject ?? "").font(.caption).foregroundStyle(
              .secondary)
          }.lineLimit(1).padding(.horizontal, 4).frame(height: 28)
          separator
        }
        if rows.isEmpty {
          Text(catalog.text(stale ? "commands.gone" : "commands.empty")).foregroundStyle(.secondary)
            .padding(8)
        } else {
          ScrollViewReader { proxy in
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, entry in
                  if groups.contains(i) {
                    if i == divider { separator }
                    Text(entry.section).lineLimit(1).font(.system(size: 11, weight: .semibold))
                      .foregroundStyle(secondary).padding(.horizontal, 10).frame(height: 26)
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
          hint("arrows", "select")
          hint("return", moving ? "move" : "run")
          hint("escape", moving ? "back" : "close")
        }.font(.system(size: 10)).foregroundStyle(secondary).padding(.horizontal, 10).frame(
          height: 23)
      }
      .padding(6)
      .background(
        Color(white: scheme == .light ? 248 / 255 : 26 / 255), in: .rect(cornerRadius: 12)
      )
      .glassEffect(in: .rect(cornerRadius: 12))
      .shadow(color: .black.opacity(0.16), radius: 12, y: 8)
    }
    .font(.system(size: 13, weight: .regular)).buttonStyle(.plain)
    .task {
      // Let the overlay join the window before taking focus from the reader.
      await Task.yield()
      if !Task.isCancelled && host.palette && host.window.isKeyWindow { focused = true }
    }
    // A background edit can make Send available. Only user input may retarget Return.
    .onChange(of: search, initial: true) { selected = rows.first { !$0.disabled }?.id }
    .onChange(of: moving) { selected = rows.first { !$0.disabled }?.id }
    .onChange(of: host.inbox?.selectedID) { stale = true }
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
    Divider().padding(.horizontal, 8).frame(height: 9)
  }

  private var secondary: Color {
    scheme == .light
      ? Color(red: 79 / 255, green: 79 / 255, blue: 84 / 255)
      : Color(red: 176 / 255, green: 176 / 255, blue: 181 / 255)
  }

  private var accent: Color {
    scheme == .light
      ? Color(red: 58 / 255, green: 61 / 255, blue: 68 / 255)
      : Color(red: 106 / 255, green: 110 / 255, blue: 120 / 255)
  }

  private func row(_ entry: Entry) -> some View {
    let active = entry.id == selected && !entry.disabled
    let spoken = entry.hint.replacingOccurrences(
      of: "⌘", with: catalog.text("shortcuts.key.command") + " "
    )
    .replacingOccurrences(of: "⇧", with: catalog.text("shortcuts.key.shift") + " ")
    .replacingOccurrences(of: "⌫", with: catalog.text("shortcuts.key.delete"))
    return Button {
      invoke(entry)
    } label: {
      HStack(spacing: 10) {
        Image(systemName: entry.symbol).font(.system(size: 11)).frame(width: 14)
        Text(entry.title).lineLimit(1)
        if let detail = entry.detail {
          Text(detail).foregroundStyle(active ? Color.white : secondary)
        }
        Spacer()
        Text(entry.hint).foregroundStyle(active ? Color.white : secondary)
        if entry.picker { Image(systemName: "chevron.right") }
      }
      .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
      .foregroundStyle(active ? Color.white : entry.destructive ? .red : .primary)
      .background(
        active ? accent : hovered == entry.id ? Color.secondary.opacity(0.1) : .clear,
        in: .rect(cornerRadius: 6))
    }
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
