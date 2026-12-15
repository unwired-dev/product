require 'xcodeproj'

project = Xcodeproj::Project.open(ARGV.shift)
target = project.targets.fetch(0)
abort 'Expected a benchmark app' unless %w[UnwiredMail UnwiredMobile].include?(target.name)
if target.name == 'UnwiredMail'
  target.build_configurations.each do |config|
    settings = config.build_settings
    abort 'Generate registration-performance first' unless settings['UNWIRED_MOCK_SCENARIO'] == 'registration-performance'
    settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'dev.unwired.mock.performance'
    settings.delete('CODE_SIGN_ENTITLEMENTS')
  end
end
target.add_file_references([project.main_group.new_file(File.expand_path('DeviceProbe.m', __dir__))])
file = project.path.join('project.pbxproj')
original = file.binread
begin
  project.save
  exit(system(*ARGV))
ensure
  file.binwrite(original)
end
