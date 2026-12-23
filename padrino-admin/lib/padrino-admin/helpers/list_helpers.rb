require 'cgi/escape'

module Padrino
  module Admin
    module Helpers
      ##
      # Runtime helpers for paginated, sortable, searchable v2 admin index lists.
      #
      # Reads list state (`page`, `sort`, `q`) strictly from `request.GET` so it never
      # collides with form parameters such as `page[title]` on a model named `Page`.
      #
      module ListHelpers
        # @api private
        DEFAULT_PER_PAGE = 25
        # @api private
        COUNT_CAP = 10_000
        # @api private
        MAX_PAGE = 100_000
        # @api private
        MAX_QUERY_LENGTH = 200
        # @api private
        AR_LIKE_ESCAPE = '!'.freeze
        # @api private
        PAGE_DIGITS = /\A\d+\z/.freeze

        ##
        # Value object returned by {#admin_list} describing the rendered page and query state.
        #
        class Result
          attr_reader :records, :page, :per_page, :total_count, :query,
                      :sort_col, :sort_dir, :default_sort, :sortable_columns, :searchable_columns

          # @api private
          def initialize(records:, page:, per_page:, total_count:, capped:, has_next:,
                         query:, sort_col:, sort_dir:, default_sort:, sortable_columns:, searchable_columns:, search_failed: false)
            @records            = records
            @page               = page
            @per_page           = per_page
            @total_count        = total_count
            @capped             = capped
            @has_next           = has_next
            @query              = query
            @sort_col           = sort_col
            @sort_dir           = sort_dir
            @default_sort       = default_sort
            @sortable_columns   = sortable_columns
            @searchable_columns = searchable_columns
            @search_failed      = search_failed
          end

          # @return [Boolean] Whether the database couldn't do the search, which leaves the list empty.
          def search_failed?
            @search_failed
          end

          # @return [Boolean] Whether the total count exceeded {COUNT_CAP} and is capped.
          def capped?
            @capped
          end

          # @return [Boolean] Whether a previous page exists.
          def has_prev?
            @page > 1
          end

          # @return [Boolean] Whether a next page exists.
          def has_next?
            @has_next
          end

          # @return [Integer, nil] Total pages when uncapped, or `nil` when capped.
          def total_pages
            return nil if @capped
            return 1 if @total_count <= 0

            (@total_count - 1) / @per_page + 1
          end

          # @return [Boolean] Whether search is enabled for this list.
          def searchable?
            @searchable_columns.any?
          end

          # @param [String, Symbol] column
          # @return [Boolean] Whether +column+ is in the allowlisted sortable columns.
          def sortable?(column)
            @sortable_columns.include?(column.to_s)
          end

          # @return [String, nil] The URL `sort` value for the current sort, or `nil` when using the default sort.
          def sort_param
            return nil if @sort_col.nil?

            value = @sort_dir == :desc ? "-#{@sort_col}" : @sort_col
            value == @default_sort ? nil : value
          end

          # @param [String, Symbol] column
          # @return [String] ARIA `aria-sort` value (`'ascending'`, `'descending'`, or `'none'`).
          def aria_sort(column)
            return 'none' unless @sort_col == column.to_s

            @sort_dir == :desc ? 'descending' : 'ascending'
          end

          # @param [String, Symbol] column
          # @return [String] The `sort` param to navigate to when clicking +column+.
          def next_sort_for(column)
            col = column.to_s
            if @sort_col == col && @sort_dir == :asc
              "-#{col}"
            else
              col
            end
          end

          # @return [Integer] 1-based index of the first record shown on this page (0 when empty).
          def offset_from
            return 0 if @records.empty?

            (@page - 1) * @per_page + 1
          end

          # @return [Integer] 1-based index of the last record shown on this page (0 when empty).
          def offset_to
            return 0 if @records.empty?

            offset_from + @records.size - 1
          end
        end

        ##
        # Queries, filters, sorts, and paginates an Active Record, Sequel, or Mongoid scope
        # using `page`, `sort`, and `q` from `request.GET`.
        #
        # @param [Object] scope
        #   An Active Record relation/class, Sequel dataset/class, or Mongoid criteria/class of one table's
        #   records, filtered or ordered; not one with joins, groups, a limit or its own selected columns.
        # @param [Array<String, Symbol>, nil] sort
        #   Allowlisted columns shown in the table that may be sorted.
        # @param [Array<String, Symbol>, nil] search
        #   Allowlisted string/text columns shown in the table that may be searched.
        # @param [Integer] per_page
        #   Records per page (defaults to 25).
        #
        # @return [Padrino::Admin::Helpers::ListHelpers::Result]
        #
        def admin_list(scope, sort: nil, search: nil, per_page: DEFAULT_PER_PAGE)
          per_page = per_page.to_i
          per_page = DEFAULT_PER_PAGE if per_page < 1

          orm, normalized_scope = admin_list_detect_orm(scope)
          real_cols, pk = admin_list_model_metadata(orm, normalized_scope)
          sort_cols = orm == :mongoid && real_cols.include?('_id') ? (real_cols + ['id']).uniq : real_cols
          allowed_sort = admin_list_allowlist(sort, sort_cols)
          allowed_search = admin_list_allowlist(search, real_cols)

          get = admin_list_get_params
          query = admin_list_clean_query(get['q'])
          requested_page = admin_list_parse_page(get['page'])
          scope_ordered = admin_list_scope_ordered?(orm, normalized_scope)
          default_col = if !scope_ordered && pk.size == 1
                          if allowed_sort.include?(pk.first)
                            pk.first
                          elsif orm == :mongoid && pk.first == '_id' && allowed_sort.include?('id')
                            'id'
                          end
                        end
          default_sort = default_col ? "-#{default_col}" : nil
          sort_col, sort_dir, explicit_sort = admin_list_parse_sort(get['sort'], allowed_sort, default_col)
          keep_scope_order = scope_ordered && !explicit_sort

          searching = query && allowed_search.any?
          filtered = if searching
                       admin_list_apply_search(orm, normalized_scope, allowed_search, query)
                     else
                       normalized_scope
                     end
          ordered = admin_list_apply_order(orm, filtered, sort_col, sort_dir, pk, keep_scope_order)

          page, records, has_next, total_count, capped =
            begin
              admin_list_execute_page(orm, filtered, ordered, requested_page, per_page)
            rescue StandardError => e
              raise unless searching && admin_list_database_error?(orm, e) &&
                           admin_list_works_unsearched?(orm, normalized_scope, sort_col, sort_dir, pk, keep_scope_order, per_page)

              # Some databases give their message as raw bytes, which can't join the text of a search.
              reason = e.message.dup.force_encoding(Encoding::UTF_8).scrub
              Padrino.logger&.error("The search for #{query.inspect} in #{allowed_search.join(', ')} failed: #{reason}")
              search_failed = true
              [1, [], false, 0, false]
            end

          @_admin_list = Result.new(
            records: records,
            page: page,
            per_page: per_page,
            total_count: total_count,
            capped: capped,
            has_next: has_next,
            query: query,
            sort_col: sort_col,
            sort_dir: sort_dir,
            default_sort: default_sort,
            sortable_columns: allowed_sort,
            searchable_columns: allowed_search,
            search_failed: search_failed || false
          )
        end

        ##
        # Returns a query-parameter Hash carrying preserved list state (`page`, `sort`, `q`)
        # from the current list result or `request.GET`, merged with +overrides+.
        #
        # @param [Hash] overrides
        #   Additional route/query parameters (e.g. `id: record.id`, `page: 2`, `q: nil`).
        # @return [Hash] Compact parameter Hash ready to pass to `url(...)`.
        #
        def admin_list_params(overrides = {})
          base = {}
          if defined?(@_admin_list) && @_admin_list
            base[:page] = @_admin_list.page if @_admin_list.page > 1
            base[:sort] = @_admin_list.sort_param if @_admin_list.sort_param
            base[:q]    = @_admin_list.query if @_admin_list.query
          else
            get = admin_list_get_params
            page = admin_list_parse_page(get['page'])
            base[:page] = page if page > 1 && page <= MAX_PAGE
            raw_sort = admin_list_clean_string(get['sort'])
            base[:sort] = raw_sort if raw_sort
            q = admin_list_clean_query(get['q'])
            base[:q] = q if q
          end

          merged = base.merge(overrides)
          merged.delete(:page) if merged.key?(:page) && (merged[:page].nil? || merged[:page].to_i <= 1)
          merged.delete(:sort) if merged.key?(:sort) && (merged[:sort].nil? || merged[:sort].to_s.empty?)
          if defined?(@_admin_list) && @_admin_list && merged[:sort] && merged[:sort].to_s == @_admin_list.default_sort
            merged.delete(:sort)
          end
          merged.delete(:q) if merged.key?(:q) && (merged[:q].nil? || merged[:q].to_s.empty?)
          merged
        end

        ##
        # Renders an accessible `<th scope="col" aria-sort="...">` header cell for a list column.
        #
        # @param [Array<Symbol>] route_args
        #   Arguments for `url(...)` pointing at the index route (e.g. `[:posts, :index]`).
        # @param [String, Symbol] column
        #   Column name.
        # @param [String] label
        #   Human-readable header label.
        # @param [Result, nil] list
        #   List result (defaults to the current `@_admin_list`).
        # @return [Padrino::SafeBuffer] The rendered `<th>` HTML element.
        #
        def admin_list_sort_header(route_args, column, label, list = @_admin_list)
          escaped_label = CGI.escapeHTML(label.to_s)
          return %(<th scope="col">#{escaped_label}</th>).html_safe unless list&.sortable?(column)

          aria = list.aria_sort(column)
          next_sort = list.next_sort_for(column)
          href = url(*route_args, admin_list_params(sort: next_sort, page: nil))
          icon_id = case aria
                    when 'ascending' then 'bi-arrow-up-short'
                    when 'descending' then 'bi-arrow-down-short'
                    else 'bi-arrow-down-up'
                    end
          icon_class = aria == 'none' ? 'bi admin-sort-icon admin-sort-icon-idle' : 'bi admin-sort-icon'

          [
            %(<th scope="col" aria-sort="#{aria}">),
            %(<a href="#{CGI.escapeHTML(href)}" class="admin-sort-link d-inline-flex align-items-center gap-1">),
            %(<span>#{escaped_label}</span>),
            %(<svg class="#{icon_class}" width="14" height="14" fill="currentColor" aria-hidden="true" focusable="false">),
            %(<use href="##{icon_id}"></use></svg></a></th>)
          ].join.html_safe
        end

        ##
        # Renders the summary text and accessible pagination navigation for a list result.
        #
        # @param [Array<Symbol>] route_args
        #   Arguments for `url(...)` pointing at the index route (e.g. `[:posts, :index]`).
        # @param [Result, nil] list
        #   List result (defaults to the current `@_admin_list`).
        # @return [Padrino::SafeBuffer] The rendered pagination bar HTML (empty when no records).
        #
        def admin_list_pagination(route_args, list = @_admin_list)
          return ''.html_safe unless list&.records&.any?

          total_label = list.capped? ? "#{number_with_delimiter(COUNT_CAP)}+" : number_with_delimiter(list.total_count)
          summary = pat(:showing, from: number_with_delimiter(list.offset_from), to: number_with_delimiter(list.offset_to), total: total_label, default: "Showing %{from}\u2013%{to} of %{total}")

          nav_html = if list.has_prev? || list.has_next?
                       admin_list_pagination_nav(route_args, list)
                     else
                       ''
                     end

          [
            '<div class="admin-pagination d-flex flex-wrap align-items-center justify-content-between gap-2 px-3 py-2 border-top">',
            %(<p class="mb-0 small text-body-secondary">#{CGI.escapeHTML(summary)}</p>),
            nav_html,
            '</div>'
          ].join.html_safe
        end

        private

        def admin_list_get_params
          return {} unless respond_to?(:request) && request.respond_to?(:GET)

          request.GET || {}
        rescue StandardError
          {}
        end

        def admin_list_clean_string(raw)
          return nil unless raw.is_a?(String)

          str = if raw.encoding == Encoding::UTF_8
                  raw.valid_encoding? ? raw.dup : raw.scrub('')
                else
                  raw.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: '')
                end
          str = str.delete("\0").strip
          str.empty? ? nil : str
        end

        def admin_list_clean_query(raw)
          str = admin_list_clean_string(raw)
          return nil unless str

          str[0, MAX_QUERY_LENGTH].rstrip
        end

        def admin_list_parse_page(raw)
          str = admin_list_clean_string(raw)
          return 1 unless str && PAGE_DIGITS.match?(str)

          num = str.to_i
          num < 1 ? 1 : num
        end

        def admin_list_parse_sort(raw, allowed_sort, default_col)
          str = admin_list_clean_string(raw)
          if str
            dir = str.start_with?('-') ? :desc : :asc
            col_name = str.start_with?('-') ? str[1..] : str
            matched = allowed_sort.find { |c| c == col_name }
            return [matched, dir, true] if matched
          end
          [default_col, default_col ? :desc : nil, false]
        end

        def admin_list_scope_ordered?(orm, scope)
          case orm
          when :activerecord
            scope.order_values.any?
          when :sequel
            order = scope.opts[:order]
            !order.nil? && !order.empty?
          when :mongoid
            sort_opts = scope.respond_to?(:options) ? scope.options[:sort] : nil
            sort_opts.is_a?(Hash) && !sort_opts.empty?
          else
            false
          end
        end

        def admin_list_detect_orm(scope)
          if defined?(ActiveRecord::Relation) && scope.is_a?(ActiveRecord::Relation)
            [:activerecord, scope]
          elsif defined?(ActiveRecord::Base) && scope.is_a?(Class) && scope < ActiveRecord::Base
            [:activerecord, scope.all]
          elsif defined?(Sequel::Dataset) && scope.is_a?(Sequel::Dataset)
            [:sequel, scope]
          elsif defined?(Sequel::Model) && scope.is_a?(Class) && scope < Sequel::Model
            [:sequel, scope.dataset]
          elsif defined?(Mongoid::Criteria) && scope.is_a?(Mongoid::Criteria)
            [:mongoid, scope]
          elsif defined?(Mongoid::Document) && scope.is_a?(Class) && scope.ancestors.include?(Mongoid::Document)
            [:mongoid, scope.all]
          else
            raise ArgumentError, "Unsupported scope for admin_list: #{scope.class}"
          end
        end

        def admin_list_model_metadata(orm, scope)
          case orm
          when :activerecord
            model = scope.klass
            [model.column_names.map(&:to_s), Array(model.primary_key).compact.map(&:to_s)]
          when :sequel
            model = scope.respond_to?(:model) ? scope.model : nil
            cols = (model ? model.columns : scope.columns).map(&:to_s)
            pk = model ? Array(model.primary_key).compact.map(&:to_s) : ['id']
            [cols, pk]
          when :mongoid
            model = scope.klass
            [model.fields.keys.map(&:to_s), ['_id']]
          end
        end

        def admin_list_allowlist(requested, real_cols)
          return [] if requested.nil?

          Array(requested).map(&:to_s).select { |col| real_cols.include?(col) }.uniq
        end

        def admin_list_apply_search(orm, scope, search_cols, query)
          case orm
          when :activerecord
            model = scope.klass
            # Quoted here, or the column's own type (serialize, normalizes) would convert the pattern.
            pattern = Arel::Nodes.build_quoted("%#{model.sanitize_sql_like(query, AR_LIKE_ESCAPE)}%")
            table = model.arel_table
            predicates = search_cols.map { |col| table[col].matches(pattern, AR_LIKE_ESCAPE) }
            scope.where(predicates.reduce(:or))
          when :sequel
            pattern = "%#{scope.escape_like(query)}%"
            exprs = search_cols.map { |col| Sequel.ilike(col.to_sym, pattern) }
            scope.where(Sequel.|(*exprs))
          when :mongoid
            regex = ::Regexp.new(::Regexp.escape(query), ::Regexp::IGNORECASE)
            scope.any_of(search_cols.map { |col| { col => regex } })
          end
        end

        # Tells a search the database can't do from a list that doesn't work at all.
        def admin_list_works_unsearched?(orm, scope, sort_col, sort_dir, primary_keys, keep_scope_order, per_page)
          ordered = admin_list_apply_order(orm, scope, sort_col, sort_dir, primary_keys, keep_scope_order)
          admin_list_execute_page(orm, scope, ordered, 1, per_page)
          true
        rescue StandardError
          false
        end

        # An error of the database's, not one in the app's own code.
        def admin_list_database_error?(orm, error)
          case orm
          when :activerecord then error.is_a?(ActiveRecord::StatementInvalid)
          when :sequel then error.is_a?(Sequel::DatabaseError)
          when :mongoid then defined?(Mongo::Error) && error.is_a?(Mongo::Error)
          end
        end

        def admin_list_order_pairs(sort_col, sort_dir, primary_keys)
          dir = sort_dir || :desc
          pairs = []
          pairs << [sort_col, dir] if sort_col
          primary_keys.each do |key|
            pairs << [key, dir] unless pairs.any? { |c, _| c == key }
          end
          pairs
        end

        def admin_list_apply_order(orm, scope, sort_col, sort_dir, primary_keys, keep_scope_order)
          return admin_list_append_pk_order(orm, scope, primary_keys) if keep_scope_order

          pairs = admin_list_order_pairs(sort_col, sort_dir, primary_keys)
          return scope if pairs.empty?

          case orm
          when :activerecord
            # Active Record refuses a name like "título" in a string, but takes any column of the table.
            scope.reorder(*pairs.map { |col, dir| scope.klass.arel_table[col].public_send(dir) })
          when :sequel
            exprs = pairs.map { |col, dir| dir == :desc ? Sequel.desc(col.to_sym) : Sequel.asc(col.to_sym) }
            scope.order(*exprs)
          when :mongoid
            order_hash = pairs.each_with_object({}) do |(col, dir), h|
              key = col == 'id' ? '_id' : col
              h[key] ||= dir
            end
            if scope.respond_to?(:reorder)
              scope.reorder(order_hash)
            elsif scope.respond_to?(:options)
              cloned = scope.clone
              cloned.options.delete(:sort)
              cloned.order_by(order_hash)
            else
              scope.order_by(order_hash)
            end
          end
        end

        def admin_list_append_pk_order(orm, scope, primary_keys)
          return scope if primary_keys.empty?

          case orm
          when :activerecord
            scope.order(*primary_keys.map { |key| scope.klass.arel_table[key].asc })
          when :sequel
            exprs = primary_keys.map { |key| Sequel.asc(key.to_sym) }
            scope.order_append(*exprs)
          when :mongoid
            existing = scope.respond_to?(:options) && scope.options[:sort].is_a?(Hash) ? scope.options[:sort].keys.map(&:to_s) : []
            tie_hash = primary_keys.reject { |key| existing.include?(key) }.each_with_object({}) { |key, h| h[key] = :asc }
            tie_hash.empty? ? scope : scope.order_by(tie_hash)
          end
        end

        def admin_list_fetch(orm, ordered, offset, limit)
          case orm
          when :activerecord
            ordered.offset(offset).limit(limit).to_a
          when :sequel
            ordered.limit(limit, offset).all
          when :mongoid
            ordered.skip(offset).limit(limit).to_a
          end
        end

        def admin_list_bounded_count(orm, filtered)
          cap_limit = COUNT_CAP + 1
          raw_count = case orm
                      when :activerecord
                        filtered.except(:order, :limit, :offset).limit(cap_limit).count(:all)
                      when :sequel
                        filtered.unordered.limit(cap_limit).count
                      when :mongoid
                        if filtered.respond_to?(:collection) && filtered.collection.respond_to?(:count_documents)
                          filtered.collection.count_documents(filtered.selector, limit: cap_limit)
                        else
                          filtered.limit(cap_limit).count
                        end
                      end
          capped = raw_count > COUNT_CAP
          [capped ? COUNT_CAP : raw_count, capped]
        end

        def admin_list_execute_page(orm, filtered, ordered, requested_page, per_page)
          rows = if requested_page > MAX_PAGE
                   []
                 else
                   admin_list_fetch(orm, ordered, (requested_page - 1) * per_page, per_page + 1)
                 end

          if rows.empty? && requested_page > 1
            total_count, capped = admin_list_bounded_count(orm, filtered)
            return [1, [], false, 0, false] if total_count <= 0

            target_page = capped ? 1 : (total_count - 1) / per_page + 1
            rows = admin_list_fetch(orm, ordered, (target_page - 1) * per_page, per_page + 1)
            return [target_page, rows.first(per_page), rows.size > per_page, total_count, capped]
          end

          has_next = rows.size > per_page
          records = rows.first(per_page)
          if requested_page == 1 && !has_next
            [1, records, false, records.size, false]
          else
            total_count, capped = admin_list_bounded_count(orm, filtered)
            [requested_page, records, has_next, total_count, capped]
          end
        end

        def admin_list_pagination_nav(route_args, list)
          items = []

          if list.has_prev?
            prev_href = url(*route_args, admin_list_params(page: list.page - 1))
            items << %(<li class="page-item"><a class="page-link" href="#{CGI.escapeHTML(prev_href)}" rel="prev">#{CGI.escapeHTML(pat(:previous))}</a></li>)
          else
            items << %(<li class="page-item disabled"><span class="page-link" aria-disabled="true">#{CGI.escapeHTML(pat(:previous))}</span></li>)
          end

          mobile_label = list.capped? ? pat(:page_num, page: list.page, default: 'Page %{page}') : pat(:page_of, page: list.page, total: list.total_pages, default: 'Page %{page} / %{total}')
          items << %(<li class="page-item disabled d-sm-none"><span class="page-link">#{CGI.escapeHTML(mobile_label)}</span></li>)

          if list.capped?
            items << %(<li class="page-item active d-none d-sm-block"><span class="page-link" aria-current="page">#{list.page}</span></li>)
          else
            admin_list_page_window(list.page, list.total_pages).each do |entry|
              if entry == :gap
                items << %(<li class="page-item disabled d-none d-sm-block"><span class="page-link">&hellip;</span></li>)
              elsif entry == list.page
                items << %(<li class="page-item active d-none d-sm-block"><span class="page-link" aria-current="page">#{entry}</span></li>)
              else
                href = url(*route_args, admin_list_params(page: entry))
                items << %(<li class="page-item d-none d-sm-block"><a class="page-link" href="#{CGI.escapeHTML(href)}">#{entry}</a></li>)
              end
            end
          end

          if list.has_next?
            next_href = url(*route_args, admin_list_params(page: list.page + 1))
            items << %(<li class="page-item"><a class="page-link" href="#{CGI.escapeHTML(next_href)}" rel="next">#{CGI.escapeHTML(pat(:next))}</a></li>)
          else
            items << %(<li class="page-item disabled"><span class="page-link" aria-disabled="true">#{CGI.escapeHTML(pat(:next))}</span></li>)
          end

          %(<nav aria-label="#{CGI.escapeHTML(pat(:pagination))}">) +
            %(<ul class="pagination pagination-sm mb-0">#{items.join}</ul></nav>)
        end

        def admin_list_page_window(current, total)
          return (1..total).to_a if total <= 7

          pages = [1, total, current - 1, current, current + 1].select { |p| p >= 1 && p <= total }.uniq.sort
          result = []
          pages.each_with_index do |num, idx|
            result << :gap if idx.positive? && num - pages[idx - 1] > 1
            result << num
          end
          result
        end
      end
    end
  end
end
