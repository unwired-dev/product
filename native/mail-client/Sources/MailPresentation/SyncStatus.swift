import MailDomain
import MailEngine
import SwiftUI

extension MailboxProjection.Coverage {
  var failing: Bool {
    switch sync {
    case .limited, .refused, .failed, .unreadable: true
    case .checking, .downloading, .current: false
    }
  }

  /// The time Gmail asked to wait until, even while another failure hides it. A local delay has
  /// none.
  var gmailDeadline: Date? {
    guard case .gmailLimit(let until?) = syncFailure else { return nil }
    return Date(timeIntervalSince1970: Double(until) / 1000)
  }

  var waitsForGmail: Bool { gmailDeadline.map { $0 > .now } == true }
}

/// What the capsule, the iPhone toolbar and the Mac sidebar say about the shown mailboxes.
struct SyncSummary: Equatable {
  enum Kind { case progress, attention, paused }
  let kind: Kind
  let label: String
  /// Gmail's time, after a paused label.
  var detail: String?
  var percent: Int?

  init?(_ status: MailboxProjection.SyncStatus, catalog: InterfaceCatalog) {
    switch status {
    case .idle: return nil
    case .attention(let count):
      kind = .attention
      label = catalog.text("syncStatus.attention", count: count)
    case .paused(let count, let until):
      kind = .paused
      label =
        count == 1
        ? catalog.text("syncStatus.paused")
        : catalog.text("syncStatus.pausedAccounts", count: count)
      detail = until.map {
        let time = catalog.clock(Date(timeIntervalSince1970: Double($0) / 1000))
        return catalog.text("syncStatus.pausedUntil", values: ["time": time])
      }
    case .updating(let count, let percent):
      kind = .progress
      self.percent = percent
      let message = catalog.text("syncStatus.updating", count: count)
      label =
        percent.map {
          catalog.text(
            "syncStatus.progress", values: ["status": message, "percent": catalog.number($0)])
        } ?? message
    }
  }

  func spoken(_ catalog: InterfaceCatalog) -> String {
    detail.map { catalog.rowLabel(label, adding: $0) } ?? label
  }
}

extension InterfaceCatalog {
  func number(_ value: Int) -> String { value.formatted(.number.locale(locale)) }

  /// How long ago a mailbox was last up to date.
  func updated(_ date: Date, now: Date) -> String {
    let minutes = Int(now.timeIntervalSince(date) / 60)
    return switch minutes {
    case ..<1: text("inbox.updatedJustNow")
    case ..<60: text("inbox.updatedMinutes", count: minutes)
    case ..<1440: text("inbox.updatedHours", count: minutes / 60)
    default: text("inbox.updatedDays", count: minutes / 1440)
    }
  }
}

/// One connection in Sync Status.
struct SyncRow: Identifiable {
  let connection: InboxConnection
  let coverage: MailboxProjection.Coverage
  let sync: MailboxProjection.Coverage.Sync
  var id: MailboxScope { coverage.scope }

  private var imap: Bool { connection.worker.provider == "imap" }
  var paused: Bool { if case .limited = sync { true } else { false } }

  func status(_ catalog: InterfaceCatalog, brief: Bool, updated: (Date) -> String) -> String {
    let provider = ["provider": connection.providerName(catalog)]
    let family = imap ? "imapSync." : "gmailSync."
    switch sync {
    case .unreadable(let failure):
      return catalog.text(failure == .locked ? "storage.locked" : "storage.failedStatus")
    case .limited:
      guard let deadline = coverage.gmailDeadline else {
        return catalog.text("gmailSync.limited", count: max(1, coverage.limits), ordinal: true)
      }
      return catalog.text(
        brief ? "gmailSync.limitedUntil_popover" : "gmailSync.limitedUntil",
        values: ["time": catalog.clock(deadline)])
    case .refused: return catalog.text(family + "authentication", values: provider)
    case .failed: return catalog.text(family + "retry", values: provider)
    case .checking: return catalog.text(family + "syncing", values: provider)
    case .downloading:
      let downloaded = catalog.number(coverage.downloaded)
      guard let total = coverage.total else {
        return catalog.text("syncStatus.historyDownloaded", values: ["downloaded": downloaded])
      }
      return catalog.text(
        "syncStatus.history", values: ["downloaded": downloaded, "total": catalog.number(total)])
    case .current:
      guard let date = coverage.synchronizedAt else { return catalog.text("syncStatus.upToDate") }
      return catalog.text("syncStatus.upToDateUpdated", values: ["updated": updated(date)])
    }
  }

