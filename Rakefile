# On master, or on a maintenance branch such as 0.16-stable: rake bump[X.Y.Z], then rake publish

require 'English'
require 'fileutils'
require 'rake'
require File.expand_path('padrino-core/lib/padrino-core/version.rb', __dir__)

load File.expand_path('padrino/subgems.rb', __dir__)
GEM_PATHS = PADRINO_GEMS.keys
ROOT = __dir__

def sh_rake(command)
  sh "#{Gem.ruby} -S rake #{command}", verbose: true
end

# Releases are cut from master, or from an X.Y-stable branch for X.Y.Z maintenance releases.
def release_branch
  branch = `git rev-parse --abbrev-ref HEAD`.strip
  return branch if branch == 'master' || branch =~ /\A\d+\.\d+-stable\z/
  raise "Release from master or an X.Y-stable branch, not #{branch}"
end

# Every file in changes/ but its README (and dot files such as .DS_Store) is a changelog entry, whatever its
# name, so a misnamed one is caught.
def changelog_entry_files
  dir = File.join(ROOT, 'changes')
  return [] unless File.directory?(dir)

  Dir.children(dir).reject { |name| name == 'README.md' || name.start_with?('.') }.map { |name| File.join(dir, name) }
end

def say(text, color = :magenta)
  n = { bold: 1, red: 31, green: 32, yellow: 33, blue: 34, magenta: 35 }.fetch(color, 0)
  puts format("\e[%dm%s\e[0m", n, text)
end

desc "Run 'install' for all projects"
task :install do
  GEM_PATHS.each do |dir|
    Dir.chdir(dir) { sh_rake(:install) }
  end
end

desc 'Clean pkg and other stuff'
task :clean do
  GEM_PATHS.each do |g|
    %w[tmp pkg coverage].each { |dir| sh(format('rm -rf %s', File.join(g, dir))) }
  end
end

desc 'Clean pkg and other stuff'
task :uninstall do
  GEM_PATHS.each do |gem|
    system("gem uninstall #{gem} --force -I -x 2>/dev/null")
  end
end

desc 'Displays the current version'
task :version do
  say "Current version: #{Padrino.version}"
end

desc 'Bumps the version number based on given version'
task :bump, [:version] do |_t, args|
  raise 'Please specify version=x.x.x !' unless args.version
  raise "#{args.version} is not a version like 1.2.3 or 1.2.3.rc1" unless args.version =~ /\A\d+\.\d+\.\d+(\.[a-z0-9]+)?\z/
  branch = release_branch
  series = branch[/\A(\d+\.\d+)-stable\z/, 1]
  raise "#{branch} releases #{series}.x versions, not #{args.version}" if series && !args.version.start_with?("#{series}.")
  # A submodule left at another branch's commit shows up here too.
  raise 'Commit or stash local changes, and run git submodule update --init, before bumping' unless system('git diff --quiet && git diff --cached --quiet')
  raise 'changes/ still has changelog entries: run rake changes and commit CHANGES.rdoc first' unless changelog_entry_files.empty?
  say "Updating Padrino to version #{args.version}"
  version_paths = %w[padrino-core/lib/padrino-core/version.rb padrino-performance/lib/padrino-performance/version.rb]
  version_paths.each do |path|
    version_path = File.join(__dir__, path)
    version_text = File.read(version_path).sub(/VERSION = '[a-z0-9.]+'/, "VERSION = '#{args.version}'")
    File.open(version_path, 'w') { |f| f.write version_text }
  end
  sh(format('git commit -m "Bumped version to %s" -- %s', args.version, version_paths.join(' ')))
end

