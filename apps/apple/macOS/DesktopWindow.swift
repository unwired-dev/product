import AppKit
import MailDomain
import MailEngine
import MailPresentation
import SwiftUI

@Observable final class DesktopWindow: NSObject, NSWindowDelegate {
  enum Kind { case inbox, settings, composer }
  let kind: Kind
  let token: UUID
  let window: NSWindow
  private(set) var inbox: MacInbox?
  private(set) var mail: MacMail?
  private var app: UnwiredMac { .shared }
  private var catalog: InterfaceCatalog { app.catalog }
  private weak var origin: DesktopWindow?
  private var profile: String?
  private var working = false
  private var closed = false
  private var preservingPlace = false
  private var pendingMessage = false
  private var printing: MessagePrint?
  var composer: ComposerModel?
  var palette = false
  var shortcuts = false

  init(_ kind: Kind, title: String, token: UUID) {
    self.kind = kind
    self.token = token
    let size: NSSize = switch kind {
    case .inbox: .init(width: 1280, height: 800)
    case .composer: .init(width: 760, height: 640)
    case .settings: .init(width: 900, height: 732)
    }
    window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    super.init()
    window.title = title
    window.identifier = .init(token.uuidString)
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.toolbarStyle = .unified
    window.isReleasedWhenClosed = false
    window.isRestorable = kind == .inbox
    window.isExcludedFromWindowsMenu = kind != .inbox
    if kind == .inbox { window.restorationClass = UnwiredMac.self }
    window.contentMinSize = NSSize(width: kind == .inbox ? 760 : 640, height: 420)
    window.delegate = self
    window.contentViewController = NSHostingController(rootView: DesktopContent(host: self))
    window.center()
    connect(MacRuntime.shared.mail)
  }

  func show() {
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
  }

  func connect(_ current: MacMail?) {
    guard !closed, mail !== current else { return }
    if mail != nil {
      pendingMessage = false
      composer?.tearDown()
      composer = nil
      inbox = nil
      printing?.cancel()
      printing = nil
      palette = false
      shortcuts = false
      if kind == .composer { window.close(); return }
    }
    mail = current
    guard kind == .inbox, let current else { return }
    let place = try? current.place(token: token.uuidString).map { try JSONDecoder().decode(MacPlace.self, from: $0) }
    let restored = place.flatMap { current.profiles[$0.profile] == nil ? nil : $0.profile }
    select(restored ?? current.startupProfile, place: place)
    preservingPlace = place != nil && restored == nil
  }

  func select(_ id: String, place: MacPlace? = nil) {
    guard let mail, mail === MacRuntime.shared.mail, mail.profiles[id] != nil else { return }
    let connections = mail.connections.filter { mail.profile($0) == id }
    let identities = mail.identities.filter { $0.profile == id }
    let outgoing = MacOutgoing(profile: id, runtime: mail.refresh, catalog: catalog) { [weak self, weak mail] draft in
      guard let self, self.mail === mail, profile == id else { return }
      Task {
        guard await self.finishDraft(), self.profile == id, self.mail === mail else { return }
        do { try await self.openDraft(connection: draft.connection, existing: draft) }
        catch { self.showFailure() }
      }
    }
    guard let next = MacInbox(profile: id, connections: connections,
      sendable: identities.filter(\.available).map(\.id), defaultSender: identities.first(where: \.chosen)?.id,
      outgoing: outgoing, restoring: place) else { return }
    next.profiles = mail.profiles
    next.compose = { [weak self] in self?.newMessage() }
    next.commands = { [weak self] in self?.palette.toggle() }
    next.settings = { UnwiredMac.shared.showSettings() }
    next.switchProfile = { [weak self] id in
      guard let self, id != profile, !blocked else { return }
      Task { if await self.finishDraft() { self.select(id) } }
    }
    next.printMessage = { [weak self] in self?.printMessage() }
    next.invalidatePlace = { [weak self] in
      guard let self else { return }
      window.invalidateRestorableState()
      if pendingMessage { newMessage() }
    }
    if profile != nil { pendingMessage = false }
    preservingPlace = false
    inbox = next
    profile = id
    recover()
  }