  /// How far the history download has come, once its provider's total is known.
  var progress: Double? {
    guard sync == .downloading, let total = coverage.total, total > 0 else { return nil }
    return min(1, Double(coverage.downloaded) / Double(total))
  }
}

extension [SyncRow] {
  /// When all of them were last up to date, once each has been.
  var updated: Date? {
    let dates = compactMap(\.coverage.synchronizedAt)
    return dates.count == count ? dates.min() : nil
  }

  /// Those that the capsule's Try Again asks: not one that waits for a time that Gmail named.
  var retryable: [SyncRow] { filter { $0.coverage.failing && !$0.coverage.waitsForGmail } }

  /// The accounts that need attention, if all of them wait for sign-in or a new password.
  var refused: [SyncRow]? {
    let failing = filter(\.coverage.failing)
    return !failing.isEmpty && failing.allSatisfy { $0.sync == .refused } ? failing : nil
  }
}

extension InboxModel {
  /// The shown connections, in the list's order.
  func syncRows(_ connections: [InboxConnection]) -> [SyncRow] {
    (snapshot?.coverage ?? []).compactMap { item in
      connections.first { $0.id == item.scope }.map {
        SyncRow(connection: $0, coverage: item, sync: item.sync(asking: asking))
      }
    }
  }

  /// Synchronizes the given connections: all shown, those that need attention, or just one.
  func tryAgain(_ rows: [SyncRow]) async {
    await synchronize(rows.map(\.connection))
  }
}

extension View {
  /// Shows progress in a button's place, which stays as wide as the button.
  public func pending(_ pending: Bool, label: String) -> some View {
    opacity(pending ? 0 : 1).overlay {
      if pending { ProgressView().controlSize(.small).accessibilityLabel(label) }
    }
  }
}

/// Side by side, or stacked at the accessibility text sizes and, with `fits`, when the content is
/// too wide for one line.
private struct SyncBeside<Content: View>: View {
  let spacing: CGFloat
  var fits = false
  @ViewBuilder let content: Content
  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    let beside = AnyLayout(HStackLayout(spacing: spacing))
    let stacked = AnyLayout(VStackLayout(alignment: .leading, spacing: MailSpacing.xs))
    if fits, !type.isAccessibilitySize {
      ViewThatFits(in: .horizontal) {
        beside { content }
        stacked { content }
      }
    } else {
      (type.isAccessibilitySize ? stacked : beside) { content }
    }
  }
}

private enum SyncTarget {
  #if os(iOS)
    static let height: CGFloat = 44
  #else
    static let height: CGFloat = 28
  #endif
}

/// A 3pt bar in the accent color. The system's bar is thicker.
private struct SyncBar: View {
  let value: Double
  let colors: MailColors

  var body: some View {
    Capsule().fill(colors.track).frame(height: 3)
      .overlay {
        GeometryReader { bounds in
          Capsule().fill(colors.accent).frame(width: bounds.size.width * value)
        }
      }
      .accessibilityHidden(true)
  }
}

private struct SyncWarning: View {
  let colors: MailColors
  #if os(iOS)
    private let font = Font.callout
  #else
    private let font = Font.system(size: 16)
  #endif

  var body: some View {
    Image(systemName: "exclamationmark.triangle.fill").font(font)
      .foregroundStyle(colors.warning).frame(minWidth: 20, minHeight: 18)
      .accessibilityHidden(true)
  }
}

/// The capsule's content: progress, a failure with its action, or Gmail's pause.
struct SyncCapsuleContent: View {
  let said: SyncSummary
  let catalog: InterfaceCatalog
  let tryAgain: (() -> Void)?
  /// Takes the place of Try Again, which cannot help while every failure is a refusal.
  var signIn: (() -> Void)?
  var signingIn = false
  let showDetails: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var type

  #if os(iOS)
    private let font = Font.footnote
  #else
    private let font = Font.body
  #endif

