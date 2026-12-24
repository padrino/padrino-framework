require 'pathname'
require 'padrino-core/reloader/rack'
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
    # Loads the code of the project again if any of it changed: models, lib, config/apps.rb and the
    # applications. An edited text (a locale file) is only read again.
    #
    def reload!
      refused, changed = changed_files.partition { |file| refused_files.include?(file) }
      refused.each { |file| skip_untracked(file) }
      texts, changed = changed.partition { |file| locale_files.include?(file) }
      excluded, code = changed.partition { |file| feature_excluded?(file) }
      excluded.each { |file| safe_load(file) }
      if code.any? || @half_loaded # as when the new file that failed is deleted
        load_again(code)
      elsif texts.any?
        reload_locales
      end
    end

    ##
    # Unloads all the code loaded so far, then does what the boot does: loads the dependencies, config/apps.rb
    # last, which mounts the applications, and sets these up. The files of a given application run again too,
    # mounted or not.
    #
    # @private
    def load_again(edited = [], app: nil)
      unless @half_loaded # a load that failed leaves these incomplete
        @order = last_order
        @added_later = added_later
      end
      @half_loaded = true
      apps = [*reloadable_apps, *app]
      app_files = apps.map(&:app_file).compact
      listed = listed_files(apps)
      locked_files.subtract(listed) # an application is replaced, whatever boot.rb loaded of it
      constants = with_silence { all_constants }
      files = (tracked_files | listed) - locale_files
      # The file of a constant to keep runs again only when it's edited itself.
      files -= constants.select { |constant| excluded_name?(constant.path) }.map(&:file) - edited
      unload(files, constants, modules: true)
      Padrino.require_dependencies(Padrino.dependency_paths, track: true)
      Padrino.require_dependencies(app_files, track: true) # those that config/apps.rb doesn't mount
      padrino_lists.zip(@added_later) { |list, entries| list.replace((list - entries) + entries) }
      Padrino.mounted_apps.each(&:remount)
      # What boot.rb loaded after Padrino.load!, or a request, by autoload say.
      Padrino.require_dependencies(files - MTIMES.keys, track: true)
      reload_locales
      @loads = loads + 1
      @half_loaded = false
    end

    ##
    # The files in the order in which they loaded the last time (see #last_order), so that those that had to
    # wait for another then don't fail first again. A new file keeps its place ahead of the next one.
    #
    # @private
    def in_order(files)
      return files if @order.nil?
      place = @order.size
      places = files.reverse.map { |file| place = @order[file] || place }.reverse
      files.sort_by.with_index { |_, index| [places[index], index] }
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
    # Unloads the files loaded so far, but for those of applications.
    #
    def clear!
      constants = with_silence { all_constants }
      unload(tracked_files - constants.select { |constant| application?(constant.value) }.map(&:file), constants, modules: true)
      MTIMES.clear
      untracked_files.clear
      @unfinished = @half_loaded = false
      @error = @looked_at = nil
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

      if loading_files.include?(file)
        # A NameError, so that require_dependencies tries the file again.
        raise NameError, "#{file} was loaded again while it was still loading. " \
                         "Check that it doesn't load itself, for example by loading its whole folder"
      end
      if $LOADED_FEATURES.include?(file)
        # Another file required it.
        return update_modification_time(file) if file_new?(file) && !options[:force]
        unload([file])
      end
      logger.devel(file_new?(file) ? :loading : :reload, began_at, file)
      removed = {}
      begin
        loading_files << file
        modified = File.mtime(file)
        record_added(file) { track_required { with_silence { require(file) } } }
        MTIMES[file] = modified
        loaders[file] = loading_files.first
      rescue Exception => e
        unless options[:cyclic]
          logger.exception e, :short
          logger.error "Failed to load #{file}; removing partially defined constants"
        end
        unload([file])
        retry if remove_mismatched(e, removed)
        raise
      ensure
        loading_files.delete(file)
      end
    end

    ##
    # Runs the block, and records the files of the project that it requires, so that a reload runs them again.
    #
    def track_required
      count = $LOADED_FEATURES.size
      yield
    ensure
      $LOADED_FEATURES.drop(count).each do |file|
        next unless file.end_with?('.rb') && file_new?(file) && !feature_excluded?(file)
        update_modification_time(file)
        loaders[file] = loading_files.first
      end
    end

    ##
    # A Kernel::require for when tracking is disabled. Only the modification time is
    # recorded, so later changes are detected but the file is not reloaded.
    #
    def untracked_load(file, app: false)
      file = figure_path(file)
      features = $LOADED_FEATURES.dup
      begin
        required = record_added(file) { with_silence { require(file) } }
      rescue Exception
        app ? unload([file]) : rollback_untracked(file, $LOADED_FEATURES - features)
        raise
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
    # Runs the block, and records what the file adds to Padrino meanwhile, which goes with the file.
    #
    def record_added(file)
      sizes = padrino_lists.map(&:size)
      yield
    ensure
      added[file] = padrino_lists.zip(sizes).map { |list, size| list.drop(size) }
    end

    ##
    # What the files of a project add to: the hooks, the middleware of Padrino.use and the mounted applications.
    #
    def padrino_lists
      [Padrino.before_load, Padrino.after_load, Padrino.global_configurations, Padrino.middleware, Padrino.mounted_apps]
    end

    def added
      @added ||= {}
    end

    ##
    # What these have behind the entries of the project's files, from config.ru say, where it stays.
    #
    def added_later
      entries = added.values.flatten(2)
      padrino_lists.map { |list| list.drop_while { |entry| !entries.include?(entry) } - entries }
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
    # The files that a reload can't run again: those, and the ones of an application that has one of them.
    #
    def refused_files
      untracked_files | (listed_files(reloading_apps - reloadable_apps) - listed_files(reloadable_apps))
    end

    ##
    # The place in which each file finished in the last load. A file that another one required shares the place
    # of that one, which goes first: a class can require its parts, which open it again.
    #
    def last_order
      places = MTIMES.keys.each_with_index.to_h
      places.to_h { |file, place| [file, places.fetch(loaders[file], place)] }
    end

    ##
    # The file being loaded as each one was: itself or, if another one required it, the outermost of these.
    #
    def loaders
      @loaders ||= {}
    end

    ##
    # Files being loaded with tracking.
    #
    def loading_files
      @loading_files ||= Set.new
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
      MTIMES.keys.reject do |file|
        feature_excluded?(file) || untracked_files.include?(file) || locked_files.include?(file) ||
          (steady.any? && steady_file?(file, steady) && !dependency?(file))
      end
    end

    ##
    # The folders of the mounted applications, the innermost first, if any of them stays.
    #
    def steady_folders
      folders = Padrino.mounted_apps.map do |app|
        [File.expand_path(app.app_root), reloadable_apps.include?(app.app_obj) || dependency?(app.app_file)]
      end
      return [] if folders.all?(&:last)
      folders.sort_by { |folder, reloads| [-folder.size, reloads ? 0 : 1] }
    end

    def steady_file?(file, folders)
      _, reloads = folders.find { |folder, _| path_inside?(file, folder) }
      reloads == false
    end

    ##
    # The files that changed, those to load for the first time and those deleted.
    #
    def changed_files
      tracked = tracked_files
      others = (dependency_files | listed_files(reloading_apps) | locale_files) - tracked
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
      files = special_files.to_a + reloadable_apps.flat_map { |app| app.respond_to?(:locale_path) ? app.locale_path : [] }
      files.map { |file| File.expand_path(file) }.uniq
    end

    ##
    # Files loaded before Padrino.load! (see #lock!).
    #
    def locked_files
      @locked_files ||= Set.new
    end

    ##
    # Removes what the files defined and added to Padrino, so that they can run again: their classes and, with
    # modules: true, their modules and other constants. (One file that failed keeps those: other files may have
    # added to them. At the boot it keeps the class of an application too, as in production, for config/apps.rb.)
    #
    # A module that a class or module of other files (of a gem, say) includes can't be replaced. It stays, and
    # so does what it's in, for its file to open again. What is nested in a class or module that goes stays in
    # it, for the objects that still run its code.
    #
    def unload(files, constants = with_silence { all_constants(within: project_file_pattern) }, modules: false)
      files = files.reject { |file| feature_excluded?(file) }
      paths = source_paths(files)
      files.each { |file| forget(file) }
      if $LOADED_FEATURES.any? { |feature| paths.include?(feature) } # Ruby indexes a list again that was touched
        $LOADED_FEATURES.reject! { |feature| paths.include?(feature) }
      end
      return if constants.none? { |constant| paths.include?(constant.file) }

      in_use = modules ? modules_in_use(constants, paths) : {}
      project_file = project_file_pattern
      constants = constants.select { |constant| project_file.match?(constant.file) }
      holds = {}.compare_by_identity # the modules that something stays in
      going, staying = constants.partition do |constant|
        goes = paths.include?(constant.file) && !kept?(constant) && !(constant.named && in_use[constant.value]) &&
               (constant.class? || !holds[constant.value])
        holds[constant.namespace] = true unless goes
        goes && (modules || (constant.class? && (@half_loaded || !application?(constant.value))))
      end
      gone = {}.compare_by_identity # what is inside these goes with them
      going.reverse_each do |constant|
        gone[constant.value] = true if constant.named
        remove_from(constant.namespace, constant.name, constant.path) unless gone[constant.namespace]
      end

      staying.each { |constant| reset_concern(constant.value) if paths.include?(constant.file) && concern?(constant.value) }
    end

    def forget(file)
      MTIMES.delete(file)
      padrino_lists.zip(added.delete(file) || []) do |list, entries|
        list.reject! { |entry| entries.any? { |added| added.equal?(entry) } } if entries&.any?
      end
    end

    def concern?(mod)
      defined?(::ActiveSupport::Concern) && ::ActiveSupport::Concern === mod
    end

    ##
    # The files as Ruby reports them for the constants they set: JRuby resolves symlinks.
    #
    def source_paths(files)
      Set.new(files.flat_map { |file| File.exist?(file) ? [file, File.realpath(file)] : [file] })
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

    ##
    # Every constant, of gems too, since the project can define some in their modules. Those inside a class or
    # module come ahead of it.
    #
    # ceiling: +within+, a pattern, looks only into the modules that matching files define, which takes a
    # fraction of the time but misses what a file that failed left in a module of a gem. Its next try opens
    # that again, or replaces it if its superclass changed (see #remove_mismatched).
    #
    def all_constants(namespace = ::Object, prefix = '', found = [], within: nil)
      constants, autoload, get, location, name_of = MODULE_METHODS.values_at(:constants, :autoload?, :const_get, :const_source_location, :name)
      constants.bind_call(namespace, false).each do |name|
        next if autoload.bind_call(namespace, name, false)
        value = get.bind_call(namespace, name, false)
        path  = "#{prefix}#{name}"
        named = ::Module === value && name_of.bind_call(value) == path
        file  = location.bind_call(namespace, name, false)&.first || nil # Ruby 3.0 and older give false for none
        file  = File.expand_path(file) if file == $PROGRAM_NAME # an application run as +ruby app.rb+
        all_constants(value, "#{path}::", found, within: within) if named && !::Object.equal?(value) && (within.nil? || within.match?(file))
        found << Constant.new(namespace, name, path, file, value, named)
      rescue NameError # JRuby lists Java constants that it can't get
        next
      end
      found
    end

    ##
    # The modules that a class or module which none of the files defines (of a gem, say) includes, extends or
    # prepends. Ruby can't swap these for new ones.
    #
    # ceiling: only classes and modules count as users, not an object extended with a module of the project
    # (Sequel's +DB.extend+), which keeps the old one. Ruby doesn't list private constants, so a private
    # class in a module that stays is opened again, or replaced if its superclass changed (see
    # #remove_mismatched). Upgrade path: none known in plain Ruby.
    #
    def modules_in_use(constants, paths)
      in_use = {}.compare_by_identity
      constants.each do |constant|
        next if !constant.named || paths.include?(constant.file)
        [constant.value, module_call(constant.value, :singleton_class)].each do |user|
          module_call(user, :ancestors).each { |mod| in_use[mod] = true unless ::Class === mod }
        end
      end
      in_use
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
    # a private class, or one of a file run with +load+, which #unload doesn't find. Returns whether
    # the file can run again. +removed+ has those of its earlier tries, which each try defines again.
    #
    def remove_mismatched(error, removed)
      location = error.backtrace_locations&.first if error.is_a?(TypeError)
      name = error.message[/superclass mismatch for class (?:\S+::)?([^\s:]+)/, 1] if location
      return if name.nil? || removed.key?(name)
      removed[name] = [location.path, location.absolute_path].grep(project_file_pattern)
      gone = []
      modules = { ::Object => '' }.compare_by_identity
      with_silence { all_constants }.each { |constant| modules[constant.value] ||= "#{constant.path}::" if constant.named }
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
    # Reads the texts again, without those of deleted files.
    #
    def reload_locales
      return unless defined?(I18n)
      self.special_files += locale_files
      deleted = special_files.reject { |file| File.file?(file) }
      self.special_files -= deleted
      I18n.load_path = (I18n.load_path | special_files.to_a) - deleted # which has I18n read them again
      special_files.each { |file| update_modification_time(file) }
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
    # Tells if a feature should be excluded from Reloader tracking.
    #
    def feature_excluded?(file)
      !path_inside?(file, Padrino.root) || path_excluded?(file)
    end

    ##
    # Tells if the file is in one of the excluded paths, or is one of them.
    #
    def path_excluded?(file)
      exclude.any? { |excluded_path| path_inside?(file, excluded_path) } && file != apps_file
    end

    ##
    # Tells if a NameError in the file ends the load: in config/apps.rb it does at the boot, as in production,
    # while a reload may have to wait for the class of a new file.
    #
    def tried_once?(file)
      path_excluded?(file) || (file == apps_file && !@half_loaded)
    end

    ##
    # Tells if the file is the path itself or inside it, so /app-gem isn't inside /app.
    #
    def path_inside?(file, path)
      file.start_with?(path) && (file == path || file.start_with?(File.join(path, '')))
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

    ##
    # Tells if the application reloads when the code changes: one that a file of the project defines, unless it
    # says otherwise (+set :reload, false+). Any other is a Rack application like those of a gem, and stays.
    #
    def app_reloads?(app)
      file, = constant_location(constant_name(app)) if ::Module === app
      file &&= File.expand_path(file)
      return false unless file && project_file_pattern.match?(file)
      app.respond_to?(:reload) ? app.reload? : enabled?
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
    MODULE_METHODS = %i[name constants autoload? const_defined? const_get const_source_location remove_const ancestors singleton_class]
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
