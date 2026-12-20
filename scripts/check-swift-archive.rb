require 'json'

def check_swift_contents(app)
  forbidden = /MailScenarios|ArchiveTranscript|archive-v1\.json|pilot-archive-v1|\.xctest|UnwiredMobileFixtures|main\.jsbundle|hermes\.framework/n
  Dir.glob('**/*', File::FNM_DOTMATCH, base: app).each do |path|
    file = "#{app}/#{path}"
    next unless forbidden.match?(path.b) || (File.file?(file) && forbidden.match?(File.binread(file)))

    abort 'Test support or legacy runtime found in Swift archive'
  end
end

if $PROGRAM_NAME == __FILE__
  app, resources, prefix, team = ARGV
  check_swift_contents(app)
  abort 'Missing editor or icon' unless File.size?("#{resources}/Editor.html") && File.size?("#{resources}/Assets.car")
  inventory = JSON.parse(File.read("#{prefix}-inventory.json"))
  main = inventory.fetch('code').first
  abort 'Missing app privacy manifest' unless main.fetch('privacyManifest')
  rights = main.fetch('entitlements')
  mac = inventory.dig('build', 'platform') == 'macos'
  unless mac
    info = JSON.parse(IO.popen(['plutil', '-convert', 'json', '-o', '-', "#{app}/Info.plist"], &:read))
    orientations = info['UISupportedInterfaceOrientations~ipad'] || info['UISupportedInterfaceOrientations']
    required = %w[Portrait PortraitUpsideDown LandscapeLeft LandscapeRight].map { |side| "UIInterfaceOrientation#{side}" }
    abort 'Missing iPad multitasking orientations' unless orientations.is_a?(Array) && (required - orientations).empty?
  end
  identifier = mac ? 'com.apple.application-identifier' : 'application-identifier'
  apns = mac ? 'com.apple.developer.aps-environment' : 'aps-environment'
  abort 'Unexpected signing entitlements' unless rights.is_a?(Hash) &&
    rights[identifier] == "#{team}.dev.unwired.mail" && rights[apns] == 'development' &&
    rights['com.apple.developer.applesignin'] == ['Default'] &&
    (!mac || rights['com.apple.security.app-sandbox'] == true)

  npm = JSON.parse(File.read("#{prefix}-licences.json")).fetch('packages')
  swift = JSON.parse(File.read("#{prefix}-native-licences.json")).fetch('swiftPackages')
  expected = npm.map { |p| "npm:#{p.fetch('name')}@#{p.fetch('version')}" } +
    swift.map { |p| "swift:#{p.fetch('identity')}@#{p['version'] || p.fetch('revision')}" }
  abort 'Incomplete Swift or editor notices' if npm.empty? || swift.empty? ||
    inventory.dig('thirdPartyNotices', 'components') != expected
end
