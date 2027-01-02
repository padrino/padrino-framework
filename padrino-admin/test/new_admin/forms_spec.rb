require_relative 'helper'

describe 'A form' do
  BLANK = "can't be blank".freeze
  # What a booking can't be without.
  BOOKING = { 'booking[units]' => '5', 'booking[price]' => '1.5', 'booking[starts_on]' => '2026-01-02', 'booking[team_id]' => '1', 'booking[active]' => '1' }.freeze

  def field(name)
    input = shown.at_css("[name='#{name}']")
    [input['value'], input['aria-invalid'], input['aria-describedby'].to_s.split.map { |hint| shown.at_css("##{hint}").text }]
  end

  def row(table, id)
    names = stored("SELECT name FROM pragma_table_info('#{table}')").flatten
    names.zip(stored("SELECT * FROM #{table} WHERE id = #{id}").first).to_h
  end

  it 'has a field that fits each column, in the order of the table' do
    kinds = lambda do |path|
      inputs = visit(path).css('.admin-form .card-body [name]').reject { |input| input['type'] == 'hidden' }
      inputs.to_h { |input| [input['name'][/\[(.*)\]/, 1], [input.name == 'input' ? input['type'] : input.name, input['step'], input['dir']].compact] }
    end
    assert_equal({ 'title' => %w[text auto], 'units' => %w[number], 'price' => %w[number any], 'weight' => %w[number any], 'sent_on' => %w[date], 'sent_at' => %w[datetime-local any],
                   'opens_at' => %w[time any], 'boxes' => %w[number], 'code' => %w[text auto], 'ref' => %w[text auto], 'parent_id' => %w[number] }, kinds.call('/admin/parcels/new'))
    pages = kinds.call('/admin/pages/new')
    { 'body' => %w[textarea auto], 'state' => %w[select], 'rank' => %w[number], 'author_id' => %w[select], 'country_code' => %w[text auto],
      'author_name' => %w[text auto], 'ghost_id' => %w[number] }.each { |name, kind| assert_equal kind, pages[name], name }
    assert_equal %w[number], pages['about_id'], 'a link to any model' unless ON_SEQUEL
    assert_equal %w[title slug body state rank], pages.keys.first(5)
    refute_includes pages, 'created_at'
    assert_equal %w[select], kinds.call('/admin/buyers/new')['vip'], 'yes, no or none'
    assert_equal %w[checkbox], kinds.call('/admin/bookings/new')['active']
    account = { 'name' => %w[text auto], 'surname' => %w[text auto], 'email' => %w[text auto], 'role' => %w[select], 'password' => %w[password], 'password_confirmation' => %w[password] }
    assert_equal account, kinds.call('/admin/accounts/new')
    assert_equal ['email', nil], [shown.at_css('[name="account[email]"]')['inputmode'], visit('/admin/pages/new').at_css('[name="page[slug]"]')['inputmode']]
  end

  it 'says what a field holds, and starts at the first one' do
    page = visit('/admin/pages/new')
    assert_equal ['New page', "New page \u00B7 Sample Project Admin", ['page_title']], [page.at_css('h1').text, page.at_css('title').text, page.css('[autofocus]').map { |input| input['id'] }]
    # The model wants a title only at times, and Active Record says so.
    assert_equal ['Title', 'Slug (required)', 'Body', 'State'], page.css('label').first(4).map(&:text) unless ON_SEQUEL
    assert_equal 0, page.css('[required]').size, 'the model says what is wrong'
    assert_match(/\ATimes are in \S+\.\z/, field('page[published_at]').last.first)
    add :parcels, title: 'P'
    assert_equal ['Edit P', %w[Parcels P]], [visit('/admin/parcels/edit/1').at_css('h1').text, shown.css('.breadcrumb li').map { |item| item.text.strip }]
  end

  it 'saves a record, and says so with a link to it' do
    save('/admin/buyers/new', 'buyer[name]' => 'Zoë <b>', 'buyer[vip]' => '1')
    browser.follow_redirect!
    assert_equal(['Buyer Zoë <b>', '/admin/buyers/show/1'], shown.at_css('main > .alert a').then { |link| [link.text, link['href']] })
    assert_equal ['Zoë <b>', 1], row('buyers', 1).values_at('name', 'vip')
    save('/admin/buyers/edit/1', 'buyer[vip]' => '0', 'save_and_continue' => '1')
    browser.follow_redirect!
    assert_equal ['/admin/buyers/edit/1', 0], [browser.last_request.fullpath, row('buyers', 1)['vip']]
    assert_nil visit('/admin/buyers').at_css('main > .alert'), 'the message is there once'
    assert_equal '/admin/buyers/edit/2', address(save('/admin/buyers/new', 'buyer[name]' => 'B', 'save_and_continue' => '1')['Location'])
    # Where a form that couldn't be saved leaves the browser.
    { 'create' => 'new', 'update/1' => 'edit/1' }.each do |address, page|
      browser.get("/admin/buyers/#{address}?page=2")
      assert_equal "/admin/buyers/#{page}?page=2", address(browser.last_response['Location'])
    end
  end

  it 'keeps what was typed also when a validation of the model raises on it' do
    assert_equal 200, save('/admin/parcels/new', 'parcel[title]' => 'Raises', 'parcel[units]' => 'a few').status
    assert_equal ['#parcel_units', 'Raises', 'a few'], [problems[0][1], *%w[title units].map { |name| shown.at_css("[name='parcel[#{name}]']")['value'] }]
  end

  it 'refuses a link to a missing record, without asking the reader of the model' do
    add :teams, title: 'Core'
    add :buyers, *Array.new(201) { |i| { name: "B#{i}" } }
    typed = { 'page[title]' => 'A', 'page[slug]' => 'a' }
    [[:returns, Buyer.new], [:returns, Buyer.first], [:raises, NoMethodError]].each.with_index(1) do |answer, id|
      Page.any_instance.stubs(:author).public_send(*answer)
      ['99999', '9' * 30, '1a', '1.0'].each do |missing|
        save('/admin/pages/new', typed.merge('page[author_id]' => missing))
        assert_equal [['Author must match an existing record', '#page_author_id']], problems
      end
      assert_equal 302, save('/admin/pages/new', typed.merge('page[author_id]' => id.to_s, 'page[slug]' => "a#{id}")).status
    end
  end

  it 'refuses the keys that a foreign key would' do
    add :countries, code: 'no', name: 'Norge'
    add :buyers, name: 'Ada', surname: 'Byron', country_code: 'no'
    broken = ->(model, column, *keys) { keys.select { |key| Padrino::Admin::ModelInfo.new(model).broken_key?(column, key) } }
    assert_equal [2], broken.call(Page, 'author_id', 1, 2)
    assert_equal %w[xx NO], broken.call(Page, 'country_code', 'no', 'xx', 'NO')
    assert_equal %w[Bob], broken.call(Page, 'author_name', 'Ada', 'Bob'), 'by another column than the key'
    assert_empty broken.call(Page, 'ghost_id', 9), 'a model that is missing'
    assert_empty broken.call(Page, 'about_id', 9), 'any kind of record'
    assert_empty broken.call(Page, 'title', 'x')

    records = Buyer.superclass == Sequel::Model if defined?(Sequel::Model)
    # Adds a link to a page's model, which may leave out all records by a scope.
    link = lambda do |column, target, hide = false|
      Class.new(Page) do
        define_singleton_method(:name) { 'Page' }
        next belongs_to(:other, *(-> { where(name: 'x') } if hide), class_name: target, foreign_key: column) unless records

        many_to_one(:other, class: target.to_sym, key: column) { |rows| hide ? rows.where(name: 'x') : rows }
      end
    end
    assert_equal [2], broken.call(link.call(:author_id, 'Buyer', true), 'author_id', 1, 2)
    assert_empty broken.call(link.call(:author_id, 'String'), 'author_id', 2), 'also something that is no record'
    assert_empty broken.call(link.call(:about_id, 'Buyer'), 'about_id', 2), 'also any kind of record' unless records
    add :letters, title: 'Hello'
    assert_equal [2], broken.call(link.call(:state, 'Reminder'), 'state', 1, 2), 'a row of another class in the same table'

    own = Class.new(Buyer) { records ? set_dataset(:countries) : self.table_name = 'countries' }
    records ? own.set_primary_key(:code) : own.primary_key = 'code'
    Object.const_set(:OwnBuyer, own)
    assert_equal %w[xx], broken.call(link.call(:title, 'OwnBuyer'), 'title', 'no', 'xx'), 'a table of its own'

    Object.const_set(:HiddenCountry, Class.new(Country) { records ? set_dataset(dataset.where(name: 'x')) : default_scope { where(name: 'x') } })
    assert_nil HiddenCountry.first
    assert_equal %w[xx], broken.call(link.call(:title, 'HiddenCountry'), 'title', 'no', 'xx')
  ensure
    %i[HiddenCountry OwnBuyer].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name, false) }
  end

  it 'takes an enum value as the model does, also where it is a link' do
    records = Sale.superclass == Sequel::Model if defined?(Sequel::Model)
    sale = Class.new(Sale) do
      define_singleton_method(:name) { 'Sale' }
      records ? many_to_one(:step, class: :Buyer, key: :status) : belongs_to(:step, class_name: 'Buyer', foreign_key: :status, optional: true)
    end
    app = SampleProject::Admin.new!
    app.stubs(:current_account).returns(nil)
    assert app.admin_save(record = sale.new, { 'status' => 'paid', 'stage' => 'packed' }, true, %w[status stage]), record.errors.to_a.inspect
    assert_equal 1, row('sales', 1)['status']
  end

  it 'shows what is wrong at the top and at its field, and keeps what was typed' do
    add :teams, title: 'Core'
    add :buyers, *Array.new(201) { |i| { name: "B#{i}" } }
    assert_equal 200, save('/admin/pages/new', 'page[body]' => 'typed', 'page[author_id]' => '99999').status
    missing = ['Author must match an existing record', '#page_author_id']
    assert_equal [["Title #{BLANK}", '#page_title'], ["Slug #{BLANK}", '#page_slug'], missing], problems
    assert_equal ["Error: New page \u00B7 Sample Project Admin", ['alert alert-danger']], [shown.at_css('title').text, shown.css('[autofocus]').map { |input| input['class'] }]
    hint = 'Enter a valid ID (more than 200 records).'
    assert_equal [['', 'true', ["Title #{BLANK}"]], ['99999', 'true', [hint, missing[0]]]], [field('page[title]'), field('page[author_id]')]
    assert_equal ['typed', nil], [shown.at_css('textarea').text.strip, shown.at_css('textarea')['aria-invalid']]

    typed = { 'page[title]' => 'A', 'page[slug]' => 'a' }
    submit(shown.at_css('form.admin-form'), typed.merge('page[author_id]' => '12a'))
    assert_equal ['12a', 'true', [hint, missing[0]]], field('page[author_id]')
    assert_equal 302, submit(shown.at_css('form.admin-form'), typed.merge('page[author_id]' => '')).status
    assert_equal ['A', nil, 'typed'], row('pages', 1).values_at('title', 'author_id', 'body')

    save('/admin/pages/edit/1', 'page[author_id]' => '99999', 'page[title]' => 'Another')
    assert_equal ['Edit A', [missing]], [shown.at_css('h1').text, problems]
    assert_equal 302, submit(shown.at_css('form.admin-form'), 'page[author_id]' => '7').status
    run_sql 'UPDATE pages SET author_id = 88888'
    assert_equal 302, save('/admin/pages/edit/1', 'page[title]' => 'Renamed').status
    assert_equal ['Renamed', 88_888], row('pages', 1).values_at('title', 'author_id'), 'a link that was broken before'
  end

  it 'says what the database refused, and raises its other errors' do
    add :teams, title: 'Core'
    add :pages, title: 'First', slug: 'first'
    save('/admin/pages/new', 'page[title]' => 'Second', 'page[slug]' => 'first')
    assert_equal [[['Slug is already taken', '#page_slug']], 'Second'], [problems, field('page[title]').first]
    assert_equal 302, submit(shown.at_css('form.admin-form'), 'page[slug]' => 'second').status
    save('/admin/pages/edit/2', 'page[slug]' => 'first')
    assert_equal [['Slug is already taken', '#page_slug']], problems
    save('/admin/parcels/new', 'parcel[weight]' => '2000')
    assert_equal [['It is too heavy', nil]], problems, 'what is wrong with no field in particular'
    assert_equal 302, save('/admin/pages/new', 'page[title]' => 'Third', 'page[slug]' => 'third', 'page[ghost_id]' => '5').status, 'a link to a model that is missing'
    save('/admin/pages/new', 'page[title]' => 'NULL', 'page[slug]' => 'null')
    assert_equal [["Title #{BLANK}", '#page_title']], problems, 'what a callback left out'
    run_sql 'PRAGMA foreign_keys = ON'
    save('/admin/bookings/new', BOOKING.merge('booking[team_id]' => '1', 'booking[country_code]' => 'xx'))
    assert_equal [['Country code must match an existing record', '#booking_country_code']], problems
    run_sql 'CREATE TRIGGER stop BEFORE INSERT ON countries BEGIN SELECT RAISE(ABORT, "stopped"); END'
    assert_equal 500, save('/admin/countries/new', 'country[code]' => 'xx').tap { run_sql 'DROP TRIGGER stop' }.status
    assert_equal 'Something went wrong', shown.at_css('h1').text
  end

  it 'refuses a number, a date or an enum that is none, and saves nothing of the record' do
    add :parcels, title: 'P', units: 5, price: 1.5, sent_on: '2026-01-02', sent_at: '2026-01-02 03:04:05', opens_at: '2000-01-01 09:30:00'
    { 'units' => %W[abc 1.5 1e3 99999999999999999999 #{ON_SEQUEL ? 'x' : 40_000}], 'price' => %w[1,5 123456], 'weight' => %w[heavy], 'sent_on' => %w[soon 2026-02-30 0000-01-01],
      'sent_at' => %w[now 2026-13-01T00:00:00], 'opens_at' => %w[noon 25:00] }.each do |column, texts|
      texts.each do |text|
        assert_equal 200, save('/admin/parcels/edit/1', "parcel[#{column}]" => text, 'parcel[title]' => 'Q').status, text
        assert_equal [["#parcel_#{column}"], text], [problems.map(&:last), field("parcel[#{column}]").first]
      end
    end
    assert_equal ['P', 5], row('parcels', 1).values_at('title', 'units')
    run_sql 'UPDATE parcels SET price = -1 WHERE id = 1'
    save('/admin/parcels/edit/1', 'parcel[price]' => 'a lot')
    assert_equal [["Price isn't valid", '#parcel_price']], problems, 'nothing about the price it had'
    good = { 'units' => " -7\u00A0", 'price' => '1234.50', 'weight' => '1e3', 'sent_on' => '2027-03-04', 'sent_at' => '2027-03-04T05:06:07', 'opens_at' => '10:20' }
    assert_equal 302, save('/admin/parcels/edit/1', good.transform_keys { |column| "parcel[#{column}]" }).status, problems.inspect
    saved = row('parcels', 1)
    assert_equal [-7, 1234.5, 1000.0], saved.values_at('units', 'price', 'weight')
    assert_equal ['2027-03-04', '2027-03-04 05:06:07', '10:20:00'], [saved['sent_on'].to_s, saved['sent_at'].to_s[0, 19], saved['opens_at'].to_s[/\d\d:\d\d:\d\d/]]
    save('/admin/parcels/edit/1', good.keys.to_h { |column| ["parcel[#{column}]", ''] })
    assert_equal [nil], row('parcels', 1).values_at(*good.keys).uniq

    add :teams, title: 'Core'
    add :pages, title: 'A', slug: 'a', state: 1
    assert_equal 200, save('/admin/pages/edit/1', 'page[state]' => 'gone').status
    assert_equal [['State must be one of the choices', '#page_state']], problems
    assert_equal 1, row('pages', 1)['state']
  end

  it "raises what the database says about another table, which isn't about the field of that name" do
    add :pages, title: 'A', slug: 'a'
    ["NULL, 'b'", "'B', 'a'"].each do |values|
      assert_equal 500, save('/admin/parcels/new', 'parcel[title]' => 'Logged', 'parcel[code]' => values).status, values
    end
    assert_equal 0, stored('SELECT count(*) FROM parcels').flatten.first
  end

  it 'clears a column of a type of its own, and asks PostgreSQL whether that takes a text' do
    add :parcels, title: 'P', ref: 'x'
    assert_equal 302, save('/admin/parcels/edit/1', 'parcel[ref]' => '').status
    assert_nil row('parcels', 1)['ref']

    asked = []
    answer = lambda do |sql, *|
      asked << sql
      raise(ON_SEQUEL ? Sequel::DatabaseError : ActiveRecord::StatementInvalid, 'invalid input syntax') if sql.include?('zz') && !sql.include?('macaddr')
    end
    if ON_SEQUEL
      model = Class.new(Sequel::Model(Sequel.mock(host: 'postgres', fetch: answer)[:things]))
      model.instance_variable_set(:@db_schema, ref: { type: nil, db_type: 'uuid' }, title: { type: :string, db_type: 'text' }, size: { type: nil, db_type: '"Size"' },
                                               tags: { type: nil, db_type: 'text[]' })
    else
      model = Class.new(ActiveRecord::Base) { self.table_name = 'things' }
      database = stub(adapter_name: 'PostgreSQL', quote: "'zz'")
      database.define_singleton_method(:select_value) { |sql| answer.call(sql) }
      types = { 'ref' => :uuid, 'title' => :text, 'place' => :point, 'size' => :enum, 'tags' => :text, 'other' => :macaddr }
      reads = types.merge('place' => nil).to_h { |name, type| [name, stub(type: type, cast: ('zz' unless name == 'other'))] }
      names = { 'size' => '"Size"', 'tags' => 'text[]' }
      model.stubs(columns_hash: types.to_h { |name, type| [name, stub(sql_type: names.fetch(name, type.to_s), type: type)] }, connection: database)
      model.define_singleton_method(:type_for_attribute) { |name| reads.fetch(name) }
      model.define_singleton_method(:transaction) do |requires_new: false, &block|
        asked << 'SAVEPOINT' if requires_new
        block.call
      rescue ActiveRecord::Rollback
        nil
      end
    end
    info = Padrino::Admin::ModelInfo.new(model)
    assert_equal [false, true], [info.holds?('ref', 'zz'), info.holds?('title', 'zz')]
    assert info.holds?('place', 'zz'), "a type of the model's own" unless ON_SEQUEL
    assert_equal ["SELECT CAST('zz' AS uuid) IS NULL"], asked.grep(/zz/)
    refute info.holds?('size', 'zz')
    refute info.holds?('tags', 'zz')
    assert_equal [%(SELECT CAST('zz' AS "Size") IS NULL), "SELECT CAST('zz' AS text[]) IS NULL"], asked.grep(/zz/).drop(1)

    asked.clear
    ON_SEQUEL ? model.db.transaction { info.holds?('ref', 'zz') } : info.holds?('ref', 'zz')
    asked.concat(model.db.sqls) if ON_SEQUEL
    assert_includes asked.join("\n"), 'SAVEPOINT', 'the transaction that is open goes on after an error'
    refute info.holds?('other', 'zz'), 'nothing for the ORM, though the database takes it' unless ON_SEQUEL
  end

  it 'keeps the word for a value that the enum no longer has, in the menu' do
    I18n.backend.store_translations(:en, models: { sale: { values: { stage: { lost: 'Lost at sea' } } } })
    add :sales, number: 'S1', stage: 'lost'
    visit '/admin/sales/edit/1'
    option = shown.at_css('#sale_stage option[selected]')
    assert_equal ['Lost at sea', 'lost'], [option.text, option['value']]
  ensure
    I18n.backend.reload!
  end

  # The databases take each of these in their own way, or not at all.
  ["a\xFF", "a\0b"].each do |typed|
    it "refuses #{typed.inspect}, which isn't text, in any field and keeps what the record had" do
      add :countries, code: 'no', name: 'Norge'
      add :buyers, name: 'A', country_code: 'no', manager_id: 1, vip: true
      add :parcels, title: 'P', units: 5, boxes: 1, code: 'c'
      add :teams, title: 'Core'
      add :pages, title: 'A', slug: 'a', body: 'x', author_name: 'A', team_id: 1
      { 'buyers' => %w[name country_code manager_id vip], 'parcels' => %w[title units boxes code], 'pages' => %w[body author_name team_id] }.each do |table, columns|
        before = row(table, 1)
        columns.each do |column|
          name = "#{table.chomp('s')}[#{column}]"
          assert_equal 200, save("/admin/#{table}/edit/1", name => typed).status, name
          assert_match(/ isn't valid\z/, problems.first.first, name)
          assert_equal ['true', 1], [shown.at_css("[name='#{name}']:not([type=hidden])")['aria-invalid'], problems.size], name
        end
        assert_equal before, row(table, 1)
        assert_equal 200, save("/admin/#{table}/new", "#{table.chomp('s')}[#{columns.first}]" => typed).status
      end
      assert_equal [404, 302], [browser.get("/admin/countries/show/#{CGI.escape(typed)}").status, browser.get("/admin/countries/delete?ids[]=#{CGI.escape(typed)}").status]
    end
  end

  it 'lets the model change what was typed before looking at it' do
    save('/admin/parcels/new', 'parcel[code]' => '  1234567890  ', 'parcel[boxes]' => 'a dozen')
    assert_equal ['1234567890', 12], row('parcels', 1).values_at('code', 'boxes')
    save('/admin/parcels/new', 'parcel[code]' => '12345678901')
    assert_equal [[['Code is too long (maximum is 10 characters)', '#parcel_code']], '12345678901'], [problems, field('parcel[code]').first]
    assert_equal 1, stored('SELECT count(*) FROM parcels').flatten.first
    run_sql "UPDATE parcels SET code = 'longer than it could be'"
    assert_equal 302, save('/admin/parcels/edit/1', 'parcel[units]' => '1').status, 'a text that was there before'

    # The model fills in a team.
    add :teams, title: 'Core'
    save('/admin/pages/new', 'page[title]' => 'A', 'page[slug]' => 'a', 'page[team_id]' => '')
    assert_equal [1, nil], row('pages', 1).values_at('team_id', 'template_id')
  end

  it 'has menus for enums, links and roles, with a blank where the model takes that' do
    add :teams, title: ''
    add :templates, name: '<i>Long</i>'
    visit('/admin/pages/new')
    assert_equal [['Not set', '', false], ['Draft', 'draft', false], ['Published', 'published', false]], options(shown, 'page[state]')
    assert_equal [['', '', false], ['<i>Long</i>', '1', false]], options(shown, 'page[template_id]')
    assert_equal [['', '', false], ['#1', '1', false]], options(shown, 'page[team_id]'), 'nothing is chosen for a new page'
    add :pages, title: 'A', slug: 'a', team_id: 1, template_id: 9, state: 7
    visit('/admin/pages/edit/1')
    assert_equal [['7', '7', true]], options(shown, 'page[state]').select(&:last), 'a value without a name'
    assert_equal [['#9', '9', true]], options(shown, 'page[template_id]').select(&:last), 'a record that is gone'
    assert_equal(ON_SEQUEL ? ['', '1'] : ['1'], options(shown, 'page[team_id]').map { |option| option[1] })
    assert_includes options(visit('/admin/sales/new'), 'sale[stage]').map(&:last), false
    add :sales, stage: 'packed'
    assert_equal ['In transit', 'Packed'], options(visit('/admin/sales/edit/1'), 'sale[stage]').map(&:first).sort, 'a column that is always set'

    run_sql "UPDATE accounts SET role = 'auditor' WHERE id = 2"
    roles = options(visit('/admin/accounts/edit/2'), 'account[role]')
    assert_equal %w[admin auditor clerk editor mover packer reader seller usher viewer], roles.map(&:first).sort
    assert_equal [['auditor', 'auditor', true]], roles.select(&:last)
    assert_equal 302, save('/admin/accounts/edit/2', 'account[name]' => 'Ed').status
    assert_equal 200, save('/admin/accounts/edit/2', 'account[role]' => 'owner').status
    assert_equal [['Role must be one of the choices', '#account_role']], problems
    assert_equal %w[Ed auditor], row('accounts', 2).values_at('name', 'role')

    answers = [['Not set', '', true], ['Yes', 'true', false], ['No', 'false', false]]
    add :buyers, name: 'A'
    assert_equal answers.map { |name, value, _| [name, value, false] }, options(visit('/admin/buyers/new'), 'buyer[vip]')
    { 'true' => 1, 'false' => 0, '' => nil }.each do |answer, held|
      save('/admin/buyers/edit/1', 'buyer[vip]' => answer)
      assert_equal([held], [row('buyers', 1)['vip']].map { |vip| { 't' => 1, 'f' => 0 }.fetch(vip, vip) })
      assert_equal answer, options(visit('/admin/buyers/edit/1'), 'buyer[vip]').find(&:last)&.at(1).to_s
    end
  end

  # Rows with a value of each kind that a field shows in another way than the column holds it, or not at all.
  def awkward_rows
    add :countries, code: 'no', name: 'Norge'
    add :teams, title: "Core\nteam"
    add :buyers, { name: "1 Main St\nOslo", surname: 'a & "b" <i>', country_code: '', manager_id: 9, vip: true }, { name: '', manager_id: 1, vip: false }, { name: "a\r\nb" }
    add :pages, { title: 'A', slug: 'a', body: "\n x\ny\r\nz ", state: 1, author_id: 99, team_id: 1 },
        { title: 'B', slug: ' b ', body: '', state: 0, author_id: 1, team_id: 1, published_at: '2026-01-02 03:04:05.678901' },
        { title: 'C', slug: 'c', team_id: 1, published_at: '2026-01-02 03:04:00', template_id: 7, author_name: "1 Main St\nOslo" }
    add :parcels, { title: 'P', units: 5, price: 1.5, weight: 2.25, sent_on: '2026-01-02', sent_at: '2026-01-02 03:04:00.5', opens_at: '2000-01-01 09:30:15.25', code: 'longer than ten' },
        { title: 'Q', units: 0, price: 0, weight: 1.0e-7, sent_at: '2026-01-02 03:04:05.000999', opens_at: '2000-01-01 09:30:00', boxes: -3, parent_id: 1 }, { title: nil }
    run_sql 'UPDATE parcels SET weight = -9e999 WHERE id = 3'
    add :bookings, { units: 1, price: 0.1, starts_on: '2026-01-02', team_id: 1, active: false, filled: 1, open: nil },
        { units: 2, price: 100, starts_on: '2026-01-02', team_id: 1, active: true, filled: 2, country_code: 'no' }
    add :jobs, { title: 'J' }, { title: 'K', made_on: '2026-01-02', note: "a\nb", rush: false, state: 2, signed: true, size: 'xl', buyer_id: 1 }
    add :sales, { stage: 'packed' }, { stage: 'packed', status: 1, total: 12.3, placed_at: '2026-01-02 03:04:05.5', opens_at: '2000-01-01 09:30:00', remarks: "a\r\nb", urgent: true }
    add :texts, { title: 'T' }, { answer: true, mood: 'warm', author_code: '' }
  end

  it 'changes nothing when it is saved as it is' do
    awkward_rows
    %w[countries buyers pages parcels bookings jobs sales texts accounts].each do |table|
      stored("SELECT #{table == 'countries' ? 'code' : 'id'} FROM #{table}").flatten.each do |id|
        rows = "SELECT * FROM #{table}"
        before = stored(rows)
        assert_equal 302, save("/admin/#{table}/edit/#{id}").status, [table, id, problems].inspect
        names = stored("SELECT name FROM pragma_table_info('#{table}')").flatten
        changed = before.zip(stored(rows)).flat_map { |old, new| names.zip(old, new).reject { |name, was, is| was == is || name == 'lock_version' } }
        assert_empty changed, table
      end
    end
  end

  it 'keeps the empty values of a record without the script of the page too' do
    { buyers: { name: 'B' }, parcels: { title: 'P' }, jobs: { title: 'J' } }.each { |table, row| add table, row }
    %w[buyers parcels jobs].each do |table|
      before = row(table, 1)
      form = visit("/admin/#{table}/edit/1").at_css('form.admin-form')
      assert_equal 302, browser.post(form['action'], URI.encode_www_form(fields(form))).status, problems.inspect
      assert_empty(row(table, 1).reject { |name, value| before[name] == value || name == 'lock_version' })
    end
  end

  it 'keeps a value whose field shows a text that its column does not read, as that of an interval' do
    add :parcels, title: 'P', ref: 'an hour'
    Parcel.any_instance.stubs(:ref).returns(3600)
    form = visit('/admin/parcels/edit/1').at_css('form.admin-form')
    assert_equal '3600', form.at_css('[name="parcel[ref]"]')['value']
    assert_equal 302, browser.post(form['action'], URI.encode_www_form(fields(form))).status, problems.inspect
    assert_equal 'an hour', row('parcels', 1)['ref']
  end

  # The edit form of a page after an action of the project's own refused a save.
  def refused_page(own, typed)
    add :teams, title: 'T'
    add :pages, title: 'P', slug: 'p', body: 'old', team_id: 1
    form = visit('/admin/pages/edit/1').at_css('form.admin-form')
    yield form if block_given?
    SampleProject::Admin.define_method(:admin_save, &own)
    assert_equal 200, submit(form, typed).status
    shown.at_css('form.admin-form')
  ensure
    SampleProject::Admin.send(:remove_method, :admin_save)
  end

  it 'sends what was typed again after an action that refuses a save without an error on the record' do
    own = lambda do |record, values, *|
      record.body = values['body']
      flash.now[:error] = 'Closed today'
      false
    end
    form = refused_page(own, 'page[body]' => 'new')
    assert_nil form.at_css('.alert-danger')
    assert_equal '["page[body]"]', form['data-sent']
    assert_equal 302, submit(form).status
    assert_equal %w[p new], row('pages', 1).values_at('slug', 'body')
  end

  it 'saves an empty text for a new record whose column needs one' do
    assert_equal 302, save('/admin/titles/new', 'title[name]' => '').status
    assert_equal [['']], stored('SELECT name FROM titles')
  end

  it 'shows what the record has once it is saved, not what was typed' do
    own = lambda do |record, *rest|
      Padrino::Admin::Helpers::SaveHelpers.instance_method(:admin_save).bind_call(self, record, *rest)
      record.slug = 'as stored'
      false
    end
    form = refused_page(own, 'page[slug]' => 'As Typed', 'page[body]' => 'new')
    assert_equal ['As Typed', 'new'], row('pages', 1).values_at('slug', 'body')
    assert_equal 'as stored', form.at_css('#page_slug')['value']
  end

  it 'sends a field again that an action takes out of the values before it saves' do
    own = lambda do |record, values, *|
      body = values.delete('body')
      Padrino::Admin::Helpers::SaveHelpers.instance_method(:admin_save).bind_call(self, record, values).tap { record.body = body }
    end
    form = refused_page(own, 'page[slug]' => '', 'page[body]' => 'new')
    assert_equal ['page[body]', 'page[slug]'], JSON.parse(form['data-sent']).sort
    assert_equal 302, submit(form, 'page[slug]' => 'q').status
    assert_equal %w[q new], row('pages', 1).values_at('slug', 'body')
  end

  it 'sets the columns that somebody changed, and hands on what is not a column' do
    repeated = []
    somebody_else = -> { run_sql "UPDATE pages SET body = 'by somebody else' WHERE id = 1" }
    own = lambda do |record, values, *|
      somebody_else.call
      record.define_singleton_method(:slug_again=) { |text| repeated << text }
      Padrino::Admin::Helpers::SaveHelpers.instance_method(:admin_save).bind_call(self, record, values, false, %i[body slug slug_again])
    end
    form = refused_page(own, 'page[slug]' => 'q') { |page| page.at_css('#page_slug').add_next_sibling('<input name="page[slug_again]" value="came">') }
    assert_equal ['came'], repeated
    assert_equal %w[q old], [form.at_css('#page_slug')['value'], form.at_css('#page_body').text.strip]
    assert_equal '["page[slug]"]', form['data-sent']
    submit(form)
    assert_equal ['q', 'by somebody else'], row('pages', 1).values_at('slug', 'body')
  end

  it 'sets what the action gives a column, also the text that came with the form' do
    given = {}
    save = Padrino::Admin::Helpers::SaveHelpers.instance_method(:admin_save)
    own = ->(record, values, *) { save.bind_call(self, record, values.merge(given)) }
    form = refused_page(->(*) { false }, {})
    token = form.at_css('[name=authenticity_token]')['value']
    SampleProject::Admin.define_method(:admin_save, &own)
    [[{}, 'old'], [{ 'body' => 'merged' }, 'merged'], [{ 'body' => 'sent' }, 'sent'], [{ 'body' => nil }, nil]].each do |change, stored|
      given.replace(change)
      browser.put('/admin/pages/update/1', { page: { slug: 'q', body: 'sent' }, changed_fields: '["page[slug]"]', authenticity_token: token })
      assert_equal ['q', stored], row('pages', 1).values_at('slug', 'body'), change.inspect
    end
  ensure
    SampleProject::Admin.send(:remove_method, :admin_save)
  end

  it 'sets whatever the action gives a column that nobody changed, whatever came for it' do
    rule = nil
    save = Padrino::Admin::Helpers::SaveHelpers.instance_method(:admin_save)
    own = ->(record, values, *) { save.bind_call(self, record, rule.call(values)) }
    form = refused_page(->(*) { false }, {})
    token = form.at_css('[name=authenticity_token]')['value']
    SampleProject::Admin.define_method(:admin_save, &own)
    ['', '&page[body]', '&page[body]=', '&page[body]=x', '&page[body]=ruled', '&page[body][]', '&page[body][]=x', '&page[body][k]', '&page[body][k]=x'].each do |came|
      [nil, '', 'ruled'].each do |ruled|
        run_sql("UPDATE pages SET body = 'old', slug = 'p'")
        rule = ->(values) { values.merge('body' => ruled) }
        body = "_method=put&page[slug]=q&changed_fields=[\"page[slug]\"]&authenticity_token=#{Rack::Utils.escape(token)}#{came}"
        browser.post('/admin/pages/update/1', body)
        assert_equal ['q', ruled.to_s], row('pages', 1).values_at('slug', 'body').map(&:to_s), "#{came} #{ruled.inspect}"
      end
    end
  ensure
    SampleProject::Admin.send(:remove_method, :admin_save)
  end

  it 'takes a name of an enum or a role from the action as a symbol, and what the database holds for it' do
    save = Padrino::Admin::Helpers::SaveHelpers.instance_method(:admin_save)
    given = {}
    add :sales, number: 'S1', stage: 'packed', status: 0
    SampleProject::Admin.define_method(:admin_save) { |record, values, *| save.bind_call(self, record, values.merge(given)) }
    [[:paid, 1], ['pending', 0], [1, 1], [nil, nil]].each do |status, stored|
      given.replace('status' => status, 'stage' => :in_transit)
      assert_equal 302, save('/admin/sales/edit/1', 'sale[number]' => 'S2').status, status.inspect
      assert_equal ['S2', stored, 'in_transit'], row('sales', 1).values_at('number', 'status', 'stage')
    end
    given.replace('role' => :editor)
    assert_equal 302, save('/admin/accounts/edit/2', 'account[name]' => 'Q').status
    assert_equal %w[Q editor], row('accounts', 2).values_at('name', 'role')
  ensure
    SampleProject::Admin.send(:remove_method, :admin_save)
  end

  it 'takes a changed field of another record in the form for that one' do
    add :teams, title: 'T'
    add :pages, title: 'P', slug: 'p', body: 'by somebody else', team_id: 1
    form = visit('/admin/pages/edit/1').at_css('form.admin-form')
    form.at_css('#page_body').content = 'as it was'
    assert_equal 302, submit(form, 'team[body]' => 'new', 'page[slug]' => 'q').status
    assert_equal ['q', 'by somebody else'], row('pages', 1).values_at('slug', 'body')
  end

  it 'takes every field when the list of the changed ones is missing or odd' do
    add :teams, title: 'T'
    add :pages, title: 'P', slug: 'p', body: 'old', team_id: 1
    [nil, '', '{', '5', '[1]', "\xFF", '["\\ud800', "[\"page[\xFF]\"]"].each_with_index do |list, index|
      token = visit('/admin/pages/edit/1').at_css('[name=authenticity_token]')['value']
      browser.put('/admin/pages/update/1', { page: { body: "new #{index}" }, changed_fields: list, authenticity_token: token }.compact)
      assert_equal "new #{index}", row('pages', 1)['body'], list.inspect
    end
  end

  it 'tells the answer to a save that changed nothing from a page that was opened' do
    add :pages, title: 'P', body: 'old' # without the slug that it needs
    %w[new edit/1].each do |path|
      form = visit("/admin/pages/#{path}").at_css('form.admin-form')
      assert_equal 'false', form['data-sent']
      assert_equal 200, submit(form).status
      assert_equal '[]', shown.at_css('form.admin-form')['data-sent']
    end
  end

  it 'names what the request sent, also outside the model and in odd bytes' do
    form = visit('/admin/pages/new').at_css('form.admin-form')
    token = CGI.escape(form.at_css('[name=authenticity_token]')['value'])
    browser.post('/admin/pages/create', "page[slug]=&page[a%22%3Cb%3E]=1&page[tags][]=1&tag_ids[]=2&page[%FF]=3&other=4&authenticity_token=#{token}")
    assert_equal ['page[slug]', 'page[a"<b>]', 'page[tags]', "page[\uFFFD]", 'tag_ids[]'], JSON.parse(shown.at_css('form.admin-form')['data-sent'])
  end

  if ON_SEQUEL
    it 'keeps a time in the hour that comes twice in autumn' do
      zone = ENV['TZ']
      ENV['TZ'] = 'Europe/Berlin'
      Sequel.database_timezone = :utc
      Sequel.application_timezone = :local
      # The second of the two hours after two: a form can't say which.
      add :parcels, title: 'P', sent_at: '2026-10-25 01:30:00'
      save('/admin/parcels/edit/1', 'parcel[title]' => 'Q')
      assert_equal ['Q', '2026-10-25 01:30:00'], row('parcels', 1).values_at('title', 'sent_at')
      assert_equal '2026-10-25T02:30:00', visit('/admin/parcels/edit/1').at_css('#parcel_sent_at')['value']
    ensure
      ENV['TZ'] = zone
      Sequel.default_timezone = nil
    end
  end

  it 'saves a field that was changed, also when only a little' do
    awkward_rows
    changes = { 'buyers/3' => { name: 'b' }, 'pages/2' => { body: "a\r\n", slug: 'b' }, 'parcels/1' => { sent_at: '2026-01-02T03:04:01', price: '1.51', opens_at: '09:30:15' },
                'bookings/2' => { country_code: '', active: '0' } }
    changes.each { |path, typed| assert_equal 302, save("/admin/#{path.sub('/', '/edit/')}", typed.transform_keys { |name| "#{path[/\A[a-z]+/].chomp('s')}[#{name}]" }).status, problems.inspect }
    assert_equal ['b', "a\r\n", 'b', 1.51, nil], [row('buyers', 3)['name'], *row('pages', 2).values_at('body', 'slug'), row('parcels', 1)['price'], row('bookings', 2)['country_code']]
    assert_equal ['2026-01-02 03:04:01', 'f'], [row('parcels', 1)['sent_at'].to_s[0, 19], row('bookings', 2)['active'].to_s.sub('0', 'f')]
    refute_includes row('parcels', 1)['opens_at'].to_s, '.25', 'a time without the fraction it had'
    # The lines of a long text joined to one, and a text that only looks like a time.
    run_sql "UPDATE pages SET body = 'x\ny', slug = '10:00:00' WHERE id = 1"
    save('/admin/pages/edit/1', 'page[body]' => 'xy', 'page[slug]' => '10:00')
    assert_equal ['xy', '10:00'], row('pages', 1).values_at('body', 'slug')
  end

  it 'leaves what nobody filled in to the database, and says so where that takes no blank' do
    add :teams, title: 'Core'
    2.times { assert_equal 302, save('/admin/bookings/new', BOOKING).status, problems.inspect }
    assert_equal [[3, 0, 7, nil, nil]] * 2, stored('SELECT level, phase, filled, nick, country_code FROM bookings')
    assert_equal([true] * 2, stored('SELECT open FROM bookings').map { |(open)| ['t', 1].include?(open) })
    assert_equal 302, save('/admin/bookings/new', BOOKING.merge('booking[active]' => '0')).status, 'a box that was left alone is a No'
    before = row('bookings', 1)
    { 'units' => 'Units', 'price' => 'Price', 'starts_on' => 'Starts on', 'team_id' => 'Team', 'level' => 'Level' }.each do |column, name|
      %w[new edit/1].each do |path|
        next if column == 'level' && path == 'new'

        assert_equal 200, save("/admin/bookings/#{path}", BOOKING.merge('booking[nick]' => 'Kept', "booking[#{column}]" => '')).status, column
        assert_equal [["#{name} #{BLANK}", "#booking_#{column}"]], problems
        assert_equal %w[Kept true], [field('booking[nick]').first, field("booking[#{column}]")[1]]
      end
    end
    assert_equal before, row('bookings', 1)
  end

  it 'has no field for what the model or the ORM sets, and none to change for what stays as it was made' do
    names = visit('/admin/jobs/new').css('.admin-form [name^=job]').map { |input| input['name'][/\[(.*)\]/, 1] }
    assert_equal [false, !ON_SEQUEL], [names.include?('lock_version'), names.include?('signed')]
    add :jobs, title: 'J', signed: true
    assert_equal(ON_SEQUEL ? [] : ['disabled'], visit('/admin/jobs/edit/1').css('[name="job[signed]"]').map { |input| input['disabled'] })
    assert_equal 302, save('/admin/jobs/edit/1', 'job[title]' => 'K').status
  end

  it 'has a box for the key of a table with more than 200 records' do
    add :teams, { title: '<i>Core</i>' }, *Array.new(199) { |i| { title: "T#{i}" } }
    add :pages, title: 'A', slug: 'a', team_id: 1
    assert_equal 200, options(visit('/admin/pages/edit/1'), 'page[team_id]').reject { |option| option[1].empty? }.size
    assert_equal 1, queries('teams').size
    add :teams, title: 'One more'
    visit('/admin/pages/edit/1')
    assert_equal [['1', nil, ["Current: <i>Core</i> \u2014 Enter a valid ID (more than 200 records)."]], 'number', 2],
                 [field('page[team_id]'), shown.at_css('[name="page[team_id]"]')['type'], queries('teams').size]
    visit('/admin/pages/edit/1')
    assert_equal 1, queries('teams').size, 'the name of the one it has'
    save('/admin/pages/edit/1', 'page[team_id]' => "2\0")
    assert_equal ["2\uFFFD", ["Team isn't valid"]], [field('page[team_id]').first, problems.map(&:first)]
    run_sql 'DELETE FROM teams WHERE id > 2'
    links = Padrino::Admin::Helpers::LinkHelpers
    links.large_tables = links.large_tables.transform_values { |seen| seen - links::LARGE_TABLE_RECHECK }.freeze
    assert_equal 2, options(visit('/admin/pages/edit/1'), 'page[team_id]').reject { |option| option[1].empty? }.size, 'after ten minutes'
  end

  it "gives a record a key that was typed, and doesn't change it afterwards" do
    save('/admin/countries/new', 'country[code]' => 'no', 'country[name]' => 'Norge')
    assert_equal '/admin/countries#row-no', address(browser.last_response['Location'])
    form = visit('/admin/countries/edit/no').at_css('form.admin-form')
    assert_equal(%w[disabled no], form.at_css('[name="country[code]"]').then { |input| [input['disabled'], input['value']] })
    submit(form, 'country[name]' => 'Norway')
    assert_equal [%w[no Norway]], stored('SELECT code, name FROM countries')
    # The model makes this one.
    save('/admin/items/new', 'item[code]' => '', 'item[title]' => 'ABC')
    assert_equal '/admin/items/show/abc', visit('/admin/items').at_css('tbody th a')['href']
    save('/admin/products/new', 'product[title]' => 'Pen')
    save('/admin/products/edit/1', 'product[title]' => 'Pencil')
    assert_equal [[1, 'Pencil']], stored('SELECT * FROM products')
    save('/admin/details/new', 'detail[product_id]' => '1', 'detail[title]' => 'HB')
    assert_equal %w[HB 1], [visit('/admin/details/show/1').at_css('h1').text, record(shown, '.col-xl-4').values.first.text]
    save('/admin/years/new', 'year[year]' => '2026', 'year[title]' => 'Now')
    assert_equal '2026', record(visit('/admin/years/show/2026'), '.col-xl-4').values.first.text
  end

  it 'changes the password of an account only when one was typed' do
    form = visit('/admin/accounts/edit/2').at_css('form.admin-form')
    hints = form.css('[type=password]').map { |input| [input['autocomplete'], input['value'], shown.at_css("##{input['aria-describedby']}").text] }
    assert_equal [['new-password', nil, 'Leave blank to keep the current password.']] * 2, hints
    assert_equal([nil, nil], visit('/admin/accounts/new').css('[type=password]').map { |input| input['aria-describedby'] })
    assert_equal 302, submit(form, 'account[name]' => 'Edith').status
    assert_equal ['Edith', 'hashed:password123'], row('accounts', 2).values_at('name', 'crypted_password')
    save('/admin/accounts/edit/2', 'account[password]' => 'new password', 'account[password_confirmation]' => 'new password')
    assert_equal 'hashed:new password', row('accounts', 2)['crypted_password']
    save('/admin/accounts/edit/2', 'account[password]' => 'another one', 'account[password_confirmation]' => 'typo')
    assert_equal ["Password confirmation #{ON_SEQUEL ? 'must confirm password' : "doesn't match Password"}"], problems.map(&:first)
    assert_equal([nil, nil], shown.css('main [type=password]').map { |input| input['value'] })
    save('/admin/accounts/new', 'account[name]' => 'Kept', 'account[password]' => 'another one', 'account[password_confirmation]' => 'another one')
    assert_equal(['Kept', nil, nil], shown.css('#account_name, main [type=password]').map { |input| input['value'] })
  end

  # SQLite keeps any text, so these types are as MySQL and PostgreSQL name them.
  it 'knows how many characters each database keeps of a text' do
    types = { title: 'varchar(3)', code: 'character varying(3)', kind: 'CHAR(3)', tags: 'character varying(3)[]', key: 'varbinary(3)', state: "enum('abcd')", body: 'text' }
    mysql, postgres = %w[mysql postgres].map do |name|
      if ON_SEQUEL
        model = Class.new(Sequel::Model(Sequel.mock(host: name)[:things]))
        model.instance_variable_set(:@db_schema, types.transform_values { |type| { db_type: type } })
      else
        model = Class.new(ActiveRecord::Base) { self.table_name = 'things' }
        model.stubs(columns_hash: types.to_h { |column, type| [column.to_s, stub(sql_type: type)] }, connection: stub(adapter_name: name))
      end
      Padrino::Admin::ModelInfo.new(model)
    end

    [mysql, postgres].each do |info|
      %w[title code kind].each { |column| assert_equal [nil, 3, nil, 3], ["\u5927\u5927\u5927", 'abcd', 'abc  ', "abc\n"].map { |text| info.max_length(column, text) }, column }
      assert_equal([nil] * 5, %w[tags key state body gone].map { |column| info.max_length(column, 'abcd') })
      assert_nil info.max_length('title', 12_345)
    end
    assert_equal [nil, 65_535, 21_845], ['a' * 65_535, 'a' * 65_536, "\u5927" * 30_000].map { |text| mysql.max_length('body', text) }, 'it is 65535 bytes there'
    assert_nil postgres.max_length('body', 'a' * 70_000)
  end

  Shop::NAMES.each do |name|
    it "is for a model named #{name.camelize} too, as are its other pages" do
      path = "/admin/#{name.pluralize}"
      assert_equal 302, save("#{path}/new?filter[title]=x&page=2", "#{name}[title]" => 'One').status
      assert_equal "#{path}?page=2&filter[title]=x#row-1", address(browser.last_response['Location'])
      add name.pluralize, title: 'Two'
      assert_equal %w[Two One], names(visit(path))
      assert_equal %w[Two], names(visit("#{path}?q=two"))
      assert_equal %w[One One], [visit("#{path}/show/1").at_css('h1').text, record['Title'].text]
      assert_equal ['Edit One', "#{name}[title]", "#{name}_title"], [visit("#{path}/edit/1").at_css('h1').text, shown.at_css('main .card-body input')['name'], shown.at_css('main label')['for']]
      assert_equal 302, save("#{path}/edit/1", "#{name}[title]" => 'Uno').status
      assert_equal [%w[Uno], %w[Two]], stored("SELECT title FROM #{name.pluralize}")
      assert_equal 'Two was deleted.', delete("#{name.pluralize}/2").sub(/\A.* (?=Two)/, '')
      delete(name.pluralize, %w[1])
      assert_empty stored("SELECT title FROM #{name.pluralize}")
    end
  end

  it 'sets the fields of a record whose class inherits from that of the page' do
    add :letters, title: 'Pay', type: 'Reminder'
    save('/admin/letters/edit/1', 'letter[title]' => 'Pay now')
    assert_equal 'Pay now', row('letters', 1)['title']
  end

  it 'takes any parameters' do
    token = visit('/admin/buyers/new').at_css('[name=authenticity_token]')['value']
    ['', 'buyer=x', 'buyer[]=x', 'buyer[name]=%FF', 'buyer[name]=%FF&buyer[%FF]=x', 'buyer[name][]=x', 'buyer[country_code][a]=b'].each do |body|
      assert_includes [200, 302], browser.post('/admin/buyers/create', "authenticity_token=#{CGI.escape(token)}&#{body}").status, body
    end
  end
end
