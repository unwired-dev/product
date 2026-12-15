/// A single in-memory presentation. The plain alternative stays available if rendering fails.
public struct ReaderBody: Sendable {
  public let plainText: String
  public let rich: Rich?

  public struct Rich: Sendable {
    public let document: String
    public let links: [(text: String, href: String)]
    public let remoteImages: [String]

    public let inlineImages: [Int: ReaderImage]

    package init(
      document: String, links: [(text: String, href: String)], remoteImages: [String],
      inlineImages: [Int: ReaderImage]
    ) {
      self.inlineImages = inlineImages
      self.document = document
      self.links = links
      self.remoteImages = remoteImages
    }
  }

  package init(plainText: String, rich: Rich?) {
    self.plainText = plainText
    self.rich = rich
  }
}

/// The encrypted v2 cache entry in packages/mail-core/src/body-document.ts.
public protocol CachedBodyStore: MailboxStore {
  func body(id: String) async throws -> String?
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
  public enum Warning: Sendable {
    case text, insecure, credentials, numeric, international, direction, forwards
  }
  public let destination: String
  public let warnings: Set<Warning>

  package init(destination: String, warnings: Set<Warning>) {
    self.destination = destination
    self.warnings = warnings
  }
}
