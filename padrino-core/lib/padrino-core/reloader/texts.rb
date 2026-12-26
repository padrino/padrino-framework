module Padrino
  module Reloader
    ##
    # The order of the files of texts in I18n.load_path, where the last file that has a text counts. An application
    # is one entry of that order (its name): the files it has by then stand there. So its new files come where a
    # start puts them, and a file that is away has its place when it's back, as when you switch branches.
    #
    # @private
    class Texts
      def initialize
        @listed = {}
        @away = @own = []
      end

      ##
      # Notes what is listed as an application is set up: it stands ahead of the files of that one.
      #
      def add(app)
        @listed[name(app)] = I18n.load_path.flatten
      end

      ##
      # Leaves out the files of the applications but for those that stay, the files that are gone, where I18n would
      # stop, and what a reload that failed had added.
      #
      def restore(apps, staying: [], failed: false)
        take(apps) unless failed && @order
        list(staying)
      end

      ##
      # Takes in what the code added or dropped since, and puts the files in order.
      #
      def arrange(apps)
        take(apps)
        list(apps)
      end

      ##
      # Lists the files in order, with those of these applications.
      #
      def list(apps)
        own = files_of(apps)
        files = last_ones(@order.flat_map { |entry| entry.is_a?(Symbol) ? own.fetch(entry, []) : [entry] })
        away = files.reject { |file| File.file?(file) }
        @away |= away # until they aren't listed, as something can interrupt this
        files -= away
        I18n.load_path = files unless I18n.load_path == files
        @away = away
      end

      private

      def take(apps)
        own = files_of(apps)
        files = last_ones(I18n.load_path.flatten - own.values.flatten - @own)
        @own = own.values.flatten
        now = own.keys.each_with_object(files.dup) do |app, entries|
          behind = (files - (@listed[app] || files)).first
          entries.insert(behind ? entries.index(behind) : -1, app)
        end
        mounted = own.keys
        order = @order ? insert_new(now, passed_on(mounted) & (now | @away)) : now
        @order = order.map { |entry| entry.is_a?(Symbol) ? mounted.shift : entry }
      end

      ##
      # The known entries, with a new application in the place of one that isn't mounted any more.
      #
      def passed_on(mounted)
        known = @order.grep(Symbol)
        heirs = (known - mounted).zip(mounted - known).to_h
        @order.map { |entry| heirs[entry] || entry }
      end

      ##
      # The known entries with the others of the list, each ahead of the one that follows it there or, at the end,
      # behind the last one that both have.
      #
      def insert_new(list, known)
        last = (list & known).last
        ahead, behind = last ? list.slice_after(last).to_a : [[], list]
        entries = known.dup.insert(last ? known.index(last) + 1 : -1, *behind)
        ahead.each_cons(2).reverse_each { |entry, follower| entries.insert(entries.index(follower), entry) unless entries.include?(entry) }
        entries
      end

      def files_of(apps)
        apps = apps.select { |app| app.respond_to?(:locale_path) }
        apps.to_h { |app| [name(app), app.locale_path.flatten.map { |file| File.expand_path(file) }] }
      end

      def name(app)
        app.to_s.to_sym
      end

      def last_ones(files)
        files.reverse.uniq.reverse
      end
    end
    private_constant :Texts
  end
end
