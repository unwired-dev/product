import MailDomain
import Synchronization

/// What one opening of a message may still transfer, and the remote images it has. Both outlast a
/// reader that the message gives up away from the screen.
package final class RemoteImageAllowance: Sendable {
  /// The encoded size of the images kept together for messages away from the screen.
  package static let keptLimit = 20 * 1024 * 1024

  private struct State {
    var transfer: (any RemoteImages)?
    var attempts = 0
    var refused = Set<String>()
    var images = [String: ReaderImage]()
  }
  private let state = Mutex(State())

  package init() {}

  package var bytes: Int { state.withLock { $0.images.values.reduce(0) { $0 + $1.bytes } } }
  package func forget() { state.withLock { $0.images = [:] } }

  func image(_ url: String) -> ReaderImage? { state.withLock { $0.images[url] } }
  func keep(_ image: ReaderImage, for url: String) { state.withLock { $0.images[url] = image } }
  func refuse(_ url: String) { state.withLock { _ = $0.refused.insert(url) } }

  /// Counts one more transfer, or returns nil when this opening may not ask for the image.
  func attempt(_ url: String, making transfer: () -> any RemoteImages) -> (any RemoteImages)? {
    state.withLock { state in
      guard !state.refused.contains(url), state.attempts < 20 else { return nil }
      state.attempts += 1
      let current = state.transfer ?? transfer()
      state.transfer = current
      return current
    }
  }
}
