import MailDomain
import SwiftUI

/// A day's events beside what named it, and the details of the one that was chosen there.
struct DayCard: View {
  let page: CalendarPage
  let day: CalendarDate
  var note: String?
  /// iPhone's sheet names the day and the event in its own title, and has its own margins.
  var titled = true
  let showDay: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let colors = MailColors(scheme: scheme)
    if let opened = page.opened {
      EventDetails(page: page, event: opened, titled: titled)
        .padding(.horizontal, titled ? MailSpacing.l : 0).padding(.vertical, titled ? 14 : 0)
    } else {
      let events = page.events(on: day)
      CardContent(title: titled ? page.title(day) : nil, note: note) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(events) { event in
            if event.id != events.first?.id { colors.separator.frame(height: 1) }
            CardRow {
              page.open = event.id
            } label: {
              row(event, colors: colors)
            }
            .accessibilityLabel(page.spoken(event, on: day))
          }
          if events.isEmpty || page.isIncomplete(on: day) {
            Text(page.summary(of: day)).font(CardFont.row).foregroundStyle(colors.secondary)
              .frame(minHeight: 44)
          }
        }
        Button(action: showDay) {
          Text(page.catalog.text("calendar.showDay")).font(CardFont.detail.weight(.semibold))
            .foregroundStyle(colors.ink).frame(maxWidth: .infinity, minHeight: 44)
            .background(colors.quiet, in: .rect(cornerRadius: 18)).contentShape(.rect)
        }
        .buttonStyle(.plain)
      }
    }
  }

  private func row(_ event: CalendarEvent, colors: MailColors) -> some View {
    HStack(spacing: MailSpacing.m) {
      RoundedRectangle(cornerRadius: 2).fill(page.calendar(of: event)?.tint ?? .gray)
        .frame(width: 4).padding(.vertical, 10)
      VStack(alignment: .leading, spacing: CardFont.leading) {
        Text(page.title(event)).font(CardFont.row).lineLimit(2)
        Text(page.time(event, on: day)).font(CardFont.detail).foregroundStyle(colors.secondary)
      }
      .padding(.vertical, 10)
    }
    .frame(minHeight: 54)
  }
}

/// The frames' 17, 15 and 13 points, and a 17-point symbol.
enum CardFont {
  #if os(macOS)
    static let title = Font.title2.weight(.semibold), row = Font.title3, detail = Font.body
    static let symbol = Font.title2
    /// The Mac's 15 points take a line of 19 points, and the frames' one of 18.
    static let leading: CGFloat = -1
  #else
    static let title = Font.headline, row = Font.subheadline, detail = Font.footnote
    static let symbol = Font.body
    static let leading: CGFloat = 0
  #endif
}

/// What a card says above its rows.
struct CardContent<Rows: View>: View {
  /// Nil in iPhone's sheet.
  let title: String?
  let note: String?
  @ViewBuilder let rows: Rows
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let colors = MailColors(scheme: scheme)
    VStack(alignment: .leading, spacing: MailSpacing.m) {
      if let title {
        Text(title).font(CardFont.title).frame(minHeight: 23).accessibilityAddTraits(.isHeader)
      }
      if let note {
        Text(note).font(CardFont.detail).foregroundStyle(colors.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      rows
    }
    .frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(colors.primary)
    .padding(.horizontal, title == nil ? 0 : MailSpacing.l)
    .padding(.top, title == nil ? 0 : MailSpacing.m)
    .padding(.bottom, title == nil ? 0 : MailSpacing.l)
  }
}

/// A row that leads further into its card.
struct CardRow<Label: View>: View {
  let action: () -> Void
  @ViewBuilder let label: Label
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Button(action: action) {
      HStack(spacing: MailSpacing.m) {
        label.frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.forward").font(CardFont.symbol).accessibilityHidden(true)
          .foregroundStyle(MailColors(scheme: scheme).ink)
      }
      .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }
}
