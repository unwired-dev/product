import Darwin
import Foundation
import MailDomain

/// Inspect locally. Preserve the exact vetted destination for confirmation and handoff.
package func inspect(_ link: (text: String, href: String)) -> LinkInspection {
  var reasons = Set<LinkInspection.Warning>()
  for value in [link.text, link.href.removingPercentEncoding ?? link.href]
  where value.unicodeScalars.contains(where: { $0.properties.isBidiControl }) {
    reasons.insert(.direction)
  }
  // Only a web address has a host to compare; Foundation also reads one in "mailto://host/path".
  if let address = URLComponents(string: link.href), let host = readableHost(address),
    ["http", "https"].contains(address.scheme?.lowercased())
  {
    if address.user != nil || address.password != nil { reasons.insert(.credentials) }
    if !host.utf8.allSatisfy({ $0 < 128 })
      || host.split(separator: ".").contains(where: { $0.hasPrefix("xn--") })
    {
      reasons.insert(.international)
    }
    if host.hasPrefix("[")
      || host.wholeMatch(of: #/(?:0x[a-f0-9]*|[0-9]+)(?:\.(?:0x[a-f0-9]*|[0-9]+)){0,3}\.?/#) != nil
    {
      reasons.insert(.numeric)
    }
    // URL parsers disagree on a host with a backslash, but not on a later backslash.
    let divided = #/https?:\/*[^\/?\#]*\\/#
    func elsewhere(_ value: String) -> Bool {
      let target = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard target.hasPrefix("http:") || target.hasPrefix("https:") else { return false }
      guard target.prefixMatch(of: divided) == nil,
        let other = URLComponents(string: target).flatMap(readableHost)
      else { return true }
      return comparisonHost(other) != comparisonHost(host)
    }
    let text = link.text.lowercased()
    if text.hasPrefix("https://") && address.scheme?.lowercased() == "http" {
      reasons.insert(.insecure)
    }
    if labelAddresses(link.text).contains(where: elsewhere) { reasons.insert(.text) }
    if address.queryItems?.contains(where: { elsewhere($0.value ?? $0.name) }) == true {
      reasons.insert(.forwards)
    }
  }
  return LinkInspection(destination: link.href, warnings: reasons)
}

/// Foundation gives no `host` when an `xn--` label does not decode. Its encoded form is still the
/// host that opens.
private func readableHost(_ address: URLComponents) -> String? {
  (address.host ?? address.encodedHost)?.lowercased()
}

/// The web addresses in a link's label, by the rule in packages/mail-core/src/link-inspection.ts.
private func labelAddresses(_ text: String) -> [String] {
  // Invisible characters, such as soft hyphens and emoji variation selectors, do not divide the
  // address that a person reads. An emoji made from a digit or letter, "1️⃣" or "ℹ️", does. An
  // address with a scheme keeps its emoji, because a "#" in one can start the fragment, and its
  // joiners, which Persian and Indic domains can contain. In any other address, a
  // non-joiner between letters outside a to z makes another domain: U+3164, an invisible
  // letter that domains ignore, takes its place until the label is divided. The letters
  // "ſ" and "K" (Kelvin), which JavaScript also matches as "s" and "k", count as a to z.
  let visible = text.unicodeScalars.filter {
    ($0.properties.generalCategory != .format || $0.properties.isJoinControl) && $0 != "\u{3164}"
  }
  let emoji =
    #/(?i)(https?:[\/\\]{2}\S*)|([0-9\#*]\u{FE0F}?\u{20E3}|\u{2139}\u{FE0F})|((?![a-z\u{17F}\u{212A}])\p{L})[\u{FE00}-\u{FE0F}]*\u{200C}(?=[\u{FE00}-\u{FE0F}]*(?![a-z\u{17F}\u{212A}])\p{L})|[\u{200C}\u{200D}\u{FE00}-\u{FE0F}]/#
    .matchingSemantics(.unicodeScalar)
  let label = String(String.UnicodeScalarView(visible))
    .replacing(emoji) { match in
      match.output.1.map(String.init) ?? match.output.3.map { "\($0)\u{3164}" }
        ?? (match.output.2 == nil ? "" : "•")
    }
    .trimmingCharacters(in: .whitespacesAndNewlines)
  // The other alternatives pass over other runs of text, such as an email address or a file path.
  let address =
    #/(?i)(?<full>https?:[\/\\]{2}(?:(?:[^\s\/\\?\#]*@)?\[[0-9a-f:.]+\](?::[0-9]+)?(?:[\/\\?\#]\S*)?|\S*[\p{L}\p{M}\p{N}\/\\]))|"(?:[^"\\]|\\.){1,64}"@[\p{L}\p{M}\p{N}.\-]+|(?<host>(?:[\p{L}\p{N}\-]+\.)+(?:\p{L}{2,}|xn--[0-9a-z\-]+)|[0-9]{1,3}(?:\.[0-9]{1,3}){3}|\[(?=[0-9a-f:.]*::|(?:[0-9a-f]*:){6})[0-9a-f:.]+\])(?!\.?[\p{L}\p{M}\p{N}@_\-]|[!$%&'’*+=\^`{|}~][^\s@]{0,64}@)(?<tail>(?::[0-9]+)?(?:[\/\\]\S*|[?\#]\S+)?)|[\/\\]{2,}|\.{0,2}[\/\\]\S*|[\p{L}\p{M}\p{N}@_+%\-][\p{L}\p{M}\p{N}@._+%&'’\-]*(?:[\/\\]\S*)?/#
    .matchingSemantics(.unicodeScalar)
  // Punctuation around an address, as in "(bank.zip)", is not another word.
  let word = #/[\p{L}\p{N}]/#.matchingSemantics(.unicodeScalar)
  let alone = label.matches(of: address).count { $0.output.0.contains(word) } == 1
  // A closing mark or separator directly before a scheme or "<" ends an address, as in
  // "<https://a.example/b>,<c.example>". An address in a query or fragment is an argument, not
  // another address, until an angle bracket closes it.
  let boundary =
    #/(?i)([?\#][^\s<>]*)|[)\]}>,;|](?=[(\[{"'‘“«]?https?:[\/\\]{2}|<)/#
    .matchingSemantics(.unicodeScalar)
  let divided = label.replacing(boundary) { $0.output.1.map(String.init) ?? "\($0.output.0) " }
  // Compiling these for each address would hold the reader for seconds on a long label.
  let fileName =
    #/(?i).*\.(?:pdf|docx?|xlsx?|pptx?|odt|ods|odp|rtf|txt|csv|pages|numbers|key|epub|ics|vcf|eml|log|rar|tar|gz|tgz|iso|dmg|pkg|exe|msi|apk|ipa|jpe?g|png|gif|svg|webp|heic|tiff?|bmp|psd|dwg|avi|mkv|wav|aac|flac|webm|html?|css|jsx?|tsx?|json|xml|ya?ml|sql|php|rb|swift)/#
  // These file extensions are also top-level domains.
  let fileNameOrDomain = #/(?i).*\.(?:java|md|mov|py|sh|zip)/#
  let dottedNumber = #/[0-9.]+/#
  let missingSpace = #/\p{Ll}\.(?!X[Nn]--)\p{Lu}[^.]*$/#
  // A file name anywhere, and beside other words a file name that could be a domain, a dotted
  // number, which can be a version, or a capital after the dot of a lowercase word ("today.Open").
  func isWording(_ host: Substring, tail: Substring) -> Bool {
    if host.lowercased().hasPrefix("www.") { return false }
    if host.wholeMatch(of: fileName) != nil { return true }
    guard !alone else { return false }
    return host.wholeMatch(of: fileNameOrDomain) != nil
      || tail.isEmpty && host.wholeMatch(of: dottedNumber) != nil
      || host.contains(missingSpace)
  }
  return divided.matches(of: address).compactMap { match in
    if let full = match.full { return String(full) }
    guard let host = match.host, let tail = match.tail, !isWording(host, tail: tail) else {
      return nil
    }
    return "https://\(String(host).replacing(scalar: "\u{3164}", with: "\u{200C}"))\(tail)"
  }
}

private func comparisonHost(_ host: String) -> String {
  var name = host.lowercased()
  if name.hasSuffix(".") { name.removeLast() }
  var ipv4 = in_addr()
  if inet_aton(name, &ipv4) == 1 { return "v4:\(ipv4.s_addr)" }
  var ipv6 = in6_addr()
  if name.hasPrefix("["), name.hasSuffix("]"),
    inet_pton(AF_INET6, String(name.dropFirst().dropLast()), &ipv6) == 1
  {
    return withUnsafeBytes(of: ipv6) { Data($0).base64EncodedString() }
  }
  return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
}
