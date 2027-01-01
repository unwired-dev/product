import MailDomain
import MailEngine
import SwiftUI

/// What a search says about the mail servers it asks, beside the matches themselves.
struct SearchStatus {
  struct Note: Identifiable {
    let id: MailboxScope
    let text: String
  }

  /// Whether a mail server has still to answer, or saved mail still to be searched.
  private(set) var searching = false
  /// The mailboxes that were not searched, or not completely.
  private(set) var notes = [Note]()
  private(set) var canRetry = false
  /// Whether a mail server has another page of matches, also one that failed to arrive.
  private(set) var hasMore = false
  /// Names the view, or the mailboxes, that this search covers.
  let scope: String
  /// Whether saved mail matches.
  let matches: Bool
  private let found: Bool
  private let foundByServers: Bool
  private let asksServers: Bool
  /// How many messages match, for the list's first heading when that is not Top Results.
  let summary: String?
  // A server has more matches than it can send.
  private var partial = false

  /// Nothing matches in saved mail, and every mail server says so too.
  var noResults: Bool { !matches && !found && !searching && !hasMore && notes.isEmpty }
  /// The servers add nothing to the saved matches.
  var nothingFound: Bool {
    asksServers && matches && !found && !searching && !hasMore && !partial && notes.isEmpty
  }
  var hasHeading: Bool { foundByServers || !notes.isEmpty }

  init(
    _ snapshot: MailboxProjection, asking: Set<MailboxScope> = [], in view: String? = nil,
    connections: [InboxConnection], catalog: InterfaceCatalog
  ) {
    matches = !snapshot.rows.isEmpty
    found = !snapshot.online.isEmpty
    foundByServers = snapshot.online.contains { !$0.belowServers }
    asksServers = snapshot.searchesServers
    let several = snapshot.coverage.count > 1
    let only = connections.first { $0.id == snapshot.coverage.first?.scope }
    #if os(iOS)
      let all =
        UIDevice.current.userInterfaceIdiom == .phone ? "inbox.allInboxes" : "search.allMailboxes"
    #else
      let all = "search.allMailboxes"
    #endif
    scope =
      view ?? (several ? catalog.text(all) : only?.address ?? catalog.text("inbox.allInboxes"))
    summary =
      matches || !found
      ? nil
      : catalog.text(
        "search.subtitleRegular", count: snapshot.online.count, values: ["scope": scope])
    searching = snapshot.coverage.contains { $0.failure == nil && $0.searchPending }
    guard asksServers else { return }
    let shown = Set((snapshot.rows + snapshot.online).map(\.id.thread.scope))
    for status in snapshot.coverage {
      let connection = connections.first { $0.id == status.scope }
      let sync = status.sync(asking: asking)
      let reason: String
      if status.failure == nil, status.hasNextMatches, status.server != .searching {
        hasMore = true
      }
      switch (status.failure, status.server) {
      case (.authorizationRequired?, _), (nil, .failed(.authorizationRequired)):
        reason = "unavailable.authentication"
      case (_?, _), (nil, .failed): reason = "unavailable.failed"
      case (nil, .searching):
        searching = true
        continue
      // Saved mail is still to be listed for the first time. Until then a Unified Mailbox can
      // also have no folder to search.
      case (nil, _) where !status.cacheOnly && !status.listed:
        switch sync {
        case .refused: reason = "unavailable.authentication"
        case .failed, .limited: reason = "unavailable.failed"
        default:
          searching = true
          continue
        }
      // An IMAP server left out a folder. Other servers end with their oldest matches.
      case (nil, .limited) where status.cut && connection?.workers.first?.provider == "imap":
        reason = "foldersSkipped"
      case (nil, .limited) where status.hasNextMatches: continue
      // Its newest matches have all gone, so older ones are still to be asked for.
      case (nil, .limited) where !shown.contains(status.scope): reason = "unavailable.failed"
      case (nil, .limited):
        partial = true
        continue
      case (nil, .complete): continue
      case (nil, .offline):
        guard status.cacheOnly else { continue }
        if sync == .checking {
          searching = true
          continue
        }
        reason = sync == .refused ? "unavailable.authentication" : "unavailable.offline"
      }
      if reason != "foldersSkipped" { canRetry = true }
      let text = catalog.text("search." + reason)
      notes.append(
        Note(
          id: status.scope,
          text: several && connection != nil
            ? catalog.text(
              "inbox.about", values: ["address": connection?.address ?? "", "text": text])
            : text))
    }
  }
}

