#if os(macOS)
  import SwiftUI

  /// Picker discards the explanatory lines. Let AppKit track a two-line menu over the value.
  public struct MacMarkReadMenu: View {
    private let label: String
    private let row: MarkReadSettings.Row
    private let catalog: InterfaceCatalog
    @Environment(\.colorScheme) private var scheme
    @State private var anchor = NSView()

    public init(label: String, row: MarkReadSettings.Row, catalog: InterfaceCatalog) {
      self.label = label
      self.row = row
      self.catalog = catalog
    }

    public var body: some View {
      let colors = MailColors(scheme: scheme)
      let value = catalog.text("markRead." + row.choice.rawValue)
      let open = {
        let choices = Choices(row: row, catalog: catalog, detail: NSColor(colors.secondary))
        // NSMenu holds its target and delegate weakly while tracking.
        withExtendedLifetime(choices) { choices.show(in: anchor) }
      }
      Button(action: open) {
        HStack(spacing: MailSpacing.m) {
          Text(value).fontWeight(.medium)
          Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
            .frame(width: 16, height: 16).background(colors.control, in: .circle)
            .accessibilityHidden(true)
        }.frame(minHeight: 40).contentShape(.rect)
      }
      .buttonStyle(.plain)
      .background { MenuAnchor(view: anchor) }
      .accessibilityRepresentation {
        Menu(label) {
        } primaryAction: {
          open()
        }
        .accessibilityValue(value)
      }
    }

    final class Choices: NSObject, NSMenuDelegate {
      let menu = NSMenu()
      let row: MarkReadSettings.Row
      let catalog: InterfaceCatalog
      let detail: NSColor

      init(row: MarkReadSettings.Row, catalog: InterfaceCatalog, detail: NSColor) {
        self.row = row
        self.catalog = catalog
        self.detail = detail
        super.init()
        menu.delegate = self
        menu.minimumWidth = 268
        for choice in [MarkReadSettings.Reading.immediately, .afterTwoSeconds, .manually] {
          let item = menu.addItem(
            withTitle: catalog.text("markRead." + choice.rawValue),
            action: #selector(choose(_:)), keyEquivalent: "")
          item.target = self
          item.representedObject = choice
          item.onStateImage = MacMenuLabel.readingCheck
          item.state = choice == row.choice ? .on : .off
        }
        self.menu(menu, willHighlight: nil)
      }

      func show(in anchor: NSView) {
        let selected = menu.items.first { $0.state == .on }
        let point = NSPoint(x: anchor.bounds.maxX + 28 - menu.size.width, y: anchor.bounds.maxY)
        menu.popUp(positioning: selected, at: point, in: anchor)
      }

      func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for option in menu.items {
          guard let choice = option.representedObject as? MarkReadSettings.Reading else { continue }
          // AppKit mirrors the entire attributed string into title, including the detail.
          option.attributedTitle = MacMenuLabel.title(
            catalog.text("markRead." + choice.rawValue),
            line: catalog.text("markRead." + choice.rawValue + "Detail"),
            detail: detail, highlighted: option === item)
        }
      }

      @objc private func choose(_ item: NSMenuItem) {
        if let choice = item.representedObject as? MarkReadSettings.Reading { row.choose(choice) }
      }
    }
  }
#endif
