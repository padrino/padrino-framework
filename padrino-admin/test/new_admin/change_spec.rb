require_relative 'helper'

describe 'Change selected' do
  def menu(page)
    page.css('.admin-change .admin-panel').flat_map do |panel|
      panel.css('.dropdown-header').map do |head|
        group = head.next_element
        [head.text, group.css('button').map(&:text), group.css('option').map(&:text)]
      end
    end
  end

  # Selects the rows of +ids+ in a list and presses the button for +value+ of +column+, as a browser does.
  def change(column, value, ids, path = '/admin/jobs', role = 'admin')
    page = visit(path, role)
    button = page.css('.admin-change button').find { |found| address(found['formaction']).match?(/[?&]column=#{column}(&value=#{value}|$)/) }
    picked = page.css("select[name='change[#{column}]']").map { |select| [select['name'], value] }
    boxes = page.css('tbody input[name="ids[]"]').select { |box| ids.include?(box['value'].to_i) }.map { |box| [box['name'], box['value']] }
    SQL.clear
    browser(role).post(button['formaction'], URI.encode_www_form(fields(page.at_css('form#bulk')) + boxes + picked + [[button['name'], button['value']]]))
  end

  # Sends what no page offers, with the token.
  def send_change(params, role = 'admin', page = 'jobs')
    token = visit('/admin/profile', role).at_css('[name=authenticity_token]')['value']
    SQL.clear
    browser(role).post("/admin/#{page}/change_many", { 'authenticity_token' => token }.merge(params))
  end

  # The messages after a change, each as its lines.
  def messages(role = 'admin')
    browser(role).follow_redirect!
    shown(role).css('main > .alert').to_h do |message|
      lines = message.css('> div')
      [message['class'][/alert-(success|danger)/, 1], (lines.any? ? lines : [message]).map { |line| line.text.strip }]
    end
  end

  def ticked(role = 'admin')
    shown(role).css('tbody input[checked]').map { |box| box['value'].to_i }
  end

  def column(name, table = 'jobs')
    stored("SELECT #{name} FROM #{table} ORDER BY id").flatten
  end

  it 'offers the enum and yes/no fields of the form that can be written, with a menu for many values' do
    add :jobs, title: 'A', state: 0
    page = visit('/admin/jobs')
    fields = menu(page).each { |field| field[2].sort! }
    assert_equal [['Rush', %w[Yes No], []], ['State', %w[Queued Running Done], []], ['Size', %w[Save], %w[Huge L M S Select Xl Xs Xxl]]], fields
    page.css('.admin-change [role=group]').each { |group| assert_equal 'dropdown-header', page.at_css("##{group['aria-labelledby']}")['class'] }
    assert_equal page.at_css('.admin-change select')['id'], page.at_css('.admin-change label')['for']
    assert_empty page.css('input[form=bulk][type=hidden], form#bulk [name=authenticity_token]'), 'the token would end up in the address of the question before deleting'
    assert_equal ['post'], page.css('.admin-change button').map { |button| button['formmethod'] }.uniq
    # Enter on a check box presses the first button of the form.
    first = page.css('button[form=bulk]').first
    assert_equal ['dialog', nil, nil], [first['formmethod'], first['formaction'], first['name']]
    assert_equal(%w[Title Buyer State Rush Signed Size] + ['Made on'], page.css('thead th').map { |head| head.text.strip })
  end

  it 'offers nothing on the accounts, on a list without rows or such fields, and on a page made without it' do
    ['/admin/accounts', '/admin/jobs', '/admin/buyers?q=nobody'].each { |path| assert_empty visit(path).css('.admin-change'), path }
    add :diaries, title: 'A'
    add :titles, name: 'A'
    assert_empty visit('/admin/titles').css('.admin-change, button[formmethod]')
    add :jobs, title: 'A', state: 0
    page = SampleProject::Admin.admin_pages['jobs']
    begin
      SampleProject::Admin.admin_pages['jobs'] = page.merge(change: [])
      assert_equal [0, 1, 2], [visit('/admin/jobs').css('.admin-change').size, shown.css('[data-bulk]').size, shown.css('thead, tbody').size]
      send_change('column' => 'state', 'value' => 'done', 'ids' => ['1'])
      assert_equal({ 'danger' => ['Nothing was changed.'] }, messages)
      # Named by hand, columns that a menu can't have.
      SampleProject::Admin.admin_pages['jobs'] = page.merge(change: %w[title signed gone rush])
      assert_equal %w[Rush], menu(visit('/admin/jobs')).map(&:first)
    ensure
      SampleProject::Admin.admin_pages['jobs'] = page
    end
    with_constant(Padrino::Admin::Helpers::ChangeHelpers, :CHANGE_LIMIT, 0) { assert_empty visit('/admin/jobs').css('.admin-change') }
  end

  it 'changes the selected records and comes back to the same list' do
    3.times { |index| add :jobs, title: "J#{index}", state: 0, rush: false, size: 's' }
    path = '/admin/jobs?sort=title&q=J&filter[state]=queued'
    assert_equal path, address(change(:state, 'done', [1, 3], path)['Location'])
    assert_equal({ 'success' => ['2 jobs were changed. State: Done'] }, messages)
    assert_equal [[2, 0, 2], %w[J1], []], [column('state'), names, ticked]
    change(:rush, 'true', [2])
    assert_equal({ 'success' => ['1 job was changed. Rush: Yes'] }, messages)
    assert_equal([false, true, false], column('rush').map { |value| [1, true, 't'].include?(value) })
    change(:size, 'huge', [1, 2])
    assert_equal({ 'success' => ['2 jobs were changed. Size: Huge'] }, messages)
    assert_equal %w[huge huge s], column('size')
  end

  it 'names each record that was not changed, with the reason, and changes the others' do
    titles = ['Fine', 'Done before', '', 'Raises', 'Stops', 'Saved elsewhere', 'Goes', 'Deletes', 'Last']
    titles.each { |title| add :jobs, title: title, state: title == 'Done before' ? 2 : 0, rush: false }
    logged = []
    Padrino.logger.stubs(:error).with { |line| logged << line }
    with_constant(Padrino::Admin::Helpers::ChangeHelpers, :NAMED_REFUSALS, 9) { change(:state, 'running', [*1..9]) }
    found = messages
    assert_equal ['3 jobs were changed. State: Running'], found['success']
    assert_equal ["#7 wasn't changed. This job doesn't exist", "Saved elsewhere wasn't changed. Something went wrong", "Stops wasn't changed. Something went wrong",
                  "Raises wasn't changed. Something went wrong", "#3 wasn't changed. Title can't be blank", "Done before wasn't changed. State can't change once it is done",
                  'The error is in the log. Go back and try again; if it happens twice, tell whoever runs this site.'], found['danger']
    assert_equal [2, 3, 4, 5, 6], ticked.sort
    links = shown.css('.alert-danger a').map { |link| [link.text, link['href']] }
    assert_equal [['Saved elsewhere', '#row-6'], ['Stops', '#row-5'], ['Raises', '#row-4'], ['#3', '#row-3'], ['Done before', '#row-2']], links
    assert_equal [1, 2, 0, 0, 0, 0, 1, 1], column('state')
    assert_equal ['Job 4', 'Job 5', 'Job 6'], logged.map { |line| line[/\AJob \d+/] }.sort
    assert_includes logged.join("\n"), "Job 5 couldn't be changed: RuntimeError: its model stopped the save without a message"
    refute_includes browser.last_response.body, 'secret details'
    assert_empty visit('/admin/jobs').css('main > .alert, tbody input[checked]'), 'they are there once'
    assert_match(/\AError: /, change(:state, 'running', [2]).then { browser.follow_redirect! && shown.at_css('title').text })
    refute shown.at_css('.alert-success')
  end

  it 'names five, and keeps what it says small enough for a cookie' do
    12.times { |index| add :jobs, title: "J#{index}", state: 2 }
    change(:state, 'running', [*1..12])
    assert_equal ["J11 wasn't changed. State can't change once it is done", 'and 7 more', nil], messages['danger'].values_at(0, 5, 6)
    assert_equal [*1..12], ticked.sort
    run_sql "UPDATE jobs SET title = '#{"\u{1F469}" * 200}'"
    change(:state, 'running', [*1..12])
    assert_operator Marshal.dump(browser.last_request.session[:_flash]).bytesize, :<, 2600
    lines = messages['danger']
    assert_match(/\A\u{1F469}+.* wasn't changed/, lines.first)
    assert_equal "and #{13 - lines.size} more", lines.last
    with_constant(Padrino::Admin::Helpers::ChangeHelpers, :FLASH_BYTES, 10) { change(:state, 'running', [*1..12]) }
    assert_equal [2, []], [messages['danger'].size, ticked]
  end

  it 'changes nothing when it is asked for something the menu does not have' do
    2.times { |index| add :jobs, title: "J#{index}", state: 0, signed: false }
    good = { 'column' => 'state', 'value' => 'done', 'ids' => %w[1 2] }
    [{ 'column' => 'title' }, { 'column' => 'signed', 'value' => 'true' }, { 'column' => 'lock_version', 'value' => '5' }, { 'column' => ['state'] },
     { 'value' => 'gone' }, { 'value' => '2' }, { 'value' => '' }, { 'value' => nil, 'change' => { 'state' => '__null__' } }, { 'value' => nil, 'change' => ['done'] },
     { 'value' => { 'a' => 'done' } },
     { 'ids' => nil }, { 'ids' => { '0' => { 'a' => '1' } } },
     { 'ids' => ('1'..'201').to_a }].each do |other|
      answer = send_change(good.merge(other).compact)
      assert_equal [true, []], [answer.redirect?, SQL.grep(/UPDATE|FROM ["`]jobs/)], other
      assert_equal({ 'danger' => ['Nothing was changed.'] }, messages, other)
    end
    assert_equal 403, browser.post('/admin/jobs/change_many', good).status
    assert_equal [0, 0], column('state')
    assert_equal 404, send_change({ 'column' => 'role', 'value' => 'admin', 'ids' => ['2'] }, 'admin', 'accounts').status
    # Also when a page of the accounts is changed to say it can.
    page = SampleProject::Admin.admin_pages['accounts']
    SampleProject::Admin.admin_pages['accounts'] = page.merge(change: [:role])
    Padrino::Admin::ModelInfo.any_instance.stubs(:kind).returns(:boolean)
    app = SampleProject::Admin.new!
    app.instance_variable_set(:@request, browser.last_request)
    assert_equal({ error: 'Nothing was changed.' }, app.admin_change(Account, column: 'role', value: 'true', ids: ['2']))
    Padrino::Admin::ModelInfo.any_instance.unstub(:kind)
    send_change(good.merge('ids' => ['1', '1', "2\0", 'x', "\xFF"]))
    assert_equal [['1 job was changed. State: Done'], "This job doesn't exist"], [messages['success'], shown.css('.alert-danger > div').map { |line| line.text[/changed\. (.*)/, 1] }.uniq.join]
  ensure
    SampleProject::Admin.admin_pages['accounts'] = page if page
  end

  it 'has a link beside each box, in the header too, to the first thing that can be done with the ticked ones' do
    2.times { |index| add :jobs, title: "J#{index}", state: 0 }
    page = visit('/admin/jobs')
    assert_equal([1] * 3, page.css('.admin-check').map { |cell| cell.css('> label > input[type=checkbox][aria-label]').size }, 'a tap beside the box ticks it too')
    jumps = -> { shown.css('.admin-check > label + a').map { |link| [link.text, link['href']] } }
    assert_equal [['Change selected', '#change-selected']] * 3, jumps.call
    assert_equal 'summary', page.at_css('.admin-bulk #change-selected').name
    add :claims, title: 'C'
    page = visit('/admin/claims')
    assert_equal [['Delete selected', '#delete-selected']] * 2, jumps.call, 'nothing to change'
    assert_equal 'button', page.at_css('.admin-bulk #delete-selected').name
  end

  it 'changes only the records that the account may edit, and shows no check boxes to someone who can do nothing with them' do
    3.times { |index| add :jobs, title: "J#{index}", state: 0 }
    page = visit('/admin/jobs', 'reader')
    assert_equal [3, 0, 0], [names(page).size, page.css('.admin-check').size, page.css('button[form=bulk]').size]
    assert_equal 'Title', page.at_css('thead tr').element_children.first.text.strip
    assert_equal 403, send_change({ 'column' => 'state', 'value' => 'done', 'ids' => ['1'] }, 'reader').status

    # This one may change the first two, as it can't see the form of the third, and delete none.
    run_sql "UPDATE jobs SET title = 'Other' WHERE id = 3"
    page = visit('/admin/jobs', 'mover')
    assert_equal [1, 0, 4], [page.css('.admin-change').size, page.css('[data-bulk]').size, page.css('.admin-check').size]
    assert_empty visit('/admin/jobs?q=Other', 'mover').css('.admin-change, .admin-check')
    send_change({ 'column' => 'state', 'value' => 'done', 'ids' => %w[1 2 3] }, 'mover')
    assert_equal({ 'success' => ['2 jobs were changed. State: Done'], 'danger' => ["#3 wasn't changed. Your account can't open this page"] }, messages('mover'))
    assert_equal [2, 2, 0], column('state')
  end
end
