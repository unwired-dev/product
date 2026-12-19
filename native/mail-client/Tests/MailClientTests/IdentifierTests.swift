import Foundation
import MailDomain
@testable import MailEngine
@testable import MailPresentation
import MailScenarios
import Testing

private let draft = #"""
  {"id":"draft-1","connection":"one","from":"a@example.org","to":[],"cc":[],"bcc":[],
  "subject":"Plan","updatedAt":1,"body":[],"response":{"kind":"reply","message":"m1",
  "thread":{"connection":"one","id":"thread-1"},"inReplyTo":"<m1@example.org>","references":[]}}
  """#

/// Documents as the maintained client writes them, with the identifiers as bare strings.
@Test func typedIdentifiersKeepTheStoredFormat() throws {
  func roundTrip<T: Codable>(_ type: T.Type, _ text: String) throws {
    let value = try JSONDecoder().decode(type, from: Data(text.utf8))
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? NSObject
    let stored = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSObject
    #expect(encoded == stored, "\(type)")
  }
  try roundTrip(Draft.self, draft)
  try roundTrip(
    DraftBase.self,
    #"{"id":"draft-1","draft":\#(draft),"version":2,"updatedAt":1,"#
      + #""pending":{"draft":\#(draft),"version":3}}"#)
  try roundTrip(
    OutboxEntry.self,
    #"{"id":"draft-1","draft":\#(draft),"message":{"segments":[{"text":"m"}],"size":1,"#
      + #""threadId":"thread-1"},"sendAt":1,"epoch":"1","state":"queued","unsubscribe":{"#
      + #""account":"a","profile":"personal","list":"List","message":"m1","retries":["draft-0"]}}"#)
  try roundTrip(SentReceipt.self, #"{"id":"draft-1","message":"m1","sentAt":1}"#)
  try roundTrip(
    DeliveryCleanup.self,
    #"{"id":"draft-1","connection":"one","address":"a@example.org","messageId":"m1"}"#)
  try roundTrip(
    MailboxOwner.self, #"{"account":"a","connection":"one","profile":"personal"}"#)
  try roundTrip(
    Transfer.Destination.self,
    #"{"account":"a","connection":"one","profile":"personal","folder":"INBOX","epoch":"1"}"#)
  #if os(macOS)
    try roundTrip(
      MacPlace.self,
      #"{"profile":"personal","view":{"mailbox":"one"},"selected":{"mailbox":"one","id":"m1"}}"#)
  #endif
  for thread in ["thread-1", ""] {
    try roundTrip(
      InboxMessage.self,
      #"{"id":"m1","threadId":"\#(thread)","sender":"Ana","address":"ana@example.org","#
        + #""subject":"","preview":"","receivedAt":"","unread":true,"labels":[]}"#)
  }
}

@Test func anIdentifierIsNeverEmpty() {
  #expect(Draft.ID(rawValue: "") == nil)
  #expect(throws: DecodingError.self) {
    try JSONDecoder().decode([Draft.ID].self, from: Data(#"[""]"#.utf8))
  }
}
