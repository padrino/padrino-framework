module Padrino
  module Generators
    ##
    # Responsible for add components within a Padrino project.
    #
    class Component < Thor::Group
      Padrino::Generators.add_generator(:component, self)

      def self.source_root; __dir__; end
      def self.banner; 'padrino-gen component [options]'; end

      include Thor::Actions
      include Padrino::Generators::Actions
      include Padrino::Generators::Components::Actions

      desc "Description:\n\n\tpadrino-gen component add components into a Padrino project"

      class_option :app,     desc: 'The application name',                                             aliases: '-n', default: nil,         type: :string
      class_option :root,    desc: 'The root destination',                                             aliases: '-r', default: '.',         type: :string
      class_option :adapter, desc: 'SQL adapter for ORM (sqlite, mysql, mysql2, trilogy, postgres)', aliases: '-a', default: nil, type: :string

      defines_component_options default: false

      ##
      # For each component, retrieve a valid choice and then execute the associated generator.
      #
      def setup_components
        self.destination_root = options[:root]
        if in_app_root?
          @_components = options.class.new(options.slice(*self.class.component_types))
          @_stored_components = retrieve_component_config(destination_root('.components'))
          @app_name = (options[:app] || 'App').gsub(/\W/, '_').camelize
          if @_components.values.delete_if(&:empty?).empty?
            self.class.start(['-h'])
            say
            say 'Current Selected Components:'
            list = []
            self.class.component_types.each do |comp|
              list << [comp, fetch_component_choice(comp)]
            end
            print_table(list, indent: 2)
            exit
          end

          # Settle every choice, switch and check before applying any, so a failure leaves the project unchanged.
          chosen = self.class.component_types.reject { |comp| @_components[comp].empty? }
          refuse_api_components(@_components, NOT_API_HINT, @_stored_components) if recorded_api_project?
          chosen.each { |comp| @_components[comp] = resolve_valid_choice(comp) }
          # Check again, as a renderer typed at the prompt skips the check above.
          refuse_api_components(@_components, NOT_API_HINT, @_stored_components) if recorded_api_project?
          # A mock is set up for the project's test component.
          exit_unless_test_component_available! if chosen.include?(:mock) && !chosen.include?(:test) && @_components[:mock].to_s != 'none'
          if chosen.include?(:orm) && SQL_ADAPTER_ORMS.include?(@_components[:orm].to_s)
            removed = removed_adapter_message(options[:adapter] || stored_adapter)
            raise Thor::Error, removed if removed
          end
          chosen.select! do |comp|
            choice = @_components[comp]
            existing = fetch_component_choice(comp)
            ask = existing.to_s != 'none' && existing.to_s != choice.to_s
            accepted = !ask || yes?("Switch #{comp} to '#{choice}' from '#{existing}' ?[yes/no]:")
            @_components[comp] = '' unless accepted
            # Check again as soon as the test switch is declined, before asking to switch the mock.
            exit_unless_test_component_available! if comp == :test && !accepted && chosen.include?(:mock) && @_components[:mock].to_s != 'none'
            accepted
          end

          @project_name = fetch_component_choice(:namespace)
          if chosen.include?(:test) && !already_exists?(@app_name, @project_name)
            say "#{@project_name}::#{@app_name} does not exist."
            say 'Please, change app name.'
            exit 1
          end
          resolve_valid_adapter if chosen.include?(:orm) && SQL_ADAPTER_ORMS.include?(@_components[:orm].to_s)

          chosen.each do |comp|
            choice = @_components[comp]
            execute_component_setup(comp, choice)
            store_component_choice(comp, choice)
            store_component_choice(:adapter, resolve_valid_adapter) if comp.to_s == 'orm' && SQL_ADAPTER_ORMS.include?(choice.to_s) && !adapter_unknown?
            if comp.to_s == 'orm' && choice.to_s != 'none'
              inject_into_file destination_root('Rakefile'), "PadrinoTasks.use(:database)\n", before: 'PadrinoTasks.init'
              inject_into_file destination_root('Rakefile'), "PadrinoTasks.use(#{choice.to_sym.inspect})\n", before: 'PadrinoTasks.init'
            end
          end
        else
          exit_outside_app_root!
        end
      end
    end
  end
end
