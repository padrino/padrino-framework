require_relative 'helper'
require 'open3'
require 'rbconfig'

describe 'Padrino::Auth' do
  it 'aliases AccessControlError to Auth::Error' do
    assert_same Padrino::Auth::Error, Padrino::Admin::AccessControlError
  end

  it 'checks rules without the admin' do
    rules = Padrino::Auth::Rules.new
    rules.roles_for(:any) { |a| a.protect '/secret'; a.allow '/open' }
    refute rules.allowed?(nil, '/secret')
    assert rules.allowed?(nil, '/open')
  end

  it 'gives a subclass of AccessControl::Base project_module' do
    klass = Class.new(Padrino::Admin::AccessControl::Base)
    rules = klass.new
    rules.roles_for(:any) { |a| a.project_module :foo, '/foo' }
    assert_equal '/foo', rules.project_modules(:any).first.path
  end

  it 'loads auth.rb without padrino-admin' do
    root = File.expand_path('../..', __dir__)
    libs = %w[padrino-core padrino-support padrino-admin].map { |gem| "-I#{File.join(root, gem, 'lib')}" }
    code = "require 'padrino-core'; require 'padrino-admin/auth'; p [defined?(Padrino::Admin), defined?(Padrino::Helpers), defined?(I18n)]"
    output, status = Open3.capture2e(RbConfig.ruby, *libs, '-e', code)
    assert status.success?, output
    # The bundle may print notes (such as the Haml version) before the script runs.
    assert_equal '[nil, nil, nil]', output.lines.last.to_s.chomp, output
  end
end

describe 'register Padrino::Auth' do
  before { load_fixture 'sequel' }

  def auth_app(&block)
    @app = Sinatra.new(Padrino::Application) do
      register Padrino::Auth
      enable :sessions
      instance_eval(&block)
    end
  end

  it 'returns 401 on a protected path and 200 after login' do
    auth_app do
      access_control.roles_for(:any) { |a| a.protect '/'; a.allow '/login' }
      access_control.roles_for(:admin) { |a| a.allow '/' }
      get('/login') { set_current_account(Account.first); 'in' }
      get('/') { 'home' }
    end
    get '/'
    assert_equal 401, last_response.status
    assert_equal "You don't have permission for this resource", last_response.body
    get '/login'
    get '/'
    assert_equal 200, last_response.status
    assert_equal 'home', last_response.body
  end

  it 'does not add admin view helpers' do
    auth_app { get('/') { 'x' } }
    instance = @app.new!
    refute_respond_to instance, :tag_icon
    refute_respond_to instance, :pat
  end

  it 'uses admin_model over account_model' do
    auth_app do
      set :admin_model, 'Nope'
      set :account_model, 'Account'
      access_control.roles_for(:any) { |a| a.protect '/' }
      get('/') { 'home' }
    end
    error = assert_raises(Padrino::Auth::Error) { get '/' }
    assert_match(/Nope/, error.message)
  end

  it 'keeps an admin_model_obj override' do
    @app = Sinatra.new(Padrino::Application) do
      register Padrino::Admin::AccessControl
      enable :sessions
      set :admin_model, 'Nope'
      helpers do
        def admin_model_obj
          Account
        end
      end
      access_control.roles_for(:any) { |a| a.protect '/'; a.allow '/login' }
      access_control.roles_for(:admin) { |a| a.allow '/' }
      get('/login') { set_current_account(Account.first); 'in' }
      get('/') { 'home' }
    end
    get '/login'
    get '/'
    assert_equal 200, last_response.status
    assert_equal 'home', last_response.body
  end

  it 'accepts an admin_model without role, as before' do
    Object.const_set(:RolelessAdmin, Class.new do
      def self.find_by_id(id)
        new if id
      end

      def id
        1
      end
    end)
    @app = Sinatra.new(Padrino::Application) do
      register Padrino::Admin::AccessControl
      enable :sessions
      set :admin_model, 'RolelessAdmin'
      access_control.roles_for(:any) { |a| a.protect '/'; a.allow '/login' }
      get('/login') { set_current_account(RolelessAdmin.new); 'in' }
      get('/') { 'home' }
    end
    get '/login'
    get '/'
    assert_equal 200, last_response.status
  ensure
    Object.send(:remove_const, :RolelessAdmin) if defined?(RolelessAdmin)
  end

  it 'finds an account a route writes into the session after a nil lookup' do
    auth_app do
      access_control.roles_for(:any) { |a| a.allow '/' }
      get('/') do
        before = current_account&.id.inspect
        session[settings.session_id] = Account.first.id
        "#{before} #{current_account&.id.inspect} #{logged_in?}"
      end
    end
    get '/'
    assert_equal "nil #{Account.first.id.inspect} true", last_response.body
  end

  it 'stores a mounted location' do
    auth_app do
      set :uri_root, '/api'
      enable :store_location
      set :login_page, '/login'
      access_control.roles_for(:any) { |a| a.protect '/posts' }
      get('/login') { set_current_account(Account.first); redirect_back_or_default('/default') }
      get('/posts') { 'posts' }
    end
    get '/posts?page=2', {}, 'SCRIPT_NAME' => '/api'
    assert_equal 302, last_response.status
    get '/login'
    assert_equal 'http://example.org/api/posts?page=2', last_response.location
  end
