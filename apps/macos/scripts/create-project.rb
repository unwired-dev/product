require 'fileutils'
require 'json'
require 'xcodeproj'

def acquire_native_build_lock_if_needed
  return nil if !ENV['CI'].to_s.empty? || ENV.fetch('UNWIRED_NATIVE_BUILD_LOCK', '1') == '0'

  lock_path = ENV['UNWIRED_NATIVE_BUILD_LOCK_FILE'].to_s
  if lock_path.empty?
    temp_dir = `getconf DARWIN_USER_TEMP_DIR 2>/dev/null`.strip
    temp_dir = ENV.fetch('TMPDIR', '/tmp') if temp_dir.empty?
    lock_path = File.join(temp_dir.chomp('/'), 'unwired-native-build.lock')
  end
  lock_path = File.expand_path(lock_path)
  return nil if ENV['UNWIRED_NATIVE_BUILD_LOCK_HELD_FILE'] == lock_path

  FileUtils.mkdir_p(File.dirname(lock_path))
  lock_io = File.open(lock_path, File::RDWR | File::CREAT, 0o644)
  lock_io.flock(File::LOCK_EX)
  lock_io.rewind
  lock_io.truncate(0)
  lock_io.write("#{Process.pid}\n")
  lock_io.flush
  ENV['UNWIRED_NATIVE_BUILD_LOCK_HELD_FILE'] = lock_path
  lock_io
end

scenario = ENV['UNWIRED_MOCK_SCENARIO']
scenario = nil if scenario == ''
scenarios = JSON.parse(File.read(File.expand_path('../../../scripts/mock-mail-scenarios.json', __dir__)))
raise 'Unknown Mock Mail Session scenario' if scenario && !scenarios['build'].include?(scenario)
raise 'Mock scenarios require Testing configuration' if scenario && ENV['UNWIRED_BUILD_CONFIGURATION'] != 'Testing'

native_build_lock_io = acquire_native_build_lock_if_needed
at_exit { native_build_lock_io&.close }

Dir.chdir(File.expand_path('../macos', __dir__))
# Invalidate any cached build-native workspace stamp when regenerating directly.
stamp = 'UnwiredMail.xcworkspace/.unwired-build-fingerprint'
File.delete(stamp) if File.exist?(stamp)
project = Xcodeproj::Project.new('UnwiredMail.xcodeproj')
target = project.new_target(:application, 'UnwiredMail', :osx, '27.0')
group = project.main_group.new_group('UnwiredMail', 'UnwiredMail')
target.add_file_references(%w[main.mm AppDelegate.mm UnwiredCommands.m ComposerFormatting.m UnwiredContacts.m].map { |name| group.new_file(name) })
group.new_file('AppDelegate.h')
group.new_file('Info.plist')
icon = project.main_group.new_file('../../../native/app-icon/UnwiredMail.icon')
target.resources_build_phase.add_file_reference(icon)
info = Xcodeproj::Plist.read_from_path('UnwiredMail/Info.plist')
info.delete('UnwiredMockScenario')
info['CFBundleShortVersionString'] = JSON.parse(File.read('../package.json')).fetch('version')
# Release uploads stamp their UTC build number and source commit.
build_number = ENV.fetch('UNWIRED_BUILD_NUMBER', '1')
raise 'Invalid release build number' unless build_number.match?(/\A[0-9]+\z/)
info['CFBundleVersion'] = build_number
info.delete('UnwiredCommit')
info['UnwiredCommit'] = ENV['UNWIRED_COMMIT'] unless ENV.fetch('UNWIRED_COMMIT', '').empty?
client_id = ENV.fetch('UNWIRED_GOOGLE_CLIENT_ID', '')
raise 'Invalid native Google OAuth client ID' unless client_id.empty? || client_id.match?(/\A[0-9A-Za-z-]+\.apps\.googleusercontent\.com\z/)
info['GIDClientID'] = client_id
microsoft_client_id = ENV.fetch('UNWIRED_MICROSOFT_CLIENT_ID', '').downcase
raise 'Invalid Microsoft application client ID' unless microsoft_client_id.empty? || microsoft_client_id.match?(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/)
info['UnwiredMicrosoftClientID'] = microsoft_client_id
info['UnwiredConvexURL'] = ENV.fetch('UNWIRED_CONVEX_URL', '')
info['UnwiredErrorReportingQualification'] = ENV['UNWIRED_ERROR_REPORTING_QUALIFICATION'] == '1'
info['UnwiredNativeErrorReportingQualified'] = ENV['UNWIRED_NATIVE_ERROR_REPORTING_QUALIFIED'] == '1'
reporting_channel = ENV.fetch('UNWIRED_ERROR_REPORTING_CHANNEL', info['UnwiredErrorReportingQualification'] ? 'qualification' : 'production')
raise 'Invalid error reporting channel' unless %w[production testflight qualification].include?(reporting_channel)
info['UnwiredErrorReportingChannel'] = reporting_channel
# The Cloud Pub/Sub topic Gmail watches publish to; without one no push route is registered.
info.delete('UnwiredGmailTopic')
info['UnwiredGmailTopic'] = ENV['UNWIRED_GMAIL_PUBSUB_TOPIC'] unless ENV.fetch('UNWIRED_GMAIL_PUBSUB_TOPIC', '').empty?
# mailto: links start a New Message (AppDelegate.mm); the Google scheme returns sign-in callbacks.
info['CFBundleURLTypes'] = [{ 'CFBundleURLName' => 'Email Address', 'CFBundleURLSchemes' => ['mailto'] }] +
  (client_id.empty? ? [] : [{ 'CFBundleURLSchemes' => [client_id.split('.').reverse.join('.')] }])
