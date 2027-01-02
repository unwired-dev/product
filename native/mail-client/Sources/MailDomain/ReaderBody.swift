import MessageDocument

/// A single in-memory presentation. The plain alternative stays available if rendering fails.
public struct ReaderBody: Sendable {
  public let plainText: String
  public let rich: Rich?
  /// The names in To and Cc, or the address of a recipient without a readable name.
  package var recipients: (to: [String], cc: [String])?

  /// Whether the plain text only describes images, whose layout the reader refused.
  package var onlyDescribes = false
  /// Whether the plain text came from a document, without what marked its quotations and links.
  package let isFlattened: Bool
  /// Whether the plain text is on the screen, because the document could not be shown.
  package var showsPlain = false

  public struct Rich: Sendable {
    public let document: String
    package typealias Run = (inline: Int?, remote: Int?, text: String)
    /// `images` are the inline images without which nothing of the link shows. It is empty when
    /// something else does.
    package typealias Link = (runs: [Run], href: String, images: [Int])
    package let linkRuns: [Link]
    /// The links a person can choose: those that show something, at most 200.
    public let offeredLinks: Set<Int>
    package static let linkLimit = 200
    public var links: [(text: String, href: String)] {
      linkRuns.indices.map { link(at: $0, displayed: []) }
    }

    /// Keep a description only while its placeholder is painted or the link has no text.
    package func link(at index: Int, displayed: Set<Int>) -> (text: String, href: String) {
      let link = linkRuns[index]
      let label = link.runs.compactMap { run -> String? in
        if let id = run.inline, inlineImages[id] != nil { return nil }
        if let id = run.remote, displayed.contains(id) { return nil }
        return run.text
      }.joined()
      let text = hasVisibleText(label) ? label : link.runs.map(\.text).joined()
      return (text.split(whereSeparator: \.isWhitespace).joined(separator: " "), link.href)
    }
    public let remoteImages: [String]

    public let inlineImages: [Int: ReaderImage]
    /// The text the document shows, without what the sender hid and the images' descriptions.
    package let text: String
    /// Whether the message shows text, such as an image's description, without its images.
    package let hasText: Bool

    /// Whether both show the same document with links that lead to the same places. The document
    /// itself names no destination.
    package func matches(_ other: Rich) -> Bool {
      document == other.document && linkRuns.map(\.href) == other.linkRuns.map(\.href)
    }

    package init(
      document: String, links: [Link], remoteImages: [String],
      inlineImages: [Int: ReaderImage], text: String, hasText: Bool
    ) {
      self.text = text
      self.hasText = hasText
      self.inlineImages = inlineImages
      self.document = document
      self.linkRuns = links
      offeredLinks = Set(
        links.indices.lazy.filter { index in
          let images = links[index].images
          return images.isEmpty || images.contains { inlineImages[$0] != nil }
        }.prefix(Self.linkLimit))
      self.remoteImages = remoteImages
    }
  }

  /// The start of the text the reader shows, on one line. An image's description is left out, as
  /// the image takes its place once it loads. Empty when the reader shows no other text: the plain
  /// alternative can have text the reader does not show.
  package var preview: String {
    let words = (rich?.text ?? plainText).split(whereSeparator: \.isWhitespace).lazy
      .map { $0.filter { hasVisibleText(String($0)) } }.filter { !$0.isEmpty }.prefix(255)
    return String(words.joined(separator: " ").prefix(255))
  }

  /// Whether the plain alternative shows when none of the images do: without them, nothing else
  /// would.
  package var plainStandsIn: Bool {
    guard let rich else { return false }
    return rich.remoteImages.isEmpty && !rich.hasText && hasVisibleText(plainText)
  }

  /// Whether Microsoft called the message a draft, whose text can change under the same ID. Nil for
  /// Gmail, and for a saved body that does not say.
  package var isDraft: Bool?
  /// Tells the source of a Microsoft message or a saved body from another one.
  package private(set) var source: Int?

  package mutating func came(fromHTML html: String?, text: String?, draft: Bool?) {
    var hasher = Hasher()
    hasher.combine(html)
    hasher.combine(text)
    source = hasher.finalize()
    isDraft = draft
  }

  package init(plainText: String, rich: Rich?, isFlattened: Bool = false) {
    self.plainText = plainText
    self.isFlattened = isFlattened
    self.rich = rich
  }
}

/// The encrypted v2 cache entry in packages/mail-core/src/body-document.ts.
public protocol CachedBodyStore: MailboxStore {
  func body(id: String, readOnly: Bool) async throws -> String?
  /// Which of these messages have a saved body. It asks Unwired's server about this device once.
  func savedBodies(_ ids: [String]) async throws -> Set<String>
  /// The saved bodies in the order of `ids`, for a search that `savedBodies` began. It neither asks
  /// about this device again nor changes which bodies eviction keeps. Ask for few at a time: a lock
  /// cannot drop them before they are returned, and other operations wait.
  func bodies(_ ids: [String]) async throws -> [String?]
}

public protocol WritableBodyStore: CachedBodyStore {
  /// False when the body does not fit beside the protected ones. Without `preflight`, it is saved
  /// without asking Unwired's server about this device.
  @discardableResult func cache(
    _ document: String, id: String, preflight: Bool, protectedIDs: [String],
    revision: MailboxRevision
  ) async throws(MailboxFailure) -> Bool
}

/// IMAP names every message that left, so its saved body leaves in the same commit.
public protocol IMAPBodyCache: WritableBodyStore {
  func commit(
    document: String, expectedRevision: MailboxRevision,
    history: (segments: [String: String], keep: Set<String>)?, removing bodies: Set<String>
  ) async throws(MailboxFailure) -> MailboxRevision
}

/// Local data for an app-issued placeholder. Never a sender-supplied URL.
public struct ReaderImage: Sendable {
  public let source: String
  public let width, height: Int
  package let bytes: Int

  package init(source: String, width: Int, height: Int, bytes: Int) {
    self.source = source
    self.width = width
    self.height = height
    self.bytes = bytes
  }
}

public struct LinkInspection: Sendable {
  /// Named as in the catalog's `linkWarnings`, in the order a person reads them.
  public enum Warning: String, CaseIterable, Sendable {
    case direction, text, insecure, international, numeric, credentials, forwards
  }
  public let destination: String
  public let warnings: Set<Warning>

  package init(destination: String, warnings: Set<Warning>) {
    self.destination = destination
    self.warnings = warnings
  }
}

package func hasVisibleText(_ text: String) -> Bool { text.hasVisibleText }
