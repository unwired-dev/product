import Foundation
import MailContent
import MailDomain

/// A single open message. Only immutable presentation values go to the host.
public actor MessageReader {
  package static func printPage(_ message: InboxMessage, body: ReaderBody) -> String {
    printedMessage(message, body: body)
  }

  public nonisolated let body: ReaderBody
  public nonisolated let attachments: [ReceivedAttachment]
  /// A refused attachment grant still leaves the message text available.
  public nonisolated let attachmentFailure: MailboxFailure?
  struct Context: Sendable {
    let worker: MailboxWorker
    let row: MailboxWorker.Row
    let inbox: MailboxWorker.Inbox
    let profile: String
    var scope: MailboxScope { worker.scope }
  }
  nonisolated let context: Context?
  package nonisolated let correspondence: [String: String]?
  package nonisolated let attachmentInventoryComplete: Bool
  nonisolated let messageID: String?
  public nonisolated let invitation: Invitation?
  // Presentation reads the parsed event without depending on MailContent.
  public typealias Event = Invitation
  public nonisolated let unreadableInvitation: Bool
  public nonisolated let unsubscribe: UnsubscribeOffer?
  private var presenting = false
  private let validate: @Sendable () async throws -> Void
  struct Downloads: Sendable {
    let store: any AttachmentStore
    let fetch: @Sendable (ReceivedAttachment) async throws -> Data
  }
  private let downloads: Downloads?
  private let sender: String?
  private var closed = false
  private var downloading: [String: Task<Data, any Error>] = [:]

  public enum Policy: String, Codable, Sendable { case never, ask, always }
  private let makeTransfer: @Sendable () -> any RemoteImages
  private var transfer: (any RemoteImages)?
  private var policy = Policy.never
  private var consent = false
  private var nearby: Set<Int> = []
  private var pending: [String: Task<Data?, any Error>] = [:]
  private var refused: Set<String> = []
  private var loaded: [String: ReaderImage] = [:]
  private var displayed: Set<Int> = []
  private var attempts = 0
  private var budget: ImageBudget

  init(
    body: ReaderBody, sender: String?, attachments: [ReceivedAttachment]? = nil,
    attachmentFailure: MailboxFailure? = nil, downloads: Downloads? = nil,
    context: Context? = nil, calendar: String? = nil, headers: ActionHeaders? = nil,
    transfer: @escaping @Sendable () -> any RemoteImages,
    validate: @escaping @Sendable () async throws -> Void
  ) {
    self.context = context
    messageID = headers?.messageId.flatMap { isMessageID($0) ? $0 : nil }
    let invitation = try? calendar.map(Invitation.init)
    self.invitation = invitation
    unreadableInvitation = calendar != nil && invitation == nil
    var fields = headers
    if fields?.from == nil { fields?.from = sender }
    correspondence = fields?.correspondence
    unsubscribe = fields?.offer
    self.body = body
    self.sender = sender
    self.attachments = attachments ?? []
    attachmentInventoryComplete = attachments != nil && attachmentFailure == nil
    self.attachmentFailure = attachmentFailure
    self.downloads = downloads
    self.makeTransfer = transfer
    self.validate = validate
    budget = ImageBudget(inline: body.rich?.inlineImages ?? [:])
  }

  // Keep the parsed message, but bind every action to the newly validated result. A previous
  // reader (including a file already handed to a Draft) retains its original revision checks.
  private init(
    refreshing previous: isolated MessageReader, context: Context, downloads: Downloads?,
    validate: @escaping @Sendable () async throws -> Void
  ) {
    self.context = context
    self.downloads = downloads
    self.validate = validate
    body = previous.body
    sender = previous.sender
    attachments = previous.attachments
    attachmentFailure = previous.attachmentFailure
    attachmentInventoryComplete = previous.attachmentInventoryComplete
    messageID = previous.messageID
    correspondence = previous.correspondence
    invitation = previous.invitation
    unreadableInvitation = previous.unreadableInvitation
    unsubscribe = previous.unsubscribe
    makeTransfer = previous.makeTransfer
    // The document stays on screen. Keep its limits and visible link warnings across revisions.
    transfer = previous.transfer
    budget = previous.budget
    displayed = previous.displayed
    attempts = previous.attempts
    refused = previous.refused
    loaded = previous.loaded
  }

  func refreshed(for row: MailboxWorker.Row, in inbox: MailboxWorker.Inbox) async throws
    -> MessageReader
  {
    try check()
    guard let context, context.inbox.id == inbox.id, context.row.message.identifies(row.message)
    else { throw MailboxFailure.invalidated }
    let worker = context.worker
    let next = Context(worker: worker, row: row, inbox: inbox, profile: context.profile)
    let result: MessageReader
    if let original = context.row.imap {
      let id = try await worker.imapID(row, in: inbox)
      guard id.folder.utf8.elementsEqual(original.folder.utf8), id.uid == original.uid,
        id.uidValidity == original.uidValidity, let source = downloads?.store as? any MessageSource,
        source.scope == id.scope
      else { throw MailboxFailure.invalidated }
      result = MessageReader(refreshing: self, context: next, downloads: downloads) {
        guard try await !worker.bodyAccess(row, in: inbox).cacheOnly else {
          throw MailboxFailure.invalidated
        }
        try await source.validate()
      }
    } else {
      let files = await worker.downloads(for: row, in: inbox)
      result = MessageReader(refreshing: self, context: next, downloads: files) {
        _ = try await worker.bodyAccess(row, in: inbox)
      }
    }
    try await result.requireCurrent()
    try check()
    return result
  }

  public static func open(
    _ message: IMAPMessageID, from source: any MessageSource,
    transfer: @escaping @Sendable () -> any RemoteImages
  ) async throws -> MessageReader {
    try await open(message, from: source, transfer: transfer, validate: {})
  }

  static func open(
    _ message: IMAPMessageID, from source: any MessageSource, context: Context? = nil,
    transfer: @escaping @Sendable () -> any RemoteImages,
    validate: @escaping @Sendable () async throws -> Void
  ) async throws -> MessageReader {
    let mime = try await read(message, from: source)
    let reader = try MessageReader(
      body: mime.presentation(), sender: mime.sender, attachments: mime.attachments(),
      downloads: Downloads(store: source) { descriptor in
        let mime = try await Self.read(message, from: source)
        return try mime.download(descriptor)
      },
      context: context, calendar: try? mime.calendar(), headers: mime.headers, transfer: transfer,
      validate: {
        try await validate()
        try await source.validate()
      })
    try await validate()
    try await source.validate()
    try Task.checkCancellation()
    return reader
  }

  static func read(_ message: IMAPMessageID, from source: any MessageSource) async throws
    -> MIMEMessage
  {
    try Task.checkCancellation()
    guard message.scope == source.scope else { throw MailboxFailure.invalidated }
    let input = try await source.read(message)
    try await source.validate()
    try Task.checkCancellation()
    guard input.message == message, source.scope == message.scope else {
      throw MailboxFailure.invalidated
    }
    return try MIMEMessage(input)
  }

  private func check() throws {
    try Task.checkCancellation()
    guard !closed else { throw MailboxFailure.invalidated }
  }

  // A Graph search is pinned to one mailbox revision. Advance only through
  // this reader's own consecutive response writes, never an intervening sync.
  private var responseRevision: Int?

  func saveResponse(
    _ next: InvitationRecord?, replacing previous: InvitationRecord?, revision: InvitationRecord
  ) async throws {
    guard let context else { throw MailboxFailure.invalidated }
    let expected = responseRevision ?? context.row.searchRevision
    let write = try await context.worker.mailbox.saveResponse(
      next, replacing: previous, revision: revision,
      expected: next == revision && next?.kind == "unknown" ? expected : nil)
    if expected == write.base { responseRevision = write.saved }
  }

  package func requireCurrent() async throws {
    try check()
    if let context, let responseRevision {
      _ = try await context.worker.bodyAccess(
        context.row, in: context.inbox, acknowledged: responseRevision)
    } else {
      try await validate()
    }
    try check()
  }

  /// Native panels own presentation. A temporary download belongs only to this export.
  public func exportAttachment(
    at index: Int,
    present: @MainActor @Sendable (URL, String) async throws -> Bool
  ) async throws -> Bool {
    guard !presenting, let store = downloads?.store as? any AttachmentExport else {
      throw MailboxFailure.unavailable
    }
    presenting = true
    defer { presenting = false }
    let file = try await download(at: index)
    let saved: Bool
    do {
      let url = try await store.exportURL(file)
      try await requireCurrent()
      saved = try await present(url, attachments[index].name)
    } catch {
      try await store.discard(file)
      if error is CancellationError { return false }
      throw error
    }
    try await store.discard(file)
    return saved
  }

  public func printMessage(
    plainTextOnly: Bool = false,
    present: @MainActor @Sendable (String, String) async throws -> Bool
  )
    async throws -> Bool
  {
    guard !presenting, let message = context?.row.message else { throw MailboxFailure.unavailable }
    presenting = true
    defer { presenting = false }
    let displayed = plainTextOnly ? ReaderBody(plainText: body.plainText, rich: nil) : body
    let page = printedMessage(message, body: displayed)
    try await requireCurrent()
    do { return try await present(page, message.subject) } catch is CancellationError {
      return false
    }
  }

  public func organize(_ action: GmailAction) async throws -> MailboxWorker.Undo? {
    guard let context else { throw MailboxFailure.invalidated }
    try await requireCurrent()
    return try await context.worker.organize(
      action, rows: [context.row], in: context.inbox, acknowledged: responseRevision)
  }

  public func close() {
    closed = true
    for task in downloading.values { task.cancel() }
    withdraw()
  }

  public func download(at index: Int, protecting files: Set<String> = []) async throws -> String {
    guard let source = downloads?.store else { throw MailboxFailure.unavailable }
    let bytes = try await attachmentBytes(at: index)
    let file = try await source.save(
      name: attachments[index].name, bytes: bytes, message: context?.row.message.id ?? "",
      protecting: files)
    do {
      try await requireCurrent()
      return file
    } catch {
      try await source.discard(file)
      throw error
    }
  }

  // Once admitted to a Draft, the import no longer belongs to the reader UI.
  // Its source still checks the original mailbox, row and attachment identity.
  package nonisolated func forwardedFile(_ descriptor: ReceivedAttachment)
    -> @Sendable () async throws -> Data
  {
    { [downloads, validate] in
      guard let downloads, descriptor.downloadable else { throw MailboxFailure.unavailable }
      try Task.checkCancellation()
      try await validate()
      let bytes = try await downloads.fetch(descriptor)
      try await validate()
      try Task.checkCancellation()
      return bytes
    }
  }

  package func attachmentBytes(at index: Int) async throws -> Data {
    try check()
    guard let downloads, attachments.indices.contains(index) else {
      throw MailboxFailure.unavailable
    }
    let descriptor = attachments[index]
    guard descriptor.downloadable, downloading[descriptor.locator] == nil else {
      throw MailboxFailure.unavailable
    }
    let task = Task {
      try await requireCurrent()
      return try await downloads.fetch(descriptor)
    }
    downloading[descriptor.locator] = task
    defer { downloading[descriptor.locator] = nil }
    let bytes = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    try await requireCurrent()
    return bytes
  }

  public func inspectLink(at index: Int) async throws -> LinkInspection {
    try await requireCurrent()
    guard let rich = body.rich, rich.linkRuns.indices.contains(index) else {
      throw MailboxFailure.unavailable
    }
    return inspect(rich.link(at: index, displayed: displayed))
  }

  /// Unknown settings block even a one-time grant. An override belongs to this connection.
  public func configure(
    device: Policy?, connection: Policy? = nil, allowedSenders: Set<String> = []
  ) {
    policy = device.map { connection ?? $0 } ?? .never
    if policy == .ask, let sender, !sender.isEmpty, allowedSenders.contains(sender) {
      policy = .always
    }
    if policy == .never { consent = false }
    if !authorized { withdraw() }
  }

  public func loadImages() {
    if !closed, policy == .ask { consent = true }
  }

  private var authorized: Bool { !closed && (policy == .always || (policy == .ask && consent)) }

  private func withdraw() {
    for task in pending.values { task.cancel() }
    loaded.removeAll()
    displayed.removeAll()
    budget = ImageBudget(inline: body.rich?.inlineImages ?? [:])
  }

  /// The isolated host reports occurrence indexes within one viewport of the visible area.
  public func visibleImages(_ indexes: Set<Int>) {
    guard let images = body.rich?.remoteImages else { return }
    nearby = indexes.filter { images.indices.contains($0) }
    let wanted = Set(nearby.map { images[$0] })
    for (url, task) in pending where !wanted.contains(url) { task.cancel() }
  }

  public func remoteImage(at index: Int) async throws -> ReaderImage? {
    try await requireCurrent()
    guard authorized, nearby.contains(index), let images = body.rich?.remoteImages,
      let url = URL(string: images[index], encodingInvalidCharacters: false)
    else { return nil }
    let key = images[index]
    if let image = loaded[key] {
      guard displayed.contains(index) || budget.reserve(image) else { return nil }
      displayed.insert(index)
      return image
    }
    guard !refused.contains(key), attempts < 20, pending.count < 6, pending[key] == nil else {
      return nil
    }
    attempts += 1
    let transport = transfer ?? makeTransfer()
    transfer = transport
    let task = Task {
      try Task.checkCancellation()
      return try await transport.image(url)
    }
    pending[key] = task
    defer { pending[key] = nil }
    let data = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    try await requireCurrent()
    // Visibility cancels the transfer only when no occurrence of this URL is wanted.
    // A refusal applies to every occurrence even if the initiating one scrolled away.
    guard !task.isCancelled, authorized else { return nil }
    var validation = ImageBudget()
    guard let data, let image = validation.admit(data, remote: true) else {
      refused.insert(key)
      return nil
    }
    guard nearby.contains(index), budget.reserve(image) else { return nil }
    displayed.insert(index)
    loaded[key] = image
    return image
  }
}
