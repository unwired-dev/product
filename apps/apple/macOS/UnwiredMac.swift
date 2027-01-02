import AppKit
import AppleAdapters
import MailPresentation
import Observation
#if REGISTRATION
  import UserNotifications
#endif

@main
final class UnwiredMac: NSObject, NSApplicationDelegate, NSWindowRestoration {
  static let shared = UnwiredMac()
  let catalog = InterfaceCatalog()
  private(set) var windows: [DesktopWindow] = []
  private var originals: [SourceWindow] = []
  private var quitting = false
  private var number = 0
  #if REGISTRATION
    let events = BackgroundEvents()
  #endif

  static func main() {
    #if PILOT_TESTING
      PerformanceProbe.start()
    #endif
    let app = NSApplication.shared
    app.delegate = shared
    app.setActivationPolicy(.regular)
    app.run()
  }

  static func applyAppearance(_ value: String?) {
    switch value {
    case "light": NSApp.appearance = NSAppearance(named: .aqua)
    case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
    default: NSApp.appearance = nil
    }
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    Self.applyAppearance(UserDefaults.standard.string(forKey: "UnwiredAppearance"))
    #if PILOT_TESTING
      if let override = ProcessInfo.processInfo.environment["UNWIRED_MAC_APPEARANCE"] {
        Self.applyAppearance(override)
      }
    #endif
    NSWindow.allowsAutomaticWindowTabbing = false
    installMenus()
    watchEscape()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    #if REGISTRATION
      UNUserNotificationCenter.current().delegate = events
      if Bundle.main.object(forInfoDictionaryKey: "UnwiredGmailTopic") != nil {
        NSApp.registerForRemoteNotifications()
      }
    #endif
    MacRuntime.shared.start()
    if inboxes.isEmpty { showInbox() }
    NSApp.activate()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    showInbox()
    return false
  }

  static func restoreWindow(
    withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder,
    completionHandler: @escaping (NSWindow?, (any Error)?) -> Void
  ) {
    guard let token = UUID(uuidString: identifier.rawValue),
      !shared.windows.contains(where: { $0.token == token })
    else { return completionHandler(nil, nil) }
    #if REGISTRATION
      if case .setup = MacRuntime.shared.registration, !shared.inboxes.isEmpty {
        return completionHandler(nil, nil)
      }
    #endif
    completionHandler(shared.make(.inbox, token: token).window, nil)
  }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !quitting, !windows.contains(where: { $0.blocked }) else { return .terminateCancel }
    for host in windows {
      if let leave = host.leaveTemplate {
        // Resume Quit only after Save succeeds or the user explicitly discards the edit.
        host.show()
        // Outside the main queue, whose tasks could not run while `terminate` waits for the save.
        leave { RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } } }
        return .terminateCancel
      }
    }
    windows.forEach { $0.savePlace() }
    quitting = true
    Task {
      var ready = true
      for host in windows where host.composer != nil {
        if !(await host.finishDraft()) { ready = false; break }
        if host.kind == .composer { host.window.close() }
      }
      #if REGISTRATION
        if ready, !(await MacRuntime.shared.saveUnsaved()) { ready = await quitsWithoutSaving() }
      #endif
      quitting = false
      sender.reply(
        toApplicationShouldTerminate: ready
          && windows.allSatisfy { !$0.blocked && $0.composer == nil && $0.leaveTemplate == nil })
    }
    return .terminateLater
  }

  #if REGISTRATION
    /// No window shows the text that could not be saved, so the app asks.
    private func quitsWithoutSaving() async -> Bool {
      let alert = NSAlert()
      alert.messageText = catalog.text("drafts.quit.title")
      alert.informativeText = catalog.text("drafts.quit.detail")
      alert.addButton(withTitle: catalog.text("common.cancel")).keyEquivalent = "\u{1b}"
      let quit = alert.addButton(withTitle: catalog.text("drafts.quit.action"))
      quit.keyEquivalent = ""
      quit.hasDestructiveAction = true
      // Outside the main queue, which a modal alert would hold.
      return await withCheckedContinuation { answer in
        RunLoop.main.perform(inModes: [.default, .modalPanel]) {
          MainActor.assumeIsolated {
            answer.resume(returning: alert.runModal() == .alertSecondButtonReturn)
          }
        }
      }
    }
  #endif

  func applicationWillTerminate(_ notification: Notification) { MacRuntime.shared.stop() }

  var inboxes: [DesktopWindow] { windows.filter { $0.kind == .inbox } }
  /// The focused window. An open Message Zoom panel takes the focus but leaves its window's
  /// commands on.
  var key: DesktopWindow? {
    let focused = NSApp.keyWindow
    return windows.first {
      $0.window === focused || ($0.zooming != nil && $0.window === focused?.parent)
    }
  }

  func make(_ kind: DesktopWindow.Kind, token: UUID = UUID()) -> DesktopWindow {
    if kind == .inbox { number += 1 }
    let title: String
    switch kind {
    case .inbox: title = catalog.text("native.windowTitle", values: ["number": String(number)])
    case .composer: title = catalog.text("native.newMessageTitle")
    case .settings: title = catalog.text("native.settingsTitle")
    }
    let host = DesktopWindow(kind, title: title, token: token)
    if let previous = windows.last?.window {
      host.window.cascadeTopLeft(
        from: NSPoint(x: previous.frame.minX + 22, y: previous.frame.maxY - 22))
    }
    windows.append(host)
    return host
  }

  func remove(_ host: DesktopWindow) { windows.removeAll { $0 === host } }

  /// Opens the message's source, or brings forward the window that already shows it.
  func showOriginal(_ source: MacMessageSource) {
    let open = originals.first { $0.source.id == source.id }
    let host =
      open
      ?? SourceWindow(source, title: catalog.text("reading.original.title")) { [weak self] host in
        self?.originals.removeAll { $0 === host }
      }
    if open == nil {
      if let previous = originals.last?.window ?? NSApp.keyWindow {
        host.window.cascadeTopLeft(
          from: NSPoint(x: previous.frame.minX + 22, y: previous.frame.maxY - 22))
      }
      originals.append(host)
    }
    if host.window.isMiniaturized { host.window.deminiaturize(nil) }
    host.window.makeKeyAndOrderFront(nil)
  }

  @discardableResult func showInbox() -> DesktopWindow {
    let host = inboxes.first ?? make(.inbox)
    host.show()
    return host
  }

  /// Opens the Profile's calendar in a window of its own.
  func showCalendar(profile: String) {
    // Another device may have removed the Profile while the menu was open.
    guard MacRuntime.shared.mail?.profiles[profile] != nil else { return }
    let host = make(.inbox)
    host.select(profile, place: .calendar(of: profile))
    host.show()
  }

  private var settingsWindow: DesktopWindow {
    windows.first { $0.kind == .settings } ?? make(.settings)
  }

  @objc func showSettings() { settingsWindow.show() }

  func showMailboxes(then: @escaping () -> Void) {
    let host = settingsWindow
    host.show()
    host.showSettingsSection("mailboxes", then: then)
  }

  func showProfiles() { openSettings("profiles") }

  func openSettings(_ section: String) {
    let host = settingsWindow
    host.showSettingsSection(section)
    host.show()
  }
}

