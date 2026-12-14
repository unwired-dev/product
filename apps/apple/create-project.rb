require 'fileutils'
require 'xcodeproj'

Dir.chdir(__dir__)
project = Xcodeproj::Project.new('UnwiredMail.xcodeproj')
package = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
package.relative_path = '../../native/mail-client'
project.root_object.package_references << package

shared = project.main_group.new_group('Shared', 'Shared')
bootstrap = Dir['Shared/**/*.swift'].map { |file| shared.new_file(file.delete_prefix('Shared/')) }
[
  ['UnwiredMobile', :ios, 'iOS', 'dev.unwired.pilot.mobile'],
  ['UnwiredMac', :osx, 'macOS', 'dev.unwired.pilot.mac'],
].each do |name, platform, folder, identifier|
  target = project.new_target(:application, name, platform, '27.0')
  group = project.main_group.new_group(folder, folder)
  sources = Dir["#{folder}/**/*.swift"].map { |file| group.new_file(file.delete_prefix("#{folder}/")) }
  target.add_file_references(bootstrap + sources)

  %w[MailDomain MailEngine AppleAdapters MailPresentation].each do |name|
    product = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
    product.package = package
    product.product_name = name
    target.package_product_dependencies << product
    target.frameworks_build_phase.add_file_reference(nil).product_ref = product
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
      'SWIFT_APPROACHABLE_CONCURRENCY' => 'YES'
    )
    if platform == :ios
      settings['TARGETED_DEVICE_FAMILY'] = '1,2'
      settings['SUPPORTS_MACCATALYST'] = 'NO'
      settings['INFOPLIST_KEY_UIApplicationSceneManifest_Generation'] = 'YES'
      settings['INFOPLIST_KEY_UILaunchScreen_Generation'] = 'YES'
    else
      settings['ENABLE_APP_SANDBOX'] = 'YES'
    end
  end
end
project.save

# Use the vault's dependency pins for both SwiftPM and Xcode.
pins = "#{project.path}/project.xcworkspace/xcshareddata/swiftpm"
FileUtils.mkdir_p(pins)
FileUtils.cp('../../native/private-inbox/Package.resolved', pins)
FileUtils.cp('../../native/private-inbox/Package.resolved', '../../native/mail-client/')
