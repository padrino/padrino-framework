module Padrino
  module Admin
    module Generators
      ##
      # Says which columns of a model the pages of a new admin show, and how: in its list, on the page of a record and
      # in its form. The older designs use {Orm} alone.
      #
      class PageModel < Orm
        # Column types every database can put in order: PostgreSQL can't sort JSON, XML or points.
        SORTABLE_TYPES = %i[string text integer bigint boolean date datetime timestamp timestamptz time enum uuid citext].concat(FRACTIONAL_TYPES).freeze

        # Column types a search can match a piece of text in; object is a Mongoid field declared without a type.
        SEARCHABLE_TYPES = %i[string text citext object].freeze

        # What a password, a token or another secret is called.
        SECRET = /password|passwd|pwd|passphrase|passcode|salt|secret|token|jwt|pin(?:_code)?|t?otp(?:_code|_seed)?|(?:backup|recovery|verification)_code|
                  (?:access|api|encryption|master|private|secret|signing|ssh|webhook)_?key/x.freeze
        # Names of columns that hold a secret, such as crypted_password, api_token or token_hash, but not weekly_digest.
        SECRET_NAME = /(?:\A|_)(?:#{SECRET}s?(?:_hash|_pem)?|credentials?|passwords?_\w+)\z|(?<!daily|weekly|monthly)_digests?\z/.freeze

        # Names of columns that hold a short text, whose field is half as wide as the form.
        SHORT_TEXT = /(?:(?:\A|_)(?:sku|number|zip|phone|slug|reference|isbn)|code)\z/.freeze

        # How many columns a list has beside the one that names the record, and how few are too few.
        LIST_COLUMNS = 6
        FEW_COLUMNS = 3

        TIMES = %w[created_at updated_at].freeze

        # +admin_model+ is the name of the model that signs in to the admin, in the form of {#name_singular}.
        def initialize(name, orm, columns = nil, column_fields = nil, admin_model: nil)
          super(name, orm, columns, column_fields)
          @admin_model = admin_model
        end

        # As in {Orm#columns}, with the type of a time of day that Sequel gives none.
        def columns
          super.each { |column| column.type ||= :time if info&.kind(column.name) == :clock }
        end

        # The records of the list, as code.
        def list_scope
          orm == :sequel ? "#{klass_name}.dataset" : all
        end

        # The key of the record in the variable +record+, as code.
        def key_of(record)
          return "#{record}.#{key_name}" if key_name.to_s.match?(/\A[a-z_]\w*\z/i) && (info.nil? || info.reader?(key_name))

          "#{record}[#{key_name.to_sym.inspect}]"
        end

        # First text/string column suitable as a display label and show link. A key, such as a
        # UUID that points at another record, would name the wrong one, a UUID says nothing, and the class of a record is that of all.
        def display_column
          shown_columns.find do |column|
            !(%w[id _id] + TIMES + [info&.inheritance_column]).include?(column.name.to_s) && !enum?(column.name) && !linked?(column) && text_editable?(column.name) && text?(column) && !uuid?(column)
          end
        end

        # The column that says most about a record beside its name: its enum, else the first amount or date of the list.
        def detail_column
          shown_columns.find { |column| enum?(column.name) } || (shown_columns & list_columns.drop(1)).find do |column|
            !time?(column) && !linked?(column) && !ModelInfo::PLAIN_NUMBER.match?(column.name.to_s) &&
              %i[number_field date_field datetime_local_field].include?(field_type(column.type))
          end
        end

        # The columns the list starts with: the one that names the record, the record it belongs to, the state it is in, a
        # few more in the model's order and one date, without its key, long texts and what isn't one value. The times a
        # record was saved are there when it has no other date, and to fill a short list.
        def list_columns
          name = link_column
          rest = shown_columns.reject { |column| column == name || key?(column) || long_text?(column) || !text_editable?(column.name) }
          times, others = rest.partition { |column| time?(column) }
          dates, others = others.partition { |column| date?(column) }
          first = [others.find { |column| info&.kind(column.name) == :link }, others.find { |column| enum?(column.name) }].compact
          date = dates.first || times.find { |column| column.name.to_s == 'created_at' }
          columns = [name, *[*first, *(others - first)].first(date ? LIST_COLUMNS - 1 : LIST_COLUMNS), date].compact
          columns + (dates + times - columns).first([FEW_COLUMNS - columns.size, 0].max)
        end

        # The names of the columns the list can be sorted by.
        def sortable_columns
          list_columns.map { |column| column.name.to_s }.select do |name|
            name == 'id' || orm == :mongoid || SORTABLE_TYPES.include?(database_type(name))
          end
        end

        # The names of the columns the search looks in.
        def searchable_columns
          names = shown_columns.map { |column| column.name.to_s }
          names.select { |name| name != 'id' && !enum?(name) && SEARCHABLE_TYPES.include?(database_type(name)) }
        end

        # The names of the columns the list can be narrowed by: enums, check boxes and links to a record.
        def filterable_columns
          shown_columns.map { |column| column.name.to_s }.select { |name| info && %i[enum boolean link].include?(info.kind(name)) }
        end

        # The names of the columns that the list can set for several records at once: enums and check boxes that the form
        # has. Nobody gets a role that way.
        def change_columns
          return [] if name_singular == @admin_model || info.nil?

          form_columns.map { |field| field[:name].to_sym }.select { |name| %i[enum boolean].include?(info.kind(name)) && info.writable?(name) }
        end

        # The columns the page of a record shows in its table; its key and times are in a card beside that.
        def record_columns
          shown_columns.reject { |column| key?(column) || time?(column) }
        end

        # The columns a form has fields for: not those that look like a secret, but the password of an account and a key that
        # people type; not one that the model has no setter for, or that the ORM sets, and not the one that names the class of
        # a record, which breaks each page once it names no class.
        def column_fields
          names = columns.map { |column| column.name.to_s }
          secret = secret_columns.map { |column| column.name.to_s }
          super.reject do |field|
            name = field[:name].to_s
            [info&.inheritance_column, info&.locking_column].include?(name) || (secret.include?(name) && !field[:key]) || (info && names.include?(name) && !info.settable?(name))
          end
        end

        # The columns that look like a secret, which the list, the page of a record and its form leave out.
        def secret_columns
          columns.select do |column|
            name = column.name.to_s.underscore
            # A pin can be a whole number, but tokens is then how many there are.
            name.match?(SECRET_NAME) && (text?(column) || (%i[integer bigint].include?(type_name(column.type)) && !name.end_with?('s')))
          end
        end

        # The class that makes a field about as wide as what it holds, or nil for the whole width of the form.
        def field_width(field)
          case field[:field_type]
          when :number_field, :date_field, :time_field then 'col-sm-4'
          when :select, :password_field, :datetime_local_field then 'col-sm-6'
          when :text_field then 'col-sm-6' if SHORT_TEXT.match?(field[:name].to_s)
          end
        end

        private

        # Nothing for given columns: the model's table may not exist yet (see {Orm#text_editable?}).
        def info
          super unless @given_columns
        end

        # Only one that the pages can show by its names.
        def enum?(column_name)
          !info.nil? && info.enum?(column_name)
        end

        def fields_of(column)
          name = column.name.to_s
          if name_singular == @admin_model
            digest = (Helpers::AccountHelpers::PASSWORD_DIGESTS & columns.map { |other| other.name.to_s }).first
            return %i[password password_confirmation].map { |field| { name: field, field_type: :password_field } } if name == digest
            return [{ name: column.name, field_type: :select }] if name == 'role'
          end
          fields = super
          fields.each do |field|
            field[:field_type] = :select if info&.menu?(name)
            field[:inputmode] = 'email' if name == 'email' && name_singular == @admin_model
          end
        end

        # The columns a page can show: all but those that hold bytes, a secret or how often a record was saved.
        def shown_columns
          columns.reject { |column| %i[binary blob].include?(type_name(column.type)) || column.name.to_s == info&.locking_column } - secret_columns
        end

        # The column whose value links to the record in the list: its name, else its id, else one that isn't
        # another record's key. Mongoid's columns leave out _id, and a key can have another name.
        def link_column
          shown = shown_columns
          display_column ||
            shown.find { |column| column.name.to_s == 'id' } ||
            shown.find { |column| !linked?(column) && !decimal?(column.type) && field_type(column.type) != :check_box } ||
            shown.first
        end

        def key?(column)
          [info&.key || 'id'].flatten.include?(column.name.to_s)
        end

        def time?(column)
          TIMES.include?(column.name.to_s)
        end

        def date?(column)
          type = type_name(column.type)
          %i[date datetime timestamp timestamptz].include?(type) || (orm == :mongoid && type == :time)
        end

        def text?(column)
          %i[text_field text_area].include?(field_type(column.type))
        end

        # Also by the database's name for the type: Sequel has none of its own, and Active Record only on PostgreSQL.
        def uuid?(column)
          declared = column.respond_to?(:sql_type) ? column.sql_type : (info.model.db_schema.dig(column.name, :db_type) if info && orm == :sequel)
          type_name(column.type) == :uuid || declared.to_s.casecmp?('uuid')
        end

        def linked?(column)
          !info.nil? && info.foreign_keys.include?(column.name.to_s)
        end

        def long_text?(column)
          type = database_type(column.name.to_s)
          # Sequel's columns take an enum type of PostgreSQL named text_something for a text.
          return false if type == :enum || (type != :text && field_type(column.type) != :text_area)

          # On PostgreSQL, Sequel makes text columns for short strings too, so there a model without any other says nothing.
          !(orm == :sequel && klass&.db&.database_type == :postgres && columns.none? { |other| other.type && type_name(other.type) == :string })
        end

        # The type a query can treat the column as, or nil for one it can't search or sort: a list, a type
        # Active Record or Sequel doesn't know, or an encrypted value.
        def database_type(name)
          column = columns.find { |candidate| candidate.name.to_s == name }
          type = column.type
          type = nil if column.respond_to?(:array) && column.array
          # A PostgreSQL domain over an array has the type of its items.
          if @klass && !@given_columns
            case orm
            when :activerecord
              type = nil if @klass.type_for_attribute(name).respond_to?(:delimiter)
              type = nil if @klass.respond_to?(:encrypted_attributes) && @klass.encrypted_attributes&.include?(name.to_sym)
            when :sequel
              schema = @klass.db_schema[column.name]
              # Sequel knows no type for MySQL's longtext and tinytext.
              type = schema[:type] || column.type || (:text if /\A(?:long|tiny)text\b/i.match?(schema[:db_type].to_s))
              type = nil if schema[:db_type].to_s.end_with?('[]')
              type = nil if @klass.instance_variable_get(:@column_encryption_metadata)&.key?(column.name)
            end
          end
          type && type_name(type)
        end
      end
    end
  end
end
