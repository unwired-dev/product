import AppKit
import AppleAdapters
import MailDomain
import MailEngine
import MailPresentation
import SwiftUI
#if PILOT_TESTING
  import MailScenarios
#endif

@Observable final class DesktopWindow: NSObject, NSWindowDelegate {
  enum Kind { case inbox, settings, composer }
  let kind: Kind
  let token: UUID
  let window: NSWindow
  private(set) var inbox: MacInbox?
  private(set) var mail: MacMail?
  @ObservationIgnored private var notices = MacNotices()
  private var app: UnwiredMac { .shared }
  private var catalog: InterfaceCatalog { app.catalog }
  private weak var origin: DesktopWindow?
  private(set) var profile: String?
  var registering = false
  #if REGISTRATION
    /// Whether Continue left Welcome or Back returned to it. Nil until the person chooses.
    var welcomed: Bool?
  #endif
  /// The mailbox that is being removed.
  var removing: MailboxScope.Connection.ID?
  /// Asks about a mailbox's removal, or tells why it failed, while that may be shown.
  @ObservationIgnored var removalAlert: (alert: NSAlert, allowed: () -> Bool)?
  private var working = false
  private(set) var closed = false
  private var preservingPlace = false
  private var pendingMessage = false
  private var printing: MessagePrint?
  var composer: ComposerModel? {
    didSet { if composer != nil { inbox?.forgetLinks() } }
  }
  var moveSelection: MailboxProjection.ID?
  /// The message whose Message Zoom panel is open.
  var zooming: MailboxProjection.ID?
  /// The message whose Snooze calendar is open.
  var choosingSnooze: MailboxProjection.ID?
  /// The toolbar group that holds Snooze and More. Nil where the reader has no room for it.
  @ObservationIgnored var readerGroup: CGRect?
  private weak var previousFocus: NSResponder?
  var palette = false {
    didSet {
      guard palette != oldValue else { return }
      if palette {
        previousFocus = window.firstResponder
      } else {
        moveSelection = nil
        if let previousFocus, window.isKeyWindow { window.makeFirstResponder(previousFocus) }
        previousFocus = nil
      }
    }
  }

  /// Runs the command as `inbox` offered it for a message that was `unread`.
  func toggleRead(_ id: MailboxProjection.ID, unread: Bool, in inbox: MacInbox) {
    guard self.inbox === inbox, inbox.selectedID == id, allows(.toggleRead) else { return }
    inbox.toggleRead(id, unread: unread)
  }

  func run(_ action: MacInbox.Command) {
    guard allows(action), let inbox else { return }
    // These leave the thread, or need the Search field that the composer covers.
    if composer != nil, [.allInboxes, .drafts, .goToArchive, .search].contains(action) {
      let selection = inbox.selectedID
      Task {
        guard await finishDraft(), self.inbox === inbox, allows(action),
          action != .goToArchive || inbox.selectedID == selection
        else { return }
        inbox.run(action)
      }
    } else {
      inbox.run(action)
    }
  }

  private func openMovePicker() {
    guard allows(.moveTo), let selection = inbox?.selectedID else { return }
    moveSelection = selection
    palette = true
  }

  var shortcuts = false
  var settingsSection = "mailboxes"
  typealias TemplateExit = (@escaping () -> Void) -> Void
  @ObservationIgnored var templateExit: (() -> TemplateExit?)?
  var leaveTemplate: TemplateExit? { templateExit?() }

  /// Runs `then` once the section shows, which an edited Template can delay or prevent.
  func showSettingsSection(_ section: String, then: @escaping () -> Void = {}) {
    guard section != settingsSection else { return then() }
    let show = { [weak self] in
      self?.settingsSection = section
      then()
    }
    if let leaveTemplate { leaveTemplate(show) } else { show() }
  }

