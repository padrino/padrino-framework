# Runs inside a project that ../generators/test_new_admin.rb generates, on the ORM that the variable ORM names: writes
# its tables and models, generates a page for most of them, and gives the specs of this folder a browser.
# Development, as the generated config/apps.rb turns CSRF protection off in the test environment.
ENV['RACK_ENV'] = 'development'
ENV['TZ'] = 'UTC' # Sequel reads the times that the specs store as local ones
ON_SEQUEL = ENV['ORM'] == 'sequel'
MORE_PAGES = {} # more_controllers.rb fills it whenever it is loaded
require 'minitest/autorun'
require 'mocha/minitest'
require 'nokogiri'
require 'rack/test'
require 'stringio'
require 'uri'

# bcrypt isn't bundled for the tests, so this stands in for the BCrypt::Password that the account model uses.
module BCrypt
  class Password < String
    def self.create(secret)
      new("hashed:#{secret}")
    end

    def ==(other)
      raise ArgumentError, 'string contains null byte' if other.include?("\0")

      to_s == "hashed:#{other}"
    end
    alias is_password? ==
  end
end

# The project, and what its developer changed in it.
module Shop
  PAGES = %w[country buyer sale letter claim visit parcel page title text metric blog/note draft item product year detail log event job holding firm boss booking right].freeze

  # What templates, controllers or Ruby have something of their own for; for each a table with a title, a model and a page.
  NAMES = %w[column name page_title request response layout case record record_name list flash param setting env app option field form url link klass
             module_name filter sort deletion route helper error].freeze

  def self.edit(file, before, after)
    text = File.read(file)
    raise "#{file} has no #{before.inspect}" unless text.include?(before)

    File.write(file, text.sub(before) { after })
  end

  def self.write
    folder = "#{__dir__}/#{ENV['ORM']}"
    File.write('config/database.rb', File.read("#{folder}/database.rb"))
    File.write('models/shop.rb', File.read("#{folder}/models.rb"))
    # Not in shop.rb, which can't run twice: Ruby 2.7 may load it before Account.
    File.write('models/boss.rb', "class Boss < Account; end\n")
    edit 'config/apps.rb', "to('/staff')", "to('/office/staff')"
    %w[admin staff].each do |admin|
      edit "#{admin}/app.rb", '    access_control.roles_for :admin do |role|', <<-RUBY.chomp
    access_control.roles_for(:editor) { |role| %w[/buyers /letters /dispatch].each { |path| role.allow path } }
    access_control.roles_for(:packer) { |role| %w[/sales /countries /diaries /parcels/show].each { |path| role.allow path } }
    access_control.roles_for(:clerk) { |role| %i[buyers pages drafts letters].each { |name| role.project_module name, "/\#{name}" } && role.allow('/diaries') }
    access_control.roles_for(:seller) { |role| %i[sales letters visits phantoms].each { |name| role.project_module name, "/\#{name}" } }
    access_control.roles_for(:viewer) { |role| }
    access_control.roles_for(:reader) { |role| role.allow %r{\\A/jobs(?:/(?:edit|update)/\\d+)?/?\\z} }
    access_control.roles_for(:usher) { |role| { sales: '/sales/new', accounts: '/accounts/new', letters: '/letters' }.each { |name, path| role.project_module name, path } }
    access_control.roles_for(:mover) { |role| role.allow %r{\\A/jobs(?:/change_many|/edit/[12]|/update/[123])?/?\\z} }

    access_control.roles_for :admin do |role|
      %w[/broken /diaries /dispatch /reminders /desk /papers /raw].each { |path| role.allow path }
      RUBY
    end
    edit 'admin/app.rb', '# set :admin_badges', "disable :show_exceptions\n    set :admin_badges, 'In Transit' => 'primary' #"
    # An extension with a route of its own, registered with the others.
    FileUtils.mkdir_p('lib')
    File.write('lib/importer.rb', <<~'RUBY')
      module Importer
        def self.registered(app)
          app.post('/raw/import', csrf_protection: false) { params[:row] ? pass : 'counted' }
          app.post('/raw/import') { 'imported' }
        end
      end
    RUBY
    edit 'admin/app.rb', 'register Padrino::Mailer', "register Importer\n    register Padrino::Mailer"
    # A public app that signs people in with the same model, and says its words with the helpers that it has had since before.
    edit 'app/app.rb', 'register Padrino::Helpers', "register Padrino::Helpers\n    register Padrino::Admin::AccessControl"
    File.write('app/controllers/join.rb', <<~'RUBY')
      SampleProject::App.controllers(:join) do
        get(:index) do
          words = [pat(:account), pat(:accounts), mt(:account), mt(:accounts), mat(:account, :name), mat(:account, :email)]
          form_for(Account.new, '/join') { |f| (words.map { |word| content_tag(:p, word) } + [f.label(:name), f.label(:email)]).join.html_safe }
        end
      end
    RUBY
    File.write('admin/controllers/broken.rb', "SampleProject::Admin.controllers(:broken) { get(:index) { raise 'broken' } }\n")
    File.write('admin/controllers/more.rb', File.read("#{__dir__}/more_controllers.rb"))
    # Made by hand, without a page for one record.
    File.write('admin/controllers/diaries.rb', "SampleProject::Admin.controllers(:diaries) { admin_page('Diary', title: :title) && get(:index) { 'Diaries' } }\n")
  end

  def self.generate
    real, $stdout = $stdout, StringIO.new
    Padrino::Generators::AdminPage.start(PAGES + NAMES + %w[-r . --force])
    edit 'admin/views/buyers/index.erb', "     :vip,\n", "     :vip,\n     :id,\n"
    edit 'admin/views/pages/index.erb', '   ] %>', "     :created_at,\n   ] %>"
  ensure
    $stdout = real
  end
