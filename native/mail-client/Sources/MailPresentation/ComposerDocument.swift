import MailDomain
import MessageDocument
import MessageEditor
import SwiftUI

/// Connects the message editor to its composer, so that the editor sees a document and no Draft.
final class ComposerDocument: DocumentEditorHost {
  private weak var model: ComposerModel?

  init(_ model: ComposerModel) { self.model = model }

  func editor() -> DocumentEditor {
    #if os(macOS)
      DocumentEditor(self)
    #else
      DocumentEditor(
        self,
        ink: UIColor {
          UIColor(MailColors(scheme: $0.userInterfaceStyle == .dark ? .dark : .light).primary)
        })
    #endif
  }

  var document: [MessageBlock] { model?.draft.body ?? [] }

  func edit(_ change: @MainActor (inout [MessageBlock]) throws -> Void) {
    model?.edit { try change(&$0.body) }
  }

  var allowsUndo: Bool { model.map { !$0.busy && !$0.closed } ?? false }

  func textChanged() {
    guard let model, let assistance = model.assistance else { return }
    if !model.editor.mounted {
      assistance.cancel()
    } else if !model.editor.text.utf8.elementsEqual(document.text.utf8) {
      // A rejected paste can be undone before the next view update and must not revive the
      // discarded suggestion. Text that an input method composes also discards it.
      assistance.draftChanged(bodyChanged: true)
    }
  }

  func unmounted() {
    if let model, model.mobileOwner?.composer !== model { model.tearDown() }
  }

  var paragraphGap: CGFloat {
    switch model?.placement(compact: false) {
    case .window, .card, .full: 14
    default: 12
    }
  }

  #if os(macOS)
    func escape() -> Bool {
      guard let model else { return false }
      if model.cancelWriting() { return true }
      guard model.placement(compact: false) == .dock else { return false }
      Task { await model.perform(.close) }
      return true
    }
  #else
    func slashMenu(for query: SlashQuery) -> (title: String, commands: [SlashMenu.Command])? {
      guard let model, let catalog = model.mobileOwner?.catalog else { return nil }
      return (
        catalog.text("drafts.slashMenu.title"),
        SlashMenu.commands(writing: model.writingCommands(removing: query), catalog: catalog)
      )
    }

    func run(_ command: String) {
      if let command = WritingCommand(id: command) {
        model?.write(command, slash: true)
      } else {
        model?.picking = true
      }
    }
  #endif
}
