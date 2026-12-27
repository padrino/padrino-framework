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
        FRACTIONAL_TYPES = %i[float decimal bigdecimal decimal128].freeze

        # Column types a text field can't hold: bytes, JSON, hashes and lists. Sequel gives JSON, hstore and
        # arrays a type only with the extension that converts them; without it they are plain text. Mongoid gives
        # Object to a field that can hold anything: a json field of padrino g model, or one declared without a type.
        UNEDITABLE_TYPES = {
          activerecord: /\A(binary|jsonb?|hstore)\z/,
          sequel: /\A(blob|jsonb?|hstore|\w+_array)\z/,
          mongoid: /\A(BSON::Binary|Hash|Array|Set|Object)\z/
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
          unless base.nil? || @klass.ancestors.any? { |mod| mod.name == base }
            raise OrmError, "Model '#{klass_name}' is not based on #{base} but the project orm is #{orm}!\nCheck the orm in your .components file."
          end

          begin
            found = columns
          rescue StandardError => e
            raise if e.is_a?(OrmError)

            reason = "#{e.class}: #{e.message}"
          end
          # Sequel can do without the table.
          reason ||= 'It has none.' if found&.empty? && orm != :mongoid
          raise OrmError, "The columns of '#{klass_name}' could not be read!\n#{reason}\nPerhaps you would like to run 'bundle exec rake db:migrate' first?" if reason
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
          if (schema[:auto_increment] || schema[:default]) && !info&.foreign_keys&.include?(key_name)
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

        def text_editable?(name)
          column = columns.find { |candidate| candidate.name.to_s == name.to_s }
          # Mongoid gives a link's key the type Object too, and it is an id.
          return true if column.nil? || (column.respond_to?(:foreign_key?) && column.foreign_key? && column.type == Object)

          uneditable = uneditable_type?(column.type) || (column.respond_to?(:array) && column.array)
          # With given columns the model's table may not exist yet, as when padrino g admin runs before the migration.
          return !uneditable && !(orm == :sequel && serialized_by_sequel?(name)) if orm != :activerecord || @given_columns

          # The model can read a text column as a list, or a JSON column as a string.
          type = @klass.type_for_attribute(name.to_s)
          # A PostgreSQL array has a delimiter, a column with `serialize :settings, coder: JSON` a coder.
          return false if uneditable_type?(type.type) || type.respond_to?(:delimiter) || type.respond_to?(:coder)

          !uneditable || %i[string text].include?(type.type)
        end

        # Whether Sequel's serialization plugin reads the text column +name+ as a list or a hash.
        def serialized_by_sequel?(name)
          klass.respond_to?(:deserialization_map) && klass.deserialization_map.key?(name.to_sym)
        end

        # The columns a generated form has fields for.
        def form_columns
          column_fields.select { |column| text_editable?(column[:name]) }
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
          @column_fields ||= columns.reject { |column| excluded_columns.include?(column.name.to_s) }.flat_map { |column| fields_of(column) }
        end

        def all
          "#{klass_name}.all"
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

        # On Sequel in one transaction, so a refusal or an error part-way through deletes nothing.
        def multiple_destroy(params = nil)
          destroyed = "#{params}.map(&:destroy).all?"
          destroyed = "#{klass_name}.db.transaction(savepoint: true) { #{destroyed} || raise(Sequel::Rollback) }" if orm == :sequel
          "#{params}.any? && #{destroyed}"
        end

        def has_error(field)
          case orm
          when :sequel then "@#{name_singular}.errors.key?(:#{field}) && @#{name_singular}.errors[:#{field}].count > 0"
          else "@#{name_singular}.errors.include?(:#{field})"
          end
        end

        # Whether the column holds BigDecimal values: Active Record and Sequel report :decimal,
        # Mongoid the class BigDecimal or BSON::Decimal128.
        def decimal?(type)
          %i[decimal bigdecimal decimal128].include?(type_name(type))
        end

        private

        # What the model says about itself, or nil without one.
        def info
          @info ||= (ModelInfo.new(@klass) if @klass)
        end

        # The fields a form has for the column.
        def fields_of(column)
          input = field_type(column.type)
          if enum?(column.name)
            # An enum reads back as its name. Active Record takes the name back; Sequel doesn't, so its form
            # holds the stored value. A number input can't hold a name, nor a check box an unset value.
            value = "value: f.object[:#{column.name}].to_s" if orm == :sequel
            input = :text_field unless value && input == :number_field
          end
          # A number input takes only whole numbers unless its step allows fractions.
          step = 'any' if input == :number_field && FRACTIONAL_TYPES.include?(type_name(column.type))
          [{ name: column.name, field_type: input, step: step, value: value, key: column.name.to_s == key_name }]
        end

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

        # A column's type as a lowercase symbol: Active Record and Sequel give a symbol, Mongoid a
        # class (BigDecimal => :bigdecimal, Mongoid::Boolean => :boolean).
        def type_name(type)
          return :string if type.nil?
          type.is_a?(Symbol) ? type : Padrino::Inflections.demodulize(type).downcase.to_sym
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