  init(_ kind: Kind, title: String, token: UUID) {
    self.kind = kind
    self.token = token
    let size: NSSize =
      switch kind {
      case .inbox: .init(width: 1280, height: 800)
      case .composer: .init(width: 760, height: 640)
      case .settings: .init(width: 900, height: 732)
      }
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    super.init()
    window.title = title
    window.identifier = .init(token.uuidString)
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.toolbarStyle = .unified
    // An empty toolbar gives the title bar its full height, where the composer draws its header.
    if kind == .composer { window.toolbar = NSToolbar() }
    window.isReleasedWhenClosed = false
    window.isRestorable = kind == .inbox
    window.isExcludedFromWindowsMenu = kind != .inbox
    if kind == .inbox { window.restorationClass = UnwiredMac.self }
    window.delegate = self
    let controller = NSHostingController(rootView: DesktopContent(host: self))
    controller.sizingOptions = []
    window.contentViewController = controller
    window.contentMinSize = NSSize(width: kind == .inbox ? 760 : 640, height: 420)
    window.setContentSize(size)
    window.center()
    connect(MacRuntime.shared.mail)
  }

  func show() {
    if window.isMiniaturized { window.deminiaturize(nil) }
    let opening = !window.isVisible
    window.makeKeyAndOrderFront(nil)
    // AppKit would otherwise focus Search, the only text field.
    if opening, kind == .settings { window.makeFirstResponder(nil) }
  }

  func connect(_ current: MacMail?) {
    guard !closed, mail !== current else { return }
    inbox?.keepFailures()
    notices.keep(current?.connections)
    if mail != nil {
      pendingMessage = false
      composer?.tearDown()
      composer = nil
      inbox?.closeReader()
      inbox = nil
      printing?.cancel()
      printing = nil
      palette = false
      shortcuts = false
      if kind == .composer { window.close(); return }
    }
    mail = current
    guard kind == .inbox, let current else { return }
    let place = try? current.place(token: token.uuidString).map {
      try JSONDecoder().decode(MacPlace.self, from: $0)
    }
    let restored = place.flatMap { current.profiles[$0.profile] == nil ? nil : $0.profile }
    select(restored ?? current.startupProfile, place: place)
    preservingPlace = place != nil && restored == nil
  }

  /// The next person to sign in must not see what this one's providers refused.
  func signedOut() {
    connect(nil)
    notices = MacNotices()
  }

