import Foundation
import ImageIO
import MailDomain
import UniformTypeIdentifiers
import zlib

/// Inline and remote resources share one display budget. Inspect dimensions before decoding.
package struct ImageBudget {
  private var bytes = 20 * 1024 * 1024
  private var pixels = 32 * 1024 * 1024

  package init(inline: [Int: ReaderImage] = [:]) {
    for image in inline.values {
      bytes -= image.bytes
      pixels -= image.width * image.height
    }
  }

  package mutating func reserve(_ image: ReaderImage) -> Bool {
    guard image.bytes <= bytes, image.width * image.height <= pixels else { return false }
    bytes -= image.bytes
    pixels -= image.width * image.height
    return true
  }

  package mutating func release(_ image: ReaderImage) {
    bytes += image.bytes
    pixels += image.width * image.height
  }

  package mutating func admit(_ data: Data, declared: String? = nil, remote: Bool = false)
    -> ReaderImage?
  {
    guard !data.isEmpty, data.count <= min(bytes, 5 * 1024 * 1024),
      let mime = rasterType(data), declared == nil || mime == declared,
      let source = CGImageSourceCreateWithData(
        data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let type = CGImageSourceGetType(source), UTType(type as String)?.preferredMIMEType == mime,
      CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      (1...8192).contains(width), (1...8192).contains(height),
      !remote || width * height > 1, width * height <= min(pixels, 16 * 1024 * 1024),
      let image = CGImageSourceCreateImageAtIndex(
        source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
      image.width == width, image.height == height,
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { return nil }
    bytes -= data.count
    pixels -= width * height
    return ReaderImage(
      source: "data:\(mime);base64,\(data.base64EncodedString())",
      width: width, height: height, bytes: data.count)
  }
}

// ImageIO can recover truncated files. Require the container's own end as well.
private func rasterType(_ data: Data) -> String? {
  if data.starts(with: [255, 216, 255]), data.suffix(2).elementsEqual([255, 217]) {
    return "image/jpeg"
  }
  if data.starts(with: "GIF87a".utf8) || data.starts(with: "GIF89a".utf8) {
    return data.last == 59 ? "image/gif" : nil
  }
  if data.starts(with: "RIFF".utf8), data.dropFirst(8).starts(with: "WEBP".utf8),
    data.dropFirst(4).prefix(4).reversed().reduce(0, { $0 * 256 + Int($1) }) == data.count - 8
  {
    return "image/webp"
  }
  guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
  var chunks = data.dropFirst(8)
  while chunks.count >= 12 {
    let count = chunks.prefix(4).reduce(0) { $0 * 256 + Int($1) }
    guard count <= chunks.count - 12 else { return nil }
    let checksum = chunks.dropFirst(8 + count).prefix(4).reduce(0) { $0 * 256 + Int($1) }
    let actual = chunks.dropFirst(4).prefix(4 + count).withUnsafeBytes { bytes in
      crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress, UInt32(bytes.count))
    }
    guard actual == checksum else { return nil }
    let type = chunks.dropFirst(4).prefix(4)
    if type.elementsEqual("acTL".utf8) { return nil }
    if type.elementsEqual("IEND".utf8) {
      return count == 0 && chunks.count == 12 ? "image/png" : nil
    }
    chunks = chunks.dropFirst(count + 12)
  }
  return nil
}
