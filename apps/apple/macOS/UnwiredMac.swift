import SwiftUI

@main
struct UnwiredMac: App {
  #if REGISTRATION
    @NSApplicationDelegateAdaptor(BackgroundEvents.self) private var events
  #endif
  #if PILOT_TESTING
    init() { PerformanceProbe.start() }
  #endif

  var body: some Scene { PilotScene() }
}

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

#if REGISTRATION
  import UserNotifications

  extension BackgroundEvents: NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
      UNUserNotificationCenter.current().delegate = self
      if Bundle.main.object(forInfoDictionaryKey: "UnwiredGmailTopic") != nil {
        NSApp.registerForRemoteNotifications()
      }
      session.activate()
    }

    func applicationDidBecomeActive(_ notification: Notification) { session.activate() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func application(
      _ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data
    ) {
      session.registered(token)
    }
    func application(
      _ application: NSApplication, didReceiveRemoteNotification payload: [String: Any]
    ) {
      push(payload) { _ in }
    }
  }
#endif