/// The mail servers' part of a search, below the saved matches.
struct ServerResults<Rows: View>: View {
  let status: SearchStatus
  let query: String
  let catalog: InterfaceCatalog
  let colors: MailColors
  let compact: Bool
  let scale: CGFloat
  let more, retry: () -> Void
  @ViewBuilder let rows: Rows

  var body: some View {
    Group {
      if status.hasHeading {
        let title = catalog.text("search.onlineHeading")
        ResultsHeading(
          title: title, spoken: status.summary.map { catalog.rowLabel(title, adding: $0) },
          colors: colors, compact: compact, scale: scale, spaced: status.matches)
        ForEach(status.notes) {
          Text($0.text).font(compact ? .footnote : text.subheadline)
            // The iPad list draws the Mac recipe larger, so its lines are closer than iPhone's.
            .lineHeight(scale == 1 ? nil : .multiple(factor: 16 / 13))
            .foregroundStyle(colors.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, inset).padding(.vertical, MailSpacing.xl)
        }
      }
      rows
      if status.nothingFound {
        Text(catalog.text("search.onlineEmpty", values: ["query": query])).font(text.body)
          .foregroundStyle(colors.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, inset).padding(.vertical, MailSpacing.xl)
      }
      // Above the progress, so the buttons stay in place when the other servers answer.
      if status.hasMore { button("search.more", action: more) }
      if status.canRetry { button("search.retry", action: retry) }
      if status.searching {
        #if os(macOS)
          SearchSkeleton(colors: colors).accessibilityElement()
            .accessibilityLabel(catalog.text("search.searching"))
        #else
          // Without a row above it, the window centers this itself.
          if status.hasRows {
            SearchProgress(status: status, catalog: catalog, colors: colors, compact: compact)
          }
        #endif
      }
    }
  }

  private func button(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(catalog.text(title)).font(text.body)
        #if os(iOS)
          .foregroundStyle(colors.ink).frame(minHeight: 44).contentShape(.rect)
        #endif
    }
    #if os(macOS)
      .buttonStyle(MacFilledStyle(tone: .secondary))
    #endif
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, inset)
    .padding(.vertical, compact ? MailSpacing.s : MailSpacing.m)
  }

  private var text: MailType { scale == 1 ? .standard : .ipadList }
  /// Where a row's text starts.
  private var inset: CGFloat { compact ? 18 : 22 * scale }
}

/// Styled as Top Results on iPhone, and as a day elsewhere.
struct ResultsHeading: View {
  let title: String
  var spoken: String?
  let colors: MailColors
  let compact: Bool
  let scale: CGFloat
  /// Whether results show above it.
  let spaced: Bool

  var body: some View {
    if compact {
      Text(title).font(.footnote.weight(.semibold)).foregroundStyle(colors.secondary)
        .frame(maxWidth: .infinity, minHeight: 21, alignment: .leading).padding(.leading, 18)
        .padding(.top, spaced ? MailSpacing.s : 0).accessibilityAddTraits(.isHeader)
        .accessibilityLabel(spoken ?? title)
    } else {
      ListDivider(title: title, spoken: spoken, colors: colors, compact: false, scale: scale)
        .padding(.top, spaced ? 5 * scale : 0)
    }
  }
}

extension SearchStatus {
  /// Whether the list holds anything that Searching goes below.
  var hasRows: Bool { matches || found || hasHeading || hasMore }
}

