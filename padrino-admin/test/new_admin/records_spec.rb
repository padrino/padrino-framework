require_relative 'helper'

DASH = %(<span class="text-body-secondary" aria-hidden="true">\u2013</span><span class="visually-hidden">Not set</span>).freeze

describe 'The page of a record' do
  it 'shows each value by its type' do
    add :buyers, name: 'Ada', surname: 'Byron'
    add :sales, number: 'S1', buyer_id: 1, status: 1, stage: 'packed', urgent: true, total: 1200.5, placed_at: '2026-03-04 05:06:07', ships_on: '2026-03-04', opens_at: '2000-01-01 08:30:00',
                spare: ' ', remarks: "<b>One</b>\nTwo", secret_token: 'hunter2'
    page = visit('/admin/sales/show/1')
    values = record(page).transform_values { |cell| cell.inner_html.strip }
    assert_equal ['Number', 'Buyer', 'Status', 'Stage', 'Total', 'Placed at', 'Team', 'Urgent', 'Ships on', 'Opens at', 'Spare', 'Remarks'], values.keys
    refute_includes page.to_html, 'hunter2'
    assert_equal ['<div class="admin-long" dir="auto">S1</div>', '<a href="/admin/buyers/show/1" dir="auto">Ada Byron</a>', '1,200.50', 'Yes', DASH, DASH,
                  "<div class=\"admin-long\" dir=\"auto\">&lt;b&gt;One&lt;/b&gt;\nTwo</div>"],
                 values.values_at('Number', 'Buyer', 'Total', 'Urgent', 'Team', 'Spare', 'Remarks')
    assert_equal ['<span class="badge text-success-emphasis bg-success-subtle border-success-subtle" dir="auto">Paid</span>', '<span class="badge" dir="auto">Packed</span>'],
                 values.values_at('Status', 'Stage')
    time = ->(name) { record[name].at_css('time') }
    assert_match(/\A4 Mar 2026, 05:06 \S+\z/, time.call('Placed at').text)
    assert_match(/2026-03-04 05:06:07/, time.call('Placed at')['title'])
    assert_match(/\A2026-03-04T05:06:07/, time.call('Placed at')['datetime'])
    assert_equal ['4 Mar 2026', '2026-03-04', '08:30'], [time.call('Ships on').text, time.call('Ships on')['datetime'], time.call('Opens at').text]
  end

  it 'has the key and the times of the record, and what can be done with it' do
    add :buyers, { name: 'Ada', created_at: Time.now.utc - 7300 }, { name: ' ' }
    page = visit('/admin/buyers/show/1')
    assert_equal ['Ada', "Ada \u00B7 Sample Project Admin", %w[/admin/buyers /admin/buyers/delete/1 /admin/buyers/edit/1]],
                 [page.at_css('h1').text, page.at_css('title').text, page.css('.admin-head a').map { |link| link['href'] }]
    assert_equal %w[ID Created], record(page, '.col-xl-4').keys
    created = record(page, '.col-xl-4')['Created'].at_css('time')
    assert_equal 'about 2 hours ago', created.text
    assert_match(/\A\d{4}-\d\d-\d\d \d\d:\d\d:\d\d \S+\z/, created['title'])
    assert_equal '#2', visit('/admin/buyers/show/2').at_css('h1').text, 'without a name'
    assert_equal ['Manager', 'Country code', 'VIP'].sort, (record.keys & ['Manager', 'Country code', 'VIP']).sort
  end

  it 'lists what points at the record, where the account may go' do
    add :buyers, { name: 'Ada' }, { name: 'B', manager_id: 1 }
    add :sales, { buyer_id: 1, stage: 'packed' }, { buyer_id: 1, stage: 'packed', status: 1 }, { buyer_id: 2, stage: 'packed' }
    add :claims, buyer_id: 1
    add :remarks, about_type: 'Buyer', about_id: 1 unless ON_SEQUEL
    related = ->(page) { page.css('main section .list-group-item').map { |item| [item.text.split.join(' '), item['href'] && address(item['href'])] } }
    all_reports = ['Show all reports 1', '/admin/buyers?filter[manager_id]=1']
    # Letters, visits and those of a model without a page don't link back with a menu of their own, or have no page.
    page = visit('/admin/buyers/show/1')
    assert_equal [['Reports', nil], ['B', '/admin/buyers/show/2'], all_reports,
                  ['Sales', nil], ['#2 Paid', '/admin/sales/show/2'], ['#1', '/admin/sales/show/1'], ['Show all sales 2', '/admin/sales?filter[buyer_id]=1']], related.call(page)
    assert_equal [1, 'badge'], [queries('sales').size, page.at_css('a[href="/admin/sales/show/2"] .badge')['class'].split.first]
    assert_equal 2, rows(visit('/admin/sales?filter[buyer_id]=1')).size
    assert_equal [['Reports 0', nil], ['Sales', nil], ['#3', '/admin/sales/show/3'], ['Show all sales 1', '/admin/sales?filter[buyer_id]=2']], related.call(visit('/admin/buyers/show/2'))
    assert_equal [['Reports', nil], ['B', '/admin/buyers/show/2'], all_reports], related.call(visit('/admin/buyers/show/1', 'editor'))
    Sale.any_instance.stubs(:number).raises('no number')
    assert_includes related.call(visit('/admin/buyers/show/1')), ['#2 Paid', '/admin/sales/show/2'], "one that can't give its name takes nothing else with it"
  end

  it 'shows the newest five of those, and counts them with one more query' do
    add :buyers, name: 'Ada'
    add :buyers, *(1..6).map { |i| { name: "<b>#{i}", manager_id: 1, created_at: "2020-01-0#{i} 00:00:00" } }
    add :sales, *Array.new(6) { { buyer_id: 1, stage: 'packed' } }
    page = visit('/admin/buyers/show/1')
    links = page.css('main section a').map { |link| link.text.split.join(' ') }
    assert_equal ['<b>6 6 Jan 2020', '<b>5 5 Jan 2020', '<b>4 4 Jan 2020', '<b>3 3 Jan 2020', '<b>2 2 Jan 2020', 'Show all reports 6'], links.first(6)
    assert_equal [2, 'Show all sales 6'], [queries('sales').size, links.last]
    with_constant(Padrino::Admin::Records, :COUNT_CAP, 5) { assert_equal 'Show all sales 5+', visit('/admin/buyers/show/1').css('main section a').last.text.split.join(' ') }
  end

  it 'finds no record for a key that can not be one, without asking the database' do
    add :buyers, name: 'Ada'
    token = visit('/admin/buyers/new').at_css('[name=authenticity_token]')['value']
    SQL.clear
    ['not-an-id', '1x', '9' * 30, '%FF'].each do |key|
      statuses = %w[show edit delete].map { |page| browser.get("/admin/buyers/#{page}/#{key}").status }
      statuses << browser.put("/admin/buyers/update/#{key}", 'authenticity_token' => token, 'buyer' => { 'name' => 'B' }).status
      statuses << browser.delete("/admin/buyers/destroy/#{key}", 'authenticity_token' => token).status
      assert_equal [404] * 5, statuses, key
    end
    assert_empty queries('buyers')
    assert_equal [['Ada']], stored('SELECT name FROM buyers')
    assert_equal 404, browser.get('/admin/buyers/show/2').status
    assert_equal ["This buyer doesn't exist", [['Show all buyers', '/admin/buyers']]], [shown.at_css('h1').text, shown.css('main .btn').map { |link| [link.text, link['href']] }]
  end

  it 'survives long texts, texts in other encodings and markup, on every page' do
    long = "\u65E5\u672C\u8A9E\u{1F680} <script>alert(1)</script> #{"\u00C9" * 300}"
    save('/admin/pages/new', 'page[title]' => long, 'page[slug]' => 'a', 'page[body]' => 'x' * 4500) unless ON_SEQUEL
    add :pages, title: long, slug: 'b', body: '"><img src=x>'
    unless ON_SEQUEL
      # The model wants a team, so that nothing was saved.
      add :teams, title: 'Core'
      submit(shown.at_css('form.admin-form'))
      browser.follow_redirect!
      assert_operator [browser.last_response['Set-Cookie']].flatten.join.size, :<, 4096
      assert_operator shown.at_css('main > .alert').text.strip.size, :<=, 120, 'the message fits a cookie'
    end
    pages = ['', '/show/1', '/edit/1', '/delete/1'].map { |path| visit("/admin/pages#{path}") }
    pages.each do |page|
      assert_empty page.css('script:not([src]), img[src=x]')
      assert_operator page.at_css('title').text.size, :<=, 120
      assert_operator page.at_css('h1').text.size, :<=, 100
    end
    assert_equal(["\u65E5\u672C\u8A9E\u{1F680} <script>alert(1)</script> ", "\u2026"], pages[1].at_css('h1').text.then { |text| [text[/\A[^\u00C9]*/], text[-1]] })
    assert_equal long, record(pages[1])['Title'].text
    assert_operator names(pages[0])[0].size, :<=, 120

    # Text as bytes, as an old database can have it.
    run_sql "UPDATE pages SET title = CAST(X'C3C374C3C3207261770A6C696E65' AS #{ON_SEQUEL ? 'BLOB' : 'TEXT'}) WHERE id = 1"
    ['', '/show/1', '/edit/1', '/delete/1', '/new'].each { |path| assert_predicate visit("/admin/pages#{path}").text, :valid_encoding? }
    assert_match(/\A..t.. raw line\z/, visit('/admin/pages/show/1').at_css('h1').text)
    assert_match(/\A..t.. raw\nline\z/, record['Title'].text)
  end
