import Foundation
import MailDomain
@testable import MailEngine
import Testing

@Test @MainActor func rewriteComparesDetailsBeforeAcceptance() async throws {
  let fixture = AssistanceFixture()
  fixture.allowed = ["personal"]
  let session = fixture.settings.session(profile: "personal")
  var draft = Draft.Sender(connection: "home", address: "me@example.org").message()
  draft.body = Draft.paragraphs("Pay €40 Saturday at 8 P.M. Taxi 5:30. Read the menu.")
  let original = draft.body
  fixture.answer = "Pay €45 Saturday, 1 Nov at 8pm. Write to ana@example.org."
  session.draft(draft, selection: 0..<0, action: .edit(.rewrite))
  await session.task?.value
  guard case .preview(let preview) = session.state else {
    Issue.record("Missing rewrite")
    return
  }
  let details = try #require(preview.details)
  #expect(details.kept == ["8 P.M."])
  #expect(details.changes.map(\.kind) == [.amount, .date, .time, .email])
  #expect(details.changes.map(\.status) == [.changed, .uncertain, .removed, .added])
  #expect(details.changes.map(\.original) == ["€40", "Saturday", "5:30", nil])
  #expect(details.changes.map(\.result) == ["€45", "Saturday, 1 Nov", nil, "ana@example.org"])
  #expect(draft.body == original)
  session.draft(draft, selection: 0..<0, action: .generate("Confirm dinner"))
  await session.task?.value
  guard case .preview(let generated) = session.state else {
    Issue.record("Missing generation")
    return
  }
  #expect(generated.details == nil)
}

@Test func rewriteComparesAppliedLinksAndPreservesOccurrences() throws {
  var body = Draft.paragraphs("Details")
  body[0].spans?[0].link = "https://example.org/a"
  var suffix = try #require(Draft.paragraphs(" and booking").first?.spans?.first)
  suffix.link = "https://example.org/b"
  body[0].spans?.append(suffix)
  let check = try DraftDetailCheck(body, selection: 0..<body.text.utf16.count, result: "Confirm")
  #expect(check.kept == ["https://example.org/a"])
  #expect(check.changes.count == 1)
  #expect(check.changes.first?.original == "https://example.org/b")
  #expect(check.changes.first?.status == .removed)
  #expect(check.changes.first?.label == " and booking")
}

@Test(arguments: [
  ("8 P.M.", "8pm"), ("40 €", "€40"), ("a+b@Example.org", "A+B@example.org"),
  ("See www.example.com/menu_(2026).", "www.example.com/menu_(2026)"),
  ("“the whole team”", "«the whole team»"),
])
func rewriteKeepsUnambiguousEquivalents(original: String, result: String) throws {
  let check = try DraftDetailCheck(
    Draft.paragraphs(original), selection: 0..<original.utf16.count, result: result)
  #expect(check.changes.isEmpty)
  #expect(check.kept.count == 1)
}

@Test(arguments: [
  ("2026-11-01", "1 November 2026"), ("1'000", "1000"), ("$1,000", "$1000"),
  ("example.org/r?", "example.org/r"), ("3 Nov–4 Nov", "3 November–4 November"),
  ("3–5 Nov", "3 Nov–5 Nov"), ("11 Nov 2026", "11/11/26"), ("3 Nov 26", "2026-11-03"),
])
func rewriteKeepsPossibleEquivalentsVisible(original: String, result: String) throws {
  let check = try DraftDetailCheck(
    Draft.paragraphs(original), selection: 0..<original.utf16.count, result: result)
  #expect(check.kept.isEmpty)
  #expect(check.changes.map(\.status) == [.uncertain])
}

@Test(arguments: [
  ("-40", "40"), ("US$40", "C$40"), ("€40–€50", "€50–€40"),
  ("8:30:05.2 PM. UTC", "8:30:05.2 PM. PST"),
  ("11 Nov 2026", "12/11/26"), ("9–5pm", "5–9pm"), ("-1e3s", "-1e4s"),
  ("shop.xn--p1ai/R", "shop.xn--p1ai/r"),
])
func rewriteFlagsChangedDetails(original: String, result: String) throws {
  let check = try DraftDetailCheck(
    Draft.paragraphs(original), selection: 0..<original.utf16.count, result: result)
  #expect(check.kept.isEmpty)
  #expect(check.changes.map(\.status) == [.changed])
}

@Test func rewriteComparesOnlyTheSelectedOccurrences() throws {
  let check = try DraftDetailCheck(Draft.paragraphs("👋 3 and 3, 5"), selection: 3..<10, result: "3")
  #expect(check.kept == ["3"])
  #expect(check.changes.map(\.status) == [.removed])
}

