import AppKit
import Foundation
import Security

// A failed cleanup reports and exits: a crash would leave an alert over the next journey.
func fail(_ message: String) -> Never {
  fputs(message + "\n", stderr)
  exit(EXIT_FAILURE)
}

// External cleanup is restricted to the exact randomly assigned run namespace.
guard CommandLine.arguments.count == 2 else {
  fail("Expected this helper's Mock Mail Session identifier")
}
let identifier = CommandLine.arguments[1]
guard identifier == Bundle.main.bundleIdentifier,
  identifier.range(of: #"^dev\.unwired\.mock\.[0-9a-f]{32}$"#, options: .regularExpression) != nil
else {
  fail("Refusing cleanup outside a Mock Mail Session")
}
let applications = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter
{
  $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
}
for application in applications { application.forceTerminate() }
for _ in 0..<50 {
  if applications.allSatisfy({ $0.isTerminated }) { break }
  Thread.sleep(forTimeInterval: 0.1)
}
guard applications.allSatisfy({ $0.isTerminated }) else { fail("Mock app did not terminate") }
// Each service holds only this run's items: Inbox key, registration, Product Sync keys and records,
// and error-reporting consent and identity.
for service in [".private-inbox.database", ".google-registration", ".error-reporting"] {
  let status = SecItemDelete(
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: identifier + service,
      kSecAttrSynchronizable as String: false,
      kSecUseDataProtectionKeychain as String: true,
    ] as CFDictionary)
  guard status == errSecSuccess || status == errSecItemNotFound else {
    fail("Mock Keychain cleanup failed: \(status)")
  }
}
do {
  let support = try FileManager.default.url(
    for: .applicationSupportDirectory,
    in: .userDomainMask, appropriateFor: nil, create: false)
  let directory = support.appendingPathComponent(identifier)
  if FileManager.default.fileExists(atPath: directory.path) {
    try FileManager.default.removeItem(at: directory)
  }
} catch {
  fail("Mock storage cleanup failed: \(error)")
}
