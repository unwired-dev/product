import AppKit
import MailPresentation
import SwiftUI
import WebKit

extension UnwiredMac: NSMenuItemValidation {
  func installMenus() {
    let bar = NSMenu()
    func menu(_ name: String) -> NSMenu {
      let title = catalog.text("native." + name)
      let result = NSMenu(title: title)
      bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = result
      return result
    }
    func item(
      _ menu: NSMenu, _ name: String, _ key: String, _ action: Selector,
      _ flags: NSEvent.ModifierFlags = .command, hidden: Bool = false, title: String? = nil
    ) {
      let item = menu.addItem(
        withTitle: catalog.text(title ?? "native." + name), action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = flags
      item.isHidden = hidden
      item.allowsKeyEquivalentWhenHidden = hidden
      if action == #selector(command(_:)) {
        item.target = self
        item.representedObject = name
      }
    }
    let app = menu("app")
    item(app, "settings", ",", #selector(showSettings))
    app.addItem(.separator())
    item(app, "hide", "h", #selector(NSApplication.hide(_:)))
    app.addItem(.separator())
    item(app, "quit", "q", #selector(NSApplication.terminate(_:)))

    let file = menu("file")
    item(file, "newMessage", "n", #selector(command(_:)))
    item(file, "newWindow", "n", #selector(command(_:)), [.option, .command])
    item(file, "closeWindow", "w", #selector(NSWindow.performClose(_:)))
    file.addItem(.separator())
    item(file, "print", "p", #selector(command(_:)))

    item(file, "reply", "r", #selector(command(_:)), [], hidden: true)
    item(file, "replyAll", "r", #selector(command(_:)), [.shift], hidden: true)
    item(file, "forward", "f", #selector(command(_:)), [], hidden: true)
    item(file, "moveTo", "v", #selector(command(_:)), [], hidden: true)
    item(file, "pin", "l", #selector(command(_:)), [.shift], hidden: true)
    item(
      file, "snooze", "s", #selector(command(_:)), [], hidden: true, title: "snooze.action")

    let edit = menu("edit")
    item(edit, "undo", "z", #selector(command(_:)))
    edit.addItem(.separator())
    item(edit, "cut", "x", #selector(NSText.cut(_:)))
    item(edit, "copy", "c", #selector(NSText.copy(_:)))
    item(edit, "paste", "v", #selector(NSText.paste(_:)))
    item(edit, "selectAll", "a", #selector(command(_:)))
    item(edit, "archive", "e", #selector(command(_:)), [], hidden: true)
    item(edit, "delete", "\u{7f}", #selector(command(_:)), [], hidden: true)
    item(edit, "search", "f", #selector(command(_:)), hidden: true)
    item(
      edit, "toggleRead", "u", #selector(command(_:)), [.command, .shift], hidden: true,
      title: "message.markRead")
    let format = menu("format")
    item(format, "increaseIndent", "]", #selector(ListIndentCommands.increaseIndent))
    item(format, "decreaseIndent", "[", #selector(ListIndentCommands.decreaseIndent))

    let view = menu("view")
    item(view, "commands", "k", #selector(command(_:)))
    item(view, "refresh", "r", #selector(command(_:)))
    view.addItem(.separator())
    item(view, "nextMessage", "j", #selector(command(_:)), [])
    item(view, "previousMessage", "k", #selector(command(_:)), [])
    item(view, "allInboxes", "1", #selector(command(_:)), .command, hidden: true)
    item(
      view, "extendDown", "\u{f701}", #selector(command(_:)), [.shift], hidden: true,
      title: "shortcuts.row.extendSelection")
    item(
      view, "extendUp", "\u{f700}", #selector(command(_:)), [.shift], hidden: true,
      title: "shortcuts.row.extendSelection")

    view.addItem(.separator())
    item(view, "zoomIn", "+", #selector(command(_:)))
    item(view, "zoomIn", "=", #selector(command(_:)), hidden: true)
    item(view, "zoomOut", "-", #selector(command(_:)))
    item(view, "actualSize", "0", #selector(command(_:)))
    view.addItem(.separator())
    item(view, "showOriginal", "", #selector(command(_:)), title: "reading.showOriginal")

    let window = menu("window")
    item(window, "showInbox", "0", #selector(command(_:)), [.command, .shift])
    item(window, "minimize", "m", #selector(NSWindow.performMiniaturize(_:)))
    item(window, "nextWindow", "`", #selector(command(_:)))
    window.addItem(.separator())
    let help = menu("help")
    item(help, "keyboardShortcuts", "", #selector(command(_:)))
    NSApp.mainMenu = bar
    NSApp.helpMenu = help
    NSApp.windowsMenu = window
  }

  private var editing: Bool {
    var responder = NSApp.keyWindow?.firstResponder
    while let current = responder {
      if current is NSText || current is WKWebView || current is NSTextField { return true }
      responder = current.nextResponder
    }
    return false
  }

  func showVariables(
    _ names: [TemplateVariable], for document: SettingsDocument, in host: DesktopWindow,
    above frame: CGRect
  ) {
    guard let view = host.window.contentView else { return }
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.minimumWidth = 240
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = 22
    for name in names {
      let item = menu.addItem(
        withTitle: name.label, action: #selector(insertVariable(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = (document, name.id)
      item.attributedTitle = NSAttributedString(
        string: name.label,
        attributes: [.font: NSFont.menuFont(ofSize: 13), .paragraphStyle: style])
    }
    // AppKit draws the top edge 5pt above the supplied point. Leave 6pt above the action row.
    menu.popUp(
      positioning: nil, at: NSPoint(x: frame.minX, y: frame.minY - menu.size.height - 1),
      in: view)
  }

  @objc private func insertVariable(_ item: NSMenuItem) {
    guard let (document, token) = item.representedObject as? (SettingsDocument, String) else {
      return
    }
    document.insert(token)
  }

  /// The reader's More menu, level with the trailing edge of its toolbar group.
  func showMore(in host: DesktopWindow, below frame: CGRect) {
    let menu = NSMenu()
    // A toolbar menu works while the reader, a field or the composer has focus.
    menu.autoenablesItems = false
    func item(
      _ command: MacInbox.Command, _ title: String, _ symbol: String, _ key: String = "",
      _ flags: NSEvent.ModifierFlags = []
    ) {
      let item = menu.addItem(
        withTitle: catalog.text(title), action: #selector(moreCommand(_:)), keyEquivalent: key)
      item.keyEquivalentModifierMask = flags
      item.target = self
      item.isEnabled = host.allows(command)
      item.representedObject = (host, command)
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      item.preferredImageVisibility = .visible
    }
    item(.print, "native.print", "printer")
    item(.exportPDF, "reading.exportPDF", "doc.richtext")
    menu.addItem(.separator())
    let unread = host.inbox?.hasUnread == true
    item(
      .toggleRead, unread ? "message.markRead" : "message.markUnread",
      unread ? "envelope.open" : "envelope.badge", "u", [.command, .shift])
    if let inbox = host.inbox, let id = inbox.selectedID {
      menu.items.last?.representedObject = { host.toggleRead(id, unread: unread, in: inbox) }
    }
    // The toolbar has Move to Inbox for mail in Trash.
    switch host.inbox?.removed {
    case .spam:
      item(.restore, "contextMenu.notSpam", "tray.and.arrow.down")
      if let inbox = host.inbox, let id = inbox.selectedID {
        menu.items.last?.representedObject = { inbox.restore(id, from: .spam) }
      }
    case .trash: break
    default: item(.spam, "contextMenu.spam", "xmark.bin")
    }
    item(.moveTo, "commands.move", "folder", "v")
    menu.addItem(.separator())
    item(.messageZoom, "reading.zoomMenu", "plus.magnifyingglass")
    let row = menu.items.last
    item(.showOriginal, "reading.showOriginal", "doc")
    if let zoom = host.inbox?.shownZoom, let row {
      // AppKit has no plain text in its shortcut column, so the level ends the widest title.
      let font = NSFont.menuFont(ofSize: 0)
      let level = catalog.text("reading.percent", values: ["value": String(zoom.percent)])
      func width(_ text: String) -> CGFloat { text.size(withAttributes: [.font: font]).width }
      let column = max(
        menu.items.map { width($0.title) }.max() ?? 0, width(row.title) + 24 + width(level))
      let style = NSMutableParagraphStyle()
      style.tabStops = [NSTextTab(textAlignment: .right, location: column)]
      row.setAccessibilityLabel(
        catalog.text("reading.zoomMenuLabel", values: ["title": row.title, "level": level]))
      row.attributedTitle = NSAttributedString(
        string: row.title + "\t" + level, attributes: [.font: font, .paragraphStyle: style])
    }
    menu.popUp(
      positioning: nil, at: NSPoint(x: frame.maxX - menu.size.width, y: frame.maxY + 9),
      in: host.window.contentView)
  }

  /// The times to snooze the open message's Thread, below the button that asked for them or below
  /// the toolbar.
  func showSnooze(in host: DesktopWindow, below button: CGRect?) {
    guard let inbox = host.inbox, let id = inbox.selectedID, let content = host.window.contentView
    else { return }
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.minimumWidth = 270
    let dark = host.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let choices = SnoozeChoices(
      detail: NSColor(MailColors(scheme: dark ? .dark : .light).secondary))
    menu.delegate = choices
    func item(
      _ title: String, _ symbol: String, line: String? = nil, run: @escaping () -> Void
    ) {
      let title = catalog.text(title)
      let item = menu.addItem(
        withTitle: title, action: #selector(moreCommand(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = { [weak host] in
        // A new message can close the Thread while the menu is open.
        if host?.inbox === inbox, inbox.selectedID == id { run() }
      }
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      item.preferredImageVisibility = .visible
      choices.rows.append((item, title, line))
    }
    // A section title does not shorten itself, and would widen the menu.
    var subject = String((inbox.selectedMessage?.subject ?? "").prefix(120))
    let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
    func title() -> String { catalog.text("snooze.title", values: ["subject": subject]) }
    while title().size(withAttributes: [.font: font]).width > 236 {
      subject = subject.dropLast(subject.hasSuffix("…") ? 2 : 1) + "…"
    }
    menu.addItem(MacMenuLabel.heading(title(), color: choices.detail))
    for time in SnoozeTime.allCases {
      guard let date = time.date(after: .now) else { continue }
      item("snooze." + time.rawValue, time.symbol, line: catalog.snoozeMoment(date)) {
        inbox.snooze(.until(date))
      }
    }
    menu.addItem(.separator())
    item("snooze.reply", "arrowshape.turn.up.left") { inbox.snooze(.reply) }
    item("snooze.choose", "plus") { [weak host] in host?.choosingSnooze = id }
    if inbox.snoozed != nil {
      item("snooze.end", "tray.and.arrow.down") { inbox.snooze(nil) }
    }
    choices.menu(menu, willHighlight: nil)
    let group =
      host.readerGroup ?? CGRect(x: content.bounds.maxX - 16, y: 12, width: 0, height: 36)
    // AppKit draws the menu 5pt above this point. The frame leaves 4pt below the toolbar, and
    // ends the menu 6pt past it. The menu holds its delegate weakly.
    withExtendedLifetime(choices) {
      _ = menu.popUp(
        positioning: nil,
        at: button.map { NSPoint(x: $0.minX, y: $0.maxY + 9) }
          ?? NSPoint(x: group.maxX + 6 - menu.size.width, y: group.maxY + 9),
        in: content)
    }
  }

  /// The system menu under the Profile Switcher. The window's own Profile is checked.
  func showProfileMenu(in host: DesktopWindow, below frame: CGRect) {
    guard let mail = host.mail, let current = host.inbox?.profile else { return }
    let profiles = mail.profiles
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.minimumWidth = frame.width
    let dark = host.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    var items = [String: NSMenuItem]()
    for profile in profiles.list {
      let name = profiles.name(profile.id)
      let item = menu.addItem(
        withTitle: name, action: #selector(profileCommand(_:)), keyEquivalent: "")
      item.target = self
      item.attributedTitle = NSAttributedString(
        string: name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
      item.representedObject = (host, profile.id)
      item.state = profile.id == current ? .on : .off
      item.subtitle = profiles.detail(profile.id, unread: 0)
      let monogram = ImageRenderer(
        content: ProfileAvatar(name: name, icon: profile.icon, color: profile.color, size: 20)
          .environment(\.colorScheme, dark ? .dark : .light))
      monogram.scale = host.window.backingScaleFactor
      item.image = monogram.nsImage
      item.preferredImageVisibility = .visible
      items[profile.id] = item
    }
    menu.addItem(.separator())
    for (title, symbol, action) in [
      ("profiles.new", "plus", #selector(newProfile(_:))),
      ("profiles.manage", "gearshape", #selector(manageProfiles(_:))),
    ] {
      let item = menu.addItem(withTitle: catalog.text(title), action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = host
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      item.preferredImageVisibility = .visible
    }
    // The counts arrive while the menu is open, so reading saved mail never delays it.
    let counting = Task {
      for (id, item) in items {
        var unread = 0
        for connection in mail.connections where mail.profile(connection) == id {
          for worker in connection.workers { unread += await worker.unreadInbox() ?? 0 }
        }
        guard !Task.isCancelled else { return }
        item.subtitle = profiles.detail(id, unread: unread)
      }
    }
    // AppKit draws the menu 5pt above this point. The frame leaves 6pt below the switcher.
    menu.popUp(
      positioning: nil, at: NSPoint(x: frame.minX - 4, y: frame.maxY + 11),
      in: host.window.contentView)
    counting.cancel()
  }

  @objc private func profileCommand(_ item: NSMenuItem) {
    guard let (host, id) = item.representedObject as? (DesktopWindow, String) else { return }
    host.switchProfile(id)
  }

  @objc private func newProfile(_ item: NSMenuItem) {
    (item.representedObject as? DesktopWindow)?.newProfile()
  }

  @objc private func manageProfiles(_ item: NSMenuItem) { showProfiles() }

  @objc private func moreCommand(_ item: NSMenuItem) {
    if let offered = item.representedObject as? () -> Void { return offered() }
    guard let (host, command) = item.representedObject as? (DesktopWindow, MacInbox.Command)
    else { return }
    host.run(command)
  }

  /// Select All belongs to the focused text, also in a sheet, and otherwise to the list.
  private var selectsMessages: Bool { !editing && key?.allows(.selectAll) == true }
  private var textSelectsAll: Bool {
    NSApp.target(forAction: #selector(NSText.selectAll(_:))) != nil
  }

  /// No menu item gets Escape as its key equivalent. Sheets, menus, the Command Palette and text
  /// keep it.
  func watchEscape() {
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard event.charactersIgnoringModifiers == "\u{1b}",
        event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        let self, NSApp.modalWindow == nil, let key, event.window === key.window,
        !self.editing, !key.palette, key.zooming == nil, key.allows(.clearSelection)
      else { return event }
      key.run(.clearSelection)
      return nil
    }
  }

  private func action(_ name: String) -> MacInbox.Command? {
    name == "delete" ? key?.inbox?.deleteKey : MacInbox.Command(rawValue: name)
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    let name = item.representedObject as? String
    // Setup has text fields too.
    if name == "selectAll", !selectsMessages { return textSelectsAll }
    #if REGISTRATION
      if MacRuntime.shared.mail == nil {
        if item.action == #selector(showSettings) { return MacRuntime.shared.settingUp }
        if let name, name != "showInbox" { return false }
      }
    #endif
    guard let name else { return true }
    guard NSApp.modalWindow == nil, NSApp.keyWindow?.sheetParent == nil, key?.blocked != true else {
      return false
    }
    switch name {
    case "showInbox", "newWindow": return true
    case "nextWindow": return !inboxes.isEmpty
    case "commands": return key != nil
    case "keyboardShortcuts": return key?.inbox != nil
    case "undo" where editing: return NSApp.target(forAction: Selector(("undo:"))) != nil
    case "newMessage" where key?.kind != .inbox: return inboxes.first?.blocked != true
    default:
      guard let action = action(name), let key,
        item.keyEquivalentModifierMask.contains(.command) || (!editing && !key.palette)
      else { return false }
      return key.allows(action)
    }
  }

  @objc private func command(_ item: NSMenuItem) {
    guard validateMenuItem(item), let name = item.representedObject as? String else { return }
    if name == "selectAll", !selectsMessages {
      NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: item)
      return
    }
    let key = key
    // Any other command takes over from an open Message Zoom panel.
    if !["zoomIn", "zoomOut", "actualSize"].contains(name) { key?.zooming = nil }
    key?.choosingSnooze = nil
    switch name {
    case "newWindow": make(.inbox).show()
    case "showInbox": showInbox()
    case "nextWindow":
      let list = inboxes
      let current = list.firstIndex { $0 === key } ?? -1
      list[(current + 1) % list.count].show()
    case "commands": key?.palette.toggle()
    case "keyboardShortcuts": key?.shortcuts = true
    case "undo" where editing: NSApp.sendAction(Selector(("undo:")), to: nil, from: item)
    case "newMessage" where key?.kind != .inbox: showInbox().newMessage()
    default:
      if let action = action(name) { key?.run(action) }
    }
  }
}

/// Draws the Snooze menu's rows as its frame does. AppKit turns only text without its own color
/// white on the highlight.
private final class SnoozeChoices: NSObject, NSMenuDelegate {
  let detail: NSColor
  var rows = [(item: NSMenuItem, title: String, line: String?)]()

  init(detail: NSColor) { self.detail = detail }

  func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
    for row in rows {
      row.item.attributedTitle = MacMenuLabel.title(
        row.title, line: row.line, detail: detail, highlighted: row.item === item, indent: 7,
        height: row.line == nil ? 22 : 18)
    }
  }
}
