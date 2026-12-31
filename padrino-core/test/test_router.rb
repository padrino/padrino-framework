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

  it 'should match a host on any port, unless the host names one' do
    echo = ->(name) { ->(_env) { [200, {}, [name]] } }
    router = Padrino::Router.new do
      map(path: '/', to: echo['ported'], host: 'shop.org:4000')
      map(path: '/', to: echo['shop'], host: 'Shop.org')
      map(path: '/', to: echo['ipv6'], host: '[::1]')
      map(path: '/', to: echo['other'])
    end
    expected = {
      'shop.org' => 'shop', 'shop.org:3000' => 'shop', 'SHOP.ORG:80' => 'shop', 'shop.org:4000' => 'ported', '[::1]' => 'ipv6', '[::1]:3000' => 'ipv6',
      'shop.org:' => 'other', 'shop.org:x' => 'other', 'shop.org.evil.org' => 'other', 'my.shop.org' => 'other', 'shopxorg' => 'other', "shop.org\nx" => 'other'
    }
    answers = expected.keys.to_h { |host| [host, Rack::MockRequest.new(router).get('/', 'HTTP_HOST' => host).body] }
    assert_equal expected, answers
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

  it 'should compare a host: Regexp that has non-ASCII characters with the bytes of the header' do
    app = Class.new(Padrino::Application) do
      get('/ok') { 'ok' }
    end

    router = Padrino::Router.new({ path: '/', to: app, host: /café\.example/ })
    status_bad, = router.call(Rack::MockRequest.env_for('/ok', 'HTTP_HOST' => "caf\xFF.example".b))
    assert_equal 404, status_bad

    status_utf8, _headers, body_utf8 = router.call(Rack::MockRequest.env_for('/ok', 'HTTP_HOST' => "caf\xC3\xA9.example".b))
    assert_equal 200, status_utf8
    assert_equal 'ok', body_utf8.join
  end
end
