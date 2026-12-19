import Foundation

extension String {
  /// Replaces every `scalar`, even one that a combining mark or joiner follows.
  ///
  /// `replacing(_:with:)` compares whole characters, so it would keep the quote in `"` + U+0301.
  /// Use this where the result must not contain the scalar, as when escaping markup.
  package func replacing(scalar: Unicode.Scalar, with replacement: String) -> String {
    unicodeScalars.split(separator: scalar, omittingEmptySubsequences: false)
      .map(String.init).joined(separator: replacement)
  }
}

extension Data {
  /// Decodes base64url, padded or not. Returns `nil` for malformed text.
  package init?(base64URLEncoded text: String) {
    // Bytes, because an attachment is too large to replace character by character.
    var bytes = text.utf8.map { byte in
      switch byte {
      case UInt8(ascii: "-"): UInt8(ascii: "+")
      case UInt8(ascii: "_"): UInt8(ascii: "/")
      default: byte
      }
    }
    bytes += repeatElement(UInt8(ascii: "="), count: (4 - bytes.count % 4) % 4)
    self.init(base64Encoded: Data(bytes))
  }
}