#if os(iOS)
  struct SearchProgress: View {
    let status: SearchStatus
    let catalog: InterfaceCatalog
    let colors: MailColors
    let compact: Bool

    var body: some View {
      VStack(spacing: compact ? 22 : 10) {
        ProgressView().tint(colors.secondary)
        Text(catalog.text("search.searchingScope", values: ["scope": status.scope]))
          .font(.subheadline).lineHeight(.multiple(factor: compact ? 20 / 15 : 18 / 15))
          .multilineTextAlignment(.center).foregroundStyle(colors.secondary)
      }
      .frame(maxWidth: compact ? 300 : .infinity).padding(MailSpacing.xl)
      .accessibilityElement(children: .combine)
    }
  }
#else
  /// Five rows hold the place of the servers' answer.
  struct SearchSkeleton: View {
    let colors: MailColors

    var body: some View {
      VStack(spacing: 0) {
        ForEach(0..<5, id: \.self) { _ in
          VStack(spacing: MailSpacing.s) {
            ForEach([0.46, 0.77, 0.97], id: \.self) { width in
              GeometryReader { bounds in
                Capsule().fill(colors.quiet).frame(width: bounds.size.width * width)
              }
              .frame(height: 9)
            }
          }
          .padding(EdgeInsets(top: MailSpacing.m, leading: 22, bottom: 14, trailing: MailSpacing.m))
          colors.rule.frame(height: 1)
        }
      }
    }
  }
#endif

extension VerticalAlignment {
  private enum FirstLine: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat {
      context[VerticalAlignment.center]
    }
  }
  /// The middle of a text's first line.
  static let firstLine = VerticalAlignment(FirstLine.self)
}

/// What the list says in place of rows. VoiceOver hears its title once as it appears.
struct SearchMessage: View {
  let title, detail: String
  let colors: MailColors
  let compact: Bool

  var body: some View {
    VStack(spacing: 0) {
      Image(systemName: "magnifyingglass").accessibilityHidden(true)
        #if os(macOS)
          .font(.system(size: 30)).padding(.bottom, 18)
        #else
          .font(.system(size: compact ? 28 : 30))
          .frame(width: compact ? 68 : nil, height: compact ? 68 : nil)
          .foregroundStyle(compact ? colors.primary : colors.secondary)
          .background(compact ? colors.quiet : .clear, in: .rect(cornerRadius: 18))
          .padding(.bottom, compact ? 26 : 20)
        #endif
      Text(title).accessibilityAddTraits(.isHeader)
        .alignmentGuide(.firstLine) { $0[VerticalAlignment.center] }
        #if os(macOS)
          .font(MailType.standard.title3Emphasized).padding(.bottom, 6)
        #else
          .font(compact ? .title3.weight(.semibold) : MailType.ipadList.title3Emphasized)
          .foregroundStyle(colors.primary).padding(.bottom, compact ? 10 : 4)
        #endif
      Text(detail).multilineTextAlignment(.center)
        #if os(macOS)
          .font(.body)
        #else
          .font(compact ? .subheadline : MailType.ipadList.body)
          .lineHeight(.multiple(factor: compact ? 20 / 15 : 18 / 15))
          .frame(maxWidth: compact ? 300 : 313)
        #endif
    }
    .foregroundStyle(colors.secondary).padding(.horizontal, compact ? MailSpacing.xl : 32)
    .onAppear { AccessibilityNotification.Announcement(title).post() }
  }
}

#if os(iOS)
  /// Above Top Results or Recent Searches, which start at the same place.
  struct SearchHeading: View {
    let title: String
    let colors: MailColors
    let compact: Bool

    var body: some View {
      Text(title).font(.footnote.weight(.semibold)).foregroundStyle(colors.secondary)
        .frame(maxWidth: .infinity, minHeight: compact ? 21 : 24, alignment: .leading)
        .padding(.bottom, compact ? 0 : 7)
        .padding(.leading, compact ? 18 : 10)
        .accessibilityAddTraits(.isHeader)
    }
  }
#endif
