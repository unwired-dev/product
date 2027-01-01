import Foundation
import MailDomain
import MailEngine
import Observation
import UniformTypeIdentifiers

/// One per open composer. Only an acknowledged, stored revision crosses the admission boundary.
@Observable public final class ComposerModel: Identifiable {
  public enum Placement { case sheet, card, dock, full, window }
  public enum Action { case close, discard, save, send, expand }
  enum Problem: Equatable {
    case recipient, missing, address, attachment, sender, save(Action), editor, send, moved
    case sentFolder
  }

  let session: DraftSession
  public var senders: [Draft.Sender]
  private let supplied: [Draft.Template]
  private(set) var shelf: WritingSettings.Shelf?
  var templates: [Draft.Template] { shelf?.templates ?? supplied }
  private var signed: ((Draft.Sender, Bool) throws -> WritingSettings.Lookup)?
  private(set) var signatureUnavailable = false
  // Confirming absence settles older Undo steps for this sender, never a later failed lookup.
  @ObservationIgnored private var confirmedAbsences = [[String]: Int]()

  public func use(
    _ settings: WritingSettings, profile: String, connections: [InboxConnection],
    isAlias: @escaping (Draft.Sender) -> Bool = { _ in false }
  ) {
    signed = { try settings.signed($0, in: connections, pending: $1, isAlias: isAlias) }
    let local = settings.shelf(profile)
    shelf = local
    Task { await local.load() }
    if draft.signaturePending == true {
      signatureUnavailable = true
      retrySignature()
    } else if draft.signature == nil && draft.signatureEdit == .unedited {
      let sender = Draft.Sender(connection: draft.connection, address: draft.from)
      signatureUnavailable = (try? signed?(sender, false)) == nil
    }
  }

  func retrySignature() {
    guard signatureUnavailable, let signed else { return }
    let sender = Draft.Sender(connection: draft.connection, address: draft.from)
    guard let value = try? signed(sender, draft.signaturePending == true) else { return }
    guard draft.signatureEdit == .unedited, draft.signature == nil else { return }
    edit {
      $0.signature = value.sender.signature
      $0.signaturePending = nil
    }
    signatureUnavailable =
      draft.signaturePending == true || draft.signature != value.sender.signature
    if !signatureUnavailable && value.confirmedAbsent {
      confirmedAbsences[sender.choiceID, default: 0] += 1
    }
  }

  private let admit: (DraftRevision) async throws -> Void
  private struct Handoff {
    let prepare: () async throws -> Bool
    let receive: (DraftRevision) async throws -> Void
  }
  private var retryHandoff: Handoff?
  private let expand: ((DraftRevision) async throws -> Void)?
  private let opening: Placement
  private let openedID: Draft.ID
  var expanded = false
  var picking = false
  #if os(iOS)
    var slash: SlashMenu?
    var editingBody = false
    /// The Format panel, which takes the keyboard's place on iPhone.
    var formatting = false
  #endif
  /// What the body's selection holds, for the format controls.
  struct BodyFormat: Equatable {
    var marks = Set<Draft.Span.Mark>()
    var kind = Draft.Block.Kind.paragraph
    var link: DraftLink?
    /// Nil is a caret. A nonempty range can contain only whitespace.
    var text: Bool?
  }
  var format = BodyFormat()
  var selectedText: Bool? { format.text }
  public private(set) var closed = false
  public private(set) var busy = false
  public private(set) var question = false
  private(set) var problem: Problem?
  private(set) var notices: [Draft.Field: Draft.EntryNotice] = [:]
  /// The recipients that the last Send could not reach from this mailbox.
  private var uncarried: (connection: MailboxScope.Connection.ID, addresses: Set<String>)?
  func cannotCarry(_ person: Draft.Recipient) -> Bool {
    uncarried?.connection == draft.connection
      && uncarried?.addresses.contains(person.address) == true
  }
  /// Storage did not say whether the last Send reached the Outbox, so the message may be sent.
  private var unconfirmed = false
  private(set) var offered: Draft.Sender?
  // A mobile window retains its editor while protected data hides the whole view hierarchy.
  weak var mobileOwner: MobileScene?
  private var detached = false
  private var reading = Set<String>()
  @ObservationIgnored lazy var editor = BodyEditor(self)