Xcodeproj::Plist.write_to_path(info, 'UnwiredMail/Info.generated.plist')
info['UnwiredMockScenario'] = scenario if scenario
Xcodeproj::Plist.write_to_path(info, 'UnwiredMail/Info.testing.plist')
private_inbox = project.main_group.new_group('PrivateInbox', '../../../native/private-inbox')
# Only registration Mock Mail Session projects compile the synthetic relay and providers.
# Only the assistance qualification project records its corpus evidence.
folders = scenario&.start_with?('registration-') ? 'Sources/PrivateInbox,bridge,synthetic' : 'Sources/PrivateInbox,bridge'
folders += ',qualification' if scenario == 'assistance-qualification'
Dir.glob("../../../native/private-inbox/{#{folders}}/*.{swift,m}").each do |file|
  name = file.delete_prefix('../../../native/private-inbox/')
  target.add_file_references([private_inbox.new_file(name)])
end
# Private Inbox's Swift packages, pinned in its manifest; the build adopts its Package.resolved.
manifest = File.read('../../../native/private-inbox/Package.swift')
products = manifest.scan(/\.product\(name: "([^"]+)", package: "([^"]+)"\)/)
manifest.scan(/url: "([^"]+)",\s*revision: "([0-9a-f]{40})"/) do |url, revision|
  package = project.new(Xcodeproj::Project::Object::XCRemoteSwiftPackageReference)
  package.repositoryURL = url
  package.requirement = { 'kind' => 'revision', 'revision' => revision }
  project.root_object.package_references << package
  products.select { |_, name| name == File.basename(url, '.git') }.each do |product_name, _|
    product = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
    product.package = package
    product.product_name = product_name
    target.package_product_dependencies << product
    target.frameworks_build_phase.add_file_reference(nil).product_ref = product
  end
end
localization = project.main_group.new_group('Localization', '../../../native/localization')
target.add_file_references(%w[UnwiredLocalization.m UnwiredLanguagePreferences.m].map { |name| localization.new_file(name) })
localization.new_file('UnwiredLanguagePreferences.h')
design = project.main_group.new_group('Design', '../../../native/design')
target.add_file_references(%w[UnwiredDesign.m UnwiredDatePicker.m UnwiredPopover.m UnwiredSidebar.m].map { |name| design.new_file(name) })
catalogs = project.main_group.new_file('../../../packages/localization/catalogs.bundle')
target.resources_build_phase.add_file_reference(catalogs)
# Mock Mail Session builds also offer the German test catalog their JavaScript carries.
if scenario
  german = target.new_shell_script_build_phase('Bundle German test catalog')
  german.shell_script = <<~SH
    set -e
    # Archiving this project from Xcode builds Release without regenerating it.
    [ "$CONFIGURATION" = Testing ] || exit 0
    cp "$SRCROOT/../../../packages/localization/src/testing/de.json" "$SRCROOT/../../../packages/localization/src/testing/languages.json" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/catalogs.bundle/"
  SH
  german.always_out_of_date = '1'
