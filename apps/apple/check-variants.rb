require 'rbconfig'
require 'tmpdir'

# Compile the code that the ordinary project leaves out: `#if REGISTRATION` and `#if PILOT_TESTING`.
# Run after build-ios-package-tests.zsh and check-archives.rb with the same DerivedData folders,
# under the native build lock, to reuse their package builds.
Dir.chdir(__dir__)
source_packages = ENV['UNWIRED_SWIFT_SOURCE_PACKAGES'].to_s
# Compile-only values, so no local or repository configuration reaches these builds.
registration = {
  'UNWIRED_GOOGLE_CLIENT_ID' => 'native.apps.googleusercontent.com',
  'UNWIRED_CONVEX_URL' => 'https://example.convex.cloud',
  'UNWIRED_MICROSOFT_CLIENT_ID' => nil,
  'UNWIRED_GMAIL_PUBSUB_TOPIC' => nil,
}
testing = { 'UNWIRED_MAC_PROFILE' => nil }

generate = ->(env, *options) { system(env, RbConfig.ruby, 'create-project.rb', *options, exception: true) }

Dir.mktmpdir('app-variants') do |dir|
  build = lambda do |project, scheme, destination, derived_data, *action|
    derived_data = "#{dir}/DerivedData" if derived_data.to_s.empty?
    cmd = [
      'xcodebuild', '-quiet', '-project', project, '-scheme', scheme, '-destination', destination,
      '-derivedDataPath', derived_data, '-onlyUsePackageVersionsFromResolvedFile',
    ]
    cmd.push('-clonedSourcePackagesDirPath', source_packages) unless source_packages.empty?
    cmd.push('CODE_SIGNING_ALLOWED=NO', 'DEBUG_INFORMATION_FORMAT=dwarf', 'ARCHS=arm64', *action)
    system(*cmd, exception: true)
    puts "#{scheme} in #{project} compiles"
  end

  begin
    generate.(registration, '--registration')
    { 'UnwiredMobile' => 'generic/platform=iOS', 'UnwiredMac' => 'generic/platform=macOS' }.each do |scheme, destination|
      build.('UnwiredMail.xcodeproj', scheme, destination, ENV['UNWIRED_PILOT_ARCHIVE_DERIVED_DATA'],
             '-configuration', 'Release', '-archivePath', "#{dir}/#{scheme}.xcarchive", 'archive')
    end
  ensure
    generate.({})
  end

  # The synthetic mailbox compiles only in Debug.
  generate.(testing, '--testing', '--mobile-fixtures=inbox')
  { 'UnwiredMobile' => 'generic/platform=iOS Simulator', 'UnwiredMac' => 'generic/platform=macOS' }.each do |scheme, destination|
    build.('PilotTesting.xcodeproj', scheme, destination, ENV['UNWIRED_IOS_TESTS_DERIVED_DATA'],
           '-configuration', 'Debug', 'COMPILER_INDEX_STORE_ENABLE=NO', 'build')
  end
end