  func select(_ id: String, place: MacPlace? = nil) {
    guard let mail, mail === MacRuntime.shared.mail, mail.profiles[id] != nil else { return }
    let connections = mail.connections.filter { mail.profile($0) == id }
    let outgoing = Outgoing(
      profile: id, runtime: mail.refresh, senders: mail.senders, catalog: catalog
    ) {
      [weak self, weak mail] draft in
      // Its own row must not ask about the Draft that is already open.
      guard let self, self.mail === mail, profile == id, !blocked else { return }
      Task {
        guard self.composer?.isEditing(draft) != true, await self.finishDraft(),
          self.profile == id, self.mail === mail
        else { return }
        do { try await self.openDraft(.existing(draft)) } catch { self.showFailure() }
      }
    }
    outgoing.openRefused = { [weak outgoing] draft, reason in
      Task { await outgoing?.openNextRefused? { (draft, reason) } }
    }
    outgoing.openNextRefused = { [weak self, weak mail, weak outgoing] next in
      guard let self, self.mail === mail, profile == id else { return }
      Task {
        // Another window can open the Draft while this one asks about its own.
        guard await self.finishDraft(), let (draft, reason) = await next(), self.profile == id,
          self.mail === mail
        else { return }
        do {
          try await self.openDraft(.existing(draft))
          self.composer?.explainRefusedSend(reason)
          outgoing?.explained(draft.id)
        } catch { self.showFailure() }
      }
    }
    outgoing.confirm = { [weak self] in await self?.confirm($0) == true }
    outgoing.announceSelected = { [weak self, weak mail] in
      // Signing out leaves the Profile as it was. The sheet of a question can still be key.
      guard let self, let mail, self.mail === mail, mail === MacRuntime.shared.mail, !closed,
        profile == id, window.isMainWindow
      else { return }
      announce($0)
    }
    outgoing.isCurrent = { [weak self, weak outgoing] in self?.inbox?.outgoing === outgoing }
    outgoing.openNotificationSettings = {
      let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id="
      guard let url = URL(string: pane + (Bundle.main.bundleIdentifier ?? "")) else { return }
      NSWorkspace.shared.open(url)
    }
    guard
      let next = MacInbox(
        profile: id, connections: connections, senders: mail.senders, outgoing: outgoing,
        calendar: CalendarPage(
          mail.calendars, profile: id, name: { [weak mail] in mail?.profiles.name(id) ?? "" },
          suggesting: mail.calendarAddress(in: id), catalog: catalog,
          present: { [weak self] in
            guard let self else { throw SessionFailure.cancelled }
            try await signInCalendar($0)
          }),
        restoring: place)
    else { return }
    next.share(notices)
    next.profiles = mail.profiles
    #if PILOT_TESTING
      next.updatedAt = mail.loadedAt
      next.transfer = { SampleImages() }
    #else
      next.transfer = { AppleRemoteImages() }
    #endif
    next.collections = mail.collections[id]
    next.pinsChanged = { [weak mail] in mail?.pinsChanged() }
    next.announce = outgoing.announceSelected
    next.respond = { [weak self] in self?.respond($0) }
    next.moveTo = { [weak self] in self?.openMovePicker() }
    next.compose = { [weak self] in self?.newMessage() }
    next.settings = { UnwiredMac.shared.showSettings() }
    next.manageProfiles = { UnwiredMac.shared.showProfiles() }
    let signIn = MailboxSignIn.shared
    next.signIn = MacSignIn(offers: signIn.offers, running: { signIn.signingIn }) { [weak self] in
      if let self { signIn.start($0, in: self) }
    }
    next.showProfiles = { [weak self] frame in
      guard let self, !blocked else { return }
      UnwiredMac.shared.showProfileMenu(in: self, below: frame)
    }
    next.openFailed = { [weak self] in self?.explain("messageBody.unavailable") }
    next.printMessage = { [weak self] in self?.printMessage() }
    next.exportMessage = { [weak self] in self?.printMessage(exporting: true) }
    next.showOriginal = { UnwiredMac.shared.showOriginal($0) }
    next.openCalendar = { UnwiredMac.shared.showCalendar(profile: id) }
    next.calendarSettings = { UnwiredMac.shared.openSettings("calendar") }
    next.showSnooze = { [weak self] frame in
      guard let self, !blocked else { return }
      UnwiredMac.shared.showSnooze(in: self, below: frame)
    }
    next.showZoom = { [weak self, weak next] in self?.zooming = next?.selectedID }
    next.invalidatePlace = { [weak self] in
      guard let self else { return }
      window.invalidateRestorableState()
      if pendingMessage { newMessage() }
    }
    if profile != nil { pendingMessage = false }
    preservingPlace = false
    zooming = nil
    choosingSnooze = nil
    inbox?.closeReader()
    inbox = next
    profile = id
    recover()
  }

  func switchProfile(_ id: String) {
    guard id != profile, !blocked else { return }
    Task { if await finishDraft() { select(id) } }
  }

  /// Asks for a new Profile's name and creates it without switching to it.
  func newProfile() {
    guard !blocked, let mail, mail === MacRuntime.shared.mail else { return }
    let alert = NSAlert()
    alert.messageText = catalog.text("profiles.newTitle")
    alert.informativeText = catalog.text("profiles.newMessage")
    alert.addButton(withTitle: catalog.text("profiles.create"))
    alert.addButton(withTitle: catalog.text("common.cancel")).keyEquivalent = "\u{1b}"
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
    field.placeholderString = catalog.text("profiles.name")
    field.setAccessibilityLabel(catalog.text("profiles.name"))
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    Task {
      guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
      let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { return }
      await changeProfiles(.new) { try await $0.create(name: name) }
    }
  }

