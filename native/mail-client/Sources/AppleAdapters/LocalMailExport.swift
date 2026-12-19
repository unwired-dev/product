import Foundation
import MailDomain
import Synchronization

/// Keep readable mail in a private staging directory until the export ends,
/// then move it into the app's own on-device Documents directory, which Files
/// shows as On My iPhone or iPad › Unwired Mail. There is no picker, because a
/// file provider can upload a local-looking URL.
public enum LocalMailExport {
  /// The name of the next export's folder. A second export on one day gets a number.
  public static func folderName(for date: Date) throws -> String {
    nextName(for: date, in: try documents())
  }

  public static func save(
    format: MailExportFormat, date: Date, confirmedUnencrypted: Bool, using owner: AppleMailbox,
    unlocked: @Sendable () async throws -> Void,
    generate: @Sendable (any MailExportDestination) async throws -> MailExportSummary
  ) async throws -> (folder: URL, summary: MailExportSummary) {
    guard confirmedUnencrypted else { throw MailboxFailure.invalidated }
    return try await save(
      format: format, date: date, documents: documents(), staging: owner.exportStaging(),
      confirmedUnencrypted: confirmedUnencrypted, unlocked: unlocked,
      publish: { try await owner.publishExport($0.sources, move: $1) }, generate: generate)
  }

  private static func documents() throws -> URL {
    try FileManager.default.url(
      for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
  }

  private static func nextName(for date: Date, in documents: URL) -> String {
    let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
    let base = "Unwired Mail Export " + date.formatted(day)
    var name = base
    var number = 2
    while FileManager.default.fileExists(atPath: documents.appending(path: name).path) {
      name = "\(base) \(number)"
      number += 1
    }
    return name
  }

  static func save(
    format: MailExportFormat, date: Date, documents: URL, staging: URL,
    confirmedUnencrypted: Bool, unlocked: @Sendable () async throws -> Void,
    publish:
      @Sendable (MailExportSummary, @escaping @Sendable () throws -> Void) async throws ->
      Void,
    generate: @Sendable (any MailExportDestination) async throws -> MailExportSummary
  ) async throws -> (folder: URL, summary: MailExportSummary) {
    guard confirmedUnencrypted else { throw MailboxFailure.invalidated }
    let manager = FileManager.default
    let parent = documents.resolvingSymlinksInPath().standardizedFileURL
    let values = try parent.resourceValues(forKeys: [
      .isDirectoryKey, .volumeIsLocalKey, .isUbiquitousItemKey,
    ])
    guard values.isDirectory == true, values.volumeIsLocal == true, values.isUbiquitousItem != true
    else {
      throw MailboxFailure.invalidated
    }
    try Task.checkCancellation()
    try manager.createDirectory(
      at: staging, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    var temporary = staging.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(
      at: temporary, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: temporary) }
    var attributes = URLResourceValues()
    attributes.isExcludedFromBackup = true
    try temporary.setResourceValues(attributes)
    let staged = temporary
    let summary = try await generate(Folder(url: staged, format: format))
    let moved = Mutex<URL?>(nil)
    // A cancelled export still publishes the files it wrote.
    try await withTaskCancellationShield {
      while true {
        do {
          return try await publish(summary) {
            let manager = FileManager.default
            guard manager.fileExists(atPath: staged.appending(path: "manifest.json").path) else {
              throw MailboxFailure.invalidated
            }
            let destination = parent.appending(
              path: nextName(for: date, in: parent), directoryHint: .isDirectory)
            try manager.moveItem(at: staged, to: destination)
            moved.withLock { $0 = destination }
          }
        } catch MailboxFailure.locked { try await unlocked() } catch {
          // The folder is in place even if the answer about it was lost.
          if moved.withLock({ $0 }) == nil { throw error }
          return
        }
      }
    }
    guard let folder = moved.withLock({ $0 }) else { throw MailboxFailure.unavailable }
    return (folder, summary)
  }

  private struct Folder: MailExportDestination {
    let url: URL
    let format: MailExportFormat

    func beginMailbox(_ number: Int) throws -> String {
      let name = "mailbox-\(number)"
      switch format {
      case .eml:
        try FileManager.default.createDirectory(
          at: url.appending(path: name, directoryHint: .isDirectory),
          withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return name
      case .mbox:
        try create(Data(), at: url.appending(path: name + ".mbox"))
        return name + ".mbox"
      }
    }

    func write(_ bytes: Data, as file: MailExportFile) throws {
      switch (file, format) {
      case (.manifest, _): try create(bytes, at: url.appending(path: "manifest.json"))
      case (.message(let mailbox, let number), .eml):
        try create(bytes, at: url.appending(path: "mailbox-\(mailbox)/\(number).eml"))
      case (.message(let mailbox, _), .mbox):
        let handle = try FileHandle(
          forWritingTo: url.appending(path: "mailbox-\(mailbox).mbox"))
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        do { try handle.write(contentsOf: bytes) } catch {
          try? handle.truncate(atOffset: end)
          throw error
        }
      }
    }

    private func create(_ bytes: Data, at output: URL) throws {
      var options: Data.WritingOptions = [.atomic]
      #if os(iOS)
        options.insert(.completeFileProtection)
      #endif
      try bytes.write(to: output, options: options)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
    }
  }
}
