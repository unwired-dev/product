#if PILOT_TESTING
  import SwiftUI

  private struct WindowPreview: View {
    let kind: DesktopWindow.Kind
    @State private var host: DesktopWindow?

    var body: some View {
      ZStack { if let host { DesktopContent(host: host) } }
        // The app's own windows hide the title that Xcode's preview window draws.
        .toolbar(removing: .title)
        .task {
          MacRuntime.shared.start()
          host = UnwiredMac.shared.make(kind)
        }
        .onDisappear {
          host?.window.close()
          host = nil
        }
    }
  }

  #Preview("Inbox", traits: .fixedLayout(width: 1280, height: 800)) {
    WindowPreview(kind: .inbox)
  }
  #Preview("Settings", traits: .fixedLayout(width: 900, height: 732)) {
    WindowPreview(kind: .settings)
  }
#endif
