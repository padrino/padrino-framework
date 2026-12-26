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

      # The Journal of that load, with what Padrino's lists had, and what of that isn't in it.
      attr_reader :journal, :lists, :untold

      # The classes of the project.
      attr_reader :classes

      # The before_load hooks that didn't run at the boot, since they were added later: they run ahead of a reload.
      attr_reader :late_hooks

      # The after_load hooks that are only called once the applications are set up, since they were added later.
      attr_reader :later_hooks

      ##
      # +direct+ has the places of the files that no other one required, +parts+ those that a file which runs again
      # requires again, whatever else loaded them, +required+
      # the files that another one requires, with that one, and those that +autoload+ finds,
      # +loaded+ all files loaded by the end of Padrino.load!, and +app_files+ the files of the applications
      # that no other file mounts again, or that loaded ahead of config/apps.rb, and their parts that did.
      #
      def initialize(places:, direct:, parts:, staying:, required:, loaded:, set_up:, ahead:, app_files:, journal:, lists:, untold:, classes:, late_hooks:, later_hooks:)
        @places = places
        @direct = direct
        @parts = parts
        @staying = staying
        @required = required
        @loaded = loaded
        @set_up = set_up
        @ahead = ahead
        @app_files = app_files
        @journal = journal
        @lists = lists
        @untold = untold
        @classes = classes
        @late_hooks = late_hooks
        @later_hooks = later_hooks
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
      # comes first.
      #
      def boot_files(dependencies)
        ahead = @ahead & dependencies
        dependencies -= ahead
        behind = (loaded_files - ahead - dependencies - @parts.to_a).group_by do |file|
          dependencies.rindex { |other| @direct.key?(other) && @direct[other] < places.fetch(file, -1) }
        end
        [*ahead, *behind[nil], *dependencies.flat_map.with_index { |file, index| [file, *behind[index]] }]
      end

      ##
      # All of them, so also what boot.rb loaded after Padrino.load!, or a request. A file that one which runs
      # again required isn't among them: that one requires it again, unless it was edited.
      #
      def files
        others = places.keys - staying.to_a - @set_up
        others.select! { |file| !@required.key?(file) || staying.include?(@required[file]) }
        (@app_files | others).sort_by.with_index { |file, index| [places.fetch(file, -1), index] }
      end
    end
  end
end
