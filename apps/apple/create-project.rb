require 'fileutils'
require 'json'
require 'xcodeproj'

Dir.chdir(__dir__)
testing = ARGV.delete('--testing')
mobile = ARGV.find { |arg| arg.start_with?('--mobile-fixtures=') }&.split('=', 2)&.last
fixtures = %w[inbox search reading thread invitation series meeting ambiguous settings pending signin connect unavailable signout deletion offer recovery move outbox]
abort "Use --testing --mobile-fixtures=<#{fixtures.join('|')}>" if mobile && !(testing && fixtures.include?(mobile))
# Explicit opt-in only. Ordinary pilot builds have no service configuration.
distribution = ARGV.delete('--testflight')
registration = distribution || ARGV.delete('--registration')
version = JSON.parse(File.read('package.json')).fetch('version') if distribution
if registration
  abort 'Registration and synthetic sessions are mutually exclusive' if testing
  client = ENV.fetch('UNWIRED_GOOGLE_CLIENT_ID')
  abort 'Invalid Google client ID' unless client.match?(/\A[0-9A-Za-z-]+\.apps\.googleusercontent\.com\z/)
  microsoft = ENV.fetch('UNWIRED_MICROSOFT_CLIENT_ID', '').downcase
  abort 'Invalid Microsoft client ID' unless microsoft.empty? || microsoft.match?(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/)
  topic = ENV.fetch('UNWIRED_GMAIL_PUBSUB_TOPIC', '')
  abort 'Missing Gmail topic' if distribution && topic.empty?
  abort 'Invalid Gmail topic' unless topic.empty? || topic.match?(%r{\Aprojects/[a-z][a-z0-9-]{4,28}[a-z0-9]/topics/[A-Za-z][A-Za-z0-9._~%+-]{2,254}\z})
  deployment = ENV.fetch('UNWIRED_CONVEX_URL')
  abort 'Invalid Convex deployment' unless deployment.match?(/\Ahttps:\/\/[a-z0-9-]+(?:\.[a-z0-9-]+)?\.convex\.cloud\z/)
end
project_name = testing ? 'PilotTesting' : 'UnwiredMail'
project = Xcodeproj::Project.new(distribution ? 'TestFlight.xcodeproj' : "#{project_name}.xcodeproj")
package = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
package.relative_path = '../../native/mail-client'
project.root_object.package_references << package

catalogs = project.main_group.new_file('../../packages/localization/catalogs.bundle')
if distribution
  icon = project.main_group.new_file('../../native/app-icon/UnwiredMail.icon')
  privacy = project.main_group.new_file('../macos/macos/PrivacyInfo.xcprivacy')
