module Padrino
  module Reloader
    ##
    # What a load added to Padrino's lists (Padrino.middleware, say), step by step, with the files and hooks that
    # did. A reload doesn't run every file again: those of config and gems stay. So the journal of a reload
    # follows the last one, and as the load gets to a step of that, it first adds what such files had added by then.
    #
    # @private
    class Journal
      # Ruby's names for the code of a file outside any method, class or block.
      FILE_LABELS = ['<top (required)>', '<main>'].freeze
      private_constant :FILE_LABELS

      ##
      # A file or hook that started, ended or added entries to a list, by a method (the +way+) with its +arguments+.
      # The +sources+ are the files and hooks that were running then, the innermost first; +number+ tells the
      # additions of that one apart.
      #
      Step = Struct.new(:sources, :number, :list, :way, :arguments, :added, :undone, :left) do
        def place
          [sources.first, number]
        end

        # The one that adds these entries again when it runs again: a file that failed doesn't count.
        def owner
          @owner || sources.find { |source| !source.is_a?(String) || $LOADED_FEATURES.include?(source) } || sources.last
        end

        def settle
          @owner = owner
        end

        def only(present)
          dup.tap { |step| step.added = added.select { |entry| present.key?(entry) } if added }
        end
      end
      private_constant :Step

      attr_reader :steps

      ##
      # The block tells which files and hooks don't run again.
      #
      def initialize(last = nil)
        @steps = []
        @running = []
        @coming = []
        @lasting = {}.compare_by_identity
        @places = {} # with no block, which would keep the last journal
        @hooks = []
        @next = 0
        return unless last
        present = {}.compare_by_identity
        Reloader.lists { |_, list| list.each { |entry| present[entry] = true } }
        last.steps.each do |step|
          stays = yield(step.owner)
          step = step.only(present) if stays
          stays ? @lasting[step] = true : (@places[step.place] ||= []) << @coming.size
          @hooks << @coming.size if step.number == :start && step.sources.first.is_a?(Symbol)
          @coming << step
        end
      end

      ##
      # Runs the block, which is the code of this file or hook. Once that ends without an error, nothing is left of a
      # try that failed.
      #
      def record(source)
        @running << [source, caller_locations.size]
        mark(:start)
        yield.tap { undo(left_by(source)) }
      ensure
        mark(:end)
        @running.pop
      end

      ##
      # Notes what the block adds to a list, instead of the settings that this file or hook had left when it failed.
      #
      def add(list, method, arguments, &addition)
        return yield if @adding || list.name.nil?
        step = Step.new(sources, nil, list.name, method, arguments, entries(method, arguments))
        undo(left_by(step.sources.first))
        step.number = @steps.count { |other| other.added && other.sources.first == step.sources.first }
        follow(step, &addition)
      end

      ##
      # Remembers which files did what, before a reload unloads them.
      #
      def settle
        steps.each(&:settle)
        self
      end

      ##
      # Adds the rest of what the last load left.
      #
      def finish
        bring_back(@coming.size)
        [@coming, @lasting, @places, @hooks].each(&:clear) # they keep the old code
        @next = 0
      end

      ##
      # The additions that these files made.
      #
      def of(files)
        @steps.select { |step| step.added && !step.undone && !step.left && files.include?(step.owner) }
      end

      ##
      # Takes back what these files added, which failed. What they mounted stays, in its place: Padrino.mount doesn't
      # add it again. Their settings stay until they add something again, or finish: they may wait for another file,
      # and an application that loads ahead of that needs them.
      #
      def leave(files)
        steps = of(files).reject { |step| step.list == :mounted_apps }
        settings, others = steps.partition { |step| step.list == :global_configurations }
        undo(others)
        settings.each do |step|
          step.settle
          step.left = true
        end
      end

      ##
      # Takes these additions out of Padrino's lists.
      #
      def undo(steps)
        steps.each { |step| step.undone = true }
        steps.group_by(&:list).each do |name, added|
          times = Hash.new(0).compare_by_identity # the same block may be there twice
          added.flat_map(&:added).each { |entry| times[entry] += 1 }
          list = Padrino.public_send(name)
          list.replace(list.reverse.reject { |entry| times[entry].positive? && (times[entry] -= 1) }.reverse)
        end
      end

      ##
      # The files that added something while another one of these required them.
      #
      def nested(files)
        @steps.map(&:sources).select { |file, other| files.include?(file) && files.include?(other) }.map(&:first)
      end

      ##
      # The additions to a list behind the end of that hook.
      #
      def behind(hook, name)
        ended = @steps.rindex { |step| step.place == [hook, :end] }
        ended ? @steps.drop(ended).select { |step| step.list == name && !step.undone } : []
      end

      private

      def left_by(source)
        @steps.select { |step| step.left && !step.undone && step.sources.include?(source) }
      end

      def sources
        running, depth = @running.last
        locations = caller_locations
        locations = locations.first(locations.size - depth) if depth
        files = locations.select { |location| FILE_LABELS.include?(location.label) }.map(&:path)
        [*files, *(running && @running.map(&:first).reverse)].uniq
      end

      def mark(number)
        follow(Step.new(@running.map(&:first).reverse, number))
      end

      ##
      # Takes a step: behind what came ahead of it in the last load, and ahead of what came right behind it.
      #
      def follow(step)
        close(step)
        index = coming(step)
        bring_back(index) if index
        @steps << step
        result = yield if block_given?
        return result unless index
        @next += 1
        bring_back((@next...@coming.size).find { |place| !@lasting.key?(@coming[place]) } || @coming.size)
        result
      end

      ##
      # Where that step is among the next ones of the last load. What came behind the hooks stays behind them, also
      # when the file that added it now loads ahead of them.
      #
      def coming(step)
        return unless @places.key?(step.place)
        hooks = @hooks.find { |place| place >= @next } || @coming.size
        @places[step.place].find { |place| place.between?(@next, hooks) }
      end

      ##
      # Marks the end of the files that others required, which nothing tells of: they were running at the last
      # step and aren't now.
      #
      def close(step)
        last = @steps.last
        return if last.nil? || @coming.any? && @lasting.key?(last)
        open = last.number == :end ? last.sources.drop(1) : last.sources
        (open - step.sources).each { |file| @steps << Step.new(open.drop(open.index(file)), :end) }
      end

      ##
      # Goes over the next steps of the last load, up to that one, and adds what the files that stay had added.
      #
      def bring_back(index)
        @adding = true
        @coming[@next...index].each do |step|
          next unless @lasting.key?(step)
          @steps << step
          add_again(step) if step.added&.any?
        end
        @next = index
      ensure
        @adding = nil
      end

      def add_again(step)
        list = Padrino.public_send(step.list)
        case step.way
        when :insert then list.insert(step.arguments.first.clamp(-list.size - 1, list.size), *step.added)
        when :concat then list.concat(step.added)
        else list.public_send(step.way, *step.added)
        end
      end

      def entries(method, arguments)
        case method
        when :insert then arguments.drop(1)
        when :concat then arguments.flatten(1)
        else arguments
        end
      end
    end
  end
end
