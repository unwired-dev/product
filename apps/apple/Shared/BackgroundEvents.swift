#if REGISTRATION
  import AppleAdapters
  import MailDomain
  import MailEngine
  import UserNotifications
  #if os(iOS)
    import MailPresentation
    import UIKit
  #endif

  final class BackgroundEvents: NSObject, UNUserNotificationCenterDelegate {
    let session = ApplicationSession.shared
    // System requests that failed, by name. A launch makes every request again.
    private var failed: [String: () -> Void] = [:]

    func failed(_ name: String, _ error: any Error, retry: @escaping () -> Void) {
      session.reporting.record(AppleSession.sessionFailure(error))
      failed[name] = retry
    }

    /// Makes each failed system request again at the next foreground.
    func retryFailed() {
      let requests = failed.values
      failed = [:]
      for request in requests { request() }
    }

    nonisolated func userNotificationCenter(
      _ center: UNUserNotificationCenter,
      willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
      [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
      _ center: UNUserNotificationCenter,
      didReceive response: UNNotificationResponse,
      withCompletionHandler completion: @escaping @Sendable () -> Void
    ) {
      let info = response.notification.request.content.userInfo
      #if os(iOS)
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
          let destination = MailDestination(notification: info)
        {
          let target = response.targetScene
          Task { @MainActor in
            self.session.mobile.enqueue(destination, for: target)
            completion()
          }
          return
        }
      #endif
      guard let account = info["account"] as? String,
        let connection = (info["connection"] as? String).flatMap(MailboxScope.Connection.ID.init),
        let epoch = info["epoch"] as? String, let message = info["message"] as? String,
        !account.isEmpty, !epoch.isEmpty, !message.isEmpty,
        ["archive", "read"].contains(response.actionIdentifier)
      else { return completion() }
      let action: RefreshCoordinator.Action =
        response.actionIdentifier == "archive" ? .archive : .read
      Task { @MainActor in
        Opportunity.start {
          await self.session.perform(
            action, account: account, connection: connection, epoch: epoch, message: message)
          return .synchronized
        } complete: { _ in
          completion()
        }
      }
    }

    func push(
      _ payload: [AnyHashable: Any], complete: @escaping (RefreshCoordinator.Result) -> Void
    ) {
      guard payload["provider"] as? String == "gmail",
        let route = payload["routeId"] as? String, !route.isEmpty
      else { return complete(.ignored) }
      Opportunity.start {
        await self.session.wake(route: route)
      } complete: {
        complete($0)
      }
    }
  }

  // The host must settle even if a provider ignores cancellation.
  final class Opportunity {
    private var work: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var complete: ((RefreshCoordinator.Result) -> Void)?

    @discardableResult static func start(
      _ operation: @escaping () async -> RefreshCoordinator.Result,
      complete: @escaping (RefreshCoordinator.Result) -> Void
    ) -> Opportunity {
      let opportunity = Opportunity()
      opportunity.complete = complete
      opportunity.timeout = Task {
        do { try await Task.sleep(for: .seconds(25)) } catch { return }
        opportunity.finish(.failed)
      }
      opportunity.work = Task { opportunity.finish(await operation()) }
      return opportunity
    }

    func finish(_ result: RefreshCoordinator.Result) {
      guard let complete else { return }
      self.complete = nil
      timeout?.cancel()
      work?.cancel()
      complete(result)
    }
  }
#endif