  func windowDidBecomeKey(_ notification: Notification) { recover() }

  private func recover() {
    guard window.isKeyWindow, let mail, let inbox, !blocked, composer == nil, !mail.recovering else { return }
    mail.recovering = true
    Task {
      defer { mail.recovering = false }
      do {
        let drafts = mail.refresh.drafts
        for draft in try await drafts.recovered(profile: inbox.profile) {
          guard window.isKeyWindow, self.inbox === inbox, !blocked, composer == nil,
            mail === MacRuntime.shared.mail else { return }
          let alert = NSAlert()
          alert.messageText = catalog.text("drafts.recover.title")
          alert.informativeText = catalog.text("drafts.recover.detail")
          let restore = alert.addButton(withTitle: catalog.text("drafts.recover.restore"))
          alert.window.defaultButtonCell = restore.cell as? NSButtonCell
          restore.keyEquivalent = "\u{1b}"
          alert.addButton(withTitle: catalog.text("drafts.recover.discard")).keyEquivalent = ""
          let action = await alert.beginSheetModal(for: window)
          guard self.inbox === inbox, mail === MacRuntime.shared.mail, !closed else { return }
          if action == .alertSecondButtonReturn {
            try await drafts.discardRecovery(id: draft.id, profile: inbox.profile)
          } else {
            try await openDraft(connection: draft.connection, existing: draft, restoring: true)
            break
          }
        }
      } catch {
        if self.inbox === inbox { showFailure() }
      }
    }
  }

  func savePlace() {
    guard !preservingPlace, let mail, mail === MacRuntime.shared.mail, let place = inbox?.place else { return }
    do { try mail.savePlace(JSONEncoder().encode(place), token: token.uuidString) }
    catch { window.invalidateRestorableState() }
  }

  func window(_ window: NSWindow, willEncodeRestorableState state: NSCoder) { savePlace() }

  var blocked: Bool {
    closed || working || composer?.busy == true || composer?.question == true
      || shortcuts || window.attachedSheet != nil || printing != nil
  }

  func allows(_ command: MacInbox.Command) -> Bool {
    !blocked && mail === MacRuntime.shared.mail && inbox?.allows(command) == true
  }

  func newMessage() {
    guard kind == .inbox, !blocked else { return }
    guard allows(.newMessage), let inbox, let connection = inbox.sender else {
      pendingMessage = true
      return
    }
    pendingMessage = false
    Task {
      guard await finishDraft(), self.inbox === inbox else { return }
      do { try await openDraft(connection: connection) }
      catch { showFailure() }
    }
  }

  private func openDraft(connection: String, existing: Draft? = nil, restoring: Bool = false) async throws {
    guard !blocked, composer == nil, let mail, mail === MacRuntime.shared.mail,
      let profile, mail.identities.contains(where: { $0.profile == profile && $0.id == connection }) else { throw DraftFailure.unavailable }
    working = true
    defer { working = false }
    let editor = try await mail.composer(connection: connection, existing: existing, restoring: restoring, window: false) {
      [weak self] saved in
      guard let self else { throw DraftFailure.unavailable }
      try await self.expand(saved)
    }
    guard self.mail === mail, mail === MacRuntime.shared.mail, !closed else {
      editor.tearDown()
      throw DraftFailure.stale
    }
    editor.commands = { [weak self] in self?.palette.toggle() }
    composer = editor
  }

  private func expand(_ saved: DraftRevision) async throws {
    guard let mail, mail === MacRuntime.shared.mail else { throw DraftFailure.stale }
    let editor = try await mail.composer(connection: saved.draft.connection, existing: saved.draft, window: true, expand: nil)
    guard self.mail === mail, mail === MacRuntime.shared.mail, !closed else {
      editor.tearDown()
      throw DraftFailure.stale
    }
    let target = app.make(.composer)
    target.origin = self
    target.profile = profile
    editor.commands = { [weak target] in target?.palette.toggle() }
    target.composer = editor
    target.show()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard !blocked else { return false }
    palette = false
    guard composer != nil else { return true }
    Task {
      if await finishDraft(returning: kind == .composer) { sender.close() }
    }
    return false
  }

