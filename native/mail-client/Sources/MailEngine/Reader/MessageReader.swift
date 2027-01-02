import Foundation
import MailContent
import MailDomain
import Synchronization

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
    func at(_ row: MailboxWorker.Row, in inbox: MailboxWorker.Inbox) -> Self {
      .init(worker: worker, row: row, inbox: inbox, profile: profile)
    }
  }
  // A commit can list the open message again at a later revision. The reader follows it there, so
  // that work under way, consent and image limits belong to one opening.
  private struct Binding: Sendable {
    let context: Context?
    let downloads: Downloads?
    let validate: @Sendable () async throws -> Void
    var next: MessageReader?
    /// A Graph search is pinned to one mailbox revision. Advances only through the message's own
    /// consecutive response writes, never an intervening sync.
    var acknowledged: Int?
    var revision: Int? { acknowledged ?? context?.row.searchRevision }
  }
  private nonisolated let binding: Mutex<Binding>
  nonisolated var context: Context? { binding.withLock(\.context) }
  /// The revision of the row this reader acts on.
  package nonisolated var revision: Int? { context?.row.searchRevision }
  private var downloads: Downloads? { binding.withLock(\.downloads) }
  package nonisolated let correspondence: [String: String]?
  package nonisolated let attachmentInventoryComplete: Bool
  /// Why the message may have files that `attachments` leaves out. Nil once its list is known, even
  /// if an inline image did not load.
  package nonisolated let attachmentListFailure: MailboxFailure?
  nonisolated let messageID: String?
  public nonisolated let invitation: Invitation?
  /// The source of the invitation, for a reader that takes over but could not load it.
  package nonisolated let calendar: String?
  // Presentation reads the parsed event and dates without depending on MailContent.
  public typealias Event = Invitation
  package typealias Mention = MentionedDate
  /// The `Date` header.
  private nonisolated let sent: String?
  public nonisolated let unreadableInvitation: Bool
  public nonisolated let unsubscribe: UnsubscribeOffer?
  private var presenting = false
  struct Downloads: Sendable {
    let store: any AttachmentStore
    let fetch: @Sendable (ReceivedAttachment) async throws -> Data
  }
  private let sender: String?
  private var closed = false
  private var showsImages = true
  private var downloading: [String: Task<Data, any Error>] = [:]

  public enum Policy: String, Codable, Sendable { case never, ask, always }
  private let makeTransfer: @Sendable () -> any RemoteImages
  private var allowance = RemoteImageAllowance()
  /// Twelve transfers at a time for all the messages of the device's account.
  private static let transfers = WaitLine(slots: 12)
  private var policy = Policy.never
  private var consent = false
  private var nearby: Set<Int> = []
  private var pending: [String: Task<Data?, any Error>] = [:]
  private var displayed: Set<Int> = []
  private var budget: SharedImageBudget
  private var reserved = [ReaderImage]()
  private var heldBack = false
  private var returned: @Sendable () -> Void = {}
  private var lost: @Sendable (MailboxFailure) -> Void = { _ in }

  init(
    body: ReaderBody, sender: String?, attachments: [ReceivedAttachment]? = nil,
    attachmentFailure: MailboxFailure? = nil, downloads: Downloads? = nil,
    context: Context? = nil, calendar: String? = nil, headers: ActionHeaders? = nil,
    transfer: @escaping @Sendable () -> any RemoteImages,
    validate: @escaping @Sendable () async throws -> Void
  ) {
    binding = Mutex(Binding(context: context, downloads: downloads, validate: validate))
    messageID = headers?.messageId.flatMap { isMessageID($0) ? $0 : nil }
    sent = headers?.date
    self.calendar = calendar
    let invitation = try? calendar.map(Invitation.init)
    self.invitation = invitation
    unreadableInvitation = invitation == nil && calendar.map(Invitation.isReply) == false
    var fields = headers
    if fields?.from == nil { fields?.from = sender }
    correspondence = fields?.correspondence
    unsubscribe = fields?.offer
    self.body = body.naming(headers)
    self.sender = sender
    self.attachments = attachments ?? []
    attachmentInventoryComplete = attachments != nil && attachmentFailure == nil
    self.attachmentFailure = attachmentFailure
    attachmentListFailure = attachments == nil ? attachmentFailure ?? .unavailable : nil
    self.makeTransfer = transfer
    budget = SharedImageBudget(inline: body.rich?.inlineImages ?? [:])
  }

  /// Shares the display budget of the messages shown together, before this one loads an image, and
  /// takes the allowance of this opening of the message. The Thread reserves the inline images
  /// itself. `returned` runs whenever remote images give their room back, and `lost` when one of
  /// them finds the mailbox locked, or them or a link this device removed.
  package func share(
    _ budget: SharedImageBudget, _ allowance: RemoteImageAllowance,
    returned: @escaping @Sendable () -> Void, lost: @escaping @Sendable (MailboxFailure) -> Void
  ) {
    self.budget = budget
    self.allowance = allowance
    self.returned = returned
    self.lost = lost
  }

  /// The dates that a text of this message names, as this device counts them.
  @concurrent package nonisolated func dates(in text: String, received: Date) async -> [Mention] {
    Mention.all(
      in: text, sent: sent, received: received, zone: .current,
      languages: Locale.preferredLanguages.map(Locale.init(identifier:)) + [.current])
  }

  /// Whether a new request for missing files shows this reader. An invitation other than the one on
  /// the screen comes beside files that are still missing, also one that nobody can answer.
  package nonisolated func answersRetry(showing shown: String?) -> Bool {
    attachmentListFailure == nil || calendar != nil && calendar != shown
  }

  /// The reader that acts for the message now: this one, or the one that brought missing files.
  package nonisolated var current: MessageReader { binding.withLock(\.next)?.current ?? self }

  /// Whether the reader that acts now still has the invitation that this one answers. The files
  /// can show that an earlier copy named another meeting, or that this one is cancelled.
  package nonisolated var keepsInvitation: Bool {
    invitation != nil && current.invitation == invitation
  }

  /// Whether a print or export of this reader can go on. What replaced one that can be a draft's
  /// may be the sent message, with other images or recipients under the same text.
  package nonisolated var keepsBody: Bool {
    let shown = current
    return shown === self || !body.yields(to: shown.body)
  }

  /// `next` acts for the message from now on. What this reader still does, such as sending a
  /// response or loading the images of the document on the screen, ends as long as `next` may act.
  package nonisolated func handOver(to next: MessageReader) {
    let current = binding.withLock {
      $0.next = next
      return $0
    }
    if let base = current.context?.row.searchRevision, let saved = current.acknowledged {
      next.acknowledge(saved, after: base)
    }
  }

  /// Another reader shows the images from now on.
  package func stopImages() {
    showsImages = false
    release()
  }

  private func reserve(_ image: ReaderImage) -> Bool {
    guard budget.reserve(image) else {
      heldBack = true
      return false
    }
    reserved.append(image)
    return true
  }

  /// Whether an image did not fit since the last call. It can when another message returns some.
  package func takeHeldBack() -> Bool {
    defer { heldBack = false }
    return heldBack
  }

  /// Follows the open message to its row in a later revision of the list, once that row is valid.
  func follow(_ row: MailboxWorker.Row, in inbox: MailboxWorker.Inbox) async throws {
    try check()
    let current = binding.withLock(\.self)
    guard let context = current.context, context.inbox.id == inbox.id,
      context.row.message.identifies(row.message)
    else { throw MailboxFailure.invalidated }
    let worker = context.worker
    let next: Binding
    if let source = current.downloads?.store as? any MessageSource {
      let id = try await worker.imapID(row, in: inbox)
      guard let original = context.row.imap, id.folder.utf8.elementsEqual(original.folder.utf8),
        id.uid == original.uid, id.uidValidity == original.uidValidity, source.scope == id.scope
      else { throw MailboxFailure.invalidated }
      next = Binding(
        context: context.at(row, in: inbox), downloads: current.downloads,
        validate: {
          guard try await !worker.bodyAccess(row, in: inbox).cacheOnly else {
            throw MailboxFailure.invalidated
          }
          try await source.validate()
        })
    } else {
      next = Binding(
        context: context.at(row, in: inbox), downloads: await worker.downloads(for: row, in: inbox),
        validate: { _ = try await worker.bodyAccess(row, in: inbox) })
    }
    try await next.validate()
    try check()
    binding.withLock {
      var next = next
      next.next = $0.next
      // This reader can have saved again while it followed the row of an earlier save.
      if let saved = $0.acknowledged, let listed = row.searchRevision, listed < saved {
        next.acknowledged = saved
      }
      $0 = next
    }
  }

  public static func open(
    _ message: IMAPMessageID, from source: any MessageSource,
    transfer: @escaping @Sendable () -> any RemoteImages
  ) async throws -> MessageReader {
    try await open(message, from: source, transfer: transfer, validate: {})
  }

  static func open(
    _ message: IMAPMessageID, from source: any MessageSource, context: Context? = nil,
    keeping text: ReaderBody? = nil, transfer: @escaping @Sendable () -> any RemoteImages,
    save: @Sendable (CachedBody) async throws -> Void = { _ in },
    validate: @escaping @Sendable () async throws -> Void
  ) async throws -> MessageReader {
    let mime = try await read(message, from: source)
    let (body, copy) = try await mime.shown(
      as: "\(message.uidValidity).\(message.uid).\(message.folder)")
    let files = copy.attachments
    try await save(copy)
    let kept = text.flatMap { $0.stays(insteadOf: body, listed: files != nil) ? $0 : nil }
    let reader = MessageReader(
      body: kept ?? body, sender: mime.sender, attachments: files,
      attachmentFailure: files == nil ? .unavailable : nil,
      downloads: Downloads(store: source) { descriptor in
        let mime = try await Self.read(message, from: source)
        return try mime.download(descriptor)
      },
      context: context, calendar: copy.calendar, headers: copy.headers, transfer: transfer,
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

  /// Follows a response write of the message, here and in the reader that acts for it now.
  private nonisolated func acknowledge(_ saved: Int, after base: Int) {
    let next = binding.withLock {
      // The list may already have followed this write, or a later one.
      if $0.revision == base, let listed = $0.context?.row.searchRevision, listed < saved {
        $0.acknowledged = saved
      }
      return $0.next
    }
    next?.acknowledge(saved, after: base)
  }

  func saveResponse(
    _ next: InvitationRecord?, replacing previous: InvitationRecord?, revision: InvitationRecord
  ) async throws {
    guard let context else { throw MailboxFailure.invalidated }
    let expected = current.binding.withLock(\.revision)
    let mailbox = context.worker.mailbox
    let write = try await context.worker.publishing {
      try await mailbox.saveResponse(
        next, replacing: previous, revision: revision,
        expected: next == revision && next?.kind == "unknown" ? expected : nil)
    }
    acknowledge(write.saved, after: write.base)
  }

  package func requireCurrent() async throws {
    try check()
    let current = binding.withLock(\.self)
    if current.next == nil {
      do {
        if let context = current.context, let acknowledged = current.acknowledged {
          _ = try await context.worker.bodyAccess(
            context.row, in: context.inbox, acknowledged: acknowledged)
        } else {
          try await current.validate()
        }
      } catch  where binding.withLock(\.next) != nil {}
    }
    // Another reader can take over during the check above, and then only that one closes.
    if let next = binding.withLock(\.next) { try await next.requireCurrent() }
    try check()
  }

  /// Throws once the message is no longer on the screen. Asks nobody.
  package func requireOpen() async throws {
    if let next = binding.withLock(\.next) { try await next.requireOpen() }
    try check()
  }

  /// Checks the same access for a link, without letting the backend learn that one was used.
  private func requireCurrentLocally() async throws {
    try check()
    let binding = binding.withLock(\.self)
    guard let context = binding.context else { return try await requireCurrent() }
    let access = try await context.worker.bodyAccess(
      context.row, in: context.inbox, acknowledged: binding.acknowledged, locally: true)
    if context.row.imap != nil, let source = binding.downloads?.store as? any MessageSource {
      guard !access.cacheOnly else { throw MailboxFailure.invalidated }
      try await source.validate()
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
      action, rows: [context.row], in: context.inbox, acknowledged: binding.withLock(\.acknowledged)
    )
  }

  public func close() {
    closed = true
    for task in downloading.values { task.cancel() }
    release()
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
    { [binding = binding.withLock(\.self)] in
      guard let downloads = binding.downloads, descriptor.downloadable else {
        throw MailboxFailure.unavailable
      }
      try Task.checkCancellation()
      try await binding.validate()
      let bytes = try await downloads.fetch(descriptor)
      try await binding.validate()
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

  /// `shown` is the body on the screen, where descriptions can stand in for inline images, and
  /// `images` are the remote images that took the place of theirs.
  public func inspectLink(
    at index: Int, in shown: ReaderBody.Rich? = nil, displaying images: Set<Int> = []
  ) async throws -> LinkInspection {
    // A lock found here only refuses the link. The app hides the mail when the device locks, and a
    // window that withdraws it reads the mailbox again, which asks the backend.
    do { try await requireCurrentLocally() } catch MailboxFailure.deviceRevoked {
      lost(.deviceRevoked)
      throw MailboxFailure.deviceRevoked
    }
    guard let rich = shown ?? body.rich, rich.offeredLinks.contains(index) else {
      throw MailboxFailure.unavailable
    }
    return inspect(rich.link(at: index, displayed: images))
  }

  /// Unknown settings block even a one-time grant. An override belongs to this connection.
  public func configure(
    device: Policy?, connection: Policy? = nil, allowedSenders: Set<String> = []
  ) {
    policy = device.map { connection ?? $0 } ?? .never
    if policy == .ask, let sender, !sender.isEmpty, allowedSenders.contains(sender) {
      policy = .always
    }
    if policy == .never {
      consent = false
      allowance.forget()
    }
    if !authorized { release() }
  }

  public func loadImages() {
    if !closed, policy == .ask { consent = true }
  }

  private var authorized: Bool {
    !closed && showsImages && (policy == .always || (policy == .ask && consent))
  }

  /// Returns the room of the remote images shown, as when their document goes away.
  package func release() {
    for task in pending.values { task.cancel() }
    displayed.removeAll()
    guard !reserved.isEmpty else { return }
    budget.release(reserved)
    reserved = []
    returned()
  }

  /// The isolated host reports occurrence indexes within one viewport of the visible area.
  public func visibleImages(_ indexes: Set<Int>) {
    guard let images = body.rich?.remoteImages else { return }
    nearby = indexes.filter { images.indices.contains($0) }
    let wanted = Set(nearby.map { images[$0] })
    for (url, task) in pending where !wanted.contains(url) { task.cancel() }
  }

  /// `permitted` is the device's choice now, which can change while the transfer waits its turn.
  public func remoteImage(
    at index: Int, while permitted: @escaping @MainActor @Sendable () -> Bool = { true }
  ) async throws -> ReaderImage? {
    do { return try await image(at: index, while: permitted) } catch let failure as MailboxFailure
      where failure == .locked || failure == .deviceRevoked
    {
      lost(failure)
      throw failure
    }
  }

  private func image(
    at index: Int, while permitted: @escaping @MainActor @Sendable () -> Bool
  ) async throws -> ReaderImage? {
    try await requireCurrent()
    guard authorized, nearby.contains(index), let images = body.rich?.remoteImages,
      let url = URL(string: images[index], encodingInvalidCharacters: false)
    else { return nil }
    let key = images[index]
    if let image = allowance.image(key) {
      guard displayed.contains(index) || reserve(image) else { return nil }
      displayed.insert(index)
      return image
    }
    guard pending.count < 6, pending[key] == nil else { return nil }
    // Scrolling away or losing permission cancels a transfer that still waits for its turn.
    let task = Task { () -> Data? in
      try await Self.transfers.run {
        try await requireCurrent()
        guard await permitted(), authorized else { throw CancellationError() }
        return try await allowance.attempt(key, making: makeTransfer)?.image(url)
      }
    }
    pending[key] = task
    defer { pending[key] = nil }
    let data = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    // Visibility cancels the transfer only when no occurrence of this URL is wanted.
    // A refusal applies to every occurrence even if the initiating one scrolled away.
    guard !task.isCancelled, authorized else { return nil }
    var validation = ImageBudget()
    guard let data, let image = validation.admit(data, remote: true) else {
      allowance.refuse(key)
      return nil
    }
    // One permission asks for an image once, so it stays at hand even without room to show it.
    if policy == .ask { allowance.keep(image, for: key) }
    guard nearby.contains(index), reserve(image) else { return nil }
    // A commit during the transfer refuses this request. The next one finds the image here.
    allowance.keep(image, for: key)
    displayed.insert(index)
    try await requireCurrent()
    guard authorized, nearby.contains(index) else { return nil }
    return image
  }
}