end
project.add_build_configuration('Testing', :release)
target.add_build_configuration('Testing', :release)
project.build_configurations.each do |configuration|
  configuration.build_settings['MACOSX_DEPLOYMENT_TARGET'] = '27.0'
end
# Automatic signing only selects Xcode-managed profiles; an installed portal profile needs Manual.
profile = ENV['UNWIRED_MAC_PROFILE']
profile = nil if profile == ''
profile_uuid = profile && IO.popen(['security', 'cms', '-D', '-i', profile], &:read)[%r{<key>UUID</key>\s*<string>([^<]+)</string>}, 1]
abort "Cannot read the UUID of UNWIRED_MAC_PROFILE #{profile}" if profile && !profile_uuid
target.build_configurations.each do |configuration|
  configuration.build_settings.merge!({
    'PRODUCT_BUNDLE_IDENTIFIER' => 'dev.unwired.mail',
    'ASSETCATALOG_COMPILER_APPICON_NAME' => 'UnwiredMail',
    'INFOPLIST_FILE' => configuration.name == 'Testing' ? 'UnwiredMail/Info.testing.plist' : 'UnwiredMail/Info.generated.plist',
    'UNWIRED_MOCK_SCENARIO' => configuration.name == 'Testing' ? (scenario || '') : '',
    'CLANG_ENABLE_OBJC_ARC' => 'YES',
    'CLANG_ENABLE_MODULES' => 'YES',
    'HEADER_SEARCH_PATHS' => ['$(inherited)', '$(SRCROOT)/../../../native/localization'],
    'SWIFT_VERSION' => '5.0',
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS' => ['$(inherited)',
      # The assistance qualification build runs Apple's model on its synthetic corpus.
      configuration.name == 'Testing' && scenario ? (scenario == 'assistance-qualification' ? 'UNWIRED_ASSISTANCE_QUALIFICATION' : 'UNWIRED_ASSISTANCE_MOCK') : '',
      configuration.name == 'Testing' && scenario&.start_with?('registration-') ? 'UNWIRED_REGISTRATION_MOCK' : ''],
    'MACOSX_DEPLOYMENT_TARGET' => '27.0',
    'ENABLE_HARDENED_RUNTIME' => configuration.name == 'Release' ? 'YES' : 'NO',
    'CODE_SIGN_IDENTITY' => ENV.fetch('UNWIRED_SIGNING_IDENTITY', '-'),
    'CODE_SIGN_STYLE' => ENV.fetch('UNWIRED_SIGNING_IDENTITY', '-').start_with?('Apple Development') && !profile_uuid ? 'Automatic' : 'Manual',
    'PROVISIONING_PROFILE_SPECIFIER' => profile_uuid || '',
    'DEVELOPMENT_TEAM' => ENV.fetch('UNWIRED_DEVELOPMENT_TEAM', ''),
    'CODE_SIGN_ENTITLEMENTS' => ENV.fetch('UNWIRED_SIGNING_IDENTITY', '-') == '-' ? 'UnwiredMail/UnwiredMail.adhoc.entitlements' : 'UnwiredMail/UnwiredMail.entitlements',
    'COMBINE_HIDPI_IMAGES' => 'YES',
    'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@executable_path/../Frameworks'],
    'GCC_PREPROCESSOR_DEFINITIONS' => ['$(inherited)', configuration.name == 'Debug' ? 'DEBUG=1' : 'DEBUG=0',
      configuration.name == 'Testing' ? 'UNWIRED_NATIVE_TESTING=1' : 'UNWIRED_NATIVE_TESTING=0']
  })
end
bundle = target.new_shell_script_build_phase('Bundle Mac JavaScript')
bundle.shell_script = <<~SH
  set -e
  if [ "$CONFIGURATION" = "Debug" ]; then exit 0; fi
  cd "$SRCROOT/.."
  export SOURCEMAP_FILE="${SOURCEMAP_FILE:-$DERIVED_FILE_DIR/Unwired-main.jsbundle.map}"
  bun run build
  bun run verify:bundle
  /bin/sh scripts/compile-hermes-bundle.sh
  /bin/sh ../../scripts/bundle-third-party-notices.sh
SH
bundle.always_out_of_date = '1'
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.launch_action.build_configuration = 'Debug'
scheme.archive_action.build_configuration = 'Release'
scheme.save_as(project.path, 'UnwiredMail', true)
