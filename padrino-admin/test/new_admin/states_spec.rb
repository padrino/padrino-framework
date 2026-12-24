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

  def with_page(options)
    page = ADMIN.admin_pages['Job']
    ADMIN.admin_pages['Job'] = page.merge(options)
    yield
  ensure
    ADMIN.admin_pages['Job'] = page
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
                  ['Title, Z to A', '?q=J&filter[rush]=false&filter[state]=queued', 'phones']], chips
    assert_equal '1 of 6 jobs:', page.at_css('.admin-chips > span').text
    # The menu has the state too, so that applying another filter keeps it.
    assert_equal([['Queued', 'queued', true]], options(page, 'filter[state]').select(&:last))
  end

  it 'has no line of filters for the state alone, and one for phones for the order alone' do
    add_jobs
    assert_nil visit('/admin/jobs?filter[state]=queued').at_css('.admin-chips')
    assert_equal %w[J1 J0], names
    line = visit('/admin/jobs?filter[state]=queued&sort=title').at_css('.admin-chips')
    assert_equal [true, ['Title, A to Z']], [line['class'].split.include?('d-sm-none'), line.element_children.map { |part| part.text.strip }]
    assert_equal [['State: gone', '']], chips(visit('/admin/jobs?filter[state]=gone')), 'no link is the current one'
    assert_empty names
    assert_equal ['All 5', 'Queued 2'], states.first(2).map(&:first)
    assert_nil visit('/admin/jobs?q=zzz').at_css('.admin-chips'), 'the empty list says it'
    assert_equal [["\u201Czzz\u201D", '?filter[rush]=true'], ['Rush: Yes', '?q=zzz']], chips(visit('/admin/jobs?q=zzz&filter[rush]=true'))
    assert_empty chips(visit('/admin/jobs?filter[state]=done&sort=title'))
    assert_equal ['All 0', 'Queued 0'], states(visit('/admin/jobs?filter[state]=queued&filter[rush]=x')).first(2).map(&:first)
  end

  it 'takes no query more than the list without them, and no count for one' do
    add_jobs
    visit '/admin/jobs?filter[state]=queued&page=2'
    assert_equal [1, 2], [queries('jobs').grep(/GROUP BY/).size, queries('jobs').grep_v(/GROUP BY/).size], 'a page past the last one reads the last one too'
    assert_empty queries('jobs').grep(/LIMIT \(?10001/)
    add :jobs, *Array.new(26) { |index| { title: "K#{index}", state: 0 } }
    assert_equal 3, names(visit('/admin/jobs?filter[state]=queued&page=2')).size
    assert_equal ['All 31', ''], states.first, 'from the first page on'
    Padrino::Admin::Records.of(Job.order(:title)).count_by('state')
    assert_empty queries('jobs').grep(/GROUP BY.*ORDER/), 'PostgreSQL refuses an order by another column than the one that is grouped'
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
    assert_equal [[], [['State: Queued', '']]], [states, chips]
    assert_equal ["Counting by state failed: no \uFFFD"], logged
    assert_includes visit('/admin/').at_css('.admin-main').text, 'Jobs'
    assert_empty shown.css('.admin-standing')
  end

  it 'has none for an enum with more than six values, for another column, or for one that no filter has' do
    add_jobs
    with_page(detail: :size) { assert_empty states(visit('/admin/jobs')) }
    with_page(detail: :made_on) { assert_empty states(visit('/admin/jobs')) }
    with_page(detail: nil) { assert_empty states(visit('/admin/jobs')) }
    Padrino::Admin::List.any_instance.stubs(:filters).returns([])
    assert_equal %w[J4 J3 J2 J1 J0], names(visit('/admin/jobs'))
  end

  it 'says where counting stopped' do
    add_jobs
    with_constant(Padrino::Admin::Records, :COUNT_CAP, 1) { assert_equal ['All 1+', 'Queued 1+', 'Running 1', 'Done 0', 'Not set 1'], states(visit('/admin/jobs')).map(&:first) }
  end

  it 'counts enums that hold a yes or no, or a text' do
    add :texts, { title: 'A', answer: true, mood: 'warm' }, { title: 'B', answer: false, mood: 'cold' }, { title: 'C', answer: true, mood: 'cold' }
    page = ADMIN.admin_pages['Text']
    counted = %i[answer mood].to_h do |detail|
      ADMIN.admin_pages['Text'] = page.merge(detail: detail)
      [detail, visit('/admin/texts').css('nav.admin-states a').map { |link| link.text.squeeze(' ').strip }]
    end
    assert_equal({ answer: ['All 3', 'Negative 1', 'Positive 2'], mood: ['All 3', 'Cold 2', 'Warm 1'] }, counted.transform_values(&:sort))
    assert_equal %w[A], names(visit('/admin/texts?filter[mood]=warm'))
  ensure
    ADMIN.admin_pages['Text'] = page
  end

  it 'has those of each page on the first page, each a link to its list' do
    add_jobs
    standing = ->(page) { page.xpath("//*[contains(@class, 'admin-standing')][..//a[text()='Jobs']]").css('a').map { |link| [link.text, address(link['href'])] } }
    expected = [['2 Queued', '/admin/jobs?filter[state]=queued'], ['1 Running', '/admin/jobs?filter[state]=running'], ['1 Not set', '/admin/jobs?filter[state]=__null__']]
    page = visit('/admin/')
    assert_equal expected, standing.call(page)
    assert_equal 'Totals', page.xpath("//h2[..//a[text()='Jobs']]").text
    assert_equal 1, queries('jobs').grep(/count\(/i).size
    run_sql 'DELETE FROM jobs'
    assert_empty standing.call(visit('/admin/'))
    # Someone who sees no model with a time gets a card for each page.
    add_jobs
    assert_equal expected, standing.call(visit('/admin/', 'mover'))
  end
end
