import MailEngine
import Observation

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

/// When opening a message marks it read: its Mail Profile's Mark as Read choice (#4387).
public struct ReadOnOpen {
  public typealias Reading = PreferenceStore.Choice.Reading
  let choice: (_ profile: String) async throws -> Reading
  let presence: AppPresence?
  let delay: Duration

  init(
    presence: AppPresence? = nil, delay: Duration = .seconds(2),
    choice: @escaping (_ profile: String) async throws -> Reading
  ) {
    self.choice = choice
    self.presence = presence
    self.delay = delay
  }

  /// The choice the account's storage holds.
  public init(_ store: PreferenceStore) {
    self.init { profile in
      guard
        case .markRead(let reading) = try await store.selection(.markRead, profile: profile).choice
      else { return .immediately }
      return reading
    }
  }

  /// Without storage, as in the synthetic pilot, opening marks immediately.
  public static let immediately = ReadOnOpen { _ in .immediately }
}

/// Whether the app is in front, and how often it left, for After 2 seconds.
@Observable final class AppPresence {
  private(set) var active: Bool
  private(set) var departures = 0

  init(active: Bool) { self.active = active }

  static let shared: AppPresence = {
    #if os(iOS)
      let presence = AppPresence(active: UIApplication.shared.applicationState == .active)
      let changes = [
        (UIApplication.didBecomeActiveNotification, true),
        (UIApplication.willResignActiveNotification, false),
      ]
    #else
      let presence = AppPresence(active: NSApplication.shared.isActive)
      let changes = [
        (NSApplication.didBecomeActiveNotification, true),
        (NSApplication.didResignActiveNotification, false),
      ]
    #endif
    for (name, active) in changes {
      // Posted on the main thread. The shared presence lasts as long as the app.
      _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { presence.update(active) }
      }
    }
    return presence
  }()

  func update(_ active: Bool) {
    if self.active && !active { departures += 1 }
    self.active = active
  }
}
