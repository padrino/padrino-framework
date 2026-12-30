require_relative 'helper'
require 'fileutils'
require 'io/wait'
require 'json'
require 'nokogiri'
require 'tempfile'
require 'tmpdir'
require 'uri'

# fixtures/legacy_admin_0_19 is an admin as Padrino 0.19's generators wrote it. Projects keep such
# admins when they upgrade, so it must keep booting and working on the current gems, and the current
# admin_page generator must still add pages to it.
describe 'LegacyAdmin' do
  def fixture_path
    File.expand_path('fixtures/legacy_admin_0_19', __dir__)
  end

  before do
    skip 'the sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'
    @root = Dir.mktmpdir('padrino-legacy-admin')
    FileUtils.cp_r("#{fixture_path}/.", @root)
  end

  after do
    stop_project
    FileUtils.rm_rf(@root) if @root
  end

  # Boots a copy of the project in a separate process (legacy_admin_runner.rb), so its apps, models
  # and database connection stay out of this one. It answers on its file descriptor 3, so nothing the
  # project prints can be taken for an answer; its own output goes to the log.
  def boot_project
    stop_project
    @log = Tempfile.new('padrino-legacy-admin')
    env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../Gemfile', __dir__) }
    runner = File.expand_path('legacy_admin_runner.rb', __dir__)
    commands_in, @commands = IO.pipe
    @answers, answers_out = IO.pipe
    @answers.set_encoding(Encoding::UTF_8)
    @project = Process.spawn(env, RbConfig.ruby, '-rbundler/setup', runner,
                             chdir: @root, in: commands_in, out: @log.path, err: %i[child out], 3 => answers_out)
    commands_in.close
    answers_out.close
  end

  def stop_project
    return unless @project

    @commands.close
    unless wait_for_project(30)
      Process.kill('KILL', @project)
      Process.wait(@project)
    end
    @answers.close
    @log.close!
    @project = nil
  end

  def wait_for_project(seconds)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    loop do
      return true if Process.wait(@project, Process::WNOHANG)
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.05
    end
  end

  def command(payload)
    @commands.puts(JSON.generate(payload))
    @commands.flush
    line = @answers.gets if @answers.wait_readable(120)
    flunk "The project stopped, or didn't answer within 120 seconds:\n#{File.read(@log.path)}" unless line
    answer = begin
      JSON.parse(line)
    rescue JSON::ParserError
      flunk "The project answered #{line.inspect}:\n#{File.read(@log.path)}"
    end
    flunk "The project raised #{answer['error']}" if answer['error']
    answer
  end

  # Runs +code+ in the project's process and returns its value.
  def in_project(code)
    command('do' => 'ruby', 'code' => code)['value']
  end

  def visit(method, path, params = {})
    @page = command('do' => 'request', 'method' => method.to_s.upcase, 'path' => path, 'params' => params)
  end

  def html
    Nokogiri::HTML(@page['body'])
  end

  def page_text
    html.text.split.join(' ')
  end

  # Submits the form on the last page whose action matches +action+, as a browser would: with its
  # hidden fields (the method override among them) and +fields+, each of which the form must have.
  def submit(action, fields = {})
    form = html.css('form').find { |node| node['action'].to_s.match?(action) }
    flunk "No form posting to #{action.inspect} on the page:\n#{@page['body']}" unless form
    fields.each_key { |name| assert form.at_css("[name='#{name}']"), "No #{name} field in the form posting to #{action.inspect}" }
    hidden = form.css('input[type=hidden]').map { |input| [input['name'], input['value'].to_s] }.to_h
    visit(form['method'] || 'get', form['action'], hidden.merge(fields))
  end

  # What the last response was, for failure messages.
  def page_summary
    "#{@page['status']} #{@page['location']} #{@page['raised']}\n#{html.at_css('title')&.text}"
  end

  def assert_status(status)
    assert_equal status, @page['status'], page_summary
  end

  def assert_redirected_to(path)
    assert_includes [302, 303], @page['status'], page_summary
    assert_equal path, URI(@page['location']).path
  end

  def assert_in_menu(path, label)
    assert(html.css('a').any? { |link| link['href'] == path && link.text.strip == label }, "#{label} (#{path}) is not in the menu")
  end

  def follow_redirect
    visit(:get, URI(@page['location']).request_uri)
  end

  # Runs `padrino g *args` in a freshly booted copy of the project, as the command does after its boot.
  def padrino_g(*args)
    boot_project
    in_project(<<~RUBY)
      require 'padrino-gen/generators/cli'
      ARGV.replace(#{args.inspect})
      Padrino::Generators::Cli.start(ARGV)
      true
    RUBY
  end

  def seed_account
    in_project(<<~RUBY)
      Account.create(name: 'Ada', surname: 'Lovelace', email: 'ada@example.com', role: 'admin',
                     password: 'analytical', password_confirmation: 'analytical').id
    RUBY
  end

  def log_in(password = 'analytical')
    visit(:get, '/admin/sessions/new')
    submit(%r{/sessions/create\z}, 'email' => 'ada@example.com', 'password' => password)
  end

  it 'should sign in, manage records and sign out with the generated admin' do
    boot_project
    seed_account

    visit(:get, '/admin/posts')
    assert_redirected_to '/admin/sessions/new'

    visit(:get, '/admin/sessions/new')
    assert_status 200
    assert html.at_css('input[name=email]')
    assert html.at_css('input[name=password]')

    log_in('wrong password')
    assert_status 200
    assert_includes page_text, 'Email or password wrong.'
    visit(:get, '/admin/')
    assert_redirected_to '/admin/sessions/new'

    log_in
    assert_redirected_to '/admin/'
    follow_redirect
    assert_status 200
    assert_includes page_text, 'Padrino is a ruby framework'
    assert_in_menu '/admin/posts', 'Posts'

    account_id = in_project("Account.first(email: 'ada@example.com').id")
    ['/admin/accounts', '/admin/accounts/new', "/admin/accounts/edit/#{account_id}"].each do |path|
      visit(:get, path)
      assert_status 200
    end
    visit(:get, '/admin/no-such-page')
    assert_status 404
    assert_includes html.at_css('title')&.text.to_s, 'Error 404'

    visit(:get, '/admin/posts')
    assert_status 200
    visit(:get, '/admin/posts/new')
    assert_status 200
    submit(%r{/posts/create\z}, 'post[title]' => 'Hello', 'post[body]' => 'First post')
    assert_redirected_to '/admin/posts'
    post_id = in_project("Post.first(title: 'Hello')&.id")
    refute_nil post_id, 'the post was created'
    follow_redirect
    assert_includes page_text, 'Post was successfully created.'
    assert_includes page_text, 'First post'

    visit(:get, "/admin/posts/edit/#{post_id}")
    assert_status 200
    assert_equal 'Hello', html.at_css('input[name="post[title]"]')['value']
    submit(%r{/posts/update/#{post_id}\z}, 'post[title]' => 'Hello again', 'post[body]' => 'Edited')
    assert_redirected_to '/admin/posts'
    assert_equal 'Hello again', in_project("Post[#{post_id}].title")
    follow_redirect
    assert_includes page_text, "Post with ID #{post_id} was successfully updated."

    submit(%r{/posts/destroy/#{post_id}\z})
    assert_redirected_to '/admin/posts'
    assert_nil in_project("Post[#{post_id}]&.id"), 'the post was deleted'
    follow_redirect
    assert_includes page_text, "Post with ID #{post_id} was successfully deleted."

    submit(%r{/sessions/destroy\z})
    assert_redirected_to '/admin/sessions/new'
    visit(:get, '/admin/posts')
    assert_redirected_to '/admin/sessions/new'
  end

  it 'should add a page to the generated admin with the current admin_page generator' do
    padrino_g 'model', 'comment', 'author:string', 'body:text'
    padrino_g 'admin_page', 'comment'

    boot_project
    seed_account
    log_in
    assert_redirected_to '/admin/'
    follow_redirect
    assert_in_menu '/admin/comments', 'Comments'

    visit(:get, '/admin/comments')
    assert_status 200
    visit(:get, '/admin/comments/new')
    assert_status 200
    submit(%r{/comments/create\z}, 'comment[author]' => 'Grace', 'comment[body]' => 'Nice admin')
    assert_redirected_to '/admin/comments'
    refute_nil in_project("Comment.first(author: 'Grace')&.id"), 'the comment was created'
    follow_redirect
    assert_includes page_text, 'Nice admin'

    visit(:get, '/admin/posts')
    assert_status 200
  end

  it 'should render the account labels of the project and the apps in a non-English locale' do
    FileUtils.mkdir_p(File.join(@root, 'locale'))
    File.write(File.join(@root, 'locale', 'de.yml'), <<~YAML)
      de:
        models:
          account:
            attributes:
              email: "Projekt-E-Mail"
    YAML
    FileUtils.mkdir_p(File.join(@root, 'app', 'locale'))
    File.write(File.join(@root, 'app', 'locale', 'de.yml'), <<~YAML)
      de:
        models:
          account:
            attributes:
              surname: "Familienname"
    YAML
    FileUtils.mkdir_p(File.join(@root, 'admin', 'locale'))
    File.write(File.join(@root, 'admin', 'locale', 'de.yml'), <<~YAML)
      de:
        models:
          account:
            attributes:
              name: "Rufname"
    YAML
    boot = File.join(@root, 'config', 'boot.rb')
    File.write(boot, File.read(boot).sub(/^Padrino\.load!$/, <<~RUBY))
      I18n.load_path += Dir[Padrino.root('locale', '*.yml')]
      I18n.default_locale = :de
      Padrino.load!
    RUBY

    boot_project
    seed_account
    log_in
    assert_redirected_to '/admin/'

    account_id = in_project("Account.first(email: 'ada@example.com').id")
    visit(:get, '/admin/accounts')
    assert_status 200
    headers = html.css('th.header').map { |th| th.text.strip }
    assert_includes headers, 'Rufname'
    assert_includes headers, 'Familienname'
    assert_includes headers, 'Projekt-E-Mail'
    refute_includes page_text, '{:one=>'

    ['/admin/accounts/new', "/admin/accounts/edit/#{account_id}"].each do |path|
      visit(:get, path)
      assert_status 200
      labels = html.css('label.control-label').map { |label| label.text.strip }
      assert_equal ['Rufname:', 'Familienname:', 'Projekt-E-Mail:', 'Password:', 'Password confirmation:', 'Role:'], labels
      refute_includes page_text, '{:one=>'
    end
  end
end
