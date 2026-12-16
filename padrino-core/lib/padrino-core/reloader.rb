require 'pathname'
require 'padrino-core/reloader/rack'
require 'padrino-core/reloader/storage'

module Padrino
  ##
  # High performance source code reloader middleware
  #
  module Reloader
    ##
    # This reloader is suited for use in a many environments because each file
    # will only be checked once and only one system call to stat(2) is made.
    #
    # Please note that this will not reload files in the background, and does so
    # only when explicitly invoked.
    #
    extend self

    # The modification times for every file in a project.
    MTIMES = {}

    # Requests and reloads take turns through this gate (see #serve and #exclusively).
    @gate = Mutex.new
    @gate_changed = ConditionVariable.new
    @readers = 0
    @writers_waiting = 0
    @writing = false
    # Counts the reloads done, so the requests that saw the same changes reload them once.
    @generation = 0
    @max_wait = 3
    # The process the gate's state belongs to: a forked child starts with its own (see #at_gate).
    @gate_pid = Process.pid
    # Thread variables, which every fiber of a thread shares (on JRuby too, where each fiber has
    # its own Thread.current): the number of requests the thread is serving (nested calls, or
    # fibers), the number of its reloads waiting for their turn, and whether one of them runs.
    # A thread counts in @readers while it serves and neither reloads nor waits to.
    SERVING = :padrino_reloader_serving
    WAITING = :padrino_reloader_waiting
    RELOADING = :padrino_reloader_reloading
    private_constant :SERVING, :WAITING, :RELOADING

    ##
    # Specified folders can be excluded from the code reload detection process.
    # Default excluded directories at Padrino.root are: test, spec, features, tmp, config, db and public
    #
    def exclude
      @_exclude ||= Set.new(%w[test spec tmp features config public db].map { |path| Padrino.root(path) })
    end

    ##
    # Tracking files for reloading slows down boot, so it's only enabled in development
    # by default. Files loaded while it's disabled are never reloaded. To reload code in
    # other environments, set +Padrino::Reloader.enabled = true+ before +Padrino.load!+.
    #
    attr_writer :enabled

    def enabled?
      @enabled.nil? ? Padrino.env == :development : @enabled
    end

    ##
    # Tells if an application's own files are tracked as they load, so they can be reloaded:
    # when reloading is enabled, or the application reloads (+set :reload, true+). Otherwise
    # they load like a plain require, which keeps boot fast.
    #
    def track?(app)
      enabled? || app_reloads?(app)
    end

    ##
    # Returns the files among +files+ that were loaded without tracking, which a reload
    # would not run again.
    #
    def untracked(files)
      files.select { |file| untracked_files.include?(figure_path(file)) }
    end

    ##
    # Specified constants can be excluded from the code unloading process.
    #
    def exclude_constants
      @_exclude_constants ||= Set.new
    end

    ##
    # Specified constants can be configured to be reloaded on every request.
    # Default included constants are: [none]
    #
    def include_constants
      @_include_constants ||= Set.new
    end

    ##
    # How long, in seconds, a reload waits for the requests in progress to finish (3 by default).
    # Past it, the reload goes ahead and logs a warning: a request paused in a debugger, or one
    # that waits for another request (calling its own server, say), can't hold up the server,
    # but the requests still running can see the reload in progress. +nil+ or +Float::INFINITY+
    # waits as long as it takes.
    #
    attr_reader :max_wait

    def max_wait=(seconds)
      unless seconds.nil? || (seconds.is_a?(Numeric) && seconds.real? && !seconds.to_f.nan? && seconds >= 0)
        raise ArgumentError, "Padrino::Reloader.max_wait must be a non-negative number of seconds or nil, not #{seconds.inspect}"
      end
      @max_wait = seconds
    end

    ##
    # Runs the block as a request: requests run together, but not while a reload runs. A request
    # that arrives during a reload, or while one waits to start, waits for it. A call nested in
    # a request or a reload, from any fiber of its thread, runs at once.
    #
    # ceiling: turns belong to threads, so under a fiber scheduler (one thread serving several
    # requests) a reload started by one of its requests doesn't wait for the others, and the
    # thread's requests don't wait for it. While one of its fibers reloads, a reload from another
    # runs at once, alongside it; one that was already waiting for the turn still waits, and
    # skips the changes reloaded meanwhile. Upgrade path: tell the reloading fiber apart from the
    # thread's others (Fiber storage, Ruby 3.2+), still letting the fibers nested in a reload run.
    #
    def serve(&block)
      thread = Thread.current
      # Interrupts (Thread#raise, Timeout) wait until the turn is taken or given back.
      Thread.handle_interrupt(Object => :never) do
        take_serving_turn(thread)
        begin
          Thread.handle_interrupt(Object => :immediate, &block)
        ensure
          give_serving_turn(thread)
        end
      end
    end

    ##
    # Runs the block alone, if the code changed: once the requests in progress have finished, or
    # max_wait seconds have passed. Called from a request, the request gives up its turn while it
    # waits and takes it back afterwards. Returns without running the block if another thread
    # reloaded the changes meanwhile, so one edit causes one reload.
    #
    def exclusively(&block)
      generation = @generation
      return unless changed?
      thread = Thread.current
      if thread.thread_variable_get(RELOADING)
        yield
        return true
      end
      Thread.handle_interrupt(Object => :never) do
        in_progress = wait_for_exclusive_turn(thread, generation)
        return unless in_progress
        reloaded = false
        begin
          warn_about_requests_in_progress(in_progress) if in_progress.positive?
          Thread.handle_interrupt(Object => :immediate, &block)
          reloaded = true
        ensure
          end_exclusive_turn(thread, reloaded)
        end
      end
    end

    ##
    # Reload apps and files with changes detected.
    #
    def reload!
      rotation do |file|
        next unless file_changed?(file)
        next skip_untracked(file) if untracked_files.include?(file)
        reload_special(file) || reload_regular(file)
      end
    end

    ##
    # Remove files and classes loaded with stat
    #
    def clear!
      MTIMES.clear
      untracked_files.clear
      Storage.clear!
    end

    ##
    # Returns true if any file changes are detected.
    #
    def changed?
      rotation do |file|
        break true if file_changed?(file)
      end
    end

    ##
    # We lock dependencies sets to prevent reloading of protected constants
    #
    def lock!
      klasses = Storage.send(:object_classes) do |klass|
        constant_name(klass)&.split('::')&.first
      end
      klasses |= Padrino.mounted_apps.map(&:app_class)
      exclude_constants.merge(klasses)
    end

    ##
    # A safe Kernel::require which issues the necessary hooks depending on results
    #
    def safe_load(file, options = {})
      began_at = Time.now
      file     = figure_path(file)
      return unless options[:force] || file_changed?(file)
      return skip_untracked(file) if untracked_files.include?(file)
      return require_excluded(file) if feature_excluded?(file)

      Storage.prepare(file) # might call #safe_load recursively
      logger.devel(file_new?(file) ? :loading : :reload, began_at, file)
      begin
        with_silence { require(file) }
        Storage.commit(file)
        update_modification_time(file)
        untracked_files.delete(file)
      rescue Exception => e
        unless options[:cyclic]
          logger.exception e, :short
          logger.error "Failed to load #{file}; removing partially defined constants"
        end
        Storage.rollback(file)
        raise
      end
    end

    ##
    # A Kernel::require for when tracking is disabled. Only the modification time is
    # recorded, so later changes are detected but the file is not reloaded.
    #
    def untracked_load(file)
      file = figure_path(file)
      features = $LOADED_FEATURES.dup
      begin
        required = with_silence { require(file) }
      rescue Exception
        rollback_untracked(file, $LOADED_FEATURES - features)
        raise
      end
      return if feature_excluded?(file) || !File.file?(file)
      # A file the reloader loaded before keeps its state: an app that reloads may track it.
      return if !required && MTIMES.key?(file)
      update_modification_time(file)
      untracked_files << file
    end

    ##
    # Removes the specified class and constant.
    #
    def remove_constant(const)
      name = constant_name(const) || return
      return if constant_excluded?(const)
      base, _, object = name.rpartition('::')
      base = base.empty? ? Object : Inflections.constantize(base)
      return if module_call(base, :autoload?, object, false) || !module_call(base, :const_defined?, object, false)
      return unless module_call(base, :const_get, object, false).equal?(const)
      module_call(base, :remove_const, object)
      logger.devel "Removed constant #{name} from #{constant_name(base)}"
    rescue NameError
      # no const to remove
    end

    ##
    # Clears the included and prepended blocks of an ActiveSupport::Concern, so that its file
    # can define them again. Its dependencies are reset by +extend ActiveSupport::Concern+.
    #
    def reset_concern(concern)
      return if constant_excluded?(concern)
      %i[@_included_block @_prepended_block].each do |ivar|
        concern.remove_instance_variable(ivar) if concern.instance_variable_defined?(ivar)
      end
      logger.devel "Reset concern #{constant_name(concern)}"
    end

    ##
    # Remove a feature from $LOADED_FEATURES so it can be required again.
    #
    def remove_feature(file)
      $LOADED_FEATURES.delete(file) unless feature_excluded?(file)
    end

    ##
    # Returns the list of special tracked files for Reloader.
    #
    def special_files
      @special_files ||= Set.new
    end

    ##
    # Sets the list of special tracked files for Reloader.
    #
    def special_files=(files)
      @special_files = Set.new(files)
    end

    private

    ##
    # Waits while a reload runs or waits to start, so a busy server can't keep a reload waiting,
    # unless the thread already holds a turn.
    #
    # ceiling: requests wait for a running reload without a time limit, so an after_load block
    # that requests the app's own server and waits for the answer waits forever. Upgrade path:
    # bound that wait too.
    #
    def take_serving_turn(thread)
      at_gate do
        unless thread.thread_variable_get(SERVING) || thread.thread_variable_get(RELOADING)
          wait_at_gate while @writing || @writers_waiting.positive?
        end
        change_turn(thread, SERVING, thread.thread_variable_get(SERVING).to_i + 1)
      end
    end

    def give_serving_turn(thread)
      at_gate do
        serving = thread.thread_variable_get(SERVING) - 1
        change_turn(thread, SERVING, (serving if serving.positive?))
        @gate_changed.broadcast if @readers.zero?
      end
    end

    ##
    # Waits until no request or other reload runs, or max_wait seconds have passed while only
    # requests run, then marks a reload as running and returns the number of requests still in
    # progress. Returns nil if another reload ends meanwhile, once no reload runs. The thread
    # gives up its own turn while it waits.
    #
    def wait_for_exclusive_turn(thread, generation)
      at_gate do
        change_turn(thread, WAITING, thread.thread_variable_get(WAITING).to_i + 1)
        @writers_waiting += 1
        taken = false
        begin
          limit = max_wait
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + limit if limit&.finite?
          until @generation != generation
            left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC) if deadline
            break taken = true unless @writing || (@readers.positive? && (left.nil? || left.positive?))
            # ConditionVariable#wait refuses a timeout past Time's range; the loop checks again on waking.
            wait_at_gate(@writing || left.nil? ? nil : [left, 3600].min)
          end
          if taken
            @writing = true
            change_turn(thread, RELOADING, true)
          else
            # A newer reload may have started: the thread's request mustn't run during it.
            wait_at_gate while @writing
          end
          @readers if taken
        ensure
          @writers_waiting -= 1
          waiting = thread.thread_variable_get(WAITING) - 1
          change_turn(thread, WAITING, (waiting if waiting.positive?))
          @gate_changed.broadcast
        end
      end
    end

    def end_exclusive_turn(thread, reloaded)
      at_gate do
        @writing = false
        @generation += 1 if reloaded
        change_turn(thread, RELOADING, nil)
        @gate_changed.broadcast
      end
    end

    ##
    # Runs the block holding @gate. In a process forked since the gate was last used, the turns
    # of the threads that didn't survive the fork are dropped first, keeping those of the thread
    # that forked, which is the child's main thread.
    #
    def at_gate
      @gate.synchronize do
        unless @gate_pid == Process.pid
          @gate_pid = Process.pid
          forker = Thread.main
          @readers = counts_as_reader?(forker) ? 1 : 0
          @writers_waiting = forker.thread_variable_get(WAITING).to_i
          @writing = forker.thread_variable_get(RELOADING) || false
        end
        yield
      end
    end

    ##
    # Waits for the gate to change, at most timeout seconds. Called holding @gate, with
    # interrupts deferred: they may stop the wait, before the caller changes anything.
    #
    def wait_at_gate(timeout = nil)
      Thread.handle_interrupt(Object => :immediate) { @gate_changed.wait(@gate, timeout) }
    end

    ##
    # Sets one of the thread's turn variables, keeping @readers in step. Called holding @gate.
    #
    def change_turn(thread, key, value)
      counted = counts_as_reader?(thread)
      thread.thread_variable_set(key, value)
      @readers += (counts_as_reader?(thread) ? 1 : 0) - (counted ? 1 : 0)
    end

    def counts_as_reader?(thread)
      thread.thread_variable_get(SERVING) && !thread.thread_variable_get(WAITING) &&
        !thread.thread_variable_get(RELOADING)
    end

    def warn_about_requests_in_progress(count)
      logger.warn "Reloading the code after waiting #{max_wait}s (Padrino::Reloader.max_wait) for the " \
                  "requests in progress to finish; #{count} still running"
    end

    ##
    # Requires a file the reloader doesn't reload, recording its modification time so that it
    # doesn't count as changed until it is edited.
    #
    def require_excluded(file)
      required = require(file)
      update_modification_time(file) if File.file?(file)
      required
    end

    ##
    # Returns absolute path of the file.
    #
    def figure_path(file)
      return file if Pathname.new(file).absolute?
      $LOAD_PATH.each do |path|
        found = File.join(path, file)
        return File.expand_path(found) if File.file?(found)
      end
      file
    end

    ##
    # Files loaded while tracking was disabled.
    #
    def untracked_files
      @untracked_files ||= Set.new
    end

    ##
    # Like Storage.rollback, removes classes defined by a file that failed partway and by
    # the app files it required, nested ones included, so they can be required again. Only
    # the failure pays for walking the constants, which keeps boot as fast as a plain require.
    #
    def rollback_untracked(file, features)
      features = features.reject { |feature| feature_excluded?(feature) || untracked_files.include?(feature) }
      features.each { |feature| $LOADED_FEATURES.delete(feature) }
      remove_classes_defined_in(Set.new(features << file), Object, Set.new.compare_by_identity, File.join(Padrino.root, ''))
    end

    ##
    # Removes the classes in the namespace whose constant one of the files defined, and looks
    # in the namespaces defined under root (Padrino.root, with a trailing slash) for nested ones.
    # It's best effort: a constant whose own methods raise is kept, as it would be without
    # this, and the retry goes on.
    #
    # ceiling: a class nested in a namespace first defined outside Padrino.root (a gem's) is
    # kept, so retrying its file can raise a superclass mismatch. Upgrade path: look up every
    # class (Storage's all_classes) by its full name, which costs about 1.5 ms per failure.
    #
    def remove_classes_defined_in(files, namespace, seen, root)
      return unless seen.add?(namespace)
      module_call(namespace, :constants, false).each do |name|
        next if module_call(namespace, :autoload?, name, false)
        location = module_call(namespace, :const_source_location, name)&.first
        next unless location && (files.include?(location) || location.start_with?(root))
        value = module_call(namespace, :const_get, name, false)
        case value # case doesn't call value, which can be a BasicObject
        when ::Class
          if !files.include?(location)
            remove_classes_defined_in(files, value, seen, root)
          elsif ::Object.equal?(namespace) ? constant_name(value) == name.to_s : retry_needs_removal?(value, namespace, name)
            remove_constant(value) # not through an alias such as Ref = ::Account
          end
        when ::Module
          remove_classes_defined_in(files, value, seen, root)
        end
      rescue StandardError => e
        logger.devel "Kept #{name} in #{constant_name(namespace)} on retry: #{e.class}"
      end
    end

    ##
    # Tells if a nested class must go before its file runs again: only one whose superclass has
    # no name (Struct.new(...), Class.new), since its retry can't match. Others are kept, so a
    # deeper file that reopens the class without its superclass still works.
    #
    def retry_needs_removal?(klass, namespace, name)
      constant_name(klass) == "#{constant_name(namespace)}::#{name}" &&
        constant_name(module_call(klass, :superclass)).nil?
    end

    ##
    # Warns that a changed file can't be reloaded because it was loaded without tracking.
    #
    def skip_untracked(file)
      logger.warn "Skipping reload of #{file}, it was loaded with Padrino::Reloader disabled. " \
                  'Set Padrino::Reloader.enabled = true before Padrino.load! to reload it'
      update_modification_time(file)
    end

    ##
    # Reloads the file if it's special. For now it's only I18n locale files.
    #
    def reload_special(file)
      return unless special_files.any? { |special_file| File.identical?(special_file, file) }
      if defined?(I18n)
        began_at = Time.now
        I18n.reload!
        update_modification_time(file)
        logger.devel :reload, began_at, file
      end
      true
    end

    ##
    # Reloads ruby file and applications dependent on it.
    #
    def reload_regular(file)
      apps = mounted_apps_of(file)
      if apps.empty?
        dependents = reloadable_apps.select { |app| app.app_obj.dependencies.include?(file) }
        # An app that keeps itself (its reload! returns false) doesn't want the file run again on top.
        kept = dependents.select { |app| app.app_obj.reload! == false }
        kept.empty? ? safe_load(file) : update_modification_time(file)
      else
        apps.each { |app| app.app_obj.reload! }
        update_modification_time(file)
      end
    end

    ###
    # Macro for mtime update.
    #
    def update_modification_time(file)
      MTIMES[file] = File.mtime(file)
    end

    ###
    # Returns true if the file is new or it's modification time changed.
    #
    def file_changed?(file)
      file_new?(file) || File.mtime(file) > MTIMES[file]
    end

    ###
    # Returns true if the file is new.
    #
    def file_new?(file)
      MTIMES[file].nil?
    end

    ##
    # Searches Ruby files in your +Padrino.load_paths+ , Padrino::Application.load_paths
    # and monitors them for any changes.
    #
    def rotation
      files_for_rotation.each do |file|
        file = File.expand_path(file)
        next if path_excluded?(file) || !File.file?(file)
        yield file
      end
      nil
    end

    ##
    # Creates an array of paths for use in #rotation.
    #
    def files_for_rotation
      files = Set.new
      Padrino.dependency_paths.each do |path|
        files += Dir.glob(path)
      end
      reloadable_apps.each do |app|
        files << app.app_file
        files += Dir.glob(app.app_obj.prerequisites)
        files += app.app_obj.dependencies
      end
      files + special_files
    end

    ##
    # Tells if a feature should be excluded from Reloader tracking.
    #
    def feature_excluded?(file)
      !path_inside?(file, Padrino.root) || path_excluded?(file)
    end

    ##
    # Tells if the file is in one of the excluded paths, or is one of them.
    #
    def path_excluded?(file)
      exclude.any? { |excluded_path| path_inside?(file, excluded_path) }
    end

    ##
    # Tells if the file is the path itself or inside it, so /app-gem isn't inside /app.
    #
    def path_inside?(file, path)
      file == path || file.start_with?(File.join(path, ''))
    end

    ##
    # Tells if a constant should be excluded from Reloader routines.
    #
    def constant_excluded?(const)
      return true if external_constant?(const)
      name = constant_name(const)
      (exclude_constants - include_constants).any? do |excluded|
        excluded = excluded.to_s
        name == excluded || name.start_with?("#{excluded}::")
      end
    end

    ##
    # Tells if a constant belongs to code the reloader doesn't track, so it's kept on reload.
    # Tracked code is in Padrino.root, outside the excluded paths or in an excluded file
    # that was run with +load+ (which runs it again, so its classes are removed).
    #
    # A constant whose name was first defined in untracked code is kept, even when tracked
    # files add methods to it: the untracked file isn't run again, so a removed class would
    # come back without its methods. A tracked file that reopens it runs again on reload,
    # so its edited and added methods apply, but the methods it deletes or renames stay
    # until the app restarts. Ruby records only the first definition of a name, so a class
    # that a tracked file defines before the untracked file that owns it counts as tracked,
    # and a name first defined by eval without a file name, or from a relative path, counts
    # as untracked wherever it runs. A kept class keeps its superclass, so a project file that
    # gives it one that was reloaded raises a superclass mismatch until the app restarts.
    #
    # Otherwise a constant with a method that has no Ruby source (Struct and Data members,
    # an alias of a built-in method) is removed, unless its name has no Ruby source line
    # (C or Java code defined it).
    # Any other constant is kept only when it has methods and all of them were defined in
    # untracked code.
    #
    def external_constant?(const)
      file, line = constant_location(const)
      return true if file && untracked_source?(file)
      sources = object_sources(const)
      # C extensions define their constants at line 0 of the library file.
      return line.to_i < 1 if sources.delete?(nil)
      # consider methodless constants named in tracked code, or of unknown origin, not external
      return false if sources.empty?
      sources.all? { |source| untracked_source?(source) }
    end

    ##
    # Tells if a file holds code the reloader doesn't track: it's outside Padrino.root,
    # or in an excluded path and was required (a file run with +load+ runs again).
    #
    def untracked_source?(file)
      !path_inside?(file, Padrino.root) || (path_excluded?(file) && $LOADED_FEATURES.include?(file))
    end

    ##
    # Returns the file and line where the constant's name was defined, if known.
    #
    def constant_location(const)
      base, _, object = constant_name(const).to_s.rpartition('::')
      return if object.empty?
      base = base.empty? ? Object : Inflections.constantize(base)
      module_call(base, :const_source_location, object)
    rescue NameError, ArgumentError # JRuby's Java packages raise ArgumentError
      nil
    end

    ##
    # Gets all the sources in which target class is defined, with nil for
    # a method that has no Ruby source.
    #
    # Note: Method#source_location is for Ruby 1.9.3+ only.
    #
    def object_sources(target)
      sources = Set.new
      target.methods.each do |method_name|
        next unless method_name.is_a?(Symbol)

        method_object = target.method(method_name)
        sources << method_object.source_location&.first if method_object.owner == target.singleton_class
      end

      target.instance_methods.each do |method_name|
        next unless method_name.is_a?(Symbol)

        method_object = target.instance_method(method_name)
        sources << method_object.source_location&.first if method_object.owner == target
      end
      sources
    end

    ##
    # Return the mounted_apps providing the app location.
    # Can be an array because in one app.rb we can define multiple Padrino::Application.
    #
    def mounted_apps_of(file)
      Padrino.mounted_apps.select { |app| File.identical?(file, app.app_file) }
    end

    ##
    # Return the apps that allow reloading.
    #
    def reloadable_apps
      Padrino.mounted_apps.select do |app|
        next unless path_inside?(app.app_file, Padrino.root)
        app_reloads?(app.app_obj)
      end
    end

    ##
    # Tells if the application reloads its files when they change (its +reload+ setting).
    #
    def app_reloads?(app)
      app.respond_to?(:reload) && app.reload?
    end

    ##
    # Disables output, yields block, switches output back.
    #
    def with_silence
      verbosity_level, $-v = $-v, nil
      yield
    ensure
      $-v = verbosity_level
    end

    # Module's own methods (and Class#superclass) as Ruby defines them, so a class or module that overrides one
    # (+name+, +constants+, ...) is still found by its constant and can't break a reload.
    MODULE_METHODS = %i[name constants autoload? const_defined? const_get const_source_location remove_const]
                     .to_h { |method| [method, ::Module.instance_method(method)] }
                     .merge(superclass: ::Class.instance_method(:superclass)).freeze
    private_constant :MODULE_METHODS

    def module_call(mod, method, *args)
      MODULE_METHODS.fetch(method).bind_call(mod, *args)
    end

    def constant_name(constant)
      module_call(constant, :name)
    end
  end
end