@Test @MainActor func rewritePreservesWrittenGroupingAndLinkRoles() async throws {
  let link = "mailto:ana@example.org?cc=another@example.org"
  var body = Draft.paragraphs("Pay €1\u{202f}500 to ")
  var address = try #require(Draft.paragraphs("ana@example.org").first?.spans?.first)
  address.link = link
  body[0].spans?.append(address)
  let range = 0..<body.text.utf16.count
  let fixture = AssistanceFixture()
  fixture.allowed = ["personal"]
  let session = fixture.settings.session(profile: "personal")
  var draft = Draft.Sender(connection: "home", address: "me@example.org").message()
  draft.body = body
  fixture.answer = body.text
  session.draft(draft, selection: range, action: .edit(.proofread))
  await session.task?.value
  guard case .preview(let preview) = session.state else {
    Issue.record("Missing proofreading result")
    return
  }
  let unchanged = try #require(preview.details)
  #expect(fixture.inputs.count == 1)
  #expect(!fixture.inputs.contains { $0.contains("another@example.org") })
  _ = try draft.apply(preview)
  #expect(draft.body == body)
  #expect(unchanged.changes.isEmpty)
  #expect(unchanged.kept == ["€1\u{202f}500", "ana@example.org", link])
  let check = try DraftDetailCheck(body, selection: range, result: "Pay €1500 to ana@example.org")
  #expect(check.changes.map(\.status) == [.uncertain, .removed])
  #expect(check.changes.map(\.original) == ["€1\u{202f}500", link])
}

@Test func rewriteComparesLinkDestinationBytes() throws {
  let first = "https://example.org/caf\u{e9}"
  let second = "https://example.org/cafe\u{301}"
  let text = "Open " + first
  for suffix in ["", "?"] {
    let check = try DraftDetailCheck(
      Draft.paragraphs(text), selection: 0..<text.utf16.count, result: "Visit " + second + suffix)
    #expect(check.changes.map(\.status) == [.changed])
  }
  var body = Draft.paragraphs("Open ")
  var address = try #require(Draft.paragraphs(first).first?.spans?.first)
  address.link = second
  body[0].spans?.append(address)
  let check = try DraftDetailCheck(body, selection: 0..<text.utf16.count, result: "Visit " + first)
  #expect(check.changes.map(\.status) == [.removed])
  #expect(check.changes.first?.original?.utf8.elementsEqual(second.utf8) == true)
}

@Test func rewriteRecognizesUppercaseWebRoots() throws {
  let label = "HTTPS://example.org"
  var body = Draft.paragraphs("Open ")
  var address = try #require(Draft.paragraphs(label).first?.spans?.first)
  address.link = label + "/"
  body[0].spans?.append(address)
  let check = try DraftDetailCheck(
    body, selection: 0..<body.text.utf16.count, result: "Visit " + label)
  #expect(check.kept == [label])
  #expect(check.changes.isEmpty)
}

@Test func rewriteSeparatesSlotNumbersFromTimes() throws {
  let original = "Slot 1:\t9am"
  let check = try DraftDetailCheck(
    Draft.paragraphs(original), selection: 0..<original.utf16.count, result: "Slot 1: 9am")
  #expect(check.kept == ["1", "9am"])
  #expect(check.changes.isEmpty)
}

@Test(arguments: [
  ("example.org", "/pay", "HTTPS://example.org/"),
  ("example.org", "?token=1", "https://example.org/"),
  ("ana@example.org", ".uk", "mailto:ana@example.org"),
])
func rewriteDetectsPartialLinkedAddresses(label: String, suffix: String, href: String) throws {
  var body = Draft.paragraphs("👋 Open  \(label) and ")
  var address = try #require(Draft.paragraphs(label).first?.spans?.first)
  address.link = href
  body[0].spans?.append(address)
  body[0].spans?.append(try #require(Draft.paragraphs(suffix).first?.spans?.first))
  let check = try DraftDetailCheck(
    body, selection: 3..<body.text.utf16.count, result: "Visit \(label) and \(label)\(suffix)")
  #expect(check.changes.map(\.status) == [.removed])
  #expect(check.changes.first?.label == label)
  #expect(check.changes.first?.original == (href.hasPrefix("mailto:") ? label : href))
}

@Test(arguments: [
  ("", "https://example.org", "/"),
  ("https://", "example.org/", ""),
  ("https://", "example.org", "/"),
  ("https://", "example.org", "/."),
])
func rewriteKeepsWholeWebRootsAcrossFormatting(prefix: String, label: String, suffix: String) throws
{
  var body = Draft.paragraphs("Open " + prefix)
  var address = try #require(Draft.paragraphs(label).first?.spans?.first)
  address.link = "https://example.org/"
  body[0].spans?.append(address)
  if !suffix.isEmpty {
    body[0].spans?.append(try #require(Draft.paragraphs(suffix).first?.spans?.first))
  }
  let check = try DraftDetailCheck(
    body, selection: 0..<body.text.utf16.count, result: "Visit " + prefix + label + suffix)
  #expect(check.kept == ["https://example.org/"])
  #expect(check.changes.isEmpty)
}
