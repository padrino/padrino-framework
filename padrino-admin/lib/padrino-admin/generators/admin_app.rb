module Padrino
  module Generators
    ##
    # Defines the generator for creating a new admin app.
    #
    class AdminApp < Thor::Group
      # Add this generator to our padrino-gen
      Padrino::Generators.add_generator(:admin, self)

      # Define the source template root
      def self.source_root; __dir__; end
      # Defines the "banner" text for the CLI.
      def self.banner; 'padrino-gen admin'; end

      # Include related modules.
      include Thor::Actions
      include Padrino::Generators::Actions
      include Padrino::Generators::Admin::Actions
      include Padrino::Generators::Admin::KeepFiles

      # Look for custom template files in a generators folder under the project root.
      def source_paths
        admin_source_paths(__dir__)
      end

      desc "Description:\n\n\tpadrino-gen admin generates a new Padrino Admin application"

      class_option :skip_migration, type: :boolean, aliases: '-s', default: false
      class_option :root,           type: :string,  aliases: '-r', default: '.', desc: 'The root destination'
      class_option :destroy,        type: :boolean, aliases: '-d', default: false
      class_option :renderer,       type: :string,  aliases: '-e',                     desc: 'Rendering engine (new admins support only erb)'
      class_option :admin_model,    type: :string,  aliases: '-m', default: 'Account', desc: 'The name of model for access controlling'
      class_option :admin_name,     type: :string,  aliases: '-a', default: 'admin',   desc: 'The admin application name and path'

      # Copies over the Padrino base admin application.
      def create_admin
        self.destination_root = options[:root]
        if in_app_root?
          if !options[:destroy] && recorded_api_project?
            say "<= The admin needs sessions, views and padrino-helpers, which an --api project doesn't have. " \
                "Generate the admin in a project made without --api. #{NOT_API_HINT}", :yellow
            exit 1
          end

          unless supported_orm.include?(orm)
            say "<= At the moment, Padrino only supports #{supported_orm.join(' or ')}. Sorry!", :yellow
            exit 1
          end

          # setup admin app name
          @admin_name = admin_name_option.classify
          @admin_path = admin_name_option.underscore
          return if options[:destroy] && !admin_to_remove?("#{@admin_path}/app.rb")

          # A plain app (g app admin) or a missing one: an admin app has access control once generated.
          first_install = !admin_app_file?(destination_root(@admin_path, 'app.rb'))
          @admin_ui = admin_ui # app.rb, which can tell, is the first file that a removal takes
          uses_new_ui = @admin_ui == CURRENT_ADMIN_UI || (first_install && !options[:destroy])

          # New admins have ERB pages, whatever the project renders with.
          default_ext = options[:destroy] && admin_ui != CURRENT_ADMIN_UI ? fetch_component_choice(:admin_renderer) : ('erb' if uses_new_ui)
          tmp_ext = options[:renderer] || default_ext || fetch_component_choice(:renderer)
          # Where the project has no engine that an admin could use, what is left to remove of one is ERB.
          tmp_ext = 'erb' if options[:destroy] && !options[:renderer] && !supported_ext.include?(tmp_ext.to_s.to_sym)
          unless supported_ext.include?(tmp_ext.to_sym)
            choices = uses_new_ui ? [:erb] : supported_ext
            say "<= You are using '#{tmp_ext}' and for admin we only support '#{choices.join(', ')}'. Please use #{choices.map { |ext| "-e #{ext}" }.join(' or ')}", :yellow
            exit 1
          end

          # Get the app's namespace.
          @app_name = fetch_app_name
          @site_name = @app_name.underscore.split('_').map(&:capitalize).join(' ')

          # Setup Admin Model
          @model_name     = options[:admin_model].classify
          @model_singular = @model_name.underscore
          @model_word     = @model_singular[%r{[^/]*\z}] # its pages go without the namespace, as those of any model
          @model_param    = @model_singular.tr('/', '_')
          @model_plural   = @model_word.pluralize
          model_path      = destination_root('models', "#{@model_singular}.rb")
          stop_for_sessions_page(@model_name, @model_plural) unless options[:destroy]
          # An existing model is reused: the model generator would refuse it and exit 1.
          model_exists = already_exists?(@model_name, fetch_component_choice(:namespace)) || File.exist?(model_path)
          # The model generator applies the project's test component.
          exit_unless_test_component_available! if options[:destroy] || !model_exists

          if !options[:destroy] && uses_new_ui && tmp_ext.to_sym != :erb
            say "<= Admin templates in #{tmp_ext} are no longer supported: new admins have ERB pages. " \
                "Leave out -e #{tmp_ext}; the rest of the project can keep using #{tmp_ext}.", :yellow
            exit 1
          end

          stop_for_model_without_login(model_path) if first_install && !options[:destroy]

          if !options[:destroy] && !uses_new_ui && tmp_ext.to_sym != :erb
            say "Admin templates in #{tmp_ext} are deprecated: new admins use ERB templates, while existing #{tmp_ext} admins keep their templates and continue to work at runtime.", :yellow
          end

          unless options[:destroy]
            # admin_renderer is for the admins generated before admin_ui, so a new admin leaves it alone.
            store_component_choice(:admin_renderer, tmp_ext) unless uses_new_ui
            @admin_ui = CURRENT_ADMIN_UI if first_install
          end

          # Removing an admin leaves what the others need: the gem, and the models that sign in to them.
          other_apps = options[:destroy] ? Dir.glob('{*,*/*}/app.rb', base: destination_root).map { |file| destination_root(file) } : []
          other_apps.delete(destination_root(@admin_path, 'app.rb'))
          needed_models = other_apps.select { |file| admin_app_file?(file) }.map { |file| certain_admin_model_in(file)&.split('::')&.last }
          kept_model = options[:destroy] && reason_to_keep_model(needed_models)
          say kept_model, :yellow if kept_model

          self.behavior = :revoke if options[:destroy]

          empty_directory destination_root(@admin_path)

          # First, as the pages need what it registers, and it can be kept.
          template 'app.rb.tt', destination_root("#{@admin_path}/app.rb")
          stop_for_app_without_pages if uses_new_ui && !options[:destroy]
          store_admin_ui(CURRENT_ADMIN_UI, @admin_path) if first_install && !options[:destroy]
          directory 'app',       destination_root(@admin_path)
          directory 'assets',    destination_root('public', @admin_path)
          mounted = /^\s*Padrino\.mount\W+#{@app_name}::#{@admin_name}\b/
          if options[:destroy]
            remove_mount(@admin_path)
          elsif !line_in_file?(destination_root('config/apps.rb'), mounted)
            inject_into_file destination_root('config/apps.rb'), <<~RUBY, before: %r{^Padrino.mount.*\.to\('/'\)$}

              Padrino.mount('#{@app_name}::#{@admin_name}', app_file: Padrino.root('#{@admin_path}/app.rb')).to('/#{@admin_path}')
            RUBY
          end

          unless options[:destroy] || orm != :activerecord || line_in_file?(destination_root(@admin_path, 'app.rb'), /^\s*use[\s(]+ConnectionPoolManagement\b/)
            insert_middleware 'ConnectionPoolManagement', @admin_path
          end

          params = [
            @model_singular, 'name:string', 'surname:string', 'email:string:uniq', 'crypted_password:string', 'role:string',
            "-r=#{options[:root]}"
          ]
          params << '-s' if options[:skip_migration]
          params << '-d' if options[:destroy]

          Padrino::Generators::Model.start(params) if options[:destroy] ? !kept_model : !model_exists
          column = Struct.new(:name, :type)
          columns = [column.new(:id, :integer)] + %i[name surname email].map { |col| column.new(col, :string) }
          @missing_columns = uses_new_ui && model_exists && !options[:destroy] ? missing_columns(@model_singular, %w[name surname email role]) : []
          column_fields = [
            { name: :name,                  field_type: :text_field },
            { name: :surname,               field_type: :text_field },
            { name: :email,                 field_type: :text_field, inputmode: uses_new_ui ? 'email' : nil },
            { name: :password,              field_type: :password_field },
            { name: :password_confirmation, field_type: :password_field },
            { name: :role,                  field_type: uses_new_ui ? :select : :text_field }
          ]
          columns.reject! { |col| @missing_columns.include?(col.name.to_s) }
          column_fields.reject! { |field| @missing_columns.include?(field[:name].to_s) }

          controller = destination_root("#{@admin_path}/controllers/#{@model_plural}.rb")
          controller_before = File.binread(controller) if File.exist?(controller)

          unless options[:destroy]
            admin_app = Padrino::Generators::AdminPage.new([@model_singular], root: options[:root], destroy: options[:destroy], admin_model: @model_singular, admin_name: options[:admin_name])
            orm_class = uses_new_ui ? Padrino::Admin::Generators::PageModel : Padrino::Admin::Generators::Orm
            admin_app.default_orm = orm_class.new(@model_singular, orm, columns, column_fields)
            admin_app.invoke_all
          end

          # TODO: See this, there's something wrong it's not being applied properly or something because test_account_model_generator last test fails.
          template "account/#{orm}.rb.tt", model_path, force: !model_exists unless kept_model

          # The seeds ask for the email of the first account. Those of the admin model stay in place; moving others aside
          # never replaces an earlier move. A removal takes only seeds that were generated for its model, when that goes too,
          # and name no other admin's.
          seed_destination = destination_root('db', 'seeds.rb')
          seeds_name       = ->(model) { line_in_file?(seed_destination, /\b#{model}\b/) }
          generated_seeds  = -> { line_in_file?(seed_destination, /\b#{@model_name.delete_prefix('::')} has been successfully created, now you can login with/) }
          seeded           = !@missing_columns.include?('email')
          if options[:destroy] ? !kept_model && generated_seeds.call && needed_models.none?(&seeds_name) : seeded
            seed_backup = destination_root('db/seeds.old')
            if first_install && File.exist?(seed_destination) && !File.exist?(seed_backup) && !seeds_name[@model_name]
              run "mv #{seed_destination} #{seed_backup}"
            end
            template 'account/seeds.rb.tt', seed_destination
          end

          empty_directory destination_root("#{@admin_path}/controllers")
          empty_directory destination_root("#{@admin_path}/views")
          empty_directory destination_root("#{@admin_path}/views/base")
          empty_directory destination_root("#{@admin_path}/views/layouts")
          empty_directory destination_root("#{@admin_path}/views/sessions")
          empty_directory destination_root("#{@admin_path}/views/errors")
          empty_directory destination_root("#{@admin_path}/views/profile") if uses_new_ui
          empty_directory destination_root("#{@admin_path}/views/shared") if uses_new_ui

          template "#{ext}/app/base/index.#{ext}.tt",          destination_root("#{@admin_path}/views/base/index.#{ext}")
          template "#{ext}/app/layouts/application.#{ext}.tt", destination_root("#{@admin_path}/views/layouts/application.#{ext}")
          template "#{ext}/app/layouts/error.#{ext}.tt",       destination_root("#{@admin_path}/views/layouts/error.#{ext}")
          template "#{ext}/app/sessions/new.#{ext}.tt",        destination_root("#{@admin_path}/views/sessions/new.#{ext}")
          template "#{ext}/app/profile/edit.#{ext}.tt",        destination_root("#{@admin_path}/views/profile/edit.#{ext}") if uses_new_ui
          (uses_new_ui ? %w[_change _details _empty _related _theme _tools delete] : []).each do |name|
            template "#{ext}/app/shared/#{name}.#{ext}.tt", destination_root("#{@admin_path}/views/shared/#{name}.#{ext}")
          end
          # Custom error.
          template "#{ext}/app/errors/expired.#{ext}.tt",      destination_root("#{@admin_path}/views/errors/expired.#{ext}") if uses_new_ui
          template "#{ext}/app/errors/403.#{ext}.tt",          destination_root("#{@admin_path}/views/errors/403.#{ext}")
          template "#{ext}/app/errors/404.#{ext}.tt",          destination_root("#{@admin_path}/views/errors/404.#{ext}")
          template "#{ext}/app/errors/500.#{ext}.tt",          destination_root("#{@admin_path}/views/errors/500.#{ext}")

          gemfile = destination_root('Gemfile')
          unless options[:destroy]
            add_missing_project_module @model_plural
            require_dependencies('bcrypt') unless line_in_file?(gemfile, /^\s*gem[\s(]+['"]bcrypt['"]/)
          end

          require_dependencies 'activesupport', version: '>= 6.0' if (options[:destroy] && needed_models.empty? && !kept_model) || !line_in_file?(gemfile, /^\s*gem[\s(]+['"]activesupport['"]/)

          # A nicer select box.
          # TODO FIXME This doesn't make much sense in here. Review.
          # gsub_file destination_root("admin/views/#{@model_plural}/_form.#{ext}"), "f.text_field :role, class: :text_field", "f.select :role, options: access_control.roles"

          if self.behavior == :revoke
            remove_admin_ui(@admin_path)
            return
          end

          # Destroy account only if not logged in: the page template checks it, a project's own copy may not.
          controller_after = File.binread(controller) if File.exist?(controller)
          gsub_file controller, "if #{@model_word}.destroy", "if #{@model_word} != current_account && #{@model_word}.destroy" if controller_after != controller_before

          instructions = []
          instructions << "Run 'bundle'"
          if %i[activerecord sequel].include?(orm)
            instructions << "Run 'bundle exec rake db:create' if you have not created a database yet"
            instructions << "Run 'bundle exec rake db:migrate'"
          end
          instructions << "Run 'bundle exec rake mi:create_indexes'" if orm == :mongoid
          instructions << (seeded ? "Run 'bundle exec rake db:seed'" : "Create the first #{@model_name} in 'bundle exec padrino console': without a column `email`, db/seeds.rb has none")
          instructions << "Visit the admin panel in the browser at '/#{@admin_path}'"
          instructions.map! { |i| "  #{instructions.index(i) + 1}) #{i}" }

          say
          say '=' * 65, :green
          say 'The admin panel has been mounted! Next, follow these steps:', :green
          say '=' * 65, :green
          say instructions.join("\n")
          say '=' * 65, :green
          say
        else
          exit_outside_app_root!
        end
      end
    end
  end
end
