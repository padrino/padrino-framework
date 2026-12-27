require_relative 'helper'
require 'bigdecimal'

# What the new admin asks a model on MongoDB, which has no server here. The rest is in new_admin/.
describe 'ModelInfo' do
  def info(model)
    Padrino::Admin::ModelInfo.new(model)
  end

  # Mongoid's own classes are stood in for by the few methods the admin calls.
  describe 'with Mongoid' do
    field = Struct.new(:type) do
      def mongoize(text)
        type == Integer ? Integer(text, 10) : text
      end
    end
    relation = Struct.new(:type, :klass, :foreign_key, :options, :polymorphic) do
      def class; Struct.new(:name).new("Mongoid::Association::Referenced::#{type}"); end
      def polymorphic?; !!polymorphic; end
      def primary_key; '_id'; end
    end
    object_id_type = Class.new { def self.to_s; 'BSON::ObjectId'; end }

    before do
      skip 'mongoid is loaded' if Object.const_defined?(:Mongoid, false)
      @document = Module.new
      Object.const_set(:Mongoid, Module.new).const_set(:Document, @document)
    end

    after do
      %i[MongoAuthor MongoTicket Mongoid].each { |name| Object.send(:remove_const, name) if @document && Object.const_defined?(name, false) }
    end

    def model(name, fields: {}, relations: {})
      Object.const_set(name, Class.new).tap do |klass|
        klass.include(@document)
        klass.define_singleton_method(:fields) { fields }
        klass.define_singleton_method(:relations) { relations }
      end
    end

    it 'should know links, check boxes, enums and what points at a record' do
      tickets = {}
      author = model(:MongoAuthor, fields: { '_id' => field.new(Integer) }, relations: tickets)
      ticket = model(:MongoTicket, fields: { '_id' => field.new(String), 'author_id' => field.new(Integer), 'urgent' => field.new('Mongoid::Boolean'), 'title' => field.new(String) },
                                   relations: { 'author' => relation.new('BelongsTo', author, 'author_id', {}), 'subject' => relation.new('BelongsTo', nil, 'subject_id', {}, true) })
      tickets['tickets'] = relation.new('HasMany', ticket, 'author_id', {})
      tickets['about'] = relation.new('HasMany', ticket, 'subject_id', { as: :subject })

      assert_equal author, info(ticket).link('author_id')
      assert_nil info(ticket).link('subject_id')
      assert_equal([:link, :boolean, nil], %w[author_id urgent title].map { |column| info(ticket).kind(column) })
      assert_equal [12, nil, nil], ['12', '12x', '9' * 40].map { |text| info(ticket).cast('author_id', text) }, 'one is more than MongoDB holds'
      assert_equal([['tickets', ticket, 'author_id']], info(author).children.map(&:to_a))
    end

    it 'should refuse the keys of links that no document has' do
      author = model(:MongoAuthor)
      author.define_singleton_method(:unscoped) do
        Class.new do
          def where(key); self.class.new.tap { |rows| rows.instance_variable_set(:@found, { 1 => 1.0, '1' => 1, 'resume' => 'résumé' }[key.fetch(:_id) { raise }]) }; end
          def limit(_); self; end
          def pluck(_); [@found].compact; end
        end.new
      end
      relations = { 'author' => ['BelongsTo', author, 'author_id'], 'subject' => ['BelongsTo', nil, 'subject_id', {}, true], 'editors' => ['HasMany', author, 'editor_id'] }
      ticket = info(model(:MongoTicket, relations: relations.transform_values { |values| relation.new(*values) }))
      assert_equal([false, false, true], [1, '1', 2].map { |key| ticket.broken_key?('author_id', key) })
      assert_nil ticket.broken_key?('author_id', 'resume'), 'the database found another key'
      refute ticket.broken_key?('subject_id', 2)
      refute ticket.broken_key?('editor_id', 2)
    end

    it 'should know the records that point at one' do
      letter = model(:MongoTicket)
      options = { 'kept' => {}, 'destroyed' => { dependent: :destroy }, 'about' => { as: :subject }, 'some' => { scope: -> {} } }
      many = Class.new(relation) { def type; 'subject_type'; end; def class; Struct.new(:name).new('Mongoid::Association::Referenced::HasMany'); end }
      one = relation.new('HasOne', letter, 'card_id', { dependent: :destroy })
      author = model(:MongoAuthor, relations: options.to_h { |name, chosen| [name, many.new(nil, letter, "#{name}_id", chosen)] }.merge('card' => one))

      found = info(author).dependents
      assert_equal(%w[kept destroyed about card], found.map(&:name))
      about = found.find { |dependents| dependents.name == 'about' }
      assert_equal [letter, 'about_id', { 'subject_type' => 'MongoAuthor' }], [about.model, about.column, about.type]
    end

    it 'should tell when a record was made only when its keys are in that order too' do
      fields = {}
      ticket = model(:MongoTicket, fields: fields)
      dated = ->(key, time) { fields.replace({ '_id' => field.new(key), 'created_at' => (field.new(time) if time) }.compact) && info(ticket).dated? }
      assert dated.call(object_id_type, Time)
      refute dated.call(object_id_type, nil)
      refute dated.call(object_id_type, String)
      refute dated.call(String, Time)
    end

    it 'should know which numbers and dates MongoDB holds as they were typed' do
      # Mongoid reads 31 February as 3 March, and a text that is no date as nothing.
      day = Class.new(field) do
        def mongoize(text)
          year, month, day = text.scan(/\d+/).map(&:to_i)
          Date.new(year, month) + day - 1 if day
        end
      end
      # BSON has its own idea of a number.
      decimal = Class.new(field) do
        def mongoize(text)
          text.match?(/\A[-+.\de]+\z/i) ? BigDecimal(text) : raise(ArgumentError, 'invalid decimal')
        end
      end
      ticket = info(model(:MongoTicket, fields: { 'count' => field.new(Integer), 'price' => decimal.new(BigDecimal), 'due' => day.new(Date), 'title' => field.new(String) }))
      held = ->(column, *texts) { texts.select { |text| ticket.holds?(column, text) } }
      assert_equal ['12', "-#{'9' * 18}"], held.call('count', '12', "-#{'9' * 18}", '9' * 20, '1.5')
      assert_equal ['12.50', "#{'9' * 32}.99"], held.call('price', '12.50', "#{'9' * 32}.99", "#{'9' * 35}.99", 'not-a-number', '1_000.50')
      assert_equal %w[2028-02-29 2026-12-31], held.call('due', '2028-02-29', '2026-12-31', '2026-02-31', '999999-01-01', 'soon', '2026-01-15 or so')
      assert_equal %w[2026-02-31], held.call('title', '2026-02-31')
      long = "#{'0' * 2000}7"
      assert_equal([[], [], [], [long]], %w[count price due title].map { |column| held.call(column, long) })
      assert_equal %w[x], held.call('gone', 'x')
      assert_nil ticket.max_length('title', 'x' * 300)
    end

    it 'should know what a Decimal128 holds, and set one instead of the text' do
      # Refuses what the class of BSON does, with errors that aren't ArgumentError either.
      type = Struct.new(:text) do
        def self.to_s; 'BSON::Decimal128'; end

        def initialize(text)
          raise StandardError, 'invalid string' unless text.match?(/\A[-+]?(\d+(\.\d*)?|\.\d+)(E[-+]?\d+)?\z/i)

          number = BigDecimal(text)
          raise StandardError, 'out of range' unless number.zero? || number.exponent.between?(-6175, 6145)
          raise StandardError, 'too precise' if number.split[1].size > 34

          super
        end
      end
      ticket = info(model(:MongoTicket, fields: { 'weight' => field.new(type), 'title' => field.new(String) }))
      kept = ['4.95', '-0.5', '9' * 34, "1#{'0' * 40}", '1e6000']
      others = ['9' * 50_000, '9' * 35, '1e999999', '1_000', 'NaN', 'Infinity', 'x', "4\0"]
      assert_equal(kept, (kept + others).select { |text| ticket.holds?('weight', text) })
      assert_equal [type.new('4.95'), '4.95'], [ticket.typed('weight', '4.95'), ticket.typed('title', '4.95')]
    end
  end

  it 'should know a time of day on MySQL, also one that says how many digits its seconds have' do
    model = Class.new(Sequel::Model(Sequel.mock(host: 'mysql')[:slots]))
    model.instance_variable_set(:@db_schema, at: { type: nil, db_type: 'time(3)' }, till: { type: :time, db_type: 'time' }, kind: { type: nil, db_type: 'timetable' })
    %w[at till].each do |column|
      assert_equal([:clock, false], [info(model).kind(column), info(model).text?(column)])
      assert_equal(%w[09:30 09:30:15.250], ['09:30', '09:30:15.250', '25:99:99', 'soon'].select { |text| info(model).holds?(column, text) })
    end
    assert_nil info(model).kind('kind')
  end

  it 'should count records that several associations give once, and say when counting stopped' do
    db = Sequel.mock(fetch: { count: 10_001 })
    note = Class.new(Sequel::Model(db[:notes]))
    author = Class.new(Sequel::Model(db[:authors])) do
      one_to_one :last_note, class: note, key: :author_id, order: :id
      one_to_many :notes, class: note, key: :author_id
      one_to_many :drafts, class: note, key: :author_id, conditions: { draft: true }
    end
    assert_equal %w[notes], info(author).dependents.map(&:name)
    parts = Class.new(Sequel::Model(db[:authors])) { one_to_many :drafts, class: note, key: :author_id, conditions: { draft: true } }
    counts = [author, parts].map { |model| info(model).dependents.first.count([model.load(id: 1)]) }
    assert_equal [[10_000, true]] * 2, counts
  end

  it 'should know which tables a model of several writes to' do
    db = Sequel.mock(columns: %i[id kind])
    db.define_singleton_method(:schema) { |table, *| (table == :managers ? %i[id budget] : %i[id kind]).map { |column| [column, { type: :integer }] } }
    class MockStaff < Sequel::Model(db[:staff]); end
    MockStaff.plugin :class_table_inheritance, key: :kind, table_map: { MockManager: :managers }
    class MockManager < MockStaff; end
    failed = ->(sql) { StandardError.new('refused').tap { |error| error.define_singleton_method(:sql) { sql } } }
    written = ['INSERT INTO staff (a)', 'INSERT INTO managers (a)', 'UPDATE managers SET a', 'INSERT INTO logs (a)']
    about = ->(model) { written.select { |sql| Padrino::Admin::Records.about?(failed.call(sql), model.allocate) } }
    assert_equal [written.first(1), written.first(3)], [about.call(MockStaff), about.call(MockManager)]
  ensure
    %i[MockManager MockStaff].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name, false) }
  end

  it "should read a column that Sequel has no reader for, and the model's own reader of another" do
    model = Class.new(Sequel::Model(Sequel.mock(columns: %i[id method tap get_column_value model price])[:things])) do
      plugin :dirty
      def price; "#{super} EUR"; end
      def label; 'thing'; end
    end
    model.columns << :initial_value # of a plugin
    record = model.call(id: 1, method: 'cash', tap: nil, get_column_value: 'c', model: 'T', price: 5, initial_value: 3)
    read = %i[id method tap get_column_value model price label initial_value].to_h { |name| [name, info(model).value(record, name)] }
    assert_equal({ id: 1, method: 'cash', tap: nil, get_column_value: 'c', model: 'T', price: '5 EUR', label: 'thing', initial_value: 3 }, read)
  end

  it "should use the project's own reader of a column wherever it is, but not one of a plugin over a method of every record" do
    masked = Module.new { def card; "**** #{super[-4..]}"; end }
    own_plugin = Module.new { const_set(:InstanceMethods, Module.new { def tap; self[:tap].upcase; end }) }
    model = Class.new(Sequel::Model(Sequel.mock(columns: %i[id card tap state delete])[:things])) do
      plugin :enum
      enum :state, fresh: 1, used: 2
      enum :delete, own: 1, any: 2
      include masked
      plugin own_plugin
    end
    record = model.call(id: 1, card: '41111234', tap: 'out', state: 2, delete: 1)
    assert_equal(['**** 1234', 'OUT', :used, 1], %w[card tap state delete].map { |name| info(model).value(record, name) })
    assert_equal([true, false], %w[state delete].map { |name| info(model).enum?(name) })
    Sequel::Model.class_eval { def nonce; 'hidden'; end }
    model.columns << :nonce
    assert_equal 'hidden', info(model).value(record, 'nonce')
  ensure
    Sequel::Model.send(:remove_method, :nonce) if Sequel::Model.method_defined?(:nonce)
  end

  it 'should read a column that only has the name of a private method, as Sequel does' do
    model = Class.new(Sequel::Model(Sequel.mock(columns: %i[id format system setup])[:things])) do
      plugin :enum
      enum :format, hardcover: 1, paperback: 2
      plugin :serialization, :json, :system
      define_method(:setup) { 'own' }
      private :setup
    end
    record = model.call(id: 1, format: 2, system: '{"os":"mac"}', setup: 'new')
    assert_equal([:paperback, { 'os' => 'mac' }, 'new'], %w[format system setup].map { |name| info(model).value(record, name) })
    assert_equal([true, 'paperback'], [info(model).enum?('format'), info(model).enum_name('format', 2)])
  end

  it 'should count what points at a key that has the name of a method of every record' do
    db = Sequel.mock(fetch: { count: 1 }, columns: %i[hash])
    chunk = Class.new(Sequel::Model(db[:chunks]))
    blob = Class.new(Sequel::Model(db[:blobs])) do
      set_primary_key :hash
      one_to_many :chunks, class: chunk, key: :blob_hash
    end
    db.sqls
    info(blob).dependents.first.count([blob.call(hash: 'ab12')])
    assert_match(/blob_hash IN \('ab12'\)/, db.sqls.join)
  end

  it 'should know the column that says which class a record is of' do
    things = Sequel.mock(columns: %i[id type kind])[:things]
    assert_nil info(Class.new(Sequel::Model(things))).inheritance_column
    assert_equal 'kind', info(Class.new(Sequel::Model(things)) { plugin :single_table_inheritance, :kind }).inheritance_column
  end

  it 'should take only a whole UUID for a Sequel column of that type, which has no other type' do
    model = Class.new(Sequel::Model(Sequel.mock(host: :postgres)[:things]))
    model.instance_variable_set(:@db_schema, owner_id: { type: nil, db_type: 'uuid' }, code: { type: :string, db_type: 'text' })
    uuid = SecureRandom.uuid
    assert_equal([uuid, nil, nil], [uuid, 'zz', uuid[0, 35]].map { |text| info(model).cast('owner_id', text) })
    assert_equal 'zz', info(model).cast('code', 'zz')
  end
end
