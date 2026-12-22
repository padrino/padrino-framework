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

        # Column types whose values a plain text input cannot edit without losing or corrupting data.
        UNEDITABLE_TYPES = %i[binary blob json jsonb hstore hash array set].freeze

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

        # Whether a text box can hold the column's value: saving one over bytes, a hash or a list loses it.
        def text_editable?(name)
          column = columns.find { |candidate| candidate.name.to_s == name.to_s }
          return true if column.nil?

          type = type_name(column.type)
          !UNEDITABLE_TYPES.include?(type) &&
            !type.to_s.end_with?('_array') &&
            !(column.respond_to?(:array) && column.array) &&
            !serialized_column?(name)
        end

        # Columns left out of the form that are NOT NULL without a default or have a presence
        # validation, so the generator can warn that saving may fail until the form handles them.
        def required_uneditable_columns
          column_fields.reject { |column| text_editable?(column[:name]) }
                       .map { |column| column[:name].to_s }
                       .select { |name| required_column?(name) }
        end

        def columns
          @columns ||=
            case orm
            when :activerecord then @klass.columns
            when :mongoid      then @klass.fields.values.reject { |col| %w[_id _type].include?(col.name) }
            when :sequel       then @klass.db_schema.map { |k, v| Column.new(k, sequel_column_type(v)) }
            else raise OrmError, "Adapter #{orm} is not yet supported!"
            end
        end

        def column_fields
          excluded_columns = %w[created_at updated_at] << (orm == :mongoid ? '_id' : 'id')
          column_fields    = columns.dup
          column_fields.reject! { |column| excluded_columns.include?(column.name.to_s) }
          @column_fields ||= column_fields.map do |column|
            # An enum reads back as its name, which a number input can't hold.
            input = enum?(column.name) ? :text_field : field_type(column.type)
            # A number input takes only whole numbers unless its step allows fractions.
            step = 'any' if input == :number_field && FRACTIONAL_TYPES.include?(type_name(column.type))
            { name: column.name, field_type: input, step: step }
          end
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
          when :sequel then "#{klass_name}.where(id: #{params})"
          when :activerecord, :mongoid then "#{klass_name}.find(#{params})"
          else raise OrmError, "Adapter #{orm} is not yet supported!"
          end
        end

        def multiple_destroy(params = nil)
          case orm
          when :sequel then "#{params}.destroy"
          when :mongoid then "#{params}.each(&:destroy)"
          else "#{klass_name}.destroy #{params}"
          end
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

        def sequel_column_type(schema)
          db_type = schema[:db_type].to_s
          return :text if db_type =~ /\Atext\b/i && !db_type.end_with?('[]')
          return schema[:type] if schema[:type]

          case db_type
          when /\A(jsonb?|hstore)\z/i then Regexp.last_match(1).downcase.to_sym
          when /\[\]\z/ then :array
          end
        end

        def serialized_column?(name)
          return false unless @klass

          case orm
          when :activerecord
            @klass.respond_to?(:type_for_attribute) &&
              defined?(::ActiveRecord::Type::Serialized) &&
              @klass.type_for_attribute(name.to_s).is_a?(::ActiveRecord::Type::Serialized)
          when :sequel
            @klass.respond_to?(:serialization_map) && @klass.serialization_map.key?(name.to_sym)
          else false
          end
        end

        def required_column?(name)
          return true if presence_validated?(name)

          case orm
          when :activerecord
            col = columns.find { |candidate| candidate.name.to_s == name.to_s }
            !col.nil? && col.respond_to?(:null) && col.null == false && col.default.nil? &&
              (!col.respond_to?(:default_function) || col.default_function.nil?)
          when :sequel
            schema = @klass.respond_to?(:db_schema) ? @klass.db_schema[name.to_sym] : nil
            !schema.nil? && schema[:allow_null] == false && schema[:default].nil? && schema[:callable_default].nil?
          else false
          end
        end

        def presence_validated?(name)
          return false unless @klass&.respond_to?(:validators_on)

          @klass.validators_on(name.to_sym).any? { |validator| validator.respond_to?(:kind) && validator.kind == :presence }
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
