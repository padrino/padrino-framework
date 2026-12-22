module Padrino
  module Generators
    ##
    # Defines the generator for creating a new admin page.
    #
    class AdminPage < Thor::Group
      attr_accessor :default_orm

      # Add this generator to our padrino-gen.
      Padrino::Generators.add_generator(:admin_page, self)

      # Define the source template root.
      def self.source_root; __dir__; end
      # Defines the "banner" text for the CLI.
      def self.banner; 'padrino-gen admin_page [model]'; end

      # Include related modules.
      include Thor::Actions
      include Padrino::Generators::Actions
      include Padrino::Generators::Admin::Actions
      include Padrino::Generators::Admin::KeepFiles

      # Look for custom template files in a generators folder under the project root.
      def source_paths
        if File.exist? destination_root('generators')
          [destination_root('generators').to_s, __dir__]
        else
          [__dir__]
        end
      end

      desc "Description:\n\n\tpadrino-gen admin_page model(s)"
      argument :models, desc: 'The name(s) of your model(s)', type: :array
      class_option :skip_migration, aliases: '-s', default: false, type: :boolean
      class_option :root, desc: 'The root destination', aliases: '-r', type: :string
      class_option :destroy, aliases: '-d', default: false, type: :boolean
      class_option :admin_name, aliases: '-a', desc: 'The admin application name and path', default: 'admin', type: :string
      # Show help if no argv given.
      require_arguments!

      # Create controller for admin.
      def create_controller
        self.destination_root = options[:root]
        if in_app_root?
          unless supported_orm.include?(orm)
            say "<= At the moment, Padrino only supports #{supported_orm.join(' or ')}. Sorry!", :yellow
            exit 1
          end

          @app_name = fetch_app_name
          @admin_name = options[:admin_name].classify
          @admin_path = options[:admin_name].underscore
          check_app_existence(@admin_path)
          @admin_model = options[:admin_model]
          warned_renderer = false
          models.each do |model|
            @orm = default_orm || Padrino::Admin::Generators::Orm.new(model, adapter)
            if options[:destroy]
              self.behavior = :revoke
            else
              @orm.check_model_orm
              if default_orm.nil? && !warned_renderer && ext != :erb
                warned_renderer = true
                say "Admin templates in #{ext} are deprecated and will be removed in Padrino 1.0 (admin templates will be ERB-only). " \
                    'Use -e erb (or --renderer=erb) when generating the admin; existing views keep working at runtime.', :yellow
              end
            end
            empty_directory destination_root("#{@admin_path}/views/#{@orm.name_plural}")

            template 'templates/page/controller.rb.tt',       destination_root("#{@admin_path}/controllers/#{@orm.name_plural}.rb")
            template "templates/#{ext}/page/_form.#{ext}.tt", destination_root("#{@admin_path}/views/#{@orm.name_plural}/_form.#{ext}")
            template "templates/#{ext}/page/edit.#{ext}.tt",  destination_root("#{@admin_path}/views/#{@orm.name_plural}/edit.#{ext}")
            template "templates/#{ext}/page/index.#{ext}.tt", destination_root("#{@admin_path}/views/#{@orm.name_plural}/index.#{ext}")
            template "templates/#{ext}/page/new.#{ext}.tt",   destination_root("#{@admin_path}/views/#{@orm.name_plural}/new.#{ext}")

            report_uneditable_columns unless options[:destroy]
            options[:destroy] ? remove_project_module(@orm.name_plural) : add_missing_project_module(@orm.name_plural)
          end
        else
          exit_outside_app_root!
        end
      end

      private

      # A form that was kept (a re-run) or comes from the project's own template may have them.
      def report_uneditable_columns
        names = (@orm.column_fields - @orm.form_columns).map { |column| column[:name].to_s }
        form = destination_root("#{@admin_path}/views/#{@orm.name_plural}/_form.#{ext}")
        source = File.exist?(form) ? File.binread(form) : ''
        present, left_out = names.partition { |name| source.match?(/:#{Regexp.escape(name.b)}\b/n) }

        say "Left out of the #{@orm.klass_name} form, because a text field can't hold the value: #{left_out.join(', ')}. If a record needs one, add a field of your own.", :yellow if left_out.any?
        say "The #{@orm.klass_name} form has fields for: #{present.join(', ')}. A text field can't hold these values and overwrites them when the form is saved.", :yellow if present.any?
      end
    end
  end
end
