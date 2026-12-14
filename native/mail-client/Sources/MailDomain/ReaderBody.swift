/// A single in-memory presentation. The plain alternative stays available if rendering fails.
public struct ReaderBody: Sendable {
  public let plainText: String
  public let rich: Rich?

  public struct Rich: Sendable {
    public let document: String
    public let links: [(text: String, href: String)]
    public let remoteImages: [String]

    package init(document: String, links: [(text: String, href: String)], remoteImages: [String]) {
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
