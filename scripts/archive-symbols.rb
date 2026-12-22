# Xcode embeds a static framework as an empty library beside its resources and
# links its code, with the symbols, into the app. That library has no dSYM, so
# create one from it. Every other framework must bring its own symbols (#4485).
require 'open3'

def run(*command)
  output, status = Open3.capture2e('xcrun', *command)
  abort "Could not read framework symbols: #{output}" unless status.success?
  output
end

def uuids(file)
  run('dwarfdump', '--uuid', file).scan(/^UUID: (\S+) \((\S+)\)/)
end

app, symbols = ARGV
Dir.glob('{,Contents/}Frameworks/*.framework', base: app).each do |framework|
  name = File.basename(framework)
  binary = "#{app}/#{framework}/#{File.basename(name, '.framework')}"
  dsym = "#{symbols}/#{name}.dSYM"
  unless File.exist?(dsym)
    code = run('otool', '-arch', 'all', '-l', binary).scan(/sectname __text\n.*\n.*\n +size (0x\h+)/).flatten
    abort "Missing symbols for #{name}" unless code.any? && code.all? { |size| size.hex.zero? }
    run('dsymutil', binary, '-o', dsym)
  end
  shipped = uuids(binary)
  abort "Mismatched symbols for #{name}" unless shipped.any? && (shipped - uuids(dsym)).empty?
end
