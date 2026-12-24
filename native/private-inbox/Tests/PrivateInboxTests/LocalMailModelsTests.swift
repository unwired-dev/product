import Foundation
import Testing

@testable import PrivateInbox

// The live model copies the request's JSON escapes only sometimes, so these pass it recorded and
// synthetic results.
struct LocalMailModelsTests {
  private func decoded(_ result: String, authored: String, quoted: String = "") throws -> String {
    let input = try JSONEncoder().encode([
      "operation": "reply", "authoredText": authored, "quotedText": quoted,
    ])
    return LocalMailModels.decodingCopiedEscapes(
      in: result, from: String(decoding: input, as: UTF8.self))
  }

  @Test(arguments: [
    (#"Taxi at 5:30 works.\n\nMara"#, "Taxi at 5:30 works.\n\nMara"),
    (
      #"It is called \"Taberna\".\n\n- booked\n- taxi"#,
      "It is called \"Taberna\".\n\n- booked\n- taxi"
    ),
    ("Already\n\nseparate", "Already\n\nseparate"),
  ])
  func copiedEscapesBecomeText(result: String, expected: String) throws {
    #expect(try decoded(result, authored: "Hi,\n\nBooked \"Taberna\".\n\nTaxi works.") == expected)
  }

  // The model returns a path as the person wrote it, or with its backslashes escaped again.
  @Test(arguments: [#"See C:\new\menus.\n\nMara"#, #"See C:\\new\\menus.\n\nMara"#])
  func writtenEscapesStay(result: String) throws {
    let expected = "See C:\\new\\menus.\n\nMara"
    let path = #"It is in C:\new\menus."#
    #expect(try decoded(result, authored: path) == expected)
    #expect(try decoded(result, authored: "", quoted: path) == expected)
  }

  @Test(arguments: [
    #"Type "\n" here.\n\nMara"#, #"Type \"\n\" here.\n\nMara"#, #"Type \"\\n\" here.\n\nMara"#,
  ])
  func writtenLineBreakEscapeStays(result: String) throws {
    #expect(
      try decoded(result, authored: #"Type "\n" here."#) == "Type \"\\n\" here.\n\nMara")
    // Proofread can correct the word on one side.
    #expect(
      try decoded(#"Hello\nWorld.\n\nMara"#, authored: #"Hello\nWrold."#)
        == "Hello\\nWorld.\n\nMara")
  }

  @Test func lineBreakAfterAWordInAPathIsRestored() throws {
    let folder = "Folder: C:\\docs\nFile: C:\\docs\\notes.txt"
    #expect(
      try decoded(#"Folder: C:\\docs\nFile: C:\\docs\\notes.txt"#, authored: folder) == folder)
  }

  @Test(arguments: ["\n", "\r\n", "\r"])
  func jsonObjectStaysRecognizable(newline: String) throws {
    let result = "```json\(newline)" + #"{"text": "Hi,\n\nMara"}"# + "\(newline)```"
    #expect(try decoded(result, authored: "Hi") == result)
    #expect(try decoded(#"Send {} please.\n\nMara"#, authored: "Hi") == "Send {} please.\n\nMara")
  }
}
