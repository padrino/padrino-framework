require_relative 'helper'

describe 'What an account may see and set' do
  # Sends +params+ to the address of a form, as a program would. Returns the status.
  def send_form(path, params, role = 'admin')
    token = visit('/admin/profile', role).at_css('[name=authenticity_token]')['value']
    params = URI.encode_www_form(params) unless params.is_a?(String)
    method = path.end_with?('/create', '/change_many') ? 'post' : 'put'
    browser(role).post(path, "#{params}&_method=#{method}&authenticity_token=#{CGI.escape(token)}").status
  end

  def logged
    lines = []
    Padrino.logger.stubs(:warn).with { |line| lines << line }
    yield
    lines
  ensure
    Padrino.logger.unstub(:warn)
  end

  def accounts
    stored('SELECT id, role FROM accounts ORDER BY id')
  end

  # Has other pages until the end of the block: +pages+ by their controller, before or after the rest.
  def with_pages(pages, first: false)
    before = SampleProject::Admin.admin_pages.dup
    SampleProject::Admin.admin_pages.replace((first ? pages.merge(before) : before).merge(pages))
    yield
  ensure
    SampleProject::Admin.admin_pages.replace(before)
  end

  describe 'with the page of buyers closed' do
    before do
      add :countries, code: 'no', name: 'Norge'
      add :buyers, { name: 'Ada', surname: 'Byron', country_code: 'no' }, { name: 'Bob', surname: 'Reed' }
      add :teams, title: 'Core'
      add :sales, { number: 'S1', stage: 'packed', buyer_id: 1, team_id: 1 }, { number: 'S2', stage: 'packed', buyer_id: 2 }
    end

    it 'shows the number of a buyer instead of the name, wherever a sale has one' do
      %w[/admin/sales /admin/sales/new /admin/sales/show/1 /admin/sales/edit/1 /admin/sales/delete/1 /admin/sales?filter[buyer_id]=1 /admin/sales?q=S /admin/sales?sort=buyer_id /admin/].each do |path|
        refute_match(/Ada|Byron|Bob|Reed/, html(visit(path, 'packer')), path)
      end
      assert_equal '#1', record(visit('/admin/sales/show/1', 'packer'))['Buyer'].text.strip
      assert_equal(['Remove filter Buyer: #1', nil], visit('/admin/sales?filter[buyer_id]=1', 'packer').css('.admin-chips a').map { |link| link['aria-label'] })
      assert_match(/Ada Byron/, visit('/admin/sales/edit/1').to_html, 'an account that may open them')
      assert_match(/Ada Byron/, visit('/admin/sales?filter[buyer_id]=1').to_html)
    end

    it 'has a field for the number of a buyer in the form, which says no name, and no menu in the filters' do
      visit('/admin/sales/edit/1', 'packer')
      hint = shown('packer').at_css('#sale_buyer_id_hint').text
      assert_equal(%w[1 input], shown('packer').at_css("[name='sale[buyer_id]']").then { |input| [input['value'], input.name] })
      assert_equal "Your account can't open Buyers", hint
      assert_equal ['', 'Core'], options(shown('packer'), 'sale[team_id]').map(&:first), 'a model without a page keeps its names'
      assert_nil visit('/admin/sales', 'packer').at_css("[name='filter[buyer_id]']")

      assert_equal 200, save('/admin/sales/edit/1', { 'sale[buyer_id]' => '99' }, 'packer').status
      assert_equal [['Buyer must match an existing record', '#sale_buyer_id']], problems('packer')
      assert_equal 302, submit(shown('packer').at_css('form.admin-form'), { 'sale[buyer_id]' => '2' }, 'packer').status
      refute_match(/Bob/, html(visit('/admin/sales/edit/1', 'packer')))
      assert_equal [[2]], stored('SELECT buyer_id FROM sales WHERE id = 1')
    end
  end

  it 'refuses a number, a date or a filter that is longer than any column holds' do
    add :parcels, title: 'P', units: 5, price: 1.5, weight: 2, parent_id: 1
    long = "#{'0' * 2000}7"
    { 'units' => long, 'price' => long, 'weight' => long, 'parent_id' => long, 'sent_at' => "2026-01-02T03:04:05.#{long}", 'opens_at' => "03:04:05.#{long}" }.each do |column, text|
      assert_equal 200, save('/admin/parcels/edit/1', "parcel[#{column}]" => text).status, column
      assert_equal [["#parcel_#{column}"], text], [problems.map(&:last), shown.at_css("[name='parcel[#{column}]']")['value']]
    end
    add :buyers, name: 'A'
    add :sales, number: 'S', stage: 'packed', buyer_id: 7
    assert_equal [%w[S], []], [names(visit('/admin/sales?filter[buyer_id]=7')), names(visit("/admin/sales?filter[buyer_id]=#{long}"))]
    assert_equal 404, browser.get("/admin/sales/show/#{'0' * 2000}1").status
  end

  it 'saves the fields that the controller names, and says in the log which others were sent' do
    add :buyers, { name: 'A', api_token: 'old' }, { name: 'B' }
    lines = logged { assert_equal 302, send_form('/admin/buyers/update/1', 'buyer[name]' => 'New', 'buyer[id]' => '77', 'buyer[api_token]' => 'x', 'buyer[nope]' => '1', 'buyer[letter_ids][]' => '1') }
    assert_equal [[1, 'New', 'old'], [2, 'B', nil]], stored('SELECT id, name, api_token FROM buyers ORDER BY id')
    assert_equal ["The form of Buyer sent id, api_token, nope, letter_ids: [], which isn't saved: `fields` of admin_page doesn't have it"], lines
    assert_empty(logged { save('/admin/buyers/edit/1', 'buyer[name]' => 'Newer') })
    send_form('/admin/buyers/create', 'buyer[name]' => 'C', 'buyer[id]' => '77', 'buyer[attributes][api_token]' => 'x')
    assert_equal [[3, 'C', nil]], stored('SELECT id, name, api_token FROM buyers WHERE id > 2')
    assert_equal 302, send_form('/admin/accounts/update/2', 'account[crypted_password]' => 'x', 'account[name]' => 'Ed')
    assert_equal [['Ed', 'hashed:password123']], stored('SELECT name, crypted_password FROM accounts WHERE id = 2')
    send_form('/admin/profile', { 'account[role]' => 'admin', 'account[crypted_password]' => 'x', 'account[name]' => 'V' }, 'viewer')
    assert_equal [['V', 'viewer', 'hashed:password123']], stored("SELECT name, role, crypted_password FROM accounts WHERE id = #{account_id('viewer')}")
  end

  { 'title' => %W[red\r blue], 'units' => true, 'boxes' => '$1.50', 'sent_on' => '01/15/2026', 'sent_at' => '15.01.2026',
    'opens_at' => 'half past nine' }.each do |column, value|
    it "keeps the #{column} of a record that reads it as #{value.inspect}, unless it is changed" do
      add :parcels, title: "red\r\nblue", units: 1, boxes: 2, sent_on: '2026-01-15', sent_at: '2026-01-15 03:04:05', opens_at: '2000-01-01 09:30:00', code: 'A'
      before = stored("SELECT #{column} FROM parcels")
      Parcel.new # with which older versions of Active Record define the readers
      Parcel.define_method(column) { value }
      assert_equal 302, save('/admin/parcels/edit/1', 'parcel[code]' => 'B').status
      assert_equal [before, [%w[B]]], [stored("SELECT #{column} FROM parcels"), stored('SELECT code FROM parcels')]
      typed = { 'title' => 'red', 'units' => '7', 'boxes' => '7', 'sent_on' => '2026-02-01', 'sent_at' => '2026-02-01T01:00', 'opens_at' => '10:00' }[column]
      assert_equal 302, save('/admin/parcels/edit/1', "parcel[#{column}]" => typed).status
      refute_equal before, stored("SELECT #{column} FROM parcels")
    ensure
      Parcel.send(:remove_method, column)
    end
  end

  it 'keeps what was typed beside a field with an error, whatever the model reads for it' do
    add :parcels, sent_on: '2026-01-15', opens_at: '2000-01-01 09:30:00', price: 1
    Parcel.new
    Parcel.define_method(:sent_on) { super()&.strftime('%m/%d/%Y') }
    Parcel.define_method(:opens_at) { super()&.strftime('at %H:%M') }
    assert_match(/at 09:30/, visit('/admin/parcels/show/1').text)
    assert_equal 200, save('/admin/parcels/edit/1', 'parcel[price]' => '-1', 'parcel[sent_on]' => '2026-03-04').status
    assert_equal 302, submit(shown.at_css('form.admin-form'), 'parcel[price]' => '2').status
    assert_equal [['2026-03-04', 2]], stored('SELECT CAST(sent_on AS text), CAST(price AS integer) FROM parcels')
  ensure
    %i[sent_on opens_at].each { |column| Parcel.send(:remove_method, column) }
  end

  it 'saves a new record with what its fields show where the database has no value of its own' do
    Booking.new
    Booking.define_method(:units) { super() || 5 }
    Booking.define_method(:active) { super() || false }
    add :teams, title: 'T'
    sent = { 'price' => '1', 'starts_on' => '2026-01-15', 'team_id' => '1', 'filled' => '1' }.transform_keys { |column| "booking[#{column}]" }
    assert_equal 302, save('/admin/bookings/new', sent).status
    assert_equal [[5, 0]], stored('SELECT units, active FROM bookings')
  ensure
    %i[units active].each { |column| Booking.send(:remove_method, column) }
  end

  it 'clears an enum that is kept as a number' do
    add :sales, number: 'S', stage: 'packed', status: 1
    assert_equal 302, save('/admin/sales/edit/1', 'sale[status]' => '').status
    assert_equal [[nil]], stored('SELECT status FROM sales')
  end

  it 'shows a check box as it was left, after an error in another field' do
    add :teams, title: 'T'
    add :bookings, units: 1, price: 1, starts_on: '2026-01-15', team_id: 1, active: true, filled: 1
    [%w[0], %w[0 1]].each do |sent|
      assert_equal 200, save('/admin/bookings/edit/1', 'booking[active]' => sent, 'booking[units]' => 'x').status
      box = shown.at_css('[type=checkbox][name="booking[active]"]')
      assert_equal ['1', sent.last == '1'], [box['value'], !box['checked'].nil?]
    end
    assert_equal 200, save('/admin/bookings/edit/1', 'booking[active]' => %w[0], 'booking[units]' => 'x').status
    assert_equal 302, submit(shown.at_css('form.admin-form'), 'booking[units]' => '2').status
    assert_equal [[2, 0]], stored('SELECT units, active FROM bookings')
  end

  it 'saves a new record with a box that is left unticked where the database would tick it' do
    add :teams, title: 'T'
    sent = { 'units' => '1', 'price' => '1', 'starts_on' => '2026-01-15', 'team_id' => '1', 'filled' => '1' }.transform_keys { |column| "booking[#{column}]" }
    form = visit('/admin/bookings/new').at_css('form.admin-form')
    boxes = form.css('input[type=checkbox]').map { |box| box['name'] } - sent.keys
    assert_equal 302, submit(form, sent.merge(boxes.to_h { |name| [name, '0'] })).status
    assert_equal [[0, 0]], stored('SELECT active, listed FROM bookings')
  end

  it 'keeps what the model hides of a column that takes no blank' do
    add :teams, title: 'T'
    add :bookings, units: 0, price: 1, starts_on: '9999-12-31', team_id: 1, active: true, filled: 1, nick: 'A'
    Booking.new
    %i[units starts_on active].each { |column| Booking.define_method(column) { nil } }
    assert_equal 302, save('/admin/bookings/edit/1', 'booking[nick]' => 'B').status
    assert_equal [[0, '9999-12-31', 1, 'B']], stored('SELECT units, CAST(starts_on AS text), active, nick FROM bookings')
  ensure
    %i[units starts_on active].each { |column| Booking.send(:remove_method, column) }
  end

  it 'saves a text of several lines that says the same as the list the record reads' do
    add :sales, number: 'S', stage: 'packed', remarks: 'red,blue'
    Sale.define_method(:remarks) { super().to_s.split(',') }
    assert_equal 302, save('/admin/sales/edit/1', 'sale[number]' => 'T').status
    assert_equal [%w[red,blue]], stored('SELECT remarks FROM sales')
    save('/admin/sales/edit/1', 'sale[remarks]' => 'red blue')
    assert_equal [['red blue']], stored('SELECT remarks FROM sales')
  ensure
    Sale.send(:remove_method, :remarks)
  end

  it 'keeps the key of a saved record, also when the page has a field for the key of a new one' do
    add :countries, code: 'no', name: 'Norge'
    with_pages({ 'countries' => SampleProject::Admin.admin_pages['countries'].merge(fields: %i[code name]) }) do
      lines = logged { assert_equal 302, send_form('/admin/countries/update/no', 'country[code]' => 'se', 'country[name]' => 'Norway') }
      assert_equal [[%w[no Norway]], true], [stored('SELECT code, name FROM countries'), lines[0].start_with?('The form of Country sent code,')]
      assert_equal 302, send_form('/admin/countries/create', 'country[code]' => 'se', 'country[name]' => 'Sverige')
      assert_equal [%w[no Norway], %w[se Sverige]], stored('SELECT code, name FROM countries ORDER BY code')
    end
  end

  it 'leaves a page out whose list has no address of its own, on the first page and in links' do
    add :buyers, name: 'Ada'
    add :sales, number: 'S1', stage: 'packed', buyer_id: 1
    add :visits, title: 'Tea'
    more = MORE_PAGES.slice('enclosures', 'tours', 'stamps')
    with_pages(more, first: true) do
      assert_empty(visit('/admin/').css('main a').map { |link| link['href'] }.grep(/enclosures|tours|stamps/))
      %w[sales/show/1 sales/edit/1 sales/delete/1 visits/show/1 buyers/show/1 buyers/delete/1 claims/new].each { |path| assert visit("/admin/#{path}") }
      assert_includes visit('/admin/buyers/show/1').css('main a').map { |link| link['href'] }, '/admin/sales/show/1'
      assert_equal([404] * 3, %w[enclosures/gone tours/a/gone stamps/gone].map { |path| browser.get("/admin/#{path}").status })
    end
  end

  it 'says nothing of a page on the first one to an account that may not open its list, whatever the menu links to' do
    add :sales, { number: 'S1', stage: 'packed' }, { number: 'S2', stage: 'packed' }
    add :letters, title: 'Pay'
    page = visit('/admin/', 'usher')
    assert_equal %w[/admin/sales/new /admin/accounts/new /admin/letters], page.css('main a').map { |link| link['href'] } & %w[/admin/sales/new /admin/accounts/new /admin/letters]
    refute_match(/S1|S2|Packed|example\.com/, html(page.at_css('main')))
    assert_equal([403] * 2, %w[sales accounts].map { |name| browser('usher').get("/admin/#{name}").status })
    assert_match(/Pay/, page.at_css('main').text)
  end

  it 'gives the number of a record whose page names no title' do
    add :buyers, name: 'Ada'
    add :sales, number: 'S1', stage: 'packed', buyer_id: 1
    with_pages({ 'buyers' => SampleProject::Admin.admin_pages['buyers'].merge(title: nil) }) do
      assert_equal '#1', record(visit('/admin/sales/show/1'))['Buyer'].text.strip
      %w[/admin/sales /admin/sales/edit/1 /admin/].each { |path| refute_match(/Ada/, html(visit(path)), path) }
    end
  end

  [true, false].each do |first|
    describe "with two pages for one model, the other one declared #{first ? 'first' : 'last'}" do
      def sales
        stored('SELECT total, team_id, remarks, spare FROM sales').flatten
      end

      before { add :sales, number: 'S1', stage: 'packed', total: 5, team_id: 1, remarks: 'old', spare: 'old', status: 0 }

      it 'goes by the one that is open: what it can set, what names a record and where links go' do
        with_pages(MORE_PAGES, first: first) do
          sent = { 'sale[total]' => '0.01', 'sale[team_id]' => '9', 'sale[remarks]' => 'new', 'sale[spare]' => 'new' }
          logged { assert_equal 200, send_form('/admin/dispatch/update/1', sent, 'editor') }
          assert_equal ['/admin/dispatch/show/1', [5, 1, 'new', 'old']], [browser('editor').last_response.body, sales]
          assert_equal [403, 302], [send_form('/admin/sales/update/1', sent, 'editor'), send_form('/admin/sales/update/1', 'sale[total]' => '7')]
          assert_equal 7, sales[0]
          assert_equal ['Sale #1', 'S1'], [browser.get('/admin/dispatch').body, names(visit('/admin/sales'))[0]]

          logged { send_form('/admin/dispatch/update/1', 'sale[remarks]' => 'newer') }
          assert_equal '/admin/dispatch/show/1', browser.last_response.body, 'the page that is open, also when the other one is too'

          changed = { 'status' => 'paid', 'urgent' => 'true' }.map do |column, value|
            send_form('/admin/dispatch/change_many', { 'column' => column, 'value' => value, 'ids[]' => '1' }, 'editor')
            browser('editor').last_response.body
          end
          assert_equal [%w[refused changed], [[0]]], [changed, stored('SELECT status FROM sales')]
        end
      end

      it 'links to one that the account may open' do
        add :buyers, name: 'Ada'
        run_sql 'UPDATE sales SET buyer_id = 1'
        with_pages(MORE_PAGES, first: first) do
          { 'admin' => first ? 'dispatch' : 'sales', 'editor' => 'dispatch' }.each do |role, name|
            page = visit('/admin/buyers/show/1', role)
            assert_equal ["/admin/#{name}/show/1"], page.css('.admin-feed a.gap-2').map { |link| link['href'] }.uniq, role
            assert_equal "/admin/#{name}?filter[buyer_id]=1", address(page.at_css('.admin-feed a:not(.gap-2)')['href']), role
          end
        end
      end

      it 'shows each on the first page' do
        with_pages(MORE_PAGES, first: first) do
          page = visit('/admin/')
          links = page.css('.admin-standing a').map { |link| address(link['href']) }
          assert_includes links, '/admin/dispatch?filter[stage]=packed'
          assert_includes page.css('main a').map { |link| link['href'] }, '/admin/dispatch/new'
          titles = visit('/admin/', 'editor').css('main .admin-stated h2 a, main .admin-stated h3 a')
          assert_equal(%w[/admin/dispatch], titles.map { |link| link['href'] })
        end
      end

      it 'knows a controller by its whole name, wherever its routes are and after another one passes' do
        with_pages(MORE_PAGES, first: first) do
          logged { assert_equal 200, send_form('/admin/papers/1', 'sale[total]' => '1', 'sale[spare]' => 'new', 'sale[remarks]' => 'new') }
          assert_equal ['true', [5, 1, 'old', 'new']], [browser.last_response.body, sales]
        end
      end
    end

    it "goes by the page that is open for a record of a class with a page of its own, declared #{first ? 'first' : 'last'}" do
      add :letters, title: 'L', type: 'Reminder', buyer_id: 1
      letters = -> { stored('SELECT title, buyer_id FROM letters').flatten }
      with_pages(MORE_PAGES.merge('letters' => SampleProject::Admin.admin_pages['letters'].merge(fields: [:title], title: :id)), first: first) do
        %w[admin editor].each { |role| logged { assert_equal 302, send_form('/admin/letters/update/1', { 'letter[title]' => role, 'letter[buyer_id]' => '9' }, role) } }
        assert_equal ['editor', 1], letters.call
        assert_includes visit('/admin/letters').at_css('.alert-success').text, 'Reminder #1'
        assert_equal 200, send_form('/admin/reminders/update/1', 'reminder[buyer_id]' => '2')
        assert_equal ['/admin/reminders/show/1', ['editor', 2]], [browser.last_response.body, letters.call]
      end
    end
  end

  it 'shows a new record of two pages once on the first page' do
    add :buyers, name: 'Ada', created_at: '2026-01-01 00:00:00'
    with_pages({ 'dispatch' => SampleProject::Admin.admin_pages['buyers'].merge(controller: :dispatch) }) do
      assert_equal ['/admin/buyers/show/1'], visit('/admin/').css('.admin-feed a').map { |link| link['href'] }.grep(/show/)
    end
  end

  it 'refuses to save a form in a controller without a page for the record, unless it is told the fields' do
    SampleProject::Admin.admin_pages['dispatch'] = MORE_PAGES['dispatch']
    %w[raw dispatch].each do |controller| # the page of the second one is for another model
      assert_equal 500, send_form("/admin/#{controller}/create", 'team[title]' => 'Core', 'team[remarks]' => 'x')
      assert_match(/\AThis controller has no admin_page for Team: name the fields/, browser.last_request.env['sinatra.error'].message)
    end
    assert_empty stored('SELECT id FROM teams')
    logged { assert_equal 200, send_form('/admin/raw/named/create', 'team[title]' => 'Core', 'team[id]' => '5') }
    assert_equal [[1, 'Core']], stored('SELECT id, title FROM teams')

    add :sales, number: 'S1', stage: 'packed', total: 5, status: 0
    assert_equal 500, send_form('/admin/raw/sales/1', 'sale[total]' => '9')
    send_form('/admin/raw/change_many', 'column' => 'status', 'value' => 'paid', 'ids[]' => '1')
    assert_equal ['refused', [[5, 0]]], [browser.last_response.body, stored('SELECT total, status FROM sales')], 'what the page of another controller allows is not for this one'
  ensure
    SampleProject::Admin.admin_pages.delete('dispatch')
  end

  it 'sets the class of a record nowhere, as a wrong word there breaks its page' do
    add :letters, title: 'L', type: 'Reminder'
    assert_nil visit('/admin/letters/edit/1').at_css("[name='letter[type]']")
    assert_equal(['Reminder'], rows(visit('/admin/letters')).map { |row| row['Type'].text.strip })
    logged { assert_equal 302, send_form('/admin/letters/update/1', 'letter[type]' => 'Nope', 'letter[title]' => 'M') }
    assert_equal [%w[M Reminder]], stored('SELECT title, type FROM letters')
  end

  it 'takes a list only for a field that is named as one' do
    add :buyers, name: 'A'
    page = SampleProject::Admin.admin_pages['buyers']
    with_pages({ 'buyers' => page.merge(fields: [:name, { names: [] }]) }) { assert_empty(logged { send_form('/admin/buyers/update/1', 'buyer[names][]' => 'B') }) }
    assert_equal [['B']], stored('SELECT name FROM buyers')
    with_pages({ 'buyers' => page.merge(fields: []) }) { logged { assert_equal 302, send_form('/admin/buyers/update/1', 'buyer[name]' => 'C') } }
    assert_equal [['B']], stored('SELECT name FROM buyers')
  end

  it 'refuses a list or a hash for any other field' do
    add :parcels, title: 'P', units: 5
    add :teams, title: 'Core'
    add :pages, title: 'A', slug: 'a', state: 1, team_id: 1
    { 'parcel' => %w[title units sent_on parent_id], 'page' => %w[state author_id] }.each do |page, columns|
      columns.product(%w[[] [x]]).each do |column, shape|
        assert_equal 200, send_form("/admin/#{page}s/update/1", "#{page}[#{column}]#{shape}=1"), column
        assert_equal [["##{page}_#{column}"], true], [problems.map(&:last), problems[0][0].end_with?(" isn't valid")], column
      end
    end
    assert_equal [['P', 5]], stored('SELECT title, units FROM parcels')
    assert_equal 200, send_form('/admin/accounts/update/2', 'account[password][x]' => 'abcdefgh', 'account[password_confirmation][x]' => 'abcdefgh')
    assert_includes problems, ["Password isn't valid", '#account_password']
    assert_equal 200, send_form('/admin/accounts/update/2', 'account[role][]' => 'admin')
  end

  it "never deletes the person's own account along with another record" do
    refused = "You can't delete your own account."
    add :holdings, { title: 'H1' }, { title: 'H2' }
    add :firms, { title: 'F1', holding_id: 1 }, { title: 'F2', holding_id: 2 }
    run_sql 'UPDATE accounts SET firm_id = 1 WHERE id IN (1, 2)'
    run_sql 'UPDATE accounts SET firm_id = 2 WHERE id = 3'
    before = accounts
    question = visit('/admin/firms/delete/1').at_css('#admin-delete')
    assert_equal ['Delete F1?', nil], [question.at_css('h1').text, question.at_css('.alert')]
    assert_equal [refused, refused, refused], [delete('firms/1'), delete('firms', %w[2 1]), delete('holdings/1')]
    assert_equal [before, 2, 2], [accounts, *%w[firms holdings].map { |table| stored("SELECT id FROM #{table}").size }]
    add :buyers, name: 'Ada'
    assert_equal ['Buyer Ada was deleted.', before], [delete('buyers/1'), accounts], 'which keeps its accounts'
    assert_equal 'Holding H2 was deleted.', delete('holdings/2')
    assert_equal before.map(&:first) - [3], accounts.map(&:first)
  end

  it "keeps the person's own account also when it is in another database than the record" do
    if ON_SEQUEL
      place = Sequel.sqlite.tap { |database| database.create_table(:branches) { primary_key :id } }
      branch = Class.new(Sequel::Model(place[:branches])) { one_to_many :accounts, class: :Account, key: :firm_id }
      branch.plugin :association_dependencies, accounts: :delete
    else
      branch = Class.new(ActiveRecord::Base) do
        define_singleton_method(:name) { 'Branch' }
        establish_connection(adapter: 'sqlite3', database: ':memory:')
        connection.create_table(:branches)
        has_many :accounts, foreign_key: :firm_id, dependent: :delete_all
      end
    end
    record = branch.create
    run_sql "UPDATE accounts SET firm_id = #{record.id} WHERE id = 1"
    admin = SampleProject::Admin.new!
    admin.stubs(:current_account).returns(ON_SEQUEL ? Account[1] : Account.find(1))
    before = accounts
    assert_equal [false, "You can't delete your own account."], [admin.admin_destroy(record), admin.admin_destroy_error]
    assert_equal [before, 1], [accounts, branch.count]
  ensure
    branch.remove_connection unless ON_SEQUEL
  end

  it 'knows the own account on the page of a class that inherits from that of the accounts' do
    assert_equal ["You can't delete your own account.", 'Boss Editor was deleted.'], [delete('bosses/1'), delete('bosses/2')]
    assert_equal 200, send_form('/admin/bosses/update/1', 'boss[role]' => 'editor')
  end

  it 'shows the own role, which nobody can change' do
    menu = visit('/admin/accounts/edit/1').at_css("[name='account[role]']")
    assert_equal %w[disabled admin], [menu['disabled'], menu.at_css('[selected]')['value']]
    assert_nil visit('/admin/accounts/edit/2').at_css("[name='account[role]']")['disabled']
    assert_equal 200, send_form('/admin/accounts/update/1', 'account[role]' => 'editor', 'account[name]' => 'Me')
    assert_equal [["Role isn't valid", '#account_role']], problems
    assert_equal 302, send_form('/admin/accounts/update/1', 'account[role]' => 'admin', 'account[name]' => 'Me')
    assert_equal 302, save('/admin/accounts/edit/1', 'account[surname]' => 'Y').status
    assert_equal 302, save('/admin/accounts/edit/2', 'account[role]' => 'admin').status
    assert_equal [%w[Me Y admin], %w[Editor X admin]], stored('SELECT name, surname, role FROM accounts WHERE id < 3')
  end

  describe 'signed in with a password' do
    def sign_in(password, role = 'viewer')
      browser = Rack::Test::Session.new(Padrino.application)
      browser.get('/admin/profile')
      send_password(browser, password, role)
      browser
    end

    def send_password(browser, password, role = 'viewer')
      browser.get('/admin/sessions/new')
      token = Nokogiri::HTML(browser.last_response.body).at_css('[name=authenticity_token]')['value']
      browser.post('/admin/sessions/create', email: "#{role}@example.com", password: password, authenticity_token: token)
    end

    def token(browser)
      Nokogiri::HTML(browser.get('/admin/profile').body).at_css('[name=authenticity_token]')['value']
    end

    it 'signs the other browsers out once the password is another one' do
      one, other = sign_in('password123'), sign_in('password123')
      assert_equal([200, 200], [one, other].map { |browser| browser.get('/admin/profile').status })
      sent = { password: 'new password', password_confirmation: 'new password' }
      one.put('/admin/profile', account: sent, current_password: 'password123', authenticity_token: token(one))
      assert_equal ['/admin/profile', 200], [address(one.last_response['Location']), one.get('/admin/profile').status]
      one.put('/admin/profile', account: { name: 'Same' }, authenticity_token: token(one))
      assert_equal 200, one.get('/admin/profile').status
      other.get('/admin/profile?theme=x')
      assert_equal '/admin/sessions/new', address(other.last_response['Location'])
      assert_empty other.last_request.session.to_hash.keys.grep(/#{SampleProject::Admin.session_id}/), 'what was typed to sign in is gone too'
      send_password(other, 'new password')
      assert_equal ['/admin/profile?theme=x', 200], [address(other.last_response['Location']), other.get('/admin/profile').status]

      admin = sign_in('password123', 'admin')
      admin.put("/admin/accounts/update/#{account_id('viewer')}", account: { password: 'a third one', password_confirmation: 'a third one' }, authenticity_token: token(admin))
      assert_equal([302, 302, 200], [one, other, admin].map { |browser| browser.get('/admin/profile').status })
      admin.put('/admin/accounts/update/1', account: { password: 'my new one', password_confirmation: 'my new one' }, authenticity_token: token(admin))
      assert_equal 200, admin.get('/admin/profile').status, 'on the page of the accounts too'
      run_sql "UPDATE accounts SET crypted_password = 'hashed:in the console' WHERE id = 1"
      assert_equal 302, admin.get('/admin/profile').status
    end

    it 'keeps nothing in the session that has the digest of the password' do
      viewer = sign_in('password123')
      viewer.get('/admin/profile')
      session = viewer.last_request.session.to_hash
      refute_includes session.inspect, 'hashed:password123'
      assert_equal(1, session.count { |name, _| name.to_s.end_with?('_password') })
      viewer.delete('/admin/sessions/destroy', authenticity_token: token(viewer))
      assert_empty viewer.last_request.session.to_hash.keys.grep(/#{SampleProject::Admin.session_id}/)
    end

    it 'refuses more than ten failed attempts a minute from one address' do
      minute = Time.at(1_800_000_000)
      statuses = lambda do |time, address, *passwords|
        Time.stubs(:now).returns(time)
        passwords.map do |password|
          browser = Rack::Test::Session.new(Padrino.application)
          browser.header 'X-Forwarded-For', "1.2.3.4, #{address}"
          send_password(browser, password)
          @alert = Nokogiri::HTML(browser.last_response.body).at_css('[role=alert]')&.text
          browser.last_response.status
        end
      ensure
        Time.unstub(:now)
      end
      assert_equal [302] * 12, statuses[minute, '9.9.9.1', *['password123'] * 12]
      assert_equal [200] * 10, statuses[minute, '9.9.9.1', *['wrong'] * 10]
      assert_equal [429, 429], statuses[minute + 59, '9.9.9.1', 'wrong', 'password123']
      assert_equal 'Too many failed attempts. Try again in a minute.', @alert
      assert_equal [302], statuses[minute + 59, '9.9.9.2', 'password123']
      assert_equal [302], statuses[minute + 60, '9.9.9.1', 'password123']
    end

    it 'goes by the address from the proxy, not by one in a header that the proxy passes on as the visitor wrote it' do
      Time.stubs(:now).returns(Time.at(1_800_000_120))
      statuses = (1..12).map do |i|
        browser = Rack::Test::Session.new(Padrino.application)
        browser.header 'X-Forwarded-For', '9.9.9.3'
        browser.header 'Forwarded', "for=8.8.8.#{i}"
        send_password(browser, 'wrong')
        browser.last_response.status
      end
      assert_equal [*[200] * 10, 429, 429], statuses
    end

    it 'counts the addresses of an IPv6 network together' do
      Time.stubs(:now).returns(Time.at(1_800_000_180))
      statuses = [*(1..11).map { |i| "2001:db8:1:2::#{i}" }, '2001:db8:1:3::1', '::ffff:9.9.9.4'].map do |address|
        browser = Rack::Test::Session.new(Padrino.application)
        browser.header 'X-Forwarded-For', address
        send_password(browser, 'wrong')
        browser.last_response.status
      end
      assert_equal [*[200] * 10, 429, 200, 200], statuses
    end

    it 'has a field that takes a user name too, which is no address' do
      browser = Rack::Test::Session.new(Padrino.application)
      field = Nokogiri::HTML(browser.get('/admin/sessions/new').body).at_css('#email')
      assert_equal %w[text email], [field['type'], field['inputmode']]
      send_password(browser, 'password123', ' viewer')
      assert_equal 302, browser.last_response.status
    end

    # What the session of +account+ holds for each value of the setting, where it has one.
    def mark(account, *setting)
      SampleProject::Admin.set :admin_password_column, *setting unless setting.empty?
      SampleProject::Admin.new!.send(:admin_password_mark, account)
    ensure
      SampleProject::Admin.singleton_class.send(:remove_method, :admin_password_column) unless setting.empty?
    end

    it 'goes by each of the usual columns for the digest of a password that the account has, or by the one that a setting names' do
      digest = Digest::SHA256.hexdigest('x')[0, 32]
      columns = %i[crypted_password password_digest encrypted_password password_hash]
      account = Struct.new(*columns, :role).new(*%w[a b c d admin])
      columns.each do |column|
        assert_equal digest, mark(Struct.new(column).new('x')), column
        before = mark(account)
        account[column] = 'new'
        refute_equal before, mark(account), "#{column} beside the others"
      end
      other = Struct.new(:secret_word, :password_digest).new('x', 'y')
      assert_equal [digest, nil], [mark(other, :secret_word), mark(other, nil)]
    end

    it 'keeps an account without such a column signed in, and says so once in the log' do
      logged = []
      Padrino.logger.stubs(:warn).with { |message| logged << message }
      plain = Struct.new(:name).new('x')
      assert_equal [nil, nil], [mark(plain), mark(plain)]
      assert_equal 1, logged.size
      assert_match(/ has none of crypted_password, .*`set :admin_password_column`/, logged.first)
    ensure
      SampleProject::Admin.remove_instance_variable(:@_admin_password_warned)
    end

    it 'keeps everyone signed in with the setting off, and names it for a column that the account has not' do
      SampleProject::Admin.set :admin_password_column, nil
      viewer = sign_in('password123')
      run_sql "UPDATE accounts SET crypted_password = 'hashed:other' WHERE role = 'viewer'"
      assert_equal 200, viewer.get('/admin/profile').status
      SampleProject::Admin.set :admin_password_column, :gone_column
      error = assert_raises(Padrino::Admin::AccessControlError) { SampleProject::Admin.new!.send(:admin_password_mark, Account.find_by_id(1)) }
      assert_equal "The setting admin_password_column is gone_column, which Account doesn't have", error.message
      assert_equal 500, viewer.get('/admin/profile').status
    ensure
      SampleProject::Admin.singleton_class.send(:remove_method, :admin_password_column)
    end
  end

  it 'leaves no mark in the session of an admin that finds the account in its own way' do
    SampleProject::Admin.current_account_from { Account.first }
    browser = Rack::Test::Session.new(Padrino.application)
    form = Nokogiri::HTML(browser.get('/admin/profile').body).at_css('form.admin-form')
    browser.post(form['action'], fields(form).to_h.merge('account[name]' => 'Own way'))
    assert_equal 'Own way', stored('SELECT name FROM accounts WHERE id = 1').flatten.first
    assert_empty browser.last_request.session.to_hash.keys.grep(/#{SampleProject::Admin.session_id}/)
  ensure
    SampleProject::Admin.remove_instance_variable(:@current_account_from)
  end

  it 'refuses a form without its token, but for a route that opts out' do
    browser.post('/admin/raw/create', team: { title: 'x' })
    assert_equal 403, browser.last_response.status
    assert_includes shown.at_css('title').text, 'expired'
    assert_equal 403, browser.post('/admin/raw/moved').status, 'ahead of the filters of a controller'
    assert_equal ['hooked', 200], [browser.post('/admin/raw/hook').body, browser.last_response.status]
    browser.post('/admin/raw/hook', closed: 1)
    refute_includes shown.at_css('title').text, 'expired'
  end

  it 'refuses a form without its token for the route of an extension, also after one that needs none passed it on' do
    SampleProject::Admin.disable :report_csrf_failure # as it is when app.rb runs for the first time, up to that line
    SampleProject::Admin.reload!
    assert_equal ['counted', 200], [browser.post('/admin/raw/import').body, browser.last_response.status]
    browser.post('/admin/raw/import', row: 1)
    assert_equal 403, browser.last_response.status
    assert_includes shown.at_css('title').text, 'expired'
    token = visit('/admin/profile').at_css('[name=authenticity_token]')['value']
    assert_equal ['imported', 200], [browser.post('/admin/raw/import', row: 1, authenticity_token: token).body, browser.last_response.status]
  end

  it 'leaves the email alone on the account page when nobody changed it there' do
    token = visit('/admin/profile', 'viewer').at_css('[name=authenticity_token]')['value']
    save = lambda do |email, **more|
      browser('viewer').put('/admin/profile', { account: { name: 'New', email: email }, authenticity_token: token, **more })
      [browser('viewer').last_response.status, *stored("SELECT name, email FROM accounts WHERE role = 'viewer'").first]
    end
    assert_equal [302, 'New', 'viewer@example.com'], save['older@example.com', changed_fields: '["account[name]"]']
    run_sql "UPDATE accounts SET name = 'Viewer' WHERE role = 'viewer'"
    assert_equal [200, 'Viewer', 'viewer@example.com'], save['other@example.com', changed_fields: '["account[name]","account[email]"]']
    assert_equal [200, 'Viewer', 'viewer@example.com'], save['other@example.com']
    browser('viewer').put('/admin/profile?account[email]=other@example.com', { authenticity_token: token, changed_fields: '[]' })
    assert_equal [['viewer@example.com']], stored("SELECT email FROM accounts WHERE role = 'viewer'").map(&:to_a)
  end

  it 'asks the browser to keep no page of someone who is signed in, and those with a form until signing out' do
    kept = ->(*paths) { paths.map { |path| browser.get(path)['Cache-Control'] }.uniq }
    assert_equal ['no-store'], kept.call('/admin/', '/admin/accounts', '/admin/accounts/show/1', '/admin/accounts/delete/2', '/admin/nowhere', '/admin/broken')
    assert_equal ['no-cache'], kept.call('/admin/accounts/edit/2', '/admin/accounts/new', '/admin/profile')
    assert_equal [nil], kept.call('/admin/stylesheets/application.css')
    token = visit('/admin/').at_css('[name=authenticity_token]')['value']
    assert_equal '"cache"', browser.delete('/admin/sessions/destroy', authenticity_token: token)['Clear-Site-Data']
    assert_nil browser(nil).get('/admin/sessions/new')['Cache-Control']
  end

  it 'has the base address once in the menu and on the first page' do
    saved, ENV['RACK_BASE_URI'] = ENV['RACK_BASE_URI'], '/base'
    page = visit('/admin/', 'seller')
    assert_equal %w[/base/admin/sales /base/admin/letters], page.css('[data-menu-pages] a').map { |link| link['href'] }.first(2)
    assert_empty(page.css('a[href]').map { |link| link['href'] }.select { |link| link.scan('/base').size > 1 })
  ensure
    ENV['RACK_BASE_URI'] = saved
  end
end