  var body: some View {
    let colors = MailColors(scheme: scheme)
    SyncBeside(spacing: MailSpacing.s) {
      Button(action: showDetails) {
        VStack(alignment: .leading, spacing: 7) {
          HStack(spacing: MailSpacing.s) {
            if said.kind == .progress {
              ProgressView().controlSize(.small).tint(colors.secondary)
                // Its role would replace the button's.
                .accessibilityHidden(true)
            } else {
              SyncWarning(colors: colors)
            }
            Text(said.label).monospacedDigit().foregroundStyle(colors.primary)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          if let percent = said.percent {
            SyncBar(value: Double(percent) / 100, colors: colors)
          }
        }
        .padding(.top, 10).padding(.bottom, said.percent == nil ? 10 : MailSpacing.m)
        .contentShape(.rect)
        #if os(iOS)
          // One footnote line between its 10pt paddings.
          .touchTarget(height: said.percent == nil ? 38 : 44)
        #endif
      }
      .accessibilityLabel(said.label)
      .accessibilityHint(catalog.text("syncStatus.showDetails"))
      if said.kind == .attention, let action = signIn ?? tryAgain {
        Button(action: action) {
          Text(catalog.text(signIn == nil ? "syncStatus.tryAgain" : "mailboxes.signIn"))
            .fontWeight(.semibold)
            .foregroundStyle(colors.ink).frame(minHeight: SyncTarget.height).contentShape(.rect)
        }
        .disabled(signIn != nil && signingIn)
        .pending(signIn != nil && signingIn, label: catalog.text("registration.connecting"))
        .padding(.vertical, type.isAccessibilitySize ? MailSpacing.xs : -SyncTarget.height / 2)
      }
    }
    .font(font).buttonStyle(.plain).padding(.horizontal, MailSpacing.l)
  }
}

/// Each shown connection, what it is doing and what it needs. The frames group the rows while
/// Gmail pauses one of them.
struct SyncDetails: View {
  let rows: [SyncRow]
  let catalog: InterfaceCatalog
  let tryAgain: (SyncRow) -> Void
  /// Opens where a refused mailbox gets its permission again.
  var allowAccess: ((SyncRow) -> Void)?
  /// Whether that alone can repair the mailbox. Otherwise its row keeps Try Again.
  var offersAccess: (SyncRow) -> Bool = { _ in true }
  /// The mailbox that is signing in. The others wait for it.
  var signingIn: MailboxScope.Connection.ID?
  /// The iPhone sheet's Done.
  var done: (() -> Void)?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var type
  #if os(iOS)
    @ScaledMetric(relativeTo: .title3) private var sheetTitle: CGFloat = 19
  #endif

  static func paused(_ rows: [SyncRow]) -> Bool { rows.contains(where: \.paused) }

  private var sheet: Bool { done != nil }
  /// The Mac's narrow popover would break an address beside the long sign-in actions.
  private var fits: Bool {
    #if os(macOS)
      true
    #else
      false
    #endif
  }
  private var paused: Bool { Self.paused(rows) }
  private var colors: MailColors { MailColors(scheme: scheme) }

  private var titleFont: Font {
    #if os(iOS)
      if paused { return sheet ? .system(size: sheetTitle, weight: .semibold) : .headline }
      return sheet ? .headline : .subheadline.weight(.semibold)
    #else
      return paused ? .title3.weight(.semibold) : .body.weight(.semibold)
    #endif
  }

  // The frames' line heights, at 17, 15 and 13pt. The Mac's own match its frames.
  private var titleLine: CGFloat { sheet ? 22 / 17 : 20 / 15 }
  private var rowLine: CGFloat { (paused ? 18 : 20) / 15 }
  private var detailLine: CGFloat { (paused ? 16 : 17) / 13 }

  #if os(iOS)
    private let rowFont = Font.subheadline
    private let detailFont = Font.footnote
  #else
    private let rowFont = Font.body
    private let detailFont = Font.subheadline
  #endif

  var body: some View {
    // The minutes since the last update go on while the details stay open.
    TimelineView(.everyMinute) { timeline in
      content(now: timeline.date)
    }
    .buttonStyle(.plain).foregroundStyle(colors.primary)
    .accessibilityIdentifier("sync-status-details")
  }

  private func content(now: Date) -> some View {
    VStack(alignment: .leading, spacing: paused ? 10 : sheet ? 14 : MailSpacing.m) {
      HStack {
        Text(catalog.text("syncStatus.title")).font(titleFont)
          .syncLine(paused ? nil : titleLine)
          .accessibilityAddTraits(.isHeader)
          .frame(maxWidth: .infinity, alignment: paused && sheet ? .center : .leading)
        if let done, !paused {
          Button(action: done) {
            Text(catalog.text("common.done")).font(.headline).foregroundStyle(colors.ink)
              .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(.rect)
          }
          .padding(.vertical, -11)
        }
      }
      #if os(macOS)
        // The title and the footer stay in view.
        SyncScroll(limit: 380) { connections(now: now) }
          .clipShape(.rect(cornerRadius: paused ? MailRadius.menu : 0))
      #else
        connections(now: now)
      #endif
      Text(footer).font(detailFont).syncLine(detailLine).foregroundStyle(colors.secondary)
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, sheet ? MailSpacing.xl : MailSpacing.l)
    .padding(.top, sheet ? (paused ? 25 : 28) : 14).padding(.bottom, sheet ? 32 : 14)
  }