  public var draft: Draft { session.value }
  public func isEditing(_ draft: Draft) -> Bool { !closed && session.isEditing(draft) }
  var copies: Bool {
    draft.copies == true || !draft.cc.isEmpty || !draft.bcc.isEmpty || draft.entries?.cc != nil
      || draft.entries?.bcc != nil
  }
  var confirmingDiscard = false
  func showCopies() { edit { $0.copies = true } }
  var needsRecipient: Bool {
    draft.to.isEmpty && draft.cc.isEmpty && draft.bcc.isEmpty && draft.entries == nil
  }

  func title(in placement: Placement, catalog: InterfaceCatalog) -> String {
    #if os(macOS)
      let response = placement == .window ? nil : draft.response
    #else
      let response = draft.response
    #endif
    return catalog.text(response.map { "message." + $0.kind.rawValue } ?? "drafts.newMessage")
  }

  public var sheet: Bool { opening == .sheet }

  /// Says why Try Again could not send the Draft that this composer opened.
  public func explainRefusedSend(_ reason: any Error) {
    // Also marks the recipients when another problem comes first.
    let address = addressProblem(reason)
    problem =
      sendProblem ?? address
      ?? (reason as? DeliveryFailure == .sentFolder ? .sentFolder : .send)
  }

  private func addressProblem(_ reason: any Error) -> Problem? {
    switch reason as? UncarriedAddress {
    case .sender: return .sender
    case .recipients(let addresses):
      uncarried = (draft.connection, addresses)
      return .address
    case nil: return nil
    }
  }

  #if os(macOS)
    public func importForwardedFiles(_ assets: [DraftAsset], from reader: MessageReader) async {
      guard draft.response?.kind == .forward else { return }
      for (index, asset) in assets.enumerated() {
        await importForwardedFile(asset) { try await reader.attachmentBytes(at: index) }
      }
    }

    public var commands: (() -> Void)?
    /// The Profile's name and the line under each address in From.
    public var senderMenu: (profile: () -> String, detail: (Draft.Sender) -> String)?
    public enum Command: CaseIterable { case send, attach, copies, discard }

    public func allows(_ command: Command) -> Bool {
      guard !busy, !closed, !detached, !question, !picking, !confirmingDiscard else { return false }
      switch command {
      case .send: return canSend
      case .copies: return !copies
      case .attach, .discard: return true
      }
    }

    public func run(_ command: Command) {
      guard allows(command) else { return }
      switch command {
      case .send: Task { await perform(.send) }
      case .attach: picking = true
      case .copies: showCopies()
      case .discard: confirmingDiscard = true
      }
    }
  #endif
  var canExpand: Bool { expand != nil }

  // Sync can move every open editor to a conflict copy. Only a composer opened
  // on that copy can start a delivery under its ID.
  private var moved: Bool { draft.id != openedID }

  var notice: Problem? {
    switch problem {
    case nil, .send, .save(.send): moved || unconfirmed ? .moved : problem
    default: problem
    }
  }

  var senderAvailable: Bool {
    senders.contains { $0.connection == draft.connection && $0.address == draft.from }
  }

  var sendProblem: Problem? {
    if moved { return .moved }
    var value = draft
    do { try value.finishEntries() } catch { return .recipient }
    let recipients = value.to + value.cc + value.bcc
    if recipients.isEmpty { return .missing }
    guard Draft.Recipient.sendable(value.from),
      recipients.allSatisfy({ Draft.Recipient.sendable($0.address) })
    else { return .address }
    if !senderAvailable { return .sender }
    if !reading.isEmpty || value.assets.contains(where: { $0.state != .complete }) {
      return .attachment
    }
    return value.body.supportsNativeEditing ? nil : .editor
  }

  /// The field that Send waits for, if one can answer it.
  var waitingField: Draft.Field? {
    switch sendProblem {
    case .missing: return .to
    case .recipient:
      var value = draft
      try? value.finishEntries()
      return Draft.Field.allCases.first { !value[entry: $0].isEmpty }
    default: return nil
    }
  }

  public init(
    session: DraftSession, senders: [Draft.Sender], templates: [Draft.Template] = [],
    assistance: AssistanceSettings? = nil, compact: Bool = false, window: Bool = false,
    expand: ((DraftRevision) async throws -> Void)? = nil,
    admit: @escaping (DraftRevision) async throws -> Void
  ) {
    self.session = session
    openedID = session.value.id
    self.senders = senders
    supplied = templates
    self.admit = admit
    self.expand = expand
    #if os(macOS)
      opening = window ? .window : .dock
    #else
      opening = compact ? .sheet : (session.value.response == nil ? .card : .dock)
    #endif
    session.collectText = { [weak self] in self?.collectText() ?? true }
    if let assistance {
      session.connect(assistance) { [weak self] in self?.currentEditor == true }
    }
  }

