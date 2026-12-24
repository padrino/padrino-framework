require_relative 'helper'

describe 'What an account may see and set' do
  # Sends +params+ to the address of a form, as a program would. Returns the status.
  def send_form(path, params, role = 'admin')
    token = visit('/admin/profile', role).at_css('[name=authenticity_token]')['value']
    params = URI.encode_www_form(params) unless params.is_a?(String)
    method = path.include?('/create') ? '' : '&_method=put'
    browser(role).post(path, "#{params}#{method}&authenticity_token=#{CGI.escape(token)}").status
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

  describe 'with the page of buyers closed' do
    before do
      add :countries, code: 'no', name: 'Norge'
      add :buyers, { name: 'Ada', surname: 'Byron', country_code: 'no' }, { name: 'Bob', surname: 'Reed' }
      add :teams, title: 'Core'
      add :sales, { number: 'S1', stage: 'packed', buyer_id: 1, team_id: 1 }, { number: 'S2', stage: 'packed', buyer_id: 2 }
    end

    it 'shows the number of a buyer instead of the name, wherever a sale has one' do
      %w[/admin/sales /admin/sales/new /admin/sales/show/1 /admin/sales/edit/1 /admin/sales/delete/1 /admin/sales?filter[buyer_id]=1 /admin/sales?q=S /admin/sales?sort=buyer_id /admin/].each do |path|
        refute_match(/Ada|Byron|Bob|Reed/, visit(path, 'packer').to_html, path)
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
      refute_match(/Bob/, visit('/admin/sales/edit/1', 'packer').to_html)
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
    assert_equal ["The form of Buyer sent id, api_token, nope, letter_ids: [], which isn't saved: `fields` of its admin_page doesn't have it"], lines
    assert_empty(logged { save('/admin/buyers/edit/1', 'buyer[name]' => 'Newer') })
    send_form('/admin/buyers/create', 'buyer[name]' => 'C', 'buyer[id]' => '77', 'buyer[attributes][api_token]' => 'x')
    assert_equal [[3, 'C', nil]], stored('SELECT id, name, api_token FROM buyers WHERE id > 2')
    assert_equal 302, send_form('/admin/accounts/update/2', 'account[crypted_password]' => 'x', 'account[name]' => 'Ed')
    assert_equal [['Ed', 'hashed:password123']], stored('SELECT name, crypted_password FROM accounts WHERE id = 2')
    send_form('/admin/profile', { 'account[role]' => 'admin', 'account[crypted_password]' => 'x', 'account[name]' => 'V' }, 'viewer')
    assert_equal [['V', 'viewer', 'hashed:password123']], stored("SELECT name, role, crypted_password FROM accounts WHERE id = #{account_id('viewer')}")
  end

  it 'keeps the key of a saved record that people type for a new one' do
    skip 'only the forms for Sequel have a field for it' unless ON_SEQUEL
    save('/admin/countries/new', 'country[code]' => 'no', 'country[name]' => 'Norge')
    assert_equal 302, send_form('/admin/countries/update/no', 'country[code]' => 'se', 'country[name]' => 'Norway')
    assert_equal [%w[no Norway]], stored('SELECT code, name FROM countries')
  end

  it 'takes a list only for a field that is named as one' do
    add :buyers, name: 'A'
    page = ADMIN.admin_pages['Buyer']
    ADMIN.admin_pages['Buyer'] = page.merge(fields: [:name, { names: [] }])
    assert_empty(logged { send_form('/admin/buyers/update/1', 'buyer[names][]' => 'B') })
    assert_equal [['B']], stored('SELECT name FROM buyers')
    ADMIN.admin_pages['Buyer'] = page.merge(fields: [])
    logged { assert_equal 302, send_form('/admin/buyers/update/1', 'buyer[name]' => 'C') }
    assert_equal [['B']], stored('SELECT name FROM buyers')
  ensure
    ADMIN.admin_pages['Buyer'] = page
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
    browser.get('/admin/firms/delete/1')
    assert_equal refused, alert
    question = visit('/admin/firms/delete?ids[]=1&ids[]=2')
    assert_equal ['Delete F2?', refused], [question.at_css('#admin-delete h1').text, question.at_css('#admin-delete .alert').text]
    assert_equal [refused, refused, refused], [delete('firms/1'), delete('firms', %w[2 1]), delete('holdings/1')]
    assert_equal [before, 2, 2], [accounts, *%w[firms holdings].map { |table| stored("SELECT id FROM #{table}").size }]
    assert_equal 'Holding H2 was deleted.', delete('holdings/2')
    assert_equal before.map(&:first) - [3], accounts.map(&:first)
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
      assert_empty viewer.last_request.session.to_hash.keys.grep(/#{ADMIN.session_id}/)
    end

    it 'keeps everyone signed in without the setting, or on a model without that column' do
      %i[gone_column nil].each do |column|
        ADMIN.set :admin_password_column, (column unless column == :nil)
        viewer = sign_in('password123')
        run_sql "UPDATE accounts SET crypted_password = 'hashed:other' WHERE role = 'viewer'"
        assert_equal 200, viewer.get('/admin/profile').status
        run_sql "UPDATE accounts SET crypted_password = 'hashed:password123' WHERE role = 'viewer'"
      end
    ensure
      ADMIN.set :admin_password_column, :crypted_password
    end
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
