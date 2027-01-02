import MailDomain
import MailEngine
import SwiftUI
import WebKit

/// Looks up the days that a window's messages name in its Mail Profile's calendars.
@Observable public final class DateLookup {
  struct Question: Identifiable {
    let id = UUID()
    let message: ThreadMessage
    /// What the message showed then. A draft's text can change under its dates.
    let reader: MessageReader?
    let phrase: String
    let date: MessageReader.Mention
    /// Where the phrase is in the message's text.
    let place: CGRect
  }

  /// Apart from the window's calendar, which keeps its day until the person continues there.
  let page: CalendarPage
  private let show: (CalendarDate) -> Void
  private var asked: Question?
  /// Nil once its text or the calendar is gone.
  var question: Question? {
    guard let asked, isConnected, asked.message.presentation != nil,
      asked.reader?.keepsBody == true
    else { return nil }
    return asked
  }

  init(_ calendar: CalendarPage, show: @escaping (CalendarDate) -> Void) {
    page = calendar.another()
    self.show = show
  }

  /// Without a calendar that shows events, a day would have nothing to say.
  var isConnected: Bool { page.content == .events }

  func ask(
    about phrase: some StringProtocol, _ date: MessageReader.Mention, at place: CGRect,
    in message: ThreadMessage
  ) {
    let phrase = phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    page.open = nil
    asked = Question(
      message: message, reader: message.presentation, phrase: phrase, date: date, place: place)
  }

  func close() { asked = nil }

  func continueToCalendar(_ day: CalendarDate) {
    guard question != nil else { return }
    close()
    show(day)
  }

  func asked(in message: ThreadMessage) -> Binding<Question?> {
    Binding(
      get: { self.question?.message === message ? self.question : nil },
      set: { if $0 == nil, self.asked?.message === message { self.close() } })
  }

  /// Says why a time in another zone is on `day` here.
  func note(_ question: Question, on day: CalendarDate) -> String? {
    guard let moment = question.date.moments[day] else { return nil }
    let catalog = page.catalog, zone = page.zone
    let style = Date.FormatStyle(locale: catalog.locale, calendar: page.calendar, timeZone: zone)
    return catalog.text(
      "calendar.movedDate",
      values: [
        "date": question.phrase.prefix(1).localizedUppercase + question.phrase.dropFirst(),
        "day": moment.formatted(style.weekday(.wide)), "time": catalog.clock(moment, zone: zone),
        "place": catalog.place(zone, at: moment),
      ])
  }
}

/// The day that a date names, or the days that it can mean.
private struct DateCard: View {
  let lookup: DateLookup
  let question: DateLookup.Question
  let sheet: Bool
  @State private var day: CalendarDate?
  @State private var height: CGFloat?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var page: CalendarPage { lookup.page }

  init(lookup: DateLookup, question: DateLookup.Question, sheet: Bool) {
    self.lookup = lookup
    self.question = question
    self.sheet = sheet
    let days = question.date.days
    _day = State(initialValue: days.count == 1 ? days[0] : nil)
  }

  private var title: String {
    page.opened.map(page.title) ?? day.map(page.title) ?? page.catalog.text("calendar.whichDate")
  }

  var body: some View {
    #if os(iOS)
      if sheet {
        CalendarSheet(title: title, catalog: page.catalog, spacing: 14, bottom: 25) {
          content
        }
      } else {
        card.background { ArrowlessPopover(above: nil, gap: MailSpacing.s) }
      }
    #else
      // Over the system's glass, which is too light in Dark for secondary text.
      card.presentationBackground(MailColors(scheme: scheme).panel.opacity(0.75))
    #endif
  }

