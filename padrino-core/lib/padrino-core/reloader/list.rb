module Padrino
  module Reloader
    ##
    # A list that files of the project add to (Padrino.middleware, say). While a file or hook is recorded, it notes
    # which files were loading as each entry came: a gem or a file of config that another file requires doesn't run
    # again with that one, so what it added has to stay.
    #
    # @private
    class List < Array
      # Ruby's names for the code of a file outside any method, class or block.
      FILE_LABELS = ['<top (required)>', '<main>'].freeze
      private_constant :FILE_LABELS

      class << self
        ##
        # Runs the block, and notes what the lists get meanwhile. Calls +noticed+ for each entry.
        #
        def recording(noticed)
          before = [@files, @noticed]
          @files ||= {}.compare_by_identity
          @noticed = noticed
          yield
        ensure
          @files, @noticed = before
        end

        ##
        # The files that were loading as the entry came, the innermost first.
        #
        def files_loading(entry)
          @files.fetch(entry, [])
        end

        ##
        # What came, in that order.
        #
        def noted
          @files.keys
        end

        def note(entries)
          return if @files.nil?
          loading = nil
          entries.reject { |entry| @files.key?(entry) }.each do |entry|
            @files[entry] = loading ||= caller_locations.select { |place| FILE_LABELS.include?(place.label) }.map(&:path)
            @noticed.call
          end
        end
      end

      %i[<< push append unshift prepend].each do |method|
        define_method(method) { |*entries| super(*entries).tap { List.note(entries) } }
      end

      def insert(index, *entries)
        super.tap { List.note(entries) }
      end

      def concat(*lists)
        super.tap { List.note(lists.flatten(1)) }
      end
    end
  end
end
