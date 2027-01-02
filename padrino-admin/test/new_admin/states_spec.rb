require_relative 'helper'

# The state of a record is the enum that its page names as `detail`. Jobs have one of three, and a size of seven.
describe 'The states of a list' do
  # What the links above the list say, with the address of each and whether it is the current one.
  def states(page = shown)
    page.css('nav.admin-states a').map { |link| [link.text.squeeze(' ').strip, address(link['href']).sub('/admin/jobs', ''), link['aria-current']].compact }
  end

  def chips(page = shown)
    page.css('.admin-chips .btn').map { |chip| [chip.text.strip, address(chip['href']).sub('/admin/jobs', ''), ('phones' if chip['class'].include?('d-sm-none'))].compact }
  end

  def add_jobs
    [0, 0, 1, 9, nil].each_with_index { |state, index| add :jobs, title: "J#{index}", state: state, rush: index.odd?, size: 'xs' }
  end

  def with_page(options, name = 'jobs')
    page = SampleProject::Admin.admin_pages[name]
    SampleProject::Admin.admin_pages[name] = page.merge(options)
    yield
  ensure
    SampleProject::Admin.admin_pages[name] = page
  end

  # What the first page has of a model.
  def standing(name, page = shown)
    page.xpath("//*[contains(@class, 'admin-standing')][..//a[text()='#{name}']]").css('a').map { |link| [link.text, address(link['href'])] }
  end

  it 'has a link for each, also for one without records, and counts them' do
    add_jobs
    page = visit('/admin/jobs')
    assert_equal 'State', page.at_css('nav.admin-states')['aria-label']
    # The database has a value that the model has no name for, which is only in "All".
    assert_equal [['All 5', '', 'true'], ['Queued 2', '?filter[state]=queued'], ['Running 1', '?filter[state]=running'], ['Done 0', '?filter[state]=done'],
                  ['Not set 1', '?filter[state]=__null__']], states
    assert_empty chips
    run_sql 'DELETE FROM jobs WHERE state IS NULL'
    assert_equal ['All 4', 'Queued 2', 'Running 1', 'Done 0'], states(visit('/admin/jobs')).map(&:first)
    assert_equal ['Not set 0', '?filter[state]=__null__', 'true'], states(visit('/admin/jobs?filter[state]=__null__')).last
    run_sql 'DELETE FROM jobs'
    assert_empty states(visit('/admin/jobs')), 'an empty list says so instead'
  end

  it 'counts what the search and the other filters leave, and keeps them and the order in the links' do
    add_jobs
    add :jobs, title: 'Other', state: 0, rush: false
    page = visit('/admin/jobs?filter[state]=queued&filter[rush]=false&q=J&sort=-title&page=3')
    assert_equal %w[J0], names(page)
    assert_equal [['All 3', '?sort=-title&q=J&filter[rush]=false'], ['Queued 1', '?sort=-title&q=J&filter[rush]=false&filter[state]=queued', 'true'],
                  ['Running 1', '?sort=-title&q=J&filter[rush]=false&filter[state]=running'], ['Done 0', '?sort=-title&q=J&filter[rush]=false&filter[state]=done'],
                  ['Not set 1', '?sort=-title&q=J&filter[rush]=false&filter[state]=__null__']], states
    assert_equal [["\u201CJ\u201D", '?sort=-title&filter[rush]=false&filter[state]=queued'], ['Rush: No', '?sort=-title&q=J&filter[state]=queued'],
                  ['State: Queued', '?sort=-title&q=J&filter[rush]=false'], ['Title, Z to A', '?q=J&filter[rush]=false&filter[state]=queued', 'phones']], chips
    assert_equal '1 of 6 jobs:', page.at_css('.admin-chips > span').text
    # The menu has no state, and applying another filter keeps the one of the links.
    assert_equal [0, 'queued'], [page.css('select[name="filter[state]"]').size, page.at_css('.admin-tools input[name="filter[state]"]')['value']]
    clear = page.css('.admin-filters .admin-panel a, .admin-chips > a:last-child').map { |link| address(link['href']).sub('/admin/jobs', '') }
    assert_equal ['?q=J&filter[state]=queued', ''], clear, 'the menu clears what it has, the line everything'
    assert_empty visit('/admin/jobs').css('.admin-tools input[name="filter[state]"]')
  end

  it 'counts the filters in use on the button, without the state that a link shows' do
    add_jobs
    counts = { 'filter[state]=queued' => nil, 'filter[state]=queued&filter[rush]=false' => '(1)', 'filter[state]=queued&filter[rush]=false&q=J' => '(1)',
               'filter[state]=gone' => nil, 'filter[rush]=false&q=J' => '(1)' }
    assert_equal(counts, counts.to_h { |query, _| [query, visit("/admin/jobs?#{query}").at_css('.admin-filters summary').text[/\(\d+\)/]] })
  end

  it 'says everything that narrows the list in a line, but not the state alone, and has one for phones for the order alone' do
    add_jobs
    assert_nil visit('/admin/jobs?filter[state]=queued').at_css('.admin-chips')
    assert_equal %w[J1 J0], names
    line = visit('/admin/jobs?filter[state]=queued&sort=title').at_css('.admin-chips')
    assert_equal [true, ['Title, A to Z']], [line['class'].split.include?('d-sm-none'), line.element_children.map { |part| part.text.strip }]
    assert_equal [['State: gone', '']], chips(visit('/admin/jobs?filter[state]=gone')), 'no link is the current one'
    assert_empty names
    assert_equal ['All 5', 'Queued 2'], states.first(2).map(&:first)
    assert_equal [["\u201Czzz\u201D", '']], chips(visit('/admin/jobs?q=zzz'))
    assert_equal [["\u201CJ\u201D", '?filter[state]=queued'], ['State: Queued', '?q=J']], chips(visit('/admin/jobs?q=J&filter[state]=queued'))
    assert_equal [["\u201Czzz\u201D", '?filter[state]=queued'], ['State: Queued', '?q=zzz']], chips(visit('/admin/jobs?q=zzz&filter[state]=queued'))
    assert_equal [['Rush: Yes', '?filter[state]=gone'], ['State: gone', '?filter[rush]=true']], chips(visit('/admin/jobs?filter[state]=gone&filter[rush]=true'))
    assert_empty chips(visit('/admin/jobs?filter[state]=done&sort=title'))
    assert_equal ['All 0', 'Queued 0'], states(visit('/admin/jobs?filter[state]=queued&filter[rush]=x')).first(2).map(&:first)
  end

  it 'takes no query more than the list without them, and no count for one' do
    add_jobs
    visit '/admin/jobs?filter[state]=queued&page=2'
    assert_equal [1, 2], [queries('jobs').grep(/GROUP BY/).size, queries('jobs').grep_v(/GROUP BY/).size], 'a page past the last one reads the last one too'
    assert_empty queries('jobs').grep_v(/GROUP BY/).grep(/COUNT\(/i)
    add :jobs, *Array.new(26) { |index| { title: "K#{index}", state: 0 } }
    assert_equal 3, names(visit('/admin/jobs?filter[state]=queued&page=2')).size
    assert_equal ['All 31', ''], states.first, 'from the first page on'
    Padrino::Admin::Records.of(Job.order(:title)).count_by('state')
    assert_empty queries('jobs').grep(/GROUP BY/).grep(/ORDER/), 'the database would sort the whole table first'
    run_sql 'DELETE FROM jobs'
    visit '/admin/', 'mover'
    assert_equal 1, queries('jobs').size, 'an empty table has nothing to count'
  end

  it 'has the list without them when the database does not count them' do
    add_jobs
    Padrino::Admin::ModelInfo.any_instance.stubs(:enum_name).raises(ArgumentError, "no \xFF".b)
    logged = []
    Padrino.logger.stubs(:error).with { |line| logged << line }
    assert_equal %w[J1 J0], names(visit('/admin/jobs?filter[state]=queued'))
    assert_equal [[], [['State: Queued', '']], ['queued']], [states, chips, options(shown, 'filter[state]').select(&:last).map { |option| option[1] }]
    assert_equal ["Counting by state failed: no \uFFFD"], logged
    assert_includes visit('/admin/').at_css('.admin-main').text, 'Jobs'
    assert_empty shown.css('.admin-standing')
  end

  it 'has none for an enum with more than six values, for another column, or for one that no filter has' do
    add_jobs
    with_page({ detail: :size }) { assert_empty states(visit('/admin/jobs')) }
    with_page({ detail: :made_on }) { assert_empty states(visit('/admin/jobs')) }
    with_page({ detail: nil }) { assert_empty states(visit('/admin/jobs')) }
    Padrino::Admin::List.any_instance.stubs(:filters).returns([])
    assert_equal %w[J4 J3 J2 J1 J0], names(visit('/admin/jobs'))
  end

  # A database without an index on the state would read all of a large table for the numbers.
  it 'has no numbers past where counting stops' do
    add_jobs
    add :jobs, *Array.new(26) { |index| { title: "K#{index}", state: 0 } }
    with_constant(Padrino::Admin::Records, :COUNT_CAP, 29) do
      assert_equal({ all: 30 }, Padrino::Admin::Records.of(Job).count_by('state'), 'there are 31')
      assert_equal [['All 29+', '', 'true'], ['Queued', '?filter[state]=queued'], ['Running', '?filter[state]=running'], ['Done', '?filter[state]=done'],
                    ['Not set', '?filter[state]=__null__']], states(visit('/admin/jobs'))
      assert_equal ["1\u201325 of 29+", ['29+']], [shown.at_css('.card-footer > span').text, shown.css('nav.admin-states span').map(&:text)]
      assert_equal 3, names(visit('/admin/jobs?filter[state]=queued&page=2')).size
      assert_equal ["26\u201328 of 28", ['Queued', '?filter[state]=queued', 'true']], [shown.at_css('.card-footer > span').text, states[1]]
      assert_equal ['All 5', 'Queued 2', 'Running 1', 'Done 0', 'Not set 1'], states(visit('/admin/jobs?q=J')).map(&:first), 'of those that the search leaves'
      expected = [['Queued', '/admin/jobs?filter[state]=queued'], ['Running', '/admin/jobs?filter[state]=running'], ['Done', '/admin/jobs?filter[state]=done'],
                  ['Not set', '/admin/jobs?filter[state]=__null__']]
      assert_equal [expected, '29+'], [standing('Jobs', visit('/admin/')), shown.at_xpath("//h2[a[text()='Jobs'][@href='/admin/jobs']]/following-sibling::span").text]
      add :sales, *Array.new(30) { { stage: 'packed' } }
      with_page({ detail: :stage }, 'sales') do
        assert_equal ['In transit', 'Packed'], visit('/admin/sales').css('nav.admin-states a').map { |link| link.text.strip }.drop(1).sort, 'a column that always has a value'
        assert_equal ['In transit', 'Packed'], standing('Sales', visit('/admin/')).map(&:first).sort
      end
    end
  end

  it 'counts enums that hold a yes or no, or a text' do
    add :texts, { title: 'A', answer: true, mood: 'warm' }, { title: 'B', answer: false, mood: 'cold' }, { title: 'C', answer: true, mood: 'cold' }
    counted = %i[answer mood].to_h do |detail|
      [detail, with_page({ detail: detail }, 'texts') { visit('/admin/texts').css('nav.admin-states a').map { |link| link.text.squeeze(' ').strip } }]
    end
    assert_equal({ answer: ['All 3', 'Negative 1', 'Positive 2'], mood: ['All 3', 'Cold 2', 'Warm 1'] }, counted.transform_values(&:sort))
    assert_equal %w[A], names(visit('/admin/texts?filter[mood]=warm'))
  end

  it 'has those of each page on the first page, each a link to its list' do
    add_jobs
    expected = [['2 Queued', '/admin/jobs?filter[state]=queued'], ['1 Running', '/admin/jobs?filter[state]=running'], ['1 Not set', '/admin/jobs?filter[state]=__null__']]
    page = visit('/admin/')
    assert_equal expected, standing('Jobs', page)
    # Before everything else, and no longer among the other totals.
    assert_equal ['Jobs', 'Recently added', 'Totals'], page.css('main h2').map(&:text)
    assert_equal 1, page.xpath("//main//a[text()='Jobs']").size
    assert_equal 1, queries('jobs').grep(/count\(/i).size
    run_sql 'DELETE FROM jobs'
    assert_empty standing('Jobs', visit('/admin/'))
    # Someone who sees no model with a time gets a card for each page.
    add_jobs
    assert_equal expected, standing('Jobs', visit('/admin/', 'mover'))
  end
end
