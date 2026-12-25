import Foundation
import MailDomain
import PrivateInbox
import UserNotifications

extension AppleSession: NotificationOperations {
  private static var previewsEnabled: Bool {
    guard let choice = UserDefaults.standard.object(forKey: "dev.unwired.notification-previews")
    else {
      return true  // ADR 0077
    }
    return choice as? Bool == true
  }

  // A replaced mailbox, a Draft that changed meanwhile and turned off notifications are expected,
  // so each keeps a failure that error reporting leaves out.
  private func notify<T>(_ work: () async throws -> T) async throws -> T {
    do { return try await work() } catch PrivateInboxError.mailboxInvalidated {
      throw MailboxFailure.invalidated
    } catch {
      // The system refuses with a code outside `UNError.Code` without permission, so ask for it.
      if error is UNError, await !notificationSettings().authorized {
        throw SessionFailure.declined
      }
      return try await run { throw error }
    }
  }

  public func notificationSettings() async -> NotificationSettings {
    let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    return (
      status == .authorized || status == .provisional, Self.previewsEnabled,
      UserDefaults.standard.string(forKey: "dev.unwired.notification-badge") == "inbox"
    )
  }

  public func notificationChoice(
    in scope: MailboxScope, change: (enabled: Bool, version: Int)? = nil
  )
    async throws -> (address: String, enabled: Bool, version: Int)
  {
    guard let epoch = scope.connection.epoch, let profile = scope.profile else {
      throw SessionFailure.unavailable
    }
    return try await run {
      let access = try vault.drafts(account: scope.account.id)
      let choice = try await access.notificationChoice(
        connection: scope.connection.id.rawValue, epoch: epoch,
        generation: scope.generation, profile: profile, change: change)
      let address = try access.receivingAddress(
        connection: scope.connection.id.rawValue,
        generation: scope.generation, epoch: epoch)
      return (address, choice.enabled, choice.version)
    }
  }

  public func setBadge(_ count: Int, account: String) async throws {
    try await notify {
      try await vault.drafts(account: account).withNotificationAccess {
        try await UNUserNotificationCenter.current().setBadgeCount(count)
      }
    }
  }

