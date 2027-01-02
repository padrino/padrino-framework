module Padrino
  module Admin
    ##
    # Reads and writes records in the same way on Active Record, Sequel and Mongoid. An instance holds the records of
    # one model, or some of them; what narrows or orders them returns another one.
    #
    # @api private
    #
    class Records
      # Where counting stops.
      COUNT_CAP = 10_000
      LIKE_ESCAPE = '!'.freeze
      private_constant :LIKE_ESCAPE

      class << self
        ##
        # The records of +scope+: a model, or an Active Record relation, a Sequel dataset or a Mongoid criteria.
        #
        def of(scope)
          return new(:sequel, scope, scope.respond_to?(:model) ? scope.model : nil) if defined?(Sequel::Dataset) && scope.is_a?(Sequel::Dataset)

          model = scope.is_a?(Class) ? scope : (scope.klass if scope.respond_to?(:klass))
          orm = ModelInfo.orm(model) if model
          raise ArgumentError, "Unsupported scope for admin_list: #{scope.class}" unless orm

          scope = orm == :sequel ? scope.dataset : scope.all if scope.is_a?(Class)
          new(orm, scope, model)
        end

        def assign(record, values)
          ModelInfo.orm(record.class) == :sequel ? record.set(values) : record.assign_attributes(values)
        end

        def new?(record)
          record.respond_to?(:new?) ? record.new? : record.new_record?
        end

        # Whether +record+ was saved. Its errors say why it wasn't.
        def save(record)
          return !!record.save unless ModelInfo.orm(record.class) == :sequel

          record.db.extension(:error_sql) unless record.db.frozen? # for {.about?}
          return !!record.save(raise_on_failure: false) if new?(record)

          # Without this, saving a form with no changes would count as a failure.
          record.modified!
          !!record.save_changes(raise_on_failure: false)
        end

        def destroy(record)
          ModelInfo.orm(record.class) == :sequel ? record.destroy(raise_on_failure: false) : record.destroy
        rescue StandardError => e
          raise unless error?(e, 'Sequel::NoExistingObject') # it went with one deleted before

          true
        end

        # Whether several records of +model+ are deleted all or none. MongoDB needs more than one server for that.
        def all_or_none?(model)
          ModelInfo.orm(model) != :mongoid
        end

        # Yields in a transaction, which it undoes unless the block returns true: also within one of the app's own.
        def all_or_none(model)
          case ModelInfo.orm(model)
          when :sequel then model.db.transaction(savepoint: true) { yield || raise(Sequel::Rollback) }
          when :activerecord then model.transaction(requires_new: true) { yield || raise(ActiveRecord::Rollback) }
          else yield
          end
        end

        # Whether the database refused a value that must be unique.
        def duplicate?(error)
          error?(error, 'ActiveRecord::RecordNotUnique', 'Sequel::UniqueConstraintViolation') ||
            (error?(error, 'Mongo::Error::OperationFailure') && error.code == 11_000)
        end

        # Whether the database refused a column without a value. Sequel has no class for how MySQL says it of one left out.
        def missing?(error)
          error?(error, 'ActiveRecord::NotNullViolation', 'Sequel::NotNullConstraintViolation') ||
            (error?(error, 'Sequel::DatabaseError') && error.message.include?("doesn't have a default value"))
        end

        # Whether a record wasn't deleted because others still point at it.
        def in_use?(error)
          error?(error, 'ActiveRecord::InvalidForeignKey', 'ActiveRecord::DeleteRestrictionError',
                 'Sequel::ForeignKeyConstraintViolation', 'Mongoid::Errors::DeleteRestriction')
        end

        # Whether the statement that caused +error+ wrote to the table of +record+, and not to another one, as a callback may.
        # An error that doesn't tell counts too.
        def about?(error, record)
          model = record.class
          if ModelInfo.orm(model) == :mongoid
            collection = error.message[/ collection: [^. ]+\.(\S+)/, 1]
            return collection.nil? || collection == record.collection.name
          end

          written = error.sql.to_s[/(?:INTO|UPDATE)\s+(.*)/mi, 1] if error.respond_to?(:sql)
          return true unless written

          return written.start_with?(model.quoted_table_name) unless ModelInfo.orm(model) == :sequel

          tables = model.respond_to?(:cti_tables) ? model.cti_tables : [model.table_name]
          written.start_with?(*tables.map { |table| model.db.literal(table) })
        end

        # Whether +error+ is the database's, not one in the app's own code.
        def database_error?(error)
          error?(error, 'ActiveRecord::StatementInvalid', 'Sequel::DatabaseError', 'Mongo::Error')
        end

        # +number+ up to {COUNT_CAP}, and whether that is only where counting stopped.
        def cap(number)
          [[number, COUNT_CAP].min, number > COUNT_CAP]
        end

        # The sum of +counts+, each as {#count} gives it.
        def total(counts)
          number, more = cap(counts.sum(&:first))
          [number, more || counts.any?(&:last)]
        end

        private

        # By name, as a project has only one of these ORMs.
        def error?(error, *names)
          error.class.ancestors.any? { |ancestor| names.include?(ancestor.name) }
        end
      end

      # +info+ is the ModelInfo of the +model+, or nil for a dataset without one.
      attr_reader :model, :info

      def initialize(orm, scope, model, info = (ModelInfo.new(model) if model))
        @orm = orm
        @scope = scope
        @model = model
        @info = info
      end

      # The names of the columns.
      def columns
        @info ? @info.columns : @scope.columns.map(&:to_s)
      end

      # The names of the columns of the key.
      def keys
        @model ? [@info.key].flatten.compact : ['id']
      end

      # Those with the given values by column, each value one or a list of them.
      def where(conditions)
        case @orm
        when :activerecord then with(@scope.where(conditions))
        when :sequel then with(@scope.where(conditions.transform_keys(&:to_sym)))
        when :mongoid then with(conditions.reduce(@scope) { |scope, (column, value)| value.is_a?(Array) ? scope.in(column => value) : scope.and(column => value) })
        end
      end

      # Those with +text+ somewhere in one of the +columns+, in capitals or not.
      def search(columns, text)
        case @orm
        when :activerecord
          # Quoted here, or the column's own type (serialize, normalizes) would convert the pattern.
          pattern = Arel::Nodes.build_quoted("%#{@model.sanitize_sql_like(text, LIKE_ESCAPE)}%")
          with(@scope.where(columns.map { |column| @model.arel_table[column].matches(pattern, LIKE_ESCAPE) }.reduce(:or)))
        when :sequel
          pattern = "%#{@scope.escape_like(text)}%"
          with(@scope.where(Sequel.|(*columns.map { |column| Sequel.ilike(column.to_sym, pattern) })))
        when :mongoid
          pattern = ::Regexp.new(::Regexp.escape(text), ::Regexp::IGNORECASE)
          with(@scope.and('$or' => columns.map { |column| { column => pattern } })) # Mongoid 7's any_of would add to one the scope has
        end
      end

      # Whether they have an order of their own.
      def ordered?
        case @orm
        when :activerecord then @scope.order_values.any?
        when :sequel then !@scope.opts[:order].to_a.empty?
        when :mongoid then !sort_option.empty?
        end
      end

      # In the order of +column+, +direction+ :asc or :desc, then of the key; of the key alone without a column.
      def order_by(column, direction)
        columns = [column, *keys].compact.uniq
        return self if columns.empty?

        case @orm
        # Active Record refuses a name like "título" in a string, but takes any column of the table.
        when :activerecord then with(@scope.reorder(*columns.map { |name| @model.arel_table[name].public_send(direction) }))
        when :sequel then with(@scope.order(*columns.map { |name| Sequel.public_send(direction, name.to_sym) }))
        when :mongoid then with(@scope.reorder(columns.map { |name| name == 'id' ? '_id' : name }.uniq.to_h { |name| [name, direction] }))
        end
      end

      # In their own order, then by key, so that those that are equal stay in place from page to page.
      def then_by_key
        return self if keys.empty?

        case @orm
        when :activerecord then with(@scope.order(*keys.map { |name| @model.arel_table[name].asc }))
        when :sequel then with(@scope.order_append(*keys.map { |name| Sequel.asc(name.to_sym) }))
        when :mongoid then sort_option.key?('_id') ? self : with(@scope.order_by('_id' => :asc))
        end
      end

      def first(limit, offset = 0)
        return @scope.limit(limit, offset).all if @orm == :sequel

        (@orm == :mongoid ? @scope.skip(offset) : @scope.offset(offset)).limit(limit).to_a
      end

      def to_a
        @scope.to_a
      end

      # How many they are, up to {COUNT_CAP}, and whether counting stopped there.
      def count
        limit = COUNT_CAP + 1
        found = case @orm
                when :activerecord then @scope.except(:order, :limit, :offset).limit(limit).count(:all)
                when :sequel then @scope.unordered.limit(limit).count
                when :mongoid then @scope.count(limit: limit) # which adds the type of an inherited model
                end
        Records.cap(found)
      end

      # How many there are in +:all+ and with each name of the enum +column+; nil is for those without a value, and false
      # for the values the model has no name for. Past {COUNT_CAP} only +:all+ is known: the others are nil, as counting
      # them would read the whole table. Nil when the database can't tell. MongoDB has no enums.
      def count_by(column)
        limit = COUNT_CAP + 1
        # Under a name of its own, as Active Record gives nil for a value of the column that has no name.
        rows = case @orm
               when :activerecord
                 held = @scope.except(:order, :limit, :offset, :includes).select(@model.arel_table[column].as('admin_value')).limit(limit)
                 @model.base_class.unscoped.from(held, :admin_states).group(:admin_value).pluck(:admin_value, Arel.sql('COUNT(*)'))
               when :sequel
                 held = @scope.unordered.naked.select(Sequel[column.to_sym].as(:admin_value)).limit(limit)
                 held.from_self.group(:admin_value).select_map([:admin_value, Sequel.function(:count).*.as(:admin_count)])
               end
        all = rows.sum(&:last)
        return { all: all } if all > COUNT_CAP

        rows.each_with_object(Hash.new(0).merge(all: all)) { |(value, count), found| found[value.nil? ? nil : @info.enum_name(column, value) || false] += count }
      rescue StandardError => e
        Padrino.logger&.error("Counting by #{column} failed: #{e.message.dup.force_encoding(Encoding::UTF_8).scrub}")
        nil
      end

      private

      def with(scope)
        Records.new(@orm, scope, @model, @info)
      end

      def sort_option
        (@scope.options[:sort] || {}).to_h.transform_keys(&:to_s)
      end
    end
  end
end
