import Foundation

extension Data {
  /// Decodes base64url, padded or not. Returns `nil` for malformed text.
  init?(base64URLEncoded text: String) {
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
