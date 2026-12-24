import MailEngine
import SwiftUI

/// The iPad frames draw the Mac's checks this much larger, in the next text styles.
private nonisolated enum ReviewScale {
  #if os(macOS)
    static let factor: CGFloat = 1
    static let note = Font.subheadline
    static let summary = Font.callout
    static let value = Font.body
    static let row: CGFloat = 13 / 11
    static let (headerBottom, rowPadding): (CGFloat, CGFloat) = (4, 7)
    static let table: CGFloat = 620
    // Long statuses wrap in their column instead of giving up the table.
    static let ideal: CGFloat? = 620
  #else
    static let factor = MailScale.ipadList
    static let note = Font.footnote
    static let summary = Font.footnote
    static let value = Font.subheadline
    static let row: CGFloat = 18 / 15
    static let (headerBottom, rowPadding): (CGFloat, CGFloat) = (6, 8)
    static let table: CGFloat = 760
    static let ideal: CGFloat? = nil
  #endif
}

struct ReviewNote: View {
  let symbol: String
  let text: String
  let regular: Bool
  var warning = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let colors = MailColors(scheme: scheme)
    HStack(alignment: .firstTextBaseline, spacing: regular ? 6 * ReviewScale.factor : MailSpacing.s)
    {
      Image(systemName: symbol).frame(width: regular ? 12 * ReviewScale.factor : 16)
        .foregroundStyle(warning ? colors.warning : colors.secondary)
        .accessibilityHidden(true)
      Text(verbatim: text)
        .fontWeight(warning ? .semibold : .regular)
        .foregroundStyle(warning ? colors.primary : colors.secondary)
    }
    .font(warning ? ReviewScale.summary : ReviewScale.note)
    .lineHeight(.multiple(factor: regular ? 16 / 13 : 18 / 13))
  }
}

struct RewriteDetails: View {
  let details: DraftDetailCheck
  let catalog: InterfaceCatalog
  let regular: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var type
  private var colors: MailColors { MailColors(scheme: scheme) }

  var body: some View {
    VStack(
      alignment: .leading,
      spacing: regular ? (details.changes.isEmpty ? 4 : 8) * ReviewScale.factor : 6
    ) {
      if !details.changes.isEmpty {
        ReviewNote(
          symbol: "exclamationmark.triangle.fill",
          text: catalog.text("assistance.detailsDiffer", count: details.changes.count),
          regular: regular, warning: true)
        if regular && !type.isAccessibilitySize {
          ViewThatFits(in: .horizontal) {
            comparison(table: true)
              .frame(minWidth: ReviewScale.table, idealWidth: ReviewScale.ideal)
            comparison(table: false)
          }
        } else {
          comparison(table: false)
        }
      }
      if !details.kept.isEmpty || details.changes.isEmpty {
        ReviewNote(
          symbol: "text.badge.checkmark",
          text: details.kept.isEmpty
            ? catalog.text("assistance.noDetails")
            : catalog.text(
              "assistance.detailsKept",
              values: ["details": details.kept.joined(separator: " · ")]),
          regular: regular)
      }
      ReviewNote(
        symbol: "info.circle", text: catalog.text("assistance.detailsOnly"),
        regular: regular)
    }
  }

  private var changes: [DraftDetailCheck.Change] {
    // Keep reading order within each group. Show replacements before omissions and additions.
    let order: [DraftDetailCheck.Status] = [.changed, .uncertain, .removed, .added]
    return order.flatMap { status in details.changes.filter { $0.status == status } }
  }

