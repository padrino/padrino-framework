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

      # The entries of Padrino's lists (see Reloader::LISTS) that no reloaded file or hook adds again: those from
      # ahead of Padrino.load!, those of the files that ran during it (initializers) and those from after it.
      attr_reader :opening, :lasting, :later

      # The classes of the project.
      attr_reader :classes

      # The before_load hooks that didn't run at the boot, since they were added later: they run ahead of a reload.
      attr_reader :late_hooks

      ##
      # +required+ has the files that another one requires, with that one, and those that +autoload+ finds,
      # +loaded+ all files loaded by the end of Padrino.load!, and +app_files+ the files of the applications
      # that no other file mounts again, or that loaded ahead of config/apps.rb, and their parts that did.
      #
      def initialize(places:, staying:, required:, loaded:, set_up:, app_files:, lists:, classes:, late_hooks:)
        @places = places
        @staying = staying
        @required = required
        @loaded = loaded
        @set_up = set_up
        @app_files = app_files
        @opening, @lasting, @later = lists
        @classes = classes
        @late_hooks = late_hooks
      end

      ##
      # The files to load with Padrino.dependency_paths: what boot.rb or an initializer had loaded by then.
      #
      def loaded_files
        files.select { |file| @loaded.include?(file) }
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
