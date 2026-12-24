import Foundation
import MailEngine

/// The scenes of every iPhone and iPad window that shows the account's current runtime.
public final class MobileScenes {
  private let scenes = NSHashTable<MobileScene>.weakObjects()
  // Removing a mailbox can leave no runtime for a while, so the text waits here for the
  // account's next repository, even if its window closes.
  private var unsaved = [UnsavedDraft]()
  private var adoption: DraftRepository.Adoption?

  public init() {}

  public func insert(_ scene: MobileScene) { scenes.add(scene) }

  /// Retires all windows together, so the next repository gets the newest text of a Draft that two
  /// of them show. A background window that retired later would bring back text already discarded.
  public func retire(for next: DraftRepository?) {
    unsaved += scenes.allObjects.compactMap { $0.retire() }
    scenes.removeAllObjects()
    guard let next else { return }
    adoption = next.adopt(unsaved, after: adoption)
    unsaved = []
  }

  public func signOut() {
    unsaved = []
    adoption = nil
  }
}
