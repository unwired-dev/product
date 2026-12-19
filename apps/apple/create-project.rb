require 'fileutils'
require 'xcodeproj'

Dir.chdir(__dir__)
testing = ARGV.delete('--testing')
mobile = ARGV.find { |arg| arg.start_with?('--mobile-fixtures=') }&.split('=', 2)&.last
fixtures = %w[inbox search reading invitation series meeting ambiguous settings pending signin connect unavailable signout deletion offer recovery move]
abort "Use --testing --mobile-fixtures=<#{fixtures.join('|')}>" if mobile && !(testing && fixtures.include?(mobile))
# Explicit opt-in only. Ordinary pilot builds have no service configuration.
registration = ARGV.delete('--registration')
if registration
  abort 'Registration and synthetic sessions are mutually exclusive' if testing
  client = ENV.fetch('UNWIRED_GOOGLE_CLIENT_ID')
  abort 'Invalid Google client ID' unless client.match?(/\A[0-9A-Za-z-]+\.apps\.googleusercontent\.com\z/)
  microsoft = ENV.fetch('UNWIRED_MICROSOFT_CLIENT_ID', '').downcase
  abort 'Invalid Microsoft client ID' unless microsoft.empty? || microsoft.match?(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/)
  topic = ENV.fetch('UNWIRED_GMAIL_PUBSUB_TOPIC', '')
  abort 'Invalid Gmail topic' unless topic.empty? || topic.match?(%r{\Aprojects/[a-z][a-z0-9-]{4,28}[a-z0-9]/topics/[A-Za-z][A-Za-z0-9._~%+-]{2,254}\z})
  deployment = ENV.fetch('UNWIRED_CONVEX_URL')
  abort 'Invalid Convex deployment' unless deployment.match?(/\Ahttps:\/\/[a-z0-9-]+\.convex\.cloud\z/)
end
project = Xcodeproj::Project.new(testing ? 'PilotTesting.xcodeproj' : 'UnwiredMail.xcodeproj')
package = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
package.relative_path = '../../native/mail-client'
project.root_object.package_references << package

catalogs = project.main_group.new_file('../../packages/localization/catalogs.bundle')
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
      identifier = 'dev.unwired.pilot.mail'
      background['UnwiredGmailTopic'] = topic
      background['UIBackgroundModes'] << 'remote-notification' if platform == :ios
      rights[platform == :ios ? 'aps-environment' : 'com.apple.developer.aps-environment'] = 'development'
    end
    Xcodeproj::Plist.write_to_path(rights, entitlements)
    schemes = [client.downcase.split('.').reverse.join('.')]
    if platform == :ios
      schemes.concat(%w[mailto unwired-mail])
      unless microsoft.empty?
        background['UnwiredMicrosoftClientID'] = microsoft
        schemes << "msauth.#{identifier}"
      end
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
      'CURRENT_PROJECT_VERSION' => '1',
      'MARKETING_VERSION' => '1.0',
      'SWIFT_VERSION' => '6.0',
      'SWIFT_DEFAULT_ACTOR_ISOLATION' => 'MainActor',
      'SWIFT_APPROACHABLE_CONCURRENCY' => 'YES',
      'SWIFT_TREAT_WARNINGS_AS_ERRORS' => 'YES'
    )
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
project.save

# Use the vault's dependency pins for both SwiftPM and Xcode.
pins = "#{project.path}/project.xcworkspace/xcshareddata/swiftpm"
FileUtils.mkdir_p(pins)
FileUtils.cp('../../native/private-inbox/Package.resolved', pins)
FileUtils.cp('../../native/private-inbox/Package.resolved', '../../native/mail-client/')
