/// The same Safari page levels as mail-core's messageZooms. Only the device default persists.
public struct MessageZoom: Equatable {
  public static let levels = [50, 75, 85, 100, 115, 125, 150, 175, 200, 250, 300]
  static let defaultKey = "UnwiredMessageZoom"
  public let percent: Int

  public init(_ stored: Int) {
    percent = Self.levels.contains(stored) ? stored : 100
  }

  var smaller: Self? { Self.levels.last { $0 < percent }.map(Self.init) }
  var larger: Self? { Self.levels.first { $0 > percent }.map(Self.init) }
}

#if os(macOS)
  import SwiftUI

  /// The content of the popover that More ▸ Message Zoom… opens.
  public struct MacZoomPanel: View {
    private let inbox: MacInbox
    private let run: (MacInbox.Command) -> Void
    @AppStorage(MessageZoom.defaultKey) private var stored = 100
    @Environment(\.colorScheme) private var scheme
    private var colors: MailColors { MailColors(scheme: scheme) }

    public init(inbox: MacInbox, run: @escaping (MacInbox.Command) -> Void) {
      self.inbox = inbox
      self.run = run
    }

    public var body: some View {
      let zoom = inbox.shownZoom
      let values = ["value": String(zoom.percent)]
      VStack(alignment: .leading, spacing: 10) {
        Text(inbox.catalog.text("reading.zoomTitle", values: values))
          .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Text(inbox.catalog.text("reading.zoomResets")).foregroundStyle(colors.secondary)
        VStack(spacing: 0) {
          row(.zoomIn, "⌘+").overlay(alignment: .top) { rule }
          row(.zoomOut, "⌘−").overlay(alignment: .top) { rule }
          row(.actualSize, "⌘0")
        }.background(colors.quiet, in: .rect(cornerRadius: 10))
        Button {
          stored = zoom.percent
        } label: {
          Text(inbox.catalog.text("reading.zoomAll", values: values))
            .padding(.horizontal, 12).frame(minHeight: 28)
            .background(colors.quiet, in: .rect(cornerRadius: 6)).contentShape(Rectangle())
        }
        .disabled(!inbox.zoomable || zoom == MessageZoom(stored))
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 6)
      }
      .font(.body).buttonStyle(.plain).foregroundStyle(colors.primary)
      .padding(20).frame(width: 300)
    }

    private var rule: some View { colors.separator.frame(height: 1).padding(.horizontal, 12) }

    private func row(_ command: MacInbox.Command, _ keys: String) -> some View {
      Button {
        run(command)
      } label: {
        HStack {
          Text(inbox.catalog.text("reading." + command.rawValue))
          Spacer()
          Text(keys).foregroundStyle(colors.secondary).accessibilityHidden(true)
        }.padding(.horizontal, 12).frame(minHeight: 40).contentShape(Rectangle())
      }.disabled(!inbox.allows(command))
    }
  }
#endif

#if os(iOS)
  import SwiftUI

  extension EnvironmentValues {
    @Entry public var receivedMessageScale: CGFloat = 1
  }

  /// Keep the native menu and popover on the same toolbar item as the window resizes.
  struct ReaderMore<Actions: View>: View {
    let scene: MobileScene
    let anchor: UIView
    let formatted: Bool
    @ViewBuilder let actions: () -> Actions
    @AppStorage("UnwiredMessageZoom") private var stored = 100
    @State private var showing = false
    @Environment(\.colorScheme) private var scheme

    private var zoom: MessageZoom { scene.inbox.messageZoom ?? MessageZoom(stored) }

    var body: some View {
      let inbox = scene.inbox
      let selected = inbox.selection
      Menu(scene.catalog.text("message.more"), systemImage: "ellipsis") {
        Group {
          actions()
          Section {
            Button {
              showing = true
            } label: {
              Label(scene.catalog.text("reading.zoomMenu"), systemImage: "plus.magnifyingglass")
              Text(scene.catalog.text("reading.percent", values: ["value": String(zoom.percent)]))
            }.disabled(!formatted)
          }
        }
        // The system draws the symbols in this color, and the titles in its own.
        .tint(MailColors(scheme: scheme).secondary)
      }
      .popover(isPresented: $showing) {
        ZoomPanel(catalog: scene.catalog, zoom: zoom, compact: scene.compact) { level in
          guard inbox === scene.inbox, selected == inbox.selection, formatted else { return }
          inbox.messageZoom = level
        } save: {
          guard inbox === scene.inbox, selected == inbox.selection, formatted else { return }
          stored = zoom.percent
        }
        .background { ArrowlessPopover(above: scene.compact, reader: anchor) }
        .presentationCompactAdaptation(.popover)
      }
      .onChange(of: formatted) { if !formatted { showing = false } }
    }
  }

  private struct ZoomPanel: View {
    let catalog: InterfaceCatalog
    let zoom: MessageZoom
    let compact: Bool
    let change: (MessageZoom) -> Void
    let save: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    private var colors: MailColors { MailColors(scheme: scheme) }
    private var inset: CGFloat { compact ? 16 : 14 }

    var body: some View {
      // The largest text sizes are taller than the popover can be.
      ViewThatFits(in: .vertical) {
        panel
        ScrollView { panel }
      }
    }

    private var panel: some View {
      let values = ["value": String(zoom.percent)]
      return VStack(alignment: .leading, spacing: 10) {
        Text(catalog.text("reading.zoomTitle", values: values))
          .font(.headline).lineHeight(.multiple(factor: 22 / 17))
          .accessibilityAddTraits(.isHeader)
        Text(catalog.text("reading.zoomResets"))
          .font(.subheadline).lineHeight(.multiple(factor: 20 / 15))
          .foregroundStyle(colors.secondary)
        VStack(spacing: 0) {
          row("reading.zoomIn", zoom.larger)
          Divider().padding(.horizontal, inset)
          row("reading.zoomOut", zoom.smaller)
          Divider().padding(.horizontal, inset)
          row("reading.actualSize", MessageZoom(100))
        }
        .background(colors.quiet, in: .rect(cornerRadius: compact ? 17 : 11.5))
        Button(action: save) {
          Text(catalog.text("reading.zoomAll", values: values))
            .font(.body.weight(.semibold)).foregroundStyle(colors.ink)
            .lineLimit(!compact && typeSize <= .large ? 1 : nil)
            .minimumScaleFactor(0.85)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(colors.quiet, in: .rect(cornerRadius: 24))
            .contentShape(.rect(cornerRadius: 24))
        }
        .buttonStyle(.plain)
      }
      .foregroundStyle(colors.primary)
      .padding(.vertical, 20).padding(.horizontal, compact ? 20 : 16)
      .frame(width: compact ? 300 : 274)
    }

    private func row(_ key: String, _ target: MessageZoom?) -> some View {
      Button {
        if let target { change(target) }
      } label: {
        Text(catalog.text(key))
          .font(compact ? .body : .subheadline).padding(.vertical, 6)
          .frame(maxWidth: .infinity, minHeight: compact ? 52 : 46, alignment: .leading)
          .padding(.horizontal, inset).contentShape(Rectangle())
      }
      .buttonStyle(.plain).disabled(target == nil || target == zoom)
    }
  }
#endif
