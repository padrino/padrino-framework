module Padrino
  module Generators
    module Admin
      ##
      # Keeps an existing file when its overwrite prompt is left unanswered.
      #
      module KeepFiles
        ##
        # Answers no at the end of input (no terminal, empty pipe), which Thor takes as a yes.
        # Other answers, including piped ones, work as usual.
        #
        module Shell
          def file_collision(destination)
            @resolving_file_collision = true
            super
          ensure
            @resolving_file_collision = false
          end

          def ask(statement, *args)
            answer = super
            answer.nil? && @resolving_file_collision ? 'n' : answer
          end
        end

        def shell
          super.extend(Shell)
        end

        ##
        # Tells whether the file exists and has a line matching the pattern.
        #
        def line_in_file?(path, pattern)
          File.exist?(path) && File.binread(path).match?(pattern)
        end

        ##
        # The name given to the admin, with an underscore for what a class can't have in its name, as in `staff-desk`.
        # Stops for a name that leaves no class or folder of its own: with an empty one, -d would remove the project.
        #
        def admin_name_option
          name = options[:admin_name].chomp('/').gsub(%r{[\x00-\x7F&&[^\w:/.]]}, '_')
          loadable = name.classify.b.match?(/\A[A-Z\x80-\xFF][\w\x80-\xFF]*(?:::[A-Z\x80-\xFF][\w\x80-\xFF]*)*\z/n)
          return name if loadable && (name.underscore.split('/', -1) & ['', '.', '..']).empty?

          raise Thor::Error, "An admin can't be called '#{options[:admin_name]}'. Use a name such as staff_desk."
        end

        ##
        # Tells whether the file is the app.rb of an admin: outside a comment, it names the access control or sets the model
        # that signs in, as one does whose base class registers the access control.
        #
        def admin_app_file?(path)
          line_in_file?(path, /^[^#\n]*(?:Padrino::Admin::AccessControl|\badmin_model\b)/)
        end

        ##
        # Tells whether a removal has an admin to remove. Says so when there is none, or when the app isn't an admin.
        #
        def admin_to_remove?(app_file)
          return false unless exists_to_remove?(app_file)
          return true if admin_app_file?(destination_root(app_file))

          say "#{app_file} isn't an admin's: it has neither Padrino::Admin::AccessControl nor an admin_model. Nothing was removed.", :yellow
          false
        end

        ##
        # The model that signs in to an admin, without its namespace: the one that its app.rb sets, or Account as the app does.
        #
        def admin_model_in(app_file)
          setting = /^\s*set[\s(]+(?::admin_model\s*(?:,|=>)|admin_model:)\s*[:'"]?((?:::)?[A-Z][\w:]*)/n
          name = File.binread(app_file).scan(setting).flatten.last if File.exist?(app_file)
          (name || 'Account').split('::').last
        end

        ##
        # Adds the access_control permission unless the app has one for the controller, edited or not.
        #
        def add_missing_project_module(controller)
          add_project_module(controller) unless line_in_file?(destination_root("#{@admin_path}/app.rb"), /^\s*role\.project_module[\s(]+:#{controller}\b/)
        end

        ##
        # Stops when the admin can't log in with an existing model and nobody is left to answer whether to replace it.
        #
        def stop_for_model_without_login(path)
          return if !File.exist?(path) || line_in_file?(path, /\bauthenticate\b/) || $stdin.tty? || !$stdin.eof?

          raise Thor::Error, "#{path} has no authenticate method and no input is left to confirm replacing it. " \
                             'Add the method to the model, or run the generator in a terminal to choose whether to replace the file.'
        end
      end
    end
  end
end
