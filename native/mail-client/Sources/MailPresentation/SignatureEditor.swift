import MailDomain
import MailEngine
import Observation
import SwiftUI

/// The signature that Settings edits, with the last edit that did not save.
@Observable public final class SignatureEditor {
  public typealias Perform = (SessionCoordinator.SyncCommand) async throws -> Void
  private let model: WritingSettings
  @ObservationIgnored public var font: Font
  public private(set) var selected: WritingSettings.Identity?
  public private(set) var document = SettingsDocument(Draft.paragraphs(""))
  public private(set) var failed = false
  public private(set) var saving = false
  /// The stored signature that the person last saw. A save replaces only this revision.
  private var original: WritingSettings.Signature?
  private var refused: SettingsDocument?

  public init(_ model: WritingSettings, font: Font = .body) {
    self.model = model
    self.font = font
  }

  public var readable: Bool { original != nil }
  private var value: [Draft.Block]? {
    document.blocks.text.allSatisfy(\.isWhitespace) ? nil : document.blocks
  }
  private var dirty: Bool { original?.body != value }

  public func select(_ identity: WritingSettings.Identity?) {
    refused = nil
    selected = identity
    original = identity.flatMap { try? model.signature($0) }
    failed = identity != nil && original == nil
    document = SettingsDocument(original?.body ?? Draft.paragraphs(""), font: font)
  }

  /// Shows a signature that changed elsewhere, unless an edit is open or did not save.
  public func refresh() {
    if !saving && !dirty && !failed { select(selected) }
  }

  /// Empties the editor and forgets the refused edit, so that Retry cannot bring it back.
  public func clear() {
    document = SettingsDocument(Draft.paragraphs(""), font: font)
    refused = nil
    if !dirty { select(selected) }
  }

  /// Saves the refused edit over the signature shown since the refusal. A newer one refuses the
  /// edit again and is shown first.
  @discardableResult public func retry(
    perform: @escaping Perform, exited: @escaping () -> Bool
  ) -> Task<Void, Never>? {
    guard original != nil else {
      reload(keeping: refused)
      return nil
    }
    if !dirty, let refused { document = refused }
    if !dirty { select(selected) }
    return save(perform: perform, exited: exited)
  }

  private func reload(keeping edit: SettingsDocument?) {
    select(selected)
    refused = edit
    if edit != nil { failed = true }
  }

  /// The account reports a save that fails after its page has `exited`.
  @discardableResult public func save(
    selecting next: WritingSettings.Identity? = nil, perform: @escaping Perform,
    exited: @escaping () -> Bool
  ) -> Task<Void, Never>? {
    guard !saving else { return nil }
    guard let selected, let original, dirty else {
      // The row of a refused edit keeps that edit for Retry.
      if let next, refused == nil || next.id != self.selected?.id { select(next) }
      return nil
    }
    saving = true
    let body = value
    return Task {
      defer { saving = false }
      do {
        try await model.save(body, for: selected, replacing: original.revision, perform: perform)
        if let next {
          select(next)
        } else {
          self.original = try model.signature(selected)
          failed = false
          refused = nil
        }
      } catch {
        reload(keeping: document)
        if exited() { model.exitFailure = "signatures.changeFailed" }
      }
    }
  }
}
