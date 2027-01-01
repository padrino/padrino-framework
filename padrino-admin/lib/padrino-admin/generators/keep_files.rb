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
          const = name.classify.dup.force_encoding(Encoding::UTF_8)
          loadable = const.valid_encoding? && const.match?(/\A[\p{Lu}\p{Lt}](?:\w|[^\x00-\x7F])*(?:::[\p{Lu}\p{Lt}](?:\w|[^\x00-\x7F])*)*\z/)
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
        # The model that signs in to an admin: the one that its app.rb sets, or Account as Padrino does without a setting.
        # Nil when reading can't tell, as with a block, a value from ENV or two different settings.
        #
        def admin_model_in(app_file)
          lines = File.exist?(app_file) ? File.binread(app_file).scan(/^[^#\n]*\badmin_model\b.*/n) : []
          return 'Account' if lines.empty?

          name    = /(?:::)?([A-Z\x80-\xFF][\w:\x80-\xFF]*)/n
          setting = /\A\s*set[\s(]+(?::admin_model\s*(?:,|=>)|admin_model:)\s*:?(['"]?)#{name}\1(?:\.name|\.to_s)?\s*\)?\s*(?:#.*)?\z/n
          names   = lines.map { |line| line[setting, 2] }.uniq
          names.first&.force_encoding(Encoding::UTF_8) if names.size == 1
        end

        ##
        # Why a removal leaves the models, or nil when it's certain that the one given signs in to this admin and to no
        # other. The others are the last part of each one's model, nil where it can't be told.
        #
        def reason_to_keep_model(others)
          own    = admin_model_in(destination_root(@admin_path, 'app.rb'))
          reason = if own.nil?
                     "Can't tell from #{@admin_path}/app.rb which model signs in to this admin"
                   elsif own.b != @model_name.delete_prefix('::').b
                     "This admin signs in with #{own}, not #{@model_name}"
                   end
          return "#{reason}: every model stays, with its migration, test and seeds. `padrino g model NAME -d` removes one." if reason

          uses = { @model_name.split('::').last => 'uses', nil => 'may use' }.find { |model, _| others.include?(model) }
          "Another admin #{uses.last} #{@model_name}: its model, migration, test and seeds stay." if uses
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