  private func comparison(table: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if table {
        columns(
          detail: catalog.text("assistance.detailColumn"),
          original: catalog.text("assistance.originalColumn"),
          result: catalog.text("assistance.resultColumn"), status: nil
        )
        .padding(.top, 6).padding(.bottom, ReviewScale.headerBottom)
      } else {
        Text(catalog.text("assistance.comparison"))
      }
      ForEach(changes.enumerated(), id: \.element.id) { index, change in
        if table || index > 0 { colors.separator.frame(height: 1) }
        row(change, table: table).padding(.vertical, table ? ReviewScale.rowPadding : 5)
      }
    }
    .font(ReviewScale.note).lineHeight(.multiple(factor: 16 / 13))
    .foregroundStyle(colors.secondary)
    .padding(.horizontal, table ? 12 * ReviewScale.factor : MailSpacing.m)
    .padding(.top, table ? 4 * ReviewScale.factor : 6).padding(
      .bottom, table ? 4 * ReviewScale.factor : 2
    )
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      colors.content, in: .rect(cornerRadius: table ? 8 * ReviewScale.factor : MailRadius.menu))
  }

  private func row(_ change: DraftDetailCheck.Change, table: Bool) -> some View {
    let kind = catalog.text("assistance.detail." + change.kind.rawValue)
    let detail =
      change.label.map {
        catalog.text("assistance.detailNamed", values: ["detail": kind, "text": $0])
      } ?? kind
    let missing = catalog.text("assistance.noDetail")
    let original = change.original ?? missing
    let result = change.result ?? missing
    let status = statusText(change, compact: !table)
    return Group {
      if table {
        columns(detail: detail, original: original, result: result, status: status)
      } else {
        VStack(alignment: .leading, spacing: 2) {
          let layout =
            type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading))
            : AnyLayout(HStackLayout(alignment: .top))
          layout {
            Text(verbatim: detail).frame(maxWidth: .infinity, alignment: .leading)
            Text(status).foregroundStyle(colors.warning).layoutPriority(1)
          }.fontWeight(.semibold)
          Text(
            catalog.text(
              "assistance.detailChange",
              values: ["original": original, "result": result])
          )
          .font(ReviewScale.value).lineHeight(.multiple(factor: 18 / 15))
          .foregroundStyle(colors.primary)
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      catalog.text(
        "assistance.detailRow",
        values: [
          "detail": detail, "original": original, "result": result, "status": status,
        ]))
  }

  private func columns(detail: String, original: String, result: String, status: String?)
    -> some View
  {
    HStack(alignment: .top, spacing: 8 * ReviewScale.factor) {
      Text(verbatim: detail).frame(width: 128 * ReviewScale.factor, alignment: .leading)
      Text(verbatim: original).frame(width: 168 * ReviewScale.factor, alignment: .leading)
        .font(status == nil ? ReviewScale.note.weight(.semibold) : ReviewScale.value)
        .foregroundStyle(status == nil ? colors.secondary : colors.primary)
      Text(verbatim: result).frame(width: 182 * ReviewScale.factor, alignment: .leading)
        .font(status == nil ? ReviewScale.note.weight(.semibold) : ReviewScale.value)
        .foregroundStyle(status == nil ? colors.secondary : colors.primary)
      Group {
        #if os(macOS)
          let size = NSFont.preferredFont(forTextStyle: .subheadline).pointSize
          FilledText(
            text: status ?? "", color: colors.warning,
            font: .systemFont(ofSize: size, weight: .semibold), spacing: 0,
            lineHeight: size * ReviewScale.row)
        #else
          Text(verbatim: status ?? "").foregroundStyle(colors.warning)
        #endif
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(ReviewScale.note.weight(.semibold))
    .lineHeight(.multiple(factor: ReviewScale.row))
  }

  private func statusText(_ change: DraftDetailCheck.Change, compact: Bool) -> String {
    switch (change.kind, change.status) {
    case (.link, .changed):
      catalog.text(
        compact ? "assistance.linkChangedCompact" : "assistance.detailStatus.linkChanged")
    case (_, .uncertain):
      catalog.text(
        compact
          ? "assistance.uncertainCompact"
          : "assistance.detailStatus.uncertain." + change.kind.rawValue)
    default: catalog.text("assistance.detailStatus." + change.status.rawValue)
    }
  }
}
