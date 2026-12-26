module Padrino
  module Admin
    module Helpers
      ##
      # Helpers for the form that narrows a list of a new admin, and for the labels of the filters in use.
      #
      module FilterHelpers
        ##
        # Returns the +[label, value]+ pairs of a filter's menu, or nil for a link to a table with more
        # than {LinkHelpers::MENU_LIMIT} records or whose names the account may not see.
        #
        # @param [Padrino::Admin::List::Filter] filter
        # @return [Array<Array<String>>, nil]
        #
        def admin_filter_options(filter)
          options =
            case filter.kind
            when :link then admin_link_options(filter.target)&.sort_by { |label, _| label.downcase }
            else admin_choices(filter.model, filter.column)
            end
          return unless options

          options << [pat(:not_set), List::NOT_SET] if filter.nullable
          # A value that isn't in the menu stays selected, so applying another filter keeps it.
          options << [admin_filter_value(filter), filter.text] if filter.applied? && options.none? { |_, value| value == filter.text }
          options
        end

        ##
        # Says what narrows a list: the search and each filter in use, with the parameters of the list without it. The state
        # alone isn't there when {ListHelpers#admin_list_states} shows it as the current link. The order is there too, for a
        # phone, which may not show the column.
        #
        # @param [Symbol] model
        #   The model name for the translation of the columns.
        # @param [Padrino::Admin::List] list
        # @return [Array<Hash>]
        #   each with its +:text+, the +:params+ without it, and whether it is there +:on_phones+ only.
        #
        def admin_list_chips(model, list)
          filters = list.applied_filters
          applied = filters.to_h { |filter| [filter.column, filter.text] }
          search = list.query if list.searchable?
          filters = [] if !search && filters == [list.state] && list.state_counts&.key?(list.state.text)
          chips = filters.map do |filter|
            { text: "#{admin_column_name(model, filter.column)}: #{admin_filter_value(filter)}", params: admin_list_params(page: nil, filter: applied.reject { |column, _| column == filter.column }) }
          end
          chips.unshift(text: "\u201C#{admin_short_text(search)}\u201D", params: admin_list_params(page: nil, q: nil)) if search
          order = admin_list_sort_options(model, list).rassoc(list.sort) if list.records.any?
          chips << { text: order.first, params: admin_list_params(page: nil, sort: nil), on_phones: true } if order
          chips
        end

        ##
        # Returns a hidden field for each of +params+, those of {ListHelpers#admin_list_params} or others that a form
        # should keep.
        #
        # @param [Hash] params
        # @return [Padrino::SafeBuffer]
        #
        def admin_hidden_fields(params)
          fields = params.flat_map do |name, value|
            case value
            when Hash then value.map { |key, inner| ["#{name}[#{key}]", inner] }
            when Array then value.map { |inner| ["#{name}[]", inner] }
            else [[name, value]]
            end
          end
          fields.map { |name, value| hidden_field_tag(name, value: value) }.join.html_safe
        end

        private

        # The +[label, value]+ pairs of the values of an enum, or of a yes/no column.
        def admin_choices(model, column)
          info = admin_info(model)
          return info.enum_values(column).keys.map { |name| [admin_enum_word(model, column, name), name] } if info.enum?(column)

          [[pat(:value_yes), 'true'], [pat(:value_no), 'false']]
        end

        # The value of a filter in use as people know it: the name of the linked record or of the enum value.
        def admin_filter_value(filter)
          return pat(:not_set) if filter.text == List::NOT_SET
          return admin_short_text(filter.text) if filter.value.nil?

          case filter.kind
          when :enum then admin_enum_word(filter.model, filter.column, filter.text)
          when :boolean then pat(filter.value ? :value_yes : :value_no)
          when :link then admin_link_name(filter.target, filter.value)
          end
        end
      end
    end
  end
end