  /// Runs a Profile change and explains a refused one. Returns whether it was saved.
  @discardableResult func changeProfiles(
    _ change: MacProfiles.Change, _ run: (MacProfiles) async throws -> Void
  ) async -> Bool {
    guard let mail else { return false }
    do { try await run(mail.profiles) } catch {
      guard !closed, self.mail === mail else { return false }
      let refusal = mail.profiles.refusal(change, error)
      let alert = NSAlert()
      alert.messageText = refusal.title
      alert.informativeText = refusal.message
      alert.addButton(withTitle: catalog.text("profiles.ok"))
      await alert.beginSheetModal(for: window)
      return false
    }
    return true
  }

  func windowDidBecomeKey(_ notification: Notification) {
    recover()
    // The person may return from allowing notifications in System Settings.
    Task { await inbox?.outgoing?.reload() }
  }

  private func recover() {
    guard window.isKeyWindow, let mail, let inbox, !blocked, composer == nil else { return }
    guard mail.recovery == .idle else {
      mail.recovery = .pending
      return
    }
    mail.recovery = .checking
    Task {
      defer {
        let pending = mail.recovery == .pending
        mail.recovery = .idle
        if pending, mail === MacRuntime.shared.mail { app.key?.recover() }
      }
      do {
        let drafts = mail.refresh.drafts
        for draft in try await drafts.recovered(profile: inbox.profile) {
          guard window.isKeyWindow, self.inbox === inbox, !blocked, composer == nil,
            mail === MacRuntime.shared.mail
          else { return }
          let alert = NSAlert()
          alert.messageText = catalog.text("drafts.recover.title")
          alert.informativeText = catalog.text("drafts.recover.detail")
          let restore = alert.addButton(withTitle: catalog.text("drafts.recover.restore"))
          restore.keyEquivalent = "\u{1b}"
          // Escape replaces Return as its key, so AppKit no longer draws it as the default.
          restore.tintProminence = .primary
          let discard = alert.addButton(withTitle: catalog.text("drafts.recover.discard"))
          discard.keyEquivalent = ""
          discard.hasDestructiveAction = true
          let action = await alert.beginSheetModal(for: window)
          guard self.inbox === inbox, mail === MacRuntime.shared.mail, !closed else { return }
          if action == .alertSecondButtonReturn {
            try await drafts.discardRecovery(id: draft.id, profile: inbox.profile)
          } else {
            try await openDraft(.existing(draft, restoring: true))
            break
          }
        }
      } catch {
        if self.inbox === inbox { showFailure() }
      }
    }
  }

  func savePlace() {
    guard !preservingPlace, let mail, mail === MacRuntime.shared.mail, let place = inbox?.place
    else { return }
    do { try mail.savePlace(JSONEncoder().encode(place), token: token.uuidString) } catch {
      window.invalidateRestorableState()
    }
  }

  func window(_ window: NSWindow, willEncodeRestorableState state: NSCoder) { savePlace() }

  var blocked: Bool {
    closed || working || composer?.busy == true || composer?.question == true
      || shortcuts || window.attachedSheet != nil || printing != nil || removing != nil
  }

  func allows(_ command: MacInbox.Command) -> Bool {
    !blocked && mail === MacRuntime.shared.mail && inbox?.allows(command) == true
  }

  func newMessage() {
    guard kind == .inbox, !blocked else { return }
    guard allows(.newMessage), let inbox, let sender = inbox.sender else {
      pendingMessage = true
      return
    }
    pendingMessage = false
    Task {
      guard await finishDraft(), self.inbox === inbox else { return }
      do { try await openDraft(.new(sender.message())) } catch { showFailure() }
    }
  }

