require_relative '../../scripts/check-swift-archive'
require 'tmpdir'

# Run after create-project.rb, under the native build lock.
Dir.chdir(__dir__)
derived_data = ENV['UNWIRED_PILOT_ARCHIVE_DERIVED_DATA']
derived_data = nil if derived_data&.empty?
source_packages = ENV['UNWIRED_SWIFT_SOURCE_PACKAGES']
source_packages = nil if source_packages&.empty?

Dir.mktmpdir('pilot-archives') do |dir|
  { 'UnwiredMobile' => 'generic/platform=iOS', 'UnwiredMac' => 'generic/platform=macOS' }.each do |scheme, destination|
    archive = "#{dir}/#{scheme}.xcarchive"
    cmd = [
      'xcodebuild', '-quiet', '-project', 'UnwiredMail.xcodeproj', '-scheme', scheme,
      '-configuration', 'Release', '-destination', destination, '-archivePath', archive,
      '-derivedDataPath', derived_data || "#{dir}/DerivedData",
      '-onlyUsePackageVersionsFromResolvedFile',
    ]
    cmd.push('-clonedSourcePackagesDirPath', source_packages) if source_packages
    cmd.push('CODE_SIGNING_ALLOWED=NO', 'DEBUG_INFORMATION_FORMAT=dwarf', 'ARCHS=arm64', 'archive')
    system(*cmd, exception: true)

    app = "#{archive}/Products/Applications/#{scheme}.app"
    binary = scheme == 'UnwiredMac' ? "Contents/MacOS/#{scheme}" : scheme
    abort "Missing #{scheme} executable" unless File.size?("#{app}/#{binary}")

    check_swift_contents(app)
    puts "#{scheme} Release archive excludes MailScenarios and the Archive fixture"
  end
end
