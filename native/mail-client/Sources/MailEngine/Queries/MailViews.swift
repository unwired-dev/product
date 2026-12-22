import MailDomain

/// A Mail View: a filter over the Threads of the selected mailbox. Which one is selected is device
/// state; every session starts on All Messages.
public enum MailView: Hashable, Sendable {
  case all, important
  case category(SystemCategory)

  /// How a badge writes a count of unread Threads.
  public static func label(unread count: Int) -> String { count > 99 ? "99+" : String(count) }
}

/// The one Mail View configuration, shared by every mailbox.
public struct MailViews: Equatable, Sendable {
  /// The Categories Important shows together.
  public let important: Set<SystemCategory>
  /// The person's own positions after All Messages and Important, each a different Category.
  public let configurable: [SystemCategory]

  public init(
    important: Set<SystemCategory> = [.people, .invites, .orders, .flights],
    configurable: [SystemCategory] = [.orders, .promotions, .flights]
  ) {
    self.important = important
    var seen = Set<SystemCategory>()
    self.configurable = Array(configurable.filter { seen.insert($0).inserted }.prefix(3))
  }

  public var ordered: [MailView] { [.all, .important] + configurable.map(MailView.category) }

  /// The selected view, or All Messages once the configuration no longer has it.
  public func resolved(_ selected: MailView) -> MailView {
    ordered.contains(selected) ? selected : .all
  }

  fileprivate func matches(_ view: MailView, _ categories: Set<SystemCategory>) -> Bool {
    switch view {
    case .all: true
    case .important: !important.isDisjoint(with: categories)
    case .category(let category): categories.contains(category)
    }
  }
}

extension MailboxProjection {
  /// The listed Threads with a message in this view, each with its whole conversation and in the
  /// same order. Older pages can add matches while `nextPage` remains.
  public func filtered(by view: MailView, in views: MailViews) -> Self {
    guard view != .all else { return self }
    let shown = Set(threads.filter { views.matches(view, $0.value.categories) }.keys)
    var result = self
    result.rows.removeAll { !shown.contains($0.id.thread) }
    result.online.removeAll { !shown.contains($0.id.thread) }
    return result
  }

  /// Unread Threads per Mail View. Count `SearchCoordinator.savedMail`, not the window's list. A
  /// Thread counts once in each view it matches, even when the message that matches is read and
  /// another one is unread.
  public func unreadThreads(in views: MailViews) -> [MailView: Int] {
    let unread = threads.values.filter { $0.contains { $0.message.unread } }.map(\.categories)
    return Dictionary(
      uniqueKeysWithValues: views.ordered.map { view in
        (view, unread.count { views.matches(view, $0) })
      })
  }
}

extension [MailboxProjection.Row] {
  fileprivate var categories: Set<SystemCategory> {
    reduce(into: []) { $0.formUnion($1.categories) }
  }
}
