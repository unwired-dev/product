#if os(macOS)
  import SwiftUI

  struct MenuAnchor: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
  }

  enum MacMenuLabel {
    /// The frame's thin check. AppKit draws a symbol in its own heavier weight, so this is an image.
    /// AppKit positions the text after the check's image, including its leading inset.
    static let check = checkImage(inset: 0)
    static let readingCheck = checkImage(inset: 6)

    private static func checkImage(inset: CGFloat) -> NSImage {
      let symbol = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 8.5, weight: .regular))
      let image = NSImage(size: NSSize(width: 7 + inset, height: 10), flipped: false) { _ in
        guard let symbol else { return false }
        symbol.draw(
          in: NSRect(
            origin: NSPoint(x: inset - 1, y: (10 - symbol.size.height) / 2), size: symbol.size))
        return true
      }
      image.isTemplate = true
      return image
    }

    static func title(_ name: String, line: String?, detail: NSColor, highlighted: Bool)
      -> NSAttributedString
    {
      // The frame's rows are 40pt, and the addresses start 4pt after the heading.
      func paragraph(_ height: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 4
        style.headIndent = 4
        style.minimumLineHeight = height
        return style
      }
      let title = NSMutableAttributedString(
        string: name,
        attributes: [.font: NSFont.menuFont(ofSize: 13), .paragraphStyle: paragraph(18)])
      if let line {
        title.append(
          NSAttributedString(
            string: "\n" + line,
            attributes: [
              .font: NSFont.systemFont(ofSize: 11),
              .foregroundColor: highlighted ? .selectedMenuItemTextColor : detail,
              .paragraphStyle: paragraph(16), .baselineOffset: 1,
            ]))
      }
      return title
    }
  }
#endif
