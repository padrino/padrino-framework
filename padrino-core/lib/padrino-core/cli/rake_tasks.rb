# Model paths that :skeleton left out, loaded by a later :environment in the same run
# (e.g. `rake ar:migrate db:seed`).
# ceiling: they load after config/apps.rb and the after_load hooks, so a hook that walks the models
# doesn't see them in that case; loading them before the hooks would mean re-running Padrino.load!.
skipped_model_paths = []
skipped_app_model_paths = []

# Loads the Padrino applications mounted within the project.
# Setting up the required environment for Padrino.
task :environment do
  require File.expand_path('config/boot.rb', Rake.application.original_dir)
  unless skipped_model_paths.empty? && skipped_app_model_paths.empty?
    Padrino.dependency_paths.concat(skipped_model_paths)
    deferred = skipped_model_paths + skipped_app_model_paths
    skipped_model_paths.clear
    skipped_app_model_paths.clear
    Padrino.require_dependencies(*deferred)
  end

  Padrino.mounted_apps.each(&:setup_application!)
end

task :skeleton do
  PADRINO_ROOT ||= Rake.application.original_dir
  require 'padrino-core'
  root_prefix = Padrino.root.end_with?('/') ? Padrino.root : "#{Padrino.root}/"
  project_models, remaining = Padrino.dependency_paths.partition do |path|
    rel = path.to_s.delete_prefix(root_prefix)
    rel.start_with?('models/') || rel.include?('/models/')
  end
  skipped_model_paths.concat(project_models)
  Padrino.dependency_paths.replace(remaining)
  previous = Thread.current.thread_variable_get(:padrino_skeleton_models)
  Thread.current.thread_variable_set(:padrino_skeleton_models, skipped_app_model_paths)
  begin
    require File.expand_path('config/boot.rb', Rake.application.original_dir)
  ensure
    Thread.current.thread_variable_set(:padrino_skeleton_models, previous)
  end
end

desc 'Generate a secret key'
task :secret do
  shell.say SecureRandom.hex(32)
end

def list_app_routes(app, args)
  app_routes = app.named_routes
  app_routes.select! { |r| r.identifier.to_s =~ /#{args.query}/ } if args.query && !args.query.empty?
  app_routes.map! { |r| [r.verb, r.name, r.path] }
  return if app_routes.empty?
  shell.say "\nApplication: #{app.app_class}", :yellow
  app_routes.unshift(%w[REQUEST URL PATH])
  max_col1 = app_routes.max { |a, b| a[0].size <=> b[0].size }[0].size
  max_col2 = app_routes.max { |a, b| a[1].size <=> b[1].size }[1].size
  app_routes.each_with_index do |row, i|
    message = [row[1].ljust(max_col2 + 2), row[0].center(max_col1 + 2), row[2]]
    shell.say("    #{message.join(' ')}", i.zero? ? :bold : nil)
  end
end

def env_migration_version
  version = ENV['MIGRATION_VERSION']
  # Padrino 1.0 no longer reads VERSION: refuse to migrate to the latest version when it names a target.
  if version.nil? && ENV['VERSION'] && Integer(ENV['VERSION'], 10, exception: false)
    raise "Padrino no longer reads the migration version from VERSION since 1.0. Use MIGRATION_VERSION=#{ENV['VERSION']} instead."
  end
  version ? Integer(version, 10) : nil
rescue ArgumentError
  warn "Environment variable MIGRATION_VERSION=#{version} should be non-existant or Integer"
  nil
end

desc 'Displays a listing of the named routes within a project, optionally only those matched by [query]'
task :routes, [:query] => :environment do |_t, args|
  Padrino.mounted_apps.each do |app|
    list_app_routes(app, args)
  end
end

desc 'Displays a listing of the named routes a given app [app]'
namespace :routes do
  task :app, [:app] => :environment do |_t, args|
    app = Padrino.mounted_apps.find { |app| app.app_class == args.app }
    list_app_routes(app, args) if app
  end
end

Dir['{lib/tasks/**,tasks/**,test,spec}/*.rake'].each do |file|
  load(File.expand_path(file))
rescue LoadError => e
  warn "#{file}: #{e.message}"
end
