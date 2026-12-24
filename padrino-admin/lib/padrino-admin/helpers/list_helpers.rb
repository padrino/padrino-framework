module Padrino
  module Admin
    module Helpers
      ##
      # Helpers for the lists of a new admin: they load one, link to it with its page, order, search and filters, and
      # write the cells and the page numbers of its table.
      #
      module ListHelpers
        # The classes that hide a list's columns from screens too small for them, the column that matters most first: the
        # narrowest phones have two columns, others three and a tablet five.
        # @api private
        COLUMN_CLASSES = [nil, nil, 'admin-third', 'd-none d-sm-table-cell', 'd-none d-sm-table-cell'].freeze
        # @api private
        WIDE_COLUMN_CLASS = 'd-none d-xl-table-cell'.freeze

        ##
        # Loads the page of a list that the address asks for, with `page`, `sort`, `q` and `filter[column]`.
        #
        # @param [Object] scope
        #   An Active Record relation or class, a Sequel dataset or class, or a Mongoid criteria or class: the records
        #   of one table, filtered or ordered, without joins, groups, a limit or their own selected columns.
        # @param [Array<String, Symbol>, nil] sort
        #   The columns the list may be sorted by.
        # @param [Array<String, Symbol>, nil] search
        #   The columns with text that the search looks in.
        # @param [Array<String, Symbol>, nil] filter
        #   The enum, boolean and link columns the list may be narrowed by, as in `filter[status]=paid`.
        # @param [Integer] per_page
        #   How many records a page has.
        # @return [Padrino::Admin::List]
        #
        def admin_list(scope, sort: nil, search: nil, filter: nil, per_page: List::PER_PAGE)
          records = Records.of(scope)
          state = settings.admin_page_for(records.model)&.fetch(:detail)
          @_admin_list = List.new(records, request.GET, sort: sort, search: search, filter: filter, state: state, per_page: per_page)
        end

        ##
        # Returns the parameters that lead back to the list as it is now, with those of +changes+.
        #
        # @param [Hash] changes
        #   Other parameters for the address, such as <tt>id: order.id</tt>, or new ones of the list, such as
        #   <tt>page: 2</tt>. One that is nil is left out.
        # @return [Hash]
        #
        # @example
        #   url(:orders, :edit, admin_list_params(id: order.id)) # => "/admin/orders/edit/5?page=2&q=gift"
        #
        def admin_list_params(changes = {})
          return @_admin_list.params(changes) if admin_listed

          List.compact(List.clean(request.GET).merge(changes))
        end

        ##
        # Returns the address of the list at the row of +record+.
        #
        # @param [Symbol] route
        #   The controller of the list.
        # @param [Object] record
        # @return [String]
        #
        def admin_list_url(route, record)
          url(route, :index, admin_list_params(fragment: Rack::Utils.escape_path("row-#{admin_record_key(record)}")))
        end

        ##
        # Returns the links above a list to the records in each state, with their counts: "All 340", "Pending 83". Past
        # {Records::COUNT_CAP} records the states have none: "All 10,000+", "Pending". There are no links unless the
        # +detail+ of {Pages#admin_page} is an enum with few values that the list has a filter for.
        #
        # @param [Padrino::Admin::List] list
        # @return [Array<Hash>]
        #   each with its +:name+, its +:count+ as text or nil, the +:params+ of the list it leads to, and whether it is
        #   the +:current+ one.
        #
        def admin_list_states(list)
          counts = list.state_counts
          return [] unless counts

          state = list.state
          filters = list.applied_filters.to_h { |filter| [filter.column, filter.text] }
          choices = [[pat(:all), nil], *admin_choices(state.kind, state.names)]
          choices << [pat(:not_set), List::NOT_SET] if state.text == List::NOT_SET || (state.nullable && !counts[List::NOT_SET]&.zero?)
          choices.map do |name, text|
            { name: name, count: (admin_count(Records.cap(counts[text])) if counts[text]), current: state.text == text,
              params: admin_list_params(page: nil, filter: filters.merge(state.column => text).compact) }
          end
        end

        ##
        # Returns the header of a list's column, with a link that sorts by it when the list allows that.
        #
        # @param [Symbol] route
        #   The controller of the list.
        # @param [Symbol, String] column
        # @param [String] label
        # @param [Array<Symbol, String>] columns
        #   All those of the list.
        # @return [Padrino::SafeBuffer]
        #
        def admin_list_sort_header(route, column, label, columns)
          options = { scope: 'col', class: admin_list_cell_class(column, columns) }
          return content_tag(:th, label, options) unless @_admin_list.sortable?(column)

          link = link_to(label, url(route, :index, admin_list_params(sort: @_admin_list.next_sort(column), page: nil)))
          order = { asc: 'ascending', desc: 'descending' }.fetch(@_admin_list.direction(column), 'none')
          content_tag(:th, link, options.merge('aria-sort' => order))
        end

        ##
        # Returns the cell of a list for +column+ of +record+: the first one is the header of the row and links to the
        # record, and amounts are on the right. Small screens show only a few columns, with the state of the record among
        # them; on a phone the others are in a line under the name.
        #
        # @param [Object] record
        # @param [Symbol, String] column
        # @param [Array<Symbol, String>] columns
        #   All those of the list.
        # @param [String, nil] link
        #   The address of the record's page.
        # @return [Padrino::SafeBuffer]
        #
        def admin_list_cell(record, column, columns, link: nil)
          return content_tag(:td, admin_value(record, column), class: admin_list_cell_class(column, columns)) unless column == columns.first

          name = link_to(admin_record_label(record, column, limit: 120), link, dir: 'auto')
          content_tag(:th, name + admin_list_more(record, columns), scope: 'row')
        end

        ##
        # Returns the check box that selects the row of +record+, and {#admin_list_jump}. It is ticked for a record that
        # {ChangeHelpers#admin_change} just couldn't change.
        #
        # @param [Object] record
        # @param [String] name
        #   What the list calls the record.
        # @return [Padrino::SafeBuffer]
        #
        def admin_list_check_box(record, name)
          key = admin_record_key(record).to_s
          check_box_tag('ids[]', value: key, form: 'bulk', class: 'form-check-input', autocomplete: 'off', checked: Array(flash[:unchanged]).include?(key),
                                 'aria-label' => "#{pat(:select)} #{name}") + admin_list_jump
        end

        ##
        # Returns the link that takes the keyboard from a ticked box to what can be done with the selected rows. The style
        # sheet shows it only there, once it has the focus.
        #
        # @return [Padrino::SafeBuffer]
        #
        def admin_list_jump
          @_admin_list_jump ||= begin
            action = admin_change_fields(@_admin_list).any? ? 'change' : 'delete'
            link_to(pat("#{action}_selected"), "##{action}-selected", class: 'btn btn-sm btn-primary visually-hidden-focusable')
          end
        end

        ##
        # Whether the rows of the list can be selected: the account may delete or change them.
        #
        # @param [Symbol] route
        #   The controller of the list.
        # @param [Padrino::Admin::List] list
        # @return [Boolean]
        #
        def admin_list_selectable?(route, list)
          admin_list_delete?(route) || admin_change_fields(list).any?
        end

        ##
        # Whether the account may delete the selected rows.
        #
        # @param [Symbol] route
        #   The controller of the list.
        # @return [Boolean]
        #
        def admin_list_delete?(route)
          %i[delete destroy_many].all? { |action| admin_link_allowed?(url(route, action)) }
        end

        ##
        # Returns the +[label, value]+ pairs of a menu that sorts the list, for screens too small for all its headers.
        #
        # @param [Symbol] model
        #   The model name for the translation of the columns.
        # @param [Padrino::Admin::List] list
        # @return [Array<Array<String>>]
        #
        def admin_list_sort_options(model, list)
          options = list.sortable_columns.flat_map do |column|
            name = admin_column_name(model, column)
            kind = admin_list_sort_kind(column)
            if kind
              [[pat("sort_#{kind}_up", column: name), column], [pat("sort_#{kind}_down", column: name), "-#{column}"]]
            else # an enum or a link, which few sort by
              { column => "\u2191", "-#{column}" => "\u2193" }.map { |value, arrow| ["#{name} #{arrow}", value] if value == list.sort }.compact
            end
          end
          [[pat(:sort_default), '']] + options
        end

        ##
        # Returns the bar under a list that says which of its records this page has and links to the other pages.
        #
        # @param [Symbol] route
        #   The controller of the list.
        # @param [Padrino::Admin::List] list
        # @return [Padrino::SafeBuffer]
        #
        def admin_list_pagination(route, list)
          summary = pat(:showing, from: number_with_delimiter(list.first_number), to: number_with_delimiter(list.last_number),
                                  total: admin_count([list.total_count, list.capped?]))
          bar = content_tag(:span, summary, class: 'text-body-secondary')
          bar += admin_list_page_links(route, list) if list.page > 1 || list.next?
          content_tag(:div, bar, class: 'card-footer d-flex flex-wrap align-items-center justify-content-between gap-2')
        end

        private

        # The list that this page shows, if it shows one.
        def admin_listed
          defined?(@_admin_list) && @_admin_list
        end

        # The first record of the list that has a value in +column+.
        def admin_list_sample(column)
          (@_admin_list_samples ||= {}).fetch(column.to_s) do |name|
            @_admin_list_samples[name] = admin_listed && admin_listed.records.find { |record| !record.public_send(name).nil? }
          end
        end

        # Whether +column+ holds texts, numbers or dates, or nil for an enum, a link or a list without a value in it.
        def admin_list_sort_kind(column)
          record = admin_list_sample(column)
          return if !record || admin_info(record.class).kind(column)

          case record.public_send(column)
          when Numeric then 'number'
          when Date, Time then 'date'
          when String then 'text'
          end
        end

        def admin_list_cell_class(column, columns)
          amounts = admin_list_sort_kind(column) == 'number' && !admin_plain_number?(admin_list_sample(column).class, column)
          classes = [('text-end' if amounts), admin_list_column_classes(columns)[column]].compact
          classes.join(' ') unless classes.empty?
        end

        # The class of each column that some screens don't show. The name comes first, then the state, then the others.
        def admin_list_column_classes(columns)
          (@_admin_list_column_classes ||= {})[columns] ||= begin
            state = columns.find { |column| column.to_s == admin_listed.state&.column } if admin_listed
            [columns.first, state, *columns].compact.uniq.each_with_index.to_h { |column, index| [column, COLUMN_CLASSES.fetch(index, WIDE_COLUMN_CLASS)] }.compact
          end
        end

        # The values of +record+ that a phone has no column for, in the order of the columns, without those that are blank.
        def admin_list_more(record, columns)
          classes = admin_list_column_classes(columns)
          words = (columns & classes.keys).to_h { |column| [column, admin_value_words(record, column)] }.compact
          return ''.html_safe if words.empty?

          third = words.delete(classes.key(COLUMN_CLASSES[2]))
          others = words.values.join("\u00A0\u00B7 ")
          third = "<span>#{third}#{"\u00A0\u00B7 " unless others.empty?}</span>" if third
          content_tag(:div, "#{third}#{others}".html_safe, class: 'admin-more d-sm-none')
        end

        def admin_list_page_links(route, list)
          items = [admin_list_step(pat(:previous), route, (list.page - 1 if list.page > 1), 'prev')]
          place = list.capped? ? pat(:page_num, page: list.page) : pat(:page_of, page: list.page, total: list.total_pages)
          items << content_tag(:li, content_tag(:span, place, class: 'page-link'), class: 'page-item disabled d-sm-none')
          items += admin_list_page_numbers(list).map do |number|
            if number.nil?
              content_tag(:li, content_tag(:span, "\u2026", class: 'page-link'), class: 'page-item disabled d-none d-sm-block')
            elsif number == list.page
              content_tag(:li, content_tag(:span, number.to_s, class: 'page-link', 'aria-current' => 'page'), class: 'page-item active d-none d-sm-block')
            else
              content_tag(:li, link_to(number.to_s, url(route, :index, admin_list_params(page: number)), class: 'page-link'), class: 'page-item d-none d-sm-block')
            end
          end
          items << admin_list_step(pat(:next), route, (list.page + 1 if list.next?), 'next')
          content_tag(:nav, content_tag(:ul, items.join.html_safe, class: 'pagination pagination-sm mb-0'), 'aria-label' => pat(:pagination))
        end

        # The link to the page before or after this one, or its name without a link when there is none.
        def admin_list_step(label, route, page, rel)
          return content_tag(:li, content_tag(:span, label, class: 'page-link', 'aria-disabled' => 'true'), class: 'page-item disabled') unless page

          content_tag(:li, link_to(label, url(route, :index, admin_list_params(page: page)), class: 'page-link', rel: rel), class: 'page-item')
        end

        # The first and the last page and those around this one, with nil for the ones left out between them. Only this
        # one when nobody knows how many there are.
        def admin_list_page_numbers(list)
          return [list.page] if list.capped?
          return (1..list.total_pages).to_a if list.total_pages <= 7

          pages = [1, list.page - 1, list.page, list.page + 1, list.total_pages].uniq.select { |number| number.between?(1, list.total_pages) }
          pages.each_cons(2).flat_map { |before, number| number - before > 1 ? [nil, number] : [number] }.unshift(1)
        end
      end
    end
  end
end