end
shared = project.main_group.new_group('Shared', 'Shared')
bootstrap = Dir['Shared/**/*.swift'].map { |file| shared.new_file(file.delete_prefix('Shared/')) }
# Files shows Documents as On My iPhone › Unwired Mail. It holds only mail exports.
sharing = { 'UIFileSharingEnabled' => true, 'LSSupportsOpeningDocumentsInPlace' => true }
[
  ['UnwiredMobile', :ios, 'iOS', 'dev.unwired.pilot.mobile'],
  ['UnwiredMac', :osx, 'macOS', 'dev.unwired.pilot.mac'],
].each do |name, platform, folder, identifier|
  target = project.new_target(:application, name, platform, '27.0')
  group = project.main_group.new_group(folder, folder)
  sources = Dir["#{folder}/**/*.swift"].map { |file| group.new_file(file.delete_prefix("#{folder}/")) }
  target.add_file_references(bootstrap + sources)
  target.resources_build_phase.add_file_reference(catalogs)
  target.resources_build_phase.add_file_reference(group.new_file('Assets.xcassets')) if platform == :osx
  if distribution
    target.resources_build_phase.add_file_reference(icon)
    target.resources_build_phase.add_file_reference(privacy)
    phase = target.new_shell_script_build_phase('Bundle editor and third-party notices')
    phase.shell_script = 'cd "$SRCROOT/../.." && sh scripts/bundle-third-party-notices.sh --swift'
    phase.always_out_of_date = '1'
  end

  products = %w[MailDomain MailEngine AppleAdapters MailPresentation]
  if testing
    products << 'MailScenarios'
    fixture = project.main_group.new_file('../../native/mail-client/Tests/Fixtures/archive-v1.json')
    target.resources_build_phase.add_file_reference(fixture)
    identifier = identifier.sub('dev.unwired.', 'dev.unwired.mock.')
  end
  products.each do |name|
    product = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
    product.package = package
    product.product_name = name
    target.package_product_dependencies << product
    target.frameworks_build_phase.add_file_reference(nil).product_ref = product
  end

  if registration
    info = "#{project.path.basename}/#{name}.plist"
    entitlements = "#{project.path.basename}/#{name}.entitlements"
    FileUtils.mkdir_p(project.path)
    rights = platform == :osx ? Xcodeproj::Plist.read_from_path('macOS/Pilot.entitlements') : {}
    rights['com.apple.developer.applesignin'] = ['Default']
    background = platform == :ios ? sharing.dup : {}
    if platform == :ios
      background['UIBackgroundModes'] = ['processing']
      background['BGTaskSchedulerPermittedIdentifiers'] = %w[dev.unwired.mail.gmail-freshness dev.unwired.mail.outbox]
    end
    unless topic.empty?
      # The development relay sends to one APNs topic across both hosts.
      identifier = distribution ? 'dev.unwired.mail' : 'dev.unwired.pilot.mail'
      background['UnwiredGmailTopic'] = topic
      background['UIBackgroundModes'] << 'remote-notification' if platform == :ios
      rights[platform == :ios ? 'aps-environment' : 'com.apple.developer.aps-environment'] = 'development'
    end
    if distribution
      background.merge!(
        'UnwiredCommit' => ENV.fetch('UNWIRED_COMMIT'),
        'UnwiredErrorReportingChannel' => 'testflight',
        'UnwiredNativeErrorReportingQualified' => false,
        'ITSAppUsesNonExemptEncryption' => false,
        'CFBundleDisplayName' => 'Unwired Mail'
      )
      if platform == :ios
        orientations = %w[UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight]
        background['UISupportedInterfaceOrientations'] = orientations
        background['UISupportedInterfaceOrientations~ipad'] = orientations + ['UIInterfaceOrientationPortraitUpsideDown']
      else
        background['LSApplicationCategoryType'] = 'public.app-category.productivity'
      end
    end
    Xcodeproj::Plist.write_to_path(rights, entitlements)
    schemes = [client.downcase.split('.').reverse.join('.')]
    schemes.concat(%w[mailto unwired-mail]) if platform == :ios
    unless microsoft.empty?
      background['UnwiredMicrosoftClientID'] = microsoft
      schemes << "msauth.#{identifier}"
    end
    Xcodeproj::Plist.write_to_path({
      'GIDClientID' => client, 'UnwiredConvexURL' => deployment,
      'CFBundleURLTypes' => [{ 'CFBundleURLSchemes' => schemes }]
    }.merge(background), info)
  end

  if testing && platform == :ios
    info = "#{project.path.basename}/#{name}.plist"
    FileUtils.mkdir_p(project.path)
    attributes = { 'CFBundleURLTypes' => [{ 'CFBundleURLSchemes' => %w[mailto unwired-mail] }] }.merge(sharing)
    if mobile
      identifier += ".#{mobile}"
      attributes['UnwiredMobileFixtures'] = mobile
    end
    Xcodeproj::Plist.write_to_path(attributes, info)
  end

  target.build_configurations.each do |config|
    settings = config.build_settings
    settings.merge!(
      'PRODUCT_BUNDLE_IDENTIFIER' => identifier,
      'GENERATE_INFOPLIST_FILE' => 'YES',
      'INFOPLIST_KEY_NSCalendarsFullAccessUsageDescription' => 'Unwired adds invitations you choose to your calendar and keeps them up to date when the organizer changes them.',
      'CURRENT_PROJECT_VERSION' => distribution ? ENV.fetch('UNWIRED_BUILD_NUMBER') : '1',
      'MARKETING_VERSION' => version || '1.0',
      'SWIFT_VERSION' => '6.0',
      'SWIFT_DEFAULT_ACTOR_ISOLATION' => 'MainActor',
      'SWIFT_APPROACHABLE_CONCURRENCY' => 'YES',
      'SWIFT_TREAT_WARNINGS_AS_ERRORS' => 'YES'
    )
    if distribution
      settings['PRODUCT_NAME'] = 'UnwiredMail'
      settings['ASSETCATALOG_COMPILER_APPICON_NAME'] = 'UnwiredMail'
      settings['ENABLE_HARDENED_RUNTIME'] = 'YES' if platform == :osx
    end
    if registration
      settings['INFOPLIST_FILE'] = info
      settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = '$(inherited) REGISTRATION'
      settings['CODE_SIGN_ENTITLEMENTS'] = entitlements
    end
    if testing
      settings['INFOPLIST_FILE'] = info if platform == :ios
      settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = '$(inherited) PILOT_TESTING'
      if platform == :osx
        settings['CODE_SIGN_ENTITLEMENTS'] = 'macOS/Pilot.entitlements'
        if (profile = ENV['UNWIRED_MAC_PROFILE'])
          data = IO.popen(['security', 'cms', '-D', '-i', profile], &:read)
          settings['PROVISIONING_PROFILE'] = data[%r{<key>UUID</key>\s*<string>([^<]+)</string>}, 1] or abort 'Invalid Mac profile'
          settings['CODE_SIGN_STYLE'] = 'Manual'
          settings['CODE_SIGN_IDENTITY'] = 'Apple Development'
          settings['DEVELOPMENT_TEAM'] = ENV.fetch('UNWIRED_DEVELOPMENT_TEAM')
        end
      end
    end
    if platform == :ios
      settings['TARGETED_DEVICE_FAMILY'] = '1,2'
      settings['SUPPORTS_MACCATALYST'] = 'NO'
      settings['INFOPLIST_KEY_UIApplicationSceneManifest_Generation'] = 'YES'
      settings['INFOPLIST_KEY_UILaunchScreen_Generation'] = 'YES'
      settings['INFOPLIST_KEY_CFBundleDisplayName'] = 'Unwired Mail'
    else
      settings['ENABLE_APP_SANDBOX'] = 'YES'
      settings['ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME'] = 'AccentColor'
    end
  end