desc 'Moves the changelog entries in changes/ to the top of the Unreleased section of CHANGES.rdoc'
task :changes do
  files = changelog_entry_files.sort_by { |f| -File.basename(f).to_i }
  next say('No changelog entries in changes/') if files.empty?

  entries = files.flat_map do |file|
    raise "#{file}: name the file after the pull request, like changes/1234.rdoc" unless File.basename(file) =~ /\A\d+\.rdoc\z/

    lines = File.readlines(file, chomp: true, encoding: 'UTF-8').reject { |line| line.strip.empty? }
    bad = lines.grep_v(/\A- (NEW|FIX|SEC|REMOVE|WARN) #\d+ \S[^\r\x00]*\z/)
    raise "#{file}: write each entry as '- FIX #1234 What changed (@handle)', not #{bad.first.inspect}" unless bad.empty?
    raise "#{file} has no changelog entry" if lines.empty?

    lines
  end
  changes = File.join(__dir__, 'CHANGES.rdoc')
  text = File.read(changes, encoding: 'UTF-8')
  header = "\n== Unreleased\n\n"
  # CHANGES.rdoc is "= CHANGES", then an optional "== Unreleased" section, then one "== X.Y.Z" section per release.
  # Any other heading (a misspelt or misplaced Unreleased) stops here instead of getting a second Unreleased heading.
  raise 'CHANGES.rdoc must start with "= CHANGES" and a blank line' unless text.start_with?("= CHANGES\n\n")

  headings = text.lines.drop(1).select { |line| line.start_with?('=') }
  unreleased = headings.first == "== Unreleased\n"
  odd = headings.drop(unreleased ? 1 : 0).grep_v(/\A== \d+\.\d+\.\d+/)
  raise 'CHANGES.rdoc: "== Unreleased" can only be the first heading, once' if odd.include?("== Unreleased\n")
  raise "CHANGES.rdoc: #{odd.first.delete_suffix("\n").dump} isn't \"== Unreleased\" or a release heading like \"== 1.2.3\"" unless odd.empty?
  raise 'CHANGES.rdoc: put a blank line after "== Unreleased"' if unreleased && !text.include?(header)

  text = text.sub("= CHANGES\n\n", "= CHANGES\n#{header}") unless unreleased
  at = text.index(header) + header.size
  # A blank line before the next section's heading when Unreleased had no entries yet.
  text.insert(at, "#{entries.join("\n")}\n#{"\n" if text[at, 3] == '== '}")
  File.write(changes, text)
  FileUtils.rm(files)
  say "Moved the changelog entries from #{files.size} file(s) in changes/ to CHANGES.rdoc"
end

desc 'Executes a fresh install removing all padrino version and then reinstall all gems'
task fresh: %i[uninstall install clean]

desc 'Pulls latest commits and updates submodules'
task :pull do
  say 'Pulling latest commits'
  branch = release_branch
  sh "git pull --ff-only origin #{branch}"
  say 'Updating submodules'
  sh 'git submodule sync'
  sh 'git submodule update --init'
  # A maintenance release ships the static files its branch pins.
  sh 'git submodule foreach git pull origin master' if branch == 'master'
  sh 'ls padrino-gen/lib/padrino-gen/generators/templates/static/README.rdoc'
end

desc 'Pushes repository to GitHub'
task push: :pull do
  raise 'Commit or stash local changes before releasing' unless system('git diff --quiet && git diff --cached --quiet')
  raise 'changes/ has changelog entries the release would miss: run rake changes, commit, and bump again' unless changelog_entry_files.empty?
  committed = File.read(File.join(__dir__, 'padrino-core/lib/padrino-core/version.rb'))[/VERSION = '([^']+)'/, 1]
  branch = release_branch
  raise "#{branch} has version #{committed}, not #{Padrino.version}; run rake bump on #{branch}" unless committed == Padrino.version
  remote_tag = `git ls-remote --tags origin refs/tags/#{Padrino.version}`
  raise 'Could not list the tags on origin' unless $CHILD_STATUS.success?
  if remote_tag.empty?
    say 'Pushing to github...'
    sh "git tag #{Padrino.version}"
    sh "git push origin #{branch}"
    sh "git push origin #{Padrino.version}"
  else
    # A publish that failed after tagging (say, rubygems rejected the API key) resumes from here.
    tagged = remote_tag.split.first
    local = `git rev-parse -q --verify refs/tags/#{Padrino.version}`.strip
    raise "Tag #{Padrino.version} on origin (#{tagged[0, 8]}) differs from the local tag (#{local[0, 8]})" unless local.empty? || local == tagged
    # The gems are built from the working tree, so it must be the tagged commit, and Bundler needs the tag locally.
    sh "git fetch origin refs/tags/#{Padrino.version}:refs/tags/#{Padrino.version}" if local.empty?
    head = `git rev-parse HEAD`.strip
    tagged_commit = `git rev-parse -q --verify refs/tags/#{Padrino.version}^{commit}`.strip
    unless tagged_commit == head
      raise "Tag #{Padrino.version} (#{tagged_commit[0, 8]}) is not HEAD (#{head[0, 8]}) of #{branch}; " \
            'release the missing gems from a checkout of the tag'
    end
    say "Tag #{Padrino.version} is already on origin; resuming the release"
    sh "git push origin #{branch}"
  end
end

desc 'Release all padrino gems'
task publish: :push do
  say 'Pushing to rubygems...'
  GEM_PATHS.each do |dir|
    Dir.chdir(dir) { sh_rake('release') }
  end
  Rake::Task['clean'].invoke
end
task release: :publish

desc 'Run tests for all padrino stack gems'
task :test do
  GEM_PATHS.each do |g|
    # Hardcode the 'cd' into the command and do not use Dir.chdir because this causes random tests to fail
    sh "cd #{File.join(ROOT, g)} && #{Gem.ruby} -S rake test"
  end
end

GEM_PATHS.each do |element|
  desc "Run tests for #{element} component"
  task element.to_s do
    sh "cd #{element} && #{Gem.ruby} -S rake test"
  end
end

desc 'Generate documentation for the Padrino framework'
task :doc do
  require 'yard'
  YARD::CLI::Yardoc.new.run
end

desc 'Run tests for all padrino stack gems'
task default: :test

desc 'Generate a real project for one smoke combination and check it works (SMOKE_KEEP=1 keeps it)'
task :smoke, [:name] do |_t, args|
  require_relative 'smoke/lib/smoke'
  Smoke::Runner.run(args.name.to_s)
end

namespace :smoke do
  desc 'List the smoke combinations'
  task :list do
    require_relative 'smoke/lib/smoke'
    puts Smoke::Combination.load.map(&:name)
  end

  desc 'Print the smoke combinations as a JSON matrix for GitHub Actions'
  task :matrix do
    require 'json'
    require_relative 'smoke/lib/smoke'
    puts JSON.generate(Smoke::Combination.load.map { |c| { name: c.name, ruby: c.ruby, vite: c.vite?, no_db_clients: c.no_db_clients? } })
  end

  desc 'Run the smoke runner unit tests'
  task :test do
    sh "#{Gem.ruby} -Ismoke/lib -Ismoke/test -e 'Dir[\"smoke/test/test_*.rb\"].each { |f| require File.expand_path(f) }'"
  end
end
