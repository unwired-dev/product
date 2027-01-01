import MailDomain
import MessageDocument
import MessageEditor
import SwiftUI

extension SlashMenu {
  private static let blocks: [(kind: Draft.Block.Kind, icon: String, marker: String)] = [
    (.paragraph, "textformat", ""), (.heading1, "H1", "#"), (.heading2, "H2", "##"),
    (.heading3, "H3", "###"), (.bulleted, "list.bullet", "-"),
    (.numbered, "list.number", "1."), (.quote, "text.quote", ">"),
    (.code, "curlybraces", "```"),
  ]

  /// The block styles, Attach File and the Writing tools on offer.
  static func commands(writing: [WritingCommand], catalog: InterfaceCatalog) -> [Command] {
    let styles = blocks.map { kind, _, marker in
      let title = catalog.text(
        kind == .paragraph ? "drafts.slashMenu.text" : "drafts.blocks." + kind.rawValue)
      return Command(
        id: .block(kind), title: title,
        announcement: marker.isEmpty
          ? title
          : catalog.text("drafts.slashMenu.marked", values: ["title": title, "marker": marker]))
    }
    let others =
      [("attachFile", catalog.text("drafts.slashMenu.attachFile"))]
      + writing.map { ($0.id, $0.title(catalog)) }
    return styles + others.map { Command(id: .host($0), title: $1, announcement: $1) }
  }

  fileprivate static func icon(_ kind: Draft.Block.Kind) -> String {
    blocks.first { $0.kind == kind }?.icon ?? ""
  }
}

#if os(iOS)
  private extension SlashMenu.Command {
    var kind: Draft.Block.Kind? {
      if case .block(let kind) = id { kind } else { nil }
    }

    var writing: WritingCommand? {
      if case .host(let name) = id { WritingCommand(id: name) } else { nil }
    }

    func symbol(in scheme: ColorScheme) -> String {
      writing?.symbol(in: scheme) ?? kind.map(SlashMenu.icon) ?? "paperclip"
    }

    var heading: String? {
      if writing != nil { return nil }
      return kind == nil ? "drafts.slashMenu.insert" : "drafts.slashMenu.basicBlocks"
    }

    func startsGroup(after previous: Self) -> Bool {
      guard let writing, let prior = previous.writing else { return heading != previous.heading }
      return !WritingCommand.groups.contains { $0.contains(writing) && $0.contains(prior) }
    }
  }

  struct BodyAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
      value = nextValue() ?? value
    }
  }

  struct SlashPanel: View {
    /// Identifies a row's button to scroll to. The id from `ForEach` also names the row's
    /// separator and heading, so scrolling to it can leave the button out of view.
    private nonisolated struct Target: Hashable { let row: SlashMenu.Command.ID }

    let editor: DocumentEditor
    let catalog: InterfaceCatalog
    let menu: SlashMenu
    let origin: CGPoint
    let size: CGSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var contentHeight: CGFloat = 0
    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let width = min(320, max(0, size.width - 16))
      // The iPad frames hang the menu lower and nearer the caret than the iPhone frames.
      let regular = sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad
      let gap: CGFloat = regular ? 9 : 0
      let x = min(max(8, origin.x - (regular ? 2 : 8)), size.width - width - 8)
      let caret = menu.caret.offsetBy(dx: origin.x, dy: origin.y)
      // The body can scroll the caret out of view.
      let top = min(max(0, caret.minY), size.height)
      let bottom = min(max(0, caret.maxY), size.height)
      let below = size.height - bottom - 8 - gap
      let above = top - 8
      let limit = min(420, contentHeight > 0 ? contentHeight : 420)
      // Scroll below the caret while four rows fit. Above it the menu would cover the text.
      let flip = below < min(limit, 212) && above > below
      let height = max(0, min(limit, flip ? above : below))
      ScrollView {
        VStack(spacing: 0) {
          ForEach(menu.rows.enumerated(), id: \.element.id) { i, row in
            if i == 0 || row.startsGroup(after: menu.rows[i - 1]) {
              if i > 0 {
                if row.writing != nil {
                  colors.separator.frame(height: 1).padding(.horizontal, MailSpacing.s)
                    .padding(.vertical, 5)
                } else {
                  Divider().padding(.vertical, 6)
                }
              }
              if let heading = row.heading {
                Text(catalog.text(heading))
                  .font(.footnote).foregroundStyle(colors.secondary)
                  .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                  .padding(.horizontal, 17).accessibilityAddTraits(.isHeader)
              }
            }
            let selected = menu.highlight == row.id
            Button {
              editor.selectSlash(menu, id: row.id)
            } label: {
              HStack(spacing: 10) {
                Group {
                  let symbol = row.symbol(in: scheme)
                  if symbol.hasPrefix("H") {
                    Text(verbatim: symbol).font(.caption.weight(.semibold))
                  } else {
                    Image(systemName: symbol).font(.subheadline)
                  }
                }
                .foregroundStyle(
                  selected
                    ? colors.accentOnFill
                    : row.kind == .paragraph ? colors.secondary : colors.primary
                )
                .frame(minWidth: 25, alignment: .leading).accessibilityHidden(true)
                Text(row.title)
                Spacer()
              }
              .padding(.horizontal, 17).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(selected ? colors.accentOnFill : colors.primary)
            .background(selected ? colors.accent : .clear, in: .rect(cornerRadius: 14))
            .accessibilityLabel(row.announcement)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .id(Target(row: row.id))
          }
        }.scrollTargetLayout().padding(.horizontal, 8)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height + 16
          } action: {
            contentHeight = $0
          }
      }
      .contentMargins(.vertical, 8, for: .scrollContent)
      .scrollPosition($position)
      // Follows the highlight's place, which a filter can change while the row stays the same.
      .onChange(of: menu.rows.firstIndex { $0.id == menu.highlight }) { showHighlight() }
      .onChange(of: height) {
        // The keyboard and rotation resize the menu.
        if menu.highlight != nil { showHighlight() }
      }
      .frame(width: width, height: height)
      .glassEffect(.regular.tint(colors.glassTint), in: .rect(cornerRadius: 24))
      .offset(x: x, y: flip ? top - height : bottom + gap)
    }

    private func showHighlight() {
      if let id = menu.highlight, id != menu.rows[0].id {
        position.scrollTo(id: Target(row: id))
      } else {
        position.scrollTo(edge: .top)
      }
    }
  }
#endif