end

# Only the interactive pilot changes the read state of the seeded mail.
if mobile
  # Regeneration replaces the project file but keeps shared schemes on disk.
  FileUtils.rm_f(Xcodeproj::XCScheme.shared_data_dir(project.path) + 'PilotReadingTests.xcscheme')
elsif testing
  app = project.targets.find { |target| target.name == 'UnwiredMobile' }
  tests = project.new_target(:ui_test_bundle, 'PilotReadingTests', :ios, '27.0')
  tests.add_dependency(app)
  tests.add_file_references(%w[PilotLaunchTests PilotLinkTests PilotReadingTests PilotSignInTests PilotSlashMenuTests PilotComposerAccessibilityTests PilotSettingsTextSizeTests PilotEditorAccessibilityTests PilotFormKeyboardTests PilotUnsubscribeTests PilotSearchTests PilotInvitationTests PilotFolderTests PilotCalendarTests PilotDateTests].map { |name| project.main_group.new_file("Tests/#{name}.swift") })
  tests.build_configurations.each do |config|
    config.build_settings.merge!({
      'PRODUCT_BUNDLE_IDENTIFIER' => 'dev.unwired.mock.pilot.reading-tests',
      'TEST_TARGET_NAME' => app.name, 'GENERATE_INFOPLIST_FILE' => 'YES',
      'TARGETED_DEVICE_FAMILY' => '1,2', 'SWIFT_VERSION' => '6.0'
    })
  end
  scheme = Xcodeproj::XCScheme.new
  scheme.configure_with_targets(app, tests, launch_target: true)
  scheme.save_as(project.path, tests.name)
end
if testing
  # Xcode makes no scheme of its own for an app that a shared test scheme covers.
  app = project.targets.find { |target| target.name == 'UnwiredMobile' }
  scheme = Xcodeproj::XCScheme.new
  scheme.configure_with_targets(app, nil, launch_target: true)
  scheme.save_as(project.path, app.name)
end
project.save

# Use the vault's dependency pins for both SwiftPM and Xcode.
pins = "#{project.path}/project.xcworkspace/xcshareddata/swiftpm"
FileUtils.mkdir_p(pins)
FileUtils.cp('../../native/private-inbox/Package.resolved', pins)
FileUtils.cp('../../native/private-inbox/Package.resolved', '../../native/mail-client/')
