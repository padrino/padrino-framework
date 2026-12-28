module Padrino
  module Admin
    ##
    # One page of a model's records, in the order and with the search and filters that the address of the page asks
    # for: `page`, `sort`, `q` and `filter`. Whatever the address says, it uses only the columns it was given.
    #
    # The parameters must be those of the address, not +params+: a form has some for the fields of its model, which
    # can be named "page".
    #
    class List
      # @api private
      PER_PAGE = 25
      # @api private
      MAX_PAGE = 100_000
      # @api private
      MAX_QUERY_LENGTH = 200
      # The value of a filter for records whose column holds nothing, which no key or enum name is likely to be.
      # @api private
      NOT_SET = '__null__'.freeze

      ##
      # A column the list can be narrowed by. +kind+ is :enum, with the +names+ of its values, :boolean,
      # or :link, with the +target+ model. +text+ is what the address asks for, or nil, and +value+ what
      # the column would hold then, or nil for a text it can't hold.
      #
      Filter = Struct.new(:model, :column, :kind, :names, :target, :nullable, :text, :value, keyword_init: true) do
        def applied?
          !text.nil?
        end

        # Whether no record can match, as the column can't hold such a value.
        def impossible?
          applied? && value.nil? && text != NOT_SET
        end
      end

      # The parameters of an address that say what a list shows, without what no list could use.
      # @api private
      def self.clean(params)
        page = text(params['page'])
        page = page&.match?(/\A\d+\z/) ? page.to_i.clamp(1, MAX_PAGE) : 1
        filter = params['filter'].is_a?(Hash) ? params['filter'].to_h { |column, value| [text(column), text(value)] } : {}
        { page: page, sort: text(params['sort']), q: text(params['q'])&.slice(0, MAX_QUERY_LENGTH)&.rstrip,
          filter: filter.reject { |column, value| column.nil? || value.nil? } }
      end

      # +raw+ in UTF-8 without what isn't text and the spaces around it, or nil when nothing is left.
      # @api private
      def self.text(raw)
        return unless raw.is_a?(String)

        text = raw.encoding == Encoding::UTF_8 ? raw.scrub('') : raw.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: '')
        text = text.delete("\0").strip
        text unless text.empty?
      end
      private_class_method :text

      # @return [Array] The records of this page.
      attr_reader :records
      # @return [Class, nil] The model of the records.
      attr_reader :model
      # @return [Integer] The number of this page, from 1.
      attr_reader :page
      # @return [Integer] How many records the search and the filters leave, or where counting stopped.
      attr_reader :total_count
      # @return [String, nil] The text searched for, in a list with a search.
      attr_reader :query
      # @return [Array<Filter>] The columns the list can be narrowed by.
      attr_reader :filters
      # @return [Array<String>] The columns the list can be sorted by.
      attr_reader :sortable_columns
      # @return [Array<String>] The columns the search looks in.
      attr_reader :searchable_columns
      # @return [Filter, nil] The enum that says where a record stands, when a filter has it and it has few values.
      attr_reader :state
      # @return [Hash{String, nil => Integer, nil}, nil] How many records the search and the other filters leave with
      #   each value of {#state}, by its text in the address, and in all under nil. When those are more than are counted,
      #   each value has nil. Nil when the database couldn't tell.
      attr_reader :state_counts

      # @api private
      def initialize(records, params, sort: nil, search: nil, filter: nil, state: nil, per_page: PER_PAGE)
        @all = records
        @model = records.model
        @per_page = per_page.to_i < 1 ? PER_PAGE : per_page.to_i
        @sortable_columns = allowed(sort)
        @searchable_columns = allowed(search)
        asked = List.clean(params)
        @query = asked[:q] if searchable?
        @filters = @all.info ? allowed(filter).map { |column| build_filter(column, asked[:filter][column]) }.compact : []
        @state = @filters.find { |found| found.column == state.to_s && @all.info.state_names(state).any? }
        @default_sort = default_sort
        @sort = [asked[:sort], @default_sort].compact.find { |sorted| sortable?(sorted.delete_prefix('-')) }
        load_page(asked[:page])
      end

      # @return [Array(Integer, Boolean)] How many records there are without the search and the filters, and whether
      #   that is only where counting stopped. It takes one query.
      def count_all
        @all.count
      end

      # @return [Boolean] Whether the database couldn't do the search, which leaves the list empty.
      def search_failed?
        @search_failed
      end

      # @return [Boolean] Whether there are more records than {#total_count}.
      def capped?
        @capped
      end

      # @return [Boolean] Whether there is a page after this one.
      def next?
        @next
      end

      # @return [Integer, nil] The number of pages, or nil when there are more records than were counted.
      def total_pages
        pages(@total_count) unless capped?
      end

      # @return [Boolean] Whether the list has a search.
      def searchable?
        @searchable_columns.any?
      end

      # @return [Array<Filter>] The filters in use.
      def applied_filters
        @filters.select(&:applied?)
      end

      # @return [Boolean] Whether a search or a filter can leave records out of the list.
      def narrowed?
        !@query.nil? || applied_filters.any?
      end

      # @param [String, Symbol] column
      # @return [Boolean] Whether the list can be sorted by +column+.
      def sortable?(column)
        @sortable_columns.include?(column.to_s)
      end

      # @return [String, nil] The column the list is sorted by, after "-" from high to low, or nil for the order it
      #   has without being asked.
      def sort
        @sort unless @sort == @default_sort
      end

      # @return [Boolean] Whether the order the list has without being asked is that of the keys, the last added record
      #   first.
      def last_added_first?
        !@all.ordered? && !@all.info.nil? && @all.info.keys_count_up?
      end

      # @param [String, Symbol] column
      # @return [Symbol, nil] :asc or :desc when the list is sorted by +column+.
      def direction(column)
        { column.to_s => :asc, "-#{column}" => :desc }[@sort]
      end

      # @param [String, Symbol] column
      # @return [String, nil] What {#sort} is after one more click on the header of +column+: up, then down, then nil.
      def next_sort(column)
        return "-#{column}" if direction(column) == :asc

        column.to_s unless direction(column) && sort
      end

      # @return [Integer] The number of the first record of this page, from 1, or 0 without records.
      def first_number
        @records.empty? ? 0 : (@page - 1) * @per_page + 1
      end

      # @return [Integer] The number of the last record of this page, or 0 without records.
      def last_number
        @records.empty? ? 0 : first_number + @records.size - 1
      end

      # @return [Hash] The parameters of the address of this list, with those of +changes+ in place of its own.
      # @api private
      def params(changes = {})
        state = { page: @page, sort: sort, q: @query, filter: applied_filters.to_h { |filter| [filter.column, filter.text] } }
        List.compact(state.merge(changes), @default_sort)
      end

      # The parameters of an address without those that change nothing.
      # @api private
      def self.compact(params, default_sort = nil)
        params.reject do |name, value|
          case name
          when :page then value.to_i <= 1
          when :sort then value.to_s.empty? || value.to_s == default_sort
          when :q, :filter then value.nil? || value.empty?
          end
        end
      end

      private

      def allowed(columns)
        Array(columns).map(&:to_s).uniq & @all.columns
      end

      # The newest first, unless the scope has an order of its own or the key can't be sorted by.
      def default_sort
        key = @all.keys.first
        key = 'id' if key == '_id' && !sortable?(key) # Mongoid has both
        "-#{key}" if !@all.ordered? && @all.keys.one? && sortable?(key)
      end

      def build_filter(column, text)
        info = @all.info
        filter = Filter.new(model: @model, column: column, kind: info.kind(column), nullable: info.nullable?(column), text: text)
        case filter.kind
        when :enum
          values = info.enum_values(column)
          filter.names = values.keys
          filter.value = values[text]
        when :boolean
          filter.value = { 'true' => true, 'false' => false }[text]
        when :link
          filter.target = info.link(column)
          filter.value = info.cast(column, text) unless text.nil? || text == NOT_SET
          # A UUID may be typed in capitals, but the menu and the record have it in small letters.
          filter.text = filter.value.to_s unless filter.value.nil?
        else return
        end
        filter
      end

      def load_page(number)
        @search_failed = false
        show([])
        others = applied_filters - [@state]
        return @state_counts = state_counts_of(Hash.new(0)) if others.any?(&:impossible?)

        filtered = others.reduce(@all) { |records, filter| records.where(filter.column => filter.value) }
        return fetch(filtered, number) unless @query

        begin
          fetch(filtered.search(@searchable_columns, @query), number)
        rescue StandardError => e
          raise unless Records.database_error?(e) && works?(filtered)

          # Some databases give their message as raw bytes, which can't join the text of a search.
          reason = e.message.dup.force_encoding(Encoding::UTF_8).scrub
          Padrino.logger&.error("The search for #{@query.inspect} in #{@searchable_columns.join(', ')} failed: #{reason}")
          @search_failed = true
        end
      end

      # Tells a search the database can't do from a list that doesn't work at all.
      def works?(records)
        sorted(records).first(@per_page)
        true
      rescue StandardError
        false
      end

      def sorted(records)
        return records.order_by(@sort.delete_prefix('-'), @sort.start_with?('-') ? :desc : :asc) if @sort

        @all.ordered? ? records.then_by_key : records.order_by(nil, :desc)
      end

      # Shows page +number+, or the last one when it is past that. A single page needs no count, and the counts by state
      # have it up to where counting stops.
      def fetch(filtered, number)
        @state_counts = state_counts_of(filtered.count_by(@state.column)) if @state
        return if @state&.impossible?

        filtered = filtered.where(@state.column => @state.value) if @state&.applied?
        rows = rows_of(filtered, number)
        return show(rows) if number == 1 && rows.size <= @per_page

        known = @state_counts && @state_counts[@state.text]
        count, capped = known ? Records.cap(known) : filtered.count
        if rows.empty? && count.positive?
          number = capped ? 1 : pages(count)
          rows = rows_of(filtered, number)
        end
        show(rows, number, count, capped)
      end

      def state_counts_of(found)
        return unless @state && found

        { nil => found[:all], NOT_SET => found[nil] }.merge(@state.names.to_h { |name| [name, found[name]] })
      end

      def show(rows, number = 1, count = rows.size, capped = false)
        @records = rows.first(@per_page)
        @next = rows.size > @per_page
        @page = rows.empty? ? 1 : number
        @total_count = count
        @capped = capped
      end

      # One row more than the page has says whether there is a next one.
      def rows_of(filtered, number)
        sorted(filtered).first(@per_page + 1, (number - 1) * @per_page)
      end

      def pages(count)
        [(count - 1) / @per_page + 1, 1].max
      end
    end
  end
end