  @ViewBuilder private func connections(now: Date) -> some View {
    if paused {
      VStack(spacing: 0) { list(now: now) }
        .padding(.horizontal, MailSpacing.m).padding(.vertical, MailSpacing.xs)
        .background(colors.quiet, in: .rect(cornerRadius: MailRadius.menu))
    } else {
      VStack(alignment: .leading, spacing: sheet ? 14 : MailSpacing.m) { list(now: now) }
    }
  }

  private func list(now: Date) -> some View {
    ForEach(rows) { row in
      if row.id != rows.first?.id { colors.separator.frame(height: 1) }
      connection(row, now: now).padding(.vertical, paused ? 10 : 0)
    }
  }

  private func connection(_ row: SyncRow, now: Date) -> some View {
    let title = row.connection.title(catalog) ?? ""
    let status = row.status(catalog, brief: !sheet) {
      paused ? catalog.clock($0) : catalog.updated($0, now: now)
    }
    return VStack(alignment: .leading, spacing: MailSpacing.xs) {
      SyncBeside(spacing: 6, fits: fits && row.sync == .refused) {
        HStack(spacing: 6) {
          symbol(row.sync).font(rowFont.weight(.semibold))
          Text(title).font(rowFont.weight(paused ? .semibold : .regular)).syncLine(rowLine)
            .lineLimit(sheet && !paused && !type.isAccessibilitySize ? 1 : nil)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        action(row, title: title)
      }
      VStack(alignment: .leading, spacing: MailSpacing.xs) {
        Text(status).font(detailFont).syncLine(detailLine).foregroundStyle(colors.secondary)
        if let progress = row.progress { SyncBar(value: progress, colors: colors) }
      }
      .accessibilityElement(children: .combine)
      if row.paused {
        SyncLimitActions(
          deadline: row.coverage.gmailDeadline, title: title, catalog: catalog, colors: colors,
          font: detailFont
        ) { tryAgain(row) }
      }
    }
  }

  @ViewBuilder private func symbol(_ sync: MailboxProjection.Coverage.Sync) -> some View {
    switch sync {
    case .limited:
      Image(systemName: "clock").foregroundStyle(colors.warning).accessibilityHidden(true)
    case .unreadable, .refused, .failed:
      SyncWarning(colors: colors)
    case .current where paused:
      Image(systemName: "checkmark.circle.fill").foregroundStyle(colors.success)
        .accessibilityHidden(true)
    case .checking, .downloading, .current: EmptyView()
    }
  }

  /// Beside the title. A paused connection has its Try Again below its status.
  @ViewBuilder private func action(_ row: SyncRow, title: String) -> some View {
    switch row.sync {
    case .refused where allowAccess != nil && offersAccess(row):
      let provider = row.connection.providerName(catalog)
      let imap = row.connection.worker.provider == "imap"
      rowButton(
        imap
          ? catalog.text("settings.enterPassword")
          : catalog.text("common.allowAccess", values: ["provider": provider]),
        spoken: catalog.text(
          imap ? "mailboxes.enterPassword" : "mailboxes.allow",
          values: ["provider": provider, "address": row.connection.address])
      ) { allowAccess?(row) }
      .disabled(signingIn != nil)
      .pending(
        signingIn == row.id.connection.id, label: catalog.text("registration.connecting"))
    case .unreadable, .refused, .failed:
      rowButton(
        catalog.text("syncStatus.tryAgain"),
        spoken: catalog.text("syncStatus.tryAgainFor", values: ["account": title])
      ) { tryAgain(row) }
      .disabled(row.coverage.waitsForGmail).opacity(row.coverage.waitsForGmail ? 0.3 : 1)
    case .limited, .checking, .downloading, .current: EmptyView()
    }
  }

  private func rowButton(_ label: String, spoken: String, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Text(label).font(rowFont.weight(.semibold)).foregroundStyle(colors.ink)
        .multilineTextAlignment(.trailing)
        .frame(minHeight: SyncTarget.height).contentShape(.rect)
    }
    .padding(.vertical, type.isAccessibilitySize ? 0 : -SyncTarget.height / 4)
    .accessibilityLabel(spoken)
  }

