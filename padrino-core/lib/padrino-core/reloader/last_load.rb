module Padrino
  module Reloader
    ##
    # What the last complete load left, which a reload has to bring back. A reload takes it ahead of its first
    # try and keeps it until one succeeds, so that nothing is read from what a failed try left.
    #
    # @private
    class LastLoad
      # The files that a reload leaves as they are, those that the applications load as they're set up, and the
      # place of each file in the order of that load, for those that no folder of Padrino.dependency_paths has.
      attr_reader :staying, :set_up, :places

      # The files that run again, also by the names that Ruby has for them behind a symlink.
      attr_reader :again

      # The Journal of that load, with what Padrino's lists had, and what of that isn't in it.
      attr_reader :journal, :lists, :untold

      # The classes of the project.
      attr_reader :classes

      # The before_load hooks that didn't run at the boot, since they were added later: they run ahead of a reload.
      attr_reader :late_hooks

      # The after_load hooks that are only called once the applications are set up, since they were added later.
      attr_reader :later_hooks

      # The folders of the applications that were mounted, with whether each reloads, if one doesn't.
      attr_reader :steady

      # The applications that were mounted, each with whether it reloads.
      attr_reader :apps

      # The files that may come with nothing that runs again (see Reloader#adrift_files).
      attr_reader :adrift

      ##
      # +parts+ has the files that a file which runs again requires again, whatever else loaded them, +own+ those
      # that a reload loads itself, +loaders+ the file that required each, +loaded+ all files loaded by the end of
      # Padrino.load!, and +app_files+ the files of the applications that no other file mounts again, or that loaded
      # ahead of config/apps.rb, and their parts that did.
      #
      def initialize(places:, parts:, staying:, again:, own:, adrift:, loaders:, loaded:, set_up:, ahead:, app_files:,
                     journal:, lists:, untold:, classes:, late_hooks:, later_hooks:, steady:, apps:)
        @places = places
        @parts = parts - adrift
        @staying = staying
        @again = again
        @own = own | adrift
        @loaders = loaders
        @loaded = loaded
        @set_up = set_up - adrift
        @ahead = ahead
        @app_files = app_files
        @journal = journal
        @lists = lists
        @untold = untold
        @classes = classes
        @late_hooks = late_hooks
        @later_hooks = later_hooks
        @steady = steady
        @apps = apps
        @adrift = adrift
      end

      ##
      # The files that a reload loads itself, although another one required them first.
      #
      def brought
        @adrift | @own.reject { |file| [nil, file].include?(@loaders[file]) }
      end

      ##
      # What boot.rb or a file of config had loaded by the end of Padrino.load!, and the files of
      # Padrino.dependency_paths.
      #
      def loaded_files
        files.select { |file| @loaded.include?(file) }
      end

      ##
      # The files of Padrino.dependency_paths with those that boot.rb or a file of config loaded, each behind
      # the ones that had loaded ahead of it: a file that opens a model again needs the model first. A part that
      # another file requires comes with that one, which may have to wait for others. What an initializer required
      # comes first, an application too.
      #
      def boot_files(dependencies)
        ahead = @ahead & (dependencies | @app_files)
        dependencies -= ahead
        dependencies -= adrift & loaded_files.to_a # that came with another file, ahead of the others in their folder
        behind = (loaded_files - ahead - dependencies - @parts.to_a).group_by do |file|
          dependencies.rindex { |other| places.fetch(other, Float::INFINITY) < places.fetch(file, -1) }
        end
        [*ahead, *behind[nil], *dependencies.flat_map.with_index { |file, index| [file, *behind[index]] }]
      end

      ##
      # All of them, so also what boot.rb loaded after Padrino.load!, or a request. A file that one which runs
      # again required isn't among them: that one requires it again, unless it was edited.
      #
      def files
        others = places.keys - staying.to_a - @set_up
        others.select! { |file| @own.include?(file) || staying.include?(@loaders[file]) }
        (@app_files | others).sort_by.with_index { |file, index| [places.fetch(file, -1), index] }
      end
    end
  end
end
