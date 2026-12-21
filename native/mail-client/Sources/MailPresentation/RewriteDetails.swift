#if os(iOS)
  import MailEngine
  import SwiftUI

  struct ReviewNote: View {
    let symbol: String
    let text: String
    let regular: Bool
    var warning = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      HStack(alignment: .firstTextBaseline, spacing: regular ? 6.9 : MailSpacing.s) {
        Image(systemName: symbol).frame(width: regular ? 14 : 16)
          .foregroundStyle(warning ? colors.warning : colors.secondary)
          .accessibilityHidden(true)
        Text(verbatim: text)
          .fontWeight(warning ? .semibold : .regular)
          .foregroundStyle(warning ? colors.primary : colors.secondary)
      }
      .font(.footnote)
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
      VStack(alignment: .leading, spacing: regular ? (details.changes.isEmpty ? 4.6 : 9.2) : 6) {
        if !details.changes.isEmpty {
          ReviewNote(
            symbol: "exclamationmark.triangle.fill",
            text: catalog.text("assistance.detailsDiffer", count: details.changes.count),
            regular: regular, warning: true)
          if regular && !type.isAccessibilitySize {
            ViewThatFits(in: .horizontal) {
              comparison(table: true).frame(minWidth: 760)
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
          .padding(.vertical, 6)
        } else {
          Text(catalog.text("assistance.comparison"))
        }
        ForEach(changes.enumerated(), id: \.element.id) { index, change in
          if table || index > 0 { colors.separator.frame(height: 1) }
          row(change, table: table).padding(.vertical, table ? 8 : 5)
        }
      }
      .font(.footnote).lineHeight(.multiple(factor: 16 / 13))
      .foregroundStyle(colors.secondary)
      .padding(.horizontal, table ? 13.8 : MailSpacing.m)
      .padding(.top, table ? 4.6 : 6).padding(.bottom, table ? 4.6 : 2)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(colors.content, in: .rect(cornerRadius: table ? 9.2 : MailRadius.menu))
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
            .font(.subheadline).lineHeight(.multiple(factor: 18 / 15))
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
      HStack(alignment: .top, spacing: 9.2) {
        Text(verbatim: detail).frame(width: 147.2, alignment: .leading)
        Text(verbatim: original).frame(width: 193.2, alignment: .leading)
          .font(status == nil ? .footnote.weight(.semibold) : .subheadline)
          .foregroundStyle(status == nil ? colors.secondary : colors.primary)
        Text(verbatim: result).frame(width: 209.3, alignment: .leading)
          .font(status == nil ? .footnote.weight(.semibold) : .subheadline)
          .foregroundStyle(status == nil ? colors.secondary : colors.primary)
        Text(verbatim: status ?? "").foregroundStyle(colors.warning)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.footnote.weight(.semibold)).lineHeight(.multiple(factor: 18 / 15))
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
#endif
