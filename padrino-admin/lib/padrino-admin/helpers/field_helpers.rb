require 'cgi/escape'

module Padrino
  module Admin
    module Helpers
      ##
      # Runtime view helpers for typed v2 admin form fields: Active Record enum selects,
      # role selects, and bounded `belongs_to` association selects.
      #
      module FieldHelpers
        # Maximum number of associated rows rendered in a `<select>` before falling back
        # to a plain ID input with a current-record hint.
        ASSOCIATION_LIMIT = 200

        # Candidate display attributes checked in order when formatting an associated record label.
        # @api private
        DISPLAY_ATTRIBUTES = %i[name title label full_name username email slug code].freeze

        # Default Ruby Object#to_s inspection shape (skipped when checking custom #to_s).
        # @api private
        DEFAULT_INSPECT_FORMAT = /\A#<.*>\z/.freeze

        ##
        # Returns `[label, value]` pairs for an Active Record enum column on +record+.
        #
        # @param [Object] record
        # @param [Symbol, String] column
        # @return [Array<Array<String>>]
        #
        def admin_field_enum_options(record, column)
          col = column.to_s
          klass = record.class
          keys = klass.respond_to?(:defined_enums) && klass.defined_enums.is_a?(Hash) ? Array(klass.defined_enums[col]&.keys).map(&:to_s) : []
          keys.map { |key| [Padrino::Inflections.humanize(key), key] }
        end

        ##
        # Returns `[role, role]` option pairs from `access_control.roles`, keeping the
        # record's current role in the list if it is not defined in `access_control`.
        #
        # @param [Object] record
        # @param [Symbol, String] column
        # @return [Array<Array<String>>]
        #
        def admin_field_role_options(record, column = :role)
          roles = respond_to?(:access_control) && access_control.respond_to?(:roles) ? access_control.roles.map(&:to_s) : []
          current = record.respond_to?(column) ? record.public_send(column).to_s : ''
          roles += [current] if !current.empty? && !roles.include?(current)
          roles.map { |role| [role, role] }
        end

        ##
        # Whether a form can show and save +attr+ of +record+: a model can compute one, say a full
        # name, and leave no way to set it.
        #
        # @param [Object] record
        # @param [Symbol, String] attr
        # @return [Boolean]
        #
        def admin_field_editable?(record, attr)
          record.respond_to?(attr) && record.respond_to?("#{attr}=")
        end

        ##
        # Renders a `belongs_to` / `many_to_one` field for +target_klass+: a `<select>` when
        # the target table has at most {ASSOCIATION_LIMIT} rows (1 query), or a plain ID input
        # with a muted current-record hint when it exceeds {ASSOCIATION_LIMIT} rows
        # (1 query for the options check, plus at most 1 query for the current record's label).
        #
        # @param [Padrino::Helpers::FormBuilder::AbstractFormBuilder] form
        # @param [Symbol, String] column
        # @param [Class] target_klass
        # @param [Boolean] include_blank
        # @param [Symbol] fallback
        # @param [Boolean] error
        # @param [Boolean] autofocus
        # @param [Boolean] disabled
        # @return [Padrino::SafeBuffer]
        #
        def admin_field_association(form, column, target_klass, include_blank: false, fallback: :number_field, error: false, autofocus: false, disabled: false)
          primary_key = admin_field_primary_key(target_klass)
          rows = admin_field_fetch_rows(target_klass, primary_key, ASSOCIATION_LIMIT + 1)
          current = form.object.public_send(column) if form.object.respond_to?(column)
          if rows.size <= ASSOCIATION_LIMIT
            options = rows.map { |row| [admin_field_record_label(row, primary_key), row.public_send(primary_key).to_s] }
            # A record the list leaves out (deleted, or hidden by a default scope) stays selected, so saving keeps it.
            options << ["##{current}", current.to_s] unless current.to_s.empty? || options.any? { |_, value| value == current.to_s }
            select_opts = { options: options, class: "form-select#{error ? ' is-invalid' : ''}" }
            # Without a blank, a browser would save the first record for a link that isn't set.
            select_opts[:include_blank] = true if include_blank || current.to_s.empty?
            select_opts[:autofocus] = true if autofocus
            select_opts[:disabled] = true if disabled
            form.select(column, select_opts)
          else
            linked = admin_field_find_record(target_klass, primary_key, current) unless current.to_s.empty?
            hint_id = "#{form.model_name}_#{column}_hint"
            input_opts = { class: "form-control#{error ? ' is-invalid' : ''}", 'aria-describedby' => hint_id }
            input_opts[:autofocus] = true if autofocus
            input_opts[:disabled] = true if disabled
            input = form.public_send(fallback == :number_field ? :number_field : :text_field, column, input_opts)

            hint_parts = []
            if linked
              label = admin_field_record_label(linked, primary_key)
              hint_parts << pat(:association_current, label: label, default: 'Current: %{label}')
            end
            hint_parts << pat(:association_id_hint, limit: ASSOCIATION_LIMIT, default: 'Enter a valid ID (more than %{limit} records).')
            %(#{input}<div id="#{CGI.escapeHTML(hint_id)}" class="form-text">#{CGI.escapeHTML(hint_parts.join(' — '))}</div>).html_safe
          end
        end

        ##
        # Returns the display label for an associated +target_klass+ record with foreign key
        # +value+ via {#admin_field_record_label}, falling back to `"#<value>"` when the
        # record is missing, or `""` when +value+ is blank. Issues at most one query.
        #
        # @param [Object] value
        # @param [Class] target_klass
        # @return [String]
        #
        def admin_field_association_label(value, target_klass)
          return '' if value.to_s.empty?

          primary_key = admin_field_primary_key(target_klass)
          linked = admin_field_find_record(target_klass, primary_key, value)
          linked ? admin_field_record_label(linked, primary_key) : "##{value}"
        end

        private

        def admin_field_primary_key(klass)
          if defined?(Mongoid::Document) && klass.ancestors.include?(Mongoid::Document)
            '_id'
          else
            klass.primary_key.to_s
          end
        end

        def admin_field_fetch_rows(klass, primary_key, limit)
          if defined?(ActiveRecord::Base) && klass < ActiveRecord::Base
            klass.order(primary_key => :asc).limit(limit).to_a
          elsif defined?(Sequel::Model) && klass < Sequel::Model
            klass.order(Sequel.asc(primary_key.to_sym)).limit(limit).all
          elsif defined?(Mongoid::Document) && klass.ancestors.include?(Mongoid::Document)
            klass.order_by(primary_key => :asc).limit(limit).to_a
          else
            []
          end
        end

        def admin_field_find_record(klass, primary_key, value)
          if defined?(ActiveRecord::Base) && klass < ActiveRecord::Base
            klass.find_by(primary_key => value)
          elsif defined?(Sequel::Model) && klass < Sequel::Model
            klass[value]
          elsif defined?(Mongoid::Document) && klass.ancestors.include?(Mongoid::Document)
            klass.where(primary_key => value).first
          end
        rescue StandardError
          nil
        end

        def admin_field_record_label(record, primary_key)
          if record.respond_to?(:name) && record.respond_to?(:surname)
            full = %i[name surname].map { |attr| admin_field_label_text(record, attr) }.reject(&:empty?).join(' ')
            return admin_short_text(full) unless full.empty?
          end

          DISPLAY_ATTRIBUTES.each do |attr|
            next unless record.respond_to?(attr)

            value = admin_field_label_text(record, attr)
            return value unless value.empty?
          end

          text = admin_field_label_text(record, :to_s)
          return text unless text.empty? || DEFAULT_INSPECT_FORMAT.match?(record.to_s.strip)

          "##{record.public_send(primary_key)}"
        end

        # One record that can't give its name must not take the whole form down.
        def admin_field_label_text(record, attr)
          admin_short_text(record.public_send(attr))
        rescue StandardError
          ''
        end
      end
    end
  end
end
