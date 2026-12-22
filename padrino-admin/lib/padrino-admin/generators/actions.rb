module Padrino
  module Generators
    ##
    # Generator action definitions for the admin panel.
    #
    module Admin
      ##
      # Important tasks for setting up or configuring the admin application.
      #
      module Actions
        # Admin UI version recorded in .components for newly generated admins.
        CURRENT_ADMIN_UI = 2

        # Template subdirectory under templates/ for legacy (pre-1.0) admins.
        LEGACY_ADMIN_UI_TEMPLATES = 'legacy'.freeze

        # Template subdirectory under templates/ for new (admin_ui: 2) admins.
        # Points to legacy until the new shell templates land.
        NEW_ADMIN_UI_TEMPLATES = 'legacy'.freeze

        ##
        # Tell us which orm we are using.
        #
        def orm
          fetch_component_choice(:orm).to_sym rescue :activerecord
        end
        alias adapter orm

        ##
        # Tell us which rendering engine you are using.
        #
        def ext
          fetch_component_choice(:admin_renderer).to_sym rescue :haml
        end

        ##
        # Normalizes an admin app name to its .components map key (e.g. 'StaffPanel' => 'staff_panel').
        #
        def admin_ui_key(app_name = nil)
          name = app_name || @admin_path || (options[:admin_name] if respond_to?(:options)) || 'admin'
          name.to_s.underscore
        end

        ##
        # Returns the admin UI version recorded for this admin app in .components, or nil for legacy admins.
        #
        def admin_ui(app_name = nil)
          components = destination_root('.components')
          return nil unless File.file?(components)

          config = retrieve_component_config(components)
          return nil unless config.is_a?(Hash)

          raw = config.key?(:admin_ui) ? config[:admin_ui] : config['admin_ui']
          return nil unless raw.is_a?(Hash)

          key = admin_ui_key(app_name)
          match = raw.find { |k, _| k.to_s.underscore == key }
          value = match&.last
          return value if value.is_a?(Integer)

          Integer(value, 10) if value.is_a?(String)
        rescue ArgumentError, TypeError, Errno::ENOENT, Psych::SyntaxError
          nil
        end

        ##
        # Records the admin UI version for one admin app in .components without touching other admins.
        #
        def store_admin_ui(version, app_name = nil)
          path = destination_root('.components')
          config = File.file?(path) ? retrieve_component_config(path) : {}
          config = {} unless config.is_a?(Hash)
          raw = config.key?(:admin_ui) ? config[:admin_ui] : config.delete('admin_ui')
          existing = {}
          raw.each { |k, v| existing[k.to_s.underscore] = v } if raw.is_a?(Hash)
          existing[admin_ui_key(app_name)] = version
          config[:admin_ui] = existing
          create_file(path, force: true) { config.to_yaml }
          version
        end

        ##
        # Removes one admin app's UI version from .components, keeping other admins' entries intact.
        #
        def remove_admin_ui(app_name = nil)
          path = destination_root('.components')
          return unless File.file?(path)

          config = retrieve_component_config(path)
          return unless config.is_a?(Hash)

          map_key = if config.key?(:admin_ui)
                      :admin_ui
                    elsif config.key?('admin_ui')
                      'admin_ui'
                    end
          return unless map_key && config[map_key].is_a?(Hash)

          key = admin_ui_key(app_name)
          updated = config[map_key].reject { |k, _| k.to_s.underscore == key }
          return if updated.size == config[map_key].size

          if updated.empty?
            config.delete(map_key)
          else
            config[map_key] = updated
          end
          File.write(path, config.to_yaml)
        end

        ##
        # Returns the template set directory name under templates/ for this admin.
        #
        def admin_template_set
          admin_ui == CURRENT_ADMIN_UI ? NEW_ADMIN_UI_TEMPLATES : LEGACY_ADMIN_UI_TEMPLATES
        end

        ##
        # Returns Thor source paths for admin templates: project overrides first,
        # then the selected UI template set, then shared templates (account models, seeds).
        #
        def admin_source_paths(generator_dir)
          paths = [
            File.join(generator_dir, 'templates', admin_template_set),
            File.join(generator_dir, 'templates')
          ]
          custom = destination_root('generators', 'templates')
          paths.unshift(custom.to_s) if File.exist?(custom)
          paths
        end

        ##
        # Tell us for now which orm we support
        #
        def supported_orm
          %i[activerecord mongoid sequel]
        end

        ##
        # Tell us for now which rendering engine we support.
        #
        def supported_ext
          %i[haml slim erb]
        end

        ##
        # Add access_control permission in our app.rb.
        #
        def add_project_module(controller)
          permission = "      role.project_module :#{controller}, '/#{controller}'\n"
          inject_into_file destination_root("#{@admin_path}/app.rb"), permission, after: "access_control.roles_for :admin do |role|\n"
        end

        ##
        # Remove from access_control permissions.
        #
        def remove_project_module(controller)
          path = destination_root("#{@admin_path}/app.rb")
          say_status :replace, "#{@admin_path}/app.rb", :red
          content = File.binread(path)
          content.gsub!(%r{^\s+role\.project_module :#{controller}, '/#{controller}'\n}, '')
          File.open(path, 'wb') { |f| f.write content }
        end

        ##
        # Returns the app_name for the application at root.
        #
        # @param [String] app
        #   folder name of application.
        #
        # @return [String] module name for application.
        #
        # @example
        #   fetch_app_name('subapp')
        #
        # @api public
        def fetch_app_name(app = 'app')
          check_app_existence(app)
          app_path = destination_root(app, 'app.rb')
          @app_name ||= File.read(app_path).scan(/module\s(.*?)\n/).flatten[0]
        end
      end
    end
  end
end
