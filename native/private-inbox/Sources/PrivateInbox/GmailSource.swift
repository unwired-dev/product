import Foundation
import Synchronization

/// Decodes a message's original source while Gmail's `format=raw` answer arrives.
///
/// Gmail sends the source as base64url in the `raw` member of a JSON object. That member is decoded
/// as it is read, so its encoded text is never held whole. The rest of the object is small and is
/// kept, to check it once the answer ends.
final class GmailSource: Sendable {
  static let limit = 40 * 1024 * 1024
  private static let envelopeLimit = 1024 * 1024
  /// The largest answer that can hold a source within `limit`.
  static let responseLimit = 4 * ((limit + 2) / 3) + envelopeLimit

  private let state = Mutex(State())

  /// Reads the next part of the answer. Returns `false` once it is malformed or over a limit.
  func receive(_ chunk: Data) -> Bool {
    state.withLock { state in
      if !state.refused { state.refused = !state.read(chunk) }
      return !state.refused
    }
  }

  /// The source, or `nil` unless a complete answer for the message `id` arrived.
  func bytes(id: String) -> Data? {
    struct Message: Decodable { let id, raw: String }
    return state.withLock { state in
      // The decoded member stays in the envelope as an empty string.
      guard !state.refused, state.member == .read,
        let message = try? JSONDecoder().decode(Message.self, from: state.envelope),
        message.id == id, message.raw.isEmpty
      else { return nil }
      return state.source
    }
  }

  private struct State {
    enum Member { case awaited, open, read }

    var refused = false
    var member = Member.awaited
    var source = Data()
    // The answer without the text of its `raw` member.
    var envelope = Data()

    private var depth = 0
    private var inString = false
    private var escaped = false
    // Where the last string starts in the envelope, and whether it is `raw`.
    private var stringStart = 0
    private var namesRaw = false
    // Whether the next value belongs to the outer object's `raw`.
    private var expectsRaw = false
    // An unfinished JSON escape and an unfinished group of four characters of `raw`.
    private var escape = Data()
    private var group = Data()
    private var padded = false

    mutating func read(_ chunk: Data) -> Bool {
      var rest = chunk[...]
      while !rest.isEmpty {
        if member == .open {
          guard readRaw(&rest) else { return false }
        } else {
          guard envelope.count < GmailSource.envelopeLimit, readEnvelope(rest.removeFirst()) else {
            return false
          }
        }
      }
      return true
    }

    private mutating func readEnvelope(_ byte: UInt8) -> Bool {
      envelope.append(byte)
      if inString {
        if escaped {
          escaped = false
        } else if byte == UInt8(ascii: "\\") {
          escaped = true
        } else if byte == UInt8(ascii: "\"") {
          inString = false
          namesRaw = envelope[stringStart..<(envelope.count - 1)].elementsEqual("raw".utf8)
        }
        return true
      }
      switch byte {
      case UInt8(ascii: "\""):
        if expectsRaw {
          // A second `raw` is refused, as it would leave the source ambiguous.
          guard member == .awaited else { return false }
          member = .open
        } else {
          inString = true
          stringStart = envelope.count
        }
        expectsRaw = false
      case UInt8(ascii: ":"): expectsRaw = depth == 1 && namesRaw
      case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
      case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
      default: break
      }
      return true
    }

    private mutating func readRaw(_ rest: inout Data) -> Bool {
      if !escape.isEmpty {
        escape.append(rest.removeFirst())
        guard escape.count == (escape.dropFirst().first == UInt8(ascii: "u") ? 6 : 2) else {
          return true
        }
        guard
          let text = try? JSONDecoder().decode(
            String.self, from: Data("\"".utf8) + escape + Data("\"".utf8))
        else { return false }
        escape = Data()
        return decode(Data(text.utf8))
      }
      let end = rest.firstIndex { $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: "\\") }
      guard decode(rest[..<(end ?? rest.endIndex)]) else { return false }
      guard let end else {
        rest = Data()
        return true
      }
      if rest[end] == UInt8(ascii: "\\") {
        escape = Data([rest[end]])
      } else {
        envelope.append(rest[end])
        member = .read
        // Padding may be left out, but not in part.
        guard !group.contains(UInt8(ascii: "=")), append(group) else { return false }
      }
      rest = rest[(end + 1)...]
      return true
    }

    private mutating func decode(_ text: Data) -> Bool {
      group.append(text)
      let whole = group.count - group.count % 4
      guard append(group.prefix(whole)) else { return false }
      group = Data(group.dropFirst(whole))
      return true
    }

    private mutating func append(_ text: Data) -> Bool {
      guard !text.isEmpty else { return true }
      // `Data` would accept the standard alphabet and excess padding, so check both here. Padding
      // ends the source.
      let digits = text.prefix { $0 != UInt8(ascii: "=") }
      let padding = text.dropFirst(digits.count)
      guard !padded, padding.count <= 2, padding.allSatisfy({ $0 == UInt8(ascii: "=") }),
        digits.allSatisfy(Self.isDigit),
        let bytes = Data(base64URLEncoded: String(decoding: text, as: UTF8.self)),
        bytes.count <= GmailSource.limit - source.count
      else { return false }
      padded = !padding.isEmpty
      source.append(bytes)
      return true
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
      switch byte {
      case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
        UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
        true
      default: false
      }
    }
  }
}
