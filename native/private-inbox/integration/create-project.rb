require 'xcodeproj'
require 'fileutils'

platform = ARGV.fetch(0) == 'macos' ? :osx : :ios
root = File.expand_path('..', __dir__)
output = File.expand_path(ENV.fetch('UNWIRED_STORAGE_PROBE'))
FileUtils.mkdir_p(output)
Dir.chdir(output)
project = Xcodeproj::Project.new('StorageProbe.xcodeproj')
host = project.new_target(:application, 'StorageHost', platform, '27.0')
File.write('Host.swift', <<~SWIFT)
  import Foundation
  import SwiftUI
  @main struct StorageHost: App {
    init() {
      // This thread only sleeps, so a late wake means the system did not run the process. No test,
      // connection or lock can delay it. test.zsh and run-stage.py read this line.
      Thread.detachNewThread {
        var last = ContinuousClock.now
        while true {
          Thread.sleep(forTimeInterval: 1)
          let now = ContinuousClock.now
          let paused = (now - last).components.seconds - 1
          if paused >= 10 {
            FileHandle.standardError.write(Data("StorageHost did not run for \\(paused) seconds\\n".utf8))
          }
          last = now
        }
      }
    }
    var body: some Scene { WindowGroup { Text("Storage integration probe") } }
  }
SWIFT
upgrade = ARGV[1] == 'upgrade'
source = upgrade ? File.join(root, 'integration/UpgradeProbe.swift') : 'Host.swift'
host.add_file_references([project.main_group.new_file(source)])
tests = project.new_target(:unit_test_bundle, 'StorageProbe', platform, '27.0')
tests.add_dependency(host)
# Exercise the real adapter and its vault in one test bundle. Both use the same local
# PrivateInbox package, including its pinned dependencies and internal test support.
{ root => %w[PrivateInbox], File.expand_path('../message-editor', root) => %w[MessageEditor],
  File.expand_path('../mail-client', root) => %w[MailDomain AppleAdapters MailEngine MailPresentation] }.each do |path, names|
  package = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
  package.relative_path = Pathname.new(path).relative_path_from(Pathname.new(output)).to_s
  project.root_object.package_references << package
  names.each do |name|
    product = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
    product.package = package
    product.product_name = name
    consumer = upgrade ? host : tests
    consumer.package_product_dependencies << product
    consumer.frameworks_build_phase.add_file_reference(nil).product_ref = product
  end
end
FileUtils.mkdir_p('StorageProbe.xcodeproj/project.xcworkspace/xcshareddata/swiftpm')
FileUtils.cp(File.join(root, 'Package.resolved'), 'StorageProbe.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/')
Dir.glob(File.join(root, 'Tests/PrivateInboxTests/*.swift')).each do |file|
  tests.add_file_references([project.main_group.new_file(file)])
end
%w[MailboxAdapterTests SessionTests SyncTests DraftRepositoryTests GmailBetaTests HistoryTests].each do |name|
  tests.add_file_references([project.main_group.new_file(File.join(root, "integration/#{name}.swift"))])
end
[host, tests].each do |target|
  target.build_configurations.each do |config|
    config.build_settings.merge!({
      'PRODUCT_BUNDLE_IDENTIFIER' => "dev.unwired.storage-probe.#{target.name}",
      'SWIFT_VERSION' => '6.0',
      'GENERATE_INFOPLIST_FILE' => 'YES',
      'CODE_SIGN_IDENTITY' => ENV.fetch('UNWIRED_SIGNING_IDENTITY', '-'),
      'DEVELOPMENT_TEAM' => ENV.fetch('UNWIRED_DEVELOPMENT_TEAM', ''),
      'ENABLE_HARDENED_RUNTIME' => 'NO',
      'TARGETED_DEVICE_FAMILY' => '1,2',
      'INFOPLIST_KEY_UIApplicationSceneManifest_Generation' => 'YES',
      'INFOPLIST_KEY_UILaunchScreen_Generation' => 'YES'
    })
  end
end
unless upgrade
  # Open the same application vault as the signed hosts, with no live registration.
  Xcodeproj::Plist.write_to_path({
    'GIDClientID' => 'storage-probe.apps.googleusercontent.com',
    'UnwiredConvexURL' => 'https://storage-probe.invalid'
  }, 'StorageHost.plist')
  host.build_configurations.each { |config| config.build_settings['INFOPLIST_FILE'] = 'StorageHost.plist' }
end
if platform == :osx
  File.write('StorageHost.entitlements', <<~PLIST)
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
      <key>com.apple.application-identifier</key><string>$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)</string>
      <key>keychain-access-groups</key><array><string>$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)</string></array>
      <key>com.apple.security.app-sandbox</key><true/>
      <key>com.apple.security.get-task-allow</key><true/>
      <key>com.apple.security.network.client</key><true/>
      <key>com.apple.security.network.server</key><true/>
    </dict></plist>
  PLIST
  # Automatic signing only selects Xcode-managed profiles; an installed portal profile needs Manual.
  profile = ENV['UNWIRED_STORAGE_PROFILE']
  profile = nil if profile == ''
  uuid = profile && IO.popen(['security', 'cms', '-D', '-i', profile], &:read)[%r{<key>UUID</key>\s*<string>([^<]+)</string>}, 1]
  abort "Cannot read the UUID of UNWIRED_STORAGE_PROFILE #{profile}" if profile && !uuid
  host.build_configurations.each do |config|
    config.build_settings['CODE_SIGN_ENTITLEMENTS'] = 'StorageHost.entitlements'
    config.build_settings.merge!('CODE_SIGN_STYLE' => 'Manual', 'PROVISIONING_PROFILE_SPECIFIER' => uuid) if uuid
  end
end
tests.build_configurations.each do |config|
  executable = platform == :osx ? 'Contents/MacOS/StorageHost' : 'StorageHost'
  config.build_settings['TEST_HOST'] = "$(BUILT_PRODUCTS_DIR)/StorageHost.app/#{executable}"
  config.build_settings['BUNDLE_LOADER'] = '$(TEST_HOST)'
end
if upgrade
  host.build_configurations.each do |config|
    config.build_settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = '$(inherited) $(PROBE_RUNTIME)'
  end
  project.save
  scheme = Xcodeproj::XCScheme.new
  scheme.add_build_target(host)
  scheme.save_as(project.path, 'UpgradeProbe', true)
  exit
end
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(host)
scheme.add_build_target(tests)
scheme.add_test_target(tests)
# The probe host is the entitled native Keychain host that Keychain-only tests require.
environment = [{ key: 'UNWIRED_KEYCHAIN_TESTS', value: '1', enabled: true }]
if platform == :ios
  environment += [
    { key: 'UNWIRED_IMAP_TLS_TEST_PORT', value: ENV.fetch('UNWIRED_IMAP_TLS_TEST_PORT'), enabled: true },
    { key: 'UNWIRED_SMTP_TLS_TEST_PORTS', value: ENV.fetch('UNWIRED_SMTP_TLS_TEST_PORTS'), enabled: true }
  ]
  if ENV['UNWIRED_STANDARDS_SERVER_PORTS']
    environment << { key: 'UNWIRED_STANDARDS_SERVER_PORTS', value: ENV['UNWIRED_STANDARDS_SERVER_PORTS'], enabled: true }
  end
end
scheme.test_action.should_use_launch_scheme_args_env = false
scheme.test_action.environment_variables = Xcodeproj::XCScheme::EnvironmentVariables.new(environment)
scheme.save_as(project.path, 'StorageProbe', true)
