import Foundation
import MailDomain

/// Keep readable mail in a private staging directory until the snapshot
/// succeeds. File providers can upload a local-looking URL, so this service
/// accepts only locations in the app's own on-device Documents directory.
public enum LocalMailExport {
  public static func save(in folder: URL, confirmedUnencrypted: Bool,
    generate: @Sendable (any MailExportDestination) async throws -> Void
  ) async throws -> URL {
    guard confirmedUnencrypted else { throw MailboxFailure.invalidated }
    let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
      appropriateFor: nil, create: false)
    return try await save(in: folder, documents: documents, confirmedUnencrypted: confirmedUnencrypted,
      generate: generate)
  }

  static func save(in folder: URL, documents: URL, confirmedUnencrypted: Bool,
    generate: @Sendable (any MailExportDestination) async throws -> Void
  ) async throws -> URL {
    guard confirmedUnencrypted, folder.isFileURL, (folder.host ?? "").isEmpty else {
      throw MailboxFailure.invalidated
    }
    let manager = FileManager.default
    let root = documents.resolvingSymlinksInPath().standardizedFileURL
    let parent = folder.resolvingSymlinksInPath().standardizedFileURL
    guard parent.pathComponents.starts(with: root.pathComponents) else { throw MailboxFailure.invalidated }
    let values = try parent.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey, .isUbiquitousItemKey])
    guard values.isDirectory == true, values.volumeIsLocal == true, values.isUbiquitousItem != true else {
      throw MailboxFailure.invalidated
    }
    try Task.checkCancellation()
    let name = "Unwired Mail " + UUID().uuidString
    var temporary = manager.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
    let destination = parent.appendingPathComponent(name, isDirectory: true)
    try manager.createDirectory(at: temporary, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: temporary) }
    var attributes = URLResourceValues()
    attributes.isExcludedFromBackup = true
    try temporary.setResourceValues(attributes)
    try await generate(Folder(url: temporary))
    try Task.checkCancellation()
    guard manager.fileExists(atPath: temporary.appendingPathComponent("manifest.json").path),
      parent.resolvingSymlinksInPath().path == parent.path else { throw MailboxFailure.invalidated }
    try manager.moveItem(at: temporary, to: destination)
    return destination
  }

  private struct Folder: MailExportDestination {
    let url: URL

    func beginMailbox(_ number: Int) throws {
      try FileManager.default.createDirectory(at: url.appendingPathComponent("mailbox-\(number)", isDirectory: true),
        withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    func write(_ bytes: Data, as file: MailExportFile) throws {
      let output: URL
      switch file {
      case .manifest: output = url.appendingPathComponent("manifest.json")
      case .message(let mailbox, let number):
        let directory = url.appendingPathComponent("mailbox-\(mailbox)", isDirectory: true)
        output = directory.appendingPathComponent("\(number).eml")
      }
      var options: Data.WritingOptions = [.withoutOverwriting]
      #if os(iOS)
        options.insert(.completeFileProtection)
      #endif
      try bytes.write(to: output, options: options)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
    }
  }
}