  private var card: some View {
    // Many events or attendees scroll. A popover on Mac keeps its first height unless the card asks
    // for another one once its events arrive.
    ScrollView {
      content.onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(width: 360, height: height.map { min($0, 640) })
  }

  @ViewBuilder private var content: some View {
    if let day {
      DayCard(page: page, day: day, note: lookup.note(question, on: day), titled: !sheet) {
        lookup.continueToCalendar(day)
      }
      .task(id: page.reading) {
        page.day = day
        await page.observe()
      }
    } else {
      let days = question.date.days
      CardContent(
        title: sheet ? nil : title,
        note: page.catalog.text(
          days.count == 2 ? "calendar.eitherDay" : "calendar.anyDay",
          values: ["date": question.phrase])
      ) {
        VStack(spacing: 0) {
          ForEach(days, id: \.self) { day in
            if day != days.first {
              MailColors(scheme: scheme).separator.frame(height: 1)
            }
            CardRow {
              withAnimation(reduceMotion ? nil : .snappy) { self.day = day }
            } label: {
              Text(page.title(day)).font(CardFont.row).frame(minHeight: 44)
            }
          }
        }
      }
    }
  }
}

/// Shows what a date in the message means: over the text, or in a sheet on iPhone.
struct DatePresentation: ViewModifier {
  let lookup: DateLookup?
  let message: ThreadMessage
  let compact: Bool

  func body(content: Content) -> some View {
    content
      .popover(
        item: asked(sheet: false),
        attachmentAnchor: .rect(.rect(lookup?.question?.place ?? .zero)), arrowEdge: edge
      ) { question in
        if let lookup { DateCard(lookup: lookup, question: question, sheet: false) }
      }
      #if os(iOS)
        .sheet(item: asked(sheet: true)) { question in
          if let lookup { DateCard(lookup: lookup, question: question, sheet: true) }
        }
      #endif
      // What ended a question must not bring it back later.
      .onChange(of: lookup?.question == nil) { if $1 { lookup?.close() } }
  }

  private var edge: Edge {
    #if os(macOS)
      .bottom
    #else
      // Without an arrow at its top or bottom, ArrowlessPopover leaves no room for the last line.
      .trailing
    #endif
  }

  private func asked(sheet: Bool) -> Binding<DateLookup.Question?> {
    #if os(iOS)
      let sheets = compact
    #else
      let sheets = false
    #endif
    guard let lookup, sheet == sheets else { return .constant(nil) }
    return lookup.asked(in: message)
  }
}

/// A message's plain text, whose dates lead to their days.
struct DatedText: View {
  let text: AttributedString
  let lookup: DateLookup?
  let message: ThreadMessage
  @State private var dates = [MessageReader.Mention]()
  @Environment(\.colorScheme) private var scheme

  #if os(iOS)
    /// A finger needs more than a short date, as WebKit gives a link in a document.
    private let reach = MailSpacing.s
  #else
    private let reach = 0.0
  #endif

  private struct Mark: TextAttribute { let index: Int }
  private struct Place: Identifiable {
    struct ID: Hashable { let date: Int, part: Int }
    let id: ID
    let box: CGRect
    let baseline: CGFloat
  }
  private struct Source: Equatable {
    let text: AttributedString
    let marks: Bool
  }

