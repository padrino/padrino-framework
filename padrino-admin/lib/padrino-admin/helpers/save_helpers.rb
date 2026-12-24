module Padrino
  module Admin
    module Helpers
      ##
      # Saves the forms of a new admin, with a message for what the person can put right.
      #
      module SaveHelpers
        # The column a database or MongoDB names in the error for a duplicate value: SQLite, PostgreSQL, MongoDB.
        # MySQL names only the index, and an index on several columns isn't one field's fault.
        # @api private
        DUPLICATE_COLUMN = /UNIQUE constraint failed: \w+\.(\w+)(?!\w*,)|Key \("?(\w+)"?\)=|dup key: \{ "?(\w+)"?: (?!.*, "?\w+"?: )/.freeze

        ##
        # Sets the +values+ of a form on +record+ and saves it. Returns whether it was saved; if not, the record's
        # errors say why. Besides what the model validates, those can be:
        #
        # - a link to a record that doesn't exist, unless the record already had that link;
        # - an enum value that the model has no name for, unless the record already held it;
        # - bytes that aren't text, and a number or a date that isn't one, or that the column can't hold. The record
        #   keeps the value it had. A column whose setter the model defines itself takes any text;
        # - a text that is longer than its column holds, unless the record already held it;
        # - a value that must be unique and that only the database refused.
        #
        # Any other error of the database is raised.
        #
        # @param [Object] record
        #   An Active Record, Sequel or Mongoid record.
        # @param [Hash, nil] values
        #   The form's part of +params+, such as <tt>params[:post]</tt>.
        # @param [Boolean] ready
        #   False for a form with a mistake that the page found: the record then only says what else is wrong.
        # @return [Boolean]
        #
        def admin_save(record, values, ready = true)
          links = admin_info(record.class).link_columns.select { |_, column| record.respond_to?(column) }
          linked = links.transform_values { |column| record.public_send(column).to_s }
          problems = {}
          values = (values.is_a?(Hash) ? values : {}).to_h { |column, typed| [column, admin_save_read(record, column, typed, problems)] }.reject { |_, value| value == :keep }
          held = values.keys.to_h { |column| [column, record[column.to_sym]] }
          Records.assign(record, values)

          broken = links.select { |link, column| admin_save_broken?(record, link, column, values[column].to_s.strip, linked[link]) }
          problems.update(broken.values.to_h { |column| [column, pat(:link_missing)] }, admin_save_too_long(record, held))
          saved = ready && problems.empty? ? Records.save(record) : admin_save_refuse(record, problems)
          @_admin_refused = !saved
          saved
        rescue StandardError => e
          raise unless Records.duplicate?(e)

          column = e.message.dup.force_encoding(Encoding::UTF_8).scrub[DUPLICATE_COLUMN] && Regexp.last_match.captures.compact.first
          column && record.respond_to?(column) ? record.errors.add(column.to_sym, pat(:taken)) : record.errors.add(:base, pat(:duplicate))
          @_admin_refused = true
          false
        end

        ##
        # Returns the message for a record that was saved, for the flash: it links to the record.
        #
        # @param [Object] record
        # @return [Hash{String => String}]
        #
        def admin_saved(record)
          { 'text' => pat(:saved), 'record' => admin_record_title(record), 'path' => admin_link_path(record.class, :show, id: admin_record_key(record)) }
        end

        private

        # What to set for the +typed+ text of a field, or :keep for what the record has. What is wrong with the text goes
        # into +problems+, by column.
        def admin_save_read(record, column, typed, problems)
          info = admin_info(record.class)
          if info.enum?(column)
            # Sequel would store a name it is given as text, in a column of numbers too.
            names = info.enum_values(column)
            return names[typed] if names.key?(typed)
            return if typed.to_s.empty? && info.nullable?(column)

            problems[column] = pat(:choice_missing) unless typed == admin_enum_name(record, column)
            return :keep
          end

          return typed unless typed.is_a?(String)

          if ModelInfo.text?(typed)
            # A setter of the model's own can take other texts; those of the ORMs are in a module.
            return typed if !info.measure?(column) || record.method("#{column}=").owner.is_a?(Class)

            text = typed.gsub(/\A[[:space:]]+|[[:space:]]+\z/, '')
            return text if text.empty? || info.link_columns.value?(column) || info.holds?(column, text)
          end

          problems[column] = pat(:not_valid)
          ((@_admin_typed ||= {}.compare_by_identity)[record] ||= {})[column] = admin_safe_text(typed)
          :keep
        end

        # Whether the +typed+ key is new and no record has it.
        def admin_save_broken?(record, link, column, typed, before)
          return false if typed.empty? || typed == before

          # The ORM can read another id into the text, such as 12 for "12a".
          !record.public_send(column).to_s.casecmp?(typed) || record.public_send(link).nil?
        rescue NameError # the linked model doesn't exist
          false
        rescue StandardError # the database can't look up such a value, such as text for a UUID
          true
        end

        # A message for each column whose text is too long. +held+ has what they held before the form's values were set.
        # It looks at the record, as a model can shorten a text when it is set or validated.
        def admin_save_too_long(record, held)
          find = lambda do
            changed = held.reject { |column, before| record[column.to_sym] == before }
            changed.to_h { |column, _| [column, admin_info(record.class).max_length(column, record[column.to_sym])] }.compact
          end
          return {} if find.call.empty?

          record.valid?
          # In Active Record's own words, if there are any in this language.
          words = :'errors.messages.too_long'
          find.call.transform_values { |max| I18n.exists?(words) ? I18n.t(words, count: max) : pat(:too_long, count: max) }
        end

        def admin_save_refuse(record, problems)
          record.valid?
          # What the model says of the value it still has isn't about the one that was typed.
          @_admin_typed&.fetch(record, {})&.each_key { |column| record.errors.delete(column.to_sym) }
          problems.each { |column, message| record.errors.add(column.to_sym, message) if admin_field_errors(record, column).empty? }
          false
        end
      end
    end
  end
end
