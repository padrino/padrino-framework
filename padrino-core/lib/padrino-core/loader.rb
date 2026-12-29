require 'monitor'

module Padrino
  module Loader
    # The loaded state and the lock that guards it belong to the extending module (Padrino),
    # so every thread sees the same state. Extending again keeps them.
    def self.extended(base)
      return if base.instance_variable_defined?(:@_load_lock)
      base.instance_variable_set(:@_load_lock, Monitor.new)
      base.instance_variable_set(:@_loaded, false)
    end

    ##
    # Hooks to be called before a load/reload.
    #
    # @yield []
    #   The given block will be called before Padrino was loaded/reloaded.
    #
    # @return [Array<Proc>]
    #   The load/reload before hooks.
    #
    # @example
    #   before_load do
    #     pre_initialize_something
    #   end
    #
    def before_load(&block)
      @_before_load ||= Reloader::List.new(:before_load)
      @_before_load << block if block_given?
      @_before_load
    end

    ##
    # Hooks to be called after a load/reload.
    #
    # @yield []
    #   The given block will be called after Padrino was loaded/reloaded.
    #
    # @return [Array<Proc>]
    #   The load/reload hooks.
    #
    # @example
    #   after_load do
    #     SomeORM.finalize
    #   end
    #
    def after_load(&block)
      @_after_load ||= Reloader::List.new(:after_load)
      @_after_load << block if block_given?
      @_after_load
    end

    ##
    # Requires necessary dependencies as well as application files from root
    # lib and models.
    #
    # Calls from other threads while it loads wait for it to finish, then return false.
    # If it raised, the next waiting caller runs the load instead.
    # A call made while loading, from the loading thread (in any fiber), returns false.
    #
    # @return [Boolean]
    #   returns true if Padrino is not already bootstraped otherwise else.
    #
    def load!
      # Marked with a thread variable, which every fiber of the thread sees: on JRuby each fiber
      # has its own Thread.current, and on JRuby 9.4 entering the held lock again blocks.
      return false if @_loaded || Thread.current.thread_variable_get(:padrino_loading)
      @_load_lock.mon_enter
      begin
        return false if @_loaded
        Thread.current.thread_variable_set(:padrino_loading, true)
        began_at = Time.now
        @_called_from = first_caller
        Padrino.logger
        Reloader.lock!
        Reloader.run_hooks(:before_load)
        require_dependencies(*dependency_paths)
        Reloader.loaded!
        Reloader.run_hooks(:after_load)
        logger.devel "Loaded Padrino in #{Time.now - began_at} seconds"
        precompile_all_routes!
        @_loaded = true
      ensure
        Thread.current.thread_variable_set(:padrino_loading, nil)
        @_load_lock.mon_exit
      end
    end

    ##
    # Precompiles all routes if :precompile_routes is set to true
    #
    def precompile_all_routes!
      mounted_apps.each do |app|
        app_obj = app.app_obj
        next unless app_obj.respond_to?(:precompile_routes?) && app_obj.precompile_routes?
        app_obj.setup_application!
        logger.devel "Precompiled routes of #{app_obj} (routes size #{app_obj.compiled_router.routes.size})"
      end
    end

    ##
    # Clear the padrino env.
    #
    # @return [NilClass]
    #
    def clear!
      @_load_lock.synchronize do
        clear_middleware!
        mounted_apps.clear
        before_load.clear
        after_load.clear
        global_configurations.clear
        Reloader.clear! # which looks at the paths
        @_dependency_paths = nil
        @_loaded = false
        @_session_secret_warned = @_warned = nil
      end
      nil
    end

    ##
    # Method for reloading required applications and their files.
    #
    # The reload waits for the requests in progress to finish, and requests that arrive
    # meanwhile wait for it (see Reloader.exclusively).
    #
    def reload!
      Reloader.exclusively { Reloader.reload! }
    end

    ##
    # This adds the ability to instantiate {Padrino.load!} after
    # {Padrino::Application} definition.
    #
    def called_from
      @_called_from || first_caller
    end

    ##
    # Determines whether Padrino was loaded with {Padrino.load!}.
    #
    # It takes no lock, so it's safe from a trap handler; it reads false while a load is
    # still running.
    #
    # @return [Boolean]
    #   Specifies whether Padrino was loaded, in any thread.
    #
    def loaded?
      @_loaded
    end

    ##
    # Attempts to require all dependency libs that we need.
    # If you use this method we can perform correctly a Padrino.reload!
    # Another good thing that this method are dependency check, for example:
    #
    #   # models
    #   #  \-- a.rb => require something of b.rb
    #   #  \-- b.rb
    #
    # In the example above if we do:
    #
    #   Dir["/models/*.rb"].each { |r| require r }
    #
    # We get an error, because we try to require first +a.rb+ that need
    # _something_ of +b.rb+.
    #
    # With this method we don't have this problem.
    #
    # @param [Array<String>] paths
    #   The paths to require.
    #
    # @example For require all our app libs we need to do:
    #   require_dependencies("#{Padrino.root}/lib/**/*.rb")
    #
    def require_dependencies(*paths)
      options = { cyclic: true }.update(paths.last.is_a?(Hash) ? paths.pop : {})

      files = paths.flatten.flat_map { |path| Dir.glob(path).sort_by { |filename| filename.count('/') } }.uniq

      stuck = nil
      until files.empty?
        errors = {}
        fatal = loaded = nil

        files.dup.each do |file|
          tracked = Reloader.enabled? || options[:force] || options[:track]
          tracked ? Reloader.safe_load(file, options) : Reloader.untracked_load(file, app: options[:app])
          files.delete(file)
          loaded = true
        rescue NameError, LoadError => error
          errors[file] = error
          raise if Reloader.send(:tried_once?, file) || options[:cyclic] == false
          logger.devel "Cyclic dependency reload for #{error.class}: #{error.message}"
        rescue Exception => error
          # The others don't need this one, or say so themselves.
          next files.delete(file) if options[:spare]&.include?(file) && Reloader.send(:failure?, error)
          fatal = error
          break
        end

        next unless fatal || !loaded
        unless fatal
          return if (files - options[:spare].to_a).empty?
          return original_error(errors) if options[:partly] # the files left wait for something that comes later
          if stuck.nil? || errors.size < stuck # each time it brought some of them further
            stuck = errors.size
            next if Reloader.send(:lend)
          end
        end
        exception = fatal || original_error(errors)
        logger.exception exception, :short
        raise exception
      end
    end

    ##
    # Returns default list of path globs to load as dependencies.
    # Appends custom dependency patterns to the be loaded for Padrino.
    #
    # @return [Array<String>]
    #   The dependencey paths.
    #
    # @example
    #   Padrino.dependency_paths << "#{Padrino.root}/uploaders/*.rb"
    #
    def dependency_paths
      @_dependency_paths ||= Reloader::List.new(:dependency_paths, default_dependency_paths + modules_dependency_paths)
    end

    private

    ##
    # The error to raise when none of the files loads: the last one, but for those that only miss what another of the
    # files defines, as they do because of that file's own error. When all do, that of a file which a reload left out.
    #
    def original_error(errors)
      others = Reloader.send(:still_left_out).merge(errors)
      by_name = others.keys.to_h { |file| [File.basename(file, '.rb'), file] } # at a start, there is no more to go by
      cause = lambda do |file|
        error = others[file]
        missed = [Reloader.send(:file_missed_by, error), by_name[Inflections.underscore(error.name.to_s)]] if error.is_a?(NameError)
        missed&.find { |other| other != file && others.key?(other) }
      end
      original = errors.keys.reject(&cause).last
      return errors[original] if original

      last = errors.keys.last
      followed = [last]
      while (file = cause.call(followed.last))
        return errors[last] if followed.include?(file) # they miss each other's
        followed << file
      end
      others[followed.last]
    end

    def modules_dependency_paths
      modules.map(&:dependency_paths).flatten
    end

    def default_dependency_paths
      @default_dependency_paths ||= [
        "#{root}/config/database.rb",
        "#{root}/lib/**/*.rb",
        "#{root}/models/**/*.rb",
        "#{root}/shared/**/*.rb",
        "#{root}/config/apps.rb"
      ]
    end
  end
end
