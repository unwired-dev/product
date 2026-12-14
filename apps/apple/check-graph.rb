require 'json'
require 'open3'
require 'xcodeproj'

Dir.chdir(__dir__)
graph = JSON.parse(File.read('imports.json'))
hosts = %w[UnwiredMobile UnwiredMac]

def check(label, actual, expected)
  return if actual.sort == expected.sort

  abort "#{label}: expected #{expected.inspect}, found #{actual.inspect}"
end

def manifest(folder)
  json, status = Open3.capture2('swift', 'package', 'dump-package', chdir: "../../native/#{folder}")
  abort "Cannot read #{folder}" unless status.success?
  JSON.parse(json)
end

client = manifest('mail-client')
libraries = client.fetch('targets').reject { |target| target.fetch('type') == 'test' }
check('Client targets', libraries.map { |t| t.fetch('name') }, graph.keys - hosts - ['PrivateInbox'])
check('Client packages', client.fetch('dependencies').map { |d| d.fetch('fileSystem').first.fetch('path') },
      [File.realpath('../../native/private-inbox')])
products = client.fetch('products')
check('Client products', products.map { |p| p.fetch('name') }, graph.fetch('UnwiredMobile') + ['MailScenarios'])
products.each { |p| check(p.fetch('name'), p.fetch('targets'), [p.fetch('name')]) }
libraries.each do |target|
  name = target.fetch('name')
  dependencies = target.fetch('dependencies').map { |dependency| dependency.values.first.first }
  check("#{name} dependencies", dependencies, graph.fetch(name))
end

vault = manifest('private-inbox')
check('PrivateInbox local dependencies', vault.fetch('dependencies').select { |d| d.key?('fileSystem') }, [])

project = Xcodeproj::Project.open('UnwiredMail.xcodeproj')
check('App targets', project.targets.map(&:name), hosts)
project.targets.each do |target|
  allowed = graph.fetch(target.name)
  check("#{target.name} dependencies", target.package_product_dependencies.map(&:product_name), allowed)
  links = target.frameworks_build_phase.files.map { |file| file.product_ref&.product_name }.compact
  check("#{target.name} linked products", links, allowed)
  folder = target.name == 'UnwiredMobile' ? 'iOS' : 'macOS'
  expected = Dir["{Shared,#{folder}}/**/*.swift"].map { |file| File.realpath(file) }
  sources = target.source_build_phase.files_references.map { |file| file.real_path.realpath.to_s }
  check("#{target.name} source membership", sources, expected)
end
