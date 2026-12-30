require 'pathname'

module Padrino
  module Generators
    # Raised when an application does not have a resolved root path.
    class AppRootNotFound < RuntimeError; end

    ##
    # Default helper name for use in tiny app skeleton generator.
    #
    DEFAULT_HELPER_NAME = 'Helper'.freeze

    ##
    # The SQL adapters for --adapter, and the ORM components that set up their database with one.
    #
    SQL_ADAPTERS = %w[mysql mysql2 trilogy postgres sqlite].freeze
    SQL_ADAPTER_ORMS = %w[activerecord sequel].freeze
    # SQL adapters that were removed from Padrino, with what to use instead.
    REMOVED_SQL_ADAPTERS = { 'mysql-gem' => 'mysql2 or trilogy' }.freeze

    ##
    # The component types an --api project doesn't take: a renderer renders views, which it doesn't have.
    # Script and stylesheet components only add assets and middleware, so it can take those.
    #
    REFUSED_API_COMPONENTS = %i[renderer].freeze

    ##
    # What to do when a generator refuses a project it takes for an --api one.
    #
    NOT_API_HINT = "If this project isn't an --api project, set `:api: false` in its .components.".freeze

    ##
    # Components that were removed from Padrino, by type, with what to use instead.
    #
    REMOVED_COMPONENTS = {
      orm: { 'dynamoid' => 'activerecord or sequel', 'minirecord' => 'activerecord or sequel' },
      script: {
        'dojo' => 'ujs (no dependencies), htmx or jquery',
        'mootools' => 'ujs (no dependencies), htmx or jquery',
        'prototype' => 'ujs (no dependencies), htmx or jquery'
      },
      stylesheet: { 'less' => 'sass, scss or tailwind' },
      test: { 'bacon' => 'minitest or rspec', 'shoulda' => 'minitest or testunit' }
    }.freeze

    ##
    # Choices whose generated gem requirement needs a newer Ruby than Padrino's own floor, by type, with
    # the gem and the Ruby it needs. The requirements are in templates/Gemfile.tt (falcon) and
    # components/stylesheets/tailwind.rb (tailwindcss-ruby).
    #
    MINIMUM_RUBY = {
      server: { 'falcon' => %w[falcon 3.0] },
      stylesheet: { 'tailwind' => %w[tailwindcss-ruby 3.0] }
    }.freeze

    ##
    # Common actions needed to support project and component generation.
    #
    module Actions
      def self.included(base)
        base.extend(ClassMethods)
      end

      ##
      # Avoids editing destination file if it does not exist.
      #
      def inject_into_file(destination, *args, &block)
        destination_path = Pathname.new(destination).absolute? ? destination : destination_root(destination)
        return unless File.exist?(destination_path)
        super
      end

      ##
      # Performs the necessary generator for a given component choice.
      #
      # @param [Symbol] component
      #   The type of component module.
      # @param [String] choice
      #   The name of the component module choice.
      #
      # @example
      #   execute_component_setup(:mock, 'rr')
      #
      def execute_component_setup(component, choice)
        return say_status(:skipping, "#{component} component...") if choice.to_s == 'none'
        say_status(:applying, "#{choice} (#{component})...")
        warn_unless_ruby_supports(component, choice)
        apply_component_for(choice, component)
        send("setup_#{component}") if respond_to?("setup_#{component}")
      end

      ##
      # Warns when the choice's gem needs a newer Ruby than the one running the generator, as
      # bundle install will then fail. The project is still generated.
      #
      # @example
      #   warn_unless_ruby_supports(:server, 'falcon')
      #
      def warn_unless_ruby_supports(type, choice)
        gem, minimum = MINIMUM_RUBY.dig(type.to_sym, choice.to_s)
        return unless gem && Gem::Version.new(running_ruby_version) < Gem::Version.new(minimum)

        say "The #{choice} #{type} uses the #{gem} gem, which needs Ruby #{minimum} or later; " \
            "bundle install will fail on Ruby #{running_ruby_version}.", :yellow
      end

      ##
      # The version of the Ruby running the generator.
      #
      def running_ruby_version
        RUBY_VERSION
      end

      ##
      # Returns the related module for a given component and option.
      #
      # @param [String] choice
      #   The name of the component module.
      # @param [Symbol] component
      #   The type of the component module.
      #
      # @example
      #   apply_component_for('rr', :mock)
      #
      def apply_component_for(choice, component)
        # I need to override Thor#apply because for unknown reason verbose: false break tasks.
        path = File.expand_path(__dir__ + "/components/#{component.to_s.pluralize}/#{choice}.rb")
        unless File.exist?(path)
          # An existing project's .components can name a component that has since been removed.
          available = Dir["#{__dir__}/components/#{component.to_s.pluralize}/*.rb"].map { |lib| File.basename(lib, '.rb') }.sort
          if choice.to_s.empty?
            say "The project's .components sets no #{component} component (available: #{available.join(', ')})."
          elsif (removed = removed_component_message(component, choice))
            say removed
          else
            say "The #{choice} #{component} component is no longer available in Padrino (available: #{available.join(', ')})."
          end
          exit 1
        end
        say_status :apply, "#{component.to_s.pluralize}/#{choice}"
        shell.padding += 1
        instance_eval(File.read(path, encoding: 'UTF-8'))
        shell.padding -= 1
      end

      ##
      # Includes the component module for the given component and choice.
      # It determines the choice using .components file.
      #
      # @param [Symbol] component
      #   The type of component module.
      # @param [String] choice
      #   The name of the component module.
      #
      # @example
      #   include_component_module_for(:mock)
      #   include_component_module_for(:mock, 'rr')
      #
      def include_component_module_for(component, choice = nil)
        choice ||= fetch_component_choice(component)
        return false if choice.to_s == 'none'
        apply_component_for(choice, component)
      end

      ##
      # Returns the component choice stored within the .component file of an application.
      #
      # @param [Symbol] component
      #   The type of component module.
      #
      # @return [String] Name of the component module.
      #
      # @example
      #   fetch_component_choice(:mock)
      #
      def fetch_component_choice(component)
        retrieve_component_config(destination_root('.components'))[component]
      end

      ##
      # Returns the choice this run applies for a component, which .components only records once it is
      # applied, otherwise the stored one (also when this run declined to switch it).
      #
      # @param [Symbol] component
      #   The type of component module.
      #
      # @return [String] Name of the component module.
      #
      def applied_component_choice(component)
        chosen = @_components && @_components[component].to_s
        chosen.nil? || chosen.empty? ? fetch_component_choice(component).to_s : chosen
      end

      ##
      # Returns the template engine that layout snippets should be printed for.
      #
      # @return [String] 'haml', 'slim', or 'erb' for any other renderer.
      #
      def layout_renderer
        renderer = applied_component_choice(:renderer)
        %w[haml slim].include?(renderer) ? renderer : 'erb'
      end

      ##
      # Set the component choice in the .component file of the application.
      #
      # @param [Symbol] key
      #   The type of component module.
      # @param [Symbol] value
      #   The name of the component module.
      #
      # @return [Symbol] The name of the component module.
      #
      # @example
      #   store_component_choice(:renderer, :haml)
      #
      def store_component_choice(key, value)
        path        = destination_root('.components')
        config      = retrieve_component_config(path)
        config[key] = value
        create_file(path, force: true) { config.to_yaml }
        value
      end

      ##
      # Loads the component config back into a hash.
      #
      # @param [String] target
      #   Path to component config file.
      #
      # @return [Hash] Loaded YAML file.
      #
      # @example
      #   retrieve_component_config(...)
      #   # => { mock: 'rr', test: 'rspec', ... }
      #
      def retrieve_component_config(target)
        YAML.load_file(target)
      end

      ##
      # Prompts the user if necessary until a valid choice is returned for the component.
      # A removed component passed as an option stops the generator with a Thor::Error naming what to use
      # instead; one typed at the prompt gets that message and the prompt again.
      #
      # @param [Symbol] component
      #   The type of component module.
      #
      # @return [String] Name of component if valid, otherwise ask for valid choice.
      #
      # @example
      #   resolve_valid_choice(:mock)
      #
      def resolve_valid_choice(component)
        choices = self.class.available_choices_for(component).map(&:to_s)
        choice = options[component]
        removed = removed_component_message(component, choice)
        raise Thor::Error, removed if removed

        until valid_choice?(component, choice)
          say(removed_component_message(component, choice) || "Option for --#{component} '#{choice}' is not available.", :red)
          choice = ask_valid_option(component, choices, "Please enter a valid option for #{component}:")
        end
        choice
      end

      ##
      # Returns the message naming what to use instead of a removed component, or nil.
      #
      # @example
      #   removed_component_message(:script, 'dojo')
      #
      def removed_component_message(component, choice)
        replacement = REMOVED_COMPONENTS.dig(component.to_sym, choice.to_s)
        "The #{choice} #{component} component was removed from Padrino; use #{replacement} instead." if replacement
      end

      ##
      # Prompts the user if necessary until options[:adapter] or the answer is a valid SQL adapter, and keeps it.
      # A removed adapter passed as an option or stored in .components stops the generator with a Thor::Error
      # naming what to use instead; one typed at the prompt gets that message and the prompt again.
      #
      # @return [String] Name of the SQL adapter.
      #
      # @example
      #   resolve_valid_adapter # => 'sqlite'
      #
      def resolve_valid_adapter
        @_adapter ||= begin
          adapter = options[:adapter] || stored_adapter || 'sqlite'
          removed = removed_adapter_message(adapter)
          raise Thor::Error, removed if removed

          until SQL_ADAPTERS.include?(adapter)
            say(removed_adapter_message(adapter) || "Option for --adapter '#{adapter}' is not available.", :red)
            adapter = ask_valid_option(:adapter, SQL_ADAPTERS, 'Please enter a valid option for adapter:')
          end
          adapter
        end
      end

      ##
      # Returns the message naming what to use instead of a removed SQL adapter, or nil.
      #
      def removed_adapter_message(adapter)
        replacement = REMOVED_SQL_ADAPTERS[adapter]
        "The #{adapter} adapter was removed from Padrino; use #{replacement} instead." if replacement
      end

      ##
      # Returns whether `padrino g component` is applying a component the project already has,
      # rather than adding it or switching to it. Files the project may have edited stay as they are then.
      #
      # @param [Symbol] component
      #   The type of component module.
      #
      # @return [Boolean] Whether the chosen component is the one the project has.
      #
      def reapplying_component?(component)
        !@_stored_components.nil? && @_stored_components[component].to_s == @_components[component].to_s
      end

      ##
      # Removes the lines the project's mock component added to the test helper, when `padrino g component`
      # switches to another mock. Each mock file defines mock_setup_lines(test), the lines its setup_mock adds;
      # the previous mock's file is evaluated on a separate object, so its methods don't replace the new mock's.
      # Only lines that are still exactly as written (indentation aside) are removed; other edits stay.
      #
      # @param [String] test
      #   The test component the new mock is set up for.
      #
      def remove_previous_mock_setup(test)
        previous = @_stored_components && @_stored_components[:mock].to_s
        return if previous.nil? || previous.empty? || previous == 'none' || reapplying_component?(:mock)
        source = File.expand_path("components/mocks/#{previous}.rb", __dir__)
        return unless File.exist?(source)

        probe = Object.new
        probe.instance_eval(File.read(source, encoding: 'UTF-8'), source)
        setup = probe.respond_to?(:mock_setup_lines) && probe.mock_setup_lines(test)
        return unless setup && File.exist?(destination_root(setup[:path]))

        content = File.binread(destination_root(setup[:path]))
        # The mocks insert after the same line; if the project edited it, the new mock can't be added, so keep the old one.
        return unless content.include?(setup[:after].b)

        lines = setup[:text].each_line.map(&:strip).reject(&:empty?).uniq
        pattern = /^[ \t]*(?:#{lines.map { |line| Regexp.escape(line) }.join('|')})[ \t]*(?:\n|\z)/
        gsub_file(setup[:path], pattern, '') if content.match?(pattern)
      end

      ##
      # Returns whether config/database.rb stays: the orm is the project's, and so is any --adapter given.
      #
      # @return [Boolean] Whether to keep an existing database config.
      #
      def keep_database_config?
        # An --adapter corrected at the prompt counts as the corrected one, which resolve_valid_adapter keeps in @_adapter.
        given = options[:adapter] && (@_adapter || options[:adapter])
        reapplying_component?(:orm) && [nil, stored_adapter].include?(given)
      end

      ##
      # Returns whether the SQL adapter of the project is unknown: it is applying the orm the project
      # has, without --adapter, in a project that has a database config but no stored adapter
      # (generated by an older version). The config stays and no driver is added then.
      #
      # @return [Boolean] Whether the adapter is unknown.
      #
      def adapter_unknown?
        return @_adapter_unknown if defined?(@_adapter_unknown)

        @_adapter_unknown = reapplying_component?(:orm) && options[:adapter].nil? && stored_adapter.nil? &&
                            File.exist?(destination_root('config/database.rb'))
      end

      ##
      # Returns the SQL adapter stored for the project, if any. Projects generated by older versions have none.
      #
      # @return [String, nil] Name of the SQL adapter.
      #
      def stored_adapter
        @_stored_components && @_stored_components[:adapter]
      end

      ##
      # Asks once for one of the valid choices of an option; callers re-ask while the answer is invalid.
      # Thor's limited_to: would repeat the prompt forever at the end of input (no terminal, empty pipe),
      # so that case raises a Thor::Error instead: the generator's start prints its message and exits with status 1.
      #
      # @param [Symbol] option
      #   The name of the option.
      # @param [Array<String>] choices
      #   The valid choices for the option.
      # @param [String] statement
      #   The prompt to show.
      #
      # @return [String] The answer entered.
      #
      # @example
      #   ask_valid_option(:adapter, %w[mysql sqlite], 'Please, choose a proper adapter:')
      #
      def ask_valid_option(option, choices, statement)
        answer = ask("#{statement} [#{choices.join(', ')}]")
        raise Thor::Error, "No input left to choose a valid --#{option}; pass one of: #{choices.join(', ')}" if answer.nil?

        answer
      end

      ##
      # Returns true if the option passed is a valid choice for component.
      #
      # @param [Symbol] component
      #   The type of component module.
      # @param [String] choice
      #   The name of the component module.
      #
      # @return [Boolean] Boolean of whether the choice is valid.
      #
      # @example
      #   valid_choice?(:mock, 'rr')
      #
      def valid_choice?(component, choice)
        choice && self.class.available_choices_for(component).include?(choice.to_sym)
      end

      ##
      # Creates a component_config file at the destination containing all component options.
      # Content is a YAMLized version of a hash containing component name mapping to chosen value.
      #
      # @param [String] destination
      #   The file path to store the component config.
      #
      # @example
      #   store_component_config('/foo/bar')
      #
      def store_component_config(destination, opts = {})
        components = @_components || options
        create_file(destination, opts) do
          self.class.component_types.each_with_object({}) do |comp, result|
            result[comp] = components[comp].to_s
          end.to_yaml
        end
      end

      ##
      # Returns the root for this Thor class (also aliased as destination root).
      #
      # @param [Array<String>] paths
      #   The relative path from destination root.
      #
      # @return [String] The full path
      #
      # @example
      #   destination_root('config/boot.rb')
      #
      def destination_root(*paths)
        File.expand_path(File.join(@destination_stack.last, paths))
      end

      ##
      # Returns true if inside a Padrino application.
      #
      def in_app_root?
        File.exist?(destination_root('config/boot.rb'))
      end

      ##
      # Says that the generator must run at the root of a Padrino application and exits with status 1.
      #
      def exit_outside_app_root!
        say 'You are not at the root of a Padrino application! (config/boot.rb not found)'
        exit 1
      end

      ##
      # Exits with status 1, saying why, unless the project's .components names a test component Padrino has
      # (or none). Generators that apply the test component call it before writing anything.
      #
      def exit_unless_test_component_available!
        choice = fetch_component_choice(:test)
        return if choice.to_s == 'none' || File.exist?(File.expand_path("#{__dir__}/components/tests/#{choice}.rb"))

        apply_component_for(choice, :test)
      end

      ##
      # Returns true if constant name already exists.
      #
      def already_exists?(name, project_name = nil)
        project_name = project_name ? (Object.const_get(project_name) rescue nil) : nil
        name.delete_prefix('::').split('::', -1).each { |part| Object.const_defined?(part) } # Ruby stops looking at the first one that is missing
        Object.const_defined?(name) || project_name&.const_defined?(name)
      rescue ::NameError => e
        # Only Ruby's rejection of the name itself; a NameError from code that autoloading runs is a real error.
        raise unless e.instance_of?(::NameError) && e.message.start_with?('wrong constant name')
        raise Thor::Error, "#{name} is not a valid constant name"
      end

      ##
      # Returns the flat table name for a model, including any namespace
      # (e.g. 'Shop::Item' => 'shop_items', 'Post' => 'posts').
      #
      def model_table_name(name)
        name.to_s.pluralize.underscore.tr('/', '_')
      end

      ##
      # Declares each enclosing namespace as a module only when nothing defines
      # it yet, so a generated model file loads in a new project and still works
      # when an enclosing namespace is a class (such as another model or in lib/).
      #
      def namespace_declarations(camel_name)
        parts = camel_name.split('::')[0...-1]
        return '' if parts.empty?

        parts.each_with_index.map do |part, index|
          if index.zero?
            "module #{part}; end unless Object.const_defined?(:#{part}, false)\n"
          else
            parent = parts[0...index].join('::')
            "module #{parent}::#{part}; end unless #{parent}.const_defined?(:#{part}, false)\n"
          end
        end.join
      end

      ##
      # Returns true when +camel_name+ is only an empty placeholder module created
      # by a child model file under +models/<namespace>/+, so generating a parent
      # model afterwards is allowed.
      #
      def placeholder_namespace?(camel_name, app = '.')
        parts = camel_name.split('::')
        parent = parts[0...-1].reduce(Object) do |mod, part|
          return false unless mod.is_a?(::Module) && mod.const_defined?(part, false)

          mod.const_get(part, false)
        end
        leaf = parts.last
        return false unless parent.is_a?(::Module) && parent.const_defined?(leaf, false)

        const = parent.const_get(leaf, false)
        return false unless const.instance_of?(::Module) &&
                            const.instance_methods(false).empty? &&
                            const.singleton_methods(false).empty?

        underscored = camel_name.underscore
        return false if File.exist?(destination_root(app, 'models', "#{underscored}.rb"))

        ns_dir = destination_root(app, 'models', underscored)
        return false unless File.directory?(ns_dir)

        loc = parent.const_source_location(leaf)
        return false unless loc && !loc.empty? && File.exist?(loc.first)

        File.realpath(loc.first).start_with?("#{File.realpath(ns_dir)}/")
      end

      ##
      # Tells whether a removal has something to start from: the main file of what it removes. Says so when it hasn't.
      #
      def exists_to_remove?(file)
        return true if File.file?(destination_root(file))

        say "There is no #{file.sub(%r{\A\.?/}, '')} to remove.", :yellow
        false
      end

      ##
      # Returns the field with an unacceptable name(for symbol) else returns nil.
      #
      # @param [Array<String>] fields
      #   Field names for generators.
      #
      # @return [Array<String>] array of invalid fields
      #
      # @example
      #   invalid_fields ['foo:bar', 'hello:world']
      #
      def invalid_fields(fields)
        results = fields.select { |field| field.split(':').first =~ /\W/ }
        results.empty? ? nil : results
      end

      ##
      # Apply default field types.
      #
      # @param [Array<String>] fields
      #   Field names for generators.
      #
      # @return [Array<String>] fields with default types
      #
      def apply_default_fields(fields)
        fields.map! { |field| field =~ /:/ ? field : "#{field}:string" }
      end

      # Returns the namespace for the project.
      #
      # @param [String] app
      #   folder name of application.
      #
      # @return [String] namespace for application.
      #
      # @example
      #   fetch_project_name
      #
      def fetch_project_name(app = 'app')
        _app_path = destination_root(app, 'app.rb')
        @project_name = fetch_component_choice(:namespace) if @project_name.empty?
        @project_name ||= begin
          detected_namespace = File.basename(destination_root('.')).gsub(/\W/, '_').camelize

          say 'Autodetecting project namespace using folder name.', :red
          say ''
          say <<~WARNING, :red
            From v0.11.0 on, applications should have a `namespace` setting
            in their .components file. Please include a line like the following
            in your .components file:
          WARNING
          say "\t:namespace: #{detected_namespace}", :yellow
          say ''

          detected_namespace
        end
      end

      ##
      # Returns the app_name for the application at root.
      #
      # @param [String] app
      #   folder name of application.
      #
      # @return [String] class name for application.
      #
      # @example
      #   fetch_app_name('subapp')
      #
      def fetch_app_name(app = 'app')
        app_path = destination_root(app, 'app.rb')
        @app_name ||= File.read(app_path).scan(/class\s(.*?)\s</).flatten[0]
      end

      ##
      # Adds all the specified gems into the Gemfile for bundler.
      #
      # @param [Array<String>] gem_names
      #   Splat of gems to require in Gemfile.
      # @param [Hash] options
      #   The options to pass to gem in Gemfile.
      #
      # @example
      #   require_dependencies('active_record')
      #   require_dependencies('mocha', 'minitest', group: 'test')
      #   require_dependencies('json', version: ">=1.2.3")
      #
      def require_dependencies(*gem_names)
        options = gem_names.last.is_a?(Hash) ? gem_names.pop : {}
        gem_names.reverse_each { |lib| insert_into_gemfile(lib, options) }
      end

      ##
      # Appends text to a file unless the file already has it as whole lines,
      # starting it on a new line so a file without a trailing newline keeps its
      # last line intact. Works on the file's bytes, so content that isn't valid
      # in the default encoding doesn't stop it.
      #
      # @param [String] path
      #   Path of the file to append to.
      # @param [String] text
      #   Text to append, ending in a newline.
      #
      def append_line(path, text)
        content = File.binread(path)
        addition = text.b
        lines = "\n#{content}".b
        if lines.include?("\n#{addition}".b) || lines.end_with?("\n#{addition.chomp}".b)
          say_status :unchanged, relative_to_original_destination_root(path), :blue
          return
        end
        addition = "\n#{addition}".b unless content.empty? || content.end_with?("\n")
        say_status :append, relative_to_original_destination_root(path)
        File.open(path, 'ab') { |file| file.write(addition) }
      end

      ##
      # Returns true if the project runs on Falcon, which serves each request in
      # a fiber. Uses the --server option when generating a project, and the
      # project's Gemfile when adding a component later.
      #
      def falcon_server?
        return options[:server] == 'falcon' if options[:server]

        gemfile = destination_root('Gemfile')
        File.exist?(gemfile) && File.read(gemfile).match?(/^\s*gem ['"]falcon['"]/)
      end

      ##
      # Inserts a required gem into the Gemfile to add the bundler dependency.
      #
      # @param [String] name
      #   Name of gem to insert into Gemfile.
      # @param [Hash] options
      #   Options to generate into Gemfile for gem.
      #
      # @example
      #   insert_into_gemfile(name)
      #   insert_into_gemfile(name, group: 'test', require: 'foo')
      #   insert_into_gemfile(name, group: 'test', version: ">1.2.3")
      #
      def insert_into_gemfile(name, options = {})
        # Generated Gemfiles only have a "Test requirements" section; other groups go with the components.
        group_pattern = "#{options[:group].to_s.capitalize} requirements\n" if options[:group]
        gemfile = destination_root('Gemfile')
        after_pattern = group_pattern if group_pattern && File.exist?(gemfile) && File.read(gemfile).include?(group_pattern)
        after_pattern ||= "Component requirements\n"
        version       = options[:version]
        gem_options   = options.reject { |k, _| k == :version }.map do |k, v|
          if v.is_a?(Array) then "#{k}: #{v.inspect}"
          elsif k.to_s == 'require' && [true, false].include?(v) then "#{k}: #{v}"
          else "#{k}: '#{v}'"
          end
        end.join(', ')
        write_option  = gem_options.empty? ? '' : ", #{gem_options}"
        write_version = version ? ", '#{version}'" : ''
        include_text  = +"gem '#{name}'" << write_version << write_option << "\n"
        inject_into_file('Gemfile', include_text, after: after_pattern)
      end

      ##
      # Inserts an hook before or after load in our boot.rb.
      #
      # @param [String] include_text
      #   Text to include into hooks in boot.rb.
      # @param [Symbol] where
      #   method hook to call from Padrino, i.e :after_load, :before_load.
      #
      # @example
      #   insert_hook("SomeORM.finalize", :after_load)
      #
      def insert_hook(include_text, where)
        inject_into_file('config/boot.rb', "  #{include_text}\n", after: "Padrino.#{where} do\n")
      end

      ##
      # Inserts a middleware inside app.rb.
      #
      # @param [String] include_text
      #   Text to include into hooks in boot.rb.
      #
      # @example
      #   insert_middleware(ActiveRecord::ConnectionAdapters::ConnectionManagement)
      #
      def insert_middleware(include_text, app = nil)
        name = app || (options[:name] ? @app_name.downcase : 'app')
        inject_into_file("#{name}/app.rb", "    use #{include_text}\n", after: "Padrino::Application\n")
      end

      ##
      # Registers and creates initializer.
      #
      # @param [Symbol] name
      #   Name of the initializer.
      # @param [String] data
      #   Text to generate into the initializer file.
      # @param [Boolean] skip
      #   Whether to keep an existing initializer file.
      #
      # @example
      #   initializer(:test, "some stuff here")
      #   #=> generates 'lib/test_init.rb'
      #
      def initializer(name, data = nil, skip: false)
        @_init_name, @_init_data = name, data
        register = data ? "    register #{name.to_s.underscore.camelize}Initializer\n" : "    register #{name}\n"
        inject_into_file destination_root('/app/app.rb'), register, after: "Padrino::Application\n"
        template 'templates/initializer.rb.tt', destination_root("/config/initializers/#{name}.rb"), skip: skip if data
      end

      ##
      # Creates and inserts middleware.
      # @param [Symbol, String] name
      #   Name of the middleware.
      # @param [String] source
      #   Text to generate into the middleware file.
      # @param [Boolean] skip
      #   Whether to keep an existing middleware file.
      #
      # @example
      #   middleware(:hello, "class Hello\nend")
      #   #=> generates 'lib/hello_middleware.rb'
      #
      def middleware(name, source, skip: false)
        create_file destination_root("lib/#{name}_middleware.rb"), source, skip: skip
        insert_middleware name.to_s.underscore.camelize
      end

      ##
      # Insert the regired gem and add in boot.rb custom contribs.
      #
      # @param [String] contrib
      #   name of library from padrino-contrib
      #
      # @example
      #   require_contrib('auto_locale')
      #
      def require_contrib(contrib)
        insert_into_gemfile 'padrino-contrib'
        contrib = "require '#{File.join('padrino-contrib', contrib)}'\n"
        inject_into_file destination_root('/config/boot.rb'), contrib, before: "\nPadrino.load!"
      end

      ##
      # Return true if our project has test component.
      #
      def test?
        fetch_component_choice(:test).to_s != 'none'
      end

      ##
      # Return true if we have a tiny skeleton.
      #
      def tiny?
        File.exist?(destination_root('app/controllers.rb'))
      end

      ##
      # Run the bundler.
      #
      def run_bundler
        say 'Bundling application dependencies using bundler...', :yellow
        in_root do
          with_project_bundle_env do
            run 'bundle install'
            run 'bundle binstubs --all'
          end
        end
      end

      # The variables Bundler sets up for its children (Bundler::EnvironmentPreserver::BUNDLER_KEYS).
      BUNDLER_ENV_KEYS = %w[BUNDLE_BIN_PATH BUNDLE_GEMFILE BUNDLE_LOCKFILE BUNDLER_VERSION BUNDLER_SETUP GEM_HOME
                            GEM_PATH MANPATH PATH RB_USER_INSTALL RUBYLIB RUBYOPT].freeze

      ##
      # Runs the block with the environment for a command run on the project: the project's Gemfile
      # and lockfile, and none of the Bundler setup (RUBYOPT=-rbundler/setup, BUNDLE_GEMFILE...) that a
      # caller's `bundle exec` or binstub exported. Other variables are passed on as they are. With
      # +setup+, the command loads the project's bundle first, as `bundle exec` would in the project.
      #
      # @param [Boolean] setup
      #   Whether the command requires bundler/setup.
      #
      def with_project_bundle_env(setup: false)
        saved = ENV.to_h
        if defined?(Bundler) && Bundler.respond_to?(:original_env)
          original = Bundler.original_env
          # ceiling: a template's own changes to Bundler's keys (PATH, RUBYOPT, GEM_PATH...) made after Bundler loaded
          # don't reach its steps; upgrade: re-apply the diff from a snapshot taken when the runner starts.
          BUNDLER_ENV_KEYS.each { |key| original.key?(key) ? ENV[key] = original[key] : ENV.delete(key) }
          ENV.keys.grep(/\ABUNDLER_ORIG_/).each { |key| ENV.delete(key) }
        end
        ENV['BUNDLE_GEMFILE'] = destination_root('Gemfile')
        ENV['BUNDLE_LOCKFILE'] = destination_root('Gemfile.lock')
        ENV['RUBYOPT'] = ['-rbundler/setup', ENV['RUBYOPT']].compact.join(' ') if setup
        yield
      ensure
        ENV.replace(saved) if saved
      end

      ##
      # Exits with status 1 if the app does not exist.
      #
      # @param [String] app
      #   Directory name of application.
      #
      # @example
      #   check_app_existence 'app'
      #
      def check_app_existence(app)
        return if File.exist?(destination_root(app))

        say
        say '================================================================='
        say "Unable to locate '#{app.underscore.camelize}' application        "
        say '================================================================='
        say
        exit 1
      end

      ##
      # Returns true for an --api project: no sessions, CSRF protection or views. New projects
      # record the mode as `:api: true` in .components. A project without a true or false there
      # is detected from its Gemfile: padrino-core, without the padrino gem or the full set of its parts.
      #
      # @return [Boolean] true for an --api project.
      #
      def api_project?
        return true if options[:api]

        recorded = recorded_api_mode
        return recorded unless recorded.nil?

        gemfile_gems.include?('padrino-core') && !padrino_mailer_and_helpers?
      end

      ##
      # Returns true when --api is given or .components records `:api: true`. Generators refuse
      # what an api project can't take only then, so a project without the record, whatever its
      # Gemfile lists, generates as it did before .components kept one.
      #
      # @return [Boolean] true for an --api project on record.
      #
      def recorded_api_project?
        options[:api] == true || recorded_api_mode == true
      end

      ##
      # Returns the `:api:` value in .components when it is true or false, otherwise nil.
      #
      def recorded_api_mode
        components = destination_root('.components')
        config = retrieve_component_config(components) if File.file?(components)
        recorded = config[:api] if config.is_a?(Hash)
        recorded if [true, false].include?(recorded)
      end

      ##
      # Returns true when the project loads both padrino-mailer and padrino-helpers.
      #
      def padrino_mailer_and_helpers?
        padrino_gem?('padrino-mailer') && padrino_gem?('padrino-helpers')
      end

      ##
      # Raises a Thor::Error naming the components chosen that an --api project doesn't take: any
      # renderer but none, other than the one the project already has.
      #
      # @param [Hash] choices
      #   The component choices by type, as options give them.
      # @param [String] hint
      #   What to do instead, which ends the message.
      # @param [Hash] stored
      #   The project's current choices by type, which can be applied again.
      #
      def refuse_api_components(choices, hint, stored = {})
        given = REFUSED_API_COMPONENTS.reject { |comp| ['', 'none', stored[comp].to_s].include?(choices[comp].to_s) }
        return if given.empty?

        flags = given.map { |comp| "--#{comp}=#{choices[comp]}" }.join(' ')
        raise Thor::Error, "An --api project has no views, so it takes no #{given.join(' or ')} component (#{flags}). #{hint}"
      end

      ##
      # Returns true when the project loads the named part of padrino, so a generated app can
      # register it. A Gemfile that lists no padrino-core by name keeps the default, every part.
      #
      # @param [String] name
      #   The gem name, such as 'padrino-mailer'.
      #
      # @return [Boolean] true when the project loads the gem.
      #
      def padrino_gem?(name)
        return false if options[:api]

        gems = gemfile_gems
        !gems.include?('padrino-core') || gems.include?('padrino') || gems.include?(name)
      end

      ##
      # Returns the names of the gems the project's Gemfile lists literally, or an empty
      # array without a readable Gemfile. The padrino-#{g} loop of a --dev Gemfile lists none.
      #
      # @return [Array<String>] The gem names.
      #
      def gemfile_gems
        gemfile = destination_root('Gemfile')
        return [] unless File.file?(gemfile) && File.readable?(gemfile)

        File.binread(gemfile).scan(/^\s*gem[\s(]+['"]([^'"]+)['"]/).flatten
      end

      ##
      # Generates standard and tiny applications within a project.
      #
      # @param [String] app
      #   Name of application.
      # @param [Boolean] tiny
      #   Boolean to generate a tiny structure.
      #
      # @example
      #   app_skeleton 'some_app'
      #   app_skeleton 'sub_app', true
      #
      def app_skeleton(app, tiny = false)
        directory('app/', destination_root(app))
        if tiny
          template 'templates/controller.rb.tt', destination_root(app, 'controllers.rb')
          @helper_name = DEFAULT_HELPER_NAME
          template 'templates/helper.rb.tt', destination_root(app, 'helpers.rb')
          if padrino_gem?('padrino-mailer')
            @short_name = 'notifier'
            template 'templates/mailer.rb.tt', destination_root(app, 'mailers.rb')
          end
        else
          empty_directory destination_root(app, 'controllers')
          empty_directory destination_root(app, 'helpers')
          empty_directory destination_root(app, 'views')
          empty_directory destination_root(app, 'views', 'layouts')
        end
      end

      ##
      # Ensures that project name is valid, else raises a Thor::Error: the generator's start prints its
      # message and exits with status 1.
      #
      # @param [String] name
      #   Name of project.
      #
      # @return [Exception] Exception with error message if not valid.
      #
      # @example
      #   valid_constant '1235Stuff'
      #   valid_constant '#Abc'
      #
      def valid_constant?(name)
        if name =~ /^\d/
          raise Thor::Error, "Constant name #{name} cannot start with numbers"
        elsif name =~ /^\W/
          raise Thor::Error, "Constant name #{name} cannot start with non-word character"
        end
      end

      ##
      # Validates namespace name (controller name, etc.) or fails with an error.
      #
      # @param [String] name
      #   Name of namespace
      #
      # @example
      #   validate_namespace 'Project_One1' #=> pass
      #   validate_namespace 'Erroneous/name' #=> fail
      #
      def validate_namespace(name)
        valid_constant? name
        name.match(/^[[:alnum:]_]+$/) || raise(Thor::Error, "Namespace '#{name}' must consist only of alphanumeric characters or '_'")
      end

      ##
      # Recognizes the path of application.
      #
      def recognize_path
        options[:app] == '.' ? '/..' : '/../..'
      end

      ##
      # Creates an empty directory with .keep file
      #
      def empty_directory_with_keep_file(destination, config = {})
        empty_directory(destination, config)
        keep_file(destination)
      end

      ##
      # Creates an empty .keep file
      #
      def keep_file(destination)
        create_file("#{destination}/.keep")
      end

      # Class methods for Thor generators to support the generators and component choices.
      module ClassMethods
        ##
        # Defines a class option to allow a component to be chosen and add to component type list.
        # Also builds the available_choices hash of which component choices are supported.
        #
        # @param [Symbol] name
        #   Name of component.
        # @param [String] caption
        #   Description of the component.
        # @param [Hash] options
        #   Additional parameters for component choice.
        #
        # @example
        #   component_option :test, 'Testing framework', aliases: '-t', choices: [:minitest, :rspec]
        #
        def component_option(name, caption, options = {})
          (@component_types   ||= []) << name # TODO: use ordered hash and combine with choices below
          (@available_choices ||= {})[name] = options[:choices]
          description = "The #{caption} component (#{options[:choices].join(', ')}, none)"
          class_option name, default: options[:default] || options[:choices].first, aliases: options[:aliases], desc: description
        end

        ##
        # Definitions for the available customizable components.
        #
        def defines_component_options(options = {})
          [
            [:orm,        'database engine',    { aliases: '-d', default: :none }],
            [:test,       'testing framework',  { aliases: '-t', default: :none }],
            [:mock,       'mocking library',    { aliases: '-m', default: :none }],
            [:script,     'javascript library', { aliases: '-s', default: :none }],
            [:renderer,   'template engine',    { aliases: '-e', default: :none }],
            [:stylesheet, 'stylesheet engine',  { aliases: '-c', default: :none }]
          ].each do |name, caption, opts|
            opts[:default] = '' if options[:default] == false
            component_option name, caption, opts.merge(choices: Dir["#{__dir__}/components/#{name.to_s.pluralize}/*.rb"].map { |lib| File.basename(lib, '.rb') }.sort.map(&:to_sym))
          end
        end

        ##
        # Tells Padrino that for this Thor::Group it is a necessary task to run.
        #
        def require_arguments!
          @require_arguments = true
        end

        ##
        # Returns true if we need an arguments for our Thor::Group.
        #
        def require_arguments?
          @require_arguments
        end

        ##
        # Tells Thor to exit with status 1 when it rejects the arguments, e.g. a missing required argument.
        #
        def exit_on_failure?
          true
        end

        ##
        # Returns the compiled list of component types which can be specified.
        #
        def component_types
          @component_types
        end

        ##
        # Returns the list of available choices for the given component (including none).
        #
        # @param [Symbol] component
        #   The type of the component module.
        #
        # @return [Array<Symbol>] Array of component choices.
        #
        # @example
        #   available_choices_for :test
        #   => [:cucumber, :minitest, :rspec, :testunit, :none]
        #
        def available_choices_for(component)
          @available_choices[component] + [:none]
        end
      end
    end
  end
end
