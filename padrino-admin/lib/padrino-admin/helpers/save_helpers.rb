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
        # The column in the error for one without a value: SQLite, PostgreSQL, MySQL.
        # @api private
        MISSING_COLUMN = /NOT NULL constraint failed: \w+\.(\w+)|null value in column "(\w+)"|(?:Column|Field) '(\w+)' (?:cannot be null|doesn't have a default)/.freeze

        # What a browser takes as the value of a number's box.
        # @api private
        NUMBER = /\A-?(?:\d+(?:\.\d+)?|\.\d+)(?:e[-+]?\d+)?\z/i.freeze

        ##
        # Sets the +values+ of a form on +record+ and saves it, but only those that +fields+ names: the log says which others
        # were sent. A column isn't set when its field says what the record has now, so it keeps what a field can't show: a NULL,
        # a fraction of a second, a line break. A form sends all its fields, so it also puts back what somebody else changed
        # since the page opened. Returns whether it was saved; if not, the record's errors say why.
        # Besides what the model validates, those can be:
        #
        # - a link to a record that doesn't exist, as a foreign key would refuse it, unless the record already had that link;
        # - an enum value that the model has no name for, unless the record already held it;
        # - bytes that aren't text, a list or a hash for a field that takes none, another role for the person's own
        #   account, and a number or a date that isn't one, or that the column can't hold. The record keeps the value it
        #   had. A column whose setter the model defines itself takes any text, but for a link;
        # - a text that is longer than its column holds, unless the record already held it;
        # - a value that must be unique, or that is missing, and that only the database refused.
        #
        # Any other error of the database is raised, also such a one about another table that a callback of the model writes to.
        #
        # @param [Object] record
        #   An Active Record, Sequel or Mongoid record.
        # @param [Hash, nil] values
        #   The form's part of +params+, such as <tt>params[:post]</tt>.
        # @param [Boolean] ready
        #   False for a form with a mistake that the page found: the record then only says what else is wrong.
        # @param [Array<Symbol, String, Hash>, nil] fields
        #   What can be set, if not the +fields+ of this controller's {Pages#admin_page}.
        # @return [Boolean]
        # @raise [ArgumentError]
        #   without +fields+ in a controller whose page isn't for such records
        #
        def admin_save(record, values, ready = true, fields = admin_answering_page(record.class)&.fetch(:fields))
          raise ArgumentError, "This controller has no admin_page for #{record.class}: name the fields that a form may set as the last argument of admin_save" unless fields

          info = admin_info(record.class)
          links = info.link_columns.values.uniq.select { |column| record.respond_to?(column) && !info.enum?(column) }
          linked = links.to_h { |column| [column, info.value(record, column).to_s] }
          problems = {}
          values = values.is_a?(Hash) ? values : {}
          (@_admin_sent ||= {}.compare_by_identity)[record] = values
          values = admin_save_listed(record, values, fields, problems).reject { |column, typed| admin_save_unchanged?(record, column, typed) }
          values = values.to_h { |column, typed| [column, admin_save_read(record, column, typed, problems)] }.reject { |_, value| value == :keep }
          held = values.keys.to_h { |column| [column, record[column.to_sym]] }
          Records.assign(record, values)

          broken = linked.select { |column, before| admin_save_broken?(record, column, values[column].to_s.strip, before) }
          problems.update(broken.transform_values { pat(:link_missing) }, admin_save_too_long(record, held))
          saved = ready && problems.empty? ? Records.save(record) : admin_save_refuse(record, problems)
          # The password may be a new one, and the session goes by it.
          set_current_account(record) if saved && admin_own_account?(record) && session.key?(settings.session_id)
          @_admin_refused = !saved
          saved
        rescue StandardError => e
          missing = Records.missing?(e)
          raise unless (missing || Records.duplicate?(e)) && Records.about?(e, record)

          column = e.message.dup.force_encoding(Encoding::UTF_8).scrub[missing ? MISSING_COLUMN : DUPLICATE_COLUMN] && Regexp.last_match.captures.compact.first
          column = nil unless column && record.respond_to?(column)
          raise if missing && column.nil?

          said = pat(column ? :taken : :duplicate)
          record.errors.add(column&.to_sym || :base, missing ? admin_save_words(:blank) : said)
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

        # Those of +values+ that +fields+ has: under a key such as that of `tags: []` whatever was sent, else one value, as
        # Sequel would make an expression of a hash. The log names what is left out, for a field that is new in the form.
        def admin_save_listed(record, values, fields, problems)
          several, single = fields.partition { |field| field.is_a?(Hash) }
          several = several.flat_map(&:keys).map(&:to_s)
          single = single.map(&:to_s).reject { |column| admin_fixed?(record, column) }
          left = values.reject { |column, typed| several.include?(column) || (single.include?(column) && !typed.respond_to?(:each)) }
          return values if left.empty?

          left.each { |column, typed| admin_save_invalid(record, column, typed, problems) if single.include?(column) }
          names = left.first(5).map { |column, typed| "#{admin_short_text(column)}#{': []' if typed.respond_to?(:each)}" }
          Padrino.logger&.warn("The form of #{record.class} sent #{names.join(', ')}, which isn't saved: `fields` of admin_page doesn't have it")
          values.reject { |column, _| left.key?(column) }
        end

        # Whether +typed+ is what a browser sends for a field that nobody touched, so what it shows for the value that the
        # +record+ has.
        def admin_save_unchanged?(record, column, typed)
          info = admin_info(record.class)
          return false unless typed.is_a?(String) && typed.valid_encoding? && info.columns.include?(column) && record.respond_to?(column)

          # A new record needs a value where the database has none for it, also the one that its field shows already.
          return false if Records.new?(record) && record[column.to_sym].nil? && !info.optional?(column)

          value = info.enum?(column) ? admin_enum_name(record, column) : info.value(record, column)
          # A check box says no without a value too.
          return typed.empty? || (typed == '0' && info.kind(column) == :boolean) if value.nil? || (value == '' && info.enum?(column))

          time = info.box(column) == :time || value.respond_to?(:strftime)
          admin_save_shown(info, column, value).map { |text| admin_save_plain(text, time) }.include?(admin_save_plain(typed, time))
        end

        # The texts that a browser can send for a field that shows this +value+. In a box of one line it drops line breaks. What
        # the column's kind of box can't show, such as a price that the model reads as "$9.50", leaves that box empty.
        def admin_save_shown(info, column, value)
          text = admin_safe_text(Padrino::Helpers::TagHelpers.value_to_s(admin_text_of_bytes(value)))
          check = %w[1 true].include?(text) ? '1' : '0'
          box = info.box(column)
          return [text, check] if box == :boolean
          return [text] if box == :text

          line = value.is_a?(Array) ? admin_safe_text(value.map { |item| Padrino::Helpers::TagHelpers.value_to_s(item) }.join(' ')) : text
          time = datetime_value(value) if box == :time || value.respond_to?(:strftime)
          times = time.respond_to?(:strftime) ? %w[%Y-%m-%d %Y-%m-%dT%T %T.%L].map { |format| time.strftime(format) } : []
          return times.last(1) if times.any? && info.kind(column) == :clock
          empty = box == :time ? times.empty? : box == :number && !line.match?(NUMBER)
          [text, line.delete("\r\n"), *times, *('' if empty), *(check if [true, false].include?(value))]
        end

        # A browser sends a line break as two characters, and leaves out the zeros at the end of a time.
        def admin_save_plain(text, time)
          text = text.gsub(/\r\n?/, "\n")
          time ? text.sub(/\.0*\z|(\.\d*[1-9])0+\z/, '\1').sub(/(:\d\d):00\z/, '\1') : text
        end

        # What to set for the +typed+ text of a field, or :keep for what the record has. What is wrong with the text goes
        # into +problems+, by column.
        def admin_save_read(record, column, typed, problems)
          return admin_save_invalid(record, column, typed, problems) if admin_own_role?(record, column)

          info = admin_info(record.class)
          # A link to nothing, which a foreign key refuses as an empty text, or a key that the model or the database makes.
          return if typed == '' && [*info.foreign_keys, *info.key].include?(column)

          if info.enum?(column)
            # Sequel would store a name it is given as text, in a column of numbers too.
            names = info.enum_values(column)
            return names[typed] if names.key?(typed)
            return if typed.to_s.empty? && info.nullable?(column)

            problems[column] = pat(:choice_missing)
            return :keep
          end
          if column == 'role' && record.is_a?(admin_model_obj) && access_control.roles.none? { |role| role.to_s == typed }
            problems[column] = pat(:choice_missing)
            return :keep
          end

          return typed unless typed.is_a?(String)

          if info.readable?(column, typed)
            # A setter of the model's own can take other texts; those of the ORMs are in a module. A column can be called method.
            return typed if info.text?(column) || ::Object.instance_method(:method).bind_call(record, "#{column}=").owner.is_a?(Class)

            text = typed.gsub(/\A[[:space:]]+|[[:space:]]+\z/, '')
            return if text.empty?
            return text if info.link_columns.value?(column)
            return info.typed(column, text) if info.holds?(column, text)
          end

          admin_save_invalid(record, column, typed, problems)
        end

        def admin_save_invalid(record, column, typed, problems)
          problems[column] = pat(:not_valid)
          ((@_admin_invalid ||= {}.compare_by_identity)[record] ||= []) << column
          :keep
        end

        # Whether the +typed+ key is new and no record has it.
        def admin_save_broken?(record, column, typed, before)
          return false if typed.empty? || typed == before

          info = admin_info(record.class)
          key = info.value(record, column)
          # The ORM can read another id into the text, such as 12 for "12a".
          # ceiling: refuses another text for the same key, such as "10:00" for 10:00:00; compare by the key's type if such keys matter.
          return true unless key.to_s.casecmp?(typed)

          broken = info.broken_key?(column, key)
          broken.nil? ? !info.holds?(column, typed) : broken
        end

        # A message for each column whose text is too long. +held+ has what they held before the form's values were set.
        # It looks at the record, as a model can shorten a text when it is set or validated.
        def admin_save_too_long(record, held)
          find = lambda do
            changed = held.reject { |column, before| record[column.to_sym] == before }
            changed.to_h { |column, _| [column, admin_info(record.class).max_length(column, record[column.to_sym])] }.compact
          end
          return {} if find.call.empty?

          admin_save_validate(record)
          find.call.transform_values { |max| admin_save_words(:too_long, count: max) }
        end

        # A message in Active Record's own words, if there are any in this language.
        def admin_save_words(name, **values)
          I18n.exists?("errors.messages.#{name}") ? I18n.t("errors.messages.#{name}", **values) : pat(name, values)
        end

        # For what the model has to say of a record that is refused anyway. Its own validations can raise on such values.
        def admin_save_validate(record)
          record.valid?
        rescue StandardError
          false
        end

        def admin_save_refuse(record, problems)
          admin_save_validate(record)
          # What the model says of the value it still has isn't about the one that was typed.
          @_admin_invalid&.fetch(record, [])&.each { |column| record.errors.delete(column.to_sym) }
          problems.each { |column, message| record.errors.add(column.to_sym, message) if admin_field_errors(record, column).empty? }
          false
        end
      end
    end
  end
end