  func windowWillClose(_ notification: Notification) {
    closed = true
    composer?.tearDown()
    printing?.cancel()
    app.remove(self)
    window.contentViewController = nil
  }

  func editorClosed(_ editor: ComposerModel) {
    guard editor === composer, editor.closed, !working else { return }
    composer = nil
    if kind == .composer { window.close() } else { recover() }
  }

  private func ask(_ title: String, detail: String, actions: [String]) async -> Int {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    for action in actions { alert.addButton(withTitle: catalog.text("drafts." + action)) }
    alert.addButton(withTitle: catalog.text("common.cancel")).keyEquivalent = "\u{1b}"
    show()
    let response = await alert.beginSheetModal(for: window)
    return response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
  }

  /// Window close, Profile changes and Quit all wait for the editor's last native value.
  func finishDraft(returning: Bool = false) async -> Bool {
    guard !blocked else { return false }
    palette = false
    guard let editor = composer else { return true }
    working = true
    defer { working = false }
    if returning {
      let subject = editor.draft.subject.isEmpty ? catalog.text("drafts.noSubject") : editor.draft.subject
      let action = await ask(catalog.text("drafts.return.title"),
        detail: catalog.text("drafts.return.detail", values: ["title": subject]),
        actions: ["saveDraft", "discardDraft"])
      guard action == 0 || action == 1, let profile, mail === MacRuntime.shared.mail, !closed else { return false }
      let candidates = app.inboxes.filter { $0.profile == profile && $0.mail === mail }
      let destination = candidates.first { $0 === origin } ?? candidates.first
      if action == 0 {
        if let destination, let other = destination.composer {
          guard !destination.blocked, await ask(catalog.text("drafts.return.busyTitle"),
            detail: catalog.text("drafts.return.busyDetail", values: ["title": other.draft.subject]),
            actions: ["return.saveOther"]) == 0, destination.composer === other,
            destination.profile == profile, !destination.blocked else { return false }
          await other.perform(.save)
          guard other.closed else { return false }
          destination.editorClosed(other)
        }
        await editor.returnToInbox { [weak self] saved in
          guard let self, !self.closed, self.mail === MacRuntime.shared.mail else { throw DraftFailure.stale }
          let target = destination ?? self.app.make(.inbox)
          if destination == nil { target.select(profile) }
          guard target.profile == profile, target.mail === self.mail else { throw DraftFailure.stale }
          target.show()
          try await target.openDraft(connection: saved.draft.connection, existing: saved.draft)
        }
      } else {
        await editor.perform(.discard)
        if editor.closed { destination?.show() }
      }
    } else {
      await editor.perform(.close)
      if editor.question {
        editor.keepEditing()
        let action = await ask(catalog.text("drafts.saveQuestion"), detail: catalog.text("drafts.saveQuestionDetail"),
          actions: ["saveAction", "dontSave"])
        guard !closed, editor === composer else { return false }
        switch action {
        case 0: await editor.perform(.save)
        case 1: await editor.perform(.discard)
        default: return false
        }
      }
    }
    guard editor.closed else { return false }
    composer = nil
    return true
  }

  private func showFailure() {
    guard !closed, window.attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = catalog.text("drafts.saveBlocked")
    alert.beginSheetModal(for: window)
  }

  private func printMessage() {
    guard allows(.print), let inbox, let (id, html) = inbox.printPage else { return }
    let job = MessagePrint()
    printing = job
    job.start(html, window: window, valid: { [weak self] in
      guard let self else { return false }
      return self.inbox === inbox && self.mail === MacRuntime.shared.mail && inbox.printPage?.0 == id
    }, finish: { [weak self] in self?.printing = nil })
  }
}
