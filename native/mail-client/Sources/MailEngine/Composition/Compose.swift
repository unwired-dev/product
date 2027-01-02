import Foundation
import MailDomain
import MessageDocument
import MailContent

extension Draft {
  public struct Sender: Sendable, Equatable {
    public let connection: MailboxScope.Connection.ID
    public let address: String
    public let signature: [Block]?

    public init(
      connection: MailboxScope.Connection.ID, address: String, signature: [Block]? = nil
    ) {
      self.connection = connection
      self.address = address
      self.signature = signature
    }

    public func message() -> Draft {
      var draft = Draft(
        connection: connection, from: address, updatedAt: Date.now.timeIntervalSince1970 * 1000)
      draft.signature = signature
      draft.signatureEdit = .unedited
      return draft
    }
  }

  public mutating func changeSender(_ sender: Sender) {
    guard connection != sender.connection || from != sender.address else { return }
    connection = sender.connection
    from = sender.address
    signaturePending = nil
    if signatureEdit == .unedited { signature = sender.signature }
  }

  mutating func returnSender(to saved: Draft, withSignature: Bool = true) {
    connection = saved.connection
    from = saved.from
    // A signature that nobody edited is the other sender's.
    guard withSignature, signatureEdit == .unedited else { return }
    signature = saved.signature
    signatureEdit = saved.signatureEdit
    signaturePending = saved.signaturePending
  }

  /// A Mail Template, identified by its stored ID because names can repeat.
  public struct Template: Identifiable, Sendable, Equatable {
    public typealias ID = Identifier<Template>
    public let id: ID
    public let name, subject: String
    public let body: [Block]

    public let pending, conflict: Bool
    // Keep the original recipients for a conditional save, even though the editor only edits text.
    var source: StoredTemplate?
    var account: String?

    public init(
      id: ID, name: String, subject: String, body: [Block], pending: Bool = false,
      conflict: Bool = false
    ) throws {
      guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !body.isEmpty, body.allSatisfy({ $0.valid(tables: false, images: false) })
      else { throw DraftFailure.invalid }
      self.id = id
      self.name = name
      self.subject = subject
      self.body = body
      self.pending = pending
      self.conflict = conflict
    }
  }

