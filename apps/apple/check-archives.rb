require 'tmpdir'

# Run after create-project.rb, under the native build lock.
Dir.chdir(__dir__)
Dir.mktmpdir('pilot-archives') do |dir|
  { 'UnwiredMobile' => 'generic/platform=iOS', 'UnwiredMac' => 'generic/platform=macOS' }.each do |scheme, destination|
    archive = "#{dir}/#{scheme}.xcarchive"
    system('xcodebuild', '-quiet', '-project', 'UnwiredMail.xcodeproj', '-scheme', scheme,
           '-configuration', 'Release', '-destination', destination, '-archivePath', archive,
           '-derivedDataPath', "#{dir}/DerivedData", '-onlyUsePackageVersionsFromResolvedFile',
           'CODE_SIGNING_ALLOWED=NO', 'archive', exception: true)

    app = "#{archive}/Products/Applications/#{scheme}.app"
    binary = scheme == 'UnwiredMac' ? "Contents/MacOS/#{scheme}" : scheme
    abort "Missing #{scheme} executable" unless File.size?("#{app}/#{binary}")

    # Catch linked code, copied fixtures (even renamed) and test bundles.
    forbidden = /MailScenarios|ArchiveTranscript|archive-v1\.json|pilot-archive-v1|\.xctest/n
    Dir.glob('**/*', File::FNM_DOTMATCH, base: app).each do |path|
      file = "#{app}/#{path}"
      next unless forbidden.match?(path.b) || (File.file?(file) && forbidden.match?(File.binread(file)))

      abort "Test support found in #{scheme}: #{path}"
    end
    puts "#{scheme} Release archive excludes MailScenarios and the Archive fixture"
  end
end
