import Foundation
import MailDomain
import MessageDocument

public enum WritingTool: String, Sendable {
  case rewrite, proofread, paragraphs, expand, shorten, friendly, neutral
}

public enum DraftAssistance: Sendable {
  case edit(WritingTool), reply, generate(String), translate(to: String)
}

struct AssistanceInput {
  let text: String
  var omitted = false
  var target: String?
  var range: Range<Int>?
  // Used locally to compare link destinations. The model receives only text.
  var rewriteBody: [Draft.Block]?
  static let limit = 6000

  private static func encode(_ fields: [String: String]) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return String(decoding: try encoder.encode(fields), as: UTF8.self)
  }

  // Fit the escaped field inside the JSON envelope, on a scalar boundary.
  private static func fit(_ text: String, budget: Int) -> (text: String, cut: Bool) {
    var end = text.startIndex
    var remaining = budget
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 8, 9, 10, 12, 13, 34, 92: remaining -= 2
      case 0...31: remaining -= 6
      default: remaining -= scalar.utf16.count
      }
      if remaining < 0 { break }
      text.unicodeScalars.formIndex(after: &end)
    }
    return (String(text[..<end]), end != text.endIndex)
  }

  static func message(subject: String, body: ReaderBody, target: String?) throws -> Self {
    let local = body.plainText.drop(while: \.isWhitespace)
    guard !local.isEmpty else { throw AssistanceFailure.empty }
    let body = String(decoding: local.utf16.prefix(limit + 1), as: UTF16.self)
    if let target {
      var units = body.utf16.prefix(limit)
      if let last = units.last, (0xd800...0xdbff).contains(last) { units = units.dropLast() }
      let text = String(decoding: units, as: UTF16.self)
      guard hasVisibleText(text) else { throw AssistanceFailure.empty }
      return Self(text: text, omitted: body.utf16.count > limit, target: target)
    }
    var fields = ["operation": "summary", "subject": "", "body": ""]
    let title = fit(subject, budget: try limit - encode(fields).utf16.count)
    fields["subject"] = title.text
    let content = fit(body, budget: try limit - encode(fields).utf16.count)
    guard hasVisibleText(content.text) else { throw AssistanceFailure.empty }
    fields["body"] = content.text
    return try Self(text: encode(fields), omitted: title.cut || content.cut)
  }

  // Never refill a redacted prefix. A cut word may be the beginning of an address.
  private static func redact(_ pieces: some Sequence<String>, budget: Int) -> (
    text: String, cut: Bool
  ) {
    var units = [UInt16]()
    for piece in pieces {
      units.append(contentsOf: piece.utf16.prefix(budget + 1 - units.count))
      if units.count > budget { break }
    }
    let cut = units.count > budget
    var text = String(decoding: units, as: UTF16.self)
    if cut {
      while let last = text.last, !last.isWhitespace { text.removeLast() }
    }
    let safe = text.replacing(#/\S+/#) { $0.output.utf8.contains(64) ? "" : $0.output }
    return (safe.trimmingCharacters(in: .whitespacesAndNewlines), cut)
  }

  private static func reply(_ draft: Draft, authored: String) throws -> Self {
    guard let response = draft.response, response.kind != .forward, let quoted = draft.quoted else {
      throw AssistanceFailure.empty
    }
    let recipients = [draft.to, draft.cc].joined().prefix(100).compactMap(\.name)
    let names = redact(recipients.lazy.map { [$0] }.joined(separator: [", "]), budget: 500)
    var fields = [
      "operation": "reply", "recipientNames": names.text,
      "authoredText": authored.trimmingCharacters(in: .whitespacesAndNewlines), "quotedText": "",
    ]
    let budget = try limit - encode(fields).utf16.count
    guard budget > 0 else { throw AssistanceFailure.tooLong }
    let lines = quoted.lazy.map { block in
      (block.spans ?? []).lazy.filter { $0.image == nil }.map(\.text)
    }
    let raw = redact(lines.joined(separator: ["\n"]), budget: budget)
    let bounded = fit(raw.text, budget: budget)
    let context =
      bounded.cut ? redact([raw.text], budget: bounded.text.utf16.count).text : bounded.text
    guard hasVisibleText(context) else { throw AssistanceFailure.empty }
    fields["quotedText"] = context
    return try Self(text: encode(fields), omitted: raw.cut || bounded.cut)
  }

  static func draft(_ draft: Draft, selection: Range<Int>, action: DraftAssistance) throws -> Self {
    let body = draft.body.text
    guard selection.lowerBound >= 0, selection.upperBound <= body.utf16.count,
      Range(NSRange(selection), in: body) != nil
    else { throw AssistanceFailure.empty }
    let whole = 0..<body.utf16.count
    func authored(_ range: Range<Int>, allowEmpty: Bool = false) throws -> String {
      guard range.count <= limit else { throw AssistanceFailure.tooLong }
      guard let indices = Range(NSRange(range), in: body) else { throw AssistanceFailure.empty }
      let text = String(body[indices])
      guard !text.unicodeScalars.contains("\u{fffc}") else { throw AssistanceFailure.image }
      guard allowEmpty || hasVisibleText(text) else { throw AssistanceFailure.empty }
      return text
    }
    switch action {
    case .generate(let prompt):
      guard prompt.utf16.count <= limit else { throw AssistanceFailure.tooLong }
      guard hasVisibleText(prompt) else { throw AssistanceFailure.empty }
      let text = try encode([
        "operation": "generate", "prompt": prompt.trimmingCharacters(in: .whitespacesAndNewlines),
      ])
      return Self(text: text, range: selection.upperBound..<selection.upperBound)
    case .reply:
      var request = try reply(draft, authored: authored(whole, allowEmpty: true))
      request.range = whole
      return request
    case .edit(let tool):
      let range = selection.isEmpty ? whole : selection
      return try Self(
        text: encode(["operation": tool.rawValue, "authoredText": authored(range)]), range: range,
        rewriteBody: draft.body)
    case .translate(let target):
      return try Self(text: authored(selection), target: target, range: selection)
    }
  }
}

extension Draft {
  // The composer checks the live preview and native editor synchronously before this one edit.
  package mutating func apply(_ preview: AssistanceSession.Preview) throws -> Int {
    let source = body.text
    guard let range = preview.range, let indices = Range(NSRange(range), in: source) else {
      throw DraftFailure.stale
    }
    let edited = try body.applying(preview.text, at: range, selected: source[indices])
    body = edited.body
    return edited.caret
  }
}

extension Array where Element == Draft.Block {
  // Detail review and acceptance must see the same destination links and whitespace.
  func applying(_ result: String, at range: Range<Int>, selected: Substring) throws
    -> (body: Self, caret: Int)
  {
    let before = selected.prefix(while: \.isWhitespace)
    let after = selected.dropFirst(before.count).reversed().prefix(while: \.isWhitespace).reversed()
    let replacement = String(before) + result + String(after)
    if replacement.utf8.elementsEqual(selected.utf8) { return (self, range.upperBound) }
    return try splicing(range, with: Draft.paragraphs(replacement), mode: .assistance)
  }

  /// Replaces part of a Draft's body, and reports a change it cannot hold as a Draft failure.
  func splicing(_ range: Range<Int>, with blocks: Self, mode: ReplacementMode) throws
    -> (body: Self, caret: Int)
  {
    do { return try replacing(range, with: blocks, mode: mode) } catch DocumentFailure.invalid {
      throw DraftFailure.invalid
    }
  }
}
