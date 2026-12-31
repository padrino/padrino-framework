require 'padrino-core/version'
require 'padrino-core/server_names'
require 'securerandom' unless defined?(SecureRandom)

module Padrino
  module Generators
    ##
    # Responsible for generating new Padrino projects based on the specified project components.
    #
    class Project < Thor::Group
      Padrino::Generators.add_generator(:project, self)

      def self.source_root; __dir__; end
      def self.banner; 'padrino-gen project [name] [options]'; end

      include Thor::Actions
      include Padrino::Generators::Actions
      include Padrino::Generators::Runner
      include Padrino::Generators::Components::Actions

      API_HINT = 'Leave out --api to generate a project with views.'.freeze

      desc "Description:\n\n\tpadrino-gen project generates a new Padrino project"

      argument :name, desc: 'The name of your padrino project'

      class_option :app,              desc: 'The application name',                                             aliases: '-n', default: nil,         type: :string
      class_option :bundle,           desc: 'Run bundle install',                                               aliases: '-b', default: false,       type: :boolean
      class_option :root,             desc: 'The root destination',                                             aliases: '-r', default: '.',         type: :string
      class_option :dev,              desc: 'Use padrino from a git checkout',                                                 default: false,       type: :boolean
      class_option :tiny,             desc: 'Generate tiny app skeleton',                                       aliases: '-i', default: false,       type: :boolean
      class_option :lean,             desc: 'Generate lean project without apps',                               aliases: '-l', default: false,       type: :boolean
      class_option :api,              desc: 'Generate minimal project for APIs',                                               default: false,       type: :boolean
      class_option :template,         desc: 'Generate project from template',                                   aliases: '-p', default: nil,         type: :string
      class_option :gem,              desc: 'Generate project as a gem',                                        aliases: '-g', default: false,       type: :boolean
      class_option :migration_format, desc: 'Filename format for migrations (number, timestamp)',                              default: 'number',    type: :string
      class_option :adapter,          desc: 'SQL adapter for ORM (sqlite, mysql, mysql2, trilogy, postgres)', aliases: '-a', default: 'sqlite', type: :string
      class_option :server,           desc: "HTTP server to use (#{Padrino::SERVERS.join(', ')})", default: 'puma', type: :string
      class_option :docker,           desc: 'Generate a Dockerfile and .dockerignore', default: false, type: :boolean
      class_option :ci,               desc: 'Generate a GitHub Actions workflow', default: false, type: :boolean
      class_option :agents,           desc: 'Generate an AGENTS.md for AI coding agents', default: false, type: :boolean

      # Definitions for the available customizable components.
      defines_component_options

      # Show help if no ARGV given.
      require_arguments!

      ##
      # Copies over the Padrino base application app.
      #
      def setup_project
        valid_constant? name
        removed = Padrino.removed_server_message(options[:server]) || Padrino.removed_server_message(options[:script])
        raise Thor::Error, removed if removed
        # In 0.16.0 and 0.16.1 -s meant --server; stop before prompting for a script named after a server.
        if Padrino::SERVERS.include?(options[:script].to_s)
          raise Thor::Error, "-s selects the javascript library (--script); use --server=#{options[:script]} to choose the HTTP server"
        end
        unless Padrino::SERVERS.include?(options[:server].to_s)
          raise Thor::Error, "Unknown server '#{options[:server]}'; use one of #{Padrino::SERVERS.join(', ')}."
        end
        app = options[:app] || 'App'

        @project_name = name.gsub(/\W/, '_').underscore.camelize

        raise Thor::Error, "Constant `#{@project_name}` already exists. Please, use another name" if already_exists?(@project_name)

        @app_name = app.gsub(/\W/, '_').camelize
        # Settle every component choice before writing, so an invalid one leaves no partial project behind.
        refuse_api_components(options, API_HINT) if options.api?
        resolve_component_choices unless options[:template]
        raise Thor::Error, "--docker builds an app's own server; it can't be used with --gem." if options.docker? && options.gem?
        if options[:template] && (options.docker? || options.ci? || options.agents?)
          raise Thor::Error, "--docker, --ci and --agents can't be used with --template; pass them to `project` in the template instead."
        end
        if options.ci? && @_components[:test].to_s == 'none'
          raise Thor::Error, '--ci requires a test framework; pass -t minitest, -t rspec, -t testunit or -t cucumber.'
        end
        self.destination_root = File.join(options[:root], name)
        if options[:template]
          execute_runner(:template, options[:template])
        else
          directory('project/', destination_root)
          empty_directory destination_root('public/images')
          empty_directory destination_root('public/javascripts')
          empty_directory destination_root('public/stylesheets')
          store_component_config('.components')
          unless options[:lean]
            @up_route = true # Only the app this project mounts at /. Apps from `g app` don't get one.
            app_skeleton('app', options[:tiny])
            append_file destination_root('config/apps.rb'), "Padrino.mount('#{@project_name}::#{@app_name}', app_file: Padrino.root('app/app.rb')).to('/')\n"
          end
          template 'templates/Gemfile.tt', destination_root('Gemfile')
          warn_unless_ruby_supports(:server, options[:server])
          template 'templates/Rakefile.tt', destination_root('Rakefile')
          template 'templates/project_bin.tt', destination_root("exe/#{name}")
          File.chmod(0o755, destination_root("exe/#{name}"))
          if options.gem?
            template 'templates/gem/gemspec.tt', destination_root("#{name}.gemspec")
            inject_into_file destination_root('Rakefile'), "require 'bundler/gem_tasks'\n", after: "require 'bundler/setup'\n"
            template 'templates/gem/README.md.tt', destination_root('README.md')
            template 'templates/gem/lib/libname.tt', destination_root("lib/#{name}.rb")
            template 'templates/gem/lib/libname/version.tt', destination_root("lib/#{name}/version.rb")
          else
            empty_directory_with_keep_file destination_root('tmp')
            empty_directory_with_keep_file destination_root('log')
          end
        end
      end

      ##
      # For each component, retrieve a valid choice and then execute the associated generator.
      #
      def setup_components
        return if options[:template]
        self.class.component_types.each do |comp|
          execute_component_setup(comp, @_components[comp])
        end
        store_component_config('.components', force: true)
        store_component_choice(:namespace, @project_name)
        store_component_choice(:migration_format, options[:migration_format])
        store_component_choice(:api, true) if options.api?
        store_component_choice(:adapter, resolve_valid_adapter) if SQL_ADAPTER_ORMS.include?(@_components[:orm])
      end

      ##
      # Generates test files for tiny app skeleton.
      #
      def setup_test_files
        return unless options[:tiny] && !options[:lean] && @_components && @_components[:test].to_s != 'none'

        test_component = @_components[:test].to_s
        test_component = 'rspec' if test_component == 'cucumber'
        uppercase_test_component = test_component.upcase
        controller_template_name = "#{uppercase_test_component}_CONTROLLER_TEST"
        helper_template_name     = "#{uppercase_test_component}_HELPER_TEST"
        return unless singleton_class.const_defined?(controller_template_name) && singleton_class.const_defined?(helper_template_name)

        controller_content = instance_eval(controller_template_name).gsub(/!PATH!/, 'Controller').gsub(/!NAME!/, '').gsub(/!EXPANDED_PATH!/, '/')
        helper_name        = "#{@project_name}::#{@app_name}::#{DEFAULT_HELPER_NAME}"
        helper_content     = instance_eval(helper_template_name).gsub(/!NAME!/, helper_name).gsub(/!CONSTANT_NAME!/, helper_name)

        proc { |*args| args.map { |str| str.gsub!(/!PATH!/, recognize_path) } }.call(controller_content, helper_content)

        directory_name = test_component == 'rspec' ? 'spec' : 'test'
        base_path      = File.join(directory_name, 'app')
        create_file destination_root("#{base_path}/controllers/controllers_#{directory_name}.rb"), controller_content, skip: true
        create_file destination_root("#{base_path}/helpers/helpers_#{directory_name}.rb"),         helper_content,     skip: true
      end

      ##
      # Generates Dockerfile and .dockerignore when requested.
      #
      def setup_docker_files
        return if options[:template] || !options.docker?

        template 'templates/Dockerfile.tt', destination_root('Dockerfile'), skip: true
        template 'templates/dockerignore.tt', destination_root('.dockerignore'), skip: true
      end

      ##
      # Generates a GitHub Actions workflow when requested.
      #
      def setup_ci_files
        return if options[:template] || !options.ci?

        template 'templates/ci.yml.tt', destination_root('.github/workflows/ci.yml'), skip: true
        return unless database_service_setup

        say 'Add a database service to .github/workflows/ci.yml before running it; a comment there says what the tests need.', :yellow
      end

      ##
      # Generates AGENTS.md when requested.
      #
      def setup_agents_file
        return if options[:template] || !options.agents?

        template 'templates/AGENTS.md.tt', destination_root('AGENTS.md'), skip: true
      end

      ##
      # Bundle all required components using bundler and Gemfile.
      #
      def bundle_dependencies
        run_bundler if options[:bundle]
      end

      ##
      # Finish message.
      #
      def finish_message
        say
        say '=' * 65, :green
        say "#{name} is ready for development!", :green
        say '=' * 65, :green
        say "$ cd #{options[:root]}/#{name}"
        say '$ bundle install && bundle binstubs --all' unless options[:bundle]
        say '=' * 65, :green
        say
      end

      ##
      # Returns the git author name config or a fill-in value.
      #
      def git_author_name
        git_author_name = `git config user.name`.chomp rescue ''
        git_author_name.empty? ? 'TODO: Write your name' : git_author_name
      end

      ##
      # Returns the git author email config or a fill-in value.
      #
      def git_author_email
        git_author_email = `git config user.email`.chomp rescue ''
        git_author_email.empty? ? 'TODO: Write your email address' : git_author_email
      end

      private

      ##
      # Resolves each component choice, and the SQL adapter when the ORM needs one, prompting for invalid ones.
      #
      def resolve_component_choices
        @_components = options.class.new(options.slice(*self.class.component_types))
        self.class.component_types.each do |comp|
          @_components[comp] = resolve_valid_choice(comp)
        end
        # Check again, as a renderer typed at the prompt skips the check on the options.
        refuse_api_components(@_components, API_HINT) if options.api?
        resolve_valid_adapter if SQL_ADAPTER_ORMS.include?(@_components[:orm])
      end

      # The helpers below fill in the Dockerfile, ci.yml and AGENTS.md templates.

      def sql_adapter
        resolve_valid_adapter.to_s if SQL_ADAPTER_ORMS.include?(@_components[:orm].to_s)
      end

      def docker_build_packages
        packages = %w[build-essential libyaml-dev pkg-config]
        case sql_adapter
        when 'postgres'        then packages << 'libpq-dev'
        when 'mysql', 'mysql2' then packages << 'default-libmysqlclient-dev'
        when 'trilogy'         then packages.concat(%w[libssl-dev zlib1g-dev])
        end
        packages
      end

      def docker_runtime_packages
        case sql_adapter
        when 'postgres'        then %w[libpq5]
        when 'mysql', 'mysql2' then %w[libmariadb3]
        else []
        end
      end

      def docker_writable_folders
        sql_adapter == 'sqlite' ? 'log tmp db storage' : 'log tmp'
      end

      # The project's name in the form Docker takes: lowercase letters and digits, joined by dashes.
      def docker_tag
        tag = name.downcase.scan(/[a-z0-9]+/).join('-')
        tag.empty? ? 'app' : tag
      end

      def precompile_assets?
        @_components[:script].to_s == 'vite' || %w[tailwind sass scss].include?(@_components[:stylesheet].to_s)
      end

      def migrate_command
        { 'sequel' => 'bundle exec rake sq:migrate', 'activerecord' => 'bundle exec rake ar:migrate' }[@_components[:orm].to_s]
      end

      # Migrates the database, and creates it first when it isn't a file.
      def database_setup_command
        sql_adapter == 'sqlite' ? migrate_command : migrate_command.sub(/(\w+):migrate/, '\\1:create \\1:migrate')
      end

      # What the tests need from a database that isn't a file in the project (comment lines), or nil.
      def database_service_setup
        return ['Then set MONGO_URI to point at it.'] if @_components[:orm].to_s == 'mongoid'
        return if sql_adapter.nil? || sql_adapter == 'sqlite'

        entry = "In config/database.rb, give the test entry the service's user and password, and 127.0.0.1 as its host (no socket)."
        entry = "Then add its address to `env:` above: DATABASE_URL: #{database_url('127.0.0.1')}" if @_components[:orm].to_s == 'activerecord'
        [entry,
         "Then create and migrate the database: #{database_setup_command}"]
      end

      def docker_database_host
        return 'Add `-e MONGO_URI=mongodb://HOST:27017/DATABASE` to the run command.' if @_components[:orm].to_s == 'mongoid'

        "Give the address of your database to every container:\n#   -e DATABASE_URL=\"#{database_url('HOST')}\""
      end

      def database_url(host)
        scheme = { 'mysql' => 'mysql2' }.fetch(sql_adapter, sql_adapter)
        "#{scheme}://USER:PASSWORD@#{host}/DATABASE"
      end

      def test_commands
        case @_components[:test].to_s
        when 'none'     then []
        when 'rspec'    then ['bundle exec rake spec']
        when 'cucumber' then ['bundle exec rake spec', 'bundle exec cucumber']
        else ['bundle exec rake test']
        end
      end

      def test_folders
        { 'rspec' => '`spec/`', 'cucumber' => '`spec/` and `features/`' }.fetch(@_components[:test].to_s, '`test/`')
      end

      def component_summary
        orm = @_components[:orm].to_s
        summary = orm == 'none' ? [] : ["orm: #{[orm, sql_adapter && "(#{sql_adapter})"].compact.join(' ')}"]
        %i[renderer stylesheet script test mock].each do |type|
          choice = @_components[type].to_s
          summary << "#{type}: #{choice}" unless choice.empty? || choice == 'none'
        end
        summary.join(', ')
      end
    end
  end
end