  /// Insert at a UTF-16 offset and return the caret immediately after the template.
  @discardableResult public mutating func insert(
    _ template: Template, at offset: Int, date: Date = .now,
    locale: Locale = .autoupdatingCurrent
  ) throws -> Int {
    let full = to.first?.name
    let first = full?.components(separatedBy: ",").last?.split(whereSeparator: \.isWhitespace).first
    let variables = [
      "Full Name": full, "First Name": first.map(String.init), "Profile Email": from,
      "Today’s Date": date.formatted(
        Date.FormatStyle(date: .complete, time: .omitted, locale: locale)),
    ].compactMapValues { raw -> String? in
      guard let value = raw?.replacing(#/\R|\u{fffc}/#, with: " "),
        !value.allSatisfy(\.isWhitespace)
      else { return nil }
      return value
    }
    // Match once per block. The span containing the opening brace owns the entire value.
    func fill(_ runs: [String]) -> [String] {
      let text = runs.joined()
      var matches = text.matches(of: #/\{([^{}]+)\}/#)[...]
      var end = text.startIndex
      var cursor = end
      return runs.map { run in
        end = text.utf8.index(end, offsetBy: run.utf8.count)
        var result = ""
        while let match = matches.first, match.range.lowerBound < end {
          matches.removeFirst()
          guard text[..<match.range.lowerBound].last != "{",
            text[match.range.upperBound...].first != "}",
            let value = variables[String(match.1).replacing("'", with: "’")]
          else { continue }
          result += text[cursor..<match.range.lowerBound] + value
          cursor = match.range.upperBound
        }
        if cursor < end {
          result += text[cursor..<end]
          cursor = end
        }
        return result
      }
    }
    let blocks = template.body.map { block in
      var copy = block
      let spans = block.spans ?? []
      copy.spans = zip(spans, fill(spans.map(\.text))).compactMap { span, text in
        guard !text.isEmpty else { return nil }
        var span = span
        span.text = text
        return span
      }
      return copy
    }
    let insertion = try body.splicing(offset..<offset, with: blocks, mode: .template)
    body = insertion.body
    if subject.isEmpty { subject = fill([template.subject])[0] }
    return insertion.caret
  }
}

extension Draft.Sender {
  static func recipients(_ text: String) -> [Draft.Recipient] {
    guard let text = MIMEHeaders.unfolded(text) else { return [] }
    return Draft.Recipient.split(text).compactMap {
      Draft.Recipient.parse($0.replacing(#/^\s*(?:"(?:\\.|[^"\\])*"\s*|[^"<>@:]*):/#, with: ""))
    }
  }

  // Match a visible delivery address only within the receiving mailbox.
  // Another Profile or a second mailbox on the same thread cannot choose From.
  package func receiving(_ headers: [String: String], among identities: [Self]) -> Self {
    for key in ["to", "cc"] {
      for recipient in Self.recipients(headers[key] ?? "") {
        let target = recipient.address.lowercased()
        if target == address.lowercased() { return self }
        if let match = identities.first(where: {
          $0.connection == connection && $0.address.lowercased() == target
        }) {
          return match
        }
      }
    }
    return self
  }

  /// Headers belong to the receiving connection. The reader supplies its readable alternative only.
  public func response(
    _ kind: Draft.Response.Kind, message: String, thread: ProviderThread.ID? = nil,
    subject: String, headers: [String: String], received: String, readable: String,
    identities: [String] = [], files: [ReceivedAttachment] = []
  ) -> Draft {
    var draft = self.message()
    let forwarding = kind == .forward
    let prefix = forwarding ? "Fwd: " : "Re: "
    let prefixed = subject.prefixMatch(of: #/\s*(?i:fw[d]?:)/#) != nil
    draft.subject =
      (forwarding ? prefixed : subject.prefixMatch(of: #/\s*(?i:re:)/#) != nil)
      ? subject : prefix + subject
    let from = MIMEHeaders.displayed(headers["from"] ?? "")
    let date = headers["date"] ?? received
    func correspondence(_ text: String) -> [Draft.Block] {
      Draft.paragraphs(text.replacing(scalar: "\u{fffc}", with: ""))
    }
    if forwarding {
      var lines = [
        "---------- Forwarded message ---------", "From: \(from)", "Date: \(date)",
        "Subject: \(subject)",
      ]
      if let to = headers["to"] { lines.append("To: \(to)") }
      if let cc = headers["cc"] { lines.append("Cc: \(cc)") }
      draft.quoted = correspondence(lines.joined(separator: "\n") + "\n\n" + readable)
      if !files.isEmpty {
        draft.attachments = files.map { DraftAsset(name: $0.name, type: $0.mimeType) }
      }
    } else {
      func recipients(_ key: String) -> [Draft.Recipient] {
        Self.recipients(headers[key] ?? "")
      }
      let reply = recipients("reply-to")
      let original = recipients("to")
      let target = reply.isEmpty ? recipients("from") : reply
      let me = address.lowercased()
      let sent = !target.isEmpty && target.allSatisfy { $0.address.lowercased() == me }
      let direct = sent && !original.isEmpty ? original : target
      let to = kind == .replyAll ? direct + original : direct
      let cc = kind == .replyAll ? recipients("cc") : []
      let excluded = kind == .replyAll ? identities : []
      var seen = Set((excluded + [address]).map { $0.lowercased() })
      if !direct.isEmpty && (to + cc).allSatisfy({ $0.address.lowercased() == me }) {
        seen.remove(me)
      }
      draft.to = to.filter { seen.insert($0.address.lowercased()).inserted }
      draft.cc = cc.filter { seen.insert($0.address.lowercased()).inserted }
      if !draft.cc.isEmpty { draft.copies = true }
      draft.quoted =
        correspondence("On \(date), \(from) wrote:")
        + correspondence(readable).map {
          var line = $0
          line.kind = .quote
          return line
        }
    }
    func ids(_ key: String) -> [String] {
      guard let text = headers[key].flatMap(MIMEHeaders.unfolded) else { return [] }
      return text.matches(of: #/<[^<>\s]+>/#).map { String($0.0) }.filter(isMessageID)
    }
    let parent = ids("message-id").first
    var ancestry = ids("references")
    if ancestry.isEmpty, ids("in-reply-to").count == 1 { ancestry = ids("in-reply-to") }
    var seen = Set<String>()
    var references = ancestry.filter { $0 != parent && seen.insert($0).inserted }
    if let parent { references.append(parent) }
    if references.count > 20 { references.removeSubrange(1..<(references.count - 19)) }
    draft.response = .init(
      kind, message: message, connection: connection, thread: thread,
      inReplyTo: parent, references: references)
    return draft
  }
}

// Shared with IMAP threading. Match mailbox-message.ts dot-atoms and domain literals.
func isMessageID(_ id: String) -> Bool {
  guard id.utf8.count <= 998 else { return false }
  let atom = #"[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+"#
  let dotAtom = #"\#(atom)(?:\.\#(atom))*"#
  return id.range(
    of: #"\A<\#(dotAtom)@(?:\#(dotAtom)|\[[!-Z^-~]*\])>\z"#,
    options: .regularExpression) != nil
}
