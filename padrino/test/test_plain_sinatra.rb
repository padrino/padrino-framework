require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

# Each part that the guide "Standalone Usage in Sinatra" names, on its own in a plain Sinatra app: every app
# runs in a Ruby of its own, which has loaded nothing else of Padrino.
describe 'Padrino in a plain Sinatra app' do
  LIBS = Dir[File.expand_path('../../padrino-*/lib', __dir__)].freeze

  # What the last line of +code+ gives. The app is App; +get+ and +post+ request a page of it.
  def in_sinatra(code)
    script = <<~RUBY
      require 'sinatra/base'
      require 'rack/mock'
      class App < Sinatra::Base
        set :environment, :test
        set :raise_errors, true
        set :views, __dir__
        set :host_authorization, {}
        set :session_secret, 'x' * 64
      end
      def get(path, env = {}); Rack::MockRequest.new(App).get(path, env); end
      def post(path, env = {}); Rack::MockRequest.new(App).post(path, env); end
      def cookie(response); { 'HTTP_COOKIE' => response['set-cookie'].to_s[/[^;]+/] }; end
      result = begin
        #{code}
      end
      print 'RESULT:', result
    RUBY
    Dir.mktmpdir do |dir|
      Dir.mkdir("#{dir}/posts")
      File.write("#{dir}/posts/show.erb", '<%= "<i>" %><%= post %>')
      File.write("#{dir}/app.rb", script)
      env = { 'RACK_ENV' => 'test', 'PADRINO_LOG_LEVEL' => nil, 'PADRINO_ROOT' => nil }
      out, err, status = Open3.capture3(env, RbConfig.ruby, *LIBS.flat_map { |lib| ['-I', lib] }, "#{dir}/app.rb", chdir: dir)
      assert status.success?, err
      out[/RESULT:(.*)\z/m, 1]
    end
  end

  FORM = <<~RUBY.freeze
    App.register Padrino::Helpers
    App.get('/') { form_tag('/') { text_field_tag(:name) } + button_to('Delete', '/', method: :delete) }
  RUBY

  it 'should build forms without a session' do
    html = in_sinatra("require 'padrino-helpers'\n#{FORM}\nget('/').body")
    assert_equal 2, html.scan('<form ').size
    assert_includes html, 'name="name"'
    refute_includes html, 'authenticity_token'
  end

  it 'should build forms outside a request' do
    result = in_sinatra("require 'padrino-helpers'\n#{FORM}\nApp.new!.form_tag('/') { 'x' }")
    assert_equal '<form action="/" accept-charset="UTF-8" method="post">x</form>', result
  end

  it 'should build forms with the token that Rack::Protection checks' do
    result = in_sinatra(<<~RUBY)
      require 'padrino-helpers'
      #{FORM}
      App.enable :sessions
      App.use Rack::Protection::AuthenticityToken
      App.post('/') { 'posted' }
      page = get('/')
      token = page.body[/name="authenticity_token" value="([^"]+)"/, 1]
      [post('/', cookie(page)).status, post('/', cookie(page).merge(params: { authenticity_token: token })).body].join(' ')
    RUBY
    assert_equal '403 posted', result
  end

  it 'should render templates' do
    result = in_sinatra(<<~RUBY)
      require 'padrino-helpers'
      App.register Padrino::Rendering
      App.get('/') { render 'posts/show', locals: { post: 'a & b' } }
      get('/').body
    RUBY
    assert_equal '&lt;i&gt;a &amp; b', result
  end

  it 'should mail a template' do
    result = in_sinatra(<<~RUBY)
      require 'padrino-helpers'
      require 'padrino-mailer'
      App.register Padrino::Mailer
      App.set :delivery_method, :test
      App.mailer(:posts) { email(:show) { |post| from 'a@b.c'; to 'd@e.f'; locals post: post; render 'posts/show' } }
      App.set :views, __dir__
      require 'fileutils'
      FileUtils.mkdir_p('mailers')
      FileUtils.cp_r('posts', 'mailers')
      App.get('/') { deliver(:posts, :show, 'hello').body.to_s }
      get('/').body
    RUBY
    assert_includes result, 'hello'
  end

  it 'should route' do
    result = in_sinatra(<<~RUBY)
      require 'padrino-core/application/routing'
      App.register Padrino::Routing
      App.get(:show, map: '/posts/:id') { [params[:id], url(:show, id: 2)].join(' ') }
      get('/posts/1').body
    RUBY
    assert_equal '1 /posts/2', result
  end

  it 'should say that Padrino::Routing comes before the filters, when a request needs one' do
    ["before('/admin') { halt 403 }; register Padrino::Routing",
     'after { }; register Padrino::Routing',
     'after("/admin") { abort "ran for /" }; register Padrino::Routing',
     'after(agent: /Bot/) { }; register Padrino::Routing',
     'after("/users/:id") { |id| }; register Padrino::Routing',
     'register Padrino::Flash; register Padrino::Routing',
     'before { }; const_set(:Child, Class.new(self) { register Padrino::Routing })'].each do |body|
      message = in_sinatra(<<~RUBY)
        require 'padrino-core/application/routing'
        require 'padrino-core/application/flash'
        App.class_eval { #{body} }
        App.enable :sessions
        app = App.const_defined?(:Child, false) ? App::Child : App
        app.get('/') { 'hi' }
        begin; Rack::MockRequest.new(app).get('/', 'HTTP_HOST' => 'localhost'); rescue TypeError => e; e.message; end
      RUBY
      assert_includes message, 'filter that App already had. Register it first'
    end
  end

  it 'should run the filters that come after Padrino::Routing, also those of a parent class' do
    body = 'register Padrino::Routing; register Padrino::Flash; enable :sessions; before { @said = "hi" }; get("/") { @said }'
    source = "require 'padrino-core/application/routing'; require 'padrino-core/application/flash'\nApp.class_eval { #{body} }; "
    assert_equal 'hi hi', in_sinatra("#{source}Child = Class.new(App) { register Padrino::Routing; get('/') { @said } }\n" \
                                     "[get('/').body, Rack::MockRequest.new(Child).get('/').body].join(' ')")
  end

  it 'should filter params with a route of Sinatra or of Padrino' do
    ['', "require 'padrino-core/application/routing'\nApp.register Padrino::Routing"].each do |routing|
      result = in_sinatra(<<~RUBY)
        require 'padrino-core/application/params_protection'
        #{routing}
        App.register Padrino::ParamsProtection
        App.get('/', params: [:name, { count: Integer }]) { params.values.join(' ') }
        get('/?name=a&count=2&admin=1').body
      RUBY
      assert_equal 'a 2', result
    end
  end

  it 'should cache fragments and pages' do
    result = in_sinatra(<<~RUBY)
      require 'padrino-cache'
      App.register Padrino::Routing
      App.register Padrino::Cache
      App.enable :caching
      count = 0
      App.get('/page', cache: true) { (count += 1).to_s }
      App.get('/part') { cache('part') { (count += 1).to_s } }
      %w[/page /page /part /part].map { |path| get(path).body }.join(' ')
    RUBY
    assert_equal '1 1 2 2', result
  end

  it 'should keep a flash message for the next request' do
    result = in_sinatra(<<~RUBY)
      require 'padrino-core/application/flash'
      App.enable :sessions
      App.register Padrino::Flash
      App.get('/save') { redirect '/', notice: 'Saved' }
      App.get('/') { flash[:notice].to_s }
      get('/', cookie(get('/save'))).body
    RUBY
    assert_equal 'Saved', result
  end

  it 'should check the token with except paths' do
    result = in_sinatra(<<~RUBY)
      require 'padrino-core/application/authenticity_token'
      App.enable :sessions
      App.use Padrino::AuthenticityToken, except: ['/hook']
      %w[/ /hook].each { |path| App.post(path) { 'posted' } }
      %w[/ /hook].map { |path| post(path).status }.join(' ')
    RUBY
    assert_equal '403 200', result
  end

  it 'should protect every path without a list of exceptions' do
    ['', ', except: []', ', except: nil', ', except: ->(env) { false }'].each do |options|
      result = in_sinatra(<<~RUBY)
        require 'padrino-core/application/authenticity_token'
        App.enable :sessions
        App.use Padrino::AuthenticityToken#{options}
        App.get('/') { 'home' }
        App.post('/') { 'posted' }
        [get('/').status, post('/').status].join(' ')
      RUBY
      assert_equal '200 403', result, options
    end
  end

  it 'should log requests' do
    result = in_sinatra(<<~RUBY)
      require 'stringio'
      require 'padrino-core/logger'
      log = StringIO.new
      Padrino.logger = Padrino::Logger.new(stream: log, log_level: :debug)
      App.use Padrino::Logger::Rack, '/'
      App.get('/hello') { 'hi' }
      get('/hello')
      log.string
    RUBY
    assert_includes result, '/hello'
  end
end