  var body: some View {
    // A new text comes before its own dates.
    let ranges = lookup == nil ? [] : dates.map { range($0) }
    marked(ranges.compactMap(\.self).count == ranges.count ? ranges.compactMap(\.self) : [])
      // The dots that WebKit draws under a date in a document. The system's own are dashes of 3 points.
      .backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
        GeometryReader { proxy in
          Path { path in
            for place in places(layouts, in: proxy) {
              let y = place.baseline.rounded() + 3.5
              path.move(to: CGPoint(x: place.box.minX.rounded(), y: y))
              path.addLine(to: CGPoint(x: place.box.maxX, y: y))
            }
          }
          .stroke(MailColors(scheme: scheme).secondary, style: StrokeStyle(lineWidth: 1, dash: [1]))
        }
      }
      .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
        if let lookup, !dates.isEmpty {
          GeometryReader { proxy in
            ForEach(places(layouts, in: proxy)) { place in
              let date = dates[place.id.date]
              let phrase = range(date).map { String(text[$0].characters) } ?? ""
              Button {
                lookup.ask(about: phrase, date, at: place.box, in: message)
              } label: {
                Color.clear.contentShape(Rectangle().inset(by: -reach))
              }
              .buttonStyle(.plain).accessibilityLabel(phrase)
              // A date that goes on to the next line is still one.
              .accessibilityHidden(place.id.part > 0)
              #if os(macOS)
                .pointerStyle(.link).focusable(place.id.part == 0, interactions: .activate)
              #endif
              .frame(width: place.box.width, height: place.box.height)
              .offset(x: place.box.minX, y: place.box.minY)
            }
          }
        }
      }
      .task(id: Source(text: text, marks: lookup != nil)) {
        guard lookup != nil, let reader = message.presentation,
          let received = message.row.message.received
        else { return dates = [] }
        let found = await reader.dates(in: String(text.characters), received: received)
        if !Task.isCancelled { dates = found }
      }
  }

  private func range(_ date: MessageReader.Mention) -> Range<AttributedString.Index>? {
    Range(NSRange(date.range), in: text)
  }

  private func marked(_ ranges: [Range<AttributedString.Index>]) -> Text {
    guard !ranges.isEmpty else { return Text(text) }
    var result = Text(AttributedString()), start = text.startIndex
    for (index, range) in ranges.enumerated() {
      let before = Text(AttributedString(text[start..<range.lowerBound]))
      let mark = Text(AttributedString(text[range])).customAttribute(Mark(index: index))
      result = Text(joined: "\(result)\(before)\(mark)")
      start = range.upperBound
    }
    return Text(joined: "\(result)\(Text(AttributedString(text[start...])))")
  }

  private func places(_ layouts: Text.LayoutKey.Value, in proxy: GeometryProxy) -> [Place] {
    var parts = [Int: Int]()
    return layouts.flatMap { item in
      let origin = proxy[item.origin]
      return item.layout.flatMap { line in
        line.compactMap { run -> Place? in
          guard let index = run[Mark.self]?.index, dates.indices.contains(index) else { return nil }
          defer { parts[index, default: 0] += 1 }
          return Place(
            id: .init(date: index, part: parts[index, default: 0]),
            box: run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y),
            baseline: run.typographicBounds.origin.y + origin.y)
        }
      }
    }
  }
}

extension Text {
  /// The parts hold the sender's own words, which no catalog translates.
  fileprivate init(joined parts: LocalizedStringKey) { self.init(parts) }
}

/// The message whose document marks its dates, and where they lead.
public struct DateMarks {
  let lookup: DateLookup
  let message: ThreadMessage
}

extension EnvironmentValues {
  /// Nil while the dates in the message's document lead nowhere.
  @Entry public var dateMarks: DateMarks?
}

/// Marks the dates in a message's document and reports the one that a person chooses. Only the app
/// supplies code, which runs in WebKit's isolated world.
public final class DocumentDates: NSObject, WKScriptMessageHandler {
  private static let handler = "messageDate"
  private weak var view: WKWebView?
  private var loaded = false
  private var marked = false
  private var found = [(phrase: String, date: MessageReader.Mention)]()
  private var work: Task<Void, Never>?
  public var marks: DateMarks? { didSet { refresh() } }

  public func attach(to view: WKWebView) {
    self.view = view
    view.configuration.userContentController.add(
      self, contentWorld: .defaultClient, name: Self.handler)
  }

  public func stop() {
    work?.cancel()
    view?.configuration.userContentController.removeScriptMessageHandler(
      forName: Self.handler, contentWorld: .defaultClient)
  }

  /// Call once the document has loaded and its links are offered.
  public func load() {
    loaded = true
    refresh()
  }

  private func refresh() {
    guard loaded, marked != (marks != nil) else { return }
    marked.toggle()
    work = Task { [marks, work] in
      await work?.value
      guard !Task.isCancelled else { return }
      if let marks { await mark(for: marks.message) } else { await clear() }
    }
  }

  private func clear() async {
    found = []
    _ = try? await view?.callAsyncJavaScript(
      """
      for (const mark of document.querySelectorAll('unwired-date')) {
        mark.replaceWith(...mark.childNodes);
      }
      """, contentWorld: .defaultClient)
  }

