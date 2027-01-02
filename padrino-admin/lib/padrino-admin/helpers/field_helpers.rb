require 'json'

module Padrino
  module Admin
    module Helpers
      ##
      # Helpers for the fields of the forms of a new admin: their labels, menus and errors.
      #
      module FieldHelpers
        # What a form's fields show for a column of the record (see {ModelInfo#value}).
        module FieldValues
          protected

          def field_value(field)
            @admin_info ||= ModelInfo.new(@object.class)
            @admin_info.reader?(field) ? super : @admin_info.value(@object, field)
          end
        end
        private_constant :FieldValues

        # @api private
        def builder_instance(object, options = {})
          super.extend(FieldValues)
        end

        ##
        # Returns the label's text of +column+, which says so when the model always requires a value.
        #
        # @param [Padrino::Helpers::FormBuilder::AbstractFormBuilder] form
        # @param [Symbol] model
        #   The model name for the translation of the attributes.
        # @param [Symbol, String] column
        # @return [Padrino::SafeBuffer]
        #
        def admin_field_caption(form, model, column)
          name = h(admin_column_name(model, column))
          name += h(' ') + content_tag(:span, pat(:required), class: 'fw-normal text-body-secondary') if admin_info(form.object.class).required?(column)
          name
        end

        ##
        # Returns the +options+ of a form's input, with what marks it as wrong when +column+ has errors. Text that the
        # database gave as raw bytes is marked as UTF-8, or the page couldn't hold it beside its other text. The role of the
        # person's own account can't be changed, nor can the key of a saved record and what its model keeps as it was made.
        #
        # @param [Padrino::Helpers::FormBuilder::AbstractFormBuilder] form
        # @param [Symbol, String] column
        # @param [Hash] options
        # @return [Hash]
        #
        def admin_field_options(form, column, options = {})
          # The list of errors takes the focus.
          options = options.reject { |name, _| name == :autofocus } if form.object.errors.any?
          value = admin_info(form.object.class).value(form.object, column)
          text = admin_text_of_bytes(value)
          options = { value: text }.merge(options) unless text.equal?(value)
          options = { disabled: true }.merge(options) if admin_own_role?(form.object, column) || admin_fixed?(form.object, column)
          # After an error a field has what was typed: the record may not have it, or read it in a way of its own.
          info = admin_info(form.object.class)
          sent = @_admin_sent&.dig(form.object, column.to_s) if info.columns.include?(column.to_s) && info.kind(column) != :boolean
          options = { value: admin_safe_text(sent) }.merge(options) if sent.is_a?(String)
          return options if admin_field_errors(form.object, column).empty?

          described_by = [options['aria-describedby'], admin_field_id(form, column, 'error')].compact.join(' ')
          options.merge(class: "#{options[:class]} is-invalid", 'aria-invalid' => 'true', 'aria-describedby' => described_by)
        end

        ##
        # Renders the menu for an enum, a yes/no column, a link to another record or the role of an account. It keeps the
        # value the record has, also one that is no longer a choice, and has a blank one where the model takes that. A link to a
        # table with more than {LinkHelpers::MENU_LIMIT} records gets a box for the key instead, with the name of the
        # record it holds under it, and so does one to records whose names the account may not see, without a name.
        #
        # @param [Padrino::Helpers::FormBuilder::AbstractFormBuilder] form
        # @param [Symbol, String] column
        # @param [Hash] options
        #   Options of the input, such as <tt>autofocus: true</tt>.
        # @return [Padrino::SafeBuffer]
        #
        def admin_field_select(form, column, options = {})
          record = form.object
          info = admin_info(record.class)
          choices, value, blank =
            case info.kind(column)
            when :enum then [admin_choices(record.class, column), admin_enum_name(record, column), pat(:not_set)]
            when :boolean then [admin_choices(record.class, column), info.value(record, column).to_s, pat(:not_set)]
            when :link then [admin_link_options(info.link(column)), info.value(record, column).to_s, true]
            else [access_control.roles.map { |role| [role.to_s, role.to_s] }, info.value(record, column).to_s, false]
            end
          return admin_field_key(form, column, options) unless choices

          # Without a blank, a browser would save the first choice for a record that has none.
          blank = value.empty? unless blank && info.nullable?(column) && !info.required?(column)
          kept = value.empty? || choices.any? { |_, choice| choice == value } ? [] : [[admin_field_kept(record.class, column, value), value]]
          form.select(column, admin_field_options(form, column, { options: choices + kept, value: value, include_blank: blank, class: 'form-select' }.merge(options)))
        end

        ##
        # Returns the message under a form's input when +column+ has errors.
        #
        # @param [Padrino::Helpers::FormBuilder::AbstractFormBuilder] form
        # @param [Symbol, String] column
        # @param [String, nil] message
        #   A sentence to show instead of the model's first error.
        # @return [Padrino::SafeBuffer]
        #
        def admin_field_error(form, column, message = nil)
          errors = admin_field_errors(form.object, column)
          return ''.html_safe if errors.empty?

          message ||= "#{admin_column_name(admin_model_key(form.object.class), column)} #{errors.first}"
          content_tag(:div, message, id: admin_field_id(form, column, 'error'), class: 'invalid-feedback d-block')
        end

        ##
        # Says that a form's record wasn't saved, and lists what is wrong with it, each problem linked to its field. It
        # takes the focus when the page opens, so that a problem further down is noticed. The browser may keep the page of
        # the form: without that, Back would lose what was typed.
        #
        # @param [Padrino::Helpers::FormBuilder::AbstractFormBuilder] form
        # @param [Symbol] model
        #   The model name for the translation of the attributes.
        # @param [Array<Symbol, Hash>] fields
        #   The attributes the form has fields for, if not those of {Pages#admin_page}.
        # @param [Hash{String, Symbol => String}] messages
        #   Sentences of the page itself: by the id of an input that isn't an attribute of the record, or by one of the
        #   +fields+, to show instead of its errors.
        # @return [Padrino::SafeBuffer]
        #
        def admin_field_error_summary(form, model, fields = admin_page_of(form.object.class)&.fetch(:fields) || [], messages = {})
          response['Cache-Control'] ||= 'no-cache'
          record = form.object
          fields = fields.flat_map { |field| field.is_a?(Hash) ? field.keys : field }
          problems = fields.flat_map do |field|
            errors = admin_field_errors(record, field).map { |message| "#{admin_column_name(model, field)} #{message}" }
            errors = [messages[field]] if errors.any? && messages[field]
            errors.map { |message| [message, admin_field_id(form, field)] }
          end
          problems += admin_other_errors(record, model, fields).map { |message| [message, nil] }
          problems += messages.reject { |id, _| fields.include?(id) }.map { |id, message| [message, id] }
          return ''.html_safe if problems.empty? && !@_admin_refused

          @_admin_refused = true
          title = content_tag(:h2, pat(:not_saved, count: problems.size, model: admin_model_word(record.class)), class: 'alert-heading h6')
          items = problems.map { |message, id| content_tag(:li, id ? link_to(message, "##{id}", class: 'alert-link') : message, class: 'py-1') }
          list = items.empty? ? '' : content_tag(:ul, items.join.html_safe, class: 'mb-0')
          content_tag(:div, title + list, class: 'alert alert-danger', role: 'alert', tabindex: '-1', autofocus: true)
        end

        ##
        # Returns the names of the fields that somebody changed in the form that this request sent, for the +data-sent+ of a
        # form: they count as changed in the next save too, whether the page says what was wrong or not. Without JavaScript those
        # are all that it sent.
        #
        # @return [String]
        #   A list in JSON, such as <tt>["post[title]"]</tt>, or +false+ for a page that was opened.
        #
        def admin_sent_fields
          return 'false' if request.get?

          names = admin_changed_fields || request.POST.flat_map do |name, value|
            case value
            when Hash then value.keys.map { |field| "#{name}[#{field}]" }
            when Array then ["#{name}[]"]
            else []
            end
          end
          # Not to_json: Active Support's fails with some versions of the json gem.
          JSON.generate(names.map { |name| admin_safe_text(name) })
        end

        ##
        # Says which time zone the date and time in an input are in.
        #
        # @param [Padrino::Helpers::FormBuilder::AbstractFormBuilder] form
        # @param [Symbol, String] column
        # @return [Padrino::SafeBuffer]
        #
        def admin_field_time_zone(form, column)
          zone = admin_info(form.object.class).time_zone(column)
          return ''.html_safe unless zone

          content_tag(:div, pat(:time_zone, zone: zone), id: admin_field_id(form, column, 'hint'), class: 'form-text')
        end

        private

        # The +value+, but as UTF-8 for text that the database gave as raw bytes.
        def admin_text_of_bytes(value)
          return value unless value.is_a?(String) && value.encoding == Encoding::BINARY && !value.ascii_only?

          value.dup.force_encoding(Encoding::UTF_8)
        end

        # The box for the key of a link that has no menu.
        def admin_field_key(form, column, options)
          info = admin_info(form.object.class)
          key = info.value(form.object, column).to_s
          target = info.link(column)
          if !admin_names_open?(target)
            hints = [pat(:cannot_open, page: admin_page_name(admin_linked_page(target)[:controller]))]
          else
            hints = [pat(:association_id_hint, limit: LinkHelpers::MENU_LIMIT)]
            if !key.empty? && admin_field_errors(form.object, column).empty? && (linked = admin_link_records(target, [key])[key])
              hints.unshift(pat(:association_current, label: admin_linked_label(linked)))
            end
          end
          options = { class: 'form-control', 'aria-describedby' => admin_field_id(form, column, 'hint') }.merge(options)
          # The ORM can drop what was typed, such as text for a UUID.
          typed = params[form.model_name.to_s]
          options[:value] = admin_safe_text(typed[column.to_s]) if typed.is_a?(Hash) && typed[column.to_s].is_a?(String)
          input = form.public_send(info.type_name(column) == 'integer' ? :number_field : :text_field, column, admin_field_options(form, column, options))
          input + content_tag(:div, hints.join(" \u2014 "), id: admin_field_id(form, column, 'hint'), class: 'form-text')
        end

        # What a menu shows for a value that isn't one of its choices: a name the enum no longer has, or the key of a
        # record that was deleted or that a default scope hides.
        def admin_field_kept(model, column, value)
          case admin_info(model).kind(column)
          when :enum then admin_enum_word(model, column, value)
          when :link then "##{value}"
          else value
          end
        end

        # The errors to show beside the field for +column+. Those of a link can be on its association, such as those of
        # a required `belongs_to`.
        def admin_field_errors(record, column)
          admin_info(record.class).error_names(column).flat_map { |name| Array(record.errors[name]) }.map { |message| admin_safe_text(message) }
        end

        # The error messages of +record+ that a form with these +fields+ can't show beside one.
        def admin_other_errors(record, model, fields)
          errors = record.errors
          names = errors.respond_to?(:attribute_names) ? errors.attribute_names : errors.keys
          shown = fields.flat_map { |field| admin_info(record.class).error_names(field) }
          (names - shown).flat_map do |name|
            label = Array(name).map { |attribute| admin_column_name(model, attribute) }.join(', ') unless name == :base
            Array(errors[name]).map { |message| [label, admin_short_text(message, limit: Float::INFINITY)].compact.join(' ') }
          end
        end

        # The id of the input for +column+, or of its part named +suffix+.
        def admin_field_id(form, column, suffix = nil)
          [form.model_name, column, suffix].compact.join('_')
        end
      end
    end
  end
end
