require_relative 'helper'

# Lists on Active Record and Sequel are in new_admin/; MongoDB has no server here, so a double keeps the records.
describe 'List' do
  # Does what a Mongoid::Criteria does with the few methods that the admin calls.
  criteria = Struct.new(:klass, :rows, :order, :offset, :most, :skipped, keyword_init: true) do
    def any_of(clauses)
      with(rows: rows.select { |row| clauses.any? { |clause| clause.all? { |column, pattern| pattern.match?(row[column].to_s) } } })
    end

    def where(conditions)
      with(rows: rows.select { |row| conditions.all? { |column, value| row[column] == value } })
    end

    # Mongoid adds to the order here, and replaces it in reorder.
    def order_by(more)
      with(order: order.to_h.merge(more.transform_keys(&:to_s)))
    end

    def reorder(other)
      with(order: other.transform_keys(&:to_s))
    end

    def skip(number)
      skipped << number
      with(offset: number)
    end

    def limit(number)
      with(most: number)
    end

    def options
      { sort: order }.compact
    end

    def count(limit: nil)
      [rows.size, limit].compact.min
    end

    # Mongoid adds the type of an inherited model when it runs the query itself; here are those of its parent too.
    def selector
      {}
    end

    def collection
      (rows + rows).tap { |found| found.define_singleton_method(:count_documents) { |_, limit: nil| [size, limit].compact.min } }
    end

    def to_a
      sorted = rows.sort do |one, other|
        order.to_h.map { |column, way| way == :desc ? other[column] <=> one[column] : one[column] <=> other[column] }.find { |result| !result.zero? } || 0
      end
      sorted.drop(offset.to_i).first(most || rows.size)
    end

    def with(changes)
      self.class.new(**to_h, **changes)
    end
  end

  hostile = 'a.*(b)+[c]?^$\\'

  before do
    skip 'mongoid is loaded' if Object.const_defined?(:Mongoid, false)
    @document = Module.new
    Object.const_set(:Mongoid, Module.new).const_set(:Document, @document)
    model = Class.new.tap { |klass| klass.include(@document) }
    model.define_singleton_method(:fields) { { '_id' => String, 'title' => String, 'rank' => Integer, 'read' => 'Mongoid::Boolean', 'secret' => String }.transform_values { |type| Struct.new(:type).new(type) } }
    model.define_singleton_method(:relations) { {} }
    rows = (1..30).map { |id| { '_id' => id, 'title' => id == 1 ? hostile : "Note #{id}", 'rank' => id <= 2 ? 1 : 31 - id, 'read' => [true, false][id - 1] } }
    @notes = criteria.new(klass: model, rows: rows, skipped: [])
  end

  after do
    Object.send(:remove_const, :Mongoid) if @document
  end

  def list(address = {}, scope: @notes, sort: %w[title rank], **options)
    Padrino::Admin::List.new(Padrino::Admin::Records.of(scope), address, sort: sort, search: %w[title], **options)
  end

  def keys(list)
    list.records.map { |record| record['_id'] }
  end

  it 'should have the pages of a Mongoid criteria, the newest documents first' do
    assert_equal (6..30).to_a.reverse, keys(list)
    last = list({ 'page' => '2' })
    assert_equal [[5, 4, 3, 2, 1], 30, 2, false], [keys(last), last.total_count, last.total_pages, last.next?]
    refute_predicate list({ 'page' => '2' }, per_page: 15), :next?
  end

  it 'should find what was typed in a Mongoid criteria, not a pattern' do
    assert_equal [1], keys(list({ 'q' => hostile }))
    assert_equal [12], keys(list({ 'q' => 'nOTE 12' }))
  end

  it 'should narrow a Mongoid criteria, only by columns that have few values' do
    found = ->(value) { keys(list({ 'filter' => { 'read' => value, 'title' => 'Note 5' } }, filter: %w[read title])) }
    assert_equal [[1], [2], 25, []], [found.call('true'), found.call('false'), found.call('__null__').size, found.call('maybe')]
    assert_equal %w[read], list(filter: %w[read title]).filters.map(&:column)
    assert_equal %w[title], list(sort: %w[title gone]).sortable_columns, 'one the model no longer has'
  end

  # As the menus and the links of a filter have the key.
  it 'should take a key typed in capitals for the one the database has' do
    Padrino::Admin::ModelInfo.any_instance.stubs(kind: :link, link: nil, cast: 'ab12')
    assert_equal %w[ab12], list({ 'filter' => { 'title' => 'AB12' } }, filter: %w[title]).filters.map(&:text)
  end

  it 'should keep the order of a Mongoid criteria until the address asks for another' do
    ranked = @notes.order_by(rank: :asc)
    assert_equal [1, 2, 30], keys(list(scope: ranked)).first(3)
    assert_nil list(scope: ranked).direction(:rank)
    sorted = list({ 'sort' => '-title' }, scope: ranked)
    assert_equal [:desc, 1], [sorted.direction(:title), keys(sorted).first]
  end

  # Mongoid has the key as _id, and as id too.
  it 'should sort a Mongoid criteria by the key under both its names' do
    first = list(sort: %w[id])
    assert_equal [:desc, nil, 30], [first.direction(:id), first.sort, keys(first).first]
    assert_equal(['id', 1], list({ 'sort' => 'id' }, sort: %w[id]).then { |sorted| [sorted.sort, keys(sorted).first] })
  end

  it 'should answer any address' do
    far = list({ 'sort' => 'secret', 'page' => (10**30).to_s })
    assert_equal [2, nil, [5, 4, 3, 2, 1]], [far.page, far.sort, keys(far)]
    assert_operator @notes.skipped.max, :<=, Padrino::Admin::List::MAX_PAGE * Padrino::Admin::List::PER_PAGE, 'a number that MongoDB takes'
    odd = list({ 'page' => ['2'], 'sort' => { 'a' => 'title' }, 'q' => "Note\0 12" })
    assert_equal [1, nil, 'Note 12'], [odd.page, odd.sort, odd.query]
    assert_equal [1, 1], [list({ 'page' => '0' }).page, list({ 'page' => '-3' }).page]
    assert_equal 'a' * 199, list({ 'q' => "#{'a' * 199} b" }).query, 'cut without a space at its end'
  end

  it 'should say so when MongoDB refuses the search' do
    Object.const_set(:Mongo, Module.new).const_set(:Error, Class.new(StandardError)) unless Object.const_defined?(:Mongo, false)
    @notes.define_singleton_method(:any_of) { |_| raise Mongo::Error, 'bad regex' }
    Padrino.logger.expects(:error).with(includes('bad regex'))
    refused = list({ 'q' => 'a' })
    assert_predicate refused, :search_failed?
    assert_empty refused.records
  ensure
    Object.send(:remove_const, :Mongo) if Object.const_defined?(:Mongo, false)
  end
end
