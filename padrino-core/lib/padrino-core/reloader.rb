require 'monitor'
require 'pathname'
require 'padrino-core/reloader/errors'
require 'padrino-core/reloader/journal'
require 'padrino-core/reloader/last_load'
require 'padrino-core/reloader/list'
require 'padrino-core/reloader/rack'
require 'padrino-core/reloader/texts'
require 'padrino-core/reloader/turns'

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

    # Held by a request that writes down what it loaded: requests run together, truly in parallel on JRuby. Not while
    # one loads a file, since that could wait for another request that is loading it, too.
    RECORDS = Monitor.new
    private_constant :RECORDS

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
    # Loads the code of the project again: models, lib, config/apps.rb and the applications. An edited text (a
    # locale file) does the same, as the code can have read it.
    #
    def reload!
      refused, changed = changed_files.partition { |file| refused_files.include?(file) }
      refused.each { |file| skip_untracked(file) }
      return if changed.empty? && refused.any? && !@last_load
      code = changed - locale_files
      excluded, edited = code.partition { |file| feature_excluded?(file) }
      excluded.each { |file| safe_load(file) } if edited.empty? && !@last_load
      load_again(edited)
    end

    ##
    # Unloads the code of the project, then does what Padrino.load! did: runs the before_load hooks, loads the
    # dependencies, config/apps.rb last, which mounts the applications, and runs the after_load hooks. Then it
    # loads what came after that at the boot, and sets the applications up. The files of a given application run
    # again too, mounted or not. If it fails, the next call starts over, from the same LastLoad. So does this one,
    # once, if a hook turns out to need what requests had loaded (see #lend), and the next ones load that ahead of it.
    #
    # @private
    def load_again(edited = [], app: nil)
      return if @loading # a hook asks for it
      known = lent_ahead.dup
      requested = RECORDS.synchronize { [borrowed_files, requested_files].map { |files| [files, files.dup] } }
      count = known.size
      begin
        @loading = true
        failures.clear
        give_connections_back { in_first_language { without_app_texts { load_project(edited, app) } } }
        warn_of(left_out)
      rescue *FAILURES => e
        if lent_ahead.size > count
          count = lent_ahead.size
          logger.devel "Loading the code again, now with what requests had loaded ahead of the hooks: #{e.message} (#{e.class})"
          retry
        end
        lent_ahead.replace(known) # it didn't help
        # No request had asked for what #lend loaded.
        RECORDS.synchronize { requested.each { |files, before| files.subtract(@last_load.again.to_a - before.to_a) } } if @last_load
        original = original_error({ '' => e }, not_loaded) # a hook or an application can miss a file that couldn't load
        warn_of(not_loaded, original)
        raise original
      ensure
        @loading = nil
        @openings&.disable
        unopened.clear
      end
    end

    ##
    # Runs the hooks, and records what they add to Padrino, as for a file.
    #
    # @private
    def run_hooks(name)
      lending(name) { journal.record(name) { Padrino.public_send(name).each(&:call) } }
      @last_language = I18n.locale if name == :after_load && !@loading && defined?(I18n)
      record_autoloads if name == :before_load && @loaded_files.nil? && enabled?
    end

    ##
    # Marks that the dependencies are loaded: a reload brings back what is there by then ahead of what comes later.
    #
    # @private
    def loaded!
      @loaded_files = Set.new(MTIMES.keys + $LOADED_FEATURES)
      failures.clear
      return unless any_app_reloads?
      with_silence { all_constants(within: project_file_pattern) }
      locale_files.each { |file| update_modification_time(file) if file_new?(file) && File.file?(file) }
    end

    ##
    # Runs the block, which sets the applications up. Records the language if they set one (see #in_first_language).
    #
    # @private
    def set_up
      language = I18n.locale if defined?(I18n)
      yield
      @last_language = I18n.locale if defined?(I18n) && I18n.locale != language
    end

    ##
    # Records what loads with +autoload+, ahead of the files that may name it.
    #
    # @private
    def record_autoloads(**options)
      with_silence { all_constants(**options) }
    end

    ##
    # Records the file of an application that was loaded before it's mounted, by boot.rb or an initializer say:
    # what mounts it by its name relies on that, so a reload loads it ahead, too.
    #
    # @private
    def record_loaded(file)
      file = File.expand_path(file)
      update_modification_time(file) if file_new?(file) && $LOADED_FEATURES.include?(file) && !feature_excluded?(file)
    end

    ##
    # Remembers the root that the application sets itself, if it does, ahead of the one that its mount sets.
    #
    # @private
    def record_root(app)
      return if app.instance_variable_defined?(:@_own_root)
      app.instance_variable_set(:@_own_root, (app.method(:root).unbind if app.singleton_class.method_defined?(:root, false)))
    end

    ##
    # Gives an application that a reload defines the root it has as the server starts, when none is mounted yet: what
    # it inherits from one that stayed is the root of that one's mount.
    #
    # @private
    def inherit_root(app)
      return unless @own_roots && app.ancestors.any? { |parent| parent.instance_variable_defined?(:@_own_root) }
      own = app.ancestors.grep(Class).lazy.filter_map do |parent|
        next parent.instance_variable_get(:@_own_root) if parent.instance_variable_defined?(:@_own_root)
        parent.method(:root).unbind if parent.singleton_class.method_defined?(:root, false)
      end.first
      app.extend(::Module.new { define_method(:root) { own.bind(self).call } }.tap { |inherited| @own_roots << inherited })
    end

    ##
    # Tells if the application reloads when the code changes: one that a file of the project defines, unless it
    # says otherwise (+set :reload, false+). Any other is a Rack application like those of a gem, and stays.
    #
    # @private
    def app_reloads?(app)
      file, = constant_location(constant_name(app)) if ::Module === app
      file &&= File.expand_path(file)
      return false unless file && project_file_pattern.match?(file)
      app.respond_to?(:reload?) ? app.reload? : enabled?
    end

    ##
    # Tells if any of the mounted applications reloads.
    #
    # @private
    def any_app_reloads?
      reloading_apps.any?
    end

    ##
    # The number of times the code was loaded again.
    #
    # @private
    def loads
      @loads ||= 0
    end

    ##
    # What was added to Padrino's lists since the last load began.
    #
    # @private
    def journal
      @journal ||= Journal.new
    end

    ##
    # The order of the files of texts.
    #
    # @private
    def texts
      @texts ||= Texts.new
    end

    ##
    # What the files and hooks of a project add to.
    #
    LISTS = %i[before_load after_load global_configurations middleware mounted_apps dependency_paths gems modules].freeze
    private_constant :LISTS

    ##
    # What the block gives for each of these lists, by name: a copy of the list itself without one.
    #
    # @private
    def lists
      LISTS.to_h do |name|
        list = Padrino.public_send(name)
        [name, block_given? ? yield(name, list) : list.dup]
      end
    end

    ##
    # Unloads the files loaded so far, but for those of applications.
    #
    def clear!
      @stayed = @adrift = nil # whose files are unloaded too
      constants = with_silence { all_constants }
      unload(tracked_files - constants.select { |constant| application?(constant.value) }.map(&:file), constants, modules: true)
      [MTIMES, untracked_files, loaders, chains, parts, early_files, ahead_files, own_files, app_listed, borrowed_files, requested_files,
       constant_files, left_out, failures, autoloads].each(&:clear)
      @steady_files = @recorded = @recorded_at = @doubted_times = nil
      @unfinished = false
      @journal = @last_load = @started_with = @loaded_files = @loaded_last = @deleted_files = @lost_files = @lent_ahead = @error = @looked_at = @texts = @first_language = @last_language = nil
    end

    ##
    # Returns true if any file changes are detected.
    #
    def changed?
      @unfinished || changed_files.any?
    end

    ##
    # Protects what was loaded before Padrino.load!, by config/boot.rb say: a file that is edited
    # still runs again, but the constants it defined stay.
    #
    def lock!
      remember_language
      locked_files.merge($LOADED_FEATURES)
    end

    ##
    # A safe Kernel::require which issues the necessary hooks depending on results
    #
    def safe_load(file, options = {})
      began_at = Time.now
      file     = figure_path(file)
      return load_for_request(file, force: options[:force]) if @steady_files && !reloading? && !options[:app]

      own_files << file if loading_files.empty? && !options[:app] # also when another one required it already
      app_listed << file if options[:app]
      return unless options[:force] || file_changed?(file)
      return skip_untracked(file) if untracked_files.include?(file)
      return require_excluded(file) if feature_excluded?(file)

      return if loading_files.include?(file) # it loads its own folder, say
      if $LOADED_FEATURES.include?(file)
        # Another file required it.
        return update_modification_time(file) if file_new?(file) && !options[:force]
        give_up(file)
      end
      logger.devel(file_new?(file) ? :loading : :reload, began_at, file)
      removed = {}
      settled = false
      required = []
      begin
        loading_files << file
        modified = File.mtime(file)
        journal.record(file) { track_required(required) { with_silence { require(file) } } }
        MTIMES[file] = modified
        loaders[file] = loading_files.first
        chains[file] = loading_files.to_a
        settled = true
      rescue Exception => e
        unless options[:cyclic]
          logger.exception e, :short
          logger.error "Failed to load #{file}; removing partially defined constants"
        end
        # With what it required, which may have opened its class again. What it loaded with require_dependencies
        # has finished, and others may need it. What these added to Padrino stays, as in production.
        give_up(file, required, apps: !@last_load.nil? && !options[:cyclic])
        retry if remove_mismatched(e, removed)
        settled = true
        raise
      ensure
        loading_files.delete(file)
        give_up(file, required) unless settled # a throw (Timeout before Ruby 3.3) or Thread#kill, which nothing rescues
      end
    end

    ##
    # Loads a file as Kernel#require does, since requests run together, with the threads they start: what they load
    # is recorded as each one ends (see #record_requested), and an edit is for the next reload. A file that failed
    # starts over the next time.
    #
    def load_for_request(file, force: false)
      RECORDS.synchronize { give_up(file) } if force
      return if $LOADED_FEATURES.include?(file)
      logger.devel(:loading, Time.now, file)
      removed = {}
      RECORDS.synchronize { requiring << file }
      begin
        with_silence { require(file) }
      rescue *FAILURES => e
        again = RECORDS.synchronize do
          # Unless another request loads it now, or has done so meanwhile: that one goes on with what is there.
          give_up(file) if requiring.count(file) == 1 && !$LOADED_FEATURES.include?(file)
          remove_mismatched(e, removed)
        end
        retry if again
        update_modification_time(file) if borrowed_files.include?(file) && File.file?(file) # its repair needs a reload
        raise
      ensure
        RECORDS.synchronize { requiring.delete_at(requiring.index(file)) }
      end
    end

    # The files that requests are loading now, one entry for each request.
    def requiring
      @requiring ||= []
    end

    ##
    # Runs the block, and records the files of the project that it requires, so that a reload runs them again.
    # Tells which these are. A file that stays, such as one of +config+, may have required those that loaded ahead of it:
    # it won't run again, so the reload loads them itself.
    #
    def track_required(required = [])
      count = $LOADED_FEATURES.size
      yield
    ensure
      files = $LOADED_FEATURES.drop(count).grep(project_file_pattern)
      chain = loading_files.to_a
      last = files.rindex { |file| path_excluded?(file) }
      left_alone = files.any? { |file| left_alone?(file) }
      files.each_with_index do |file, index|
        by_another = last && index <= last
        if MTIMES.key?(file) && !by_another # an application that it mounted as well
          loaders[file] ||= loading_files.first
          chains[file] ||= chain
        end
        next unless file.end_with?('.rb') && file_new?(file) && !feature_excluded?(file)
        required << file
        update_modification_time(file)
        loaders[file] = loading_files.first
        chains[file] = chain
        own_files << file if by_another
        borrowed_files << file if left_alone && !dependency?(file) # it may name that one, too
        parts << file unless by_another || loading_files.include?(file)
      end
    end

    ##
    # Records the files of the project that something loaded since, so a request, or a thread that one left: they go
    # with the next reload. What Ruby has tells which these are, whatever a reload took from its list while a request ran.
    #
    def record_requested
      RECORDS.synchronize do
        since = @recorded_at
        @recorded_at = Time.now
        features = [$LOADED_FEATURES.size, $LOADED_FEATURES.last]
        next if features == @recorded || @steady_files.nil?
        @recorded = features
        files = project_features - @steady_files.to_a
        (files - MTIMES.keys).each do |file|
          next if left_alone?(file)
          requested_files << file
          next unless file.end_with?('.rb')
          MTIMES[file] = time_as_loaded(file, since)
          loaders[file] = nil
          chains[file] = []
          parts << file
        end
        record_borrowed(files)
      end
    end

    ##
    # Records the files that loaded during a request which the project's code made as it loads, at the start or in a
    # reload. Those that load around it are the ones of the start, or the reload's own (see #record_steady). So are
    # those of +config+ that load beside the request of a thread, while the server still starts.
    #
    def record_requested_by_code(ahead, beside: false)
      RECORDS.synchronize do
        loaded = project_features - ahead
        files = (loaded - MTIMES.keys).reject { |file| left_alone?(file) }
        files.reject! { |file| path_excluded?(file) || start_files.include?(file) } if beside
        requested_files.merge(files)
        @steady_files&.subtract(files) # another request can have come in between
        @recorded = nil
        beside ? borrow(loaded) : record_borrowed(loaded) # the code that starts the server can have required any of them
      end
    end

    # A file that stays, if one of the +files+ does, may need any of those that requests loaded (see #load_borrowed).
    def record_borrowed(files)
      borrow(files) if files.any? { |file| left_alone?(file) }
    end

    # Those of +models+ and +lib+ load with the project anyway.
    def borrow(files)
      borrowed_files.merge((files & requested_files.to_a).reject { |file| dependency?(file) })
    end

    # The files of the project that Ruby has loaded.
    def project_features
      $LOADED_FEATURES.grep(project_file_pattern)
    end

    # A file's time can be that of the last tick of the system's clock.
    CLOCK_LAG = 0.02
    private_constant :CLOCK_LAG

    ##
    # Has the files that a reload brought in, such as one that a new initializer requires, stay as if the server had
    # started with them. While a request still runs, it may have loaded those outside +config+. Those that are left alone
    # aren't among them: which ones a request brought in doesn't show (see #record_requested). Nor are those that ran
    # again so far, which a hook can require now.
    #
    def record_steady(last = @last_load)
      RECORDS.synchronize do
        next if @steady_files.nil?
        files = project_features - MTIMES.keys - requested_files.to_a
        files.select! { |file| path_excluded?(file) } if @overlapping
        @steady_files.merge(files.reject { |file| left_alone?(file) || last&.again&.include?(file) })
      end
    end

    ##
    # The modification time of a file that was loaded after +since+, unless it is gone or can have changed once it was
    # loaded: then one that has the next request load it again. Only once for each time, which can be ahead of the clock.
    #
    def time_as_loaded(file, since)
      modified = File.mtime(file)
      return modified if modified < since - CLOCK_LAG || doubted_times[file] == modified
      doubted_times[file] = modified
      Time.at(0)
    rescue SystemCallError
      Time.at(0)
    end

    def doubted_times
      @doubted_times ||= {}
    end

    ##
    # A Kernel::require for when tracking is disabled. Only the modification time is
    # recorded, so later changes are detected but the file is not reloaded.
    #
    def untracked_load(file, app: false)
      file = figure_path(file)
      features = $LOADED_FEATURES.dup
      begin
        loading_files << file
        required = journal.record(file) { with_silence { require(file) } }
      rescue Exception
        app ? give_up(file) : rollback_untracked(file, $LOADED_FEATURES - features)
        raise
      ensure
        loading_files.delete(file)
      end
      return if feature_excluded?(file) || !File.file?(file)
      # A file the reloader loaded before keeps its state: an app that reloads may track it.
      return if !required && MTIMES.key?(file)
      update_modification_time(file)
      untracked_files << file unless file == apps_file # an application may reload where the others don't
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
    # A module that stays is there before its file runs again, which it isn't as the server starts. What includes it
    # has to wait as it does there, since +included+ blocks and the like come with the file: while that one is still
    # to load and none has opened the module, it can't be included, extended or prepended.
    #
    module Reopened
      private

      %i[append_features extend_object prepend_features].each do |method|
        define_method(method) do |base|
          constant = Reloader.unopened[self]
          raise ::NameError.new("uninitialized constant #{constant.path}", constant.name, receiver: constant.namespace) if constant && Reloader.to_load?(constant.file)
          super(base)
        end
      end
    end

    # The modules that stay and that no file has opened yet in this reload.
    #
    # @private
    def unopened
      @unopened ||= {}.compare_by_identity
    end

    ##
    # Whether a running Padrino.require_dependencies has yet to load this file, and isn't at it.
    #
    # @private
    def to_load?(file)
      files_to_load.any? { |files| files.include?(file) || source_paths(files).include?(file) } && !source_paths(loading_files).include?(file)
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
    # Runs the block in the language of the start, not that of the last request this thread answered: only an
    # application may have texts in that one, and then I18n finds none until it's set up. A thread that is still
    # in the language that the last load left gets the one that this one leaves, any other keeps its own.
    #
    def in_first_language
      return yield unless defined?(I18n)
      config = I18n.config
      follows = config.locale == @last_language
      begin
        I18n.config = @first_language ? @first_language.dup : I18n::Config.new
        yield
        @last_language = I18n.locale
      ensure
        I18n.config = config
      end
      I18n.locale = @last_language if follows && config.locale != @last_language # or it follows the default already
    end

    def load_project(edited, app)
      record_requested # by requests that still run
      left_out.clear
      constants = with_silence { all_constants }
      last = @last_load ||= last_load(constants, app)
      last.staying.subtract(edited)
      keep_lists { last.late_hooks.each(&:call) }
      last.late_hooks.clear # a second try has no classes left for them
      restore_lists(last.lists)
      @journal = Journal.new(last.journal) { |source| !run_again?(source, last.staying, last.again) }
      restore_lists(last.untold)
      loaded_last.clear
      with_own_roots { load_files(last, constants) }
      finish_apps(last)
      record_deleted(last)
      @stayed = last.steady.reject(&:last)
      @adrift = last.adrift
      @last_load = @started_with = nil
    ensure
      record_steady(last)
    end

    def load_files(last, constants)
      forget_columns(last.classes)
      unload((project_files(constants) | last.set_up) - last.staying.to_a - untracked_files.to_a, constants, modules: true)
      failed = (early_files.to_a & last.files).filter_map do |file|
        journal.catch_up(file)
        Padrino.require_dependencies(file, track: true, partly: true)
      end
      run_hooks(:before_load)
      files = last.boot_files(dependency_files)
      begin
        Padrino.require_dependencies(files - MTIMES.keys, track: true, spare: borrowed_files)
      rescue Mounter::MounterException => e
        raise failed.last || e # the file of the application says why it isn't there
      end
      Padrino.mounted_apps.each(&:remount)
      loaded!
      run_hooks(:after_load)

      # With those of a folder that a file or a hook adds to the paths meanwhile.
      waiting = files_left(last) - listed_files(reloadable_apps)
      Padrino.require_dependencies(waiting, track: true, partly: true, spare: borrowed_files) # some may need a controller
      journal.finish
    end

    def finish_apps(last)
      Padrino.mounted_apps.each(&:remount).each do |mounted|
        add_texts(mounted.app_obj) # one that stays isn't set up again
        mounted.setup_application!
      end
      Padrino.require_dependencies(files_left(last), track: true, spare: borrowed_files)
      reload_texts
      @loads = loads + 1 # for a hook that sends the application a request, too
      lending(:later) { keep_lists { last.later_hooks.each(&:call) } }
      load_borrowed
      reload_texts
      reloadable_apps.each { |app| app.prototype if app.respond_to?(:prototype) } # with its middleware, or this shows the error of one
    end

    # The files that haven't loaded yet, but for those of #load_borrowed that had to come earlier.
    def files_left(last)
      (last.files | dependency_files) - MTIMES.keys - (last.loaded_files & borrowed_files.to_a)
    end

    ##
    # Loads what a file that stays may have required during a request, since that one doesn't run again. As in a request,
    # everything else is there by then.
    #
    def load_borrowed
      try_all
    end

    ##
    # Loads the files that a step of the reload may miss ahead of their turn, when it can't go on, as code that uses a file
    # which stays does. Tells whether that brought any.
    #
    def lend
      files = lendable
      files.any? && try_all(files) # at a start, there are none
    end

    # Runs hooks, behind those files if they needed them once: they can't go on where they stopped, so then the reload
    # starts over (see #load_again).
    def lending(name)
      lend if lent_ahead.include?(name)
      yield
    rescue NameError
      lent_ahead << name if lendable.any?
      raise
    end

    # The names of the lists whose hooks need them.
    def lent_ahead
      @lent_ahead ||= Set.new
    end

    # In a project with files that stay, those of #load_borrowed and those that the files of an application require again.
    def lendable
      return [] if @last_load.nil? || project_features.none? { |file| left_alone?(file) }
      others = @last_load.again.to_a - dependency_files - @last_load.set_up.to_a
      (borrowed_files.to_a | others).select { |file| File.file?(file) } - $LOADED_FEATURES
    end

    # Tries the files of #load_borrowed for as long as that brings more of them, as they may need each other, and tells
    # whether it did.
    def try_all(early = [])
      before = $LOADED_FEATURES.size
      loop do
        count = $LOADED_FEATURES.size
        try_borrowed(early)
        return count > before if $LOADED_FEATURES.size == count
      end
    end

    # Loads those that can be. The others may as well fail in the request, which still requires them: they are left out.
    def try_borrowed(early)
      left_out.clear
      record_steady
      borrowed, @lost_files = RECORDS.synchronize { borrowed_files.to_a }.partition { |file| File.file?(file) } # until those come back
      files = (borrowed | early) - $LOADED_FEATURES
      loaded_last.merge(files)
      return if files.empty?
      record_autoloads(within: project_file_pattern) # those of the project, which one that fails uses up
      files -= autoloaded_files
      files.each { |file| left_out[file] = load_alone(file) }
      left_out.delete_if { |file, error| error.nil? || $LOADED_FEATURES.include?(file) } # another one brought it in
      unload_parts if left_out.any?
      in_turn = early.empty? ? [] : files_left(@last_load) - borrowed_files.to_a # where they fail again
      (left_out.keys - in_turn).each { |file| update_modification_time(file) if File.file?(file) } # the repair needs a reload
      record_requested # what these required
    end

    # Tells an error of the code from what interrupts a thread.
    def failure?(error)
      FAILURES.any? { |kind| error.is_a?(kind) }
    end

    # The files that #load_borrowed left out, with their errors.
    def left_out
      @left_out ||= {}
    end

    # The files that #load_borrowed loaded, or tried to.
    def loaded_last
      @loaded_last ||= Set.new
    end

    # Unloads what opened a class of a file that was left out: it's a part of that one, which may name a superclass.
    def unload_parts
      constants = with_silence { all_constants(within: project_file_pattern, names: module_names) }
      parts = constants.select { |constant| left_out.key?(constant_files[constant.path]) && borrowed_files.include?(constant.file) }
      unload(parts.map(&:file), constants) if parts.any?
    end

    # The files of what the project defined, by its path.
    def constant_files
      @constant_files ||= {}
    end

    # Loads the file or, if it fails, leaves nothing of it and of what it required. Returns the error.
    def load_alone(file)
      loaded = project_features
      load_for_request(file)
      nil
    rescue *FAILURES => e
      stopped = files_stopped_by(e)
      unload(((project_features - loaded) | stopped) - [file]) # but for those that stay
      stopped.each { |other| left_out[other] = e } # one that it requires, say
      e
    end

    # The files of the project whose own code the error stopped: the one that was loading, and those it required.
    def files_stopped_by(error)
      project_files_in(error.backtrace.to_a.take_while { |line| !line.start_with?(__FILE__) })
    end

    # The files that the project's own +autoload+ still finds, for whoever needs them.
    def autoloaded_files
      waiting = autoloads.values.select { |declared| module_call(declared.namespace, :autoload?, declared.name, false) }
      waiting.map { |declared| File.expand_path(declared.feature.sub(/(\.rb)?\z/, '.rb')) }
    end

    ##
    # Runs the block while a class that it defines finds its root as the server starts (see #inherit_root).
    #
    def with_own_roots
      @own_roots = []
      yield
    ensure
      @own_roots&.each { |inherited| inherited.remove_method(:root) }
      @own_roots = nil
    end

    def last_load(all, app)
      apps = [*reloadable_apps, *app]
      set_up = listed_files(apps) | app_listed.reject { |file| File.file?(file) }.to_a # those that are gone, maybe with their application
      early_files.merge($LOADED_FEATURES.select { |file| locked_files.include?(file) && set_up.include?(file) })
      locked_files.subtract(set_up) # an application is replaced, whatever boot.rb loaded of it
      borrowed_files.subtract(set_up) # and loads those itself
      project_file = project_file_pattern
      own = all.select { |constant| constant.file && project_file.match?(constant.file) }
      own.each { |constant| constant_files[constant.path] = constant.file }
      paths = source_paths(MTIMES.keys)
      constants = all.select { |constant| paths.include?(constant.file) } # of many more, from gems
      # The file of a constant to keep runs again only when it's edited itself.
      kept = constants.select { |constant| excluded_name?(constant.path) }.map(&:file)
      steady = steady_folders
      files = project_files(all)
      staying = Set.new(files - left_by_requests(files) - source_paths(tracked_files | set_up).to_a + locale_files + kept)
      again = source_paths(MTIMES.keys - staying.to_a)
      places = last_places
      # What a request required isn't among them: the next one requires it again.
      own_files.merge((places.keys - borrowed_files.to_a).select { |file| loaders[file] ? loaders[file] == file : @loaded_files&.include?(file) })
      mounted_by = journal.steps.select { |step| step.list == :mounted_apps }.flat_map { |step| step.added.map { |mounted| [mounted.app_obj, step.owner] } }.to_h
      app_files = apps.select do |loaded|
        next if loaded.app_file.nil?
        mounts = mounted_by[loaded]
        next true if mounts ? !run_again?(mounts, staying, again) : loaded == app
        (early_files | ahead_files | own_files).include?(File.expand_path(loaded.app_file)) # or that file loads the application, if it still mounts it
      end
      app_files.map! { |loaded| File.expand_path(loaded.app_file) }
      late_hooks = journal.behind(:before_load, :before_load).flat_map(&:added)
      later_hooks = lasting(journal.behind(:after_load, :after_load), :after_load, staying, again)
      classes = constants.select(&:class?).map(&:value)
      early = deleted_files.select { |_, (early, _)| early }.keys
      ahead = ahead_files.to_a - journal.nested(ahead_files - staying)
      # Those that a reload loaded itself for that reason are so until a restart.
      adrift = adrift_files(staying, steady, apps) | @adrift.to_a.select { |file| loaders[file] == file }
      # The file that loaded these can name them, but no longer loads them itself: they go ahead of it.
      (adrift | borrowed_files.to_a).each { |file| places[file] -= 1 if places[file] && loaders[file] && loaders[file] != file }
      LastLoad.new(places: places, parts: parts.dup, staying: staying, again: again, own: own_files.dup, adrift: adrift,
                   loaders: loaders.dup, loaded: Set.new(@loaded_files) + early,
                   set_up: set_up, ahead: ahead, app_files: app_files + parts_ahead(apps, set_up), journal: journal.settle, lists: lists, untold: untold, classes: classes,
                   late_hooks: late_hooks, later_hooks: later_hooks, steady: steady, apps: mounted_applications, times: MTIMES.dup)
    end

    ##
    # Records the files that had run before the first request (see #left_by_requests), and none that another one
    # defines something with meanwhile.
    #
    def record_start
      RECORDS.synchronize do
        # Those that Ruby has but that aren't recorded stay, as the ones of +config+ do.
        @recorded_at ||= Time.now
        @steady_files ||= Set.new(project_features - MTIMES.keys - requested_files.to_a)
        @started_with ||= any_app_reloads? ? project_files(with_silence { all_constants }) : []
      end
    end

    ##
    # Those of the files that a request defined something with, but that neither Ruby nor the reloader has: one
    # raised an error halfway, or ran with +load+.
    #
    def left_by_requests(files)
      return [] if @started_with.nil? || @started_with.empty?
      files.grep(/\.rb\z/) - @started_with - source_paths(MTIMES.keys).to_a - $LOADED_FEATURES
    end

    ##
    # The files that may come with nothing that runs again: those that a file which stays required, such as one of
    # an application that doesn't reload. Ruby doesn't tell these from the others that the file which loaded that
    # one required, so it's all of them. Most come with a file that runs again, after all.
    #
    def adrift_files(staying, steady, apps)
      stay = chains.select { |file, _| staying.include?(file) || (steady_file?(file, steady) && !dependency?(file)) }.values
      loaded_by = stay.map(&:last).compact
      apps = apps.map { |app| app.app_file && File.expand_path(app.app_file) }
      chains.keys.select do |file|
        *others, last = chains[file]
        mounted = last == file && apps.include?(file) # or no longer: then it doesn't load
        others << last unless last == file
        loaded_by.include?(others.last) && !mounted
      end
    end

    ##
    # Remembers the files that are gone, to load them in their old place if they come back, as when you switch
    # branches. And those that loaded last this time (see #load_borrowed), as after an error in one.
    #
    def record_deleted(last)
      before = nil
      deleted = Set.new(last.files.select { |file| loaded_last.include?(file) || !File.file?(file) })
      @deleted_files = {}
      last.places.keys.sort_by.with_index { |file, index| [last.places[file], index] }.each do |file|
        next before = file unless deleted.include?(file)
        @deleted_files[file] = [last.loaded_files.include?(file), before]
      end
    end

    ##
    # These, with whether each had loaded by the end of Padrino.load!, and the file that loaded ahead of it.
    #
    def deleted_files
      @deleted_files ||= {}
    end

    ##
    # The files of the project that ran, whatever loaded them. One that failed is known by what it defined.
    #
    def project_files(constants)
      MTIMES.keys | (constants.map(&:file) + $LOADED_FEATURES).uniq.grep(project_file_pattern)
    end

    ##
    # The other files of the applications that something loaded during Padrino.load! or ahead of it, as boot.rb does
    # with a module of helpers that the application names. What a reloaded file requires, it requires again.
    #
    def parts_ahead(apps, set_up)
      return [] unless @loaded_files
      parts = set_up - apps.map { |app| app.app_file && File.expand_path(app.app_file) }
      parts.select { |file| @loaded_files.include?(file) && own_files.include?(file) }
    end

    ##
    # Tells if a reload runs the file or hook again: any that is the project's, but for those that stay.
    #
    def run_again?(source, staying, again)
      return false if source.nil?
      !source.is_a?(String) || again.include?(source) || (project_file_pattern.match?(source) && !staying.include?(source))
    end

    ##
    # The entries of that list, of these steps, which a reload doesn't add again.
    #
    def lasting(steps, name, staying, again)
      steps = steps.select { |step| step.list == name && !run_again?(step.owner, staying, again) }
      steps.flat_map(&:added)
    end

    ##
    # What the lists got in another way than from a method that List tells of.
    #
    def untold
      told = journal.steps.flat_map { |step| step.added.to_a }
      lists { |_, list| without(list, told) }
    end

    ##
    # Runs the block, and drops what it adds to Padrino's lists.
    #
    def keep_lists
      before = lists
      steps = journal.steps.dup
      yield
    ensure
      journal.steps.replace(steps)
      restore_lists(before)
    end

    def restore_lists(entries)
      lists { |name, list| list.replace(entries[name]) }
    end

    def without(list, entries)
      dropped = {}.compare_by_identity
      entries.each { |entry| dropped[entry] = true }
      list.reject { |entry| dropped.key?(entry) }
    end

    ##
    # The file that mounts the applications, which runs again though it's in the config folder.
    #
    def apps_file
      File.join(Padrino.root, 'config', 'apps.rb')
    end

    ##
    # Requires a file the reloader doesn't reload, recording its modification time so that it
    # doesn't count as changed until it is edited.
    #
    def require_excluded(file)
      features = $LOADED_FEATURES.size
      required = journal.record(file) { require(file) }
      ahead_files.merge($LOADED_FEATURES.drop(features).reject { |feature| feature_excluded?(feature) }.grep(project_file_pattern)) if required
      update_modification_time(file) if File.file?(file)
      record_autoloads(within: project_file_pattern) if required
      remember_language unless @loaded_files
      required
    end

    ##
    # The language that config/boot.rb and the initializers leave, which don't run again.
    #
    def remember_language
      @first_language = I18n.config.dup if defined?(I18n)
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
    # The files that a reload can't run again: those, and the ones of an application that has one of them.
    #
    def refused_files
      untracked_files | listed_files(reloading_apps - reloadable_apps)
    end

    ##
    # The place in which each file finished in the last load. A file that another one required comes right
    # behind that one instead: a class can require its parts, which open it again.
    #
    def last_places
      places = (MTIMES.keys - loaded_last.to_a).each_with_index.to_h
      places = places.to_h do |file, place|
        loader = loaders[file]
        [file, loader.nil? || loader == file ? place : places.fetch(loader, place) + 0.5]
      end
      deleted_files.each_with_index do |(file, (_, before)), index| # in the order they had
        places[file] ||= places.fetch(before, -1) + ((index + 1) / (deleted_files.size * 4.0))
      end
      places
    end

    ##
    # The file being loaded as each one was: itself or, if another one required it, the outermost of these.
    #
    def loaders
      @loaders ||= {}
    end

    ##
    # The files being loaded as each one was, the outermost first.
    #
    def chains
      @chains ||= {}
    end

    ##
    # The files that something else loaded once, a folder or a hook, say. A reload loads these itself:
    # a file that only another one requires comes with that one, or no longer does, and one that +autoload+
    # finds comes once it's needed.
    #
    def own_files
      @own_files ||= Set.new
    end

    ##
    # The files that one which stays may have required during a request (see #load_borrowed).
    #
    def borrowed_files
      @borrowed_files ||= Set.new
    end

    ##
    # The files that another one of the project requires, and so requires again when it runs again.
    #
    def parts
      @parts ||= Set.new
    end

    ##
    # The files that one of config (an initializer, say) required. That one stays, so a reload loads them first.
    #
    def ahead_files
      @ahead_files ||= Set.new
    end

    ##
    # The files of applications that loaded ahead of Padrino.load!, for a hook to mount, say.
    #
    def early_files
      @early_files ||= Set.new
    end

    ##
    # Files being loaded with tracking.
    #
    def loading_files
      @loading_files ||= Set.new
    end

    # What each running Padrino.require_dependencies has left.
    def files_to_load
      @files_to_load ||= []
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
    # The files loaded so far that a reload may run again: not those loaded before Padrino.load!, which
    # run again only when they are edited, nor those of an application that stays (unless lib defines it).
    #
    def tracked_files
      steady = steady_folders
      gems = steady_gems
      MTIMES.keys.reject do |file|
        next if requested_files.include?(file)
        feature_excluded?(file) || untracked_files.include?(file) || locked_files.include?(file) ||
          (steady.any? && steady_file?(file, steady) && !dependency?(file)) ||
          (inside_any?(file, gems) && !dependency?(file))
      end
    end

    ##
    # The folders of the gems kept in the project (+gem 'shop', path: 'engines/shop'+) that were loaded before
    # Padrino.load!, as Bundler does. Such a gem stays as a whole, with what it loads later by autoload, unless
    # an application in it reloads.
    #
    def steady_gems
      folders = project_gems
      return folders if folders.empty?
      applications = reloadable_apps.map { |app| app.app_file.to_s }
      folders.select do |folder|
        locked_files.any? { |file| inside_any?(file, [folder]) } && applications.none? { |file| inside_any?(file, [folder]) }
      end
    end

    # The folders of all the gems kept in the project, found once for the gems that are loaded: each file asks.
    def project_gems
      root = Padrino.root
      loaded = [root, Gem.loaded_specs.size]
      return @project_gems.last if @project_gems&.first == loaded
      folders = Gem.loaded_specs.values.map { |spec| named_in_root(spec.full_gem_path) }
      (@project_gems = [loaded, folders.select { |folder| folder != root && path_inside?(folder, root) }]).last
    end

    ##
    # The folders and files of the mounted applications, the innermost first, if any of them stays. One that stays
    # does so when it's no longer mounted, too: its class is still there.
    #
    def steady_folders
      return @last_load.steady if @last_load # one that failed can have ended ahead of a mount
      folders = Padrino.mounted_apps.flat_map do |app|
        reloads = reloadable_apps.include?(app.app_obj) || dependency?(app.app_file)
        [app.app_root, app.app_file].map { |path| [named_in_root(File.expand_path(path)), reloads] }
      end
      folders |= @stayed || []
      return [] if folders.all?(&:last)
      folders.sort_by { |folder, reloads| [-folder.size, reloads ? 0 : 1] }
    end

    ##
    # The mounted applications, each with whether it reloads: as of the last reload that didn't fail.
    #
    def mounted_applications
      return @last_load.apps if @last_load
      Padrino.mounted_apps.map(&:app_obj).to_h { |app| [app, app_reloads?(app)] }
    end

    def steady_file?(file, folders)
      file = named_in_root(file)
      _, reloads = folders.find { |folder, _| path_inside?(file, folder) }
      reloads == false
    end

    ##
    # The files that changed, those to load for the first time and those deleted.
    #
    def changed_files
      tracked = tracked_files
      others = (dependency_files | listed_files(reloading_apps) | locale_files | deleted_files.keys | @lost_files.to_a) - tracked
      (tracked | others.reject { |file| path_excluded?(file) }).select do |file|
        File.file?(file) ? file_changed?(file) : tracked.include?(file)
      end
    end

    def listed_files(apps)
      apps.flat_map { |app| [app.app_file, *app.dependencies] }.compact.map { |file| File.expand_path(file) }.uniq
    end

    ##
    # The files that load ahead of the applications: Padrino.dependency_paths, and the models and lib of
    # each application (its prerequisites).
    #
    def dependency_files
      dependency_globs.flat_map { |glob| Dir.glob(glob).sort_by { |file| file.count('/') } }
    end

    ##
    # Tells if the file is one of these, or was before it was deleted.
    #
    def dependency?(file)
      dependency_globs.any? { |glob| File.fnmatch?(glob, file, File::FNM_PATHNAME | File::FNM_EXTGLOB) }
    end

    def dependency_globs
      (Padrino.dependency_paths + reloadable_apps.flat_map(&:prerequisites)).map { |glob| File.expand_path(glob) }
    end

    def locale_files
      special_files.map { |file| File.expand_path(file) } | app_locale_files
    end

    def app_locale_files
      apps = reloadable_apps.select { |app| app.respond_to?(:locale_path) }
      apps.flat_map(&:locale_path).flatten.map { |file| File.expand_path(file) }.uniq
    end

    ##
    # Files loaded before Padrino.load! (see #lock!).
    #
    def locked_files
      @locked_files ||= Set.new
    end

    ##
    # Removes what the files defined, so that they can run again: their classes and, with modules: true, their
    # modules and other constants. (One file that failed keeps those: other files may have
    # added to them. With apps: false, the class of an application stays too.)
    #
    # A module that a class or module of other files (of a gem, say) includes can't be replaced. It stays, and
    # so does what it's in, for its file to open again. What is nested in a class or module that goes stays in
    # it, for the objects that still run its code.
    #
    def unload(files, constants = with_silence { all_constants(within: project_file_pattern, names: names_in(files)) }, modules: false, apps: true)
      files = files.reject { |file| feature_excluded?(file) }
      paths = source_paths(files)
      remove_constants(constants, paths, modules, apps)
      remove_autoloads(paths)
      renew_autoloads if modules
      if $LOADED_FEATURES.any? { |feature| paths.include?(feature) } # Ruby indexes a list again that was touched
        $LOADED_FEATURES.reject! { |feature| paths.include?(feature) }
        @recorded = nil # the list can come to look as before
      end
      files.each { |file| forget(file) } # last, so that a try after an interrupted one still knows them
    end

    ##
    # Unloads a file that failed, or runs again, with those it required. One of +lib+ that waits for another file keeps
    # the class of an application, which config/apps.rb can mount by then.
    #
    def give_up(file, required = [], apps: !@last_load.nil?)
      unload([file, *required], apps: apps)
    end

    def remove_constants(constants, paths, modules, apps)
      return if constants.none? { |constant| paths.include?(constant.file) }

      in_use = modules ? modules_in_use(constants, paths) : {}
      project_file = project_file_pattern
      ours = ->(file) { paths.include?(file) || project_file.match?(file) }
      constants, others = constants.partition { |constant| ours[constant.file] }
      others += autoloads.values.reject { |declared| declared.files.all?(&ours) || !module_call(declared.namespace, :autoload?, declared.name, false) }
      shared = modules_shared_with(others, constants)
      holds = {}.compare_by_identity # the modules that something stays in
      autoloads.each_value { |declared| holds[declared.namespace] = true unless declared.files.all? { |file| paths.include?(file) } }
      going, staying = constants.partition do |constant|
        goes = paths.include?(constant.file) && !kept?(constant) && !(constant.named && (in_use[constant.value] || shared[constant.value])) &&
               (constant.class? || !holds[constant.value])
        holds[constant.namespace] = true unless goes
        goes && (modules || (constant.class? && (apps || !application?(constant.value))))
      end
      gone = {}.compare_by_identity # what is inside these goes with them
      going.reverse_each do |constant|
        gone[constant.value] = true if constant.named
        remove_from(constant.namespace, constant.name, constant.path, paths) unless gone[constant.namespace]
      end

      staying.each do |constant|
        next unless constant.named && paths.include?(constant.file)
        if modules && @loading
          reopen(constant)
        elsif concern?(constant.value)
          reset_concern(constant.value)
        end
      end
    end

    # Keeps a module that stays from being included ahead of its file (see Reopened). A concern keeps its blocks until then.
    def reopen(constant)
      return if ::Class === constant.value || constant.value.frozen? || constant_excluded?(constant.value)
      module_call(constant.value, :singleton_class).prepend(Reopened)
      unopened[constant.value] = constant
      (@openings ||= TracePoint.new(:class) { |event| reset_concern(event.self) if unopened.delete(event.self) && concern?(event.self) }).enable
    end

    ##
    # The classes and modules of the project that a gem or Ruby's own library opens too, with what they are in: a file of
    # +lib+ can be the first with <tt>module Net</tt>, and net/http, which doesn't run again, adds its classes to that.
    # A gem's method can also set a constant in a class it's called in, as Active Record does: those go with it.
    #
    # ceiling: a module that such a library gives nothing but methods isn't found.
    #
    def modules_shared_with(others, constants)
      own = constants.each_with_object({}.compare_by_identity) { |constant, found| found[constant.value] = constant.namespace if constant.named }
      others.each_with_object({}.compare_by_identity) do |constant, shared|
        next if !own.key?(constant.namespace) || shared[constant.namespace] || !opened_by_file?(constant)
        mod = constant.namespace
        while own.key?(mod)
          shared[mod] = true
          mod = own[mod]
        end
      end
    end

    # Whether the line that set the constant names it, as in +class HTTP+: not one such as <tt>mod.const_set(name, value)</tt>.
    # Those of an extension in C have no line. The file has to name the module as well: a gem's macro can run such a line, as a
    # string, in a class that calls it.
    def opened_by_file?(constant)
      file, line = module_call(constant.namespace, :const_source_location, constant.name, false)
      return constant.is_a?(Constant) && constant.named if file.nil?
      within = constant_name(constant.namespace) # the class itself would keep all it has from being collected
      (@opened ||= {}).fetch([file, line, constant.name, within]) do |key|
        lines = line.positive? && File.file?(file) ? File.foreach(file, encoding: 'UTF-8').map(&:scrub) : []
        code = lines[line - 1] if lines.grep(/\b#{within.split('::').last}\b/).any?
        name = /(?:(?:::)?[[:upper:]]\w*::)*#{constant.name}\b/
        @opened[key] = /(?:\A|;)\s*(?:(?:class|module)\s+#{name}|(?:[\w:]+\s*,\s*)*#{name}\s*(?:,[^=]*)?(?:\|\|)?=|autoload\b[\s(]*:#{name})/.match?(code.to_s)
      end
    end

    # Removes what these files leave to +autoload+, which they declare again if they still want it.
    def remove_autoloads(paths)
      autoloads.reject! do |_, declared|
        gone = declared.files.reject! { |file| paths.include?(file) }
        next if gone.nil? || declared.files.any?
        module_call(declared.namespace, :remove_const, declared.name) if module_call(declared.namespace, :autoload?, declared.name, false)
        true
      end
    end

    ##
    # Has +autoload+ find these again. Ruby keeps what a file that failed had defined for the next try, and gives up on
    # one that doesn't define the name. Those that only gems declare stay: Zeitwerk loads a file once it's declared again.
    #
    def renew_autoloads
      project_file = project_file_pattern
      autoloads.each_value do |declared|
        next if declared.files.none? { |file| project_file.match?(file) }
        pending = module_call(declared.namespace, :autoload?, declared.name, false)
        next if !pending && module_call(declared.namespace, :const_defined?, declared.name, false)
        module_call(declared.namespace, :remove_const, declared.name) if pending
        module_call(declared.namespace, :autoload, declared.name, declared.feature)
      end
    end

    def forget(file)
      MTIMES.delete(file)
      parts.delete(file)
    end

    def concern?(mod)
      defined?(::ActiveSupport::Concern) && ::ActiveSupport::Concern === mod
    end

    ##
    # The files as Ruby reports them for the constants they set: JRuby resolves symlinks.
    #
    def source_paths(files)
      Set.new(files.flat_map { |file| File.exist?(File.dirname(file)) ? [file, File.realdirpath(file)] : [file] }) # also a deleted one
    end

    ##
    # A constant: where it is, the file that set it first, and whether it's a class or module under its own
    # name (not an alias of one, or another kind of value).
    #
    Constant = Struct.new(:namespace, :name, :path, :file, :value, :named) do
      def class?
        named && ::Class === value
      end
    end
    private_constant :Constant

    # What +autoload+ finds, and the files that said so.
    Autoload = Struct.new(:namespace, :name, :feature, :files)
    private_constant :Autoload

    # Whether the module declared an autoload itself, with ActiveSupport's method: Ruby then names the file of that method.
    def declared_by_itself?(namespace, file)
      defined?(::ActiveSupport::Autoload) && ::ActiveSupport::Autoload === namespace &&
        ::ActiveSupport::Autoload.instance_method(:autoload).source_location.first == file
    end

    # What Ruby gives as the file of code in a string: before 3.3, it doesn't say which file evaluated it.
    EVALUATED = /\A\(eval(?: at (?<file>.+):\d+)?\)/.freeze
    private_constant :EVALUATED

    ##
    # Every constant, of gems too, since the project can define some in their modules. Those inside a class or
    # module come ahead of it.
    #
    # ceiling: +within+, a pattern, looks only into the modules that matching files define, which takes a
    # fraction of the time but misses the private ones and what a file that failed left in a module of a gem. Its
    # next try opens these again, or replaces them if their superclass changed (see #remove_mismatched).
    #
    def all_constants(namespace = ::Object, prefix = '', found = [], within: nil, names: within ? Hash.new([]) : module_names)
      constants, autoload, get, location, name_of = MODULE_METHODS.values_at(:constants, :autoload?, :const_get, :const_source_location, :name)
      listed = constants.bind_call(namespace, false)
      hidden = (names[prefix] - listed).select { |name| module_call(namespace, :const_defined?, name, false) }
      (listed | hidden).each do |name|
        path = "#{prefix}#{name}"
        feature = autoload.bind_call(namespace, name, false)
        file = location.bind_call(namespace, name, false)&.first || nil # Ruby 3.0 and older give false for none
        # Ruby 3.1 and older have none for what +autoload+ would find, once something required that file.
        file ||= autoloads[path]&.feature&.sub(/(\.rb)?\z/, '.rb')
        file = File.expand_path(file) if file == $PROGRAM_NAME # an application run as +ruby app.rb+
        file = file[EVALUATED, :file] || file if file
        if feature
          file = module_call(::Object, :const_source_location, prefix.delete_suffix('::'), false)&.first || file if declared_by_itself?(namespace, file)
          # Ruby only knows the last file that said so, which can be this one (see #remove_from and #renew_autoloads).
          autoloads[path] = Autoload.new(namespace, name, feature, [*autoloads[path]&.files, file].uniq) unless file == __FILE__
          next
        end
        next unless module_call(namespace, :const_defined?, name, false) # its file loads now, elsewhere: Ruby would wait for that
        value = get.bind_call(namespace, name, false)
        named = ::Module === value && name_of.bind_call(value) == path
        all_constants(value, "#{path}::", found, within: within, names: names) if named && !::Object.equal?(value) && (within.nil? || within.match?(file))
        found << Constant.new(namespace, name, path, file, value, named)
      rescue NameError # JRuby lists Java constants that it can't get
        next
      end
      found
    end

    ##
    # The names of all classes and modules by what is ahead of them, such as 'Shop::Orders::'. Ruby doesn't list
    # the private ones with the constants of their module.
    #
    def module_names
      name_of = MODULE_METHODS[:name]
      listed_modules.each_with_object(Hash.new { |names, prefix| names[prefix] = [] }) do |mod, names|
        prefix, colons, name = name_of.bind_call(mod).to_s.rpartition('::')
        names[prefix + colons] << name.to_sym if name.match?(/\A[[:upper:]][[:word:]]*\z/)
      end
    end

    # The constants that the code of the files names, for any place: also the private ones that they define or open.
    # Ruby has to go through all of its memory for #module_names, and each model that waits for a concern gets here.
    #
    # ceiling: a private class whose name the code puts together isn't found, and its file runs again on top of it.
    #
    def names_in(files)
      code = files.select { |file| File.file?(file) }.map { |file| File.read(file, encoding: 'UTF-8').scrub }
      Hash.new(code.flat_map { |text| text.scan(/\b[[:upper:]][[:word:]]*/) }.uniq.map(&:to_sym))
    end

    def listed_modules
      ::ObjectSpace.each_object(::Module).to_a
    rescue ArgumentError # JRuby 10 calls the +hash+ of each one, which a class can define with arguments
      classes = [::BasicObject] # so all but the modules
      classes.each { |parent| classes.concat(::Class.instance_method(:subclasses).bind_call(parent)) }
    end

    ##
    # The modules that a class or module which none of the files defines (of a gem, say) includes, extends or
    # prepends. Ruby can't swap these for new ones.
    #
    # ceiling: only classes and modules count as users, not an object extended with a module of the project
    # (Sequel's +DB.extend+), which keeps the old one. Upgrade path: none known in plain Ruby.
    #
    def modules_in_use(constants, paths)
      in_use = {}.compare_by_identity
      constants.each do |constant|
        next if !constant.named || paths.include?(constant.file)
        [constant.value, module_call(constant.value, :singleton_class)].each do |user|
          module_call(user, :ancestors).each { |mod| in_use[mod] = true unless ::Class === mod }
        end
        # Sequel includes these, a plugin's DatasetMethods say, in a class without a name.
        constant.value.dataset_method_modules&.each { |mod| in_use[mod] = true } if defined?(::Sequel::Model) && module_call(constant.value, :<=, ::Sequel::Model)
      end
      in_use
    end

    ##
    # Matches the files of the project, as Ruby reports them, but not those of the gems installed in it. A reload asks
    # for it several times for each file, so it's kept while these folders are the same.
    #
    def project_file_pattern
      folders = [[Padrino.root], gem_folders]
      return @project_files.last if @project_files&.first == folders
      root, gems = folders.map { |paths| Regexp.union(source_paths(paths).map { |folder| File.join(folder, '') }) }
      (@project_files = [folders, /\A(?!#{gems})#{root}/]).last
    end

    ##
    # The folders in the project that gems are installed in.
    #
    def gem_folders
      Gem.path.map { |path| named_in_root(path) }.select { |path| path_inside?(path, Padrino.root) }
    end

    ##
    # Gives back the connections to the database that this thread takes in the block, as for +table_exists?+ in a model:
    # Active Record leaves them to the thread, and a reload runs ahead of the middleware that would give them back.
    #
    def give_connections_back
      held = connection_pools.select(&:active_connection?)
      yield
    ensure
      (connection_pools - held.to_a).each(&:release_connection)
    end

    def connection_pools
      return [] unless defined?(::ActiveRecord::Base)
      ::ActiveRecord::Base.connection_handler.connection_pool_list(*(:all if ::ActiveRecord.version >= Gem::Version.new('7.1')))
    end

    ##
    # Has the ORM read the columns of these models again, which a migration may have changed.
    #
    def forget_columns(classes)
      answers = Hash.new do |known, database| # or each model would wait for one that is down, or busy
        known[database] = begin
          database.test_connection
        rescue StandardError
          false
        end
      end
      pools = {}.compare_by_identity
      classes.each do |model|
        if defined?(::ActiveRecord::Base) && model < ::ActiveRecord::Base
          pool = model.connection_pool
          next if pools[pool] == false
          pools[pool] = false # Active Record 7.1 takes a connection for this, and waits for one
          model.reset_column_information
          pools[pool] = true
        elsif defined?(::Sequel::Model) && model < ::Sequel::Model
          next unless answers[model.db]
          # A look at the names takes a server far less time than its schema. SQLite answers with what it knew.
          next if model.db.database_type != :sqlite && model.columns == model.dataset.columns!
          columns = model.db.schema(model.dataset, reload: true)
          parent = model.superclass # from Sequel::Model(:accounts), which Sequel keeps too
          # Only for new columns, as set_dataset adds a class that stays with the dataset.
          parent.set_dataset(parent.dataset) unless classes.include?(parent) || parent.db_schema == columns.to_h
        end
      rescue StandardError
        next # a model without a table
      end
      pools.each_key { |pool| forget_statements(pool) }
    end

    ##
    # Active Record prepares its statements for the columns of the time. Those of a connection that another
    # thread holds stay, as clearing them can break into its query, which then waits forever on PostgreSQL:
    # there Active Record prepares one again when it fails. With SQLite it doesn't, and this is safe. (It
    # clears this thread's own as it forgets the columns.)
    #
    def forget_statements(pool)
      pool.synchronize do # so that no other thread takes one meanwhile
        pool.connections.each { |connection| connection.clear_cache! if connection.requires_reloading? || connection.owner.nil? }
      end
    rescue StandardError => e
      logger.devel "Kept the prepared statements: #{e.message}"
    end

    ##
    # Tells if a constant of the project stays whatever is edited: one to exclude, one loaded before
    # Padrino.load!, or PADRINO_ROOT and the like, which some applications set in their own file.
    #
    def kept?(constant)
      return true if excluded_name?(constant.path) || constant.path.start_with?('PADRINO_')
      locked_files.include?(constant.file) && include_constants.none? { |name| name.to_s == constant.path }
    end

    ##
    # Removes the class of a "superclass mismatch" that the file which raised it had defined itself:
    # a private class, or one of a file run with +load+ or of a string, which #unload doesn't find. Or one that a
    # part of that file had opened, as a reload loaded the part itself, ahead of it. Returns
    # whether the file can run again. +removed+ has those of its earlier tries, which each try defines again.
    #
    def remove_mismatched(error, removed)
      location = error.backtrace_locations&.first if error.is_a?(TypeError)
      name = error.message[/superclass mismatch for class (?:\S+::)?([^\s:]+)/, 1] if location
      return if name.nil? || removed.key?(name)
      removed[name] = [location.path, location.absolute_path].grep(Regexp.union(project_file_pattern, EVALUATED))
      gone = []
      modules = { ::Object => '' }.compare_by_identity
      constants = with_silence { all_constants }
      ahead = @last_load ? @last_load.adrift | borrowed_files.to_a : []
      parts = constants.select { |constant| constant.name.to_s == name && ahead.include?(constant.file) }.map(&:file)
      if parts.any?
        unload(parts, constants)
        return true
      end

      constants.each { |constant| modules[constant.value] ||= "#{constant.path}::" if constant.named }
      modules.to_a.product(removed.to_a) do |(namespace, prefix), (constant, files)|
        next unless files.include?(module_call(namespace, :const_source_location, constant, false)&.first)
        next if kept?(Constant.new(namespace, constant, "#{prefix}#{constant}", files.first))
        remove_from(namespace, constant, "#{prefix}#{constant}")
        gone << constant
      end
      gone.include?(name)
    end

    ##
    # Removes a constant, which +autoload+ finds again unless the files that said so are among those that go.
    #
    def remove_from(namespace, name, path, files = [])
      module_call(namespace, :remove_const, name)
      declared = autoloads[path]
      module_call(namespace, :autoload, name, declared.feature) if declared && !(declared.files - files.to_a).empty?
      logger.devel "Removed constant #{path} from #{constant_name(namespace)}"
    end

    ##
    # What each constant to load with +autoload+ comes from, by its path.
    #
    def autoloads
      @autoloads ||= {}
    end

    ##
    # Runs the block with the texts that a start has by then: without those of the applications that reload, which come
    # as they are set up, the files that are gone, and what a reload that failed had added.
    #
    def without_app_texts
      return yield unless defined?(I18n)
      apps = mounted_applications
      texts.restore(apps.keys, staying: apps.reject { |_, reloads| reloads }.keys, failed: !@last_load.nil?)
      I18n.reload!
      yield
      loaded = true
    ensure
      unless loaded || apps.nil? # they still answer
        texts.list(apps.keys)
        I18n.reload!
      end
    end

    ##
    # Notes that the files of texts of an application come here.
    #
    def add_texts(app)
      texts.add(app) if defined?(I18n)
    end

    ##
    # Puts the files of texts in order and reads them again.
    #
    def reload_texts
      return unless defined?(I18n)
      texts.arrange(Padrino.mounted_apps.map(&:app_obj))
      I18n.reload!
      self.special_files += app_locale_files
      locale_files.each { |file| File.file?(file) ? update_modification_time(file) : MTIMES.delete(file) }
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
      file_new?(file) || File.mtime(file) != MTIMES[file]
    end

    ###
    # Returns true if the file is new.
    #
    def file_new?(file)
      MTIMES[file].nil?
    end

    ##
    # Tells if a feature should be excluded from Reloader tracking.
    #
    def feature_excluded?(file)
      !path_inside?(named_in_root(file), Padrino.root) || (path_excluded?(file) && !requested_files.include?(file))
    end

    ##
    # The controllers, helpers and mailers that an application loaded itself.
    #
    def app_listed
      @app_listed ||= Set.new
    end

    ##
    # The files that requests required, also those that don't run again otherwise: of +config+, or of an application
    # that doesn't reload.
    #
    def requested_files
      @requested_files ||= Set.new
    end

    # What a request can load, but stays: a file of a gem, or of a folder that the project excludes.
    def left_alone?(file)
      inside_any?(file, steady_gems) || inside_any?(file, excluded_paths - [Padrino.root('config')])
    end

    ##
    # Tells if the file is in one of the excluded paths, or is one of them.
    #
    def path_excluded?(file)
      inside_any?(file, excluded_paths) && named_in_root(file) != apps_file
    end

    # +exclude+, by the name of the root: a path there can come from +__dir__+, which follows a symlink.
    def excluded_paths
      given = [Padrino.root, *exclude]
      return @excluded_paths.last if @excluded_paths&.first == given
      (@excluded_paths = [given, exclude.map { |path| named_in_root(path.to_s) }]).last # a Pathname, say
    end

    # Tells if the file is one of the paths or inside one, all of them by the name of the root (see #named_in_root).
    def inside_any?(file, paths)
      return false if paths.empty?
      file = named_in_root(file)
      paths.any? { |path| path_inside?(file, path) }
    end

    ##
    # Tells if a NameError in the file ends the load: in config/apps.rb it does at the boot, as in production,
    # while a reload may have to wait for the class of a new file.
    #
    def tried_once?(file)
      path_excluded?(file) || (file == apps_file && !@last_load)
    end

    ##
    # Tells if the file is the path itself or inside it, so /app-gem isn't inside /app.
    #
    def path_inside?(file, path)
      file.start_with?(path) && (file == path || file.start_with?(File.join(path, '')))
    end

    # The file by the name of Padrino.root if that is a symlink: +require_relative+ takes the folder it stands for.
    def named_in_root(file)
      root = Padrino.root
      @real_root = [root, File.join(source_paths([root]).to_a.last, ''), File.join(root, '')] unless @real_root&.first == root
      _, real, given = @real_root
      real != given && file.start_with?(real) && !file.start_with?(given) ? file.sub(real) { given } : file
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
    # The mounted applications that a reload replaces: not those with a file that was loaded without tracking.
    #
    def reloadable_apps
      return reloading_apps if untracked_files.empty?
      reloading_apps.select { |app| untracked(app.dependencies).empty? }
    end

    def reloading_apps
      Padrino.mounted_apps.map(&:app_obj).select { |app| app_reloads?(app) }
    end

    # Counts the threads that have Ruby's warnings off (see #with_silence).
    SILENCE = Mutex.new
    @silencers = 0
    private_constant :SILENCE

    ##
    # Runs the block without Ruby's warnings. That is for the whole process, and threads can do it together: the last
    # one turns them on again.
    #
    def with_silence(&block)
      Thread.handle_interrupt(Object => :never) do
        SILENCE.synchronize do
          @verbose = $-v if @silencers.zero?
          @silencers += 1
          $-v = nil
        end
        begin
          Thread.handle_interrupt(Object => :immediate, &block)
        ensure
          SILENCE.synchronize { $-v = @verbose if (@silencers -= 1).zero? }
        end
      end
    end

    # Module's own methods as Ruby defines them, so a class or module that overrides one
    # (+name+, +const_get+, ...) is still found by its constant and can't break a reload.
    MODULE_METHODS = %i[name inspect instance_method instance_methods private_instance_methods constants autoload autoload? const_defined? const_get const_source_location
                        remove_const ancestors singleton_class <=]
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
