require_relative 'helper'

describe 'Signing in' do
  # The status of the answer, its heading and the addresses of its buttons.
  def seen(role)
    [browser(role).last_response.status, shown(role).at_css('h1').text, shown(role).css('main a.btn').map { |link| link['href'] }]
  end

  def sign_in(name, password = 'password123', email: 'admin@example.com')
    submit(visit('/admin/sessions/new', name).at_css('form'), { 'email' => email, 'password' => password }, name)
  end

  # Someone without a session; +name+ keeps the browsers of one test apart.
  def guest(name = nil)
    @browsers[name] = Rack::Test::Session.new(Padrino.application)
    name
  end

  it 'asks for an email and a password, and comes back to the page that was opened' do
    guest
    browser(nil).get('/admin/buyers?page=2')
    browser(nil).follow_redirect!
    page = shown(nil)
    assert_equal ['/admin/sessions/new', 'Sign in to Sample Project', 'Sign in to open the page you asked for.', 'en'],
                 [browser(nil).last_request.path, page.at_css('h1').text, page.at_css('[role=status]').text, page.at_css('html')['lang']]
    assert_equal [%w[Email Password], ['email', true]], [page.css('label').map(&:text), page.at_css('[autofocus]').then { |input| [input['id'], input['value'].to_s.empty?] }]
    submit(page.at_css('form'), { 'email' => 'a"b@example.com', 'password' => 'wrong' }, nil)
    page = shown(nil)
    assert_equal ["That email and password don't match an account.", 'a"b@example.com', 'password'],
                 [page.at_css('[role=alert]').text, page.at_css('#email')['value'], page.at_css('[autofocus]')['id']]
    submit(page.at_css('form'), { 'email' => 'admin@example.com', 'password' => 'password123' }, nil)
    assert_equal '/admin/buyers?page=2', address(browser(nil).last_response['Location'])
    assert_equal(['System'], visit('/admin/', nil).css('[aria-pressed=true]').map { |button| button.text.strip })

    # After a form that was sent, the dashboard: only pages are returned to.
    browser(guest(:other)).post('/admin/buyers/create')
    assert_equal [401, 'Sign in to Sample Project', []], seen(:other)
    assert_equal '/admin/', address(sign_in(:other)['Location'])
    assert_nil visit('/admin/sessions/new', guest(:third)).at_css('[role=status]')
    browser(:third).get('/admin//evil.example/buyers')
    assert_match %r{\A(http://example\.org)?/admin/}, sign_in(:third)['Location']
    browser(guest(:fourth)).get('/admin/sessions/create')
    assert_equal '/admin/sessions/new', address(browser(:fourth).last_response['Location'])
    ["a\xFF", "a\0b"].each { |typed| assert_equal [200, 200], [sign_in(:fourth, email: typed).status, sign_in(:fourth, typed).status], typed }
  end

  it 'says so when the session ended or the page is too old, and saves nothing' do
    token = visit('/admin/buyers/new').at_css('[name=authenticity_token]')['value']
    expired = [403, 'This page has expired', ['/admin/']]
    browser.post('/admin/buyers/create', 'buyer[name]' => 'Typed', 'authenticity_token' => 'old')
    assert_equal expired, seen('admin')
    add :buyers, name: 'Ada'
    browser.delete('/admin/buyers/destroy/1')
    assert_equal expired, seen('admin')
    form = visit('/admin/sessions/new', guest).at_css('form')
    browser(nil).clear_cookies
    submit(form, {}, nil)
    assert_equal expired, seen(nil)
    browser.env('rack.session', {})
    browser.clear_cookies
    browser.post('/admin/buyers/create', 'buyer[name]' => 'Typed', 'authenticity_token' => token)
    assert_equal 401, seen('admin')[0]
    assert_includes shown.text, "You were signed out What you sent wasn't saved. Go back to copy your text"
    assert_equal [['Ada']], stored('SELECT name FROM buyers')
  end

  it 'keeps the pages of one admin to the accounts that may open them' do
    add :buyers, name: 'Ada'
    ['/admin/sales', '/admin/%73ales', '/admin/accounts/edit/1', '/admin/buyersx'].each { |path| assert_includes [403, 404], browser('editor').get(path).status, path }
    browser('editor').get('/admin/sales')
    assert_equal [403, "Your account can't open Sales", ['/admin/']], seen('editor')
    assert_includes shown('editor').text, 'You are signed in as editor@example.com.'
    assert_equal([200, 200], %w[/admin/buyers /admin/buyers/show/1].map { |path| browser('editor').get(path).status })
    assert_nil visit('/admin/sales', 'packer').at_css('tbody th a'), 'an empty list'
    browser('editor').get('/admin/nope')
    assert_includes [403, 404], seen('editor')[0]
    browser.get('/admin/nope')
    assert_equal [404, "This page doesn't exist", ['/admin/']], seen('admin')
    browser('packer').get('/admin/parcels/show/9')
    assert_equal [404, "This parcel doesn't exist", ['/admin/']], seen('packer'), 'the list is closed to this account'
    browser.get('/admin/broken')
    assert_equal [500, 'Something went wrong', ['/admin/']], seen('admin')
  end
end

describe 'The menu and the account' do
  it 'has the pages the account may open, and marks the one that is open' do
    add :buyers, name: 'Ada'
    menu = ->(path, role = 'admin') { visit(path, role).css('[data-menu-pages] a').map { |link| [link.text, link['href'], link['aria-current']].compact } }
    assert_empty menu.call('/admin/buyers/edit/1', 'editor')
    assert_equal [%w[Buyers /admin/buyers page], %w[Letters /admin/letters]], menu.call('/admin/buyers/edit/1', 'clerk').values_at(0, 3)
    assert_equal(['page'], visit('/admin/', 'viewer').css('#admin-menu .nav a').map { |link| link['aria-current'] })
    assert_equal([[%w[Letters /admin/letters page]], %w[Phantoms /admin/phantoms]], menu.call('/admin/letters', 'seller').then { |links| [links.select { |link| link[2] }, links.last] })
  end

  it 'has the account: its page, the theme and signing out' do
    ada = 'ada@example.com'
    seen = { ['Ada', 'Ng', ada] => ['Ada Ng', ada], [' ', 'Ng', ada] => ['Ng', ada], ["e\u0301lodie", nil, nil] => ["e\u0301lodie", '#1'], [nil, '', ada] => [ada],
             [nil, nil, "\u{1F469}\u200D\u{1F4BB} <dev>"] => ["\u{1F469}\u200D\u{1F4BB} <dev>"], [nil, nil, ''] => ['#1'] }
    seen.each do |values, lines|
      run_sql "UPDATE accounts SET #{%w[name surname email].zip(values).map { |column, value| "#{column} = #{value ? "'#{value}'" : 'NULL'}" }.join(', ')} WHERE id = 1"
      summary = visit('/admin/').at_css('#admin-menu details summary')
      assert_equal lines, summary.css('.text-truncate').map(&:text)
      assert_equal [lines[0][/\X/].upcase, lines.join(' ')], [summary.at_css('[aria-hidden=true]').text, summary['title']]
    end
    menu = visit('/admin/profile').at_css('#admin-menu details')
    assert_equal([['Your account', '/admin/profile', 'page'], ['System', 'system'], ['Light', 'light'], ['Dark', 'dark'], ['Sign out']],
                 menu.css('a, button').map { |item| [item.text.strip, item['href'] || item['value'], item['aria-current']].compact })
    # A second admin has a session of its own.
    assert_match %r{/admin/sessions/new\z}, submit(menu.css('form').last)['Location']
    assert_nil browser.last_request.session[SampleProject::Admin.session_id]
  end

  { '/admin' => 'admin', '/office/staff' => 'viewer' }.each do |root, role|
    it "keeps the theme for a year in a cookie of the admin at #{root}, also after signing out" do
      themes = ->(page) { [page.at_css('html')['data-bs-theme'], page.css('button[aria-pressed=true]').map { |button| button['value'] }] }
      system = [nil, %w[system system]]
      signed_out = lambda do
        session = browser(role).instance_variable_get(:@env)['rack.session']
        browser(role).env('rack.session', {})
        themes.call(visit("#{root}/sessions/new", role)).first
      ensure
        browser(role).env('rack.session', session)
      end
      choose = ->(place, typed, path = '/profile', env = {}) { submit(visit("#{root}#{path}", role).at_css("#{place} form[data-theme]"), typed, role, env) }
      cookie = ->(answer) { [answer['Set-Cookie']].flatten.join("\n").lines.grep(/admin_theme/).map(&:strip) }
      grouped = visit("#{root}/profile", role).css('.btn-group > *').map(&:name).uniq
      assert_equal %w[button], grouped, 'Bootstrap rounds the first and the last of what is in a group'
      assert_equal system, themes.call(shown(role))
      { 'dark' => ['main', '/profile'], 'light' => ['#admin-menu', '/?a=1&b=%C3%A9'], 'system' => ['main', '/profile'] }.each do |theme, (place, path)|
        answer = choose.call(place, { 'theme' => theme }, path)
        assert_equal "#{root}#{path}", answer['Location'].sub('http://example.org', '')
        assert_equal([["admin_theme=#{theme}", 'httponly', 'max-age=31536000', "path=#{root}", 'samesite=lax']], cookie.call(answer).map { |line| line.downcase.split(/; */).grep_v(/expires/).sort })
        shown = theme unless theme == 'system'
        assert_equal [[shown, [theme, theme]], shown], [themes.call(visit("#{root}/profile", role)), signed_out.call]
      end
      choose.call('main', { 'theme' => 'dark' })
      ['', 'DARK', 'dark; path=/', "dark\r\nx: y"].each { |bad| assert_empty cookie.call(choose.call('main', { 'theme' => bad })), bad }
      assert_equal 'dark', themes.call(visit("#{root}/profile", role)).first
      ['//evil.example/', 'https://evil.example/', '/\\evil.example', '/%09/evil.example', 'x', ''].each { |path| assert_equal "#{root}/", address(choose.call('main', { 'theme' => 'light', 'return_to' => path })['Location']), path }
      assert_match(/; secure/i, cookie.call(choose.call('main', { 'theme' => 'light' }, '/profile', 'HTTPS' => 'on')).join)
      assert_equal 403, browser(role).post("#{root}/theme", 'theme' => 'light').status
      browser(role).set_cookie('admin_theme=blue')
      assert_equal system, themes.call(visit("#{root}/profile", role))
    end
  end

  # Fills in the account page as someone without any other page.
  def change(typed, role = 'viewer')
    submit(visit('/admin/profile', role).at_css('form.admin-form'), typed.to_h { |name, value| [name == :current_password ? 'current_password' : "account[#{name}]", value] }, role)
  end

  def account(role = 'viewer')
    stored("SELECT name, surname, email, crypted_password, role FROM accounts WHERE id = #{account_id(role)}").first
  end

  it 'checks the current password as signing in does, whose method each account model has' do
    me, other = %w[viewer editor].map { |role| Account.find_by_id(account_id(role)) }
    Account.any_instance.stubs(:has_password?).raises(NoMethodError)
    { 'mine' => me, 'theirs' => other, 'wrong' => false }.each { |typed, found| Account.stubs(:authenticate).with('viewer@example.com', typed).returns(found) }
    %w[theirs wrong].each do |typed|
      assert_equal 200, change({ email: 'new@example.com', current_password: typed }).status
      assert_equal [['Current password is not correct.', '#current_password']], problems('viewer')
    end
    assert_equal 302, change({ email: 'new@example.com', current_password: 'mine' }).status
    assert_equal 'new@example.com', account[2]
  end

  it 'checks the current password with what was typed for signing in, as an account can have a user name and no email' do
    viewer = Account.find_by_id(account_id('viewer'))
    Account.stubs(:authenticate).returns(nil)
    Account.stubs(:authenticate).with('vera', 'password123').returns(viewer)
    browser('viewer').env('rack.session', nil)
    browser('viewer').get('/admin/sessions/new')
    submit(shown('viewer').at_css('form'), { 'email' => 'vera', 'password' => 'password123' }, 'viewer')
    typed = { password: 'new password', password_confirmation: 'new password', current_password: 'password123' }
    assert_equal 302, change(typed).status
    assert_equal 'hashed:new password', account[3]

    app = SampleProject::Admin.new!
    app.stubs(session: {}, current_account: Object.new)
    refute app.admin_own_password?('password123')
    session = browser('viewer').last_request.env['rack.session'].to_h
    app.stubs(session: session, access_control: SampleProject::Admin.access_control, request: stub(session_options: {}))
    assert_includes session.values, 'vera'
    app.set_current_account(nil)
    refute_includes session.values, 'vera', 'after signing out'
  end

  it 'lets everyone change the own name, and with the current password the email and the password' do
    page = visit('/admin/profile', 'viewer')
    assert_equal '/admin/profile', page.at_css('form.admin-form')['action']
    assert_equal(%w[given-name family-name email new-password new-password current-password], page.css('main input[autocomplete]').map { |input| input['autocomplete'] })
    assert_equal %w[text email], page.at_css('#account_email').attributes.values_at('type', 'inputmode').map(&:value)
    ask = 'Enter your current password to change your email or password.'
    assert_equal ask, page.at_css('#current_password_hint').text
    # Nothing else can be set, and who is signed in decides whose account it is.
    change({ name: 'Sam', role: 'admin', id: '1', crypted_password: 'x' })
    assert_equal 'Your account was saved.', alert('viewer')
    before = ['Sam', 'X', 'viewer@example.com', 'hashed:password123', 'viewer']
    assert_equal before, account
    refute browser('viewer').last_request.session_options[:renew]

    { { email: 'new@example.com' } => ask, { email: 'new@example.com', current_password: 'wrong' } => 'Current password is not correct.',
      { password: 'new password', password_confirmation: 'new password' } => ask, { password_confirmation: 'x' } => ask }.each do |typed, problem|
      assert_equal 200, change(typed).status
      assert_includes problems('viewer'), [problem, '#current_password']
      password = shown('viewer').at_css('#current_password')
      assert_equal [problem, 'true', ''], [shown('viewer').at_css('#current_password_hint').text, password['aria-invalid'], password['value'].to_s]
      assert_equal typed[:email] || 'viewer@example.com', shown('viewer').at_css('#account_email')['value']
      assert_equal 'Sam X viewer@example.com', shown('viewer').at_css('#admin-menu summary')['title'], 'what the account still is'
      assert_equal [''], shown('viewer').css('main [type=password]').map { |input| input['value'].to_s }.uniq
      assert_equal before, account
    end
    change({ password: 'new password', password_confirmation: 'typo', current_password: 'password123' })
    assert_equal [["The two new passwords don't match", '#account_password_confirmation']], problems('viewer')
    ['', '   '].each do |blank|
      change({ password: blank, password_confirmation: 'x', current_password: 'password123' })
      assert_includes problems('viewer').map(&:last), '#account_password'
    end
    ["a\xFF", "a\0b"].each do |typed|
      { { name: typed } => 'name', { email: typed, current_password: 'password123' } => 'email', { email: typed } => 'email',
        { password: typed, password_confirmation: typed, current_password: 'password123' } => 'password' }.each do |sent, field|
        assert_equal 200, change(sent).status, sent
        assert_includes problems('viewer'), ["#{field.capitalize} isn't valid", "#account_#{field}"]
      end
      change({ email: 'new@example.com', current_password: typed })
      assert_equal [['Current password is not correct.', '#current_password']], problems('viewer')
    end
    assert_equal before, account

    # From here on the browser has only what the admin put into its session.
    browser('viewer').env('rack.session', nil)
    assert_equal 302, change({ email: 'new@example.com', current_password: 'password123' }).status
    assert_equal 302, change({ password: 'new password', password_confirmation: 'new password', current_password: 'password123' }).status
    assert browser('viewer').last_request.session_options[:renew]
    assert_equal 'Your password was changed.', alert('viewer')
    assert_equal ['Sam', 'X', 'new@example.com', 'hashed:new password', 'viewer'], account
    assert_equal 200, browser('viewer').get('/admin/profile').status

    token = shown('viewer').at_css('main [name=authenticity_token]')['value']
    ['account=x', 'account[name][]=x', ''].each { |body| assert_equal 302, browser('viewer').post('/admin/profile', "_method=put&authenticity_token=#{CGI.escape(token)}&#{body}").status, body }
    assert_equal 'Sam', account[0]
  end
end

describe 'The first page' do
  # What was added last: each record with its line and its link.
  def recent(role)
    visit('/admin/', role).css('.admin-feed a').map { |link| link.css('> *').map { |part| part.text.strip.gsub(/\s+/, ' ') } + [link['href']] }
  end

  # Each page with its count, its link for a new record and its newest ones.
  def cards(page = shown)
    page.css('main .col, main .col-xl-4 .list-group-item').to_h do |card|
      name, *others = card.xpath('.//a[not(ancestor::*[contains(@class, "admin-standing")])]')
      [name.text, [card.at_css('span')&.text, others.first&.[]('href'), others.drop(1).map { |link| link.text.strip }]]
    end
  end

  it 'lists what was added last, with at most two queries for each model' do
    now = Time.now.utc
    add :buyers, *(1..7).map { |i| { name: "B#{i}", created_at: now - (i * 3600) } }
    add :pages, { title: 'Old', slug: 'a', state: 1, created_at: '2020-01-02 03:04:05' }, { title: 'New', slug: 'b', state: 0, created_at: now - 1800 }, { title: 'Undated', slug: 'c' }
    add :diaries, title: 'D', created_at: (now - 86_400 * 3).to_date
    add :drafts, { title: 'T', created_at: 'some day' }
    SQL.clear
    rows = recent('clerk')
    assert_equal %w[New B3 B4 B5 B6 B7 D Old], rows.map(&:first)
    assert_equal ['New', 'Draft', "Page \u00B7 30 minutes ago", '/admin/pages/show/2'], rows[0]
    assert_equal ["Buyer \u00B7 about 3 hours ago", '/admin/buyers/show/3'], rows[1].last(2)
    assert_equal ['Old', 'Published', "Page \u00B7 2 Jan 2020", '/admin/pages/show/1'], rows[7]
    assert_equal '/admin/diaries', rows[6].last, 'a page made by hand, without one for a record'
    assert_equal([2, 2, 1, 1], %w[buyers pages diaries drafts].map { |table| queries(table).size })
    assert_equal({ 'Buyers' => ['7', '/admin/buyers/new', []], 'Pages' => ['3', '/admin/pages/new', []], 'Drafts' => ['1', '/admin/drafts/new', []],
                   'Letters' => ['0', '/admin/letters/new', []], 'Diaries' => ['1', nil, []] }, cards(visit('/admin/', 'clerk')))
    assert_equal ['Pages', 'Recently added', 'Totals'], shown('clerk').css('main h2').map(&:text), 'what is in a state comes first'

    # A record that can't be read, and a page of something that isn't there, take nothing else with them.
    logged = []
    Padrino.logger.stubs(:warn).with { |message| logged << message }
    Page.any_instance.stubs(:title).raises('no title')
    assert_equal %w[B3 B4 B5 B6 B7 D], recent('clerk').map(&:first)
    assert_equal ["The first page of the admin can't show Page: no title"], logged.uniq
  end

  it 'shows two of each when there are many pages, and at most twelve' do
    add :buyers, *(1..7).map { |i| { name: "B#{i}", created_at: "2026-01-0#{i} 00:00:00" } }
    add :pages, *(1..7).map { |i| { title: "P#{i}", slug: i.to_s, created_at: "2026-02-0#{i} 00:00:00" } }
    add :diaries, *(1..7).map { |i| { title: "D#{i}", created_at: "2026-03-0#{i}" } }
    assert_equal %w[D7 D6 P7 P6 B7 B6], recent('admin').map(&:first)
    assert_equal %w[D7 D6 D5 D4 D3 P7 P6 P5 P4 P3 B7 B6], recent('clerk').map(&:first)
    run_sql 'DELETE FROM buyers'
    run_sql 'DELETE FROM pages'
    run_sql 'DELETE FROM diaries'
    assert_empty recent('clerk')
    assert_includes shown('clerk').at_css('.admin-feed').text, 'Nothing here yet.'
  end

  it 'shows the newest records of each page when no model says when they were added' do
    add :letters, *(1..5).map { |i| { title: "L#{i} <b>" } }
    add :sales, { number: 'S1', stage: 'packed' }, { number: 'S2', stage: 'packed', status: 1, total: 5 }
    run_sql 'ALTER TABLE visits RENAME TO away'
    seen = cards(visit('/admin/', 'seller'))
    assert_equal 'Sales', seen.keys.first, 'whose records are in a state'
    assert_equal ['5', '/admin/letters/new', ['L5 <b>', 'L4 <b>', 'L3 <b>']], seen['Letters']
    assert_equal ['2', '/admin/sales/new', ['S2 Paid', 'S1']], seen['Sales']
    assert_equal ["\u2013Couldn't be counted", nil, []], seen['Visits'], 'a table that is missing'
    assert_equal ['', nil, []], seen['Phantoms'], 'a line of the menu without a page'
    assert_equal ["Couldn't be counted"], shown('seller').css('main .visually-hidden').map(&:text)
    assert_equal [2, 2], [queries('letters').size, queries('sales').size]
    gone = Object.send(:remove_const, :Visit)
    assert_equal ["\u2013Couldn't be counted", nil, []], cards(visit('/admin/', 'seller'))['Visits'], 'a model that is missing'
    run_sql 'DELETE FROM sales'
    visit('/admin/', 'seller')
    assert_equal(['/admin/sales/new', 'Add the first sale'], shown('seller').at_css('p.card-body a').then { |link| [link['href'], link.text] })
    with_constant(Padrino::Admin::Helpers::DashboardHelpers, :DASHBOARD_PAGES, 2) { assert_equal [[]], cards(visit('/admin/', 'seller')).values.map(&:last).uniq }
  ensure
    run_sql 'ALTER TABLE away RENAME TO visits'
    Object.const_set(:Visit, gone) if gone
  end

  it 'says how to add a page while there is none, and only what the account may open' do
    page = visit('/office/staff/')
    assert_match(/padrino g model product.*padrino g admin_page product -a staff$/m, page.at_css('main pre').text)
    assert_equal %w[Accounts], cards(page).keys
    assert_equal([0, []], visit('/admin/', 'viewer').then { |own| [own.css('pre').size, cards(own).keys] })
  end
end

describe 'Every page' do
  PATHS = %w[/ /buyers /buyers/show/1 /buyers/edit/1 /buyers/new /buyers/delete/1 /buyers?q=zz /sales?filter[status]=paid /sales/show/1 /letters /profile /nope /broken].freeze

  before do
    add :buyers, name: 'Ada', vip: true
    add :sales, number: 'S1', buyer_id: 1, status: 1, stage: 'packed', total: 1200.5
  end

  def pages(paths = PATHS)
    paths.to_h { |path| [path, Nokogiri::HTML(browser.get("/admin#{path}").body)] }.merge('sign in' => visit('/admin/sessions/new', nil))
  end

  it 'has nothing inline that a strict content security policy refuses, and no menu that needs a script' do
    pages.each do |path, page|
      inline = page.css('script:not([src]), style, [style]').map(&:to_s)
      inline += page.xpath('//@*').select { |attribute| attribute.name.start_with?('on') || attribute.value.match?(/\A\s*(?:data|javascript):/i) }.map(&:to_s)
      assert_empty inline, path
      # Bootstrap's script takes the arrow keys and Escape inside its own menus.
      assert_empty page.css('[data-bs-toggle=dropdown]'), path
      assert_equal 1, page.css('h1').size, path
      sheets, preloaded = %w[stylesheet preload].map { |rel| page.css("link[rel=#{rel}]").map { |link| link['href'] } }
      assert_equal [1, ['/admin/stylesheets/bootstrap.min.css']], [sheets.size, preloaded], path
    end
    sheet = browser.get('/admin/stylesheets/application.css').body.gsub(%r{/\*.*?\*/}m, '').strip
    assert_equal 'bootstrap.min.css', sheet[/\A@import "([^"]+)";/, 1], 'first, and never without the rest'
    shown_files = pages(['/']).values[0].css('link[href], script[src], img[src]').map { |tag| tag['href'] || tag['src'] }
    assert_empty(shown_files.reject { |file| browser.get(file).status == 200 })
  end

  it 'is in the language of the request, down to the names of the models' do
    locales = I18n.available_locales.select { |locale| I18n.exists?(:'padrino.admin.dashboard', locale) }
    assert_equal 21, locales.size
    locales.each do |locale|
      I18n.locale = locale
      pages.each do |path, page|
        assert_equal locale.to_s.tr('_', '-'), page.at_css('html')['lang'], path
        refute_match(/translation missing|%\{/i, page.to_html.sub(/data-bulk-status="[^"]*"/, ''), "#{locale} #{path}")
      end
    end
    I18n.locale = :de
    # Nouns have a capital; the name of a record stays as it is.
    add :buyers, name: 'coffee'
    assert_equal ['Buyer erstellen', 'coffee löschen?', 'Suchen in Name, Surname, Country code'],
                 [visit('/admin/buyers/new').at_css('h1').text, visit('/admin/buyers/delete/2').at_css('h1').text, visit('/admin/buyers').at_css('[name=q]')['aria-label']]
    assert_equal(['1.200,50'], rows(visit('/admin/sales')).map { |row| row['Total'].text.strip })
    save('/admin/parcels/new', 'parcel[code]' => '12345678901')
    assert_equal ['Code ist zu lang (höchstens 10 Zeichen)'], problems.map(&:first)
    I18n.backend.store_translations(:de, errors: { messages: { too_long: 'words of the project (%{count})' } })
    save('/admin/parcels/new', 'parcel[code]' => '12345678901')
    assert_equal ['Code words of the project (10)'], problems.map(&:first)
  ensure
    I18n.locale = :en
    I18n.backend.reload!
  end

  it 'shows dates in the format of the language, or as they are without one' do
    run_sql "UPDATE sales SET placed_at = '2026-03-04 05:06:07', ships_on = '2026-03-04', opens_at = '2000-01-01 08:30:00'"
    I18n.enforce_available_locales = false
    times = -> { record(visit('/admin/sales/show/1')).values.flat_map { |cell| cell.css('time').map { |time| time.text.sub(/ [A-Z+-][^ ]*\z/, '') } } }
    I18n.locale = :de
    assert_equal ['04.03.2026 05:06', '04.03.2026', '08:30'], times.call
    I18n.backend.store_translations(:xx, date: { abbr_month_names: [nil] + %w[ene feb mar], month_names: [nil] + %w[enero febrero marzo], abbr_day_names: %w[a] * 7, day_names: %w[a] * 7 })
    I18n.locale = :xx
    assert_equal ['4 mar 2026, 05:06', '4 mar 2026', '08:30'], times.call
    I18n.backend.store_translations(:yy, some: 'text')
    I18n.locale = :yy
    assert_equal ['2026-03-04 05:06', '2026-03-04', '08:30'], times.call
  ensure
    I18n.enforce_available_locales = true
    I18n.locale = :en
    I18n.backend.reload!
  end

  it 'has its own words for an account, which those of the project replace' do
    assert_equal ['Accounts', 'New account'], [visit('/admin/accounts').at_css('h1').text, shown.at_css('.admin-head .btn').text]
    I18n.locale = :de
    assert_equal 'Konten', visit('/admin/accounts').at_css('h1').text
    assert_equal 'Konten', shown.at_css('[data-menu-pages] a[href="/admin/accounts"]').text
    labels = -> { visit('/admin/accounts/new').css('form.admin-form label').map { |label| label.text.sub(/\s*\([^)]*\)\z/, '').strip } }
    de_labels = labels.call
    assert_equal ['Vorname', 'Nachname', 'E-Mail', 'Kennwort', 'Kennwort bestätigen', 'Rolle'], de_labels
    profile_labels = visit('/admin/profile').css('form.admin-form label[for^="account_"]').first(3).map { |label| label.text.sub(/\s*\([^)]*\)\z/, '').strip }
    assert_equal %w[Vorname Nachname E-Mail], profile_labels

    I18n.locale = :fr
    assert_equal 'Comptes', visit('/admin/accounts').at_css('h1').text
    assert_equal 'Comptes', shown.at_css('[data-menu-pages] a[href="/admin/accounts"]').text
    assert_equal ['Prénom', 'Nom', 'E-mail', 'Mot de passe', 'Confirmation du mot de passe', 'Rôle'], labels.call

    # What the project has for English comes after the admin's German, and what it has for German before that.
    I18n.backend.store_translations(:en, models: { account: { name: { one: 'Member', other: 'Members' }, attributes: { email: 'Email address' } } })
    I18n.locale = :de
    assert_equal ['Konten', 'Konto erstellen'], [visit('/admin/accounts').at_css('h1').text, shown.at_css('.admin-head .btn').text]
    assert_equal de_labels, labels.call
    I18n.backend.store_translations(:de, models: { account: { name: { one: 'Benutzer', other: 'Benutzer' }, attributes: { email: 'Dienst-Mail' } } })
    assert_equal 'Benutzer', visit('/admin/accounts').at_css('h1').text
    assert_equal ['Vorname', 'Nachname', 'Dienst-Mail', 'Kennwort', 'Kennwort bestätigen', 'Rolle'], labels.call
  ensure
    I18n.locale = :en
    I18n.backend.reload!
  end

  it 'keeps those words from the other apps of the project, also from one that has accounts of its own' do
    english = %w[Account Accounts Account Accounts Name Email Name Email]
    seen = %i[en de fr].to_h do |locale|
      I18n.locale = locale
      [locale, Nokogiri::HTML(Rack::MockRequest.new(Padrino.application).get('/join').body).css('p, label').map { |word| word.text.delete(': ') }]
    end
    assert_equal({ en: english, de: english, fr: english }, seen)
  ensure
    I18n.locale = :en
  end

  it 'calls a model by its translation, on every page' do
    I18n.backend.store_translations(:en, models: { sale: { name: { one: 'Deal', other: 'Deals' } }, letter: { name: 'Mail' }, buyer: { name: { other: 'Client' } } })
    add :buyers, name: 'Ada', created_at: Time.now
    add :sales, { number: 'S1', stage: 'packed', buyer_id: 1 }, { number: 'S2', stage: 'packed' }
    menu = visit('/admin/').css('[data-menu-pages] a').to_h { |link| [link['href'], link.text] }
    assert_equal %w[Deals Letters Client], menu.values_at('/admin/sales', '/admin/letters', '/admin/buyers')
    assert_includes shown.css('main h2').map(&:text), 'Deals'
    assert_match(/Client/, shown.at_css('.admin-feed').text)
    assert_equal ['Deals', 'New Deal'], [visit('/admin/sales').at_css('h1').text, shown.at_css('.admin-head .btn').text]
    assert_equal 'No Deals match these filters', visit('/admin/sales?filter[stage]=in_transit').at_css('main h2').text
    %w[new edit/1 show/1 delete/1].each { |path| assert_equal 'Deals', visit("/admin/sales/#{path}").at_css('.breadcrumb a').text, path }
    assert_equal ['Delete S1?', 'Delete Deal'], [shown.at_css('h1').text, shown.at_css('.btn-danger').text]
    assert_equal 'Delete 2 Deals?', visit('/admin/sales/delete?ids[]=1&ids[]=2').at_css('h1').text
    assert_equal "Your account can't open Client", visit('/admin/sales/edit/1', 'packer').at_css('#sale_buyer_id_hint').text
    assert_equal '2 Deals were deleted.', delete('sales', %w[1 2])
    assert_equal 'New Mail', visit('/admin/letters/new').at_css('h1').text
    assert_equal 'New Client', visit('/admin/buyers/new').at_css('h1').text
    browser('editor').get('/admin/sales')
    assert_equal "Your account can't open Deals", shown('editor').at_css('h1').text
    browser.get('/admin/sales/show/9')
    assert_equal ["This Deal doesn't exist", 'Show all Deals'], [shown.at_css('h1').text, shown.at_css('main .btn').text]
  ensure
    I18n.reload!
  end

  it 'adds a record in words that fit a name of any gender' do
    I18n.backend.store_translations(:fr, models: { sale: { name: { one: 'commande', other: 'commandes' } } })
    I18n.locale = :fr
    assert_equal ['Ajouter commande'], visit('/admin/sales').css('main a[href="/admin/sales/new"]').map(&:text).uniq, 'a list without records'
    assert_equal 'Ajouter commande', visit('/admin/sales/new').at_css('h1').text
    assert_equal(['Ajouter', 'Ajouter commande'], visit('/admin/').at_css('main a[href="/admin/sales/new"]').then { |link| [link.text, link['aria-label']] })
    browser.get('/admin/sales/delete')
    refute_match(/commande/, alert)
  ensure
    I18n.locale = :en
    I18n.reload!
  end

  it 'says the values of an enum in the words of the project, wherever they are shown or chosen' do
    I18n.backend.store_translations(:en, models: { job: { values: { state: { queued: 'Waiting', done: 'Finished' }, size: { xs: 'Tiny' } } } })
    add :jobs, { title: 'A', state: 0, size: 'xs' }, { title: 'B', state: 1, size: 'xs' }
    page = visit('/admin/jobs')
    assert_equal %w[Waiting Running], page.css('tbody .badge').map(&:text).grep_v('Tiny').uniq.sort.reverse
    assert_equal(%w[All Waiting Running Finished], page.css('nav.admin-states a').map { |link| link.text[/[^\d]+/].strip })
    assert_equal %w[Waiting Running Finished], page.css('.admin-change button[formaction*="column=state"]').map(&:text)
    assert_includes options(page, 'change[size]').map { |option| option.first(2) }, %w[Tiny xs]
    assert_includes options(page, 'filter[size]').map { |option| option.first(2) }, %w[Tiny xs]
    assert_equal(['State: Waiting', 'Size: Tiny'], visit('/admin/jobs?filter[state]=queued&filter[size]=xs').css('.admin-chips .btn:not(.d-sm-none)').map { |chip| chip.text.strip })
    assert_equal %w[Waiting Tiny], visit('/admin/jobs/show/1').css('main .badge').map(&:text)
    assert_equal([%w[Waiting queued]], options(visit('/admin/jobs/edit/1'), 'job[state]').select(&:last).map { |option| option.first(2) })
    assert_includes visit('/admin/').css('main a').map { |link| [link.text[/[^\d]+/].strip, address(link['href'])] }, ['Waiting', '/admin/jobs?filter[state]=queued']
    browser.post('/admin/jobs/change_many?column=state&value=done', 'authenticity_token' => shown.at_css('[name=authenticity_token]')['value'], 'ids' => ['1'])
    assert_match(/State: Finished\z/, alert)
    assert_equal [2, 1], stored('SELECT state FROM jobs ORDER BY id').flatten

    job = Object.const_set(:NightJob, Class.new(Job)).new
    job.state = 'queued'
    assert_equal 'Waiting', Nokogiri::HTML.fragment(SampleProject::Admin.new!.admin_value(job, :state)).text, 'a class that inherits from it'
    I18n.backend.store_translations(:en, models: { night_job: { values: { state: { queued: 'Asleep' } } } })
    assert_equal 'Asleep', Nokogiri::HTML.fragment(SampleProject::Admin.new!.admin_value(job, :state)).text
  ensure
    I18n.reload!
    Object.send(:remove_const, :NightJob) if defined?(NightJob)
  end

  describe 'generated for a model that the project has' do
    # Generates one in a copy of the project, and returns the lines of its controller, its form and the seeds, and what the generator said.
    def admin_for(model)
      Dir.mktmpdir do |folder|
        FileUtils.cp_r('.', folder)
        said, = capture_io { Padrino::Generators::AdminApp.start(['-m', model.name, '-a', 'desk', '-r', folder, '--force']) }
        table = Padrino::Inflections.underscore(model.name).pluralize
        ["desk/controllers/#{table}.rb", "desk/views/#{table}/_form.erb", 'db/seeds.rb'].map { |file| File.read("#{folder}/#{file}") } << said
      end
    end

    def fields_in(form)
      form.scan(/f\.label :(\w+)/).flatten
    end

    it 'has fields only for the columns of the model, and always for the password' do
      controller, form, seeds, said = admin_for(Buyer)
      assert_match(%r{Buyer has no column `role`, so nobody can open /buyers .*add that column, or a method `role`}, said)
      refute_includes said, "can't be read"
      assert_equal %w[name surname password password_confirmation], fields_in(form)
      assert_includes controller, 'fields: [:name, :surname, :password, :password_confirmation]'
      assert_includes controller, ', sort: ["name", "surname"], search: ["name", "surname"])'
      refute_includes seeds, 'Buyer', 'they ask for an email'
      assert_includes said, "Create the first Buyer in 'bundle exec padrino console'"
      refute_includes said, 'rake db:seed'
    end

    it 'has the usual fields for a model whose table is not there yet' do
      Object.const_set(:Ghost, ON_SEQUEL ? Class.new(Sequel::Model) : Class.new(ActiveRecord::Base))
      controller, form, seeds, said = admin_for(Ghost)
      assert_match(/The columns of Ghost can't be read yet.* run its migration, then this again\./, said)
      refute_includes said, 'no column'
      assert_equal %w[name surname email password password_confirmation role], fields_in(form)
      assert_includes controller, 'fields: [:name, :surname, :email, :password, :password_confirmation, :role]'
      assert_includes seeds, 'surname: "Bar", password: password, password_confirmation: password, role: "admin")'
    ensure
      Object.send(:remove_const, :Ghost)
    end

    it 'says nothing of a role that the model works out, or of one that has its column' do
      Buyer.define_method(:role) { 'admin' }
      [Buyer, Account].each { |model| refute_match(/no column|can't be read/, admin_for(model).last) }
    ensure
      Buyer.send(:remove_method, :role)
    end
  end
end
