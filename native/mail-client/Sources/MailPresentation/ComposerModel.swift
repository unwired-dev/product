import Foundation
import MailDomain
import MailEngine
import Observation

/// One per open composer. Only an acknowledged, stored revision crosses the admission boundary.
@Observable public final class ComposerModel: Identifiable {
  public enum Placement { case sheet, card, dock, full, window }
  public enum Action { case close, discard, save, send, expand }
  enum Problem: Equatable { case recipient, missing, address, attachment, sender, save(Action), editor, send, moved }

  let session: DraftSession
  let senders: [Draft.Sender]
  let templates: [Draft.Template]
  private let admit: (DraftRevision) async throws -> Void
  private let expand: ((DraftRevision) throws -> Void)?
  private let opening: Placement
  var expanded = false
  public private(set) var closed = false
  public private(set) var busy = false
  public private(set) var question = false
  private(set) var problem: Problem?
  private(set) var notices: [Draft.Field: Draft.EntryNotice] = [:]
  private(set) var offered: Draft.Sender?
  private var detached = false
  private var sendID: String?
  private var reading = Set<String>()
  @ObservationIgnored lazy var editor = BodyEditor(self)

  public var draft: Draft { session.value }
  public var sheet: Bool { opening == .sheet }
  var canExpand: Bool { expand != nil }

  // Sync may move this editor to a conflict copy after a refused Send. Only reopening
  // that copy can start a new delivery under its ID.
  private var movedAfterSend: Bool { sendID != nil && sendID != draft.id }

  var notice: Problem? {
    switch problem {
    case nil, .send, .save(.send): movedAfterSend ? .moved : problem
    default: problem
    }
  }

  var sendProblem: Problem? {
    if movedAfterSend { return .moved }
    var value = draft
    do { try value.finishEntries() } catch { return .recipient }
    let recipients = value.to + value.cc + value.bcc
    if recipients.isEmpty { return .missing }
    guard Draft.Recipient.sendable(value.from), recipients.allSatisfy({ Draft.Recipient.sendable($0.address) })
    else { return .address }
    if !senders.contains(where: { $0.connection == value.connection && $0.address == value.from }) { return .sender }
    if !reading.isEmpty || value.assets.contains(where: { $0.state != .complete }) { return .attachment }
    return value.body.supportsNativeEditing ? nil : .editor
  }

  public init(session: DraftSession, senders: [Draft.Sender], templates: [Draft.Template] = [],
    compact: Bool = false, window: Bool = false, expand: ((DraftRevision) throws -> Void)? = nil,
    admit: @escaping (DraftRevision) async throws -> Void)
  {
    self.session = session
    self.senders = senders
    self.templates = templates
    self.admit = admit
    self.expand = expand
    #if os(macOS)
      opening = window ? .window : .dock
    #else
      opening = compact ? .sheet : (session.value.response == nil ? .card : .dock)
    #endif
  }

  public func placement(compact: Bool) -> Placement {
    if opening == .sheet || opening == .window { return opening }
    return compact || expanded ? .full : opening
  }

  func edit(_ change: (inout Draft) throws -> Void) {
    guard !closed, !busy, !detached, !question else { return }
    do {
      var next = draft
      try change(&next)
      try apply(next)
      problem = nil
    } catch { problem = .editor }
  }

  private func apply(_ value: Draft) throws {
    guard value != draft else { return }
    var next = value
    next.updatedAt = Date.now.timeIntervalSince1970 * 1000
    try session.edit(next)
  }

  func enter(_ text: String, in field: Draft.Field, finish: Bool = false) {
    edit { notices[field] = $0.enter(text, in: field, finish: finish) }
  }

  func choose(_ sender: Draft.Sender) {
    guard draft.connection != sender.connection || draft.from != sender.address else { return }
    let old = draft
    let offer = offered
    edit { $0.changeSender(sender) }
    if draft.connection == sender.connection && draft.from == sender.address {
      undoSender(old, offer: offer)
      offered = draft.signatureEdit != .kept && draft.signature != sender.signature ? sender : nil
    }
  }

  private func undoSender(_ old: Draft, offer: Draft.Sender?) {
    editor.view.undoManager?.registerUndo(withTarget: self) { model in
      guard !model.busy, !model.closed, !model.detached else { return }
      model.undoSender(model.draft, offer: model.offered)
      model.edit {
        $0.connection = old.connection
        $0.from = old.from
        $0.signature = old.signature
        $0.signatureEdit = old.signatureEdit
      }
      model.offered = offer
    }
  }

