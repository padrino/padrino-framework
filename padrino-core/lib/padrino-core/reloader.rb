require 'pathname'
require 'padrino-core/reloader/rack'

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
    # Default excluded directories at Padrino.root are: test, spec, features, tmp, config, db and public,
    # and the folder of the gems when they are installed in the project (in vendor/bundle, say).
    #
    def exclude
      @_exclude ||= Set.new(%w[test spec tmp features config public db].map { |path| Padrino.root(path) } + gem_folders)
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
    # max_wait seconds have passed. If it fails, the code counts as changed, for the next request
    # to do the whole reload again. Called from a request, the request gives up its turn while it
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
          @unfinished = !reloaded
          end_exclusive_turn(thread, reloaded)
        end
      end
    end

    ##
    # Reload apps and files with changes detected.
    #
    def reload!
      reload_dependencies if dependencies_changed?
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
      files = tracked_files
      forget(files, project_constants(files), modules: true)
      MTIMES.clear
      required_files.clear
      untracked_files.clear
      @unfinished = false
    end

    ##
    # Returns true if any file changes are detected.
    #
    def changed?
      return true if @unfinished || files_deleted?
      rotation do |file|
        break true if file_changed?(file)
      end
    end

    ##
    # Protects what was loaded before Padrino.load!, by config/boot.rb say: a file that is edited
    # still runs again, but the constants it defined stay.
    #
    def lock!
      locked_files.merge($LOADED_FEATURES)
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

      if $LOADED_FEATURES.include?(file)
        # Another file required it.
        return update_modification_time(file) if file_new?(file) && !options[:force]
        forget([file])
      end
      logger.devel(file_new?(file) ? :loading : :reload, began_at, file)
      source_paths([file]).each { |path| kept_concerns.delete(path)&.each { |concern| reset_concern(concern) } }
      features = $LOADED_FEATURES.size
      removed = {}
      begin
        modified = File.mtime(file)
        with_silence { require(file) }
        MTIMES[file] = modified
      rescue Exception => e
        unless options[:cyclic]
          logger.exception e, :short
          logger.error "Failed to load #{file}; removing partially defined constants"
        end
        forget([file])
        retry if remove_mismatched(e, removed)
        raise
      ensure
        track_required(file, $LOADED_FEATURES.drop(features))
      end
    end

    ##
    # Makes the files of an application, and the files that only they required, run again when they
    # are next required. Their classes go; their modules stay, since the application includes them.
    #
    def unload(files)
      forget(with_required(files))
    end

    ##
    # A Kernel::require for when tracking is disabled. Only the modification time is
    # recorded, so later changes are detected but the file is not reloaded.
    #
    def untracked_load(file, app: false)
      file = figure_path(file)
      features = $LOADED_FEATURES.dup
      begin
        required = with_silence { require(file) }
      rescue Exception
        app ? forget([file]) : rollback_untracked(file, $LOADED_FEATURES - features)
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
      remove_from(base, object, name)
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
      return File.expand_path(file) if Pathname.new(file).absolute?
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
    # Removes the classes defined by a file that failed partway and by the project files it
    # required, so they can be required again. Only the failure pays for
    # walking Object.constants, which keeps boot as fast as a plain require.
    #
    def rollback_untracked(file, features)
      features = features.reject { |feature| feature_excluded?(feature) || untracked_files.include?(feature) }
      features.each { |feature| $LOADED_FEATURES.delete(feature) }
      files = Set.new(features << file)
      Object.constants.each do |name|
        next if Object.autoload?(name)
        next unless files.include?(Object.const_source_location(name)&.first)
        klass = Object.const_get(name)
        remove_constant(klass) if klass.is_a?(Class)
      end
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
    # Runs the files changed in models, lib and the other folders loaded ahead of the applications
    # again, with every model and the files that name something they define. Then the applications
    # run again too, as at boot.
    #
    def reload_dependencies
      files = reloadable_files - reloadable_apps.flat_map { |app| own_files(app) }
      constants = project_constants
      group = with_dependents(files, constants)
      forget(group, constants, modules: true)
      # The files of the modules in use first, so nothing includes one with its old hooks. The group
      # too: a file outside the globs is only required by another, which may not run again.
      in_use = constants.select { |constant| constant.in_use && group.include?(constant.file) }
      in_use.each { |constant| start_over(constant.value) if constant.class? } # an application's superclass, or itself
      Padrino.require_dependencies(in_use.map(&:file), dependency_globs, group.to_a, track: true)
      reloadable_apps.each { |app| app.app_obj.reload! }
    end

    ##
    # Clears an application that only others inherit from, or its filters and routes would be there
    # twice. Mounted ones do it in their reload!.
    #
    def start_over(app)
      return if Padrino.mounted_apps.any? { |mounted| mounted.app_obj.equal?(app) }
      app.respond_to?(:start_over, true) ? app.send(:start_over) : app.reset!
    end

    ##
    # Adds the files that must run again with the changed ones: the models, which the ORMs link to each other
    # by table or association name, and any file whose source has the name of a constant that goes away.
    #
    def with_dependents(files, constants)
      group, others = files.partition { |file| !File.file?(file) || file_changed?(file) || (model_file?(file) && !locked_files.include?(file)) }
      group = Set.new(group)
      sources = (others - locked_files.to_a).to_h { |file| [file, File.binread(file)] }
      loop do
        names = names_going_away(constants, group)
        # As whole words, byte by byte, since a file may have any encoding.
        words = /(?<![\w\x80-\xff])(?:#{names.join('|')})(?![\w\x80-\xff])/n
        found = names.empty? ? [] : sources.keys.select { |file| sources[file].match?(words) }
        return group if found.empty?
        found.each { |file| group << file && sources.delete(file) }
      end
    end

    ##
    # The names of the constants that go away with the files, or are in use and run again, but for
    # those inside another, which can't be used without naming it.
    #
    def names_going_away(constants, files)
      paths = source_paths(files)
      going = mark_removable(constants, paths).select { |constant| constant.removable || (constant.in_use && paths.include?(constant.file)) }
      gone  = {}.compare_by_identity
      going.each { |constant| gone[constant.value] = true if constant.named }
      going.reject { |constant| gone[constant.namespace] }.map { |constant| constant.name.to_s.b }
    end

    def model_file?(file)
      file.delete_prefix(Padrino.root).match?(%r{/models(/|\.rb\z)})
    end

    def dependencies_changed?
      return true if @unfinished || files_deleted?
      own = reloadable_apps.flat_map { |app| own_files(app) }
      rotation do |file|
        break true if file_changed?(file) && tracked?(file) && !own.include?(file)
      end
    end

    def files_deleted?
      MTIMES.each_key.any? { |file| !File.file?(file) && tracked?(file) }
    end

    def tracked_files
      MTIMES.keys.select { |file| tracked?(file) }
    end

    ##
    # The tracked files that a reload runs again when they change, and the deleted ones.
    #
    def reloadable_files
      watched = files_for_rotation
      tracked_files.select { |file| watched.include?(file) || !File.file?(file) }
    end

    ##
    # Tells if a reload may run the file again. The file of an application that doesn't reload
    # may be watched as a dependency, but its removal doesn't count.
    #
    def tracked?(file)
      return false if untracked_files.include?(file) || feature_excluded?(file) || special?(file)
      File.file?(file) || (Padrino.mounted_apps - reloadable_apps).none? { |app| path_inside?(file, app.app_root) }
    end

    ##
    # The files that only other files require, by the file that required them first. They are
    # tracked with it.
    #
    def required_files
      @required_files ||= {}
    end

    def track_required(file, features)
      features = features.select { |feature| feature.end_with?('.rb') && !feature_excluded?(feature) }
      return if features.empty?
      features.each { |feature| update_modification_time(feature) if file_new?(feature) }
      required_files[file] = (required_files[file] || []) | features
    end

    def with_required(files)
      required = files.flat_map { |file| required_files.fetch(file, []) }
      required.empty? ? files : files | (required - dependency_files)
    end

    ##
    # The files that an application runs again itself, in its reload!.
    #
    def own_files(app)
      with_required([app.app_file, *(app.app_obj.dependencies if app.app_obj.respond_to?(:dependencies))])
    end

    def locked_files
      @locked_files ||= Set.new
    end

    def dependency_globs
      Padrino.dependency_paths + reloadable_apps.flat_map { |app| app.app_obj.prerequisites }
    end

    def dependency_files
      dependency_globs.flat_map { |glob| Dir.glob(glob) }
    end

    ##
    # Removes what the files defined, so they can run again: their classes and, with
    # modules: true, their modules and other constants.
    #
    def forget(files, constants = project_constants, modules: false)
      files = files.reject { |file| feature_excluded?(file) }
      paths = source_paths(files)
      mark_removable(constants, paths)
      files.each { |file| MTIMES.delete(file) }
      $LOADED_FEATURES.reject! { |feature| paths.include?(feature) }
      constants.each do |constant|
        next if !paths.include?(constant.file) || module_call(constant.namespace, :frozen?)
        if constant.removable && (modules || constant.class?)
          remove_from(constant.namespace, constant.name, constant.path)
        elsif constant.named && defined?(::ActiveSupport::Concern) && ::ActiveSupport::Concern === constant.value
          (kept_concerns[constant.file] ||= []) << constant.value
        end
      end
    end

    ##
    # The concerns that stay while their files run again, by file. Each is reset just before its
    # file runs, since a class that includes it before that still needs its blocks.
    #
    def kept_concerns
      @kept_concerns ||= {}
    end

    ##
    # The files as Ruby reports them for the constants they set: JRuby resolves symlinks.
    #
    def source_paths(files)
      Set.new(files.flat_map { |file| File.exist?(file) ? [file, File.realpath(file)] : [file] })
    end

    ##
    # A constant, where it was set, whether its value is the class or module that has its name (and
    # not an alias, or another kind of value), and whether something that no reload replaces uses it.
    #
    Constant = Struct.new(:namespace, :name, :path, :file, :value, :named, :in_use, :removable) do
      def class?
        named && ::Class === value
      end
    end
    private_constant :Constant

    ##
    # The constants that the files of the project set, those of a class or module before itself.
    # The modules of gems are searched too, since the project can define constants in them.
    #
    # The ones in use are the modules of any class or module that stays (an application, or one that no
    # +reloadable+ file sets, as those of gems), and the classes that an application inherits from. They
    # stay, and their files open them again: it would keep the old ones otherwise, and get the new ones
    # on top.
    #
    # ceiling: Ruby doesn't list private constants, so the file of a private class whose namespace stays
    # opens it again, or replaces it if its superclass changed (see #remove_mismatched). Upgrade path:
    # none known in plain Ruby.
    #
    def project_constants(reloadable = reloadable_files)
      found = []
      project_file = project_file_pattern
      reloadable = source_paths(reloadable)
      ancestors = {}.compare_by_identity
      with_silence do
        search_constants(::Object, '') do |constant|
          ours = project_file.match?(constant.file)
          found << constant if ours
          next if !constant.named || (ours && !kept?(constant) && reloadable.include?(constant.file))
          app = application?(constant.value)
          [constant.value, module_call(constant.value, :singleton_class)].each do |heir|
            module_call(heir, :ancestors).each { |mod| ancestors[mod] = true if app || !(::Class === mod) }
          end
        end
      end
      found.each { |constant| constant.in_use = constant.named && ancestors[constant.value] }
    end

    ##
    # Matches the files of the project, as Ruby reports them, but not those of the gems installed in it.
    #
    def project_file_pattern
      root, gems = [[Padrino.root], gem_folders].map { |folders| Regexp.union(source_paths(folders).map { |folder| File.join(folder, '') }) }
      /\A(?!#{gems})#{root}/
    end

    ##
    # The folders in the project that gems are installed in.
    #
    def gem_folders
      Gem.path.select { |path| path_inside?(path, Padrino.root) }
    end

    def search_constants(namespace, prefix, &block)
      module_call(namespace, :constants, false).each do |name|
        next if module_call(namespace, :autoload?, name, false)
        value = module_call(namespace, :const_get, name, false)
        path  = "#{prefix}#{name}"
        named = ::Module === value && constant_name(value) == path
        search_constants(value, "#{path}::", &block) if named && !::Object.equal?(value)
        file  = module_call(namespace, :const_source_location, name, false)&.first || nil # Ruby 3.0 and older give false for none
        yield Constant.new(namespace, name, path, file, value, named)
      rescue NameError # JRuby lists Java constants that it can't get
        next
      end
    end

    ##
    # Marks the constants that go away when the files run again. A module stays if the project set
    # something in it that stays, and a module or class if it is in use (see #project_constants).
    #
    def mark_removable(constants, files)
      held = {}.compare_by_identity
      constants.each do |constant|
        constant.removable = files.include?(constant.file) && !kept?(constant) && !constant.in_use &&
                             (constant.class? || !held[constant.value])
        held[constant.namespace] = true unless constant.removable
      end
    end

    def kept?(constant)
      return true if excluded_name?(constant.path) || (constant.named && application?(constant.value))
      locked_files.include?(constant.file) && include_constants.none? { |name| name.to_s == constant.path }
    end

    ##
    # Removes the class of a "superclass mismatch" that the file which raised it had defined itself:
    # a private class, or one of a file run with +load+, which #forget doesn't find. Returns whether
    # the file can run again. +removed+ has those of its earlier tries, which each try defines again.
    #
    def remove_mismatched(error, removed)
      location = error.backtrace_locations&.first if error.is_a?(TypeError)
      name = error.message[/superclass mismatch for class (?:\S+::)?([^\s:]+)/, 1] if location
      return if name.nil? || removed.key?(name)
      removed[name] = [location.path, location.absolute_path].grep(project_file_pattern)
      gone = []
      modules = { ::Object => '' }.compare_by_identity
      with_silence { search_constants(::Object, '') { |constant| modules[constant.value] ||= "#{constant.path}::" if constant.named } }
      modules.to_a.product(removed.to_a) do |(namespace, prefix), (constant, files)|
        next unless files.include?(module_call(namespace, :const_source_location, constant, false)&.first)
        next if kept?(Constant.new(namespace, constant, "#{prefix}#{constant}", files.first))
        remove_from(namespace, constant, "#{prefix}#{constant}")
        gone << constant
      end
      gone.include?(name)
    end

    def remove_from(namespace, name, path)
      module_call(namespace, :remove_const, name)
      logger.devel "Removed constant #{path} from #{constant_name(namespace)}"
    end

    ##
    # Reloads the file if it's special. For now it's only I18n locale files.
    #
    def reload_special(file)
      return unless special?(file)
      if defined?(I18n)
        began_at = Time.now
        I18n.reload!
        update_modification_time(file)
        logger.devel :reload, began_at, file
      end
      true
    end

    def special?(file)
      special_files.any? { |special_file| File.identical?(special_file, file) }
    end

    ##
    # Reloads the applications that the file belongs to. A file outside the project doesn't run again.
    #
    def reload_regular(file)
      return require_excluded(file) if feature_excluded?(file)
      apps = mounted_apps_of(file) | reloadable_apps.select { |app| own_files(app).include?(file) }
      return if apps.empty?
      modified = File.mtime(file)
      apps.each { |app| app.app_obj.reload! }
      # An app that keeps itself (its reload! returns false) leaves the file as changed.
      MTIMES[file] = modified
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
      files = dependency_files + reloadable_apps.flat_map { |app| own_files(app) }
      Set.new(with_required(files)) + special_files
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
    # Tells if a class or module stays whatever is reloaded: it's an application, it's excluded by
    # name, or it was defined outside the files of the project (by a gem, a C extension, Java).
    #
    def constant_excluded?(const)
      name = constant_name(const)
      file, line = constant_location(name)
      file.nil? || line < 1 || feature_excluded?(file) || application?(const) || excluded_name?(name)
    end

    def excluded_name?(name)
      (exclude_constants - include_constants).any? do |excluded|
        excluded = excluded.to_s
        name == excluded || name.start_with?("#{excluded}::")
      end
    end

    def application?(const)
      ::Class === const && (const <= Padrino::Application || Padrino::Mounter::ApplicationExtension === const)
    end

    ##
    # Returns the file and line where the constant was defined, if known.
    #
    def constant_location(name)
      base, _, object = name.to_s.rpartition('::')
      return if object.empty?
      module_call(base.empty? ? Object : Inflections.constantize(base), :const_source_location, object)
    rescue NameError, ArgumentError # JRuby's Java packages raise ArgumentError
      nil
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

    # Module's own methods as Ruby defines them, so a class or module that overrides one
    # (+name+, +const_get+, ...) is still found by its constant and can't break a reload.
    MODULE_METHODS = %i[name constants autoload? const_defined? const_get const_source_location remove_const frozen? ancestors singleton_class]
                     .to_h { |method| [method, ::Module.instance_method(method)] }.freeze
    private_constant :MODULE_METHODS

    def module_call(mod, method, *args)
      MODULE_METHODS.fetch(method).bind_call(mod, *args)
    end

    def constant_name(constant)
      module_call(constant, :name)
    end
  end
end
