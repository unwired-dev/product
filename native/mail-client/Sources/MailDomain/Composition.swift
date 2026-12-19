import Foundation

extension Draft {
  public enum Field: String, CaseIterable, Sendable {
    case to = "To", cc = "Cc", bcc = "Bcc"

    public var recipients: WritableKeyPath<Draft, [Recipient]> {
      switch self {
      case .to: \.to
      case .cc: \.cc
      case .bcc: \.bcc
      }
    }
    package var entry: WritableKeyPath<Entries, String?> {
      switch self {
      case .to: \.to
      case .cc: \.cc
      case .bcc: \.bcc
      }
    }
  }

  public subscript(entry field: Field) -> String {
    get { entries?[keyPath: field.entry] ?? "" }
    set {
      var pending = entries ?? Entries()
      pending[keyPath: field.entry] = newValue.isEmpty ? nil : newValue
      entries = pending == Entries() ? nil : pending
    }
  }

  public static func paragraphs(_ text: String) -> [Block] {
    text.split(omittingEmptySubsequences: false) { ["\n", "\r", "\r\n"].contains($0) }.map {
      Block(kind: .paragraph, spans: $0.isEmpty ? [] : [Span(text: String($0))])
    }
  }
}

extension Draft.Span {
  package init(_ text: String) { self.init(text: text) }
}

extension Draft.Recipient {
  package init(_ address: String, name: String?) {
    self.init(name: name, address: address)
  }
}

extension Draft.Response {
  package init(
    _ kind: Kind, message: String, connection: MailboxScope.Connection.ID,
    thread: ProviderThread.ID?,
    inReplyTo: String?, references: [String]
  ) {
    self.init(
      kind: kind, message: message,
      thread: kind == .forward ? nil : thread.map { Thread(connection: connection, id: $0) },
      inReplyTo: kind == .forward ? nil : inReplyTo, references: kind == .forward ? nil : references
    )
  }
}
