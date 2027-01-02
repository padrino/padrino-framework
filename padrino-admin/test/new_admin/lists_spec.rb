require_relative 'helper'

describe 'A list' do
  def add_sales(count = 60)
    add :teams, title: 'Ops'
    add :buyers, { name: 'Ada<0>', surname: 'É' }, { name: 'Ada<1>', surname: 'É' }
    add :sales, *Array.new(count) { |i|
      { number: format('T%02d', i), buyer_id: [1, 2, nil][i % 3], status: i.even? ? 0 : 1, stage: i % 3 == 1 ? 'in_transit' : 'packed',
        urgent: [true, false, nil][i % 3], team_id: 1, secret_token: 'hunter2' }
    }
  end

  # What a list shows: the names of its records, the labels of the filters in use and the count.
  def listed(query)
    page = visit("/admin/sales?#{query}")
    [names(page), page.css('.admin-chips .btn').map { |chip| chip.text.strip }, page.at_css('.card-footer span')&.text]
  end

  def numbers(&wanted)
    (0...60).select(&wanted).map { |i| format('T%02d', i) }.reverse
  end

  it 'says its order where no header does, when that is known' do
    add :sales, number: 'S1', stage: 'packed'
    order = ->(path) { [visit(path).at_css('.admin-tools > span')&.text, shown.at_css('#sort option').text] }
    assert_equal [nil, 'Newest first'], order.call('/admin/sales'), 'one record'
    add :sales, number: 'S2', stage: 'packed'
    assert_equal ['Newest first'] * 2, order.call('/admin/sales')
    assert_equal [nil, 'Newest first'], order.call('/admin/sales?sort=number')
    add :countries, { code: 'no', name: 'Norge' }, { code: 'se', name: 'Sverige' }
    assert_equal [nil, 'Default order'], order.call('/admin/countries')
  end

  it 'has pages, with the newest records first' do
    add_sales
    pages = [1, 2, 3].map { |number| visit("/admin/sales?page=#{number}") }
    assert_equal(numbers { true }, pages.flat_map { |page| names(page) })
    box = pages[0].at_css('tbody input')
    assert_equal ['60', 'bulk', 'Select T59'], [box['value'], box['form'], box['aria-label']]
    assert_equal(["1\u201325 of 60", "26\u201350 of 60", "51\u201360 of 60"], pages.map { |page| page.at_css('.card-footer span').text })
    assert_equal(%w[1 2 3], pages.map { |page| page.at_css('.pagination [aria-current=page]').text })
    assert_equal ['/admin/sales?page=2', nil], [pages[0].at_css('a[rel=next]')['href'], pages[2].at_css('a[rel=next]')]
    assert_equal ['/admin/sales?page=2', nil], [pages[2].at_css('a[rel=prev]')['href'], pages[0].at_css('a[rel=prev]')]
    [99, 10**30].each { |number| assert_equal names(pages[2]), names(visit("/admin/sales?page=#{number}")), 'the last page' }
    assert_operator SQL.join[/OFFSET (\d+)/, 1].to_i, :<, 10_000_000

    with_constant(Padrino::Admin::Records, :COUNT_CAP, 30) do
      page = visit('/admin/sales?page=2')
      assert_equal "26\u201350 of 30+", page.at_css('.card-footer span').text
      assert_equal %w[2], page.css('.pagination .d-sm-block').map(&:text), 'the only number that is certain'
      assert_equal names(pages[0]), names(visit('/admin/sales?page=9'))
      assert_equal '30+ of 30+ sales:', visit('/admin/sales?q=T').at_css('.admin-chips span').text
    end
  end

  it 'leaves out the numbers of far pages' do
    add :notes, *Array.new(300) { |i| { title: "N#{i}" } }
    pages = [1, 6, 12].map { |number| visit("/admin/notes?page=#{number}").css('.pagination .d-sm-block').map(&:text) }
    assert_equal [%W[1 2 \u2026 12], %W[1 \u2026 5 6 7 \u2026 12], %W[1 \u2026 11 12]], pages
  end

  it 'counts only when it has to' do
    add :claims, *Array.new(3) { |i| { title: "C#{i}" } }
    visit('/admin/claims')
    assert_equal 1, queries('claims').size
    visit('/admin/claims?q=C1')
    assert_equal 2, queries('claims').size, 'the second one says how many there are without the search'
    assert_match(/LIMIT (10001|\?)/, queries('claims').last, 'counting stops there')
    visit('/admin/claims?filter[buyer_id]=nope')
    assert_equal 1, queries('claims').size
  end

  it 'sorts by a column up, then down, then not at all, and keeps equal records in place' do
    add :buyers, { name: 'B' }, { name: 'A' }, { name: 'C' }
    path = '/admin/buyers?q=&page=1'
    seen = Array.new(4) do
      page = visit(path)
      head = page.css('thead th').find { |cell| cell.text.strip == 'Name' }
      path = head.at_css('a')['href']
      [names(page).join, head['aria-sort'], path]
    end
    up, down, none = '/admin/buyers?sort=name', '/admin/buyers?sort=-name', '/admin/buyers'
    assert_equal [['CAB', 'none', up], ['ABC', 'ascending', down], ['CBA', 'descending', none], ['CAB', 'none', up]], seen

    # SQLite follows this index, which gives equal ones the other way round.
    run_sql 'CREATE INDEX backwards ON sales (total, id DESC)'
    add_sales
    run_sql 'UPDATE sales SET total = 10'
    assert_equal(numbers { true }, [1, 2, 3].flat_map { |page| names(visit("/admin/sales?sort=-total&page=#{page}")) })
  ensure
    run_sql 'DROP INDEX IF EXISTS backwards'
  end

  it 'sorts only by the columns that the controller names' do
    add_sales 3
    ['sort=secret_token', 'sort=id;DROP TABLE sales', 'sort[]=number', 'sort[a]=number', 'sort=%FF'].each do |query|
      assert_equal %w[T02 T01 T00], names(visit("/admin/sales?#{query.gsub(' ', '+')}")), query
    end
  end

  it 'offers the sort in a menu too, in words that fit the column' do
    add_sales 1
    run_sql "UPDATE sales SET placed_at = '2026-03-04 05:06:07', total = 5"
    menu = options(visit('/admin/sales?sort=-status'), 'sort')
    assert_equal ['Newest first', '', false], menu[0]
    assert_equal([["Status \u2193", '-status', true]], menu.select { |option| option[1].end_with?('status') })
    assert_equal(['Number, A to Z', 'Number, Z to A', 'Total, low to high', 'Total, high to low', 'Placed at, oldest first', 'Placed at, newest first'],
                 %w[number -number total -total placed_at -placed_at].map { |value| menu.find { |option| option[1] == value }&.first })
  end

  it 'searches the text columns for what was typed, as it is' do
    add :pages, *['100% legit', 'a_b literal', 'wow!bang', 'back\\slash', 'Plain'].each_with_index.map { |title, i| { title: title, slug: "s#{i}", body: "Body #{i}" } }
    { '100%' => ['100% legit'], 'a_b' => ['a_b literal'], 'wow!bang' => ['wow!bang'], 'back\\' => ['back\\slash'], 'PLAIN' => ['Plain'],
      'body 1' => ['a_b literal'], '  plain ' => ['Plain'], '' => ['Plain', 'back\\slash', 'wow!bang', 'a_b literal', '100% legit'] }.each do |text, found|
      assert_equal found, names(visit("/admin/pages?#{URI.encode_www_form(q: text)}")), text
    end
    box = visit('/admin/pages?q=Plain').at_css('form[role=search] input')
    columns = "title, slug, body, country code, author name#{', about type' unless ON_SEQUEL}"
    assert_equal ['q', 'Plain', "Search #{columns}"], [box['name'], box['value'], box['aria-label']]
    markup = '"><img src=x onerror=alert(1)>'
    page = visit("/admin/pages?#{URI.encode_www_form(q: markup)}")
    assert_equal [markup, 0], [page.at_css('[name=q]')['value'], page.css('img[src=x]').size]
    add :metrics, count: 1
    assert_nil visit('/admin/metrics').at_css('[name=q]'), 'no text to search in'
  end

  it 'answers any address' do
    add_sales 3
    ['page[]=1&sort[]=number&q[]=a', 'page[a]=1&sort[a]=number&q[a]=x', 'page=%FF&sort=%FF&q=%FF%FE', 'q=abc%00def', "q=#{'a' * 5000}", 'page=-1', 'page=0'].each { |query|
      visit("/admin/sales?#{query}")
    }
    ['filter=x', 'filter[]=paid', 'filter[status][]=paid', 'filter[status][x]=paid', 'filter[status]=', 'filter[secret_token]=hunter3', 'filter[number]=T01',
     'filter[nope]=1', 'status=paid'].each { |query| assert_equal "1\u20133 of 3", listed(query)[2], query }
  end

  it 'narrows by enums, check boxes and links' do
    add_sales
    assert_equal [numbers(&:odd?).first(25), []], listed('filter[status]=paid').first(2), 'the links above the list say it'
    { 'filter[stage]=in_transit' => ['Stage: In transit', numbers { |i| i % 3 == 1 }],
      'filter[urgent]=true' => ['Urgent: Yes', numbers { |i| (i % 3).zero? }],
      'filter[urgent]=false' => ['Urgent: No', numbers { |i| i % 3 == 1 }],
      'filter[urgent]=__null__' => ['Urgent: Not set', numbers { |i| i % 3 == 2 }],
      'filter[buyer_id]=2' => ['Buyer: Ada<1> É', numbers { |i| i % 3 == 1 }],
      'filter[buyer_id]=__null__' => ['Buyer: Not set', numbers { |i| i % 3 == 2 }] }.each do |query, (label, found)|
      assert_equal [found.first(25), [label]], listed(query).first(2), query
    end
    assert_equal [%w[T33 T39], ["\u201CT3\u201D", 'Buyer: Ada<0> É', 'Status: Paid', 'Number, A to Z'], "1\u20132 of 2"], listed('filter[status]=paid&filter[buyer_id]=1&q=T3&sort=number')

    ['filter[status]=nope', 'filter[status]=1', 'filter[urgent]=1', 'filter[buyer_id]=1abc', 'filter[buyer_id]=1%20OR%201=1', 'filter[buyer_id]=%FF1x',
     'filter[buyer_id]=%C3%A9', "filter[buyer_id]=#{'9' * 40}", 'filter[status]=__null__&filter[urgent]=__null__'].each do |query|
      assert_empty listed(query)[0], query
    end
  end

  it 'narrows by a link whose key is text' do
    add :countries, { code: 'no', name: 'Norge' }, { code: 'fr', name: 'France' }
    add :buyers, { name: 'A', country_code: 'no' }, { name: 'B' }
    assert_equal %w[B], names(visit('/admin/buyers?filter[country_code]=__null__'))
    assert_equal(['Country code: no'], visit('/admin/buyers?filter[country_code]=no').css('.admin-chips .btn').map { |chip| chip.text.strip })
    assert_equal %w[A], names
  end

  it 'has one form for the search, the sort and the filters, and a way to take each off' do
    add_sales
    page = visit('/admin/sales?filter[status]=paid&filter[buyer_id]=1&q=T&sort=-number')
    form = page.at_css('form.admin-tools')
    assert_equal ['get', '/admin/sales'], [form['method'], form['action']]
    assert_equal([%w[q T], %w[filter[status] paid]], form.css('input').map { |input| [input['name'], input['value']] }, 'the state that the links above the list have')
    assert_nil form.at_css('select[name="filter[status]"]')
    assert_equal [['Any', '', false], ['Ada<0> É', '1', true], ['Ada<1> É', '2', false], ['Not set', '__null__', false]], options(form, 'filter[buyer_id]')
    assert_equal ['Any', 'In transit', 'Packed'], options(form, 'filter[stage]').map(&:first).sort, 'one that is always set'
    assert_equal(['', 'true', 'false', '__null__'], options(form, 'filter[urgent]').map { |option| option[1] })
    assert_equal 'Buyer', form.at_css("label[for='#{form.at_css('select[name="filter[buyer_id]"]')['id']}']").text
    assert_equal([["Remove filter \u201CT\u201D", '/admin/sales?sort=-number&filter[buyer_id]=1&filter[status]=paid'],
                  ['Remove filter Buyer: Ada<0> É', '/admin/sales?sort=-number&q=T&filter[status]=paid'],
                  ['Remove filter Status: Paid', '/admin/sales?sort=-number&q=T&filter[buyer_id]=1'],
                  ['Remove filter Number, Z to A', '/admin/sales?q=T&filter[buyer_id]=1&filter[status]=paid'],
                  ['Clear all', '/admin/sales']], page.css('.admin-chips a').map { |link| [link['aria-label'] || link.text, address(link['href'])] })

    assert_equal '/admin/sales?q=T&filter[status]=paid', address(form.at_css('.admin-panel a')['href']), 'without what the menu has'
    assert_equal ['gone', 'gone', true], options(visit('/admin/sales?filter[stage]=gone'), 'filter[stage]').last, 'so that another filter keeps it'
  end

  it 'has no menu for a link to a table with more than 200 records, and looks at such a table once' do
    add :buyers, { name: 'Ada' }, *Array.new(199) { |i| { name: "Bulk#{i}" } }
    add :sales, *Array.new(5) { |i| { number: "S#{i}", buyer_id: 1, status: 0, stage: 'packed' } }
    assert_equal 202, options(visit('/admin/sales'), 'filter[buyer_id]').size
    add :buyers, name: 'One more'
    2.times { visit('/admin/sales') }
    assert_equal 1, queries('buyers').size, 'the names of the rows'

    page = visit('/admin/sales?filter[buyer_id]=1&filter[status]=pending')
    assert_equal 1, queries('buyers').size
    assert_equal(%w[sort filter[stage] filter[team_id] filter[urgent]], page.css('form.admin-tools select').map { |menu| menu['name'] })
    assert_equal '1', page.at_css('form.admin-tools input[name="filter[buyer_id]"]')['value']
    menu = page.at_css('.admin-filters')
    assert_equal ['/admin/sales?filter[buyer_id]=1&filter[status]=pending', nil], [address(menu.at_css('.admin-panel a')['href']), menu.at_css('summary').text[/\d/]],
                 'what the menu has not, it neither clears nor counts'
    assert_equal(['Buyer: Ada', 'Status: Pending'], page.css('.admin-chips .btn').map { |chip| chip.text.strip })
    assert_equal 5, names(page).size
  end

  it 'says why it is empty and what to do' do
    seen = lambda do |path|
      page = visit(path)
      [page.css('main .card h2, main .card p.text-body-secondary').map(&:text), page.css('main .card a').map { |link| [link.text, address(link['href'])] }, page.css('form.admin-tools').size]
    end
    assert_equal [['No sales yet', 'The sales you add are listed here, where you can search, sort and edit them.'], [['New sale', '/admin/sales/new']], 0], seen.call('/admin/sales')
    add_sales 1
    all = [['Show all sales', '/admin/sales']]
    assert_equal [["No sale matches \u201Czz\u201D", 'Search looks in number, spare, remarks. Check the spelling or try fewer letters.'], all, 1], seen.call('/admin/sales?q=zz&filter[status]=paid')
    assert_equal [['No sales match these filters'], all, 1], seen.call('/admin/sales?filter[status]=paid')
  end

  it 'says when the database could not do the search, and hides no other error' do
    add_sales 2
    logged = []
    Padrino.logger.stubs(:error).with { |message| logged << message }
    refused = ON_SEQUEL ? Sequel::DatabaseError : ActiveRecord::StatementInvalid
    Padrino::Admin::Records.any_instance.stubs(:search).raises(refused.new("no operator \xFF".b))
    page = visit('/admin/sales?q=T01&page=3')
    assert_equal ["This search couldn't be done", 'T01'], [page.at_css('main .card h2').text, page.at_css('[name=q]')['value']]
    assert_equal ["The search for \"T01\" in number, spare, remarks failed: no operator \uFFFD"], logged
  end

  it 'keeps its page, order, search and filters through the pages of a record' do
    add_sales
    state = 'sort=number&q=T&filter[buyer_id]=1&filter[status]=paid'
    run_sql 'UPDATE sales SET buyer_id = 1'
    page = visit("/admin/sales?page=2&#{state}")
    id = page.at_css('tbody input')['value']
    links = { 'tbody th a' => "/show/#{id}", 'td.admin-actions a' => "/edit/#{id}", 'a.btn-primary' => '/new' }
    links.each { |css, path| assert_equal "/admin/sales#{path}?page=2&#{state}", address(page.at_css(css)['href']) }
    assert_equal(["/admin/sales?#{state}", '/admin/sales?sort=-number&q=T&filter[buyer_id]=1&filter[status]=paid'],
                 [page.at_css('a[rel=prev]')['href'], page.at_css('thead th a')['href']].map { |path| address(path) })
    show = visit(page.at_css('tbody th a')['href'])
    assert_equal(["/admin/sales?page=2&#{state}", "/admin/sales/edit/#{id}?page=2&#{state}", "/admin/sales/delete/#{id}?page=2&#{state}"],
                 ['.breadcrumb a', 'main a.btn-primary', 'a[data-delete-dialog]'].map { |css| address(show.at_css(css)['href']) })

    form = visit(show.at_css('main a.btn-primary')['href']).at_css('form.admin-form')
    assert_equal(["/admin/sales/update/#{id}?page=2&#{state}", "/admin/sales/show/#{id}?page=2&#{state}"], [form['action'], form.at_css('.card-footer a')['href']].map { |path| address(path) })
    assert_equal "/admin/sales?page=2&#{state}#row-#{id}", address(submit(form)['Location'])
    assert_equal "/admin/sales/edit/#{id}?page=2&#{state}", address(submit(form, 'save_and_continue' => '1')['Location'])

    form = visit(page.at_css('a.btn-primary')['href']).at_css('form.admin-form')
    assert_equal(["/admin/sales/create?page=2&#{state}", "/admin/sales?page=2&#{state}"], [form['action'], form.at_css('.card-footer a')['href']].map { |path| address(path) })
    assert_equal "/admin/sales?page=2&#{state}#row-61", address(submit(form, 'sale[number]' => 'N', 'sale[stage]' => 'packed')['Location'])

    question = visit(show.at_css('a[data-delete-dialog]')['href']).at_css('#admin-delete')
    assert_equal(["/admin/sales/destroy/#{id}?page=2&#{state}", "/admin/sales/show/#{id}?page=2&#{state}"], [question['action'], question.at_css('a')['href']].map { |path| address(path) })
    assert_equal "/admin/sales?page=2&#{state}", address(submit(question)['Location'])
    bulk = visit("/admin/sales?page=2&#{state}").at_css('#bulk')
    question = visit("#{bulk['action']}?#{URI.encode_www_form(fields(bulk) + [%w[ids[] 1], %w[ids[] 3]])}").at_css('#admin-delete')
    assert_equal "/admin/sales/destroy_many?page=2&#{state}", address(question['action'])
    browser.get(bulk['action'], fields(bulk).to_h)
    assert_equal "/admin/sales?page=2&#{state}", address(browser.last_response['Location']), 'nothing was ticked'
  end

  it 'shows the names of linked records with one query for each column, and a link where the account may go' do
    add :countries, code: 'no', name: 'Norge'
    add :teams, title: 'Ops & <co>'
    add :buyers, { name: 'Ada<i>', surname: 'Byron', country_code: 'no', api_token: 'hunter2' }, { name: '', surname: '', country_code: 'gone', manager_id: 1 }
    add :sales, *Array.new(20) { |i| { number: "T#{i}", buyer_id: [1, 2, 99, nil][i % 4], status: 0, stage: 'packed', team_id: 1 } }
    # Too many for a menu, whose query would do for the rows too.
    Padrino::Admin::Helpers::LinkHelpers.large_tables = { 'Buyer' => Process.clock_gettime(Process::CLOCK_MONOTONIC) }.freeze
    cells = ->(page, column) { rows(page).map { |row| row[column].inner_html.strip }.uniq }
    text = ->(shown) { %(<span dir="auto">#{shown}</span>) }
    dash = %(<span class="text-body-secondary" aria-hidden="true">\u2013</span><span class="visually-hidden">Not set</span>)
    page = visit('/admin/sales')
    assert_equal [1, 1], [queries('buyers').size, queries('teams').size]
    assert_equal [dash, text.call('#99'), '<a href="/admin/buyers/show/2" dir="auto">#2</a>', '<a href="/admin/buyers/show/1" dir="auto">Ada&lt;i&gt; Byron</a>'], cells.call(page, 'Buyer')
    assert_equal [text.call('Ops &amp; &lt;co&gt;')], cells.call(page, 'Team'), 'a model without a page'
    assert_equal [dash, text.call('#99'), text.call('#2'), text.call('#1')], cells.call(visit('/admin/sales', 'packer'), 'Buyer'), 'the page of buyers is closed'
    page = visit('/admin/buyers')
    assert_equal [text.call('#gone'), '<a href="/admin/countries/show/no" dir="auto">no</a>'], cells.call(page, 'Country code')
    refute_includes page.to_html, 'hunter2'
  end

  it 'says that there are no records when a list without a search gets one' do
    empty = visit('/admin/metrics').at_css('.card-body.text-center').text.squeeze(" \n")
    refute_nil visit('/admin/metrics?q=zz').at_css('.card-body.text-center')
    assert_equal empty, visit('/admin/metrics?q=zz').at_css('.card-body.text-center').text.squeeze(" \n")
    add :metrics, count: 1
    assert_equal 1, rows(visit('/admin/metrics?q=zz')).size
  end

  it 'shows each value by its type' do
    add :buyers, { name: 'עברית <i>', vip: true }, { name: ' ', vip: false }, { vip: nil }
    add :sales, { number: 'S1', status: 1, stage: 'in_transit', total: BigDecimal('1200.5'), placed_at: '2026-03-04 05:06:07' }, { number: 'S2', stage: 'packed' }
    page = visit('/admin/sales?sort=number')
    first, second = rows(page).map { |row| row.transform_values { |cell| [cell.inner_html.strip, cell['class']] } }
    dash = %(<span class="text-body-secondary" aria-hidden="true">\u2013</span><span class="visually-hidden">Not set</span>)
    assert_equal [['1,200.50', 'text-end d-none d-sm-table-cell'], dash], [first['Total'], second['Total'][0]]
    assert_equal(['Total'], page.css('thead th.text-end').map { |head| head.text.strip })
    assert_equal ['<span class="badge text-success-emphasis bg-success-subtle border-success-subtle" dir="auto">Paid</span>', dash], [first['Status'][0], second['Status'][0]]
    assert_equal ['<span class="badge text-primary-emphasis bg-primary-subtle border-primary-subtle" dir="auto">In transit</span>', '<span class="badge" dir="auto">Packed</span>'],
                 [first['Stage'][0], second['Stage'][0]], 'one with a colour from the app'

    add :sales, number: 'S3', stage: 'x'
    run_sql "UPDATE sales SET stage = CAST(x'61FF' AS TEXT) WHERE number = 'S3'"
    assert_equal "A\uFFFD", rows(visit('/admin/sales?sort=number')).last['Stage'].text, "bytes that aren't text"

    third, second, first = rows(visit('/admin/buyers'))
    assert_equal(['Yes', 'No', "\u2013Not set"], [first, second, third].map { |row| row['VIP'].text.strip })
    assert_equal(['עברית <i>', '#2', '#3'], names.reverse)
    assert_equal ['Select #2', 'Edit #2'], [shown.at_css('#row-2 input')['aria-label'], shown.at_css('#row-2 .admin-actions a')['aria-label']]
    assert_match(/\A<a href="[^"]+" dir="auto">/, first['Name'].inner_html.strip)
    assert_equal ['1', false], [first['ID'].text.strip, first['ID']['class'].to_s.include?('text-end')], 'a key is no amount'
  end

  # The values of each row that are under its name on a phone.
  def lines(page = shown)
    page.css('tbody tr').map { |row| row.at_css('th > .admin-more.d-sm-none')&.css('> bdi')&.map(&:text) }
  end

  it 'has the name and the state on a phone, with the other values in a line under the name' do
    add :buyers, name: '<b> who has a name of some length', surname: 'Ng'
    add :teams, title: 'Ops & <co>'
    add :sales, { number: 'S1', buyer_id: 1, status: 1, stage: 'in_transit', total: BigDecimal('1200.5'), placed_at: '2026-03-04 05:06:07', team_id: 1, urgent: true },
        { number: 'S2', stage: 'packed', urgent: false }
    page = visit('/admin/sales?sort=number')
    shown_on = page.css('thead th').group_by { |head| head['class'].to_s[/d-\w+-table-cell/] }.transform_values { |heads| heads.map { |head| head.text.strip } }
    assert_equal [%w[Number Status], 3, 2], [shown_on[nil], shown_on['d-sm-table-cell'].size, shown_on['d-xl-table-cell'].size]
    first, second = lines
    assert_equal ['<b> who has a name of some length Ng', 'In transit', 'Total: 1,200.50', 'Ops & <co>', '4 Mar 2026, 05:06'].sort, first.sort
    shown_in = { 'Buyer' => '<b>', 'Total' => 'Total', 'Placed at' => '4 Mar' }
    heads = page.css('thead th').map { |head| head.text.strip }
    assert_equal(heads & shown_in.keys, shown_in.keys.sort_by { |head| first.index { |words| words.start_with?(shown_in[head]) } }, 'in the order of the columns')
    assert_equal %w[Packed], second, 'without what is blank'
    assert_equal(*%w[thead tbody].map { |part| page.css("#{part} tr:first-child > *").map { |cell| cell['class'] }[1..-2] })
  end

  it 'has the state on phones wherever the page lists it, and labels a value that says nothing alone' do
    add :jobs, { title: 'J1', state: 1, rush: true, buyer_id: nil }, { title: 'J2', rush: false }
    file = 'admin/views/jobs/index.erb'
    before = File.read(file)
    File.write(file, before.sub(/columns = \[.*?\]/m, 'columns = %i[title made_on rush lock_version id state]'))
    SampleProject::Admin.reload!
    page = visit('/admin/jobs')
    classes = page.css('thead th').map { |head| head['class']&.sub('text-end ', '') }
    assert_equal [nil, *['d-none d-sm-table-cell'] * 3, 'd-none d-xl-table-cell', nil], classes
    assert_equal [['Lock version: 0', 'ID: 2'], ['Rush', 'Lock version: 0', 'ID: 1']], lines
  ensure
    File.write(file, before)
    SampleProject::Admin.reload!
  end

  it 'has no line without a value for it, and asks the database for nothing more' do
    add :claims, title: 'C1'
    visit('/admin/claims')
    assert_equal [nil], lines
    assert_equal 1, SQL.grep(/FROM ["`]claims["`]/).size
  end

  it 'uses models whose names mean something else in a view, and columns without text' do
    add :texts, author_code: 'ada', mood: 'warm', title: 'Greeting', answer: false
    add :titles, name: 'Editor'
    add :metrics, count: 42, active: true
    assert_equal %w[Greeting], names(visit('/admin/texts'))
    assert_equal %w[Negative ada], [rows[0]['Answer'].text.strip, rows[0]['Author code'].text.strip]
    visit('/admin/texts/show/1')
    assert_equal %w[Greeting Negative], [shown.at_css('h1').text, record['Answer'].text]
    assert_equal ['Edit Editor', 'Editor'], [visit('/admin/titles/edit/1').at_css('h1').text, shown.at_css('input[name="title[name]"]')['value']]
    assert_equal 302, save('/admin/titles/edit/1', 'title[name]' => 'Chief').status
    assert_equal 'Chief', visit('/admin/titles/show/1').at_css('h1').text
    assert_equal ['#1'], names(visit('/admin/metrics')), 'whose first column is its key'
    assert_equal '/admin/metrics/show/1', shown.at_css('tbody th a')['href']
  end

  describe 'of a scope' do
    def list(scope, params = {}, **options)
      Padrino::Admin::List.new(Padrino::Admin::Records.of(scope), params, **options)
    end

    before { add :parcels, { title: 'Charlie', units: 2 }, { title: 'Alpha', units: 1 }, { title: 'Beta', units: 1 } }

    it 'keeps the order of the scope until the address asks for another' do
      # Sorting by units alone, SQLite follows this index and gives equal ones in reverse.
      run_sql 'CREATE INDEX backwards ON parcels (units, id DESC)'
      ordered = Parcel.order(:units)
      seen = list(ordered, sort: %w[id title units])
      assert_equal [%w[Alpha Beta Charlie], nil, nil, nil], [seen.records.map(&:title), seen.sort, seen.direction(:id), seen.direction(:units)]
      assert_equal [false, true], [seen, list(Parcel)].map(&:last_added_first?)
      seen = list(ordered, { 'sort' => '-title' }, sort: %w[id title units])
      assert_equal [%w[Charlie Beta Alpha], '-title', :desc], [seen.records.map(&:title), seen.sort, seen.direction(:title)]
    ensure
      run_sql 'DROP INDEX IF EXISTS backwards'
    end

    it 'counts what the scope has, whatever it selects, and says whether more come' do
      selected = ON_SEQUEL ? Parcel.select_append(Sequel.lit('1 AS one')) : Parcel.select('parcels.*, 1 AS one')
      assert_equal([1, 3], list(selected, { 'page' => '2' }, sort: %w[id], per_page: 2).then { |seen| [seen.records.size, seen.total_count] })
      assert_equal([1, 2, true], list(Parcel, { 'q' => 'l' }, search: %w[title], per_page: 1).then { |seen| [seen.records.size, seen.total_count, seen.next?] })
      assert_equal([25, false], list(Parcel, { 'page' => '3' }, per_page: 0).then { |seen| [Padrino::Admin::List::PER_PAGE, seen.next?] })
      refute_predicate list(Parcel, { 'page' => '3' }, per_page: 1), :next?
      assert_equal 'a' * 199, list(Parcel, { 'q' => "#{'a' * 199} b" }, search: %w[title]).query, 'no space where it was cut'
    end

    it 'raises an error of the app, and one of a list that fails without the search too' do
      error = ON_SEQUEL ? Sequel::DatabaseError : ActiveRecord::StatementInvalid
      broken = ON_SEQUEL ? Parcel.where(typo: 1) : Parcel.where('typo = 1')
      assert_raises(error) { list(broken, { 'q' => 'a' }, search: %w[title]) }
      assert_raises(error) { list(broken) }
      Padrino::Admin::Records.any_instance.stubs(:search).raises(NameError)
      assert_raises(NameError) { list(Parcel, { 'q' => 'a' }, search: %w[title]) }
    end

    it 'takes only the records of a model' do
      assert_raises(ArgumentError) { list([Parcel.first]) }
      assert_raises(ArgumentError) { list(String) }
      assert_equal %w[1 2], list(DB[:parcels].exclude(id: 3), sort: %w[id], search: %w[title]).records.map { |row| row[:id].to_s }.sort if ON_SEQUEL
    end

    it 'takes columns with any name, and searches the stored text of those the model converts' do
      run_sql 'CREATE TABLE IF NOT EXISTS libros ("código" INTEGER PRIMARY KEY, "título" TEXT, "first-name" TEXT)'
      libro = ON_SEQUEL ? Class.new(Sequel::Model(:libros)) : Class.new(ActiveRecord::Base) { self.table_name = 'libros'; def self.name; 'Libro'; end; self.primary_key = 'código' }
      run_sql %q(INSERT INTO libros ("título", "first-name") VALUES ('B', 'x'), ('A', 'y'))
      { nil => [2, 1], 'título' => [2, 1], '-título' => [1, 2], '-first-name' => [2, 1] }.each do |sort, keys|
        assert_equal keys, list(libro, { 'sort' => sort }, sort: %w[título first-name]).records.map { |record| record[:código] }, sort.inspect
      end
      next if ON_SEQUEL

      contact = Class.new(ActiveRecord::Base) do
        self.table_name = 'titles'
        attribute :name, Class.new(ActiveRecord::Type::String) { def serialize(value); value&.delete('^0-9'); end }.new
      end
      run_sql "INSERT INTO titles (name) VALUES ('555-0100')"
      assert_equal 1, list(contact, { 'q' => '5-01' }, search: %w[name]).records.size
    ensure
      run_sql 'DROP TABLE IF EXISTS libros'
    end
  end
end
