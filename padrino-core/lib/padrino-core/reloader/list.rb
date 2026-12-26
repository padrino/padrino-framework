module Padrino
  module Reloader
    ##
    # A list that files of the project add to (Padrino.middleware, say), and that tells the reloader what they add.
    #
    # @private
    class List < Array
      ##
      # The method of Padrino that gives this list; a copy has none.
      #
      attr_reader :name

      def initialize(name, entries = [])
        @name = name
        super(entries)
      end

      def initialize_copy(list)
        @name = nil
        super
      end

      %i[<< push append unshift prepend insert concat].each do |method|
        define_method(method) do |*arguments|
          Reloader.journal.add(self, method, arguments) { super(*arguments) }
        end
      end
    end
  end
end