end

describe 'Padrino::Auth current_account_from' do
  before { load_fixture 'sequel' }

  def hook_app(hook = nil)
    Sinatra.new(Padrino::Application) do
      register Padrino::Auth
      set :raise_errors, true
      set :show_exceptions, false
      current_account_from(&hook) if hook
      access_control.roles_for(:any) { |a| a.protect '/'; a.allow '/login' }
      access_control.roles_for(:admin) { |a| a.allow '/' }
      get('/') { 'home' }
    end
  end

  it 'reads the account from a header token without sessions' do
    @app = hook_app(proc { Account.first if env['HTTP_AUTHORIZATION'] == 'Bearer t' })
    get '/'
    assert_equal 401, last_response.status
    get '/', {}, 'HTTP_AUTHORIZATION' => 'Bearer t'
    assert_equal 200, last_response.status
  end

  it 'never grants access for nil or false' do
    statuses = [proc { nil }, proc { false }].map do |hook|
      Rack::MockRequest.new(hook_app(hook)).get('/').status
    end
    assert_equal [401, 401], statuses
  end

  it 'raises for a result that is not an account' do
    @app = hook_app(proc { 'token' })
    error = assert_raises(Padrino::Auth::Error) { get '/' }
    assert_match(/current_account_from must return an account/, error.message)
  end

  it 'propagates hook errors' do
    @app = hook_app(proc { raise ArgumentError, 'boom' })
    assert_raises(ArgumentError) { get '/' }
  end

  it 'runs the hook once per request' do
    calls = 0
    @app = hook_app(proc { calls += 1; nil })
    get '/'
    assert_equal 401, last_response.status
    assert_equal 1, calls
  end

  it 'drops a removed hook after a reload' do
    @app = Sinatra.new(Padrino::Application) do
      register Padrino::Auth
      current_account_from { Account.first }
    end
    # As an application of its own class, which its code sets up again, now without the hook.
    @app.reset!
    @app.reset_router!
    @app.instance_eval do
      register Padrino::Auth
      enable :sessions
      access_control.roles_for(:any) { |a| a.protect '/'; a.allow '/login' }
      access_control.roles_for(:admin) { |a| a.allow '/' }
      get('/login') { set_current_account(Account.first); 'in' }
      get('/') { 'home' }
    end
    assert_nil @app.current_account_hook
    get '/'
    assert_equal 401, last_response.status
    get '/login'
    get '/'
    assert_equal 200, last_response.status
  end

  it 'keeps hooks per app' do
    statuses = [proc { Account.first }, proc { nil }].map do |hook|
      Rack::MockRequest.new(hook_app(hook)).get('/').status
    end
    assert_equal [200, 401], statuses
  end
end

