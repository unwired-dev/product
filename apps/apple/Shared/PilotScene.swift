import AppleAdapters
import MailDomain
import MailEngine
import MailPresentation
import SwiftUI

// Build-only entry point. The pilot has no account, store or service configuration.
struct PilotScene: Scene {
  var body: some Scene {
    WindowGroup { EmptyView() }
  }
}
