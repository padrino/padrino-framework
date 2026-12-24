module Padrino
  module Admin
    ##
    # Contains all admin related generator functionality.
    #
    module Generators
      # Defines a generic exception for the admin ORM handler. A Thor::Error, so the
      # generators print its message without a backtrace and exit with status 1.
      class OrmError < Thor::Error; end

      ##
      # Defines the generic ORM management functions used to manipulate data for admin.
      class Orm
        MODEL_BASES = {
          activerecord: 'ActiveRecord::Base',
          mongoid: 'Mongoid::Document',
          sequel: 'Sequel::Model'
        }.freeze

        # Column types of numbers with a fractional part.
        FRACTIONAL_TYPES = %i[float decimal bigdecimal].freeze

        # Types of a key a form can offer in a menu: each has one text form, and a blank means no link.
        MENU_KEY_TYPES = %i[integer uuid objectid].freeze

        # Column types every database can put in order: PostgreSQL can't sort JSON, XML or points.
        SORTABLE_TYPES = %i[string text integer bigint boolean date datetime timestamp timestamptz time enum uuid citext].concat(FRACTIONAL_TYPES).freeze

        # Column types a search can match a piece of text in; object is a Mongoid field declared without a type.
        SEARCHABLE_TYPES = %i[string text citext object].freeze

        # Names of columns that hold a password, a token or another secret, such as crypted_password or api_token.
        SECRET_NAME = /(?:\A|_)(?:password(?:_hash)?|salt|secret|token|(?:api|access|private|secret)_key)\z|_digest\z/.freeze

        # Column types a text field can't hold: bytes, JSON, hashes and lists. Sequel gives JSON, hstore and
        # arrays a type only with the extension that converts them; without it they are plain text.
        UNEDITABLE_TYPES = {
          activerecord: /\A(binary|jsonb?|hstore)\z/,
          sequel: /\A(blob|jsonb?|hstore|\w+_array)\z/,
          mongoid: /\A(BSON::Binary|Hash|Array|Set)\z/
        }.freeze

        attr_reader :klass_name, :klass, :name_plural, :name_singular, :orm, :name_param

        def initialize(name, orm, columns = nil, column_fields = nil)
          name            = name.to_s
          @klass_name     = name.underscore.camelize
          @klass          = load_klass
          @name_param     = name.underscore.gsub('/', '_')
          @name_singular  = name.underscore.gsub(%r{^.*/}, '') # convert submodules i.e. FooBar::Jank.all # => jank
          @name_plural    = @name_singular.pluralize
          @orm            = orm.to_sym
          @columns        = columns
          @given_columns  = !columns.nil?
          @column_fields  = column_fields
        end

        # Raises OrmError when the model is missing or does not belong to the project's orm. Only
        # needed when reading the model's columns to generate a page, so destroying a page skips it.
        def check_model_orm
          return unless @columns.nil?
          raise OrmError, "Model '#{klass_name}' could not be loaded#{' because the project failed to load' if @boot_failed}!\n#{@load_error.class}: #{@load_error.message}" if @load_error
          raise OrmError, "Model '#{klass_name}' could not be found!\nPerhaps you would like to run 'bundle exec padrino g model #{klass_name}' to create it first?" if @klass.nil?

          base = MODEL_BASES[orm]
          return if base.nil? || @klass.ancestors.any? { |mod| mod.name == base }

          raise OrmError, "Model '#{klass_name}' is not based on #{base} but the project orm is #{orm}!\nCheck the orm in your .components file."
        end

        def activerecord?
          orm == :activerecord
        end

        # The method that returns a record's key. The id of a Sequel model is nil when its key has another name.
        def key_name
          key = klass.primary_key if orm == :sequel && klass.respond_to?(:primary_key)
          key.is_a?(Symbol) ? key.to_s : 'id'
        end

        # What gives a new record its key: the :database, the :form, or the :model when Sequel would refuse the form's.
        def key_source
          return :database if key_name == 'id'

          typed = !klass.restrict_primary_key?
          schema = klass.db_schema.fetch(key_name.to_sym, {})
          if (schema[:auto_increment] || schema[:default]) && !foreign_key?(key_name)
            # SQLite numbers any whole-number key left blank, so it can't tell which ones a person types.
            return typed && schema[:auto_increment] && klass.db.database_type == :sqlite ? :form : :database
          end

          typed ? :form : :model
        end

        def field_type(type)
          case type_name(type)
          when :integer, *FRACTIONAL_TYPES  then :number_field
          when :date                        then :date_field
          # Mongoid's times keep their offset only in a text field: a datetime-local input drops it.
          when :datetime, :timestamptz      then orm == :mongoid ? :text_field : :datetime_local_field
          when :time                        then orm == :mongoid ? :text_field : :time_field
          when :string                      then :text_field
          when :text                        then :text_area
          when :boolean                     then :check_box
          else :text_field
          end
        end

        Column = Struct.new(:name, :type) # for compatibility

        # Whether the column holds bytes, which a page can't show or edit as text.
        def binary_column?(name)
          column = columns.find { |candidate| candidate.name.to_s == name.to_s }
          !column.nil? && %i[binary blob].include?(type_name(column.type))
        end

        def text_editable?(name)
          column = columns.find { |candidate| candidate.name.to_s == name.to_s }
          return true if column.nil?

          uneditable = uneditable_type?(column.type) || (column.respond_to?(:array) && column.array)
          # With given columns the model's table may not exist yet, as when padrino g admin runs before the migration.
          return !uneditable if orm != :activerecord || @given_columns

          # The model can read a text column as a list, or a JSON column as a string.
          type = @klass.type_for_attribute(name.to_s)
          return false if uneditable_type?(type.type) || type.respond_to?(:delimiter) # a PostgreSQL array

          !uneditable || %i[string text].include?(type.type)
        end

        # The columns a generated form has fields for.
        def form_columns
          column_fields.select { |column| text_editable?(column[:name]) }
        end

        # Whether the column's name says it holds a secret and its type can hold one: a weekly_digest check box can't.
        def secret_column?(column)
          column.name.to_s.underscore.match?(SECRET_NAME) && %i[text_field text_area].include?(field_type(column.type))
        end

        # The columns the list and the record page of a new admin show: all but those that hold bytes or a secret.
        def shown_columns
          columns.reject { |column| binary_column?(column.name) || secret_column?(column) }
        end

        def columns
          @columns ||=
            case orm
            when :activerecord then @klass.columns
            when :mongoid      then @klass.fields.values.reject { |col| %w[_id _type].include?(col.name) }
            when :sequel       then @klass.db_schema.map { |k, v| Column.new(k, v[:db_type] =~ /^text/i && v[:type].to_s !~ /_array\z/ ? :text : v[:type]) }
            else raise OrmError, "Adapter #{orm} is not yet supported!"
            end
        end

        def column_fields
          column_fields = columns.dup
          column_fields.reject! { |column| excluded_columns.include?(column.name.to_s) }
          @column_fields ||= column_fields.map do |column|
            # An enum reads back as its name, which a number input can't hold.
            input = enum?(column.name) ? :text_field : field_type(column.type)
            # A number input takes only whole numbers unless its step allows fractions.
            step = 'any' if input == :number_field && FRACTIONAL_TYPES.include?(type_name(column.type))
            { name: column.name, field_type: input, step: step, key: column.name.to_s == key_name }
          end
        end

        def v2_column_fields(admin_model: nil)
          return @column_fields if @column_fields

          is_admin_model = !admin_model.nil? && name_singular == admin_model.to_s
          fields = []
          columns.each do |column|
            col_name = column.name.to_s
            next if excluded_columns.include?(col_name) || !text_editable?(col_name)

            if is_admin_model && col_name == 'crypted_password'
              fields << { name: :password, field_type: :password_field }
              fields << { name: :password_confirmation, field_type: :password_field }
              next
            end

            if is_admin_model && col_name == 'role'
              fields << { name: column.name, field_type: :role_select }
              next
            end

            if activerecord? && enum?(column.name)
              fields << { name: column.name, field_type: :enum_select, include_blank: ar_column_nullable?(column.name) }
              next
            end

            if (assoc = belongs_to_association(column)) && MENU_KEY_TYPES.include?(type_name(assoc[:key_type]))
              fields << {
                name: column.name,
                field_type: :association_select,
                target_class_name: assoc[:target_class_name],
                include_blank: assoc[:optional],
                fallback_type: assoc[:fallback_type]
              }
              next
            end

            input = enum?(column.name) ? :text_field : field_type(column.type)
            step = 'any' if input == :number_field && FRACTIONAL_TYPES.include?(type_name(column.type))
            inputmode = 'email' if is_admin_model && col_name == 'email'
            fields << { name: column.name, field_type: input, step: step, inputmode: inputmode }
          end
          fields.each { |field| field[:key] = field[:name].to_s == key_name }
        end

        def all
          "#{klass_name}.all"
        end

        def list_scope
          orm == :sequel ? "#{klass_name}.dataset" : "#{klass_name}.all"
        end

        def sortable_columns
          shown_columns.map { |column| column.name.to_s }.select do |name|
            %w[id _id].include?(name) || orm == :mongoid || SORTABLE_TYPES.include?(database_type(name))
          end
        end

        # First text/string column suitable as a display label and show link. A key, such as a
        # UUID that points at another record, would name the wrong one.
        def display_column
          shown_columns.find do |column|
            name = column.name.to_s
            !%w[id _id created_at updated_at].include?(name) &&
              !enum?(column.name) &&
              !foreign_key?(name) &&
              text_editable?(column.name) &&
              %i[text_field text_area].include?(field_type(column.type))
          end
        end

        # The column whose value links to the record in the list: its name, else its id, else one that isn't
        # another record's key. Mongoid's columns leave out _id, and a key can have another name.
        def link_column
          shown = shown_columns
          display_column ||
            shown.find { |column| column.name.to_s == 'id' } ||
            shown.find { |column| !foreign_key?(column.name.to_s) && !decimal?(column.type) && field_type(column.type) != :check_box } ||
            shown.first
        end

        # The columns of a generated v2 show page, each with how to show it.
        def v2_show_columns
          shown_columns.each_with_object([]) do |column, fields|
            assoc = nil
            kind = if enum?(column.name)
                     :enum
                   elsif field_type(column.type) == :check_box
                     :boolean
                   elsif decimal?(column.type)
                     :decimal
                   elsif (assoc = belongs_to_association(column))
                     :association
                   else
                     :plain
                   end
            entry = { name: column.name, kind: kind }
            entry[:target_class_name] = assoc[:target_class_name] if kind == :association
            fields << entry
          end
        end

        def searchable_columns
          shown_columns.each_with_object([]) do |column, names|
            name = column.name.to_s
            next if %w[id _id].include?(name)
            next if enum?(column.name)
            next unless SEARCHABLE_TYPES.include?(database_type(name))

            names << name
          end
        end

        # Must return nil for a missing id: Active Record's find raises, and so does Mongoid's
        # unless raise_not_found_error is off.
        def find(params = nil)
          case orm
          when :activerecord then "#{klass_name}.find_by(#{klass_name}.primary_key => #{params})"
          when :mongoid then "#{klass_name}.where(_id: #{params}).first"
          when :sequel then "#{klass_name}[#{params}]"
          else raise OrmError, "Adapter #{orm} is not yet supported!"
          end
        end

        def build(params = nil)
          if params
            "#{klass_name}.new(#{params})"
          else
            "#{klass_name}.new"
          end
        end

        def save
          orm == :sequel ? "(@#{name_singular}.save rescue false)" : "@#{name_singular}.save"
        end

        def update_attributes(params = nil)
          case orm
          when :mongoid then "@#{name_singular}.update_attributes(#{params})"
          when :activerecord then "@#{name_singular}.update(#{params})"
          when :sequel then "@#{name_singular}.modified! && @#{name_singular}.update(#{params})"
          else raise OrmError, "Adapter #{orm} is not yet supported!"
          end
        end

        def destroy
          "#{name_singular}.destroy"
        end

        def find_by_ids(params = nil)
          case orm
          when :activerecord then "#{klass_name}.where(#{klass_name}.primary_key => #{params})"
          when :sequel then "#{klass_name}.where(#{klass_name}.primary_key => #{params}).all"
          when :mongoid then "#{klass_name}.in(_id: #{params})"
          else raise OrmError, "Adapter #{orm} is not yet supported!"
          end
        end

        # On Sequel in one transaction, so an error part-way through deletes nothing.
        def multiple_destroy(params = nil)
          destroyed = "#{params}.map(&:destroy).all?"
          orm == :sequel ? "#{klass_name}.db.transaction { #{destroyed} }" : destroyed
        end

        def has_error(field)
          case orm
          when :sequel then "@#{name_singular}.errors.key?(:#{field}) && @#{name_singular}.errors[:#{field}].count > 0"
          else "@#{name_singular}.errors.include?(:#{field})"
          end
        end

        # Whether the column holds BigDecimal values: Active Record and Sequel report :decimal,
        # Mongoid the class BigDecimal.
        def decimal?(type)
          %i[decimal bigdecimal].include?(type_name(type))
        end

        private

        def excluded_columns
          names = ['created_at', 'updated_at', orm == :mongoid ? '_id' : 'id']
          key_source == :form ? names : names << key_name
        end

        def uneditable_type?(type)
          UNEDITABLE_TYPES.fetch(orm).match?(type.to_s)
        end

        # Whether the model maps the column's values to names: an Active Record enum, or a Sequel
        # enum plugin column whose reader returns the name.
        # ceiling: Sequel's plugin keeps no public list of its columns, so this reads the module it
        # defines the readers in; if that changes, enum columns get number inputs again.
        def enum?(column_name)
          return false unless @klass

          case orm
          when :activerecord
            @klass.respond_to?(:defined_enums) && @klass.defined_enums.key?(column_name.to_s)
          when :sequel
            @klass.ancestors.any? do |ancestor|
              readers = ancestor.instance_variable_get(:@enum_methods) if ancestor.is_a?(Class)
              readers&.method_defined?(column_name)
            end
          else false
          end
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
              type = schema[:type] || (:text if /\A(?:long|tiny)text\b/i.match?(schema[:db_type].to_s))
              type = nil if schema[:db_type].to_s.end_with?('[]')
              type = nil if @klass.instance_variable_get(:@column_encryption_metadata)&.key?(column.name)
            end
          end
          type && type_name(type)
        end

        # A column's type as a lowercase symbol: Active Record and Sequel give a symbol, Mongoid a
        # class (BigDecimal => :bigdecimal, Mongoid::Boolean => :boolean).
        def type_name(type)
          return :string if type.nil?
          type.is_a?(Symbol) ? type : Padrino::Inflections.demodulize(type).downcase.to_sym
        end

        def ar_column_nullable?(column_name)
          return true unless @klass

          col = @klass.respond_to?(:columns_hash) ? @klass.columns_hash[column_name.to_s] : nil
          return false if col && !col.null

          !ar_presence_validated?(column_name)
        end

        def ar_presence_validated?(attr_name)
          return false unless @klass.respond_to?(:validators_on)

          @klass.validators_on(attr_name.to_sym).any? do |v|
            v.class.name.to_s.end_with?('PresenceValidator') &&
              v.options[:if].nil? && v.options[:unless].nil? && v.options[:on].nil?
          end
        end

        # Whether the column links to another record, also through an association no menu can offer, or holds the
        # type of a polymorphic one. An association that can't be described counts as no link.
        def foreign_key?(name)
          links = case orm
                  when :activerecord
                    @klass.respond_to?(:reflect_on_all_associations) ? @klass.reflect_on_all_associations(:belongs_to) : []
                  when :sequel
                    @klass.respond_to?(:association_reflections) ? @klass.association_reflections.values.select { |ref| ref[:type] == :many_to_one } : []
                  when :mongoid
                    @klass.respond_to?(:relations) ? @klass.relations.values.select { |rel| rel.class.name.to_s.end_with?('BelongsTo') } : []
                  else
                    []
                  end
          links.any? do |link|
            keys = orm == :sequel ? [link[:key]] : [link.foreign_key]
            keys << (orm == :mongoid ? link.inverse_type : link.foreign_type) if link.respond_to?(:polymorphic?) && link.polymorphic?
            keys.flatten.compact.map(&:to_s).include?(name)
          rescue StandardError
            false
          end
        end

        def belongs_to_association(column)
          return nil unless @klass

          col_name = column.name.to_s
          case orm
          when :activerecord
            return nil unless @klass.respond_to?(:reflect_on_all_associations)

            assoc = @klass.reflect_on_all_associations(:belongs_to).find do |ref|
              !ref.options[:polymorphic] && !ref.foreign_key.is_a?(Array) && ref.foreign_key.to_s == col_name
            end
            return nil unless assoc

            target = resolve_assoc_class { assoc.klass }
            return nil unless target&.name && defined?(ActiveRecord::Base) && target < ActiveRecord::Base

            target_pk = target.primary_key
            return nil if target_pk.nil? || target_pk.is_a?(Array)
            return nil if assoc.options[:primary_key] && assoc.options[:primary_key].to_s != target_pk.to_s

            optional = if assoc.options.key?(:optional)
                         assoc.options[:optional] ? true : false
                       elsif assoc.options.key?(:required)
                         !assoc.options[:required]
                       else
                         ar_column_nullable?(col_name) && !ar_presence_validated?(assoc.name)
                       end
            { key_type: column.type, target_class_name: target.name, optional: optional, fallback_type: field_type(column.type) }
          when :sequel
            return nil unless @klass.respond_to?(:association_reflections)

            ref = @klass.association_reflections.values.find do |r|
              r[:type] == :many_to_one && !r[:key].is_a?(Array) && r[:key].to_s == col_name
            end
            return nil unless ref

            target = resolve_assoc_class { ref.associated_class }
            return nil unless target&.name && defined?(Sequel::Model) && target < Sequel::Model

            target_pk = target.primary_key
            assoc_pk = ref.primary_key
            return nil if target_pk.nil? || target_pk.is_a?(Array) || assoc_pk.nil? || assoc_pk.is_a?(Array)
            return nil unless assoc_pk.to_s == target_pk.to_s

            schema = @klass.respond_to?(:db_schema) ? @klass.db_schema[col_name.to_sym] : nil
            optional = schema ? (schema[:allow_null] != false) : true
            { key_type: column.type, target_class_name: target.name, optional: optional, fallback_type: field_type(column.type) }
          when :mongoid
            return nil unless @klass.respond_to?(:relations)

            rel = @klass.relations.values.find do |r|
              r.class.name.to_s.end_with?('BelongsTo') && !(r.respond_to?(:polymorphic?) && r.polymorphic?) && r.foreign_key.to_s == col_name
            end
            return nil unless rel

            target = resolve_assoc_class { rel.klass }
            return nil unless target&.name && defined?(Mongoid::Document) && target.ancestors.include?(Mongoid::Document)

            assoc_pk = rel.respond_to?(:primary_key) ? rel.primary_key : '_id'
            return nil if assoc_pk && assoc_pk.to_s != '_id'

            optional = if rel.options.key?(:optional)
                         rel.options[:optional] ? true : false
                       elsif defined?(Mongoid) && Mongoid.respond_to?(:belongs_to_required_by_default)
                         !Mongoid.belongs_to_required_by_default
                       else
                         false
                       end
            { key_type: target.fields['_id'].type, target_class_name: target.name, optional: optional, fallback_type: field_type(column.type) }
          end
        # A model that can't describe its link keeps a plain input instead of stopping the generator.
        rescue StandardError
          nil
        end

        def resolve_assoc_class
          klass = yield
          klass if klass.is_a?(Class)
        rescue StandardError
          nil
        end

        # Returns nil when the model is not defined. A model that failed to load keeps its error in
        # @load_error, whether looking it up raised it or loading the project (config/boot.rb) did.
        def load_klass
          @klass_name.constantize
        rescue StandardError => e
          missing = Padrino::Admin.missing_constant?(e, @klass_name)
          @load_error = missing ? Padrino::Generators.boot_error : e
          @boot_failed = missing && !@load_error.nil?
          nil
        end
      end
    end
  end
end
