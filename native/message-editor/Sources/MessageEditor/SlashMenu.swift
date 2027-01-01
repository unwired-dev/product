import Foundation
import MessageDocument

/// The open Slash Command Menu: the commands that match the typed text. The host draws it.
public struct SlashMenu {
  public struct Command: Equatable, Identifiable {
    public nonisolated enum ID: Hashable, Sendable {
      case block(MessageBlock.Kind)
      /// A command that the host runs.
      case host(String)
    }
    public let id: ID
    public let title: String
    /// What VoiceOver says for the command.
    public let announcement: String

    public init(id: ID, title: String, announcement: String) {
      self.id = id
      self.title = title
      self.announcement = announcement
    }
  }

  public let query: SlashQuery
  public let rows: [Command]
  /// The caret, in the view.
  public internal(set) var caret: CGRect
  public internal(set) var highlight: Command.ID?
  /// Return chooses the first row until one is highlighted.
  var choice: Command.ID { highlight ?? rows[0].id }

  init?(_ query: SlashQuery, commands: [Command], caret: CGRect) {
    rows = commands.filter { query.matches($0.title) }
    guard !rows.isEmpty else { return nil }
    self.query = query
    self.caret = caret
    highlight = query.text.isEmpty ? nil : rows[0].id
  }
}

#if os(iOS)
  extension DocumentEditor {
    /// Runs a command of the menu, unless the text, the menu or the host's offer changed.
    public func selectSlash(_ menu: SlashMenu, id: SlashMenu.Command.ID) {
      guard let current = slash, current.query == menu.query, current.rows == menu.rows,
        menu.rows.contains(where: { $0.id == id }), view.isFirstResponder,
        let selection, selection.isEmpty, selection.lowerBound == menu.query.range.upperBound,
        let host, finalText?.utf8.elementsEqual(host.document.text.utf8) == true
      else { return }
      slash = nil
      let previous = host.document
      let kind: MessageBlock.Kind?
      switch id {
      case .block(let block): kind = block
      case .host:
        kind = nil
        guard host.slashMenu(for: menu.query)?.commands.contains(where: { $0.id == id }) == true
        else { return }
      }
      host.edit { try menu.query.apply(to: &$0, kind: kind) }
      guard host.document != previous else { return }
      replace(body: previous, caret: menu.query.range.lowerBound)
      if case .host(let command) = id { host.run(command) }
    }
  }
#endif
