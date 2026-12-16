import Darwin
import Foundation
import MailDomain

/// Inspect locally. Preserve the exact vetted destination for confirmation and handoff.
package func inspect(_ link: (text: String, href: String)) -> LinkInspection {
  var reasons = Set<LinkInspection.Warning>()
  for value in [link.text, link.href.removingPercentEncoding ?? link.href] {
    if value.unicodeScalars.contains(where: { $0.properties.isBidiControl }) {
      reasons.insert(.direction)
    }
  }
  if let address = URLComponents(string: link.href), let host = address.host?.lowercased() {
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
    func elsewhere(_ value: String) -> Bool {
      let target = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard target.hasPrefix("http:") || target.hasPrefix("https:") else { return false }
      guard !target.contains("\\"), let other = URLComponents(string: target)?.host else {
        return true
      }
      return comparisonHost(other) != comparisonHost(host)
    }
    let text = link.text.lowercased()
    if text.hasPrefix("https://") && address.scheme?.lowercased() == "http" {
      reasons.insert(.insecure)
    }
    if text.wholeMatch(
      of:
        #/https?:[\/\\]{2}\S+|(?:(?:[\p{L}\p{N}-]+\.)+(?:\p{L}{2,}|xn--[a-z0-9-]+)|(?:[0-9]{1,3}\.){3}[0-9]{1,3}|\[[a-f0-9:.]+\])(?:[\/\\:?#]\S*)?/#
    ) != nil,
      elsewhere(text.hasPrefix("https:") || text.hasPrefix("http:") ? text : "https://" + text)
    {
      reasons.insert(.text)
    }
    if address.queryItems?.contains(where: { elsewhere($0.value ?? $0.name) }) == true {
      reasons.insert(.forwards)
    }
  }
  return LinkInspection(destination: link.href, warnings: reasons)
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
