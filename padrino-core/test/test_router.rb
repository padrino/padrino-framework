require_relative 'helper'
require_relative 'fixtures/apps/simple'

describe 'Router' do
  def setup
    Padrino.clear!
  end

  it 'should dispatch paths correctly' do
    app = lambda { |env|
      [200, {
        'X-ScriptName' => env['SCRIPT_NAME'],
        'X-PathInfo' => env['PATH_INFO'],
        'Content-Type' => 'text/plain'
      }, ['']]
    }
    map = Padrino::Router.new(
      { path: '/bar',     to: app },
      { path: '/foo/bar', to: app },
      { path: '/foo',     to: app }
    )

    res = Rack::MockRequest.new(map).get('/')
    assert res.not_found?

    res = Rack::MockRequest.new(map).get('/qux')
    assert res.not_found?

    res = Rack::MockRequest.new(map).get('/foo')
    assert res.ok?
    assert_equal '/foo', res['X-ScriptName']
    assert_equal '/', res['X-PathInfo']

    res = Rack::MockRequest.new(map).get('/foo/')
    assert res.ok?
    assert_equal '/foo', res['X-ScriptName']
    assert_equal '/', res['X-PathInfo']

    res = Rack::MockRequest.new(map).get('/foo/bar')
    assert res.ok?
    assert_equal '/foo/bar', res['X-ScriptName']
    assert_equal '/', res['X-PathInfo']

    res = Rack::MockRequest.new(map).get('/foo/bar/')
    assert res.ok?
    assert_equal '/foo/bar', res['X-ScriptName']
    assert_equal '/', res['X-PathInfo']

    res = Rack::MockRequest.new(map).get('/foo///bar//quux')
    assert_equal 200, res.status
    assert res.ok?
    assert_equal '/foo/bar', res['X-ScriptName']
    assert_equal '//quux', res['X-PathInfo']

    res = Rack::MockRequest.new(map).get('/foo/quux', 'SCRIPT_NAME' => '/bleh')
    assert res.ok?
    assert_equal '/bleh/foo', res['X-ScriptName']
    assert_equal '/quux', res['X-PathInfo']

    res = Rack::MockRequest.new(map).get('/bar', 'HTTP_HOST' => 'foo.org')
    assert res.ok?
    assert_equal '/bar', res['X-ScriptName']
    assert_equal '/', res['X-PathInfo']

    res = Rack::MockRequest.new(map).get('/bar/', 'HTTP_HOST' => 'foo.org')
    assert res.ok?
    assert_equal '/bar', res['X-ScriptName']
    assert_equal '/', res['X-PathInfo']
  end

  it 'should dispatch requests to cascade mounted apps' do
    app = lambda { |env|
      scary = env['PATH_INFO'].match?(/scary/)
      [scary ? 404 : 200, {
        'X-ScriptName' => env['SCRIPT_NAME'],
        'X-PathInfo' => env['PATH_INFO'],
        'Content-Type' => 'text/plain'
      }, ['']]
    }
    api = lambda { |env|
      spooky = env['QUERY_STRING'].match?(/spooky/)
      [spooky ? 200 : 404, {
        'X-API' => spooky,
        'X-ScriptName' => env['SCRIPT_NAME'],
        'X-PathInfo' => env['PATH_INFO'],
        'Content-Type' => 'application/json'
      }, ['']]
    }
    map = Padrino::Router.new(
      { path: '/bar', to: api },
      { path: '/bar', to: app }
    )

    res = Rack::MockRequest.new(map).get('/werewolf')
    assert_equal 404, res.status
    refute_includes res, 'X-API'
    refute_includes res, 'X-ScriptName'
    refute_includes res, 'X-PathInfo'

    res = Rack::MockRequest.new(map).get('/bar/mitzvah')
    assert res.ok?
    refute_includes res, 'X-API'
    assert_equal 'text/plain', res['Content-Type']
    assert_equal '/bar', res['X-ScriptName']
    assert_equal '/mitzvah', res['X-PathInfo']

    res = Rack::MockRequest.new(map).get('/bar?spooky')
    assert res.ok?
    assert res['X-API']
    assert_equal 'application/json', res['Content-Type']
    assert_equal '/bar', res['X-ScriptName']
    assert_equal '/', res['X-PathInfo']

    res = Rack::MockRequest.new(map).get('/bar/scary')
    assert_equal 404, res.status
    refute_includes res, 'X-API'
    assert_equal 'text/plain', res['Content-Type']
    assert_equal '/bar', res['X-ScriptName']
    assert_equal '/scary', res['X-PathInfo']
  end

  it 'should dispatch requests to cascade mounted apps and not cascade ok statuses' do
    api = mock_app do
      get('scary') { '1' }
      set :cascade, true
    end

    app = mock_app do
      get('scary') { '2' }
      set :cascade, false
    end

    app2 = mock_app do
      get('terrifying') { '' }
    end

    map = Padrino::Router.new(
      { path: '/bar', to: api },
      { path: '/bar', to: app  },
      { path: '/bar', to: app2 }
    )

    res = Rack::MockRequest.new(map).get('/bar/scary')
    assert res.ok?
    # asserting that on ok we're good to go
    assert_equal '1', res.body

    res = Rack::MockRequest.new(map).get('/bar/terrifying')
    refute res.ok?
  end

  it 'should dispatch requests to cascade mounted apps until it sees a cascade == false or []g' do
    app = mock_app do
      get('scary') { '' }
      set :cascade, []
    end

    app2 = mock_app do
      get('terrifying') { '' }
    end

    map = Padrino::Router.new(
      { path: '/bar', to: app },
      { path: '/bar', to: app2 }
    )

    request_case = -> { Rack::MockRequest.new(map).get('/bar/terrifying') }

    app.cascade = false
    refute request_case.call.ok?

    app.cascade = true
    assert request_case.call.ok?
  end

  it 'should dispatches hosts correctly' do
    app = lambda do |position, env|
      headers = {
        'Content-Type' => 'text/plain',
        'X-Host' => env['HTTP_HOST'] || env['SERVER_NAME'],
        'X-Position' => position
      }

      [200, headers, ['']]
    end.curry

    map = Padrino::Router.new(
      { host: 'foo.org',           to: app['foo.org'] },
      { host: 'subdomain.foo.org', to: app['subdomain.foo.org'] },
      { host: /.*\.bar.org/,       to: app['bar.org'] }
    )

    res = Rack::MockRequest.new(map).get('/', 'HTTP_HOST' => 'bar.org')
    assert res.not_found?

    res = Rack::MockRequest.new(map).get('/', 'HTTP_HOST' => 'at.bar.org')
    assert res.ok?
    assert_equal 'bar.org', res['X-Position']

    res = Rack::MockRequest.new(map).get('/', 'HTTP_HOST' => 'foo.org')
    assert res.ok?
    assert_equal 'foo.org', res['X-Position']

    res = Rack::MockRequest.new(map).get('/', 'HTTP_HOST' => 'subdomain.foo.org', 'SERVER_NAME' => 'foo.org')
    assert res.ok?
    assert_equal 'subdomain.foo.org', res['X-Position']
  end

  it 'should works with padrino core applications' do
    Padrino.mount('simple_demo').host('padrino.org')
    assert_equal ['simple_demo'], Padrino.mounted_apps.map(&:name)
    assert_equal ['padrino.org'], Padrino.mounted_apps.map(&:app_host)

    res = Rack::MockRequest.new(Padrino.application).get('/')
    assert res.not_found?

    res = Rack::MockRequest.new(Padrino.application).get('/', 'HTTP_HOST' => 'bar.org')
    assert res.not_found?

    res = Rack::MockRequest.new(Padrino.application).get('/', 'HTTP_HOST' => 'padrino.org')
    assert res.ok?
  end

  it 'should works with padrino applications' do
    Padrino.mount('simple_demo').to('/foo').host(/.*\.padrino.org/)

    res = Rack::MockRequest.new(Padrino.application).get('/')
    assert res.not_found?

    res = Rack::MockRequest.new(Padrino.application).get('/', 'HTTP_HOST' => 'bar.org')
    assert res.not_found?

    res = Rack::MockRequest.new(Padrino.application).get('/', 'HTTP_HOST' => 'padrino.org')
    assert res.not_found?

    res = Rack::MockRequest.new(Padrino.application).get('/none', 'HTTP_HOST' => 'foo.padrino.org')
    assert res.not_found?

    res = Rack::MockRequest.new(Padrino.application).get('/foo', 'HTTP_HOST' => 'bar.padrino.org')
    assert res.ok?

    res = Rack::MockRequest.new(Padrino.application).get('/foo/', 'HTTP_HOST' => 'bar.padrino.org')
    assert res.ok?
  end

  it 'should keep the same environment object' do
    app = lambda do |env|
      env['path'] = env['PATH_INFO']
      [200, { 'Content-Type' => 'text/plain' }, ['']]
    end

    map = Padrino::Router.new(
      { path: '/bar',     to: app },
      { path: '/foo/bar', to: app },
      { path: '/foo',     to: app }
    )

    env = Rack::MockRequest.env_for('/bar/foo')
    map.call(env)
    assert_equal '/foo', env['path']
  end

  describe 'when a request passes from one app to the next' do
    before do
      @first = Class.new(Padrino::Application) do
        disable :raise_errors, :show_exceptions, :dump_errors
        set :cascade, true
        get('/only_first') { 'first' }
      end
      @second = Class.new(Padrino::Application) do
        disable :raise_errors, :show_exceptions, :dump_errors
        set :cascade, true
        not_found { 'second not_found' }
        error(403) { 'second 403' }
        error(RuntimeError) { "second error: #{env['sinatra.error'].message}" }
        get('/halt404') { halt 404 }
        get('/halt403') { halt 403 }
        get('/ok') { 'ok' }
        get('/after_boom') { @boom = true; 'ok' }
        get('/boom') { raise 'boom' }
        after { raise 'after boom' if @boom }
      end
      @router = Padrino::Router.new({ path: '/', to: @first }, { path: '/', to: @second })
    end

    def call(app, path, env = {})
      @env = Rack::MockRequest.env_for(path, env)
      status, _headers, body = app.call(@env)
      text = +''
      body.each { |part| text << part }
      [status, text]
    end

    it 'should run the not_found and error blocks of the next app after a halt' do
      assert_equal [404, 'second not_found'], call(@router, '/halt404')
      assert_nil @env['sinatra.error']
      assert_equal [403, 'second 403'], call(@router, '/halt403')
      assert_nil @env['sinatra.error']
    end

    it 'should answer 500 when an after filter of the next app raises' do
      assert_equal [500, 'second error: after boom'], call(@router, '/after_boom')
      assert_equal 'after boom', @env['sinatra.error'].message
    end

    it 'should leave only the error of the last app in env' do
      assert_equal [200, 'ok'], call(@router, '/ok')
      assert_nil @env['sinatra.error']
      assert_equal [500, 'second error: boom'], call(@router, '/boom')
      assert_equal 'boom', @env['sinatra.error'].message
      assert_equal 404, call(Padrino::Router.new(path: '/', to: @first), '/missing').first
      assert_kind_of Sinatra::NotFound, @env['sinatra.error']
    end

    it 'should keep the error and static file that were in env before the router' do
      outer = RuntimeError.new('outer')
      state = { 'sinatra.error' => outer, 'sinatra.error.params' => { 'a' => '1' }, 'sinatra.static_file' => '/a' }
      %w[/only_first /ok].each do |path|
        assert_equal 200, call(@router, path, state).first
        state.each { |key, value| assert_same value, @env[key], key }
      end
    end

    it 'should call the last app once when a not_found block outside calls the router' do
      runs = 0
      @second.post('/once') { runs += 1; halt 404 }
      router = @router
      outside = Class.new(Sinatra::Base) do
        disable :raise_errors, :show_exceptions, :dump_errors
        not_found { router.call(env) }
      end
      assert_equal 404, call(outside, '/once', method: 'POST').first
      assert_equal 1, runs
    end

    it 'should run the after filters of the next app when the last one was sending a static file' do
      Dir.mktmpdir do |dir|
        File.write("#{dir}/ok", 'file')
        @first.set :static, true
        @first.set :public_folder, dir
        @first.set :cascade, [416]
        filtered = false
        @second.after { filtered = true }

        assert_equal 200, call(@router, '/ok', 'HTTP_RANGE' => 'bytes=100-200').first
        assert filtered
      end
    end
  end

  it 'should clear sinatra.error.params before cascading to the next app' do
    app1 = Class.new(Sinatra::Base) do
      disable :raise_errors, :show_exceptions, :dump_errors
      set :cascade, [404, 500]
      get('/boom/:leaked') { raise 'app1 boom' }
    end

    app2 = Class.new(Padrino::Application) do
      disable :raise_errors, :show_exceptions, :dump_errors
      error(RuntimeError) { params.keys.sort.join(',') }
      get('/boom/:id') { raise 'app2 boom' }
    end

    router = Padrino::Router.new({ path: '/', to: app1 }, { path: '/', to: app2 })
    env = Rack::MockRequest.env_for('/boom/42')
    status, _headers, body = router.call(env)
    assert_equal 500, status
    assert_equal 'id', body.join
    assert_nil env['sinatra.error.params']
  end

  describe 'restoring SCRIPT_NAME and PATH_INFO' do
    it 'should restore SCRIPT_NAME and PATH_INFO so Rack::CommonLogger logs the original mount-root path' do
      app = ->(_env) { [200, { 'content-type' => 'text/plain', 'content-length' => '2' }, ['ok']] }
      router = Padrino::Router.new(path: '/admin', to: app)
      log = StringIO.new
      stack = Rack::CommonLogger.new(router, log)

      env = Rack::MockRequest.env_for('/admin')
      status, _headers, body = stack.call(env)
      body.each {}
      body.close if body.respond_to?(:close)

      assert_equal 200, status
      assert_equal '', env['SCRIPT_NAME']
      assert_equal '/admin', env['PATH_INFO']
      assert_includes log.string, '"GET /admin HTTP/1.1" 200'
    end

    it 'should restore SCRIPT_NAME and PATH_INFO on 404 when wrapped in Rack::Cascade' do
      not_found = ->(_env) { [404, { 'content-type' => 'text/plain', 'x-cascade' => 'pass' }, ['miss']] }
      fallback_env = nil
      fallback = lambda do |env|
        fallback_env = [env['SCRIPT_NAME'], env['PATH_INFO']]
        [200, { 'content-type' => 'text/plain' }, [env['PATH_INFO']]]
      end

      cascade = Rack::Cascade.new([Padrino::Router.new(path: '/admin', to: not_found), fallback])
      res = Rack::MockRequest.new(cascade).get('/admin/missing')

      assert_equal 200, res.status
      assert_equal ['', '/admin/missing'], fallback_env
      assert_equal '/admin/missing', res.body
    end

    it 'should restore SCRIPT_NAME and PATH_INFO when a mounted app raises' do
      boom = ->(_env) { raise 'boom' }
      router = Padrino::Router.new(path: '/admin', to: boom)

      env = Rack::MockRequest.env_for('/admin/boom', 'SCRIPT_NAME' => '/base')
      assert_raises(RuntimeError) { router.call(env) }

      assert_equal '/base', env['SCRIPT_NAME']
      assert_equal '/admin/boom', env['PATH_INFO']
    end

    it 'should restore SCRIPT_NAME, PATH_INFO, and router host for host-based mounts' do
      seen = nil
      app = lambda do |env|
        seen = [env['SCRIPT_NAME'], env['PATH_INFO'], env['padrino.router.host']]
        [200, { 'content-type' => 'text/plain' }, ['ok']]
      end
      router = Padrino::Router.new(path: '/admin', host: 'admin.example.org', to: app)

      env = Rack::MockRequest.env_for('/admin/users', 'HTTP_HOST' => 'admin.example.org', 'SCRIPT_NAME' => '/base')
      status, = router.call(env)

      assert_equal 200, status
      assert_equal ['/base/admin', '/users', '^admin\.example\.org$'], seen
      assert_equal '/base', env['SCRIPT_NAME']
      assert_equal '/admin/users', env['PATH_INFO']
      assert_nil env['padrino.router.host']
    end

    it 'should restore SCRIPT_NAME and PATH_INFO after cascading over several mounted apps' do
      seen = []
      first = lambda do |env|
        seen << [:first, env['SCRIPT_NAME'], env['PATH_INFO']]
        [404, { 'content-type' => 'text/plain' }, ['']]
      end
      second = lambda do |env|
        seen << [:second, env['SCRIPT_NAME'], env['PATH_INFO']]
        [404, { 'content-type' => 'text/plain' }, ['']]
      end
      third = lambda do |env|
        seen << [:third, env['SCRIPT_NAME'], env['PATH_INFO']]
        [200, { 'content-type' => 'text/plain' }, ['found']]
      end
      router = Padrino::Router.new(
        { path: '/admin/items', to: first },
        { path: '/admin', to: second },
        { path: '/admin', to: third }
      )

      env = Rack::MockRequest.env_for('/admin/items')
      status, _headers, body = router.call(env)

      assert_equal 200, status
      assert_equal ['found'], body
      assert_equal [
        [:first, '/admin/items', '/'],
        [:second, '/admin', '/items'],
        [:third, '/admin', '/items']
      ], seen
      assert_equal '', env['SCRIPT_NAME']
      assert_equal '/admin/items', env['PATH_INFO']
    end

    it 'should restore SCRIPT_NAME and PATH_INFO before a streaming or hijacked body reads env later' do
      in_call = nil
      in_stream = nil
      in_hijack = nil
      app = lambda do |env|
        in_call = [env['SCRIPT_NAME'], env['PATH_INFO']]
        hijack = ->(_io) { in_hijack = [env['SCRIPT_NAME'], env['PATH_INFO']] }
        body = Enumerator.new do |yielder|
          in_stream = [env['SCRIPT_NAME'], env['PATH_INFO']]
          yielder << 'chunk'
        end
        [200, { 'content-type' => 'text/plain', 'rack.hijack' => hijack }, body]
      end
      router = Padrino::Router.new(path: '/admin', to: app)

      env = Rack::MockRequest.env_for('/admin/stream')
      status, headers, body = router.call(env)
      chunks = []
      body.each { |c| chunks << c }
      headers['rack.hijack'].call(nil)

      assert_equal 200, status
      assert_equal ['chunk'], chunks
      assert_equal ['/admin', '/stream'], in_call
      assert_equal ['', '/admin/stream'], in_stream
      assert_equal ['', '/admin/stream'], in_hijack
      assert_equal '', env['SCRIPT_NAME']
      assert_equal '/admin/stream', env['PATH_INFO']
    end

    it 'should restore SCRIPT_NAME and PATH_INFO at each level for sub-mounted routers' do
      in_app = nil
      after_inner = nil
      app = lambda do |env|
        in_app = [env['SCRIPT_NAME'], env['PATH_INFO']]
        [200, { 'content-type' => 'text/plain' }, ['ok']]
      end
      inner = Padrino::Router.new(path: '/admin', to: app)
      middle = lambda do |env|
        res = inner.call(env)
        after_inner = [env['SCRIPT_NAME'], env['PATH_INFO']]
        res
      end
      outer = Padrino::Router.new(path: '/v1', to: middle)

      env = Rack::MockRequest.env_for('/v1/admin/posts')
      status, = outer.call(env)

      assert_equal 200, status
      assert_equal ['/v1/admin', '/posts'], in_app
      assert_equal ['/v1', '/admin/posts'], after_inner
      assert_equal '', env['SCRIPT_NAME']
      assert_equal '/v1/admin/posts', env['PATH_INFO']
    end
  end
end