end

Shop.write
require File.expand_path('config/boot')
require 'thor/group'
require 'padrino-gen'
Padrino::Generators.load_components!
Shop.generate
Padrino.reload!
# The first request loads the changed files again, and with them what a spec had set.
Rack::MockRequest.new(Padrino.application).get('/admin/sessions/new')
SQL = []
if ON_SEQUEL
  logger = Object.new
  %i[debug warn error].each { |level| logger.define_singleton_method(level) { |_| } }
  logger.define_singleton_method(:info) { |line| SQL << line }
  DB.loggers << logger
else
  ActiveSupport::Notifications.subscribe('sql.active_record') { |*, event| SQL << event[:sql] unless event[:name] == 'SCHEMA' }
end

module ShopHelpers
  # The accounts, whose name is also their role.
  ROLES = %w[admin editor packer clerk seller viewer reader mover usher].freeze

  def setup
    super
    run_sql 'PRAGMA foreign_keys = OFF'
    tables = stored("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'").flatten
    (tables - %w[schema_migrations ar_internal_metadata]).each { |table| run_sql "DELETE FROM #{table}" }
    run_sql 'DELETE FROM sqlite_sequence'
    run_sql 'PRAGMA foreign_keys = ON'
    ROLES.each { |role| add :accounts, name: role.capitalize, surname: 'X', email: "#{role}@example.com", crypted_password: 'hashed:password123', role: role }
    Padrino::Admin::Helpers::LinkHelpers.large_tables = {}.freeze
    Padrino.cache.clear
    @browsers = {}
  end

  def run_sql(sql)
    ON_SEQUEL ? DB.run(sql) : ActiveRecord::Base.connection.execute(sql)
  end

  # What a table holds, not what the model makes of it.
  def stored(sql)
    ON_SEQUEL ? DB.synchronize { |connection| connection.execute(sql) } : ActiveRecord::Base.connection.select_rows(sql)
  end

  # Adds a row for each of +rows+, past the model, and returns the last key.
  def add(table, *rows)
    rows.each do |row|
      values = row.values.map { |value| ON_SEQUEL ? DB.literal(value) : ActiveRecord::Base.connection.quote(value) }
      run_sql "INSERT INTO #{table} (#{row.keys.join(', ')}) VALUES (#{values.join(', ')})"
    end
    stored('SELECT last_insert_rowid()').flatten.first
  end

  def account_id(role)
    ROLES.index(role) + 1
  end

  # A browser of someone who has signed in, or hasn't, with +role+ nil.
  def browser(role = 'admin')
    @browsers[role] ||= Rack::Test::Session.new(Padrino.application).tap do |browser|
      browser.env('rack.session', [SampleProject::Admin, SampleProject::Staff].flat_map { |admin| signed_in(admin, account_id(role)) }.to_h) if role
    end
  end

  # What an +admin+ keeps in the session of an account.
  def signed_in(admin, id)
    app = admin.new!
    { admin.session_id => id, app.send(:admin_password_key) => app.send(:admin_password_mark, Account.find_by_id(id)) }.to_a
  end

  def shown(role = 'admin')
    Nokogiri::HTML(browser(role).last_response.body)
  end

  # Opens a page, which has to be there.
  def visit(path, role = 'admin')
    SQL.clear
    response = browser(role).get(path)
    assert_equal 200, response.status, "#{path} #{response.location} #{response.body[0, 800] if response.status == 500}"
    shown(role)
  end

  # A page in HTML, but for the random tokens of its forms: those can spell any short word.
  def html(page)
    page.to_html.gsub(/(name="authenticity_token" value=)"[^"]*"/, '\1""')
  end

  # What a browser would send with +form+.
  def fields(form)
    boxes, others = form.css('input[name]:not([type=submit]):not([disabled]), textarea').partition { |field| field['type'] == 'checkbox' }
    pairs = (others + boxes.select { |box| box['checked'] }).map { |field| [field['name'], sent(field)] }
    pairs + form.css('select:not([disabled])').map { |menu| [menu['name'], (menu.at_css('option[selected]') || menu.at_css('option'))['value'].to_s] }
  end

  # What a browser makes of the value of a +field+.
  def sent(field)
    return field.text.delete_prefix("\n").gsub(/\r\n?|\n/, "\r\n") if field.name == 'textarea'
    return field['value'].to_s if field['type'] == 'hidden'

    value = field['value'].to_s.delete("\r\n")
    return '' if field['type'] == 'number' && !value.match?(/\A-?\d/) # such as "Infinity"

    %w[time datetime-local].include?(field['type']) ? value.sub(/\.0+\z/, '').sub(/(\A|T)(\d\d:\d\d):00\z/, '\1\2') : value
  end

  # Sends +form+ with what was +typed+, by name. Returns the response.
  def submit(form, typed = {}, role = 'admin', env = {})
    pairs = fields(form).reject { |name, _| typed.key?(name) }
    if form.key?('data-sent')
      # What application.js does: it says what somebody changed.
      shown = form.css('[name]:not([type=hidden])').map { |field| field['name'] }
      changed = (JSON.parse(form['data-sent']) || []) | typed.keys.map { |name| name[/\A[^\[]+\[[^\]]*\]/] || name } | (pairs.map(&:first).grep(/\[/) - shown)
      pairs << ['changed_fields', JSON.generate(changed)]
    end
    pairs += typed.flat_map { |name, value| [value].flatten.map { |one| [name, one] } }
    browser(role).post(form['action'], URI.encode_www_form(pairs), env)
  end

  # Opens the page with a record's form, and sends it. Returns the response.
  def save(path, typed = {}, role = 'admin')
    submit(visit(path, role).at_css('form.admin-form'), typed, role)
  end

  # Deletes the record at a path such as buyers/1, or with +ids+ those of a page. Returns the message after that.
  def delete(path, ids = nil, env = {})
    token = visit('/admin/buyers/new').at_css('[name=authenticity_token]')['value']
    page, id = path.split('/')
    browser.delete("/admin/#{page}/#{ids ? 'destroy_many' : "destroy/#{id}"}", { 'authenticity_token' => token, 'ids' => ids }.compact, env)
    alert
  end

  # The message at the top of the page that an answer sends the browser to.
  def alert(role = 'admin')
    browser(role).follow_redirect!
    shown(role).at_css('main > .alert')&.text&.strip
  end

  # What a form says is wrong, each with the field it links to.
  def problems(role = 'admin')
    shown(role).css('.admin-form .alert li').map { |item| [item.text, item.at_css('a')&.[]('href')] }
  end

  # The names of the records of a list.
  def names(page = shown)
    page.css('tbody th > a').map { |link| link.text.strip }
  end

  # The columns of each row of a list, by the text of their header.
  def rows(page = shown)
    heads = page.css('thead tr > *').map { |head| head.text.strip }
    page.css('tbody tr').map { |row| heads.zip(row.css('th, td')).to_h }
  end

  # The values on the page of a record, or those of its +card+ about the record itself.
  def record(page = shown, card = '.col-xl-8')
    page.css("#{card} .admin-record th").to_h { |head| [head.text, head.next_element] }
  end

  def options(page, name)
    page.css("select[name='#{name}'] option").map { |option| [option.text, option['value'], !option['selected'].nil?] }
  end

  # An address without its host, as people read it.
  def address(path)
    URI.decode_www_form_component(path.to_s.sub('http://example.org', ''))
  end

  def queries(table)
    SQL.grep(/FROM ["`]#{table}["`]/)
  end

  # Gives +owner+'s constant another value until the test ends.
  def with_constant(owner, name, value)
    real = owner.send(:remove_const, name)
    owner.const_set(name, value)
    yield
  ensure
    owner.send(:remove_const, name)
    owner.const_set(name, real)
  end
end

Minitest::Spec.include ShopHelpers
I18n.default_locale = I18n.locale = :en