describe 'Padrino::Auth without a session' do
  before { load_fixture 'sequel' }

  def rules_app(&block)
    @app = Sinatra.new(Padrino::Application) do
      register Padrino::Auth
      access_control.roles_for(:any) { |a| a.protect '/'; a.allow '/login' }
      access_control.roles_for(:admin) { |a| a.allow '/' }
      instance_eval(&block) if block
    end
  end

  it 'warns once and returns 401 without a session' do
    rules_app { get('/') { 'home' } }
    _, err = capture_io do
      get '/'
      assert_equal 401, last_response.status
      get '/'
      assert_equal 401, last_response.status
    end
    assert_equal 1, err.scan('Padrino::Auth looks up').size
  end

  it 'uses session middleware when sessions? is false' do
    rules_app do
      use Rack::Session::Cookie, secret: 'x' * 64
      get('/login') { set_current_account(Account.first); 'in' }
      get('/') { 'home' }
    end
    _, err = capture_io do
      get '/login'
      get '/'
      assert_equal 200, last_response.status
    end
    refute_match(/Padrino::Auth looks up/, err)
  end
end

describe 'registering Padrino::Auth and AccessControl' do
  before { load_fixture 'sequel' }

  def any_authorizations(app)
    app.access_control.instance_variable_get(:@authorizations).count { |auth| auth.roles.include?(:any) }
  end

  it 'refuses AccessControl after Auth' do
    error = assert_raises(Padrino::Auth::Error) do
      Sinatra.new(Padrino::Application) do
        register Padrino::Auth
        register Padrino::Admin::AccessControl
      end
    end
    assert_equal 'Register Padrino::Admin::AccessControl instead of Padrino::Auth, not both', error.message
  end

  it 'keeps admin rules when Auth follows AccessControl' do
    counts = []
    @app = Sinatra.new(Padrino::Application) do
      register Padrino::Admin::AccessControl
      access_control.roles_for(:any) { |a| a.project_module :foo, '/foo' }
      counts << filters[:before].size
      register Padrino::Auth
      counts << filters[:before].size
    end
    assert_equal '/foo', @app.access_control.project_modules(:any).first.path
    assert_equal counts.first, counts.last
    assert_equal 1, @app.filters[:before].size
  end

  it 'sets nothing up when a subclass of an AccessControl app registers Auth, so it never answers 200' do
    parent = Sinatra.new(Padrino::Application) do
      register Padrino::Admin::AccessControl
      enable :sessions
      access_control.roles_for(:any) { |a| a.protect '/' }
    end
    @app = Class.new(parent) do
      register Padrino::Auth
      get('/') { 'home' }
    end
    status = begin
      get '/'
      last_response.status
    rescue StandardError => e
      e.class
    end
    refute_equal 200, status
  end

  it 'is a no-op registered twice' do
    @app = Sinatra.new(Padrino::Application) do
      register Padrino::Auth
      enable :sessions
      access_control.roles_for(:any) { |a| a.protect '/' }
      register Padrino::Auth
      get('/') { 'home' }
    end
    get '/'
    assert_equal 401, last_response.status
    assert_equal 1, @app.filters[:before].size
  end

  [Padrino::Auth, Padrino::Admin::AccessControl].each do |extension|
    it "is a no-op registered twice in one call with #{extension}" do
      file = proc do
        register extension, extension
        enable :sessions
        access_control.roles_for(:any) { |a| a.protect '/' }
        get('/') { 'home' }
      end
      @app = Sinatra.new(Padrino::Application) { instance_eval(&file) }
      get '/'
      assert_equal 401, last_response.status
      assert_equal 1, @app.filters[:before].size
      # Its code runs again in the same class, as an app can have it after +reset!+. (A reload makes a new class.)
      @app.reset!
      @app.reset_router!
      @app.instance_eval(&file)
      get '/'
      assert_equal 401, last_response.status
      assert_equal 1, @app.filters[:before].size
      assert_equal 1, any_authorizations(@app)
    end

    it "keeps a current_account_from hook when #{extension} is registered again" do
      @app = Sinatra.new(Padrino::Application) do
        register extension
        current_account_from { Account.first if env['HTTP_AUTHORIZATION'] == 'Bearer t' }
        register extension
        access_control.roles_for(:any) { |a| a.protect '/' }
        access_control.roles_for(:admin) { |a| a.allow '/' }
        get('/') { 'home' }
      end
      get '/', {}, 'HTTP_AUTHORIZATION' => 'Bearer t'
      assert_equal 200, last_response.status
    end

    it "protects again after a reload with #{extension}" do
      file = proc do
        register extension
        enable :sessions
        access_control.roles_for(:any) { |a| a.protect '/' }
        get('/') { 'home' }
      end
      @app = Sinatra.new(Padrino::Application) { instance_eval(&file) }
      # Its code runs again in the same class, as an app can have it after +reset!+. (A reload makes a new class.)
      @app.reset!
      @app.reset_router!
      @app.instance_eval(&file)
      get '/'
      assert_equal 401, last_response.status
      assert_equal 1, @app.filters[:before].size
      assert_equal 1, any_authorizations(@app)
    end
  end