  private func mark(for message: ThreadMessage) async {
    guard let reader = message.presentation, let received = message.row.message.received,
      let text = try? await view?.callAsyncJavaScript(
        """
        // The text as it shows, with a line for each block. A quotation is one empty quoted line,
        // because its dates count from another day.
        let text = '';
        const nodes = globalThis.dateNodes = [];
        const walk = (element) => {
          const pre = /^(pre|break-spaces)/.test(getComputedStyle(element).whiteSpace);
          for (const node of element.childNodes) {
            if (text.length > 100000) return;
            if (node.nodeType === Node.TEXT_NODE) {
              nodes.push([node, text.length]);
              text += pre ? node.data : node.data.replace(/\\s/g, ' ');
            }
            if (node.nodeType !== Node.ELEMENT_NODE) continue;
            const { display, visibility } = getComputedStyle(node);
            if (display === 'none' || visibility === 'hidden') continue;
            if (node.matches('br')) text += '\\n';
            else if (node.matches('blockquote')) text += '\\n>\\n';
            else if (node.matches('img, [data-remote]')) text += ' ';
            else {
              const edge = ['inline', 'contents'].includes(display) ? '' : '\\n';
              text += edge;
              walk(node);
              text += edge;
            }
          }
        };
        walk(document.body);
        return text;
        """, contentWorld: .defaultClient) as? String
    else { return }
    let dates = await reader.dates(in: text, received: received)
    guard !Task.isCancelled, !dates.isEmpty else { return }
    let source = text as NSString
    found = dates.map { (source.substring(with: NSRange($0.range)), $0) }
    _ = try? await view?.callAsyncJavaScript(
      """
      // Secondary text, or a fainter shade of a color that the sender chose.
      const ink = getComputedStyle(document.body).color;
      const line = (element) => 'cursor: pointer; text-decoration: underline dotted 1px ' + (
        getComputedStyle(element).color === ink
          ? 'light-dark(#4f4f54, #b0b0b5)' : 'color-mix(in srgb, currentColor 70%, transparent)'
      ) + ' !important; text-underline-offset: 3px';
      // From the end, so that the places before a mark stay where they were.
      for (let index = ranges.length - 1; index >= 0; index -= 1) {
        const [start, end] = ranges[index];
        const parts = dateNodes.filter(([node, at]) => at < end && at + node.length > start);
        // A link leads where its sender meant.
        if (parts.some(([node]) => !node.isConnected || node.parentElement.closest('a[data-link]')))
          continue;
        const marks = parts.reverse().map(([node, at]) => {
          const from = Math.max(0, start - at), to = Math.min(node.length, end - at);
          const part = from ? node.splitText(from) : node;
          if (to - from < part.length) part.splitText(to - from);
          // Not an element that a sender's own styles can name.
          const mark = document.createElement('unwired-date');
          part.replaceWith(mark);
          mark.append(part);
          mark.style.cssText = mark.dataset.line = line(mark);
          mark.onclick = () => {
            const { left, top, width, height } = mark.getClientRects()[0];
            const page = document.documentElement.getBoundingClientRect();
            webkit.messageHandlers[name].postMessage(
              [index, left, top, width, height, left - page.left, top - page.top]);
          };
          return mark;
        });
        // A date in several styles is still one control.
        const first = marks.at(-1);
        first.role = 'button';
        first.tabIndex = 0;
        first.ariaLabel = labels[index];
        first.onkeydown = (event) => {
          if (event.key !== 'Enter' && event.key !== ' ') return;
          event.preventDefault();
          first.click();
        };
      }
      """,
      arguments: [
        "ranges": dates.map { [$0.range.lowerBound, $0.range.upperBound] },
        "labels": found.map(\.phrase), "name": Self.handler,
      ], contentWorld: .defaultClient)
  }

  public func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let view, let marks, let values = message.body as? [Double], values.count == 7,
      let choice = Int(exactly: values[0]), found.indices.contains(choice)
    else { return }
    var box = CGRect(x: values[1], y: values[2], width: values[3], height: values[4])
    #if os(iOS)
      // A pinch enlarges the page inside the view.
      let page = view.scrollView
      box.origin = CGPoint(x: values[5], y: values[6])
      box = box.applying(.init(scaleX: page.zoomScale, y: page.zoomScale))
        .offsetBy(dx: -page.contentOffset.x, dy: -page.contentOffset.y)
    #endif
    marks.lookup.ask(about: found[choice].phrase, found[choice].date, at: box, in: marks.message)
  }
}
