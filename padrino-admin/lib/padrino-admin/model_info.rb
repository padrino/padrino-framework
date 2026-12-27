module Padrino
  module Admin
    ##
    # What a model says about its columns, its links to other models and its validations, on Active Record, Sequel
    # and Mongoid alike. A model that can't describe something counts as not having it, and so does a class of none
    # of them, whose +orm+ is nil.
    #
    # @api private
    #
    class ModelInfo
      # What a has_many can set and still give every record that points at its owner.
      UNFILTERED_SCOPE = %i[order includes preload].freeze
      FILTERING_OPTIONS = %i[conditions dataset limit].freeze
      # What makes a validation apply only sometimes.
      CONDITIONS = %i[if unless on except_on allow_nil allow_blank allow_missing].freeze
      # An enum with more names than this gets a menu instead of a link or a button for each.
      FEW_NAMES = 6
      UUID = /\A\h{8}(-\h{4}){3}-\h{12}\z/.freeze
      # The end of the name of a column whose numbers aren't amounts, such as customer_id, zip_code or year.
      PLAIN_NUMBER = /(?:(?:\A|_)(?:id|year|zip|number|position|phone)|code)\z/i.freeze
      # How many bytes a text of MySQL keeps. Its other types, and those of other databases, count characters.
      MYSQL_TEXTS = { 'tinytext' => 255, 'text' => 65_535, 'mediumtext' => 16_777_215 }.freeze
      # The types of the columns that hold a date, a time or both.
      TIMES = %w[date datetime time timestamp timestamptz timewithzone].freeze
      NUMBERS = %w[integer decimal bigdecimal decimal128 float].freeze
      # A date, a time or both, as the fields of a form send them. The ORMs read a date out of "2026-01-15 or so" too.
      TIME_TEXT = /\A(?:\d{4}-\d\d?-\d\d?)?(?:(?:\A|[T ])\d\d?:\d\d(?::\d\d(?:\.\d+)?)?(?: ?(?:Z|UTC|[+-]\d\d:?\d\d))?)?\z/.freeze
      # How long a number can be: a column can be declared with 1000 digits on PostgreSQL, and has fewer elsewhere.
      LONGEST_NUMBER = 1002
      private_constant :UNFILTERED_SCOPE, :FILTERING_OPTIONS, :CONDITIONS, :UUID, :MYSQL_TEXTS, :TIMES, :NUMBERS, :TIME_TEXT, :LONGEST_NUMBER

      # The records of +model+ whose +column+ points at the owner of the association +name+.
      Children = Struct.new(:name, :model, :column)
      # The records of +model+ that point at an owner through its has_many or has_one +name+. They hold the owner's
      # +owner_key+ in +column+ and, when they can point at several kinds of records, its kind as +type+ says. +query+
      # finds those of one owner when the association has conditions of its own.
      Dependents = Struct.new(:name, :model, :column, :type, :owner_key, :query) do
        # How many point at the +owners+, as {Records#count}.
        def count(owners)
          return Records.total(owners.map { |owner| Records.of(query.call(owner)).count }) if query

          keys = owners.map { |owner| ModelInfo.new(owner.class).value(owner, owner_key) }.compact
          Records.of(model).where({ column => keys }.merge(type || {})).count
        end
      end

      # The ORM of +model+: :activerecord, :sequel, :mongoid or nil.
      def self.orm(model)
        if defined?(ActiveRecord::Base) && model < ActiveRecord::Base
          :activerecord
        elsif defined?(Sequel::Model) && model < Sequel::Model
          :sequel
        elsif defined?(Mongoid::Document) && model.include?(Mongoid::Document)
          :mongoid
        end
      end

      attr_reader :model, :orm

      def initialize(model)
        @model = model
        @orm = ModelInfo.orm(model)
        @kinds = {}
        @readers = {}
        @links = {}
      end

      # The name of the column that holds the key of a record, a list of names, or nil without a key.
      def key
        return '_id' if orm == :mongoid
        return 'id' if orm.nil?

        key = model.primary_key
        key.is_a?(Array) ? key.map(&:to_s) : key&.to_s
      end

      # The names of the columns.
      def columns
        case orm
        when :activerecord then model.column_names
        when :sequel then model.columns.map(&:to_s)
        when :mongoid then model.fields.keys | ['id'] # another name of _id
        end
      end

      # The value of a column, or of another reader, of +record+.
      def value(record, name)
        reader?(name) ? record.public_send(name) : record[name.to_sym]
      end

      # Whether the record's method +name+ is what reads that column. Sequel defines none for a column with the name of a
      # public method that every model has: there, reading a column called method would call that one. Its own +id+
      # reads the column.
      def reader?(name)
        @readers.fetch(name.to_s) do |column|
          @readers[column] = orm != :sequel || column == 'id' || !columns.include?(column) || sequel_reader?(column)
        end
      end

      # What the values of +column+ are when they don't say it themselves: an :enum, a :boolean, a :link to a record,
      # a time of day (:clock), or nil.
      def kind(column)
        @kinds.fetch(column.to_s) do |name|
          @kinds[name] = if enum?(name) then :enum
                         elsif type_name(name) == 'boolean' then :boolean
                         elsif link(name) then :link
                         elsif clock?(name) then :clock
                         end
        end
      end

      ##
      # Whether the model maps the column's values to names: an Active Record enum, or a Sequel
      # enum plugin column whose reader returns the name.
      #
      def enum?(column)
        case orm
        when :activerecord then model.respond_to?(:defined_enums) && model.defined_enums.key?(column.to_s)
        when :sequel then !sequel_enum_methods(column).nil?
        else false
        end
      end

      ##
      # The names of the values of an enum column, each with the value a query finds it by; none for another column.
      #
      def enum_values(column)
        return {} unless enum?(column)
        return model.defined_enums[column.to_s].keys.to_h { |name| [name, name] } if orm == :activerecord

        # The plugin keeps no list, but defines a method for each name that sets its value, such as "paid!".
        methods = sequel_enum_methods(column)
        pairs = methods.instance_methods(false).grep(/!\z/).map do |setter|
          record = model.call({})
          methods.instance_method(setter).bind_call(record)
          [record.public_send(column).to_s, record[column.to_sym]]
        end
        pairs.reject { |_, value| value.nil? }.sort { |(_, one), (_, other)| (one <=> other) || 0 }.to_h
      end

      # The name of the value that the database holds in an enum column, or nil for one the model has no name for.
      def enum_name(column, value)
        return model.type_for_attribute(column.to_s).deserialize(value) if orm == :activerecord

        enum_values(column).key(value)
      end

      # The names of an enum that says where a record stands, when there are few enough to show each; else none.
      def state_names(column)
        names = column && kind(column) == :enum ? enum_values(column).keys : []
        names.size.between?(2, FEW_NAMES) ? names : []
      end

      # Whether a form can set the column of a new record. Sequel has columns that it can't, such as a key.
      def settable?(column)
        orm != :sequel || model.setter_methods.include?("#{column}=")
      end

      # Whether the column stays as it was when the record was made: the key, and what the model keeps so.
      def fixed?(column)
        [key].flatten.include?(column.to_s) || (model.respond_to?(:readonly_attributes) && model.readonly_attributes.include?(column.to_s))
      end

      # Whether a form can change the column of any record.
      def writable?(column)
        settable?(column) && !fixed?(column)
      end

      def nullable?(column)
        case orm
        when :activerecord then model.columns_hash[column.to_s]&.null != false
        when :sequel then model.db_schema.dig(column.to_sym, :allow_null) != false
        else true
        end
      end

      # Whether a record can be made without a value for the column: it takes none, or the database fills it in.
      def optional?(column)
        return true if nullable?(column)

        case orm
        when :activerecord then !(model.columns_hash[column.to_s].default || model.columns_hash[column.to_s].default_function).nil?
        when :sequel then !model.db_schema.dig(column.to_sym, :default).nil?
        end
      end

      ##
      # Whether the model refuses a blank +column+ in every case. A validation written as a method, or with a
      # condition, doesn't count.
      #
      def required?(column)
        names = error_names(column)
        rules = if model.respond_to?(:validators_on)
                  model.validators_on(*names).map { |validator| [validator.kind, validator.options] }
                elsif model.respond_to?(:validation_reflections) # Sequel's validation_class_methods plugin
                  model.validation_reflections.values_at(*names).compact.flatten(1)
                else
                  []
                end
        rules.any? do |kind, options|
          # Active Record's own check of a required link has a condition that a blank one always meets.
          %i[presence numericality].include?(kind) && (options[:message] == :required || CONDITIONS.none? { |condition| options[condition] })
        end
      end

      # Whether a record that was added later has a higher key.
      def keys_count_up?
        key.is_a?(String) && %w[integer objectid].include?(type_name(key))
      end

      # Whether the model says when a record was created, and gives its keys in that order.
      def dated?
        keys_count_up? && TIMES.include?(type_name('created_at'))
      end

      # The name of the time zone that the ORM reads a text for +column+ in, or nil for a column without one.
      def time_zone(column)
        now = Time.now.strftime('%Y-%m-%dT%H:%M:%S')
        time = orm == :mongoid ? (Time.zone if Time.respond_to?(:zone))&.now || Time.now : read(column, now)
        time.respond_to?(:time_zone) ? time.time_zone.name : (time.strftime('%Z') if time.respond_to?(:strftime))
      end

      # How many digits the column keeps, and how many of them are decimals; nil for what it says nothing about.
      def size(column)
        case orm
        when :activerecord then model.columns_hash[column.to_s]&.then { |found| [found.precision, found.scale] }
        when :sequel then db_type(column)[/\(\s*(\d+(\s*,\s*\d+)?)\s*\)/, 1]&.split(',')&.map(&:to_i)
        end || []
      end

      # The name of the column that says which class a record is of, or nil.
      def inheritance_column
        case orm
        when :activerecord then model.inheritance_column
        when :sequel then (model.sti_key if model.respond_to?(:sti_key))&.to_s
        end
      end

      # The name of the column that says whether somebody else saved the record meanwhile, or nil.
      def locking_column
        case orm
        when :activerecord then model.locking_column if model.locking_enabled?
        when :sequel then (model.lock_column if model.respond_to?(:lock_column))&.to_s
        end
      end

      # The kind of the column's values in lower case, such as "integer": Mongoid's types are classes.
      def type_name(column)
        type = case orm
               when :activerecord then model.type_for_attribute(column.to_s).type
               when :sequel then sequel_type(column)
               when :mongoid then model.fields[column.to_s]&.type
               end
        Padrino::Inflections.demodulize(type).downcase
      end

      # What box a form has for the column (see {Generators::Orm#columns}), by what the database holds: a type of the
      # model's own isn't asked. One of several lines is :text, and one of a single line has no name.
      def box(column)
        type = orm == :activerecord && model.columns_hash[column.to_s] ? model.columns_hash[column.to_s].type.to_s : type_name(column)
        return :text if orm == :sequel ? db_type(column).start_with?('text') : type == 'text'
        return :time if TIMES.include?(type)
        return :number if NUMBERS.include?(type)

        :boolean if type == 'boolean'
      end

      # Whether the column takes any text, so that a blank is a value of its own there. So does an attribute without a
      # column, or one with a type of the model's own, which reads the text.
      def text?(column)
        return false if measure?(column)
        return true if orm == :mongoid || (orm == :activerecord && type_name(column) != model.columns_hash[column.to_s]&.type.to_s)

        type = db_type(column)
        type.empty? || (type.match?(/\A[a-z ]*(?:char|text|clob|string|binary|blob|bytea)/) && !type.end_with?('[]'))
      end

      # Whether the column is for numbers or dates.
      def measure?(column)
        time?(column) || NUMBERS.include?(type_name(column))
      end

      # Whether the column is for dates or times.
      def time?(column)
        TIMES.include?(type_name(column))
      end

      ##
      # Whether +text+ is one that the column could hold: most databases refuse bytes that aren't UTF-8, and some a null
      # character, and it can take minutes to read a number of millions of digits.
      #
      def readable?(column, text)
        text.valid_encoding? && !text.include?("\0") && !(measure?(column) && text.length > LONGEST_NUMBER)
      end

      ##
      # Whether +text+ says something that the column can hold. An ORM may read "12a" as 12, 31 February as nothing or
      # 3 March and half a UUID as nothing, and a database can refuse what is too large.
      # ceiling: of a FLOAT(4) and a TIMESTAMP of MySQL it takes more than they hold, and the database raises.
      #
      def holds?(column, text)
        return false unless readable?(column, text)

        case type_name(column)
        when 'integer' then holds_integer?(column, Integer(text, 10))
        when 'decimal', 'bigdecimal' then holds_decimal?(BigDecimal(text), *size(column)) && !read(column, text).nil?
        when 'decimal128' then BigDecimal(text).finite? && !read(column, text).nil?
        when 'float' then BigDecimal(text).to_f.finite?
        when *TIMES
          value = read(column, text)
          day = Date._parse(text).values_at(:year, :mon, :mday)
          TIME_TEXT.match?(text) && !value.nil? && (day.include?(nil) || Date.valid_date?(*day)) && (!value.respond_to?(:year) || value.year.between?(1, 9999))
        when 'boolean' then true
        else text?(column) || (!read(column, text).nil? && castable?(column, text))
        end
      rescue ArgumentError, TypeError, RangeError, EncodingError
        false
      end

      # What to set for a +text+ that the column {#holds?}: Mongoid would store that of a Decimal128 as text.
      def typed(column, text)
        type_name(column) == 'decimal128' ? read(column, text) : text
      end

      ##
      # How many characters of +value+ the column holds, or nil when it holds them all. A database drops spaces at
      # the end that don't fit, without an error.
      #
      def max_length(column, value)
        return if !value.is_a?(String) || enum?(column)

        type = db_type(column)
        max = type[/char[a-z ]*\((\d+)\)\z/, 1]&.to_i
        bytes = MYSQL_TEXTS[type]
        max = value.byteslice(0, bytes).scrub('').size if bytes && value.bytesize > bytes && mysql?
        max if max && !value[max..].to_s.delete(' ').empty?
      end

      ##
      # The value that +text+ stands for in a column that holds a key, or nil for a text that isn't exactly
      # one: a database, or its ORM, may read "58abc" as 58, or refuse to compare it.
      #
      def cast(column, text)
        return if !readable?(column, text) || (orm == :sequel && db_type(column) == 'uuid' && !UUID.match?(text))

        value = read(column, text)
        return if value.is_a?(Integer) && value.bit_length > 63

        value if value.to_s.casecmp?(text)
      rescue StandardError
        nil
      end

      ##
      # The model that +column+ links to by its key, or nil: also for a link that is polymorphic, has several columns,
      # points at another column than the key, or names no model.
      #
      def link(column)
        @links.fetch(column.to_s) { |name| @links[name] = find_link(name) }
      end

      # Whether a foreign key in the database would refuse the +key+ in this column: the table that the column links to has
      # no such row. Like a foreign key it doesn't ask the models, so a row that a scope hides counts too, and it says
      # nothing (nil) about what no foreign key can stand for: a link to several kinds of records, or to one outside the
      # database.
      def broken_key?(column, key)
        tables = all_belongs_to.select { |reflection| single_key(reflection) == column.to_s }.map { |reflection| linked_table(reflection) }
        found = tables.map { |rows, name| row?(rows, name, key) if rows }
        return false if found.any?

        true unless found.empty? || found.include?(nil)
      end

      # The columns that hold a link to one other record, by the name of the association.
      # ceiling: leaves out links of several columns or to several kinds of records; they need the type beside the id.
      def link_columns
        @link_columns ||= belongs_to.to_h { |reflection| [(orm == :sequel ? reflection[:name] : reflection.name).to_sym, single_key(reflection)] }.compact
      end

      # Every column of the links to other records, also those {#link} leaves out and the type of a polymorphic one.
      def foreign_keys
        @foreign_keys ||= all_belongs_to.flat_map do |reflection|
          next reflection[:key] if orm == :sequel

          type = orm == :mongoid ? reflection.inverse_type : reflection.foreign_type if reflection.polymorphic?
          [reflection.foreign_key, type]
        rescue StandardError # one that can't be described
          nil
        end.flatten.compact.map(&:to_s)
      end

      # Whether a form can offer the column's values in a menu: the names of an enum, yes, no and none, or the keys of a
      # link when each has one text form and a blank is none.
      def menu?(column)
        case kind(column)
        when :enum then true
        when :boolean then nullable?(column)
        when :link
          target = ModelInfo.new(link(column))
          %w[integer uuid objectid].include?(target.type_name(target.key))
        else false
        end
      end

      # The names that errors and validations of +column+ can have: its own, and those of the links it holds.
      def error_names(column)
        [column.to_sym, *link_columns.select { |_, key| key == column.to_s }.keys].uniq
      end

      ##
      # The has_many and one_to_many associations of the model that a list of the other model can show,
      # filtered by one column: not one through another, polymorphic, or with conditions of its own.
      #
      def children
        return [] unless key.is_a?(String)

        found = has_many.filter_map do |name, reflection|
          target = target_of(reflection)
          column = single_key(reflection)
          next unless column && points_at?(reflection, key) && whole?(reflection) && ModelInfo.new(target).link(column)

          Children.new(name.to_s, target, column)
        rescue StandardError
          nil
        end
        found.uniq { |children| [children.model, children.column] }
      end

      ##
      # The Dependents of each has_many, has_one, one_to_many and one_to_one of the model.
      # ceiling: not one through another or, on Mongoid, one with conditions of its own.
      #
      def dependents
        return @dependents if @dependents

        found = has_many.merge(has_one).filter_map do |name, reflection|
          target = target_of(reflection)
          column = single_key(reflection)
          next unless target && column

          owner_key = orm == :activerecord ? reflection.active_record_primary_key : reflection.primary_key
          next if owner_key.is_a?(Array)

          type = { reflection.type.to_s => orm == :activerecord ? model.polymorphic_name : model.name } if orm != :sequel && reflection.options[:as]
          query = own_query(name, reflection) unless whole?(reflection)
          next unless query || whole?(reflection)

          Dependents.new(name.to_s, target, column, type, owner_key.to_s, query)
        rescue StandardError
          nil
        end
        # Several can give the same records, such as all comments and the latest.
        @dependents = found.group_by { |one| [one.model, one.column, one.type, one.owner_key] }.flat_map do |_, same|
          same.reject(&:query).first(1).then { |whole| whole.empty? ? same : whole }
        end
      end

      private

      # All rows of the table that a link points into, and the column there that holds its keys; nil without such a table.
      def linked_table(reflection)
        return if orm != :sequel && reflection.polymorphic?

        target = target_of(reflection)
        return if target.nil? || ModelInfo.orm(target) != orm

        rows, name =
          case orm
          when :activerecord then [target.unscoped.unscope(where: target.inheritance_column.to_s), reflection.association_primary_key]
          when :sequel then [target.db.from(target.dataset.first_source_table), reflection.primary_key]
          else [target.unscoped, reflection.primary_key]
          end
        [rows, name.to_sym] if name.is_a?(String) || name.is_a?(Symbol)
      rescue StandardError # a model that doesn't exist, or has no key
        nil
      end

      # Whether a row has the +key+. Nil if it can't be told, as for a dataset that isn't a table, or as the row that
      # the database found has another key: MySQL finds 12 by "12a", which Sequel leaves as it is.
      def row?(rows, name, key)
        rows = rows.where(name => key)
        found = orm == :sequel ? rows.get(name) : rows.limit(1).pluck(name).first
        return false if found.nil?

        true if found == key || found.to_s.casecmp?(key.to_s)
      rescue StandardError
        nil
      end

      # Whether the column holds a time of day, which the ORM can give with a date that means nothing.
      def clock?(column)
        orm != :mongoid && type_name(column) == 'time'
      end

      # The database's own name for the column's type, such as "character varying(20)".
      def db_type(column)
        sql_type(column).downcase
      end

      # Sequel has no type for a time of day that says how many digits its seconds have, such as time(3).
      def sequel_type(column)
        model.db_schema.dig(column.to_sym, :type) || (:time if /\Atime\b/.match?(db_type(column)))
      end

      def sql_type(column)
        case orm
        when :activerecord then model.columns_hash[column.to_s]&.sql_type
        when :sequel then model.db_schema.dig(column.to_sym, :db_type)
        end.to_s
      end

      # Whether the database reads +text+ as a value of the column's type, such as a UUID, an address or an amount of money.
      # ceiling: only PostgreSQL has such types with an error for the rest; elsewhere the save raises, if the database minds.
      def castable?(column, text)
        connection = orm == :sequel ? model.db : model.connection
        return true unless (orm == :sequel ? connection.database_type.to_s : connection.adapter_name).match?(/postg/i)

        ask = "SELECT CAST(#{orm == :sequel ? connection.literal(text) : connection.quote(text)} AS #{sql_type(column)}) IS NULL"
        # In a transaction, as an error would end the one that is open.
        Records.all_or_none(model) { orm == :sequel ? connection.fetch(ask).all : connection.select_value(ask) }
        true
      rescue StandardError => e
        raise unless Records.database_error?(e)

        false
      end

      def mysql?
        orm == :sequel ? model.db.database_type == :mysql : model.connection.adapter_name.match?(/mysql|trilogy/i)
      end

      # What the ORM makes of +text+ for the column, or nil when it raises.
      def read(column, text)
        case orm
        when :activerecord then model.type_for_attribute(column.to_s).cast(text)
        when :sequel then model.db.typecast_value(sequel_type(column), text)
        when :mongoid
          field = model.fields[column.to_s]
          type_name(column) == 'decimal128' ? field.type.new(text) : field.mongoize(text)
        end
      rescue StandardError
        nil
      end

      def holds_integer?(column, number)
        # Active Record raises for one out of the column's range.
        model.type_for_attribute(column.to_s).serialize(number) if orm == :activerecord
        limits = orm == :sequel ? model.db_schema[column.to_sym] : {}
        number.between?(limits[:min_value] || -2**63, limits[:max_value] || (2**63) - 1)
      end

      # MongoDB keeps 34 digits; so does, here, a column that doesn't say how many it keeps.
      def holds_decimal?(number, precision = nil, scale = nil)
        return false unless number.finite? && number.exponent.abs <= 34
        return number.split[1].length <= 34 unless precision

        number.round(scale.to_i).abs < 10**(precision - scale.to_i)
      end

      # A method of the project counts, wherever it is. One that a plugin such as enum makes for the column calls the one
      # it replaces: the one that Sequel made for the column, also when Ruby or Sequel have a private one of that name
      # (format), or else a public one of theirs (method).
      def sequel_reader?(column)
        return false unless model.public_method_defined?(column)

        folder = "#{File.dirname(::Sequel.const_source_location(:Model).first)}/"
        method = model.instance_method(column)
        while method
          return true if method.owner.private_method_defined?(column)

          file, = method.source_location # Sequel has names of its own for some of Ruby's, which have none or one in Ruby
          return false if method.owner >= ::Object
          return true if file && !file.start_with?(folder, '<internal:')
          return false if method.owner.name.to_s.match?(/\ASequel::(?:Plugins::|Model(?:::|\z))/)

          method = method.super_method
        end
        true
      end

      # ceiling: Sequel's plugin keeps no public list of its columns, so this reads the module it
      # defines the readers in; if that changes, enum columns get number inputs again.
      # None for a column without a reader: the one of the plugin would call another method.
      def sequel_enum_methods(column)
        return unless reader?(column)

        model.ancestors.each do |ancestor|
          methods = ancestor.instance_variable_get(:@enum_methods) if ancestor.is_a?(Class)
          return methods if methods&.method_defined?(column)
        end
        nil
      end

      def find_link(column)
        reflection = belongs_to.find { |candidate| single_key(candidate) == column }
        target = reflection && target_of(reflection)
        return if target.nil? || target.name.nil?

        info = ModelInfo.new(target)
        target if info.orm == orm && info.key.is_a?(String) && points_at?(reflection, info.key)
      rescue StandardError
        nil
      end

      def belongs_to
        all_belongs_to.reject { |reflection| orm != :sequel && reflection.polymorphic? }
      end

      def all_belongs_to
        case orm
        when :activerecord then model.reflect_on_all_associations(:belongs_to)
        when :sequel then model.association_reflections.values.select { |reflection| reflection[:type] == :many_to_one }
        when :mongoid then model.relations.values.select { |relation| relation.class.name.to_s.end_with?('BelongsTo') }
        else []
        end
      end

      def has_many
        associations(:has_many, :one_to_many, 'HasMany')
      end

      def has_one
        associations(:has_one, :one_to_one, 'HasOne')
      end

      # By name, those of the kind that each ORM calls so.
      def associations(active_record, sequel, mongoid)
        case orm
        when :activerecord then model.reflect_on_all_associations(active_record).to_h { |ref| [ref.name, ref] }
        when :sequel then model.association_reflections.select { |_, ref| ref[:type] == sequel }
        when :mongoid then model.relations.select { |_, rel| rel.class.name.to_s.end_with?(mongoid) }
        else {}
        end
      end

      # The ORM's own query for what one record has through the association, or nil without one.
      def own_query(name, reflection)
        case orm
        when :activerecord then ->(record) { record.association(name).scope } unless reflection.options[:through]
        when :sequel then ->(record) { record.public_send(reflection[:dataset_method]) }
        end
      end

      def target_of(reflection)
        target = orm == :sequel ? reflection.associated_class : reflection.klass
        target if target.is_a?(Class)
      end

      def single_key(reflection)
        key = orm == :sequel ? reflection[:key] : reflection.foreign_key
        key.to_s unless key.nil? || key.is_a?(Array)
      rescue StandardError
        nil
      end

      def points_at?(reflection, primary_key)
        key = orm == :activerecord ? reflection.options[:primary_key] : (reflection.primary_key if reflection.respond_to?(:primary_key))
        return orm != :sequel if key.nil?

        !key.is_a?(Array) && key.to_s == primary_key
      end

      # Whether an association gives every record that points at its owner, whatever its order.
      def whole?(reflection)
        case orm
        when :activerecord
          return false if reflection.options[:through]

          scope = reflection.scope
          scope.nil? || (scope.arity.zero? && (reflection.klass.unscoped.instance_exec(&scope).values.keys - UNFILTERED_SCOPE).empty?)
        when :sequel
          reflection[:block].nil? && (reflection[:orig_opts].keys & FILTERING_OPTIONS).empty?
        when :mongoid
          !reflection.options[:scope]
        end
      end
    end
  end
end
