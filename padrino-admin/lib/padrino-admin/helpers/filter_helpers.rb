module Padrino
  module Admin
    module Helpers
      ##
      # Helpers for the form that narrows a list of a new admin, and for the labels of the filters in use.
      #
      module FilterHelpers
        ##
        # Returns the +[label, value]+ pairs of a filter's menu, or nil for a link to a table with more
        # than {LinkHelpers::MENU_LIMIT} records.
        #
        # @param [Padrino::Admin::List::Filter] filter
        # @return [Array<Array<String>>, nil]
        #
        def admin_filter_options(filter)
          options =
            case filter.kind
            when :enum then filter.names.map { |name| [Padrino::Inflections.humanize(name), name] }
            when :boolean then [[pat(:value_yes), 'true'], [pat(:value_no), 'false']]
            when :link then admin_link_options(filter.target)&.sort_by { |label, _| label.downcase }
            end
          return unless options

          options << [pat(:not_set), List::NOT_SET] if filter.nullable
          # A value that isn't in the menu stays selected, so applying another filter keeps it.
          options << [admin_filter_value(filter), filter.text] if filter.applied? && options.none? { |_, value| value == filter.text }
          options
        end

        ##
        # Says what narrows a list: the search and each filter in use, with the parameters of the list without it.
        #
        # @param [Symbol] model
        #   The model name for the translation of the columns.
        # @param [Padrino::Admin::List] list
        # @return [Array<Array(String, Hash)>]
        #
        # @example
        #   admin_list_chips(:order, @list)
        #   # => [["\"gift\"", { filter: { "status" => "paid" } }], ["Status: Paid", { q: "gift" }]]
        #
        def admin_list_chips(model, list)
          applied = list.applied_filters.to_h { |filter| [filter.column, filter.text] }
          chips = list.applied_filters.map do |filter|
            ["#{admin_column_name(model, filter.column)}: #{admin_filter_value(filter)}", admin_list_params(page: nil, filter: applied.reject { |column, _| column == filter.column })]
          end
          chips.unshift(["\u201C#{admin_short_text(list.query)}\u201D", admin_list_params(page: nil, q: nil)]) if list.query && list.searchable?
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

        # The value of a filter in use as people know it: the name of the linked record or of the enum value.
        def admin_filter_value(filter)
          return pat(:not_set) if filter.text == List::NOT_SET
          return admin_short_text(filter.text) if filter.value.nil?

          case filter.kind
          when :enum then Padrino::Inflections.humanize(filter.text)
          when :boolean then pat(filter.value ? :value_yes : :value_no)
          when :link then admin_link_name(filter.target, filter.value)
          end
        end
      end
    end
  end
end
