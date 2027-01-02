import MailPresentation
import SwiftUI

@main
struct UnwiredMobile: App {
  #if REGISTRATION
    @UIApplicationDelegateAdaptor(BackgroundEvents.self) private var events
    @Environment(\.scenePhase) private var phase
  #endif

  init() { TopBarGlass.install() }

  var body: some Scene {
    WindowGroup {
      #if REGISTRATION || PILOT_TESTING
        MobileWindow()
      #else
        EmptyView()
      #endif
    }
    #if REGISTRATION
      .onChange(of: phase, initial: true) {
        if phase == .active { events.retryFailed() }
        if phase == .active && UIApplication.shared.isProtectedDataAvailable {
          events.session.activate()
        } else {
          events.session.suspend()
        }
      }
    #endif
  }
}

#if REGISTRATION
  import BackgroundTasks
  import MailDomain
  import MailEngine
  import UserNotifications

  extension BackgroundEvents: UIApplicationDelegate {
    private static let refresh = "dev.unwired.mail.gmail-freshness"
    private static let delivery = "dev.unwired.mail.outbox"

    func application(
      _ application: UIApplication,
      didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
      UNUserNotificationCenter.current().delegate = self
      if Bundle.main.object(forInfoDictionaryKey: "UnwiredGmailTopic") != nil {
        application.registerForRemoteNotifications()
      }
      for id in [Self.refresh, Self.delivery] {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
          MainActor.assumeIsolated { self.run(task) }
        }
        schedule(id)
      }
      return true
    }

    func application(
      _ application: UIApplication, didDiscardSceneSessions sessions: Set<UISceneSession>
    ) {
      for window in sessions { session.discarded(window: window.persistentIdentifier) }
    }

    private func schedule(_ id: String) {
      // Detached, because BackgroundTasks says not to submit from the main thread, which this
      // target's default isolation would otherwise run it on.
      Task.detached(priority: .utility) {
        let request = BGProcessingTaskRequest(identifier: id)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: 900)
        do { try await BGTaskScheduler.shared.submitTaskRequest(request) } catch {
          await self.unscheduled(id, error)
        }
      }
    }

    private func unscheduled(_ id: String, _ error: any Error) {
      // Turning off Background App Refresh is the person's choice, not a failure.
      let allowed = UIApplication.shared.backgroundRefreshStatus == .available
      failed(id, allowed ? error : SessionFailure.declined) { self.schedule(id) }
    }

    private func run(_ task: BGTask) {
      schedule(task.identifier)
      let delivery = task.identifier == Self.delivery
      let opportunity = Opportunity.start {
        if delivery { return await self.session.deliver() ? .synchronized : .failed }
        return await self.session.wake(route: nil)
      } complete: { result in
        task.setTaskCompleted(success: result != .failed)
      }
      task.expirationHandler = { Task { @MainActor in opportunity.finish(.failed) } }
    }

    func application(
      _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data
    ) {
      session.registered(token)
    }

    func application(
      _ application: UIApplication,
      didFailToRegisterForRemoteNotificationsWithError error: any Error
    ) {
      failed("push", error) { application.registerForRemoteNotifications() }
    }

    func application(
      _ application: UIApplication, didReceiveRemoteNotification payload: [AnyHashable: Any],
      fetchCompletionHandler complete: @escaping (UIBackgroundFetchResult) -> Void
    ) {
      push(payload) { outcome in
        switch outcome {
        case .failed: complete(.failed)
        case .ignored: complete(.noData)
        case .synchronized: complete(.newData)
        }
      }
    }

    func applicationProtectedDataWillBecomeUnavailable(_ application: UIApplication) {
      // The window retains its editor across lock, but prompts and previews must not survive it.
      session.assistance?.cancel()
      session.mobile.lock()
      session.suspend(locked: true)
    }
    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
      session.mobile.unlock()
      if application.applicationState == .active { session.activate() }
    }
  }
#endif
