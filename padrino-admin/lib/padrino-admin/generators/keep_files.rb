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
        # Tells whether the file is the app.rb of an admin: outside a comment, it names the access control or the pages, or sets the model
        # that signs in, as one does whose base class registers the access control.
        #
        def admin_app_file?(path)
          line_in_file?(path, /^[^#\n]*(?:Padrino::Admin::(?:AccessControl|Pages)|\badmin_model\b)/)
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
        # The model that signs in to an admin: the last one that its app.rb sets, or Account as Padrino does without a setting.
        #
        def admin_model_in(app_file)
          setting = /^\s*set[\s(]+(?::admin_model\s*(?:,|=>)|admin_model:)\s*[:'"]*([A-Z\x80-\xFF][\w:\x80-\xFF]*)/n
          name = File.binread(app_file).scan(setting).flatten.last if File.exist?(app_file)
          (name || 'Account').dup.force_encoding(Encoding::UTF_8)
        end

        ##
        # The same when it's certain, for a removal: nil unless app.rb has one line with admin_model in it, and that line
        # does nothing but set a name. A block, a value from ENV, a condition or a setting in another file can differ.
        #
        def certain_admin_model_in(app_file)
          lines = File.binread(app_file).scan(/^.*\badmin_model\b.*/n).grep_v(/\A\s*#/n)
          plain = /\A\s*set[\s(]+(?::admin_model\s*(?:,|=>)|admin_model:)\s*[:'"]*[A-Z\x80-\xFF][\w:\x80-\xFF]*['"]?\s*\)?\s*(?:#.*)?\z/n
          admin_model_in(app_file) if lines.size == 1 && lines.first.match?(plain)
        end

        ##
        # Why a removal leaves the models, or nil when it's certain that the one given signs in to this admin and to no
        # other. Takes the models of the other admins, nil for one that isn't certain.
        #
        def reason_to_keep_model(others)
          name   = @model_name.delete_prefix('::').force_encoding(Encoding::UTF_8)
          own    = certain_admin_model_in(destination_root(@admin_path, 'app.rb'))
          reason = if own.nil?
                     "Can't tell from #{@admin_path}/app.rb which model signs in to this admin"
                   elsif own != name
                     "This admin signs in with #{own}, not #{name}"
                   end
          return "#{reason}: every model stays, with its migration, test and seeds. `padrino g model NAME -d` removes one." if reason

          shared = others.include?(name.split('::').last)
          "Another admin #{shared ? 'uses' : 'may use'} #{name}: its model, migration, test and seeds stay." if shared || others.include?(nil)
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

        ##
        # Stops when the app.rb that was kept is that of another app: the pages of an admin wouldn't load.
        #
        def stop_for_app_without_pages
          return if line_in_file?(destination_root(@admin_path, 'app.rb'), /^[^#\n]*\bPadrino::Admin::Pages\b/)

          raise Thor::Error, "#{@admin_path}/app.rb was kept, and it has no `register Padrino::Admin::Pages`, which an admin needs. Run the generator " \
                             'in a terminal to choose whether to replace the file, or give the admin another name with -a.'
        end

        ##
        # Stops for a model whose page would be where people sign in.
        #
        def stop_for_sessions_page(model, plural)
          return unless plural == 'sessions'

          raise Thor::Error, "An admin has its page for signing in at /sessions, so #{model} can't have one there. Write a controller for it by hand, under another name."
        end

        ##
        # Returns which of +wanted+ aren't columns of the account +model+, and says what that means: none of them when the
        # model or its table can't be read, as before the migration runs.
        #
        def missing_columns(model, wanted)
          account = Padrino::Admin::Generators::Orm.new(model, orm)
          known = begin
            account.columns.map { |column| column.name.to_s }
          rescue StandardError
            []
          end
          if known.empty?
            say "The columns of #{account.klass_name} can't be read yet, so its pages get the usual fields. If it has others, run its migration, then this again.", :yellow
            return []
          end

          missing = wanted - known
          if missing.include?('role') && !account.klass.method_defined?(:role)
            say "#{account.klass_name} has no column `role`, so nobody can open /#{account.name_plural} or another page of the admin's menu: " \
                'add that column, or a method `role` that says :admin for those who may.', :yellow
          end
          missing
        end
      end
    end
  end
end