  // Withdraw sensitive reminders even if the Draft store cannot be read to reschedule them.
  public static func withdrawReminderPreviews() async {
    let center = UNUserNotificationCenter.current()
    let prefix = "send-reminder.preview."
    let pending = await center.pendingNotificationRequests()
    center.removePendingNotificationRequests(
      withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) })
    let delivered = await center.deliveredNotifications()
    center.removeDeliveredNotifications(
      withIdentifiers: delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) })
  }

  public static func withdrawNotifications(_ connection: MailboxScope.Connection.ID?) {
    let center = UNUserNotificationCenter.current()
    guard let connection else {
      center.removeAllPendingNotificationRequests()
      center.removeAllDeliveredNotifications()
      Task { try? await center.setBadgeCount(0) }
      return
    }
    Task {
      let pending = await center.pendingNotificationRequests()
      center.removePendingNotificationRequests(
        withIdentifiers: pending.filter {
          $0.content.userInfo["connection"] as? String == connection.rawValue
        }.map(\.identifier))
      let delivered = await center.deliveredNotifications()
      center.removeDeliveredNotifications(
        withIdentifiers: delivered.filter {
          $0.request.content.userInfo["connection"] as? String == connection.rawValue
        }.map(\.request.identifier))
    }
  }

  public func post(
    in scope: MailboxScope, previews: Bool, archive: String, read: String,
    alerts: (NotificationRules) -> MailBatch?
  ) async throws {
    guard let epoch = scope.connection.epoch, let profile = scope.profile else { return }
    let connection = scope.connection.id.rawValue
    let account = scope.account.id
    try await notify {
      let access = try vault.drafts(account: account)
      let rules = try await access.notificationRules(
        connection: connection, epoch: epoch,
        generation: scope.generation, profile: profile)
      guard rules.enabled else { return }
      try await access.withNotificationAccess {
        let local = try await vault.openPreferences(.inbox, account: account)
        guard let batch = alerts((rules.enabled, local.document, rules.published)),
          !batch.alerts.isEmpty, batch.permitted(.now)
        else { return }
        let center = UNUserNotificationCenter.current()
        let category = "new-mail." + connection
        var categories = await center.notificationCategories().filter { $0.identifier != category }
        categories.insert(
          UNNotificationCategory(
            identifier: category,
            actions: [
              UNNotificationAction(
                identifier: "archive", title: archive, options: .authenticationRequired,
                icon: UNNotificationActionIcon(systemImageName: "archivebox")),
              UNNotificationAction(
                identifier: "read", title: read, options: .authenticationRequired,
                icon: UNNotificationActionIcon(systemImageName: "envelope.open")),
            ], intentIdentifiers: []))
        center.setNotificationCategories(categories)
        var sound: UNNotificationSound?
        if badges(profile: profile) { sound = await Self.newMailSound() }
        var refused: (any Error)?
        for alert in batch.alerts {
          try Task.checkCancellation()
          let held = try vault.mailbox(account: account, connection: connection, profile: profile)
          guard held.epoch == epoch, held.generation == scope.generation,
            !previews || Self.previewsEnabled
          else { break }
          let content = UNMutableNotificationContent()
          content.title = alert.title
          content.body = alert.body
          content.sound = sound
          content.categoryIdentifier = category
          content.threadIdentifier = profile
          content.userInfo = [
            "account": account, "connection": connection, "epoch": epoch, "message": alert.message,
          ]
          guard batch.permitted(.now) else { break }
          do {
            try await center.add(
              UNNotificationRequest(
                identifier: connection + "." + alert.message,
                content: content, trigger: nil))
          } catch { refused = refused ?? error }
        }
        if let refused { throw refused }
      }
    }
  }

  /// Shows how new mail notifies, with this device's sound. A new sample replaces the last one.
  public static func postSample(title: String, body: String) async throws {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = await newMailSound()
    try await UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: "sample", content: content, trigger: nil))
  }

  private static func newMailSound() async -> UNNotificationSound? {
    guard let name = UserDefaults.standard.string(forKey: "dev.unwired.notification-sound") else {
      return .default
    }
    if name == "none" { return nil }
    #if os(macOS)
      if let file = await installedSound(name + ".aiff") {
        return UNNotificationSound(named: UNNotificationSoundName(file))
      }
    #endif
    return .default
  }

  #if os(macOS)
    // Copies a system sound where notifications can play it, off the main actor.
    @concurrent nonisolated private static func installedSound(_ file: String) async -> String? {
      let manager = FileManager.default
      let system = URL(filePath: "/System/Library/Sounds")
      guard (try? manager.contentsOfDirectory(atPath: system.path))?.contains(file) == true else {
        return nil
      }
      let sounds = URL.libraryDirectory.appending(path: "Sounds", directoryHint: .isDirectory)
      let destination = sounds.appending(path: file)
      if !manager.fileExists(atPath: destination.path) {
        do {
          try manager.createDirectory(at: sounds, withIntermediateDirectories: true)
          try manager.copyItem(at: system.appending(path: file), to: destination)
        } catch { return nil }
      }
      return file
    }
  #endif

  public func reminders(account: String) async throws -> StoredPreferences {
    try await notify { try await vault.drafts(account: account).reminders() }
  }

  public func schedule(
    _ alerts: [ReminderAlert], account: String, previews: Bool,
    draftRevision: Int, reminderRevision: Int,
    permitted: ([ReminderAlert], String?) -> [ReminderAlert]
  ) async throws {
    try await notify {
      try await vault.drafts(account: account).withNotificationAccess {
        try await vault.checkNotificationRevisions(
          account: account, drafts: draftRevision,
          reminders: reminderRevision)
        let local = try await vault.openPreferences(.inbox, account: account)
        let alerts = permitted(alerts, local.document)
        let center = UNUserNotificationCenter.current()
        let wanted = previews && !Self.previewsEnabled ? Set<String>() : Set(alerts.map(\.id))
        func stale(_ id: String) -> Bool {
          id.hasPrefix("send-reminder.") && !wanted.contains(id)
        }
        center.removePendingNotificationRequests(
          withIdentifiers: await center.pendingNotificationRequests().map(\.identifier).filter(
            stale))
        center.removeDeliveredNotifications(
          withIdentifiers: await center.deliveredNotifications().map(\.request.identifier).filter(
            stale))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        var refused: (any Error)?
        for alert in alerts {
          try Task.checkCancellation()
          guard !previews || Self.previewsEnabled else { break }
          let due = Date(timeIntervalSince1970: Double(alert.dueAt) / 1000)
          guard due > .now else { continue }
          let components = utc.dateComponents(
            [.timeZone, .year, .month, .day, .hour, .minute, .second], from: due)
          let content = UNMutableNotificationContent()
          content.title = alert.title
          content.body = alert.body
          content.sound = .default
          content.threadIdentifier = alert.profile
          content.userInfo = ["account": account, "draft": alert.draft.rawValue]
          do {
            try await center.add(
              UNNotificationRequest(
                identifier: alert.id, content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)))
          } catch { refused = refused ?? error }
        }
        if let refused { throw refused }
      }
    }
  }
}
