import Foundation
import MailContent
import MailDomain
import Synchronization

/// The display budget of the messages shown together. A message returns what it reserved.
package final class SharedImageBudget: Sendable {
  private let budget: Mutex<ImageBudget>

  package init(inline: [Int: ReaderImage] = [:]) { budget = Mutex(ImageBudget(inline: inline)) }

  package func reserve(_ image: ReaderImage) -> Bool { budget.withLock { $0.reserve(image) } }

  package func release(_ images: some Sequence<ReaderImage>) {
    budget.withLock { budget in images.forEach { budget.release($0) } }
  }

  /// The body with the inline images it holds and those that still fit, which it reserves. Each of
  /// the others gives way to its description.
  package func admit(_ body: ReaderBody, holding held: Set<Int>) -> ReaderBody {
    guard let rich = body.rich else { return body }
    var admitted = [Int: ReaderImage]()
    let images = rich.inlineImages.sorted { $0.key < $1.key }
    for (index, image) in images where held.contains(index) || reserve(image) {
      admitted[index] = image
    }
    #if os(macOS)
      // The Mac reader neither loads remote images nor marks their place yet (#4794).
      let marksRemoteImages = false
    #else
      let marksRemoteImages = !rich.remoteImages.isEmpty
    #endif
    // Without its images nothing of the message shows, so its plain alternative does.
    if admitted.isEmpty, !marksRemoteImages, !rich.hasText, hasVisibleText(body.plainText) {
      return ReaderBody(plainText: body.plainText, rich: nil)
    }
    guard admitted.count < images.count else { return body }
    var document = ""
    var rest = rich.document[...]
    // The sanitizer wrote each image this way, in this order, and escaped every quote and `>`.
    for (index, image) in images {
      guard
        let start = rest.range(of: "<img src=\"\(image.source)\" alt=\"", options: .literal),
        let quote = rest[start.upperBound...].unicodeScalars.firstIndex(of: "\""),
        let end = rest[quote...].unicodeScalars.firstIndex(of: ">")
      else { continue }
      let next = rest.unicodeScalars.index(after: end)
      document += rest[..<start.lowerBound]
      if admitted[index] != nil {
        document += rest[start.lowerBound..<next]
      } else {
        let alt = rest[start.upperBound..<quote]
        let description = alt.isEmpty ? "" : " \(alt) "
        let style = rest[quote..<end].prefixMatch(of: #/" data-placeholder="([^"]*)"/#)?.1
        document += style.map { "<span style=\"\($0)\">\(description)</span>" } ?? description
      }
      rest = rest[next...]
    }
    return ReaderBody(
      plainText: body.plainText,
      rich: .init(
        document: document + rest, links: rich.linkRuns, remoteImages: rich.remoteImages,
        inlineImages: admitted, text: rich.text, hasText: rich.hasText))
  }
}
