import AppKit
import MailPresentation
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
    func item(_ menu: NSMenu, _ name: String, _ key: String, _ action: Selector,
      _ flags: NSEvent.ModifierFlags = .command, hidden: Bool = false)
    {
      let item = menu.addItem(withTitle: catalog.text("native." + name), action: action, keyEquivalent: key)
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

    let edit = menu("edit")
    item(edit, "undo", "z", Selector(("undo:")))
    edit.addItem(.separator())
    item(edit, "cut", "x", #selector(NSText.cut(_:)))
    item(edit, "copy", "c", #selector(NSText.copy(_:)))
    item(edit, "paste", "v", #selector(NSText.paste(_:)))
    item(edit, "selectAll", "a", #selector(NSText.selectAll(_:)))
    item(edit, "archive", "e", #selector(command(_:)), [])
    item(edit, "delete", "\u{7f}", #selector(command(_:)), [])
    let format = menu("format")
    item(format, "increaseIndent", "]", Selector(("increaseIndent:")))
    item(format, "decreaseIndent", "[", Selector(("decreaseIndent:")))

    let view = menu("view")
    item(view, "commands", "k", #selector(command(_:)))
    item(view, "refresh", "r", #selector(command(_:)))
    view.addItem(.separator())
    item(view, "nextMessage", "j", #selector(command(_:)), [])
    item(view, "previousMessage", "k", #selector(command(_:)), [])
    item(view, "allInboxes", "1", #selector(command(_:)), .command, hidden: true)

    let window = menu("window")
    item(window, "showInbox", "0", #selector(command(_:)), [.command, .shift])
    item(window, "minimize", "m", #selector(NSWindow.performMiniaturize(_:)))
    item(window, "nextWindow", "`", #selector(command(_:)))
    window.addItem(.separator())
    NSApp.mainMenu = bar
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

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    guard let name = item.representedObject as? String else { return true }
    guard NSApp.modalWindow == nil, NSApp.keyWindow?.sheetParent == nil, key?.blocked != true else { return false }
    switch name {
    case "showInbox", "newWindow": return true
    case "nextWindow": return !inboxes.isEmpty
    case "commands": return key != nil
    case "newMessage" where key?.kind != .inbox: return inboxes.first?.blocked != true
    default:
      guard let action = MacInbox.Command(rawValue: name), let key,
        !item.keyEquivalentModifierMask.isEmpty || !editing else { return false }
      return key.allows(action)
    }
  }

  @objc private func command(_ item: NSMenuItem) {
    guard validateMenuItem(item), let name = item.representedObject as? String else { return }
    switch name {
    case "newWindow": make(.inbox).show()
    case "showInbox": showInbox()
    case "nextWindow":
      let list = inboxes
      let current = list.firstIndex { $0 === key } ?? -1
      list[(current + 1) % list.count].show()
    case "commands": key?.palette.toggle()
    case "newMessage" where key?.kind != .inbox: showInbox().newMessage()
    default:
      if let action = MacInbox.Command(rawValue: name) { key?.inbox?.run(action) }
    }
  }
}