  private func respond(_ kind: Draft.Response.Kind) {
    guard !blocked, let inbox, let selected = inbox.selectedID else { return }
    Task {
      guard await finishDraft(), self.inbox === inbox, selected == inbox.selectedID, !blocked else {
        return
      }
      working = true
      do {
        let (draft, reader) = try await inbox.response(kind, selection: selected) {
          AppleRemoteImages()
        }
        working = false
        defer { Task { await reader.close() } }
        guard self.inbox === inbox, selected == inbox.selectedID else { return }
        try await openDraft(.new(draft))
        guard let editor = composer, editor.draft.id == draft.id else { return }
        await editor.importForwardedFiles(draft.attachments ?? [], from: reader)
      } catch {
        working = false
        if self.inbox === inbox { explain("commands.unavailable") }
      }
    }
  }

  private func openDraft(_ source: MacMail.DraftSource) async throws {
    guard !blocked, composer == nil, let mail, mail === MacRuntime.shared.mail,
      let profile
    else { throw DraftFailure.unavailable }
    working = true
    defer { working = false }
    let editor = try await mail.composer(source, profile: profile, window: false) {
      [weak self] saved in
      guard let self else { throw DraftFailure.unavailable }
      try await self.expand(saved)
    }
    guard self.mail === mail, mail === MacRuntime.shared.mail, !closed else {
      mail.refresh.drafts.takeBack(editor.retire())
      throw DraftFailure.stale
    }
    editor.commands = { [weak self] in self?.palette.toggle() }
    composer = editor
  }

  private func expand(_ saved: DraftRevision) async throws {
    guard let mail, let profile, mail === MacRuntime.shared.mail else { throw DraftFailure.stale }
    let editor = try await mail.composer(
      .existing(saved.draft), profile: profile, window: true, expand: nil)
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

  /// Runs Google's sign-in for calendars over this window, which stays open meanwhile.
  func signInCalendar(_ signIn: @MainActor () async throws -> Void) async throws {
    #if REGISTRATION
      registering = true
      defer { registering = false }
      try await ApplicationSession.shared.perform(in: window) { _ in
        guard !closed else { throw SessionFailure.cancelled }
        try await signIn()
      }
    #else
      try await signIn()
    #endif
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    #if REGISTRATION
      if registering { return false }
    #endif
    guard !blocked else { return false }
    palette = false
    if let leaveTemplate {
      leaveTemplate { sender.close() }
      return false
    }
    guard composer != nil else { return true }
    Task {
      if await finishDraft(returning: kind == .composer) { sender.close() }
    }
    return false
  }

  func windowWillClose(_ notification: Notification) {
    closed = true
    inbox?.closeReader()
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
    alert.icon = NSImage(size: NSSize(width: 56, height: 56), flipped: false) { tile in
      NSColor.labelColor.withAlphaComponent(0.06).setFill()
      NSBezierPath(roundedRect: tile, xRadius: 12, yRadius: 12).fill()
      let style = NSImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        .applying(.init(paletteColors: [.labelColor]))
      let symbol = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)?
        .withSymbolConfiguration(style)
      if let symbol {
        let size = symbol.size
        symbol.draw(
          in: NSRect(
            x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width,
            height: size.height))
      }
      return true
    }
    for action in actions { alert.addButton(withTitle: catalog.text("drafts." + action)) }
    alert.addButton(withTitle: catalog.text("common.cancel")).keyEquivalent = "\u{1b}"
    show()
    let response = await alert.beginSheetModal(for: window)
    return response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
  }

  private func confirm(_ question: Outgoing.Question) async -> Bool {
    guard !blocked, let mail, let inbox else { return false }
    let alert = NSAlert()
    alert.messageText = question.title
    alert.informativeText = question.detail
    // Return must not send a message twice or delete one.
    let action = alert.addButton(withTitle: question.action)
    action.keyEquivalent = ""
    action.hasDestructiveAction = question.destructive
    alert.addButton(withTitle: catalog.text("common.cancel")).keyEquivalent = "\u{1b}"
    let answer = await alert.beginSheetModal(for: window)
    // The account may have connected again while the question was open.
    return answer == .alertFirstButtonReturn && !closed && self.inbox === inbox
      && self.mail === mail && mail === MacRuntime.shared.mail
  }