  private var footer: String {
    #if os(iOS)
      let phone = UIDevice.current.userInterfaceIdiom == .phone
      if paused {
        return catalog.text(
          phone ? "syncStatus.pausedFooter_iphone" : "syncStatus.pausedFooter_ipad")
      }
      let keys = (updated: "syncStatus.updatedAtPull", never: "syncStatus.pullToRefresh")
    #else
      if paused { return catalog.text("syncStatus.pausedFooter_mac") }
      let keys = (updated: "syncStatus.updatedAt", never: "syncStatus.refresh")
    #endif
    guard let updated = rows.updated else { return catalog.text(keys.never) }
    return catalog.text(keys.updated, values: ["time": catalog.clock(updated)])
  }
}

/// Keeps an open popover as tall as its content, which grows with a longer status, up to a limit.
/// A scroll view alone keeps the height it opened with.
struct SyncScroll<Content: View>: View {
  let limit: CGFloat
  @ViewBuilder let content: Content
  @State private var height: CGFloat = 0

  var body: some View {
    let shown = height > 0 ? min(height, limit) : nil
    let scroll = ScrollView {
      content.onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        height = $0
      }
    }
    .scrollBounceBehavior(.basedOnSize)
    // An open Mac popover follows only a fixed height. The iPad's also has room for its arrow,
    // in which a fixed height would be centered.
    #if os(macOS)
      scroll.frame(height: shown)
    #else
      scroll.frame(idealHeight: shown)
    #endif
  }
}

/// Try Again below a paused connection's status. It waits, beside Gmail's time, until that time.
private struct SyncLimitActions: View {
  let deadline: Date?
  let title: String
  let catalog: InterfaceCatalog
  let colors: MailColors
  let font: Font
  let tryAgain: () -> Void
  @State private var now = Date.now
  #if os(iOS)
    @ScaledMetric(relativeTo: .subheadline) private var label: CGFloat = 14
  #else
    private let label: CGFloat = 12
  #endif

  var body: some View {
    let waiting = deadline.flatMap { $0 > now ? $0 : nil }
    SyncBeside(spacing: 10) {
      Button(action: tryAgain) {
        Text(catalog.text("syncStatus.tryAgain")).font(.system(size: label, weight: .semibold))
          .foregroundStyle(waiting == nil ? colors.accentOnFill : colors.primary.opacity(0.3))
          .padding(.horizontal, 14).frame(minHeight: 28)
          .background(waiting == nil ? colors.accent : .clear, in: .capsule)
          .frame(minHeight: SyncTarget.height).contentShape(.rect)
      }
      .padding(.vertical, (28 - SyncTarget.height) / 2)
      .disabled(waiting != nil)
      .accessibilityLabel(catalog.text("syncStatus.tryAgainFor", values: ["account": title]))
      if let waiting {
        Text(catalog.text("syncStatus.availableAt", values: ["time": catalog.clock(waiting)]))
          .font(font).foregroundStyle(colors.secondary)
      }
    }
    .task(id: deadline) {
      now = .now
      guard let deadline, deadline > now else { return }
      do { try await Task.sleep(for: .seconds(deadline.timeIntervalSinceNow)) } catch { return }
      now = max(.now, deadline)
    }
  }
}

extension View {
  @ViewBuilder fileprivate func syncLine(_ factor: CGFloat?) -> some View {
    #if os(iOS)
      if let factor { lineHeight(.multiple(factor: factor)) } else { self }
    #else
      self
    #endif
  }

  /// Reports whether progress has lasted a second. Automatic work shows only then.
  func syncProgress(_ said: SyncSummary?, waited: Binding<Bool>) -> some View {
    task(id: said?.kind == .progress) {
      waited.wrappedValue = false
      guard said?.kind == .progress else { return }
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
      waited.wrappedValue = true
    }
  }

  /// VoiceOver hears a failure or Gmail's pause as it appears, not progress.
  func announcing(_ said: SyncSummary?, _ catalog: InterfaceCatalog) -> some View {
    onChange(of: said?.kind == .progress ? nil : said?.spoken(catalog), initial: true) {
      _, spoken in
      if let spoken { AccessibilityNotification.Announcement(spoken).post() }
    }
  }
}

extension AnyTransition {
  /// The capsule grows in and fades out.
  static func syncCapsule(reduceMotion: Bool) -> AnyTransition {
    reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.95))
  }
}
