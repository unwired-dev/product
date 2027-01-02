/// The rows of one list that a person picks for one change.
struct ListSelection<ID: Hashable>: Equatable {
  private(set) var chosen = Set<ID>()
  /// The row last clicked or extended to, which Shift-click and Extend Selection start from.
  private(set) var last: ID?

  /// A click picks or drops its row. Shift-click picks every row from the last one.
  mutating func toggle(_ id: ID, extending: Bool, in rows: [ID]) {
    guard let at = rows.firstIndex(of: id) else { return }
    if extending, let last, let from = rows.firstIndex(of: last) {
      chosen.formUnion(rows[min(from, at)...max(from, at)])
    } else if chosen.remove(id) == nil {
      chosen.insert(id)
    }
    last = id
  }

  mutating func selectAll(_ rows: [ID]) { chosen = Set(rows) }

  /// Drops the rows that left the list.
  mutating func keep(_ rows: [ID]) { chosen.formIntersection(rows) }

  /// Picks the row after (`step` 1) or before (-1) the last one. Outside selecting it starts with
  /// the open row and that neighbor, or with the end of the list that the step comes from. Nil when
  /// there is no such row.
  static func extending(_ current: Self?, by step: Int, from open: ID?, in rows: [ID]) -> Self? {
    var next = current ?? Self()
    var target = step > 0 ? rows.first : rows.last
    if let at = (current == nil ? open : next.last).flatMap(rows.firstIndex) {
      if current == nil { next.chosen.insert(rows[at]) }
      let beyond = at + step
      target = rows.indices.contains(beyond) ? rows[beyond] : current == nil ? rows[at] : nil
    }
    guard let target else { return nil }
    next.chosen.insert(target)
    next.last = target
    return next
  }
}

#if os(macOS)
  /// A Mac list whose rows can be picked together. Its commands work the same in every one.
  protocol SelectableList: AnyObject {
    associatedtype RowID: Hashable
    /// Nil outside selecting.
    var selecting: ListSelection<RowID>? { get }
    /// The rows that can be picked, in list order.
    var selectable: [RowID] { get }
    var openRow: RowID? { get }
    func pick(_ selection: ListSelection<RowID>?)
  }

  extension SelectableList {
    func toggle(_ id: RowID, extending: Bool) {
      guard var next = selecting else { return }
      next.toggle(id, extending: extending, in: selectable)
      pick(next)
    }

    private func extended(by step: Int) -> ListSelection<RowID>? {
      .extending(selecting, by: step, from: openRow, in: selectable)
    }

    func allowsSelecting(_ command: MacInbox.Command) -> Bool {
      switch command {
      case .selectMessages: selecting != nil || !selectable.isEmpty
      case .selectAll: !selectable.isEmpty && selecting?.chosen.count != selectable.count
      case .extendDown: extended(by: 1) != nil
      case .extendUp: extended(by: -1) != nil
      case .clearSelection: selecting != nil
      default: false
      }
    }

    func runSelecting(_ command: MacInbox.Command) {
      switch command {
      case .selectMessages: pick(selecting == nil ? ListSelection() : nil)
      case .selectAll:
        var next = selecting ?? ListSelection()
        next.selectAll(selectable)
        pick(next)
      case .extendDown: pick(extended(by: 1))
      case .extendUp: pick(extended(by: -1))
      case .clearSelection: pick(nil)
      default: break
      }
    }
  }
#endif
