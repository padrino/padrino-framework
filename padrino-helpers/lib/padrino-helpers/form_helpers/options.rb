module Padrino
  module Helpers
    module FormHelpers
      ##
      # Helpers to generate options list for select tag.
      #
      module Options
        def extract_option_tags!(options)
          digit = TagHelpers.boolean_digit(options[:value])
          state = extract_option_state!(options)
          grouped = options.delete(:grouped_options)
          items = grouped || extract_option_items!(options)
          # An app's own options_for_select can take finished markup.
          if digit && items.is_a?(Enumerable)
            items = items.to_a unless items.is_a?(Hash)
            choices = grouped ? items.flat_map { |item| split_option_group(item)[1] } : items
            state[:selected] += [digit] unless option_selected_in?(choices, state[:selected])
          end
          option_tags = grouped ? grouped_options_for_select(items, state) : options_for_select(items, state)

          if (prompt = options.delete(:include_blank))
            option_tags.unshift(blank_option(prompt))
          end
          option_tags
        end

        private

        ##
        # Returns the blank option serving as a prompt if passed.
        #
        def blank_option(prompt)
          case prompt
          when nil, false
            nil
          when String
            content_tag(:option, prompt, value: '')
          when Array
            value = prompt.last.is_a?(Hash) ? nil : prompt.last
            content_tag(:option, prompt.first, value: value == false ? 'false' : value)
          else
            content_tag(:option, '', value: '')
          end
        end

        ##
        # Returns whether the option should be selected or not.
        #
        # @example
        #   option_is_selected?('red', 'Red', ['red', 'blue'])   => true
        #   option_is_selected?('red', 'Red', ['green', 'blue']) => false
        #
        def option_is_selected?(value, caption, selected_values)
          check_value = value || caption
          check_text = TagHelpers.value_to_s(check_value)

          Array(selected_values).any? { |selected| check_text == TagHelpers.value_to_s(selected) || TagHelpers.decimal_equal?(selected, check_value) }
        end

        def option_selected_in?(option_items, selected_values)
          option_items.any? do |caption, value, attributes|
            # An app's own options_for_select can take something else in the third place.
            attributes = option_tag_attributes(caption, value, attributes.is_a?(Hash) ? attributes : nil)
            attributes[:selected] || option_is_selected?(attributes[:value], caption, selected_values)
          end
        end

        def option_tag_attributes(caption, value, attributes)
          # An attribute that is false isn't written, and the browser would send the caption.
          { value: value == false ? 'false' : value || caption }.merge(attributes || {})
        end

        ##
        # Returns the options tags for a select based on the given option items.
        #
        def options_for_select(option_items, state = {})
          return [] if option_items.none?

          option_items.map do |caption, value, attributes|
            html_attributes = option_tag_attributes(caption, value, attributes)
            html_attributes[:selected] ||= option_is_selected?(html_attributes[:value], caption, state[:selected])
            html_attributes[:disabled] ||= option_is_selected?(html_attributes[:value], caption, state[:disabled])
            # A Hash is no value to send: without one, the browser sends the text of ['Red', { class: 'red' }].
            html_attributes.delete(:value) if html_attributes[:value].is_a?(Hash)
            html_attributes.delete('value') if html_attributes['value'].is_a?(Hash)
            content_tag(:option, caption, html_attributes)
          end
        end

        ##
        # Returns the optgroups with options tags for a select based on the given :grouped_options items.
        #
        def grouped_options_for_select(collection, state = {})
          collection.map do |item|
            caption, option_items, attributes = split_option_group(item)
            content_tag(:optgroup, options_for_select(option_items, state), { label: caption }.merge(attributes))
          end
        end

        ##
        # Returns the caption, the option items and the attributes of an optgroup.
        #
        def split_option_group(item)
          caption, *item = item
          attributes = item.last.is_a?(Hash) ? item.pop : {}
          option_items = item.flatten(1)
          attributes = option_items.pop if option_items.last.is_a?(Hash)
          [caption, option_items, attributes]
        end

        def extract_option_state!(options)
          {
            selected: TagHelpers.wrap_values(options.delete(:value)) | TagHelpers.wrap_values(options.delete(:selected)) | TagHelpers.wrap_values(options.delete(:selected_options)),
            disabled: TagHelpers.wrap_values(options.delete(:disabled_options))
          }
        end

        def extract_option_items!(options)
          if options[:collection]
            fields = options.delete(:fields)
            collection = options.delete(:collection)
            collection.map { |item| [item.send(fields.first), item.send(fields.last)] }
          else
            options.delete(:options) || []
          end
        end
      end
    end
  end
end
