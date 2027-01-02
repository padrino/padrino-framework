require_relative 'helper'
require 'bigdecimal'
require 'delegate'
require 'nokogiri'

# The pages of the new admin are tested whole in new_admin/. Here are the cases that no record of theirs has.
describe 'The helpers of the new admin' do
  let(:view) do
    Object.new.extend(Padrino::Helpers::OutputHelpers, Padrino::Helpers::TagHelpers, Padrino::Helpers::AssetTagHelpers, Padrino::Helpers::FormatHelpers,
                      Padrino::Helpers::NumberHelpers, Padrino::Helpers::TranslationHelpers,
                      *%i[View Text Record Value Field Link Save Delete List].map { |name| Padrino::Admin::Helpers.const_get("#{name}Helpers") }).tap do |object|
      page = { controller: :notes, title: :title, fields: %i[title author_id] }
      object.stubs(current_account: nil, request: stub(controller: 'notes', POST: {}), settings: stub(admin_pages: { 'notes' => page }, admin_pages_for: [page]))
    end
  end

  def record(**values)
    Struct.new(*values.keys).new(*values.values)
  end

  describe 'admin_record_label' do
    def label(title, **options)
      view.admin_record_label(record(id: 7, title: title), :title, **options)
    end

    it 'should use the value on one line, and "#" with the id without one' do
      assert_equal 'Hello wide world', label("  Hello \n wide\tworld ")
      assert_equal '42', label(42)
      [nil, '', " \n", "\u00a0\u3000"].each { |blank| assert_equal '#7', label(blank) }
      assert_equal(%w[#7 #7 #7], [nil, :title, :id].map { |attribute| view.admin_record_label(record(id: 7), attribute) })
    end

    it "should use the key of a Sequel model that isn't its id" do
      item = lambda do |&key|
        model = Class.new(Sequel::Model(Sequel.mock(columns: %i[id code title])[:items]), &key)
        view.admin_record_label(model.load(id: 5, code: 'sku-1', title: ''), :title)
      end
      assert_equal('#sku-1', item.call { set_primary_key :code })
      assert_equal('#', item.call { no_primary_key })
    end

    it 'should shorten a long value between whole characters' do
      assert_equal 'a' * 60, label('a' * 60)
      assert_equal "#{'a' * 59}\u2026", label('a' * 61)
      assert_equal "ab\u2026", label("abe\u0301de", limit: 4)
      assert_equal "a\u2026", label("a\u{1F468}\u200D\u{1F469}\u200D\u{1F467}bcd", limit: 4)
    end

    it 'should read only the start of a long text' do
      read = 0
      view.define_singleton_method(:admin_safe_text) { |text| super(text).tap { read += text.to_s.length } }
      ['word ', "\xE2\x82\xACx ", "\xE2\x82 y", "\xFF", "e\u0301", "caf\xE9 ".b].each do |part|
        short, long = [70, 100_000].map { |times| "\n\n\t#{part * times}" }
        assert_equal label(short), label(long), part.inspect
        assert_includes 59..60, label(long).length
      end
      ["A#{' ' * 100_000}B", ' ' * 100_000].zip(["A\u2026", "\u2026"]) { |spaces, shown| assert_equal shown, label(spaces) }
      assert_operator read, :<, 60 * 8 * 20
      assert_equal 100_000, view.admin_short_text('x' * 100_000, limit: Float::INFINITY).length
    end

    it 'should give text that joins other text for invalid, binary and other encodings' do
      values = ["caf\xE9", "caf\xE9".b, "caf\xE9 #{'x' * 80}".dup.force_encoding('ISO-8859-1'), "caf\u00e9 #{'x' * 80}".encode('UTF-16LE'), "\xFF\xD8\xFF\xE0\x00".b * 40]
      values.each do |value|
        encoding = value.encoding
        text = label(value.freeze)
        assert_predicate "\u00dcber #{text}", :valid_encoding?
        assert_operator text.length, :<=, 60
        assert_equal encoding, value.encoding
      end
      assert_equal ["caf\uFFFD", 'caf??', "caf#{'?' * 54}..."], ["caf\xE9", "caf\u00e9".b, "caf\u00e9#{"\u00e9" * 80}".b].map(&method(:label))
    end
  end

  it 'should call a linked record by its name and surname, then by its other names, then by its key' do
    label = ->(linked) { view.send(:admin_linked_label, linked) }
    view.stubs(admin_page_path: '/things')
    assert_equal 'Ada Lovelace', label.call(record(id: 1, name: 'Ada', surname: 'Lovelace'))
    assert_equal 60, label.call(record(id: 1, name: 'x' * 500, surname: 'y' * 500)).length
    assert_equal 'One two', label.call(record(id: 1, name: " One\n\ntwo ", email: 'one@example.com'))
    assert_equal 'one@example.com', label.call(record(id: 1, name: '', email: 'one@example.com'))
    assert_equal '#7', label.call(Class.new { def id; 7; end; def name; raise 'no name'; end }.new)
  end

  it 'should show a message as text around the link to its record' do
    view.stubs(uri: nil)
    assert_equal 'A &lt;b&gt; <a href="/x" class="alert-link" dir="auto">C &amp; D</a> &amp; E',
                 view.admin_flash('text' => 'A <b> %{record} & E', 'record' => 'C & D', 'path' => '/x').to_s
    assert_equal 'A &lt;b&gt;', view.admin_flash('A <b>').to_s
  end

  describe 'admin_value' do
    def shown(column, value)
      view.admin_value(record(column => value), column).to_s
    end

    it 'should show amounts with the separators of the language, and decimals with two places or more' do
      numbers = { 1_234_567 => '1,234,567', BigDecimal('-1200.50') => '-1,200.50', 1000.0 => '1,000', BigDecimal('45') => '45.00', BigDecimal('0.125') => '0.125', 1.5 => '1.5',
                  Float::INFINITY => 'Infinity', Float::NAN => 'NaN', 1e30 => '1.0e+30', Rational(1, 3) => '1/3' }
      numbers.each { |number, text| assert_equal text, shown(:total, number) }
      I18n.with_locale(:de) { assert_equal '1.200,50', shown(:total, BigDecimal('1200.5')) }
    end

    it 'should show a Decimal128 of MongoDB as the decimal it is' do
      mongo = Class.new(SimpleDelegator) { def to_big_decimal; BigDecimal(to_s); end }
      { '1200.5' => '1,200.50', '1.2E+3' => '1,200.00', 'NaN' => 'NaN', '1E+6000' => '1E+6000' }.each do |stored, text|
        assert_equal text, Nokogiri::HTML.fragment(shown(:total, mongo.new(stored))).text
      end
      note = record(total: mongo.new('4.95'))
      assert_equal 'Total: 4.95', Nokogiri::HTML.fragment(view.admin_value_words(note, :total)).text
      view.instance_variable_set(:@_admin_list, stub(records: [note], state: nil))
      assert_equal 'text-end', view.send(:admin_list_cell_class, :total, [:total])
    end

    it 'should show years, codes, keys and other numbers that are no amounts as they are' do
      %i[id order_id year founded_year zip zipcode code number position phone].each { |column| assert_equal '12026', shown(column, 12_026), column.to_s }
      %i[paid numbers_sold].each { |column| assert_equal '12,026', shown(column, 12_026), column.to_s }
    end
  end

  it 'should show the name and the state in a list on a phone, five columns on a tablet and all on a wide screen' do
    columns = %i[name a b c d e f g]
    row = record(**columns.to_h { |column| [column, "<#{column}>"] })
    html = columns.map { |column| view.admin_list_cell(row, column, columns, link: '/one') }.join
    cells = Nokogiri::HTML("<table><tr>#{html}</tr></table>").css('tr > *')
    assert_equal %w[th td td td td td td td], cells.map(&:name)
    assert_equal([nil, *(['d-none d-sm-table-cell'] * 4), *(['d-none d-xl-table-cell'] * 3)], cells.map { |cell| cell['class'] })
    assert_equal ['row', '/one', '<name>'], [cells[0]['scope'], cells[0].at_css('a')['href'], cells[0].at_css('a').text]
    assert_equal %w[<a> <b> <c> <d> <e> <f> <g>], cells[0].css('.admin-more > bdi').map(&:text)
  end

  it 'should let the later dates of a row take two lines' do
    row = record(title: 'A', sent_at: Time.utc(2026, 3, 4), note: 'x', paid_on: Date.new(2026, 3, 5), closed_at: nil)
    view.instance_variable_set(:@_admin_list, stub(records: [row], state: nil))
    view.stubs(admin_info: Padrino::Admin::ModelInfo.new(row.class).tap { |info| info.stubs(kind: nil) })
    columns = row.members
    wrapped = columns.drop(1).select { |column| Nokogiri::HTML("<table><tr>#{view.admin_list_cell(row, column, columns)}</tr></table>").at_css('td')['class'].split.include?('text-wrap') }
    assert_equal %i[paid_on], wrapped
  end

  it 'should colour the words it knows, however they are written, and leave the others plain' do
    look = ->(value) { Nokogiri::HTML.fragment(view.admin_badge(value)).children.first.then { |badge| [badge.text, badge['class'].split[1]] } }
    assert_equal [%w[Paid text-success-emphasis], %w[Refunded text-danger-emphasis], %w[Archived text-body-secondary]], ['paid', 'Refunded', :archived].map(&look)
    assert_equal [['In transit', nil], ['On hold <b>', nil]], ['in_transit', 'on hold <b>'].map(&look)
    view.settings.stubs(admin_badges: { in_transit: 'success' })
    assert_equal ['In transit', 'text-success-emphasis'], look.call('In transit')
  end

  it 'should call what was added last by the model of its page, also a record of a subclass' do
    car = Class.new { def self.name; 'Car'; end }.new
    view.extend(Padrino::Admin::Helpers::DashboardHelpers).stubs(admin_dashboard_record: {}, admin_record_key: 1)
    shown = view.send(:admin_dashboard_recent, [{ path: '/vehicles', newest: [[{ model: 'Vehicle' }, car, Time.now]] }])
    assert_equal(['Vehicle'], shown.map { |record| record[:model] })
  end

  it 'should give no two values of an enum the same colour, unless the app does' do
    colors = lambda do |*names, badges: {}|
      view.instance_variable_set(:@_admin_badge_colors, nil)
      view.settings.stubs(admin_badges: badges)
      view.stubs(admin_info: stub(enum_values: names.to_h { |name| [name, name] }))
      view.send(:admin_badge_colors, Object, :status).values_at(*names)
    end
    assert_equal ['warning', 'primary', 'success', 'danger', nil], colors.call('pending', 'paid', 'shipped', 'cancelled', 'odd')
    assert_equal %w[success secondary danger], colors.call('active', 'rejected', 'cancelled')
    assert_equal [nil, 'danger', 'secondary'], colors.call('rejected', 'cancelled', 'archived'), 'no colour is left'
    assert_equal [nil, 'secondary', 'primary', 'success'], colors.call('completed', 'paid', 'shipped', 'delivered')
    assert_equal %w[success secondary primary], colors.call('paid', 'shipped', 'delivered', badges: { paid: 'success' }), "the app's own comes first"
    assert_equal %w[success primary], colors.call('in_transit', 'delivered', badges: { 'in_transit' => 'success' })
    assert_equal %w[success success primary], colors.call('in_transit', 'on_its_way', 'delivered', badges: { 'in_transit' => 'success', 'on_its_way' => 'success' })
    assert_equal %w[secondary success primary], colors.call('paid', 'shipped', 'odd', badges: { 'odd' => 'primary' })
    assert_equal %w[success primary], colors.call('in_transit', 'delivered', badges: { in_transit: :success })
  end

  it 'should show the values of an enum in those colours' do
    view.stubs(admin_info: stub(kind: :enum, enum_values: { 'paid' => 1, 'shipped' => 2 }))
    model = Struct.new(:status) { def self.name; 'Order'; end }
    looks = [1, 2].map { |value| Nokogiri::HTML.fragment(view.admin_value(model.new(value), :status)).children.first['class'].split[1] }
    assert_equal %w[text-primary-emphasis text-success-emphasis], looks
  end

  it 'should keep the theme for the whole admin, also at the root of the site' do
    view.extend(Padrino::Admin::Helpers::ThemeHelpers)
    cookies = {}
    response = Object.new.tap { |answer| answer.define_singleton_method(:set_cookie) { |name, options| cookies[name] = options } }
    view.stubs(request: stub(ssl?: true), response: response, settings: stub(rebase_url: '/'))
    view.admin_set_theme('dark')
    assert_equal ['/', 'dark', true], cookies.values.first.values_at(:path, :value, :secure)
  end

  describe 'admin_time_ago' do
    before do
      view.stubs(:pat).with(:time_ago, anything).returns('%{time} ago')
      view.stubs(:pat).with(:time_ago, has_entry(time: 'about 2 hours')).returns('about 2 hours ago')
      view.stubs(:pat).with(:time_format, anything).returns('%-d %b %Y, %H:%M')
      view.stubs(:pat).with(:date_format, anything).returns('%-d %b %Y')
    end

    def tag(time, **options)
      Nokogiri::HTML.fragment(view.admin_time_ago(time, **options)).at_css('time')
    end

    it 'should say how long ago a time was, with the exact time' do
      time = Time.now.utc - 7200
      assert_equal ['about 2 hours ago', time.strftime('%Y-%m-%d %H:%M:%S UTC'), time.iso8601], [tag(time).text, tag(time)['title'], tag(time)['datetime']]
      assert_equal ['', '&lt;b&gt;'], [view.admin_time_ago(nil), view.admin_time_ago('<b>')]
    end

    it 'should show an old time, one to come and a day as they are' do
      old = Time.utc(2020, 1, 2, 3, 4, 5)
      assert_equal ['2 Jan 2020, 03:04 UTC', '2020-01-02 03:04:05 UTC'], [tag(old).text, tag(old)['title']]
      assert_equal ['2 Jan 2020', '2020-01-02 03:04:05 UTC'], [tag(old, day: true).text, tag(old, day: true)['title']]
      later = Time.now.utc + 7200
      assert_equal later.strftime('%-d %b %Y, %H:%M UTC'), tag(later).text
      assert_equal Date.today.strftime('%-d %b %Y'), tag(Date.today).text
    end

    it 'should not say "ago" twice in a language whose words have it' do
      view.stubs(:time_ago_in_words).returns('hace 2 horas')
      view.stubs(:pat).with(:time_ago, anything).returns('hace ')
      assert_equal 'hace 2 horas', tag(Time.now - 7200).text
    end
  end

  # Stands for a Mongoid document that belongs to an author, as Mongoid isn't in the bundle.
  describe 'with a Mongoid document' do
    before do
      skip 'mongoid is loaded' if Object.const_defined?(:Mongoid, false)
      @load_path = I18n.load_path.dup
      I18n.load_path |= [File.expand_path('../lib/padrino-admin/locale/admin/en.yml', __dir__)]
      document = Module.new
      Object.const_set(:Mongoid, @mongoid = Module.new).const_set(:Document, document)
      author = Class.new do
        include document
        def self.unscoped; self; end

        def self.where(key)
          raise ArgumentError, 'no answer' if %w[7 zz].include?(key[:_id])

          found = { 'known' => 'known', '8a' => 8, '8' => 8 }[key[:_id]]
          Class.new { define_singleton_method(:limit) { |_| self }; define_singleton_method(:pluck) { |_| [found].compact } }
        end
      end
      link = Struct.new(:name, :foreign_key, :polymorphic?) do
        define_method(:klass) { author }
        def primary_key; '_id'; end
        def class; Struct.new(:name).new('Mongoid::Association::Referenced::BelongsTo'); end
      end
      @note = Class.new do
        include document
        attr_accessor :title, :author_id, :failure, :method # a column can have that name
        attr_reader :errors, :saved

        %i[name to_s].each { |said| define_singleton_method(said) { 'Note' } }
        define_singleton_method(:fields) { { 'author_id' => Struct.new(:type) { def mongoize(text); Integer(text, 10); end }.new(Integer) } }
        define_singleton_method(:relations) { { 'author' => link.new(:author, 'author_id', false) } }
        def initialize(title = nil); @title = title; @errors = Class.new(Hash) { def add(name, text); (self[name] ||= []) << text; end }.new; end
        def assign_attributes(values); values.each { |name, value| public_send("#{name}=", value) }; end
        def [](name); public_send(name); end
        def _id; 1; end
        def new_record?; false; end
        def collection; Struct.new(:name).new('notes'); end
        def valid?; errors.clear; title.to_s.empty? ? !errors.add(:title, "can't be blank") : true; end
        def save; raise failure if failure; @saved = valid?; end
        def destroy; raise failure if failure; true; end
      end
    end

    after do
      Object.send(:remove_const, :Mongoid) if @mongoid
      I18n.load_path = @load_path if @load_path
    end

    def error(name, message, code = nil)
      Class.new(StandardError) do
        define_singleton_method(:name) { name }
        define_method(:code) { code }
      end.new(message)
    end

    it 'should refuse a link to a missing one, and keep one that was there before' do
      note = @note.new
      refute view.admin_save(note, 'title' => '', 'author_id' => 'missing')
      assert_equal({ title: ["can't be blank"], author_id: ['must match an existing record'] }, note.errors.to_h)
      refute note.saved
      assert view.admin_save(note, 'title' => 'Hello', 'author_id' => '7'), 'nobody knows'
      refute view.admin_save(note, 'title' => 'Hello', 'author_id' => 'zz'), 'nor can the column hold it'
      assert view.admin_save(note, 'title' => 'Hello', 'author_id' => 'known'), 'in the table, whatever a number looks like'
      assert view.admin_save(note, 'title' => 'Hello', 'author_id' => '8'), 'the same key as a number'
      refute view.admin_save(note, 'title' => 'Hello', 'author_id' => '8a'), 'the database found another key'
      refute view.admin_save(note, 'title' => 'Hello', 'author_id' => '99'), 'a number that no record has'
      assert view.admin_save(note, 'title' => 'Hello', 'author_id' => '')
      note.define_singleton_method(:author_id=) { |key| super(key&.downcase) }
      assert view.admin_save(note, 'title' => 'Hello', 'author_id' => 'Known'), 'as the model writes it'
      note.define_singleton_method(:author_id=) { |key| super(key&.chomp('a')) }
      refute view.admin_save(note, 'title' => 'Hello', 'author_id' => 'knowna'), 'read as another key'

      note.author_id = 'gone'
      assert view.admin_save(note, 'title' => 'Renamed', 'author_id' => 'gone')
      assert_equal %w[Renamed gone], [note.title, note.author_id]
      assert view.admin_save(note, nil)

      assert view.admin_save(note, 'title' => 'Kept', '_id' => 'x', 'attributes' => { 'title' => 'x' })
      assert_equal ['Kept', true], [note.title, view.admin_save(note, { 'saved' => 'x', 'title' => 'x' }, true, [])]
      refute view.admin_save(note, 'title' => { '$ne' => '' })
      assert_equal [{ title: ["isn't valid"] }, 'Kept'], [note.errors.to_h, note.title]
    end

    # Also as PostgreSQL and MySQL say it.
    it 'should name the field of a duplicate or missing value where the database does' do
      mongo = 'Mongo::Error::OperationFailure'
      missing = { title: ["can't be blank"] }
      taken = { title: ['is already taken'] }
      somewhere = { base: ['Another record already has one of these values.'] }
      {
        ['ActiveRecord::NotNullViolation', 'PG::NotNullViolation: ERROR:  null value in column "title" of relation "notes" violates not-null constraint'] => missing,
        ['Sequel::NotNullConstraintViolation', "Mysql2::Error: Column 'title' cannot be null"] => missing,
        ['ActiveRecord::NotNullViolation', "Mysql2::Error: Field 'title' doesn't have a default value"] => missing,
        ['Sequel::DatabaseError', "Trilogy::ProtocolError: 1364: Field 'title' doesn't have a default value"] => missing,
        ['ActiveRecord::RecordNotUnique', 'SQLite3::ConstraintException: UNIQUE constraint failed: notes.title'] => taken,
        ['ActiveRecord::RecordNotUnique', 'SQLite3::ConstraintException: UNIQUE constraint failed: notes.title, notes.author_id'] => somewhere,
        ['Sequel::UniqueConstraintViolation', "PG::UniqueViolation: ERROR:  duplicate key value\nDETAIL:  Key (title)=(caf\xE9) already exists.".b] => taken,
        ['Sequel::UniqueConstraintViolation', 'PG::UniqueViolation: DETAIL:  Key (title, author_id)=(a, 1) already exists.'] => somewhere,
        ['Sequel::UniqueConstraintViolation', "Mysql2::Error: Duplicate entry 'a' for key 'notes.title'"] => somewhere,
        ['ActiveRecord::RecordNotUnique', 'PG::UniqueViolation: DETAIL:  Key (hidden)=(a) already exists.'] => somewhere,
        [mongo, '[11000]: E11000 duplicate key error collection: x.notes index: title_1 dup key: { title: "a" }', 11_000] => taken,
        [mongo, '[11000]: E11000 duplicate key error dup key: { title: "a", author_id: 1 }', 11_000] => somewhere
      }.each do |details, errors|
        note = @note.new
        note.failure = error(*details)
        refute view.admin_save(note, 'title' => 'a')
        assert_equal errors, note.errors.to_h, details[1]
      end
    end

    it 'should raise the other errors of a database' do
      note = @note.new
      [error('Mongo::Error::OperationFailure', '[11000]: E11000 duplicate key error collection: x.notes.old index: title_1 dup key: { title: "a" }', 11_000),
       error('ActiveRecord::NotNullViolation', 'NOT NULL constraint failed: logs.line'), error('Sequel::NotNullConstraintViolation', 'a column without a name'),
       error('Mongo::Error::OperationFailure', '[13]: not authorized', 13)].each do |failure|
        note.failure = failure
        assert_same failure, assert_raises(StandardError) { view.admin_save(note, 'title' => 'a') }
        assert_same failure, assert_raises(StandardError) { view.admin_destroy(note) }
      end
    end

    it "should not delete the person's own account" do
      note = @note.new('A')
      note.define_singleton_method(:destroy) { raise 'deleted' }
      view.define_singleton_method(:current_account) { note }
      refute view.admin_destroy(note)
      assert_equal "You can't delete your own account.", view.admin_destroy_error
    end

    # MongoDB has no transactions here, so the message says what is gone.
    it 'should say which one refused to be deleted and why, and what was deleted before' do
      a, b, c = %w[A B C].map { |title| @note.new(title) }
      assert view.admin_destroy([a, c])
      b.failure = error('Mongoid::Errors::DeleteRestriction', 'restricted')
      refute view.admin_destroy(b)
      assert_equal "Note B can't be deleted. Other records still use it.", view.admin_destroy_error
      refute view.admin_destroy([a, b, c])
      assert_equal "Note A was deleted. Note B can't be deleted. Other records still use it.", view.admin_destroy_error

      b.define_singleton_method(:destroy) { !errors.add(:base, 'It is on its way') }
      refute view.admin_destroy([b, c])
      assert_equal "Nothing was deleted. Note B can't be deleted. It is on its way", view.admin_destroy_error
      b.errors.define_singleton_method(:details) { { base: [{ error: :restricted_to_owner }] } }
      b.errors.clear
      refute view.admin_destroy(b)
      assert_equal "Note B can't be deleted. It is on its way", view.admin_destroy_error, 'an error of its own'
      b.errors.define_singleton_method(:details) { { base: [{ error: :destroy_restrict_with_error_dependencies_exist }] } }
      refute view.admin_destroy([a, c, b])
      assert_equal "2 notes were deleted. Note B can't be deleted. Other records still use it.", view.admin_destroy_error
    end
  end

  describe 'the words for an account' do
    before do
      @load_path = I18n.load_path.dup
      @locale = I18n.locale
      @admin_locales = Dir[File.expand_path('../lib/padrino-admin/locale/**/*.yml', __dir__)]
      I18n.load_path = I18n.load_path.flatten - @admin_locales
      Padrino::Admin.registered(Object.new)
      view.settings.stubs(admin_model: 'Account')
    end

    after do
      I18n.load_path = @load_path
      I18n.locale = @locale
      I18n.reload!
    end

    # What the pages of the new admin say: the name of the model, of its page and of its columns, and those in a sentence.
    def said
      [view.admin_model_name(:account), view.admin_page_name(:accounts), view.admin_column_name(:account, :name),
       view.pat(:add_model, model: view.admin_model_word(:account)), view.admin_model_word(:account, 2), view.admin_column_words(:account, %i[surname email])]
    end

    # The backend of an admin, on that of the project.
    def in_admin(locale)
      I18n.locale = locale
      Padrino::Admin::EnglishFallback.new(->(_env) { yield }).call({})
    end

    it 'should be there for no helper that other pages have too' do
      account = Class.new { def self.name; 'Account'; end }.new
      form = Padrino::Helpers::FormBuilder::StandardFormBuilder.new(view.extend(Padrino::Helpers::FormHelpers), account)
      asked = -> { [view.pat(:account), view.pat(:accounts), view.mt(:account), view.mt(:accounts), view.mat(:account, :email), view.mat(:accounts, :name)] }
      @admin_locales.grep(%r{/admin/}).each do |file|
        I18n.locale = File.basename(file, '.yml')
        assert_equal %w[Account Accounts Account Accounts Email Name], asked.call, file
        assert_equal ['add account', nil], [view.pat(:none, default: 'add %{model}', model: :account), I18n.t('models', default: nil)&.dig(:account)]
        assert_match(/>Name/, form.label(:name))
      end
    end

    it 'should be for the model that signs in' do
      I18n.locale = :de
      assert_equal ['Konto', 'Konten', 'Vorname', 'Konto erstellen', 'Konten', 'Nachname, E-Mail'], said
      assert_equal %w[Buyer Name], [view.admin_model_name(:buyer), view.admin_column_name(:buyer, :name)]
      view.settings.stubs(admin_model: 'User')
      assert_equal ['Account', 'Accounts', 'Name', 'Account erstellen', 'Accounts', 'Surname, Email'], said
    end

    it 'should be written as in the middle of a sentence there, but for those of the project' do
      assert_equal ['Account', 'Accounts', 'Name', 'New account', 'accounts', 'surname, email'], said
      I18n.locale = :fr
      assert_equal ['Compte', 'Comptes', 'Prénom', 'Ajouter compte', 'comptes', 'nom, e-mail'], said
      I18n.backend.store_translations(:fr, models: { account: { name: { one: 'Membre' }, attributes: { surname: 'Nom complet' } } })
      assert_equal ['Membre', 'Comptes', 'Prénom', 'Ajouter Membre', 'comptes', 'Nom complet, e-mail'], said
    end

    it "should come after the project's in the same language, and before those in another" do
      english = { name: { one: 'Member', other: 'Members' }, attributes: { name: 'First name', email: 'Email address' } }
      german = { name: { one: 'Mitglied', other: 'Mitglieder' }, attributes: { name: 'Rufname' } }
      ours = ['Konto', 'Konten', 'Vorname', 'Konto erstellen', 'Konten', 'Nachname, E-Mail']
      theirs = ['Mitglied', 'Mitglieder', 'Rufname', 'Mitglied erstellen', 'Mitglieder', 'Nachname, E-Mail']
      in_english = ['Member', 'Members', 'First name', 'New Member', 'Members', 'surname, Email address']
      { {} => ours, { en: english } => ours, { de: german } => theirs, { en: english, de: german } => theirs }.each do |project, words|
        I18n.reload!
        project.each { |locale, texts| I18n.backend.store_translations(locale, models: { account: texts }) }
        assert_equal words, in_admin(:de) { said }, project.keys.inspect
        assert_equal in_english, in_admin(:en) { said } if project[:en]
      end
      I18n.backend.store_translations(:sk, hello: 'Ahoj')
      I18n.available_locales = nil
      assert_equal ['Member'] * 2, in_admin(:sk) { [view.admin_model_name(:account), I18n.t('models.account.name.one')] }, 'a language that neither has'
    end

    it 'should have one text only for one record, and pass over what is no text' do
      I18n.backend.store_translations(:en, models: { letter: { name: 'Mail' }, parcel: { name: { few: 'A', many: 'B' } } })
      assert_equal %w[Mail Mail letters Letters], [view.admin_model_name(:letter), view.admin_model_word(:letter), view.admin_model_word(:letter, 2), view.admin_page_name(:letters)]
      assert_equal %w[Parcel parcel parcels], [view.admin_model_name(:parcel), view.admin_model_word(:parcel), view.admin_model_word(:parcel, 2)]
    end

    it 'should be there in a project that has no English' do
      I18n.available_locales = %i[de]
      assert_equal %w[Konto Buyer], in_admin(:de) { [view.admin_model_name(:account), view.admin_model_name(:buyer)] }
    ensure
      I18n.available_locales = nil
    end

    it "should follow the project's own fallbacks, and none for a text that must be in one language" do
      backend = I18n.backend
      I18n.backend = Class.new(I18n::Backend::Simple) { include I18n::Backend::Fallbacks }.new
      I18n.backend.store_translations(:en, models: { account: { name: { one: 'Member', other: 'Members' } } })
      I18n.backend.store_translations(:'de-AT', hello: 'Servus')
      I18n.available_locales = nil
      words = ['Konto', 'Konten', 'Vorname', 'Konto erstellen', 'Konten', 'Nachname, E-Mail']
      assert_equal([words] * 2, %i[de de-AT].map { |locale| in_admin(locale) { said } })
    ensure
      I18n.locale = :en
      I18n.backend = backend
      I18n.available_locales = nil
    end

    it 'should give way to those of a project locale loaded before Padrino::Admin' do
      Dir.mktmpdir do |dir|
        project_locale = File.join(dir, 'de.yml')
        File.write(project_locale, <<~YAML)
          de:
            padrino:
              admin:
                save: "Projekt-Speichern"
            models:
              account:
                name:
                  one: "Benutzer"
                  other: "Benutzerkonten"
                attributes:
                  email: "Projekt-Mail"
        YAML

        I18n.load_path = (I18n.load_path.flatten - @admin_locales) + [project_locale]
        Padrino::Admin.registered(Object.new)
        I18n.locale = :de

        assert_equal 'Projekt-Speichern', view.pat(:save)
        assert_equal 'Benutzer', view.admin_model_name(:account)
        assert_equal 'Benutzerkonten', view.admin_page_name(:accounts)
        assert_equal 'Projekt-Mail', view.admin_column_name(:account, :email)
        assert_equal 'Nachname', view.admin_column_name(:account, :surname)

        path = [project_locale, @admin_locales]
        I18n.load_path = path.dup
        Padrino::Admin.registered(Object.new)
        assert_equal path, I18n.load_path, 'files that are there in a list of their own'
      end
    end

    it 'should give way to those of an app locale loaded after Padrino::Admin, also to a name without a plural' do
      Dir.mktmpdir do |dir|
        app_locale = File.join(dir, 'fr.yml')
        File.write(app_locale, <<~YAML)
          fr:
            models:
              account:
                name: "Membre"
                attributes:
                  role: "Profil"
        YAML

        I18n.load_path = I18n.load_path.flatten - @admin_locales
        Padrino::Admin.registered(Object.new)
        I18n.load_path << [app_locale]
        I18n.reload!
        I18n.locale = :fr

        assert_equal 'Membre', view.admin_model_name(:account)
        assert_equal 'Comptes', view.admin_page_name(:accounts)
        assert_equal 'Profil', view.admin_column_name(:account, :role)
        assert_equal 'Mot de passe', view.admin_column_name(:account, :password)
      end
    end
  end

  it "should take an empty list or a value that isn't a text for the action's own" do
    page = Object.new.extend(Padrino::Admin::Helpers::SaveHelpers)
    text = 'x'
    [[text, text], [[text], [text]], [{ 'a' => text }, { 'a' => text }]].each { |value, sent| assert page.send(:admin_sent?, value, sent), sent.inspect }
    [nil, true, 5, [], {}, [nil], [[]], { 'a' => nil }].each { |sent| refute page.send(:admin_sent?, sent, sent), sent.inspect }
    refute page.send(:admin_sent?, text.dup, text)
  end

  it 'should show the values of a form as the form builder of the project does' do
    model = Class.new(Sequel::Model(Sequel.mock(columns: %i[id name method])[:people]))
    builder = Class.new(Padrino::Helpers::FormBuilder::AbstractFormBuilder) do
      protected

      def field_value(field); super.to_s.upcase; end
    end
    page = Object.new.extend(Padrino::Admin::Helpers::FieldHelpers, Padrino::Helpers::FormHelpers)
    form = page.send(:builder_instance, model.call(id: 1, name: 'ann', method: 'cash'), builder: builder)
    assert_equal(%w[ANN cash], %i[name method].map { |field| form.send(:field_value, field) })
  end
end
