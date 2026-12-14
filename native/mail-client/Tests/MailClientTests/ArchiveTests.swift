#if os(macOS)
  import Foundation
  import MailDomain
  import MailEngine
  import MailScenarios
  import Testing

  private struct Observation: Decodable, Equatable {
    let visible, stored, provider: Bool
    let pending: [ArchiveQueue.Intent]
    let revision, requests: Int
    var effects: Int
  }

  private struct Trace: Decodable {
    struct Step: Decodable {
      enum Command: String, Decodable {
        case archive, undo, restart, reconnect
      }
      let command: Command
      let expect: String
    }

    struct Scenario: Decodable {
      let connection: String
      let replies: [ArchiveTranscript.Reply]
      let steps: [Step]
    }

    let version: Int
    let account, target: String
    let start: Int64
    let cases: [Scenario]
    let expected: [String: Observation]
  }

  private func maintained(in root: URL) throws -> [Observation] {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.currentDirectoryURL = root
    process.arguments = ["node", "packages/mail-core/scripts/replay-archive.ts"]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    return try JSONDecoder().decode([Observation].self, from: data)
  }

  @Test func archiveAcrossRestart() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../..").standardizedFileURL
    let fixture = root.appending(path: "native/mail-client/Tests/Fixtures/archive-v1.json")
    let trace = try JSONDecoder().decode(Trace.self, from: Data(contentsOf: fixture))
    try #require(trace.version == 1)
    let baseline = try maintained(in: root)
    var replay: [Observation] = []

    for scenario in trace.cases {
      let target = ArchiveTarget(
        account: trace.account, connection: scenario.connection, generation: "0", message: trace.target)
      var provider = ArchiveTranscript(target: target, replies: scenario.replies)
      var clock = ScenarioClock(start: trace.start)
      var queue = ArchiveQueue(target: target)
      var bytes = try JSONEncoder().encode(queue)
      for step in scenario.steps {
        let expected = try #require(trace.expected[step.expect])
        func submit(_ change: InboxChange?) throws {
          try queue.submit(change, clock: clock, provider: &provider) {
            bytes = try JSONEncoder().encode($0)
          }
        }
        switch step.command {
        case .archive: try submit(.archive)
        case .undo: try submit(.restore)
        case .restart: queue = try JSONDecoder().decode(ArchiveQueue.self, from: bytes)
        case .reconnect: try submit(nil)
        }
        let saved = try JSONDecoder().decode(ArchiveQueue.self, from: bytes)
        #expect(saved.target == target)
        let actual = try Observation(
          visible: queue.visible, stored: saved.stored, provider: provider.contains(target),
          pending: saved.pending, revision: saved.revision, requests: provider.requests,
          effects: provider.effects)
        #expect(actual == expected, "\(scenario.connection) \(step.command)")
        replay.append(actual)
        clock.milliseconds += 1000
      }
      #expect(provider.requests == scenario.replies.count)
    }

    #expect(replay == baseline)
    // A duplicate provider effect must fail parity even with an identical Inbox.
    let last = try #require(replay.indices.last)
    replay[last].effects += 1
    #expect(replay != baseline)
  }
#endif
