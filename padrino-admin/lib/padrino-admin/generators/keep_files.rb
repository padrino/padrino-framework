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
        # The model that signs in to an admin, without its namespace: the one that its app.rb sets, or Account as the app does.
        #
        def admin_model_in(app_file)
          setting = /^\s*set[\s(]+:admin_model\s*,\s*[:'"]?((?:::)?[A-Z][\w:]*)/n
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