#if REGISTRATION
  extension UnwiredMac {
    func applicationDidBecomeActive(_ notification: Notification) {
      events.session.refresh?.becomeActive()
      events.retryFailed()
      events.session.activate()
    }
    func applicationDidResignActive(_ notification: Notification) {
      events.session.refresh?.resignActive()
    }
    func application(_ application: NSApplication, open urls: [URL]) {
      for url in urls { _ = AppleSession.handleRedirect(url) }
    }
    func application(
      _ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data
    ) {
      events.session.registered(token)
    }
    func application(
      _ application: NSApplication,
      didFailToRegisterForRemoteNotificationsWithError error: any Error
    ) {
      events.failed("push", error) { application.registerForRemoteNotifications() }
    }
    func application(
      _ application: NSApplication, didReceiveRemoteNotification payload: [String: Any]
    ) {
      events.push(payload) { _ in }
    }
  }
#endif

#if PILOT_TESTING
  // Use the maintained WindowProbe clock and event format. Only one ping can be outstanding.
  enum PerformanceProbe {
    private static let log = ProcessInfo.processInfo.environment["UNWIRED_LIFECYCLE_PATH"]
      .flatMap { FileHandle(forWritingAtPath: $0) }

    static func record(_ event: String, _ uptime: Double = now(), _ milliseconds: Double = 0) {
      let line = #"{"event":"\#(event)","uptime":\#(uptime),"milliseconds":\#(milliseconds)}"#
      log?.write(Data((line + "\n").utf8))
    }

    static func start() {
      guard let log else { return }
      log.seekToEndOfFile()
      record("launch")
      _ = NotificationCenter.default.addObserver(
        forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main
      ) { _ in MainActor.assumeIsolated { record("did-finish-launching") } }
      NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
        record(event.type == .leftMouseUp ? "mouse-up" : "mouse-down", event.timestamp * 1000)
        return event
      }
      // The pilot's stall probe times the main actor from outside it, so it must inherit nothing
      // from the main actor: a stalled main actor would otherwise also stop the probe's clock.
      Task.detached {
        while !Task.isCancelled {
          let start = now()
          await MainActor.run {
            let delay = now() - start
            if delay >= 100 { record("stall", start, delay) }
          }
          try? await Task.sleep(for: .milliseconds(10))
        }
      }
    }

    nonisolated static func now() -> Double {
      Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6
    }
  }
#endif