  public var assistance: AssistanceSession? { session.assistance }

  private var currentEditor: Bool {
    !busy && !closed && !detached && !question && draft.body.supportsNativeEditing
      && editor.finalText?.utf8.elementsEqual(draft.body.text.utf8) == true
  }

  public func assist(_ action: DraftAssistance) {
    guard let assistance, assistance.enabled, let selection = editor.selection else { return }
    if case .edit = action {
      let text = draft.body.text
      guard let indices = Range(NSRange(selection), in: text),
        hasVisibleText(selection.isEmpty ? text : String(text[indices]))
      else { return }
      #if os(iOS)
        if mobileOwner?.compact == false { expanded = true }
      #endif
    }
    assistance.draft(draft, selection: selection, action: action)
  }

  #if os(macOS)
    func translate(to language: TranslationLanguage) {
      guard let selection = editor.selection, selectedText == true else { return }
      assistance?.translate(draft, selection: selection, to: language)
    }

    /// Escape stops a running request before it closes the composer.
    func cancelWriting() -> Bool {
      guard review?.phase == .working else { return false }
      assistance?.cancel()
      return true
    }
  #endif

  public func accept(_ preview: AssistanceSession.Preview) {
    guard let assistance, case .preview(let live) = assistance.state, live.id == preview.id else {
      return
    }
    let old = draft
    var caret = 0
    edit { caret = try $0.apply(live) }
    if draft != old { editor.replace(body: old.body, caret: caret) }
    assistance.cancel()
  }

  var review: AssistanceSession.Review? { assistance?.draftReview }

  enum ReviewAction { case close, editDraft, retry, apply, undo }

  func respond(to displayed: AssistanceSession.Review, with action: ReviewAction) {
    guard let assistance, let live = review, live.id == displayed.id else { return }
    switch (action, live.phase) {
    case (.close, _): assistance.cancel()
    case (.editDraft, .failed(.clarification)):
      assistance.cancel()
      #if os(macOS)
        editor.view.window?.makeFirstResponder(editor.view)
      #else
        editor.view.becomeFirstResponder()
      #endif
    case (.retry, .dropped):
      if case .edit(let tool) = live.kind { assist(.edit(tool)) }
    case (.retry, _):
      assistance.continueDraft(draft, from: live)
    case (.apply, .preview(let preview)):
      let previous = draft.body
      accept(preview)
      if draft.body != previous { assistance.applied(live.kind) }
    case (.undo, .applied):
      guard let undo = editor.view.undoManager, undo.canUndo else { return }
      assistance.cancel()
      undo.undo()
    default: break
    }
  }

  public func placement(compact: Bool) -> Placement {
    if opening == .sheet || opening == .window { return opening }
    return compact || expanded ? .full : opening
  }

  /// Whether the Draft accepted the change.
  @discardableResult func edit(_ change: (inout Draft) throws -> Void) -> Bool {
    guard !closed, !busy, !detached, !question else { return false }
    do {
      var next = draft
      try change(&next)
      try apply(next)
      problem = retryHandoff == nil ? nil : .save(.save)
      return true
    } catch {
      problem = .editor
      return false
    }
  }

  private func apply(_ value: Draft) throws {
    guard value != draft else { return }
    var next = value
    next.updatedAt = Date.now.timeIntervalSince1970 * 1000
    try session.edit(next)
  }

  /// Takes the input that the Draft does not have yet. Returns whether the Draft has all of it now.
  @discardableResult func collectText() -> Bool {
    // Text that the Draft already has must not clear the composer's notice.
    guard !editor.text.utf8.elementsEqual(draft.body.text.utf8) else { return true }
    guard let text = editor.finalText else { return false }
    return edit { $0.body = try $0.body.editing(text) }
  }

  @discardableResult
  func enter(_ text: String, in field: Draft.Field, finish: Bool = false) -> Bool {
    edit { notices[field] = $0.enter(text, in: field, finish: finish) }
  }