end

describe 'Deleting' do
  REFUSES = 'Must be deleted first'.freeze
  BLOCKS = 'Can prevent the delete'.freeze
  DELETES = 'Deleted too'.freeze
  UNLINKS = 'Kept, no longer linked'.freeze
  KEEPS = "Kept, but they'll point to a deleted record".freeze

  # What the page that asks says happens to the records that point at the ones to delete.
  def effects(page = shown)
    page.css('#admin-delete dl > div').to_h { |part| [part.element_children.last.text, part.css('dt').map(&:text)] }
  end

  def left(table)
    stored("SELECT id FROM #{table} ORDER BY id").flatten
  end

  def add_fifteen
    add :buyers, *(1..15).map { |i| { name: format('B%02d <b>é</b>', i) } }
    run_sql 'PRAGMA foreign_keys = OFF'
    add :sales, *[1, 1, 2, 3].map { |id| { buyer_id: id, stage: 'packed' } }
    add :letters, buyer_id: 1, title: 'L'
    add :visits, { buyer_id: 1 }, { buyer_id: 14 }
    add :claims, buyer_id: 2
  end

  it 'names the records first, and says what happens to those that point at them' do
    add_fifteen
    page = visit('/admin/buyers/delete/1')
    assert_equal ['Delete B01 <b>é</b>?', ['Buyers', 'B01 <b>é</b>'], []], [page.at_css('h1').text, page.css('.breadcrumb li').map { |item| item.text.strip }, page.css('#admin-delete ul').to_a]
    assert_equal({ DELETES => ['Letters: 1'], UNLINKS => ['Visits: 1'], KEEPS => ['Sales: 2'] }, effects)
    assert_empty effects(visit('/admin/buyers/delete/15'))

    query = (1..15).map { |id| "ids[]=#{id}" }.join('&')
    page = visit("/admin/buyers/delete?#{query}&ids[]=99&ids[]=1x&ids[]=1")
    assert_equal ['Delete 15 buyers?', (1..10).map { |i| format('B%02d <b>é</b>', i) } + ['and 5 more']], [page.at_css('h1').text, page.css('#admin-delete li').map(&:text)]
    claims = ON_SEQUEL ? { DELETES => ['Letters: 1', 'Claims: 1'] } : { REFUSES => ['Claims: 1'], DELETES => ['Letters: 1'] }
    assert_equal claims.merge(UNLINKS => ['Visits: 2'], KEEPS => ['Sales: 4']), effects
    %w[sales letters visits claims].each { |table| assert_equal 1, queries(table).size, table }
    assert_equal (1..15).map(&:to_s), fields(page.at_css('#admin-delete')).select { |name, _| name == 'ids[]' }.map(&:last)
    assert_equal ['Other records'], effects(visit('/admin/buyers/delete/1', 'editor'))[KEEPS], 'an account that may not open the sales'

    run_sql "INSERT INTO remarks (about_type, about_id) VALUES ('Buyer', 5), ('Sale', 5)" unless ON_SEQUEL
    run_sql 'UPDATE buyers SET manager_id = 5 WHERE id = 6'
    assert_equal ['Reports: 1', *('Remarks: 1' unless ON_SEQUEL)], effects(visit('/admin/buyers/delete/5'))[KEEPS]
    add :letters, { title: 'R', type: 'Reminder' }
    add :claims, buyer_id: 2
    assert_equal({ KEEPS => ['Claims: 2'] }, effects(visit('/admin/letters/delete/2')), 'what only this kind of letter has')
  end

  it 'needs a record, and asks for each only once' do
    add_fifteen
    nothing = 'Select at least one record first.'
    ['', '?ids[]=99', '?ids[]=x', '?ids[a]=x'].each do |query|
      browser.get("/admin/buyers/delete#{query}")
      assert_equal [nothing, '/admin/buyers'], [alert, browser.last_request.path], query
    end
    assert_equal 404, browser.get('/admin/buyers/delete/99').status
    assert_equal nothing, delete('buyers', [])
    assert_equal nothing, delete('buyers', %w[99])
    submit(visit('/admin/buyers/delete?ids[]=14&ids[]=15').at_css('#admin-delete'))
    assert_equal '2 buyers were deleted.', alert
    submit(visit('/admin/buyers/delete/13').at_css('#admin-delete'))
    assert_equal 'Buyer B13 <b>é</b> was deleted.', alert
    assert_equal 'Buyer B12 <b>é</b> was deleted.', delete('buyers', %w[12 99 12])
    assert_equal 11, left('buyers').size
  end

  it 'says what happens to the one record of a has_one, and to those of an association with conditions that names it' do
    add :holdings, { title: 'H1' }, { title: 'H2' }, { title: 'H3' }
    add :memos, { title: 'open', holding_id: 1 }, { title: 'done', holding_id: 1 }, { title: 'done', holding_id: 2 }
    add :leases, holding_id: 1
    add :badges, holding_id: 1
    assert_equal({ DELETES => ['Done memos: 1', 'Lease: 1'], UNLINKS => ['Badge: 1'] }, effects(visit('/admin/holdings/delete/1')))
    assert_equal ['Done memos: 2', 'Lease: 1'], effects(visit('/admin/holdings/delete?ids[]=1&ids[]=2&ids[]=3'))[DELETES]
    assert_equal ['Holding H1 was deleted.', [1, 3], [], [nil]], [delete('holdings/1'), left('memos'), left('leases'), stored('SELECT holding_id FROM badges').flatten]
  end

  it 'offers no button when it is certain that nothing would be deleted, and says what foreign keys do' do
    add :buyers, *(1..6).map { |i| { name: "B#{i}" } }
    add :claims, buyer_id: 1
    add :dues, { buyer_id: 2 }, { buyer_id: 3 }
    add :marks, { buyer_id: 3 }, { buyer_id: 4 }
    add :pins, buyer_id: 4
    offered, refused = [false, ['Cancel']], [true, ['Back']]
    seen = lambda do |query|
      page = visit("/admin/buyers/delete#{query}")
      [effects, page.text.include?("This can't be deleted yet."), page.css('#admin-delete a').map(&:text), page.css('#admin-delete button').size]
    end
    assert_equal ON_SEQUEL ? [{ DELETES => ['Claims: 1'] }, *offered, 1] : [{ REFUSES => ['Claims: 1'] }, *refused, 0], seen.call('/1')
    assert_equal [{ BLOCKS => ['Dues: 1'] }, *offered, 1], seen.call('/2'), 'the model may take away what a foreign key asks about'
    assert_equal [{ BLOCKS => ['Dues: 1'], DELETES => ['Marks: 1'] }, *offered, 1], seen.call('/3')
    assert_equal [{ DELETES => ['Marks: 1'], UNLINKS => ['Pins: 1'] }, *offered, 1], seen.call('/4')
    assert_equal ON_SEQUEL ? [{ DELETES => ['Claims: 1'] }, *offered, 1] : [{ REFUSES => ['Claims: 1'] }, *refused, 0], seen.call('?ids[]=1&ids[]=5'), 'one that is refused keeps the others'
    assert_equal ["Buyer B2 can't be deleted. Other records still use it.", 'Buyer B4 was deleted.'], [delete('buyers/2'), delete('buyers/4')]
    assert_equal [[1, 2, 3, 5, 6], [3], [nil]], [left('buyers'), stored('SELECT buyer_id FROM marks').flatten, stored('SELECT buyer_id FROM pins').flatten]
  end

  it 'deletes all of the chosen records or none, and says which one refused and why' do
    add :parcels, *%w[One Two Sent Four].map { |title| { title: title } }
    add :buyers, { name: 'Ada' }, { name: 'Bo' }
    add :claims, buyer_id: 2
    sent = "Parcel Sent can't be deleted. It is on its way"
    assert_equal ["Nothing was deleted. #{sent}", sent, [1, 2, 3, 4]], [delete('parcels', %w[1 3 4]), delete('parcels/3'), left('parcels')]
    refused = "Nothing was deleted. Buyer Bo can't be deleted. Other records still use it."
    assert_equal ON_SEQUEL ? ['2 buyers were deleted.', []] : [refused, [1, 2]], [delete('buyers', %w[1 2]), left('buyers')]
    # The transaction of the app goes on.
    (ON_SEQUEL ? DB : ActiveRecord::Base).transaction do
      add :parcels, title: 'Five'
      assert_equal "Nothing was deleted. #{sent}", delete('parcels', %w[1 3])
    end
    assert_equal [1, 2, 3, 4, 5], left('parcels')
    unless ON_SEQUEL
      add :letters, buyer_id: 1, title: 'Sent'
      assert_equal ["Buyer Ada can't be deleted.", [1, 2]], [delete('buyers/1'), left('buyers')], 'what goes too can refuse'
    end
    assert_equal ['2 parcels were deleted.', [2, 3, 5]], [delete('parcels', %w[1 4]), left('parcels')]
    run_sql 'UPDATE parcels SET parent_id = 2 WHERE id = 5'
    assert_equal ['2 parcels were deleted.', [3]], [delete('parcels', %w[2 5]), left('parcels')], 'the database deletes 5 with 2'
  end

  it "never deletes the person's own account" do
    refused = "You can't delete your own account."
    question = visit('/admin/accounts/delete?ids[]=1&ids[]=2').at_css('#admin-delete')
    assert_equal [refused, 'Delete Editor?', '/admin/accounts/destroy/2'], [question.at_css('.alert').text, question.at_css('h1').text, question['action']]
    browser.get('/admin/accounts/delete/1')
    assert_equal refused, alert
    assert_equal [refused, refused, ShopHelpers::ROLES.size], [delete('accounts/1'), delete('accounts', %w[2 1]), left('accounts').size]
    assert_equal 'Account Editor was deleted.', delete('accounts', %w[2])
    own, other = %w[1 3].map { |id| %w[show edit].map { |page| visit("/admin/accounts/#{page}/#{id}").css('[data-delete-dialog]').size } }
    assert_equal [[0, 0], [1, 1]], [own, other], 'no button that would only refuse'
  end
end
