import Foundation
import MailDomain

// Same projection as the v2 body cache. Never discover a request in body text.
package struct ActionHeaders: Codable, Equatable, Sendable {
  package var from, messageId, listId, listUnsubscribe, listUnsubscribePost: String?

  private var replyTo, to, cc, date, inReplyTo, references: String?

  // Older Swift v2 entries retained From and Message-ID only. A complete parse
  // can legitimately have no To, Cc or Reply-To, so record the distinction.
  private var correspondenceRead: Bool?
  /// The React Native app, which can read a repeated header differently, does not say this.
  package var isComplete: Bool { correspondenceRead == true }

  package var correspondence: [String: String]? {
    guard
      correspondenceRead == true
        || [replyTo, to, cc, date, inReplyTo, references].contains(where: { $0 != nil })
    else { return nil }
    return [
      "from": from, "reply-to": replyTo, "to": to, "cc": cc, "date": date,
      "message-id": messageId, "in-reply-to": inReplyTo, "references": references,
    ].compactMapValues { $0 }
  }

  /// A group, a list, a repeated From or an ambiguous display name cannot grant consent.
  package var sender: String? {
    guard let from, from.utf8.count <= 998,
      let match = from.wholeMatch(
        of: #/(?:[^<>,@]*<([^<>@,\s]+@[^<>@,\s]+)>|([^<>@,\s]+@[^<>@,\s]+))/#)
    else { return nil }
    return (match.1 ?? match.2).map(String.init)
  }

  package init(_ fields: [String: [String]]) {
    func single(_ name: String) -> String? {
      guard let values = fields[name], values.count == 1, values[0].utf8.count <= 65536 else {
        return nil
      }
      return values[0]
    }
    correspondenceRead = true
    from = single("from")
    replyTo = single("reply-to")
    to = single("to")
    cc = single("cc")
    date = single("date")
    inReplyTo = single("in-reply-to")
    references = single("references")
    messageId = single("message-id")
    listId = single("list-id")
    listUnsubscribe = single("list-unsubscribe")
    listUnsubscribePost = single("list-unsubscribe-post")
  }

  private var uris: [String] {
    guard let value = listUnsubscribe, value.utf8.count <= 65536 else { return [] }
    var result = [String](), candidate = "", depth = 0, escaped = false, inside = false
    for ch in value {
      if escaped { escaped = false; continue }
      if inside {
        if ch == ">" {
          result.append(candidate); inside = false
        } else if ch == "<" {
          return []
        } else if !ch.isWhitespace {
          candidate.append(ch)
        }
      } else if ch == "\\" {
        escaped = true
      } else if ch == "(" {
        depth += 1
      } else if ch == ")" {
        depth = max(0, depth - 1)
      } else if depth == 0 && ch == "<" {
        candidate = ""; inside = true
      }
    }
    return result
  }

  private func mail(_ uri: String) -> UnsubscribeOffer.Method? {
    guard let match = uri.wholeMatch(of: #/(?i:mailto:)([^?,]+)(?:\?(.*))?/#),
      let address = match.1.removingPercentEncoding, sendable(address),
      address.wholeMatch(of: #/[^@]+@(?:[a-zA-Z0-9-]+\.)+[a-zA-Z0-9-]{2,}/#) != nil
    else { return nil }
    var values = [String: String]()
    for field in (match.2 ?? "").split(separator: "&") {
      let key = field.prefix { $0 != "=" }
      guard let name = key.removingPercentEncoding?.lowercased(),
        let text = field[key.endIndex...].dropFirst().removingPercentEncoding
      else { return nil }
      if ["subject", "body"].contains(name), !text.isEmpty { values[name] = text }
    }
    return .mail(address: address, subject: values["subject"] ?? "", body: values["body"] ?? "")
  }

  package var offer: UnsubscribeOffer? {
    guard listUnsubscribe != nil,
      [listId, from, listUnsubscribePost].allSatisfy({ ($0?.utf8.count ?? 0) <= 65536 })
    else { return nil }
    let id = MIMEHeaders.unfolded(listId ?? "") ?? ""
    let sender = MIMEHeaders.unfolded(from ?? "") ?? ""
    func phrase(_ header: String) -> String {
      guard let index = header.lastIndex(of: "<") else { return "" }
      return header[..<index].trimmingCharacters(in: .whitespacesAndNewlines.union(["\""]))
    }
    let address =
      sender.lastIndex(of: "<").map { String(sender[$0...].dropFirst().dropLast()) } ?? sender
    guard
      let name = [phrase(id), phrase(sender), sendable(address) ? address : ""].first(where: {
        !$0.isEmpty
      })
    else { return nil }
    let raw = id.firstMatch(of: #/<([^<>]+)>\s*$/#)?.1.lowercased().replacing(
      #/\s*\.\s*/#, with: ".")
    let identity = raw?.wholeMatch(
      of: #/[a-z0-9!#$%&'*+\-\/=?^_\x60{|}~]+(?:\.[a-z0-9!#$%&'*+\-\/=?^_\x60{|}~]+)+/#
    ).map { String($0.output) }
    let candidates = uris
    if listUnsubscribePost?.trimmingCharacters(in: .whitespacesAndNewlines)
      == "List-Unsubscribe=One-Click"
    {
      for uri in candidates {
        guard
          let match = uri.wholeMatch(
            of:
              #/(?i:https:\/\/[a-z0-9-]+(?:\.[a-z0-9-]+)*)(?::([0-9]{1,5}))?(?:[\/?#][^\s\p{Cc}]*)?/#
          ),
          (1...65535).contains(Int(match.1 ?? "443") ?? 0),
          let url = URL(string: uri, encodingInvalidCharacters: false)
        else { continue }
        return .init(list: name, identity: identity, method: .oneClick(url))
      }
    }
    return candidates.lazy.compactMap(mail).first.map {
      .init(list: name, identity: identity, method: $0)
    }
  }
}