  func answerSignature(replace: Bool) {
    guard let offered else { return }
    undoSender(draft, offer: offered)
    edit {
      if replace { $0.signature = offered.signature }
      $0.signatureEdit = replace ? .unedited : .kept
    }
    self.offered = nil
  }

  func insert(_ template: Draft.Template) {
    guard draft.body.supportsNativeEditing, let offset = editor.selectionEnd else { problem = .editor; return }
    let old = draft
    edit {
      $0.body = try $0.body.editing(editor.text)
      try $0.insert(template, at: offset)
    }
    guard draft != old else { return }
    editor.replace(from: old, caret: offset + draft.body.text.utf16.count - old.body.text.utf16.count)
  }

  /// Use the descriptor paired with this source when the response was created.
  public func importForwardedFile(_ asset: DraftAsset, read: () async throws -> Data) async {
    guard draft.response?.kind == .forward, draft.attachments?.contains(asset) == true,
      asset.state == .importing else { return }
    await attach(asset, read: read)
  }

  func remove(_ file: DraftAsset) {
    edit {
      $0.attachments?.removeAll { $0.id == file.id }
      if $0.attachments?.isEmpty == true { $0.attachments = nil }
    }
    if !draft.assets.contains(file) { reading.remove(file.id) }
  }

  func attach(_ asset: DraftAsset, read: () async throws -> Data) async {
    guard !busy, !detached, !closed, !question, reading.insert(asset.id).inserted else { return }
    defer { reading.remove(asset.id) }
    if !draft.assets.contains(asset) { edit { $0.attachments = ($0.attachments ?? []) + [asset] } }
    guard draft.assets.contains(asset) else { return }
    do {
      try await session.checkpoint()
      guard !detached, draft.assets.contains(asset) else { return }
      let bytes = try await read()
      guard !detached, !Task.isCancelled, draft.assets.contains(asset), bytes.count <= 25 * 1024 * 1024 else { throw DraftFailure.invalid }
      try await session.complete(asset, bytes: bytes)
    } catch {
      guard draft.attachments?.contains(asset) == true else { return }
      edit { draft in
        if let index = draft.attachments?.firstIndex(of: asset) { draft.attachments?[index].state = .failed }
      }
      problem = .attachment
    }
  }

  public func keepEditing() { question = false }
  public func tearDown() {
    detached = true
    question = false
    editor.lock(true)
  }

  public func perform(_ action: Action) async {
    guard !busy, !closed, !detached, !Task.isCancelled else { return }
    question = false
    guard reading.isEmpty else { problem = .attachment; return }
    problem = nil
    // Read the native control synchronously, including input newer than its delegate callback.
    // No selection event, journal or cached body can stand in for this acknowledgement.
    guard let body = editor.finalText else { problem = .editor; return }
    busy = true
    editor.lock(true)
    defer {
      busy = false
      if !closed && !detached { editor.lock(false) }
    }
    var failure = Problem.editor
    do {
      var value = draft
      value.body = try value.body.editing(body)
      try apply(value)
      failure = .save(action)
      switch action {
      case .close:
        let empty = draft.assets.isEmpty && draft.quoted == nil && draft.to.isEmpty && draft.cc.isEmpty
          && draft.bcc.isEmpty && draft.entries == nil && (draft.subject + body).allSatisfy(\.isWhitespace)
        if !empty && session.changed { question = true; return }
        try await session.close(empty ? .empty : .keep)
      case .discard:
        try await session.close(discard: true)
      case .save, .send, .expand:
        failure = .recipient
        try value.finishEntries()
        try apply(value)
        notices.removeAll()
        failure = .save(action)
        if action == .send {
          guard !movedAfterSend else { return }
          sendID = value.id
        }
        let saved = try await session.save(action == .send ? .send : .displayed)
        guard !detached, !Task.isCancelled, saved.draft == draft else { return }
        if action == .send {
          guard editor.finalText == body else { problem = .editor; return }
          if let reason = sendProblem { problem = reason; return }
          failure = .send
          try await admit(saved)
        } else if action == .expand {
          guard let expand else { throw DraftFailure.unavailable }
          try expand(saved)
        }
        // The action succeeded. A cleanup error must never make Send available again.
        closed = true
        try? await session.close(.saved)
        return
      }
      closed = true
    } catch { if !detached { problem = failure } }
  }
}