end

describe 'Padrino::Auth in a subclass of an app' do
  before { load_fixture 'sequel' }

  # Counts the checks in the X-Checks header.
  def counter
    @counter ||= Module.new do
      def login_required
        response['X-Checks'] = (response['X-Checks'].to_i + 1).to_s
        super
      end
    end
  end

  # The parent app's file: anonymous requests can't see /private, admins see all of it, editors
  # only /private/posts.
  def parent_file(extension)
    counter = self.counter
    proc do
      register extension
      enable :sessions
      access_control.roles_for(:any) { |a| a.protect '/private'; a.allow '/login' }
      access_control.roles_for(:admin) { |a| a.allow '/private' }
      access_control.roles_for(:editor) { |a| a.allow '/private/posts' }
      get('/login') { set_current_account(Account.send(params[:as])); 'in' }
      %w[/ /drafts /private /private/posts /private/drafts /private/open].each { |path| get(path) { path } }
      helpers counter
    end
  end

  def parent_app(extension)
    Sinatra.new(Padrino::Application, &parent_file(extension))
  end

  # The statuses of +paths+ in one session, logged in first as Account.send(as) when given.
  def statuses(app, *paths, as: nil, headers: {})
    browser = Rack::Test::Session.new(app)
    browser.get('/login', as: as) if as
    paths.map { |path| browser.get(path, {}, headers).status }
  end

  # How many times the request ran login_required.
  def checks(app, path)
    Rack::MockRequest.new(app).get(path)['X-Checks']
  end

  def own_authorizations(app)
    app.access_control.instance_variable_get(:@authorizations).size
  end

  # Runs the app's code again in the same class, which a reload replaces.
  def reload(app, &file)
    app.reset!
    app.reset_router!
    app.instance_eval(&file)
  end

  [Padrino::Auth, Padrino::Admin::AccessControl].each do |extension|
    it "applies the parent app's rules to a subclass with #{extension}" do
      parent = parent_app(extension)
      [Class.new(parent) { register extension; enable :sessions }, Class.new(parent) { enable :sessions }].each do |app|
        assert_equal [200, 401, 401], statuses(app, '/', '/private', '/private/posts')
        assert_equal [200, 200], statuses(app, '/private', '/private/posts', as: :admin)
        assert_equal [403, 200], statuses(app, '/private', '/private/posts', as: :editor)
        assert_equal %i[admin editor], app.access_control.roles
      end
    end

    it "checks each request once in a subclass with #{extension}" do
      parent = parent_app(extension)
      child = Class.new(parent) { enable :sessions }
      [
        Class.new(parent) { register extension; enable :sessions },
        Class.new(child) { register extension; enable :sessions },
        child
      ].each do |app|
        assert_equal %w[1 1], [checks(app, '/'), checks(app, '/private')]
      end
    end

    it "keeps the rules a subclass declares to that subclass with #{extension}" do
      parent = parent_app(extension)
      child = Class.new(parent) do
        enable :sessions
        access_control.roles_for(:any) { |a| a.protect '/drafts'; a.allow '/private/open' }
        access_control.roles_for(:editor) { |a| a.allow '/private/drafts' }
      end
      sibling = Class.new(parent) { register extension; enable :sessions }
      grandchild = Class.new(child) { register extension; enable :sessions }
      [child, grandchild].each do |app|
        assert_equal [401, 200, 401], statuses(app, '/drafts', '/private/open', '/private')
        assert_equal [200, 200, 403], statuses(app, '/private/drafts', '/private/posts', '/private', as: :editor)
      end
      [parent, sibling].each do |app|
        assert_equal [200, 401], statuses(app, '/drafts', '/private/open')
        assert_equal [403], statuses(app, '/private/drafts', as: :editor)
      end
      assert_equal 3, own_authorizations(parent)
    end

    it "applies rules the parent app declares later to a subclass with #{extension}" do
      parent = parent_app(extension)
      child = Class.new(parent) { enable :sessions }
      parent.access_control.roles_for(:any) { |a| a.protect '/drafts' }
      assert_equal [401, 200], statuses(child, '/drafts', '/')
    end

    it "makes a subclass of an app given other rules, at any time, declare its own, with #{extension}" do
      policy = Class.new do
        def deny(path)
          (@denied ||= []) << path
        end

        def allowed?(_account, path)
          Array(@denied).none? { |denied| path.start_with?(denied) }
        end

        def roles
          []
        end
      end
      custom = Class.new(Padrino::Auth::Rules) do
        def initialize(name)
          super()
          @name = name
        end
      end
      strict = Class.new(extension == Padrino::Auth ? Padrino::Auth::Rules : Padrino::Admin::AccessControl::Base) do
        def allowed?(account, path)
          !path.start_with?('/open') && super
        end
      end
      registered = extension == Padrino::Auth ? Padrino::Auth::Rules : Padrino::Admin::AccessControl::Base
      protect = proc { |r| r.roles_for(:any) { |a| a.protect '/private' } }
      stricter = Module.new do
        def allowed?(account, path)
          !path.start_with?('/open') && super
        end
      end
      narrower = Module.new do
        private

        def path_within?(path, prefix)
          path == prefix
        end
      end
      rules = [
        -> { policy.new.tap { |r| r.deny '/private' } },
        -> { custom.new('custom').tap(&protect) },
        -> { strict.new.tap(&protect) },
        -> { registered.new.tap(&protect).extend(stricter) },
        -> { registered.new.tap(&protect).extend(narrower) },
        lambda do
          registered.new.tap(&protect).tap do |r|
            class << r
              private

              def path_within?(path, prefix)
                path == prefix
              end
            end
          end
        end,
        lambda do
          registered.new.tap(&protect).tap do |r|
            def r.allowed?(account, path)
              !path.start_with?('/open') && super
            end
          end
        end,
        -> {}
      ]
      rules.each do |make_rules|
        parent = parent_app(extension)
        parent_rules = parent.access_control = make_rules.call
        child = Class.new(parent) { enable :sessions }
        error = assert_raises(Padrino::Auth::Error) { child.access_control }
        assert_match(/give it its own with access_control=/, error.message)
        assert_raises(Padrino::Auth::Error) { Rack::MockRequest.new(child).get('/') }
        assert_equal [200, 401], statuses(parent, '/', '/private') unless parent_rules.nil?
        child.access_control = parent_rules.instance_of?(policy) ? policy.new : Padrino::Auth::Rules.new
        assert_equal 200, statuses(child, '/').first

        parent = parent_app(extension)
        child = Class.new(parent) { enable :sessions }
        assert_equal [200, 401], statuses(child, '/', '/private')
        parent.access_control = make_rules.call
        assert_raises(Padrino::Auth::Error) { Rack::MockRequest.new(child).get('/') }
      end
    end

    it "lets a subclass start from rules of its own with #{extension}" do
      parent = parent_app(extension)
      child = Class.new(parent) do
        enable :sessions
        self.access_control = parent.access_control.class.new
        access_control.roles_for(:any) { |a| a.protect '/drafts' }
      end
      assert_equal [200, 401], statuses(child, '/private', '/drafts')
      assert_equal [401, 200], statuses(parent, '/private', '/drafts')
    end

    it "gives a subclass the parent app's rules after the parent app reloads with #{extension}" do
      parent = parent_app(extension)
      child = Class.new(parent) { enable :sessions }
      file = parent_file(extension)
      reload(parent) do
        instance_eval(&file)
        access_control.roles_for(:any) { |a| a.protect '/drafts' }
      end
      assert_equal [401, 401, 200], statuses(child, '/private', '/drafts', '/')
      assert_equal '1', checks(child, '/')
    end

    it "drops the rules and hook removed from a subclass's file when it reloads, with #{extension}" do
      parent = parent_app(extension)
      [proc { register extension }, proc {}].each do |registration|
        file = proc do
          instance_eval(&registration)
          enable :sessions
          current_account_from { Account.admin if env['HTTP_X_TOKEN'] == 'a' }
          access_control.roles_for(:any) { |a| a.protect '/drafts' }
        end
        child = Class.new(parent, &file)
        filters = child.filters[:before].size
        reload(child, &file)
        assert_equal 1, own_authorizations(child)
        assert_equal filters, child.filters[:before].size
        assert_equal [401, 401], statuses(child, '/drafts', '/private')
        assert_equal [200, 200], statuses(child, '/drafts', '/private', headers: { 'HTTP_X_TOKEN' => 'a' })
        assert_equal '1', checks(child, '/')
        reload(child) { instance_eval(&registration); enable :sessions }
        assert_equal 0, own_authorizations(child)
        assert_nil child.current_account_hook
        assert_equal [200, 401], statuses(child, '/drafts', '/private', headers: { 'HTTP_X_TOKEN' => 'a' })
      end
    end

    it "reads the same rules and hook inside a controller block of a subclass with #{extension}" do
      parent = parent_app(extension)
      inside = nil
      child = Class.new(parent) do
        enable :sessions
        controller :drafts do
          inside = access_control
          access_control.roles_for(:any) { |a| a.protect '/drafts' }
          current_account_from { Account.admin if env['HTTP_X_TOKEN'] == 'a' }
        end
      end
      assert_same child.access_control, inside
      assert_equal [401, 401], statuses(child, '/drafts', '/private')
      assert_equal [200, 200], statuses(child, '/drafts', '/private', headers: { 'HTTP_X_TOKEN' => 'a' })
      assert_equal [200, 401], statuses(parent, '/drafts', '/private', headers: { 'HTTP_X_TOKEN' => 'a' })
    end

    it "uses the parent app's current_account_from in a subclass unless it sets its own, with #{extension}" do
      parent = parent_app(extension)
      parent.current_account_from { Account.admin if env['HTTP_X_TOKEN'] == 'a' }
      inheriting = Class.new(parent)
      overriding = Class.new(parent) do
        current_account_from { Account.editor if env['HTTP_X_TOKEN'] == 'e' }
        register extension
      end
      admin, editor = { 'HTTP_X_TOKEN' => 'a' }, { 'HTTP_X_TOKEN' => 'e' }
      assert_equal [200], statuses(inheriting, '/private', headers: admin)
      assert_equal([401, 403], [admin, editor].map { |headers| statuses(overriding, '/private', headers: headers).first })
      assert_equal [401], statuses(parent, '/private', headers: editor)
    end

    it "checks a subclass's own rules when the parent app reloads without #{extension}" do
      parent = parent_app(extension)
      child = Class.new(parent) do
        register extension
        enable :sessions
        access_control.roles_for(:any) { |a| a.protect '/drafts' }
        get('/drafts') { 'drafts' }
        get('/') { 'home' }
      end
      reload(parent) { get('/') { 'reloaded' } }
      assert_equal [401, 200], statuses(child, '/drafts', '/')
      assert_raises(RuntimeError) { reload(parent) { raise 'broken app file' } }
      assert_equal [401, 200], statuses(child, '/drafts', '/')
    end

    it "checks the next route when the check passes the request on, with #{extension}" do
      parent = parent_app(extension)
      parent.current_account_from { pass if env['HTTP_X_PASS'] }
      parent.get('/private/:id') { 'by id' }
      parent.get('/private/*') { 'any' }
      [parent, Class.new(parent) { enable :sessions }].each do |app|
        assert_equal 404, Rack::MockRequest.new(app).get('/private/1', 'HTTP_X_PASS' => '1').status
      end
    end

    it "checks the route a subclass's route passes to after changing the path, with #{extension}" do
      parent = parent_app(extension)
      [Class.new(parent), Class.new(parent) { register extension }].each do |child|
        child.enable :sessions
        child.get('/to-private') { request.path_info = '/private'; pass }
        child.get('/into-private') { request.path_info.replace('/private'); pass }
        assert_equal [401, 401, 401], statuses(child, '/to-private', '/into-private', '/private')
      end
    end

    it "checks the route a request is passed to after its path changes, with #{extension}" do
      apps = [parent_app(extension), Class.new(parent_app(extension)), Class.new(parent_app(extension)) { register extension }]
      apps.each do |app|
        app.enable :sessions
        app.get('/jump') { request.path_info = '/private/later'; pass }
        app.get('/jump-in-place') { request.path_info.replace('/private/later'); pass }
        app.controller(:hop) do
          before { request.path_info = '/private/later'; pass }
          get(:index) { 'hop' }
        end
        app.get('/jump-nowhere') { request.path_info = '/private/nowhere'; pass }
        app.get('/private/later') { 'later' }
        assert_equal [401, 401, 401, 401, 401], statuses(app, '/jump', '/jump-in-place', '/hop', '/private/later', '/jump-nowhere')
        assert_equal [200, 200, 200], statuses(app, '/jump', '/jump-in-place', '/hop', as: :admin)
        browser = Rack::Test::Session.new(app)
        browser.get('/login', as: :admin)
        assert_equal 'later', browser.get('/jump').body
      end
    end

    it "checks a request passed on to a route for the same path once, with #{extension}" do
      app = parent_app(extension)
      app.get('/twice') { pass }
      app.get('/twice') { 'second' }
      assert_equal %w[1 second], [checks(app, '/twice'), Rack::MockRequest.new(app).get('/twice').body]
    end

    it "lets a subclass add to rules whose class has a module prepended, with #{extension}" do
      parent = parent_app(extension)
      # Stands in for a module prepended to the registered rules class, without changing that class.
      patched = Class.new(parent.access_control.class) { prepend(Module.new { def allowed?(*args); super; end }) }
      parent.instance_variable_set(:@_auth_rules_class, patched)
      parent.access_control = patched.new.tap { |r| r.roles_for(:any) { |a| a.protect '/private' } }
      child = Class.new(parent) { enable :sessions }
      assert_equal [200, 401], statuses(child, '/', '/private')
    end

    it "lets an app under a base class with its own access_control method register #{extension}" do
      base = Class.new(Padrino::Application) { def self.access_control; :legacy; end }
      assert_equal [200, 401], statuses(Sinatra.new(base, &parent_file(extension)), '/', '/private')
    end

    it "fails closed when an app's rules are set to nil, with #{extension}" do
      app = parent_app(extension)
      app.access_control = nil
      assert_raises(NoMethodError) { Rack::MockRequest.new(app).get('/private') }
    end
  end

  it 'checks a route that calls another route again' do
    @app = parent_app(Padrino::Auth)
    @app.get('/proxy') { call(env.merge('PATH_INFO' => '/private')).first.to_s }
    get '/proxy'
    assert_equal '401', last_response.body
  end

  it 'gives a subclass the project modules of the parent app and its own' do
    parent = parent_app(Padrino::Admin::AccessControl)
    parent.access_control.roles_for(:admin) { |a| a.project_module :accounts, '/accounts' }
    child = Class.new(parent) do
      access_control.roles_for(:admin) { |a| a.project_module :posts, '/posts'; a.project_module :accounts, '/accounts' }
    end
    assert_equal %i[accounts posts], child.access_control.project_modules(Account.admin).map(&:name)
    assert_equal %i[accounts], parent.access_control.project_modules(Account.admin).map(&:name)
  end
end