  private func returnDestination(_ profile: String) -> DesktopWindow? {
    let candidates = app.inboxes.filter { $0.profile == profile && $0.mail === mail && !$0.closed }
    return candidates.first { $0 === origin } ?? candidates.first
  }

  /// Window close, Profile changes and Quit all wait for the editor's last native value.
  func finishDraft(returning: Bool = false) async -> Bool {
    guard !blocked else { return false }
    palette = false
    guard let editor = composer else { return true }
    working = true
    defer { working = false }
    if returning {
      let subject =
        editor.draft.subject.isEmpty ? catalog.text("drafts.noSubject") : editor.draft.subject
      let action = await ask(
        catalog.text("drafts.return.title"),
        detail: catalog.text("drafts.return.detail", values: ["title": subject]),
        actions: ["saveDraft", "discardDraft"])
      guard action == 0 || action == 1, let profile, mail === MacRuntime.shared.mail, !closed else {
        return false
      }
      if action == 0 {
        await editor.returnToInbox(prepare: { [weak self] in
          guard let self, !self.closed, self.mail === MacRuntime.shared.mail else { return false }
          guard let destination = self.returnDestination(profile) else { return true }
          guard !destination.blocked else { throw DraftFailure.busy }
          guard let other = destination.composer else { return true }
          // The question is about the Draft open there, so that window asks it.
          let choice = await destination.ask(
            self.catalog.text("drafts.return.busyTitle"),
            detail: self.catalog.text(
              "drafts.return.busyDetail", values: ["title": other.draft.subject]),
            actions: ["return.saveOther"])
          guard !self.closed, self.mail === MacRuntime.shared.mail else { return false }
          if choice != 0 { self.show() }
          guard choice == 0, destination.composer === other,
            destination.profile == profile, destination.mail === self.mail, !destination.blocked
          else { return false }
          // Clearing the Draft here, not through `editorClosed`, keeps a recovery question
          // from taking the window before this Draft returns to it.
          destination.working = true
          await other.perform(.save)
          destination.working = false
          guard other.closed, destination.composer === other else { return false }
          destination.composer = nil
          return !self.closed && self.mail === MacRuntime.shared.mail
        }) { [weak self] saved in
          guard let self, !self.closed, self.mail === MacRuntime.shared.mail else {
            throw DraftFailure.stale
          }
          let destination = self.returnDestination(profile)
          let target = destination ?? self.app.make(.inbox)
          if destination == nil { target.select(profile) }
          guard target.profile == profile, target.mail === self.mail else {
            throw DraftFailure.stale
          }
          target.show()
          try await target.openDraft(.existing(saved.draft))
        }
      } else {
        await editor.perform(.discard)
        if editor.closed { returnDestination(profile)?.show() }
      }
    } else {
      await editor.perform(.close)
      if editor.question {
        editor.keepEditing()
        let action = await ask(
          catalog.text("drafts.saveQuestion"), detail: catalog.text("drafts.saveQuestionDetail"),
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

  private func showFailure() { explain("drafts.saveBlocked") }

  func explain(_ key: String) {
    guard !closed, window.attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = catalog.text(key)
    alert.beginSheetModal(for: window)
  }

  private func printMessage(exporting: Bool = false) {
    guard allows(.print), let inbox, let (id, html, isCurrent) = inbox.printPage else { return }
    let job = MessagePrint()
    printing = job
    job.start(
      html, window: window, subject: inbox.selectedMessage?.subject ?? "", exporting: exporting,
      valid: { [weak self] in
        guard let self else { return false }
        // An export saves the message it was asked for, even after another one opens.
        return self.inbox === inbox && self.mail === MacRuntime.shared.mail
          && (exporting || inbox.printPage?.0 == id) && isCurrent()
      }, finish: { [weak self] in self?.printing = nil })
  }
}