  func choose(_ sender: Draft.Sender) {
    guard draft.connection != sender.connection || draft.from != sender.address else { return }
    let resolved = try? signed?(sender, false) ?? (sender: sender, confirmedAbsent: false)
    let sender = resolved?.sender ?? sender
    let old = draft
    let offer = offered
    edit {
      $0.changeSender(sender)
      if resolved == nil && $0.signatureEdit == .unedited {
        $0.signature = nil
        $0.signaturePending = true
      }
    }
    if draft.connection == sender.connection && draft.from == sender.address {
      if resolved?.confirmedAbsent == true {
        confirmedAbsences[sender.choiceID, default: 0] += 1
      }
      undoSender(old, offer: offer)
      signatureUnavailable = resolved == nil && draft.signatureEdit == .unedited
      offered =
        resolved != nil && draft.signatureEdit != .kept && draft.signature != sender.signature
        ? sender : nil
    }
  }

  private func undoSender(_ old: Draft, offer: Draft.Sender?) {
    let unavailable = signatureUnavailable
    let sender = Draft.Sender(connection: old.connection, address: old.from).choiceID
    let absence = confirmedAbsences[sender]
    editor.view.undoManager?.registerUndo(withTarget: self) { model in
      guard !model.busy, !model.closed, !model.detached else { return }
      model.undoSender(model.draft, offer: model.offered)
      let settled = old.signaturePending == true && absence != model.confirmedAbsences[sender]
      model.edit {
        $0.connection = old.connection
        $0.from = old.from
        $0.signature = old.signature
        $0.signatureEdit = old.signatureEdit
        $0.signaturePending = settled ? nil : old.signaturePending
      }
      model.signatureUnavailable = unavailable && !settled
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
    guard draft.body.supportsNativeEditing, let offset = editor.selectionEnd else {
      problem = .editor; return
    }
    let cached = draft
    var old = cached
    var caret = offset
    edit {
      $0.body = try $0.body.editing(editor.text)
      old = $0
      caret = try $0.insert(template, at: offset)
    }
    guard draft != cached else { return }
    editor.replace(body: old.body, subject: old.subject, caret: caret)
  }

  /// Use the descriptor paired with this source when the response was created.
  public func importForwardedFile(_ asset: DraftAsset, read: () async throws -> Data) async {
    guard draft.response?.kind == .forward, draft.attachments?.contains(asset) == true,
      asset.state == .importing
    else { return }
    await attach(asset, read: read)
  }

  func remove(_ file: DraftAsset) {
    edit {
      $0.attachments?.removeAll { $0.id == file.id }
      if $0.attachments?.isEmpty == true { $0.attachments = nil }
    }
    if !draft.assets.contains(file) { reading.remove(file.id) }
  }

  #if os(macOS)
    func accepts(dropped urls: [URL]) -> Bool {
      !urls.isEmpty && urls.count <= 20 && urls.allSatisfy(\.isFileURL) && !busy && !question
    }
  #endif

  /// The file importer's result. A failure shows the same problem as a file that was not added.
  func imported(_ result: Result<URL, any Error>) async {
    switch result {
    case .success(let url): await attach([url])
    case .failure: if !busy, !closed, !detached, !question { problem = .attachment }
    }
  }

  func attach(_ urls: [URL]) async {
    for url in urls {
      await attach(Self.asset(url)) { try await session.pickedBytes(url) }
    }
  }

  /// The file's MIME type comes from its extension.
  static func asset(_ url: URL) -> DraftAsset {
    DraftAsset(
      name: url.lastPathComponent,
      type: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
        ?? "application/octet-stream")
  }

  func attach(_ asset: DraftAsset, read: () async throws -> Data) async {
    await attach(asset) { (nil, try await read()) }
  }

  /// The photo library names a photo only once it has read it, so `asset` stands in for it.
  func attach(_ asset: DraftAsset, load: () async throws -> (name: String?, bytes: Data)) async {
    var asset = asset
    guard !busy, !detached, !closed, !question, reading.insert(asset.id).inserted else { return }
    defer { reading.remove(asset.id) }
    if !draft.assets.contains(asset) { edit { $0.attachments = ($0.attachments ?? []) + [asset] } }
    guard draft.assets.contains(asset) else { return }
    do {
      try await session.checkpoint()
      guard !detached, draft.assets.contains(asset) else { return }
      let (name, bytes) = try await load()
      guard !detached, !Task.isCancelled, draft.assets.contains(asset) else {
        throw DraftFailure.invalid
      }
      guard bytes.count <= DraftAsset.limit else { throw DraftFailure.tooLarge }
      if let name, let index = draft.attachments?.firstIndex(of: asset) {
        let named = Self.asset(URL(filePath: name))
        asset.name = named.name
        asset.type = named.type
        edit { $0.attachments?[index] = asset }
      }
      try await session.complete(asset, bytes: bytes)
    } catch {
      guard draft.attachments?.contains(asset) == true else { return }
      edit { draft in
        if let index = draft.attachments?.firstIndex(of: asset) {
          draft.attachments?[index].state = .failed
          if error as? DraftFailure == .tooLarge { draft.attachments?[index].reason = "too-large" }
        }
      }
      problem = .attachment
    }
  }

  var onKeepEditing: (() -> Void)?
  func dismissQuestion() { question = false }
  public func keepEditing() {
    question = false
    onKeepEditing?()
  }
  /// Tear down while the editor is still mounted, and return its last native text.
  public func retire() -> UnsavedDraft? {
    guard !closed, !detached else { return nil }
    var value = draft
    if let text = editor.finalText, let body = try? value.body.editing(text), body != value.body {
      value.body = body
      value.updatedAt = Date.now.timeIntervalSince1970 * 1000
    }
    tearDown()
    return session.retire(value)
  }

  public func tearDown() {
    retryHandoff = nil
    assistance?.cancel()
    detached = true
    question = false
    editor.lock(true)
  }

  public var canSend: Bool { !busy && !closed && !question && !detached && sendProblem == nil }

  public func perform(_ action: Action) async {
    await perform(action, handoff: nil)
  }

  /// Keep the source editor attached until the receiving window accepts this exact revision.
  /// `prepare` returns false when the user cancels, and throws when the return can be retried.
  public func returnToInbox(
    prepare: @escaping () async throws -> Bool = { true },
    _ receive: @escaping (DraftRevision) async throws -> Void
  ) async {
    await perform(.save, handoff: Handoff(prepare: prepare, receive: receive))
  }

  func retrySave() async {
    await perform(.save, handoff: retryHandoff)
  }

  private func perform(_ action: Action, handoff: Handoff?) async {
    guard !busy, !closed, !detached, !Task.isCancelled else { return }
    defer { if !closed && !question { onKeepEditing?() } }
    assistance?.cancel()
    question = false
    let retry = retryHandoff
    retryHandoff = handoff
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
    if let handoff {
      var pending = retry
      var ready = false
      do { ready = try await handoff.prepare() } catch { pending = handoff }
      guard ready, !detached, !Task.isCancelled else {
        retryHandoff = pending
        if pending != nil { problem = .save(.save) }
        return
      }
    }
    var failure = Problem.editor
    do {
      var value = draft
      value.body = try value.body.editing(body)
      try apply(value)
      failure = .save(action)
      switch action {
      case .close:
        let empty = value.isBlank
        if !empty && session.changed {
          question = true
          // Keeping the editor also keeps the return it still owes.
          retryHandoff = retry
          if retry != nil { problem = .save(.save) }
          return
        }
        try await session.close(empty ? .empty : .keep)
      case .discard:
        try await session.close(discard: true)
      case .save, .send, .expand:
        failure = .recipient
        try value.finishEntries()
        try apply(value)
        notices.removeAll()
        failure = .save(action)
        if action == .send && moved { return }
        let saved = try await session.save(action == .send ? .send : .displayed)
        // Storage still had the Draft, so the Outbox never got it.
        unconfirmed = false
        guard !detached, !Task.isCancelled, saved.draft == draft else { return }
        if action == .send {
          guard editor.finalText == body else { problem = .editor; return }
          if let reason = sendProblem { problem = reason; return }
          failure = .send
          uncarried = nil
          try await admit(saved)
        } else if action == .expand {
          guard let expand else { throw DraftFailure.unavailable }
          try await expand(saved)
        }
        if let handoff { try await handoff.receive(saved) }
        retryHandoff = nil
        // The action succeeded. A cleanup error must never make Send available again.
        closed = true
        try? await session.close(.saved)
        return
      }
      closed = true
    } catch {
      if error is UnconfirmedSend { unconfirmed = true }
      if !detached { problem = addressProblem(error) ?? failure }
    }
  }
}
