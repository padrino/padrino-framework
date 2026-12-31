require_relative 'helper'
require 'tmpdir'
require 'fileutils'

class FooError < RuntimeError; end

class RegexpLookAlike
  # RegexpLookAlike#to_s, RegexpLookAlike#names and MatchData#names must be defined.
  class MatchData
    def captures
      %w[this is a test]
    end

    def names
      %w[one two three four]
    end
  end

  def names
    %w[one two three four]
  end

  def to_s
    '/this/is/a/test/'
  end

  def match(string)
    ::RegexpLookAlike::MatchData.new if string == '/this/is/a/test/'
  end
end

describe 'Routing' do
  before do
    Padrino.clear!
    ENV['RACK_BASE_URI'] = nil
  end

  it 'should serve static files with simple cache control' do
    mock_app do
      set :static_cache_control, :public
      set :public_folder, __dir__
    end
    get "/#{File.basename(__FILE__)}"
    assert headers.key?('Cache-Control')
    assert_equal headers['Cache-Control'], 'public'
  end # static simple

  it 'should serve static files with cache control and max_age' do
    mock_app do
      set :static_cache_control, [:public, :must_revalidate, { max_age: 300 }]
      set :public_folder, __dir__
    end
    get "/#{File.basename(__FILE__)}"
    assert headers.key?('Cache-Control')
    assert_equal headers['Cache-Control'], 'public, must-revalidate, max-age=300'
  end # static max_age

  it 'should render static files with custom status via options' do
    mock_app do
      set :static, true
      set :public_folder, __dir__

      post '/*' do
        static!(status: params[:status])
      end
    end

    post "/#{File.basename(__FILE__)}?status=422"
    assert_equal response.status, 422
    assert_equal File.size(__FILE__).to_s, response['Content-Length']
    assert_includes response.headers, 'Last-Modified'
  end

  it 'should not serve files from sibling folders sharing the public folder prefix' do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(["#{dir}/public", "#{dir}/public_bak"])
      File.write("#{dir}/public/visible.txt", 'visible')
      File.write("#{dir}/public_bak/secret.txt", 'secret')
      mock_app do
        set :public_folder, "#{dir}/public"
        get('/*') { 'not found' }
      end
      get '/visible.txt'
      assert_equal 'visible', body
      get '/%2e%2e/public_bak/secret.txt'
      assert_equal 'not found', body
      get '/visible.txt%00.png'
      assert_equal 'not found', body
    end
  end

  it 'should keep a plus sign in static file paths' do
    Dir.mktmpdir do |tmp|
      dir = "#{tmp}/\u00fcber"
      FileUtils.mkdir_p(["#{dir}/public", "#{dir}/public_bak"])
      File.write("#{dir}/public/a+b.txt", 'plus')
      File.write("#{dir}/public/c d.txt", 'space')
      File.write("#{dir}/public/caf\u00e9.txt", 'cafe')
      File.write("#{dir}/public_bak/secret.txt", 'secret')
      mock_app do
        set :public_folder, "#{dir}/public"
        get('/*') { 'not found' }
      end
      get '/a+b.txt'
      assert_equal 'plus', body
      get '/a%2Bb.txt'
      assert_equal 'plus', body
      get '/c%20d.txt'
      assert_equal 'space', body
      get '/c+d.txt'
      assert_equal 'not found', body
      get '/caf%C3%A9.txt'
      assert_equal 'cafe', body
      get '/%2e%2e/public_bak/secret.txt'
      assert_equal 'not found', body
      get '/a+b.txt%00.png'
      assert_equal 'not found', body
    end
  end

  it 'should keep a plus sign in static file paths of an app mounted under a sub-path' do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p("#{dir}/public")
      File.write("#{dir}/public/a+b.txt", 'plus')
      File.write("#{dir}/public/c d.txt", 'space')
      mock_app do
        set :public_folder, "#{dir}/public"
        get('/*') { 'not found' }
      end
      mounted = Rack::Builder.app(@app) { |inner| map('/blog') { run inner } }
      request = Rack::MockRequest.new(mounted)
      assert_equal 'plus', request.get('/blog/a+b.txt').body
      assert_equal 'not found', request.get('/blog/c+d.txt').body
      assert_equal 'space', request.get('/blog/c%20d.txt').body
    end
  end

  it 'should decode static file paths without replacing invalid UTF-8' do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p("#{dir}/public")
      File.write("#{dir}/public/visible.txt", 'visible')
      File.write("#{dir}/public/\u{FFFD}.txt", 'replacement')
      mock_app do
        set :public_folder, "#{dir}/public"
        get('/*') { 'not found' }
      end
      get '/%76isible.txt'
      assert_equal 'visible', body
      get '/%EF%BF%BD.txt'
      assert_equal 'replacement', body
      get '/%ff.txt'
      assert_equal 404, status
    end
  end

  describe 'decode_path' do
    it 'decodes %XX escapes and keeps a plus sign' do
      assert_equal '/posts/1', Padrino::Routing.decode_path('/posts/1')
      assert_equal '/posts', Padrino::Routing.decode_path('/%70osts')
      assert_equal '/a/b', Padrino::Routing.decode_path('/a%2Fb')
      assert_equal '/a/b', Padrino::Routing.decode_path('/a%2fb')
      assert_equal '/../report', Padrino::Routing.decode_path('/%2e%2e/report')
      assert_equal '/a+b', Padrino::Routing.decode_path('/a+b')
      assert_equal '/a b', Padrino::Routing.decode_path('/a%20b')
      assert_equal '/a%zz', Padrino::Routing.decode_path('/a%zz')
    end

    it 'returns UTF-8 for encoded non-ASCII characters, whatever the input encoding' do
      ['/caf%C3%A9', '/caf%C3%A9'.b].each do |path|
        decoded = Padrino::Routing.decode_path(path)
        assert_equal '/café', decoded
        assert_equal Encoding::UTF_8, decoded.encoding
        assert decoded.valid_encoding?
      end
    end

    it 'keeps invalid UTF-8 byte for byte' do
      decoded = Padrino::Routing.decode_path('/%ff')
      assert_equal Encoding::UTF_8, decoded.encoding
      refute decoded.valid_encoding?
      assert_equal "/\xFF".b, decoded.b
    end

    it 'decodes an empty path to an empty UTF-8 string' do
      decoded = Padrino::Routing.decode_path('')
      assert_equal '', decoded
      assert_equal Encoding::UTF_8, decoded.encoding
    end

    it 'returns a new string and leaves its argument untouched' do
      frozen = '/%70osts'.freeze
      assert_equal '/posts', Padrino::Routing.decode_path(frozen)

      path = '/caf%C3%A9'.b
      decoded = Padrino::Routing.decode_path(path)
      refute_same path, decoded
      assert_equal '/caf%C3%A9', path
      assert_equal Encoding::ASCII_8BIT, path.encoding

      plain = +'/posts'
      refute_same plain, Padrino::Routing.decode_path(plain)
    end
  end

  describe 'decode_route_path' do
    it 'decodes like decode_path but keeps an encoded slash inside its segment' do
      assert_equal '/posts/1', Padrino::Routing.decode_route_path('/%70osts/1')
      assert_equal '/posts%2F1', Padrino::Routing.decode_route_path('/posts%2F1')
      assert_equal '/posts%2F1', Padrino::Routing.decode_route_path('/posts%2f1')
      assert_equal '%2F%2F', Padrino::Routing.decode_route_path('%2f%2F')
      assert_equal '/a+b/c d', Padrino::Routing.decode_route_path('/a+b/c%20d')
      assert_equal '/../x', Padrino::Routing.decode_route_path('/%2e%2e/x')
      assert_equal '/%2F', Padrino::Routing.decode_route_path('/%252F')
      assert_equal '/a%zz', Padrino::Routing.decode_route_path('/a%zz')
    end

    it 'returns UTF-8, keeps invalid UTF-8 byte for byte and leaves its argument untouched' do
      decoded = Padrino::Routing.decode_route_path('/caf%C3%A9%2F%ff'.b.freeze)
      assert_equal Encoding::UTF_8, decoded.encoding
      refute decoded.valid_encoding?
      assert_equal "/caf\xC3\xA9%2F\xFF".b, decoded.b
      assert_equal "/caf\u00e9", Padrino::Routing.decode_route_path('/caf%C3%A9')

      path = "/caf\u00e9/%70".b
      Padrino::Routing.decode_route_path(path)
      assert_equal "/caf\u00e9/%70".b, path
      assert_equal Encoding::ASCII_8BIT, path.encoding
      assert_equal Encoding::UTF_8, Padrino::Routing.decode_route_path('').encoding
    end

    it 'is the form the router matches' do
      mock_app do
        get('/posts/:id') { "post #{params[:id]}" }
        get('/:page') { "page #{params[:page]}" }
      end
      { '/posts/1' => 'post 1', '/%70osts/1' => 'post 1', '/posts%2F1' => 'page posts/1', '/posts%2f1' => 'page posts/1' }.each do |path, expected|
        get path
        assert_equal expected, body, path
      end
    end
  end

  describe 'path_forms' do
    it 'lists the router form, the full decode and the form route params receive' do
      assert_equal ['/posts'], Padrino::Routing.path_forms('/%70osts')
      assert_equal ['/a%2Fb', '/a/b'], Padrino::Routing.path_forms('/a%2fb')
      assert_equal ['/files%2Freport', '/files/report'], Padrino::Routing.path_forms('/files%252Freport')
      assert_equal ['/x%41', '/xA'], Padrino::Routing.path_forms('/x%2541')
      assert_equal ["/\u{FFFD}"], Padrino::Routing.path_forms('/%ff')
    end
  end

  it 'should ignore trailing delimiters for basic route' do
    mock_app do
      get('/foo') { 'okey' }
      get(:test) { 'tester' }
    end
    get '/foo'
    assert_equal 'okey', body
    get '/foo/'
    assert_equal 'okey', body
    get '/test'
    assert_equal 'tester', body
    get '/test/'
    assert_equal 'tester', body
  end

  it 'should recognize route even if paths are duplicated' do
    mock_app do
      get(:index) {}
      get(:index, with: :id) {}
      get(:index, with: :id, provides: :json) {}
    end
    assert_equal '/', @app.url_for(:index)
    assert_equal '/1234', @app.url_for(:index, id: '1234')
    assert_equal '/1234.json?baz=baz', @app.url_for(:index, id: '1234', format: 'json', baz: 'baz')
  end

  it 'should recognize route even if paths are duplicated, in reverse order' do
    mock_app do
      get(:index, with: :id, provides: :json) {}
      get(:index, with: :id) {}
      get(:index) {}
    end
    assert_equal '/', @app.url_for(:index)
    assert_equal '/1234', @app.url_for(:index, id: '1234')
    assert_equal '/1234.json?baz=baz', @app.url_for(:index, id: '1234', format: 'json', baz: 'baz')
  end

  it 'should fail with unrecognized route exception when not found' do
    mock_app do
      get(:index) { 'okey' }
    end
    get @app.url_for(:index)
    assert_equal 'okey', body
    assert_raises(Padrino::Routing::UnrecognizedException) do
      get @app.url_for(:fake)
    end
  end

  it 'should fail with unrecognized route exception when namespace is invalid' do
    mock_app do
      controller :foo_bar do
        get(:index) { 'okey' }
        get(:test_baz) { 'okey' }
      end
    end
    assert_equal '/foo_bar', @app.url_for(:foo_bar, :index)
    assert_raises(Padrino::Routing::UnrecognizedException) do
      get @app.url_for(:foo, :bar, :index)
    end
    assert_raises(Padrino::Routing::UnrecognizedException) do
      get @app.url_for(:foo, :bar_index)
    end
    assert_equal '/foo_bar/test_baz', @app.url_for(:foo_bar, :test_baz)
    assert_raises(Padrino::Routing::UnrecognizedException) do
      get @app.url_for(:foo_bar, :test, :baz)
    end
    assert_raises(Padrino::Routing::UnrecognizedException) do
      get @app.url_for(:foo, :bar_test, :baz)
    end
    assert_raises(Padrino::Routing::UnrecognizedException) do
      get @app.url_for(:foo, :bar_test_baz)
    end
  end

  it 'should not take a query value named captures as the route captures' do
    mock_app do
      get('/u/:id') { |id| "id=#{id}" }
      get('/n/:id') { "n=#{params[:id]}" }
      get(%r{/r/(\d+)}) { |num| "r=#{num}:#{params[:captures].inspect}" }
      get(%r{/nr/(?<id>\d+)}) { |id| "nr=#{id}" }
    end
    get '/u/5?captures[]=7'
    assert_equal 'id=5', body
    get '/n/5?captures[]=7'
    assert_equal 'n=5', body
    get '/r/5?captures[]=7'
    assert_equal 'r=5:["5"]', body
    get '/nr/5?captures[]=7'
    assert_equal 'nr=5', body
  end

  it 'should not pass a query list as an optional capture the path left empty' do
    mock_app do
      get(:posts, map: '/posts(/:page)?') { |page| "page=#{page.inspect}:#{params[:page].inspect}" }
      get('/items/?:id?') { |id| "id=#{id.inspect}" }
      get('/two(/:a)?(/:b)?') { |a, b| "a=#{a.inspect} b=#{b.inspect}" }
      get(%r{/rx(?:/(?<id>\d+))?}) { |id| "rx=#{id.inspect}" }
      get('/files/*') { |path| "path=#{path.inspect}" }
      controller :shop do
        get(:index, with: :'id?') { |id| "shop=#{id.inspect}" }
      end
    end

    get '/posts?page[]=1&page[]=2'
    assert_equal 200, status
    assert_equal 'page=nil:["1", "2"]', body
    get '/posts?page[][]=1&page[][]=2'
    assert_equal 'page=nil:[["1"], ["2"]]', body
    get '/posts?page=3'
    assert_equal 'page="3":"3"', body
    get '/posts/2?page[]=1&page[]=2'
    assert_equal 'page="2":"2"', body
    get '/posts'
    assert_equal 'page=nil:nil', body

    get '/items?id[]=1&id[]=2'
    assert_equal 'id=nil', body
    get '/two?a[]=1&a[]=2&b=3'
    assert_equal 'a=nil b="3"', body
    get '/rx?id[]=1&id[]=2'
    assert_equal 'rx=nil', body
    get '/rx/7?id[]=1&id[]=2'
    assert_equal 'rx="7"', body
    get '/shop/?id[]=1&id[]=2'
    assert_equal 'shop=nil', body
    get '/files/a/b?splat[]=x'
    assert_equal 'path="a/b"', body
  end

  it 'should pass a single value of the query or the body as an optional capture the path left empty' do
    reader = Struct.new(:app) do
      def call(env)
        env.update('rack.request.form_hash' => JSON.parse(env['rack.input'].read), 'rack.request.form_input' => env['rack.input'])
        app.call(env)
      end
    end
    mock_app do
      use reader
      post('/items(/:id)?') { |id| "id=#{id.inspect}" }
    end

    { '5' => '5', 'false' => 'false', '["a"]' => '"a"', '{"a":1}' => { 'a' => 1 }.inspect, '[5,6]' => 'nil', '[]' => 'nil', 'null' => 'nil' }.each do |sent, id|
      post '/items', %({"id":#{sent}}), 'CONTENT_TYPE' => 'application/json'
      assert_equal "id=#{id}", body
    end
    post '/items/7', '{"id":5}', 'CONTENT_TYPE' => 'application/json'
    assert_equal 'id="7"', body
  end

  it 'should accept regexp routes' do
    mock_app do
      get(%r{/fob|/baz}) { 'regexp' }
      get('/foo')        { 'str' }
      get %r{/([0-9]+)/} do |num|
        "Your lucky number: #{num} #{params[:captures].first}"
      end
      get %r{/page/([0-9]+)|/} do |num|
        "My lucky number: #{num} #{params[:captures].first}"
      end
    end
    get '/foo'
    assert_equal 'str', body
    get '/fob'
    assert_equal 'regexp', body
    get '/baz'
    assert_equal 'regexp', body
    get '/321/'
    assert_equal 'Your lucky number: 321 321', body
    get '/page/99'
    assert_equal 'My lucky number: 99 99', body
  end

  it 'should ignore trailing slashes' do
    mock_app do
      get(%r{/trailing}) { 'slash' }
    end
    get '/trailing'
    assert_equal 'slash', body
    get '/trailing/'
    assert_equal 'slash', body
  end

  it 'should accept regexp routes with generate with :generate_with' do
    mock_app do
      get(%r{/fob|/baz}, name: :foo, generate_with: '/fob') { 'regexp' }
    end
    assert_equal '/fob', @app.url(:foo)
  end

  it 'should not change the :generate_with path when adding a fragment' do
    mock_app do
      get(%r{/fob|/baz}, name: :foo, generate_with: '/fob') { 'regexp' }
    end
    assert_equal '/fob#a', @app.url(:foo, fragment: 'a')
    assert_equal '/fob', @app.url(:foo)
  end

  it 'should parse routes with question marks' do
    mock_app do
      get('/foo/?') { 'okey' }
      post('/unauthenticated/?') { 'no access' }
    end
    get '/foo'
    assert_equal 'okey', body
    get '/foo/'
    assert_equal 'okey', body
    post '/unauthenticated'
    assert_equal 'no access', body
    post '/unauthenticated/'
    assert_equal 'no access', body
  end

  it 'should parse routes that are encoded' do
    mock_app do
      get('/щч') { 'success!' }
    end
    get("/#{CGI.escape('щч')}")
    assert_equal 'success!', body
  end

  it 'should keep a plus sign in the path as is' do
    mock_app do
      get('/tags/c++') { 'cpp' }
      get(:show, map: '/items/:id') { params[:id] }
    end
    get('/tags/c++')
    assert_equal 'cpp', body
    get('/items/a+b')
    assert_equal 'a+b', body
    get(@app.url(:show, id: 'a+b'))
    assert_equal 'a+b', body
    get('/items/a%20b')
    assert_equal 'a b', body
    get('/items/a%2Bb')
    assert_equal 'a+b', body
    get('/tags/c%2B%2B')
    assert_equal 'cpp', body
  end

  it 'should give 404 for a path that decodes to a newline' do
    mock_app do
      get('/files/*path') { "file #{params[:path].inspect}" }
      get(%r{/rx/(.+)}) { "rx #{params[:captures].first.inspect}" }
      get('/names/:name') { "name #{params[:name].inspect}" }
      post('/names/:name') { "posted #{params[:name].inspect}" }
    end
    request = Rack::MockRequest.new(Padrino::Router.new({ path: '/blog', to: @app }, { path: '/', to: @app }))
    ['', '/blog'].each do |mount|
      ['/files/a%0Ab', '/files/a%250Ab', '/rx/a%0Ab', '/rx/a%250Ab', '/names/a%0A', '/names/a%0a', '/names/a%250A', '/names/%0A/'].each do |path|
        assert_equal 404, request.get("#{mount}#{path}").status, "#{mount}#{path}"
      end
      assert_equal 404, request.post("#{mount}/names/a%0A").status, mount
      { '/files/a%09b' => 'file "a\tb"', '/rx/a%0Db' => 'rx "a\rb"', '/names/a%00' => 'name "a\u0000"',
        '/names/a%7F' => 'name "a\u007F"', '/names/a%250D' => 'name "a%0D"' }.each do |path, served|
        assert_equal served, request.get("#{mount}#{path}").body, "#{mount}#{path}"
      end
    end
  end

  it 'should give 404 for a path with a raw newline' do
    mock_app do
      get('/names/:name') { 'name' }
    end
    ["/names/a\nb", "/names/a\n"].each do |path|
      env = Rack::MockRequest.env_for('/')
      env['PATH_INFO'] = path
      assert_equal 404, @app.call(env)[0], path.inspect
    end
  end

  it 'should cascade a path with a control character to the next app at the same mount' do
    first = mock_app do
      before('/admin') { halt 401, 'first' }
      get('/admin') { 'admin' }
    end
    second = mock_app do
      get('/files/:name') { "file #{params[:name].inspect}" }
    end
    request = Rack::MockRequest.new(Padrino::Router.new({ path: '/', to: first }, { path: '/', to: second }))
    assert_equal 'file "a\tb"', request.get('/files/a%09b').body
    assert_equal 404, request.get('/files/a%0Ab').status
    assert_equal 401, request.get('/admin').status
  end

  it 'should match the whole path, not up to a trailing newline' do
    mock_app do
      before('/staff') { halt 403, 'filtered' }
      get('/staff') { 'staff' }
      get('/files/*path') { "file #{params[:path]}" }
      get('/names/:name') { "name #{params[:name].inspect}" }
      get(:lazy_id, map: '/u/:id', id: %r{[^/]+?}) { "u #{params[:id].inspect}" }
      get(%r{/lazy/([^/]+?)(?:\.(json))?}) { "lazy #{params[:captures].first.inspect}" }
      get(%r{/rx}) { 'rx' }
    end
    ['/staff%0A', '/staff%0A/', '/files/a%0A', '/x%0A/rx', '/rx%0A', '/names/a%0A', '/names/a%250A',
     '/u/a%0A', '/lazy/a%0A', '/lazy/a%0a'].each do |path|
      get path
      assert_equal 404, status, path
    end
    get '/staff'
    assert_equal [403, 'filtered'], [status, body]
    get '/files/a/b'
    assert_equal 'file a/b', body
    get '/rx'
    assert_equal 'rx', body
    get '/names/a%09'
    assert_equal 'name "a\t"', body
    get '/lazy/a.json'
    assert_equal 'lazy "a"', body
  end

  it 'should not find a route for a path that does not decode to valid UTF-8' do
    mock_app do
      get('/') { 'root' }
      get("/caf\u00e9") { 'cafe' }
      get(:show, map: '/items/:id') { params[:id] }
    end
    { '' => Padrino::Router.new(path: '/', to: @app), '/blog' => Padrino::Router.new(path: '/blog', to: @app) }.each do |prefix, app|
      # Set PATH_INFO directly: Rack::MockRequest refuses to parse a malformed escape such as '%zz'.
      request = lambda do |path|
        env = Rack::MockRequest.env_for('/')
        env['PATH_INFO'] = "#{prefix}#{path}"
        status, _headers, body = app.call(env)
        [status, body.to_enum.to_a.join]
      end
      ['/%ff.txt', '/a%80', '/items/%ff', '/items/%c0%ae%c0%ae', '/a%zz', '/items/%'].each do |path|
        assert_equal 404, request.call(path)[0], "#{prefix}#{path}"
      end
      assert_equal [200, 'root'], request.call('/')
      assert_equal [200, 'cafe'], request.call('/caf%C3%A9')
      assert_equal [200, "caf\u00e9"], request.call('/items/caf%C3%A9')
      assert_equal [200, 'a+b'], request.call('/items/a+b')
    end
  end

  it 'should keep path params UTF-8 regardless of default_external' do
    mock_app { get(:show, map: '/items/:id') { params[:id] == 'щ' ? 'ok' : "bad #{params[:id].encoding}" } }
    old_verbose = $VERBOSE
    old_encoding = Encoding.default_external
    $VERBOSE = nil
    Encoding.default_external = 'ISO-8859-1'
    get '/items/%D1%89'
    assert_equal 'ok', body
  ensure
    Encoding.default_external = old_encoding
    $VERBOSE = old_verbose
  end

  it 'should parse routes that include encoded slash' do
    mock_app do
      get('/:drive_alias/:path', path: /.*/) do
        "Show #{params[:drive_alias]} and #{params[:path]}"
      end
    end
    get('/drive%2Ffoo/some/path')
    assert_equal 'Show drive/foo and some/path', body
  end

  it 'should encode params using UTF-8' do
    mock_app do
      get('/:foo') { params[:foo].encoding.name }
    end
    get '/bar'
    assert_equal 'UTF-8', body
  end

  it 'should match correctly similar paths' do
    mock_app do
      get('/my/:foo_id') { params[:foo_id] }
      get('/my/:bar_id/bar') { params[:bar_id] }
    end
    get '/my/1'
    assert_equal '1', body
    get '/my/2/bar'
    assert_equal '2', body
  end

  it 'should match user agents' do
    mock_app do
      get('/main', agent: /IE/) { 'hello IE' }
      get('/main') { 'hello' }
    end
    get '/main'
    assert_equal 'hello', body
    get '/main', {}, { 'HTTP_USER_AGENT' => 'This is IE' }
    assert_equal 'hello IE', body
  end

  it 'should match a user agent given as a String exactly' do
    mock_app do
      get('/main', agent: 'Exact Agent') { 'exact' }
      get('/main') { 'hello' }
    end
    get '/main', {}, { 'HTTP_USER_AGENT' => 'Exact Agent' }
    assert_equal 'exact', body
    get '/main', {}, { 'HTTP_USER_AGENT' => 'Exact Agent 2' }
    assert_equal 'hello', body
    get '/main'
    assert_equal 'hello', body
  end

  it 'should match hosts' do
    mock_app do
      get(:index, host: 'admin.example.com') { 'admin' }
      get(:index) { 'public' }
      get('/api', host: /\Aapi\./) { 'api' }
    end
    get '/', {}, 'HTTP_HOST' => 'admin.example.com'
    assert_equal 'admin', body
    get '/', {}, 'HTTP_HOST' => 'admin.example.com:3000'
    assert_equal 'admin', body
    get '/', {}, 'HTTP_HOST' => 'www.example.com'
    assert_equal 'public', body
    get '/', {}, 'HTTP_HOST' => 'sub.admin.example.com'
    assert_equal 'public', body
    get '/api', {}, 'HTTP_HOST' => 'api.example.com'
    assert_equal 'api', body
    get '/api', {}, 'HTTP_HOST' => 'www.example.com'
    assert_equal 404, status
  end

  it 'should match a host given in any case, or one of an Array of hosts' do
    mock_app do
      get(:index, host: 'admin.example.com') { 'admin' }
      get('/api', host: ['api.example.com', /\Aapi\d\./]) { 'api' }
      get(:index) { 'public' }
    end
    get '/', {}, 'HTTP_HOST' => 'Admin.Example.COM'
    assert_equal 'admin', body
    get '/api', {}, 'HTTP_HOST' => 'api.example.com'
    assert_equal 'api', body
    get '/api', {}, 'HTTP_HOST' => 'api2.example.com'
    assert_equal 'api', body
    get '/api', {}, 'HTTP_HOST' => 'www.example.com'
    assert_equal 404, status
  end

  it 'should match hosts given to a controller, without running its filters for other hosts' do
    mock_app do
      controller :admin, map: '/', conditions: { host: 'admin.example.com' } do
        before { response['x-admin'] = 'ran' }
        get(:index) { 'admin' }
      end
      get(:index) { 'public' }
    end
    get '/', {}, 'HTTP_HOST' => 'admin.example.com'
    assert_equal 'admin', body
    assert_equal 'ran', response['x-admin']
    get '/', {}, 'HTTP_HOST' => 'www.example.com'
    assert_equal 'public', body
    assert_nil response['x-admin']
  end

  it 'should use regex for parts of a route' do
    mock_app do
      get('/main/:id', id: /\d+/) { "hello #{params[:id]}" }
    end
    get '/main/123'
    assert_equal 'hello 123', body
    get '/main/asd'
    assert_equal 404, status
  end

  it 'should parse params when use regex for parts of a route' do
    mock_app do
      post :index, with: %i[foo bar], bar: /.+/ do
        "show #{params[:foo]}"
      end

      get :index, map: '/mystuff/:a_id/boing/:boing_id' do
        "show #{params[:a_id]} and #{params[:boing_id]}"
      end
    end
    get '/mystuff/5/boing/2'
    assert_equal 'show 5 and 2', body
  end

  it 'should not generate overlapping head urls' do
    app = mock_app do
      get('/main') { 'hello' }
      post('/main') { 'hello' }
    end
    assert_equal 3, app.routes.size, 'should generate GET, HEAD and PUT'
    assert_equal 'GET',  app.routes[0].request_methods.first
    assert_equal 'HEAD', app.routes[1].request_methods.first
    assert_equal 'POST', app.routes[2].request_methods.first
  end

  it 'should generate basic urls' do
    mock_app do
      get(:foo) { '/foo' }
      get(:foo, with: :id) { |id| "/foo/#{id}" }
      get(%i[foo id]) { |id| "/foo/#{id}" }
      get(:hash, with: :id) { url(:hash, id: 1) }
      get(:anchor) { url(:anchor, anchor: 'comments') }
      get(:fragment) { url(:anchor, fragment: 'comments') }
      get(:fragment2) { url(:anchor, fragment: :comments) }
      get(:gangsta) { url(:gangsta, foo: { bar: :baz }, hoge: :fuga) }
      get(%i[hash id]) { url(:hash, id: 1) }
      get(:array, with: :id) { url(:array, 23) }
      get(%i[array id]) { url(:array, 23) }
      get(:hash_with_extra, with: :id) { url(:hash_with_extra, id: 1, query: 'string') }
      get(%i[hash_with_extra id]) { url(:hash_with_extra, id: 1, query: 'string') }
      get(:array_with_extra, with: :id) { url(:array_with_extra, 23, query: 'string') }
      get(%i[array_with_extra id]) { url(:array_with_extra, 23, query: 'string') }
      get('/old-bar/:id') { params[:id] }
      post(:mix, map: '/mix-bar/:id') { params[:id] }
      get(:mix, map: '/mix-bar/:id') { params[:id] }
      get(:foo, '', with: :id) { |id| "/#{id}" }
      post(:foo, '', with: :id) { |id| "/#{id}" }
      delete(:drugs, with: [:id, 'destroy']) { |id| "/drugs/#{id}/destroy" }
      delete(:drugs, '', with: [:id, 'destroy']) { |id| "/#{id}/destroy" }
      get(:splatter, '/splatter/*/*') { |_a, _b| url(:splatter, splat: %w[123 456]) }
    end
    get '/foo'
    assert_equal '/foo', body
    get '/foo/123'
    assert_equal '/foo/123', body
    get '/hash/2'
    assert_equal '/hash/1', body
    get '/anchor'
    assert_equal '/anchor#comments', body
    get '/fragment'
    assert_equal '/anchor#comments', body
    get '/fragment2'
    assert_equal '/anchor#comments', body
    get '/array/23'
    assert_equal '/array/23', body
    get '/hash_with_extra/1'
    assert_equal '/hash_with_extra/1?query=string', body
    get '/array_with_extra/23'
    assert_equal '/array_with_extra/23?query=string', body
    get '/old-bar/3'
    assert_equal '3', body
    post '/mix-bar/4'
    assert_equal '4', body
    get '/mix-bar/4'
    assert_equal '4', body
    get '/123'
    assert_equal '/123', body
    post '/123'
    assert_equal '/123', body
    delete '/drugs/123/destroy'
    assert_equal '/drugs/123/destroy', body
    delete '/123/destroy'
    assert_equal '/123/destroy', body
    get '/gangsta'
    assert_equal '/gangsta?foo%5Bbar%5D=baz&hoge=fuga', body
    get '/splatter/123/456'
    assert_equal '/splatter/123/456', body
  end

  it 'should generate url with format' do
    mock_app do
      get(:a, provides: :any) { url(:a, format: :json) }
      get(:b, provides: :js) { url(:b, format: :js) }
      get(:c, provides: %i[js json]) { url(:c, format: :json) }
      get(:d, provides: %i[html js]) { url(:d, format: :js, foo: :bar) }
    end
    get '/a.js'
    assert_equal '/a.json', body
    get '/b.js'
    assert_equal '/b.js', body
    get '/b.ru'
    assert_equal 404, status
    get '/c.js'
    assert_equal '/c.json', body
    get '/c.json'
    assert_equal '/c.json', body
    get '/c.ru'
    assert_equal 404, status
    get '/d'
    assert_equal '/d.js?foo=bar', body
    get '/d.js'
    assert_equal '/d.js?foo=bar', body
    get '/e.xml'
    assert_equal 404, status
  end

  it 'should generate absolute urls' do
    mock_app do
      get(:hash, with: :id) { absolute_url(:hash, id: 1) }
    end
    get '/hash/2'
    assert_equal 'http://example.org/hash/1', body
    get 'https://example.org/hash/2'
    assert_equal 'https://example.org/hash/1', body
  end

  it 'should generate absolute urls from stringified keys' do
    mock_app do
      get(:hash, with: :id) { absolute_url(:hash, 'id' => 1) }
    end
    get '/hash/2'
    assert_equal 'http://example.org/hash/1', body
  end

  it 'should generate proper absolute urls for mounted apps' do
    class Test < Padrino::Application
      get :foo do
        absolute_url(:foo, id: 1)
      end
    end
    Padrino.mount('Test').to('/test')
    @app = Padrino.application
    get('/test/foo')
    assert_equal 'http://example.org/test/foo?id=1', body
  end

  it 'should generate UTF-8 urls' do
    mock_app do
      set :uri_root, '/app'
      get(:index) { '' }
      get(:show, with: :id) { '' }
    end
    assert_equal Encoding::UTF_8, @app.url(:index).encoding
    assert_equal Encoding::UTF_8, @app.url(:show, id: "caf\u00e9").encoding
    assert_equal Encoding::UTF_8, @app.rebase_url('/foo').encoding
  end

  it 'should rebase simple string urls to app uri_root' do
    mock_app do
      set :uri_root, '/app'
      get(:a) { url('/foo') }
      get(:b) { url('bar') }
      get(:c) { absolute_url('/foo') }
      get(:d, map: '/d/e/f') { absolute_url('bar') }
    end
    get '/a'
    assert_equal '/app/foo', body
    get '/b'
    assert_equal 'bar', body
    get '/c'
    assert_equal 'http://example.org/app/foo', body
    get '/d/e/f'
    assert_equal 'http://example.org/app/d/e/bar', body
  end

  it 'should allow regex url with format' do
    mock_app do
      get(/.*/, provides: :any) { 'regexp' }
    end
    get '/anything'
    assert_equal 'regexp', body
  end

  it 'should answer only registered formats on a provides: :any route' do
    mock_app do
      disable :raise_errors
      error { env['sinatra.error'].class.name }
      get(:a, provides: :any) { content_type.to_s }
      get(:b, provides: %i[html json]) { content_type.to_s }
    end

    get '/a.nosuchext'
    unknown = [status, body]
    ['/a.text%2Fplain', '/a.application%2Fjson', '/a?format=text/plain', '/a?format=a%2Fb', '/a?format=.json'].each do |path|
      get path
      assert_equal unknown, [status, body], path
    end

    %w[json xml html js css txt JSON].each do |format|
      ["/a.#{format}", "/a?format=#{format}"].each do |path|
        get path
        assert_equal [200, format], [status, body], path
        assert_equal Rack::Mime.mime_type(".#{format}"), response.media_type, path
      end
    end
    get '/a'
    assert_equal [200, 'html'], [status, body]
    get '/a', {}, { 'HTTP_ACCEPT' => 'application/json' }
    assert_equal [200, 'json'], [status, body]

    get '/b.json'
    assert_equal [200, 'json'], [status, body]
    ['/b.xml', '/b.text%2Fhtml', '/b?format=text/html'].each do |path|
      get path
      assert_equal 404, status, path
    end
  end

  it 'should pass an unregistered format on a provides: :any route to the next route' do
    mock_app do
      get(:a, provides: :any) { content_type.to_s }
      get('/a.:format') { "next #{params[:format]}" }
    end

    get '/a.text%2Fplain'
    assert_equal [200, 'next text/plain'], [status, body]
    get '/a.json'
    assert_equal [200, 'json'], [status, body]
  end

  it 'should return 406 on an unregistered format on a provides: :any route and flag is set' do
    mock_app do
      enable :treat_format_as_accept
      get(:a, provides: :any) { content_type.to_s }
    end

    ['/a.text%2Fplain', '/a?format=text/plain'].each do |path|
      get path
      assert_equal 406, status, path
    end
    get '/a.json'
    assert_equal [200, 'json'], [status, body]
  end

  it 'should use padrino url method' do
    mock_app do
    end

    assert_equal @app.method(:url).owner, Padrino::Routing::ClassMethods
  end

  it 'should work correctly with sinatra redirects' do
    mock_app do
      get(:index)  { redirect url(:index) }
      get(:google) { redirect 'http://google.com' }
      get('/foo')  { redirect '/bar' }
      get('/bar')  { 'Bar' }
    end

    get '/'
    assert_equal 'http://example.org/', headers['Location']
    get '/google'
    assert_equal 'http://google.com', headers['Location']
    get '/foo'
    assert_equal 'http://example.org/bar', headers['Location']
  end

  it 'should return 406 on Accept-Headers it does not provide' do
    mock_app do
      get(:a, provides: %i[html js]) { content_type }
    end

    get '/a', {}, { 'HTTP_ACCEPT' => 'application/yaml' }
    assert_equal 406, status
  end

  it 'should return 406 on file extensions it does not provide and flag is set' do
    mock_app do
      enable :treat_format_as_accept
      get(:a, provides: %i[html js]) { content_type }
    end

    get '/a.xml', {}, {}
    assert_equal 406, status
  end

  it 'should provide proper content when :provides is specified and Accept: `*/*` requested' do
    mock_app do
      get(:text, provides: :text) { 'text' }
    end
    header 'Accept', '*/*'
    get '/text'
    assert_equal 200, status
    assert_equal 'text', body
  end

  it 'should return 404 on file extensions it does not provide and flag is not set' do
    mock_app do
      get(:a, provides: %i[html js]) { content_type }
    end

    get '/a.xml', {}, {}
    assert_equal 404, status
  end

  it 'should not provide a file extension with no MIME type for provides :any' do
    mock_app do
      get(:a, provides: :any) { content_type.to_s }
      get('/a.:format') { "next #{params[:format]}" }
      get(:b, provides: :any) { content_type.to_s }
    end

    get '/a.nosuchext'
    assert_equal [200, 'next nosuchext'], [status, body]
    get '/b.nosuchext'
    assert_equal 404, status
    get '/b.json'
    assert_equal [200, 'json'], [status, body]
  end

  it 'should return 406 on a file extension with no MIME type for provides :any and flag is set' do
    mock_app do
      enable :treat_format_as_accept
      get(:a, provides: :any) { content_type.to_s }
    end

    get '/a.nosuchext'
    assert_equal 406, status
    get '/a.json'
    assert_equal [200, 'json'], [status, body]
  end

  it 'should not set content_type to :html if Accept */* and html not in provides' do
    mock_app do
      get('/foo', provides: %i[json xml]) { content_type.to_s }
    end

    get '/foo', {}, { 'HTTP_ACCEPT' => '*/*;q=0.5' }
    assert_equal 'json', body
  end

  it 'should set content_type to :json if Accept contains */*' do
    mock_app do
      get('/foo', provides: [:json]) { content_type.to_s }
    end

    get '/foo', {}, { 'HTTP_ACCEPT' => 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' }
    assert_equal 'json', body
  end

  it 'should set and get content_type' do
    mock_app do
      get('/foo') { content_type(:json); content_type.to_s }
    end
    get '/foo'
    assert_equal 'application/json', content_type
    assert_equal 'json', body
  end

  it 'should send the appropriate number of params' do
    mock_app do
      get('/id/:user_id', provides: [:json]) { |user_id, _format| user_id }
    end
    get '/id/5.json'
    assert_equal '5', body
  end

  it 'should allow "." in param values' do
    mock_app do
      get('/id/:email', provides: [:json]) { |email, format| [email, format].join('/') }
    end
    get '/id/foo@bar.com.json'
    assert_equal 'foo@bar.com/json', body
  end

  it 'should set correct content_type for Accept not equal to */* even if */* also provided' do
    mock_app do
      get('/foo', provides: %i[html js xml]) { content_type.to_s }
    end

    get '/foo', {}, { 'HTTP_ACCEPT' => 'text/javascript, */*;q=0.5' }
    assert_equal 'js', body
  end

  it 'should return the conditions from provides' do
    returned = conditions = nil
    mock_app do
      returned = provides(:json)
      conditions = @conditions
      get('/a') { 'a' }
    end
    assert_same conditions, returned
  end

  it 'should return the first content type in provides if accept header is empty' do
    mock_app do
      get(:a, provides: [:js]) { content_type.to_s }
    end

    get '/a', {}, {}
    assert_equal 'js', body
  end

  it 'should not default to HTML if HTML is not provided and no type is given' do
    mock_app do
      get(:a, provides: [:js]) { content_type }
    end

    get '/a', {}, {}
    assert_equal 'text/javascript;charset=utf-8', content_type
  end

  it 'should not match routes if url_format and http_accept is provided but not included' do
    mock_app do
      get(:a, provides: %i[js html]) { content_type }
    end

    get '/a.xml', {}, { 'HTTP_ACCEPT' => 'text/html' }
    assert_equal 404, status
  end

  it 'should not provide a format that is not valid UTF-8 or not a string' do
    mock_app do
      get(:a, provides: %i[html json]) { content_type.to_s }
      get(:b, provides: %i[html json]) { content_type.to_s }
      get('/b.:format') { 'next' }
    end

    ['/a.%25ff', '/a.%25FF', '/a?format=%ff', '/a?format[]=json', '/a?format[json]=1'].each do |path|
      get path
      assert_equal 404, status, path
    end
    get '/b.%25ff'
    assert_equal [200, 'next'], [status, body]
    get '/a.json'
    assert_equal [200, 'json'], [status, body]
  end

  it 'should return 406 on a format that is not valid UTF-8 and flag is set' do
    mock_app do
      enable :treat_format_as_accept
      get(:a, provides: %i[html json]) { content_type.to_s }
    end

    ['/a.%25ff', '/a?format=%ff'].each do |path|
      get path
      assert_equal 406, status, path
    end
    get '/a.json'
    assert_equal [200, 'json'], [status, body]
  end

  it 'should answer a format that is not valid UTF-8 as an unknown format for provides :any' do
    mock_app do
      disable :raise_errors
      error { env['sinatra.error'].class.name }
      get(:a, provides: :any) { content_type.to_s }
    end

    get '/a.nosuchext'
    unknown = [status, body]
    ['/a.%25ff', '/a?format=%ff'].each do |path|
      get path
      assert_equal unknown, [status, body], path
    end
    get '/a.json'
    assert_equal [200, 'json'], [status, body]
  end

  it 'should generate routes for format simple' do
    mock_app do
      get(:foo, provides: %i[html rss]) { "Test\n" }
    end
    get '/foo'
    assert_equal "Test\n", body
    get '/foo.rss'
    assert_equal "Test\n", body
  end

  it 'should inject the controller name into the request' do
    mock_app do
      controller :posts do
        get(:index) { request.controller }
        controller :mini do
          get(:index) { request.controller }
        end
      end
    end
    get '/posts'
    assert_equal 'posts', body
    get '/mini'
    assert_equal 'mini', body
  end

  it 'should inject the action name into the request' do
    mock_app do
      controller :posts do
        get('/omnomnom(/:id)?') { request.action.inspect }
        controller :mini do
          get(%i[a b c]) { request.action.inspect }
        end
      end
    end
    get '/posts/omnomnom'
    assert_equal '"/omnomnom(/:id)?"', body
    get '/mini/a/b/c'
    assert_equal ':a', body
  end

  it 'should support not_found' do
    mock_app do
      not_found { 'whatever' }

      get :index, map: '/' do
        'index'
      end
    end
    get '/wrong'
    assert_equal 404, status
    assert_equal 'whatever', body
    get '/'
    assert_equal 'index', body
    assert_equal 200, status
  end

  it 'should inject the route into the request' do
    mock_app do
      controller :posts do
        get(:index) { request.route_obj.name.to_s }
      end
    end
    get '/posts'
    assert_equal 'posts index', body
  end

  it 'should preserve the format if you set it manually' do
    mock_app do
      before do
        params[:format] = 'json'
      end

      get 'test', provides: %i[html json] do
        content_type.inspect
      end
    end
    get '/test'
    assert_equal ':json', body
    get '/test.html'
    assert_equal ':json', body
    get '/test.php'
    assert_equal ':json', body
  end

  it 'should correctly accept "." in the route' do
    mock_app do
      get 'test.php', provides: %i[html json] do
        content_type.inspect
      end
    end
    get '/test.php'
    assert_equal ':html', body
    get '/test.php.json'
    assert_equal ':json', body
  end

  it 'should correctly accept priority of format' do
    mock_app do
      get 'test.php', provides: %i[html json xml] do
        content_type.inspect
      end
    end

    get '/test.php'
    assert_equal ':html', body
    get '/test.php', {}, { 'HTTP_ACCEPT' => 'application/xml' }
    assert_equal ':xml', body
    get '/test.php?format=json', { 'HTTP_ACCEPT' => 'application/xml' }
    assert_equal ':json', body
    get '/test.php.json?format=html', { 'HTTP_ACCEPT' => 'application/xml' }
    assert_equal ':json', body
  end

  it 'should generate routes for format with controller' do
    mock_app do
      controller :posts do
        get(:index, provides: %i[html rss atom js]) { "Index.#{content_type}\n" }
        get(:show,  with: :id, provides: %i[html rss atom]) { "Show.#{content_type}\n" }
      end
    end
    get '/posts'
    assert_equal "Index.html\n", body
    get '/posts.rss'
    assert_equal "Index.rss\n", body
    get '/posts.atom'
    assert_equal "Index.atom\n", body
    get '/posts.js'
    assert_equal "Index.js\n", body
    get '/posts/show/5'
    assert_equal "Show.html\n", body
    get '/posts/show/5.rss'
    assert_equal "Show.rss\n", body
    get '/posts/show/10.atom'
    assert_equal "Show.atom\n", body
  end

  it 'should map routes' do
    mock_app do
      get(:bar) { 'bar' }
    end
    get '/bar'
    assert_equal 'bar', body
    assert_equal '/bar', @app.url(:bar)
  end

  it 'should remove index from path' do
    mock_app do
      get(:index) { 'index' }
      get('/accounts/index') { 'accounts' }
    end
    get '/'
    assert_equal 'index', body
    assert_equal '/', @app.url(:index)
    get '/accounts/index'
    assert_equal 'accounts', body
  end

  it 'should remove index from path with params' do
    mock_app do
      get(:index, with: :name) { "index with #{params[:name]}" }
    end
    get '/bobby'
    assert_equal 'index with bobby', body
    assert_equal '/john', @app.url(:index, name: 'john')
  end

  it 'should parse named params' do
    mock_app do
      get(:print, with: :id) { "Im #{params[:id]}" }
    end
    get '/print/9'
    assert_equal 'Im 9', body
    assert_equal '/print/9', @app.url(:print, id: 9)
  end

  it 'should 405 on wrong request_method' do
    mock_app do
      post('/bar') { 'bar' }
    end
    get '/bar'
    assert_equal 405, status
    assert_equal 'POST', response['Allow']
  end

  it 'should respond to' do
    mock_app do
      get(:a, provides: :js) { 'js' }
      get(:b, provides: :any) { 'any' }
      get(:c, provides: %i[js json]) { 'js,json' }
      get(:d, provides: %i[html js]) { 'html,js' }
    end
    get '/a'
    assert_equal 200, status
    assert_equal 'js', body
    get '/a.js'
    assert_equal 'js', body
    get '/b'
    assert_equal 'any', body
    get '/b.nosuchext'
    assert_equal 404, status
    get '/c'
    assert_equal 200, status
    assert_equal 'js,json', body
    get '/c.js'
    assert_equal 'js,json', body
    get '/c.json'
    assert_equal 'js,json', body
    get '/d'
    assert_equal 'html,js', body
    get '/d.js'
    assert_equal 'html,js', body
  end

  it 'should respond_to and set content_type' do
    Rack::Mime::MIME_TYPES['.foo'] = 'application/foo'
    mock_app do
      get :a, provides: :any do
        content_type.to_s if %i[js json foo html].include?(content_type)
      end
    end
    get '/a.js'
    assert_equal 'js', body
    assert_equal 'text/javascript;charset=utf-8', response['Content-Type']
    get '/a.json'
    assert_equal 'json', body
    assert_equal 'application/json', response['Content-Type']
    get '/a.foo'
    assert_equal 'foo', body
    assert_equal 'application/foo', response['Content-Type']
    get '/a'
    assert_equal 'html', body
    assert_equal 'text/html;charset=utf-8', response['Content-Type']
  end

  it 'should not drop json charset' do
    mock_app do
      get '/' do
        content_type :json, charset: 'utf-16'
      end
      get '/a' do
        content_type :json, 'charset' => 'utf-16'
      end
    end
    get '/'
    assert_equal 'application/json;charset=utf-16', response['Content-Type']
    get '/a'
    assert_equal 'application/json;charset=utf-16', response['Content-Type']
  end

  it 'should use controllers' do
    mock_app do
      controller '/admin' do
        get('/') { 'index' }
        get('/show/:id') { "show #{params[:id]}" }
      end
    end
    get '/admin'
    assert_equal 'index', body
    get '/admin/show/1'
    assert_equal 'show 1', body
  end

  it 'should use named controllers' do
    mock_app do
      controller :admin do
        get(:index, with: :id) { params[:id] }
        get(:show, with: :id) { "show #{params[:id]}" }
      end
      controllers :foo, :bar do
        get(:index) { 'foo_bar_index' }
      end
    end
    get '/admin/1'
    assert_equal '1', body
    get '/admin/show/1'
    assert_equal 'show 1', body
    assert_equal '/admin/1', @app.url(:admin, :index, id: 1)
    assert_equal '/admin/show/1', @app.url(:admin, :show, id: 1)
    get '/foo/bar'
    assert_equal 'foo_bar_index', body
  end

  it 'should not give routes defined after a nested controller block the outer controller options' do
    mock_app do
      get(:early) { 'early' }
      controller :admin, provides: :json, conditions: { agent: /Admin/ } do
        before { response['x-outer'] = 'admin' }
        after { response['x-outer-after'] = 'admin' }
        controller :posts do
          before { response['x-inner'] = 'posts' }
          get(:index) { 'posts' }
        end
        get(:show) { 'show' }
      end
      get(:top) { 'top' }
    end
    get '/posts'
    assert_equal 404, status
    get '/posts', {}, 'HTTP_USER_AGENT' => 'Admin'
    assert_equal 'posts', body
    assert_equal 'admin', response['x-outer']
    assert_equal 'posts', response['x-inner']
    get '/admin/show', {}, 'HTTP_USER_AGENT' => 'Admin'
    assert_equal 'show', body
    assert_equal 'admin', response['x-outer']
    assert_nil response['x-inner']
    assert_match %r{^application/json}, response['Content-Type']
    get '/admin/show'
    assert_equal 404, status
    get '/top'
    assert_equal 200, status
    assert_equal 'top', body
    assert_nil response['x-outer']
    assert_nil response['x-outer-after']
    assert_match %r{^text/html}, response['Content-Type']
    assert_equal '/top', @app.url(:top)
    get '/early'
    assert_equal 'early', body
    assert_nil response['x-outer']
    assert_nil response['x-outer-after']
    get '/admin/top', {}, 'HTTP_USER_AGENT' => 'Admin'
    assert_equal 404, status
  end

  it 'should not give routes defined after a nested controller block the outer map, layout or default values' do
    mock_app do
      controller :admin, map: '/manage', lang: 'en' do
        @layout = :admin_layout # what padrino-helpers' `layout :admin_layout` sets
        controller(:posts) { get(:index) { 'posts' } }
        get(:show) { 'show' }
      end
      get(:top) { 'top' }
      controller(:other) { get(:x) { 'x' } }
    end
    show = @app.routes.find { |route| route.action == :show }
    top = @app.routes.find { |route| route.action == :top }
    other = @app.routes.find { |route| route.action == :x }
    assert_equal :admin_layout, show.use_layout
    assert_equal({ lang: 'en' }, show.default_values)
    assert_nil top.use_layout
    assert_nil top.default_values
    assert_nil other.use_layout
    get '/manage/show'
    assert_equal 'show', body
    get '/top'
    assert_equal 'top', body
  end

  it 'should restore each level of controllers nested three deep' do
    mock_app do
      controller :one, conditions: { agent: /One/ } do
        before { response['x-one'] = 'one' }
        controller :two do
          before { response['x-two'] = 'two' }
          controller :three do
            get(:index) { 'three' }
          end
          get(:in_two) { 'in two' }
        end
        get(:in_one) { 'in one' }
      end
      get(:top) { 'top' }
    end
    get '/three', {}, 'HTTP_USER_AGENT' => 'One'
    assert_equal 'three', body
    assert_equal 'two', response['x-two']
    get '/two/in_two', {}, 'HTTP_USER_AGENT' => 'One'
    assert_equal 'in two', body
    assert_equal 'one', response['x-one']
    assert_equal 'two', response['x-two']
    get '/one/in_one', {}, 'HTTP_USER_AGENT' => 'One'
    assert_equal 'in one', body
    assert_equal 'one', response['x-one']
    assert_nil response['x-two']
    get '/one/in_one'
    assert_equal 404, status
    get '/top'
    assert_equal 'top', body
    assert_nil response['x-one']
    assert_nil response['x-two']
  end

  it 'should restore the outer options after sibling nested controller blocks' do
    mock_app do
      controller :admin, conditions: { agent: /Admin/ } do
        controller(:posts) { get(:index) { 'posts' } }
        controller(:users) { get(:index) { 'users' } }
        get(:show) { 'show' }
      end
      get(:top) { 'top' }
    end
    get '/posts', {}, 'HTTP_USER_AGENT' => 'Admin'
    assert_equal 'posts', body
    get '/users', {}, 'HTTP_USER_AGENT' => 'Admin'
    assert_equal 'users', body
    get '/admin/show', {}, 'HTTP_USER_AGENT' => 'Admin'
    assert_equal 'show', body
    get '/top'
    assert_equal 'top', body
  end

  it 'should restore the options when a controller block raises' do
    mock_app
    assert_raises(RuntimeError) do
      @app.controller :broken, conditions: { agent: /Broken/ } do
        before { response['x-broken'] = 'broken' }
        raise 'broken controller'
      end
    end
    @app.get(:top) { 'top' }
    get '/top'
    assert_equal 'top', body
    assert_nil response['x-broken']
  end

  it 'should use map and with' do
    mock_app do
      get :index, map: '/bugs', with: :id do
        params[:id]
      end
    end
    get '/bugs/4'
    assert_equal '4', body
    assert_equal '/bugs/4', @app.url(:index, id: 4)
  end

  it 'should ignore trailing delimiters within a named controller' do
    mock_app do
      controller :posts do
        get(:index, provides: %i[html js]) { 'index' }
        get(:new)  { 'new' }
        get(:show, with: :id) { "show #{params[:id]}" }
      end
    end
    get '/posts'
    assert_equal 'index', body
    get '/posts/'
    assert_equal 'index', body
    get '/posts.js'
    assert_equal 'index', body
    get '/posts.js/'
    assert_equal 'index', body
    get '/posts/new'
    assert_equal 'new', body
    get '/posts/new/'
    assert_equal 'new', body
  end

  it 'should ignore trailing delimiters within a named controller for unnamed actions' do
    mock_app do
      controller :accounts do
        get('/') { 'account_index' }
        get('/new') { 'new' }
      end
      controller :votes do
        get('/') { 'vote_index' }
      end
    end
    get '/accounts'
    assert_equal 'account_index', body
    get '/accounts/'
    assert_equal 'account_index', body
    get '/accounts/new'
    assert_equal 'new', body
    get '/accounts/new/'
    assert_equal 'new', body
    get '/votes'
    assert_equal 'vote_index', body
    get '/votes/'
    assert_equal 'vote_index', body
  end

  it 'should use named controllers with array routes' do
    mock_app do
      controller :admin do
        get(:index) { 'index' }
        get(:show, with: :id) { "show #{params[:id]}" }
      end
      controllers :foo, :bar do
        get(:index) { 'foo_bar_index' }
      end
    end
    get '/admin'
    assert_equal 'index', body
    get '/admin/show/1'
    assert_equal 'show 1', body
    assert_equal '/admin', @app.url(:admin, :index)
    assert_equal '/admin/show/1', @app.url(:admin, :show, id: 1)
    get '/foo/bar'
    assert_equal 'foo_bar_index', body
  end

  it 'should support a reindex action and remove index inside controller' do
    mock_app do
      controller :posts do
        get(:index) { 'index' }
        get(:reindex) { 'reindex' }
      end
    end
    get '/posts'
    assert_equal 'index', body
    get '/posts/reindex'
    assert_equal '/posts/reindex', @app.url(:posts, :reindex)
    assert_equal 'reindex', body
  end

  it 'should use uri_root' do
    mock_app do
      get(:foo) { 'foo' }
    end
    @app.uri_root = '/'
    assert_equal '/foo', @app.url(:foo)
    @app.uri_root = '/testing'
    assert_equal '/testing/foo', @app.url(:foo)
    @app.uri_root = '/testing/'
    assert_equal '/testing/foo', @app.url(:foo)
    @app.uri_root = 'testing/bar///'
    assert_equal '/testing/bar/foo', @app.url(:foo)
  end

  it 'should use uri_root with controllers' do
    mock_app do
      controller :foo do
        get(:bar) { 'bar' }
      end
    end
    @app.uri_root = '/testing'
    assert_equal '/testing/foo/bar', @app.url(:foo, :bar)
  end

  it 'should use RACK_BASE_URI' do
    mock_app do
      get(:foo) { 'foo' }
    end
    # Wish there was a side-effect free way to test this...
    ENV['RACK_BASE_URI'] = '/'
    assert_equal '/foo', @app.url(:foo)
    ENV['RACK_BASE_URI'] = '/testing'
    assert_equal '/testing/foo', @app.url(:foo)
    ENV['RACK_BASE_URI'] = nil
  end

  it 'should use uri_root and RACK_BASE_URI' do
    mock_app do
      controller :foo do
        get(:bar) { 'bar' }
      end
    end
    ENV['RACK_BASE_URI'] = '/base'
    @app.uri_root = 'testing'
    assert_equal '/base/testing/foo/bar', @app.url(:foo, :bar)
    ENV['RACK_BASE_URI'] = nil
  end

  it 'should reset routes' do
    mock_app do
      get('/') { 'foo' }
      reset_router!
    end
    get '/'
    assert_equal 404, status
  end

  it 'should match params and format' do
    mock_app do
      get '/:id', provides: %i[json html] do |id, _|
        id
      end

      get 'format/:id', provides: %i[json html] do |_id, format|
        format
      end
    end

    get '/123.html'
    assert_equal '123', body

    get 'format/123.html'
    assert_equal 'html', body
  end

  it 'should respect priorities' do
    route_order = []
    mock_app do
      get(:index, priority: :normal) { route_order << :normal; pass }
      get(:index, priority: :low)    { route_order << :low; 'hello' }
      get(:index, priority: :high)   { route_order << :high; pass }
    end
    get '/'
    assert_equal %i[high normal low], route_order
    assert_equal 'hello', body
  end

  it 'should set the params correctly even if using prioritized routes' do
    mock_app do
      get('*__sinatra__/:image.png') {}
      get '/:primary/:secondary', priority: :low do
        "#{params[:primary]} #{params[:secondary]}"
      end
    end
    get '/abc/def'
    assert_equal 'abc def', body
  end

  it 'should catch all after controllers' do
    mock_app do
      get(:index, with: :slug, priority: :low) { 'catch all' }
      controllers :contact do
        get(:index) { 'contact' }
      end
    end
    get '/contact'
    assert_equal 'contact', body
    get '/foo'
    assert_equal 'catch all', body
  end

  it 'should allow optionals' do
    mock_app do
      get(:show, map: '/stories/:type(/:category)?') do
        "#{params[:type]}/#{params[:category]}"
      end
    end
    get '/stories/foo'
    assert_equal 'foo/', body
    get '/stories/foo/bar'
    assert_equal 'foo/bar', body
  end

  it 'should apply maps' do
    mock_app do
      controllers :admin do
        get(:index, map: '/') { 'index' }
        get(:show, with: :id, map: '/show') { "show #{params[:id]}" }
        get(:edit, map: '/edit/:id/product') { "edit #{params[:id]}" }
        get(:wacky, map: '/wacky-:id-:product_id') { "wacky #{params[:id]}-#{params[:product_id]}" }
      end
    end
    get '/'
    assert_equal 'index', body
    get @app.url(:admin, :index)
    assert_equal 'index', body
    get '/show/1'
    assert_equal 'show 1', body
    get '/edit/1/product'
    assert_equal 'edit 1', body
    get '/wacky-1-2'
    assert_equal 'wacky 1-2', body
  end

  it 'should apply maps when given path is kind of hash' do
    mock_app do
      controllers :admin do
        get(:foobar, '/foo/bar') { 'foobar' }
      end
    end
    get '/foo/bar'
    assert_equal 'foobar', body
  end

  it 'should apply parent to route' do
    mock_app do
      controllers :project do
        get(:index, parent: :user) { "index #{params[:user_id]}" }
        get(:index, parent: %i[user section]) { "index #{params[:user_id]} #{params[:section_id]}" }
        get(:edit, with: :id, parent: :user) { "edit #{params[:id]} #{params[:user_id]}" }
        get(:show, with: :id, parent: %i[user product]) { "show #{params[:id]} #{params[:user_id]} #{params[:product_id]}" }
      end
    end
    get '/user/1/project'
    assert_equal 'index 1', body
    get '/user/1/section/3/project'
    assert_equal 'index 1 3', body
    get '/user/1/project/edit/2'
    assert_equal 'edit 2 1', body
    get '/user/1/product/2/project/show/3'
    assert_equal 'show 3 1 2', body
  end

  it 'should name the parent param after a parent that ends in s' do
    mock_app do
      controller :comments, parent: :status do
        get(:index) { "index #{params[:status_id]}" }
      end
    end
    get '/status/1/comments'
    assert_equal 'index 1', body
    assert_equal '/status/1/comments', @app.url(:comments, :index, status_id: 1)
  end

  it 'should respect parent precedence: controllers parents go before route parents' do
    mock_app do
      controllers :project do
        get(:index, parent: :user) { "index #{params[:user_id]}" }
      end

      controllers :bar, parent: :foo do
        get(:index) { "index on foo #{params[:foo_id]} @ bar" }
        get(:index, parent: :baz) { "index on foo #{params[:foo_id]} @ baz #{params[:baz_id]} @ bar" }
      end
    end

    get '/user/1/project'
    assert_equal 'index 1', body
    get '/foo/1/bar'
    assert_equal 'index on foo 1 @ bar', body
    get '/foo/1/baz/2/bar'
    assert_equal 'index on foo 1 @ baz 2 @ bar', body
  end

  it 'should keep a reference to the parent on the route' do
    mock_app do
      controllers :project do
        get(:index, parent: :user) { "index #{params[:user_id]}" }
        get(:index, parent: %i[user section]) { "index #{params[:user_id]} #{params[:section_id]}" }
        get(:edit, with: :id, parent: :user) { "edit #{params[:id]} #{params[:user_id]}" }
        get(:show, with: :id, parent: %i[user product]) { "show #{params[:id]} #{params[:user_id]} #{params[:product_id]}" }
      end

      controllers :bar, parent: :foo do
        get(:index) { 'index on foo/bar' }
        get(:index, parent: :baz) { 'index on foo/baz/bar' }
      end
    end

    # get "/user/1/project"
    assert_equal :user, @app.routes[0].parent
    # get "/user/1/section/3/project"
    assert_equal %i[user section], @app.routes[2].parent
    # get "/user/1/project/edit/2"
    assert_equal :user, @app.routes[4].parent
    # get "/user/1/product/2/project/show/3"
    assert_equal %i[user product], @app.routes[6].parent
    # get "/foo/1/bar"
    assert_equal :foo, @app.routes[8].parent
    # get "/foo/1/baz/2/bar"
    assert_equal %i[foo baz], @app.routes[10].parent
  end

  it 'should apply parent to controller' do
    mock_app do
      controller :project, parent: :user do
        get(:index) { "index #{params[:user_id]}" }
        get(:edit, with: :id, parent: :user) { "edit #{params[:id]} #{params[:user_id]}" }
        get(:show, with: :id, parent: :product) { "show #{params[:id]} #{params[:user_id]} #{params[:product_id]}" }
      end
    end

    user_project_url = '/user/1/project'
    get user_project_url
    assert_equal 'index 1', body
    assert_equal user_project_url, @app.url(:project, :index, user_id: 1)

    user_project_edit_url = '/user/1/project/edit/2'
    get user_project_edit_url
    assert_equal 'edit 2 1', body
    assert_equal user_project_edit_url, @app.url(:project, :edit, user_id: 1, id: 2)

    user_product_project_url = '/user/1/product/2/project/show/3'
    get user_product_project_url
    assert_equal 'show 3 1 2', body
    assert_equal user_product_project_url, @app.url(:project, :show, user_id: 1, product_id: 2, id: 3)
  end

  it 'should apply parent with shallowing to controller' do
    mock_app do
      controller :project do
        parent :user
        parent :shop, optional: true
        get(:index) { "index #{params[:user_id]} #{params[:shop_id]}" }
        get(:edit, with: :id) { "edit #{params[:id]} #{params[:user_id]} #{params[:shop_id]}" }
        get(:show, with: :id, parent: :product) { "show #{params[:id]} #{params[:user_id]} #{params[:product_id]} #{params[:shop_id]}" }
      end
    end

    assert_equal '/user/1/project', @app.url(:project, :index, user_id: 1, shop_id: nil)
    assert_equal '/user/1/shop/23/project', @app.url(:project, :index, user_id: 1, shop_id: 23)

    user_project_url = '/user/1/project'
    get user_project_url
    assert_equal 'index 1 ', body
    assert_equal user_project_url, @app.url(:project, :index, user_id: 1)

    user_project_edit_url = '/user/1/project/edit/2'
    get user_project_edit_url
    assert_equal 'edit 2 1 ', body
    assert_equal user_project_edit_url, @app.url(:project, :edit, user_id: 1, id: 2)

    user_product_project_url = '/user/1/product/2/project/show/3'
    get user_product_project_url
    assert_equal 'show 3 1 2 ', body
    assert_equal user_product_project_url, @app.url(:project, :show, user_id: 1, product_id: 2, id: 3)

    user_project_url = '/user/1/shop/1/project'
    get user_project_url
    assert_equal 'index 1 1', body
    assert_equal user_project_url, @app.url(:project, :index, user_id: 1, shop_id: 1)

    user_project_edit_url = '/user/1/shop/1/project/edit/2'
    get user_project_edit_url
    assert_equal 'edit 2 1 1', body
    assert_equal user_project_edit_url, @app.url(:project, :edit, user_id: 1, id: 2, shop_id: 1)

    user_product_project_url = '/user/1/shop/1/product/2/project/show/3'
    get user_product_project_url
    assert_equal 'show 3 1 2 1', body
    assert_equal user_product_project_url, @app.url(:project, :show, user_id: 1, product_id: 2, id: 3, shop_id: 1)
  end

  it 'should respect map in parents with shallowing' do
    mock_app do
      controller :project do
        parent :shop, map: '/foo/bar'
        get(:index) { "index #{params[:shop_id]}" }
      end
    end

    shop_project_url = '/foo/bar/1/project'
    get shop_project_url
    assert_equal 'index 1', body
    assert_equal shop_project_url, @app.url(:project, :index, shop_id: 1)
  end

  it 'should use default values' do
    mock_app do
      controller lang: :it do
        get(:index, map: '/:lang') { "lang is #{params[:lang]}" }
      end
      # This is only for be sure that default values
      # work only for the given controller
      get(:foo, map: '/foo') {}
    end
    assert_equal '/it',  @app.url(:index)
    assert_equal '/foo', @app.url(:foo)
    get '/en'
    assert_equal 'lang is en', body
  end

  it 'should override default values when parameters are passed' do
    mock_app do
      controller lang: :it do
        get(:index, map: '/:lang') { "lang is #{params[:lang]}" }
      end
    end
    assert_equal '/pt', @app.url(:index, lang: 'pt')
    get '/pt'
    assert_equal 'lang is pt', body
  end

  it 'should transitions to the next matching route on pass' do
    mock_app do
      get '/:foo' do
        pass
        'Hello Foo'
      end
      get '/:bar' do
        'Hello World'
      end
    end

    get '/za'
    assert_equal 'Hello World', body
  end

  it 'should filters by media type' do
    mock_app do
      get '/foo', accepts: %i[xml json] do
        request.env['CONTENT_TYPE']
      end
    end

    get '/foo', {}, { 'CONTENT_TYPE' => 'application/xml' }
    assert ok?
    assert_equal 'application/xml', body
    assert_equal 'application/xml;charset=utf-8', response.headers['Content-Type']
    get '/foo'
    assert_equal 406, status
    get '/foo.xml'
    assert_equal 404, status

    get '/foo', {}, { 'CONTENT_TYPE' => 'application/json' }
    assert ok?
    assert_equal 'application/json', body
    assert_equal 'application/json', response.headers['Content-Type']
  end

  it 'should filters by media type when using :accepts as controller option' do
    mock_app do
      controller accepts: %i[xml js] do
        get '/foo' do
          request.env['CONTENT_TYPE']
        end
      end
    end

    get '/foo', {}, { 'CONTENT_TYPE' => 'text/javascript' }
    assert ok?
    assert_equal 'text/javascript', body
  end

  it 'should filters by a media type that has no format name' do
    mock_app do
      post('/foo', accepts: [:json, 'application/vnd.api+json']) { content_type.to_s }
    end

    post '/foo', {}, { 'CONTENT_TYPE' => 'application/vnd.api+json' }
    assert ok?
    assert_equal 'application/vnd.api+json', body
    assert_equal 'application/vnd.api+json', response['Content-Type']
    post '/foo', {}, { 'CONTENT_TYPE' => 'application/json' }
    assert_equal 'json', body
  end

  it 'should filters by accept header' do
    mock_app do
      get '/foo', provides: %i[xml js] do
        request.env['HTTP_ACCEPT']
      end
    end

    get '/foo', {}, { 'HTTP_ACCEPT' => 'application/xml' }
    assert ok?
    assert_equal 'application/xml', body
    assert_equal 'application/xml;charset=utf-8', response.headers['Content-Type']

    get '/foo.xml'
    assert ok?
    assert_equal 'application/xml;charset=utf-8', response.headers['Content-Type']

    get '/foo', {}, { 'HTTP_ACCEPT' => 'text/javascript' }
    assert ok?
    assert_equal 'text/javascript', body
    assert_equal 'text/javascript;charset=utf-8', response.headers['Content-Type']

    get '/foo.js'
    assert ok?
    assert_equal 'text/javascript;charset=utf-8', response.headers['Content-Type']

    get '/foo', {}, { 'HTTP_ACCEPT' => 'text/html' }
    assert_equal 406, status
  end

  it 'should does not allow global provides' do
    mock_app do
      provides :xml

      get('/foo') { "Foo in #{content_type.inspect}" }
      get('/bar') { "Bar in #{content_type.inspect}" }
    end

    get '/foo', {}, { 'HTTP_ACCEPT' => 'application/xml' }
    assert_equal 'Foo in :xml', body
    get '/foo'
    assert_equal 'Foo in :xml', body

    get '/bar', {}, { 'HTTP_ACCEPT' => 'application/xml' }
    assert_equal 'Bar in nil', body
  end

  it 'should does not allow global provides in controller' do
    mock_app do
      controller :base do
        provides :xml

        get(:foo, '/foo') { "Foo in #{content_type.inspect}" }
        get(:bar, '/bar') { "Bar in #{content_type.inspect}" }
      end
    end

    get '/foo', {}, { 'HTTP_ACCEPT' => 'application/xml' }
    assert_equal 'Foo in :xml', body
    get '/foo'
    assert_equal 'Foo in :xml', body

    get '/bar', {}, { 'HTTP_ACCEPT' => 'application/xml' }
    assert_equal 'Bar in nil', body
  end

  it 'should map non named routes in controllers' do
    mock_app do
      controller :base do
        get('/foo') { 'ok' }
        get('/bar') { 'ok' }
      end
    end

    get '/base/foo'
    assert ok?
    get '/base/bar'
    assert ok?
  end

  it 'should set content_type to :html for both empty Accept as well as Accept text/html' do
    mock_app do
      provides :html

      get('/foo') { content_type.to_s }
    end

    get '/foo', {}, {}
    assert_equal 'html', body

    get '/foo', {}, { 'HTTP_ACCEPT' => 'text/html' }
    assert_equal 'html', body
  end

  it 'should set content_type to :html if Accept */*' do
    mock_app do
      get('/foo', provides: %i[html js]) { content_type.to_s }
    end
    get '/foo', {}, {}
    assert_equal 'html', body

    get '/foo', {}, { 'HTTP_ACCEPT' => '*/*;q=0.5' }
    assert_equal 'html', body
  end

  it 'should set content_type to :js if Accept includes both text/javascript and */*;q=0.5' do
    mock_app do
      get('/foo', provides: %i[html js]) { content_type.to_s }
    end
    get '/foo', {}, { 'HTTP_ACCEPT' => 'text/javascript, */*;q=0.5' }
    assert_equal 'js', body
  end

  it 'should set content_type to :html if Accept */* and provides of :any' do
    mock_app do
      get('/foo', provides: :any) { content_type.to_s }
    end

    get '/foo', {}, { 'HTTP_ACCEPT' => '*/*' }
    assert_equal 'html', body
  end

  it 'should set content_type to :js if Accept includes both text/javascript, */*;q=0.5 and provides of :any' do
    mock_app do
      get('/foo', provides: :any) { content_type.to_s }
    end

    get '/foo', {}, { 'HTTP_ACCEPT' => 'text/javascript, */*;q=0.5' }
    assert_equal 'js', body
  end

  it 'should set content_type to :html if Accept has no type with a format name and provides of :any' do
    mock_app do
      get('/foo', provides: :any) { content_type.to_s }
    end

    ['application/x-unknown', 'foo/bar', 'text/*', 'application/*', 'application/x-unknown, */*;q=0.1'].each do |accept|
      get '/foo', {}, { 'HTTP_ACCEPT' => accept }
      assert_equal 200, status, accept
      assert_equal 'html', body, accept
      assert_equal 'text/html;charset=utf-8', response['Content-Type'], accept
    end
  end

  it 'should set content_type to the first accepted type with a format name and provides of :any' do
    mock_app do
      get('/foo', provides: :any) { content_type.to_s }
    end

    {
      'application/json' => 'json',
      'application/x-unknown, application/json;q=0.9' => 'json',
      'application/x-unknown, text/html;q=0.9' => 'html',
      'foo/bar, application/*;q=0.9, application/xml;q=0.8' => 'xml',
      'text/*, application/json;q=0.5' => 'html'
    }.each do |accept, format|
      get '/foo', {}, { 'HTTP_ACCEPT' => accept }
      assert_equal 200, status, accept
      assert_equal format, body, accept
    end
  end

  it 'should set content_type to a provided media type that has no format name' do
    mock_app do
      get('/foo', provides: [:html, 'application/vnd.api+json']) { content_type.to_s }
    end

    get '/foo', {}, { 'HTTP_ACCEPT' => 'application/vnd.api+json' }
    assert_equal 200, status
    assert_equal 'application/vnd.api+json', body
    assert_equal 'application/vnd.api+json', response['Content-Type']
    get '/foo', {}, { 'HTTP_ACCEPT' => 'text/html' }
    assert_equal 'html', body
  end

  it 'should allows custom route-conditions to be set via route options and halt' do
    protector = Module.new do
      def protect(*args)
        condition { halt(403, 'go away') unless authorize(params['user'], params['password']) }
      end
    end

    mock_app do
      register protector

      helpers do
        def authorize(username, password)
          username == 'foo' && password == 'bar'
        end
      end

      get '/', protect: true do
        'hey'
      end
    end

    get '/'
    assert forbidden?
    assert_equal 'go away', body

    get '/', user: 'foo', password: 'bar'
    assert ok?
    assert_equal 'hey', body
  end

  it 'should allows custom route-conditions to be set via route options using two routes' do
    protector = Module.new do
      def protect(*args)
        condition { authorize(params['user'], params['password']) }
      end
    end

    mock_app do
      register protector

      helpers do
        def authorize(username, password)
          username == 'foo' && password == 'bar'
        end
      end

      get '/', protect: true do
        'hey'
      end

      get '/' do
        'go away'
      end
    end

    get '/'
    assert_equal 'go away', body

    get '/', user: 'foo', password: 'bar'
    assert ok?
    assert_equal 'hey', body
  end

  it 'should allow concise routing' do
    mock_app do
      get :index, ':id' do
        params[:id]
      end

      get :map, 'route/:id' do
        params[:id]
      end
    end

    get '/123'
    assert_equal '123', body

    get '/route/123'
    assert_equal '123', body
  end

  it 'should support halting with 404 and message' do
    mock_app do
      controller do
        get :index do
          halt 404, 'not found'
        end
      end
    end

    get '/'
    assert_equal 404, status
    assert_equal 'not found', body
  end

  it 'should allow passing & halting in before filters' do
    mock_app do
      controller do
        before { env['QUERY_STRING'] == 'secret' or pass }
        get :index do
          'secret index'
        end
      end

      controller do
        before { env['QUERY_STRING'] == 'halt' and halt 401, 'go away!' }
        get :index do
          'index'
        end
      end
    end

    get '/?secret'
    assert_equal 'secret index', body

    get '/?halt'
    assert_equal 'go away!', body
    assert_equal 401, status

    get '/'
    assert_equal 'index', body
  end

  it 'should scope filters in the given controller' do
    mock_app do
      before { @global = 'global' }
      after { @global = nil }

      controller :foo do
        before { @foo = :foo }
        after { @foo = nil }
        get('/') { [@foo, @bar, @global].compact.join(' ') }
      end

      get('/') { [@foo, @bar, @global].compact.join(' ') }

      controller :bar do
        before { @bar = :bar }
        after { @bar = nil }
        get('/') { [@foo, @bar, @global].compact.join(' ') }
      end
    end

    get '/bar'
    assert_equal 'bar global', body

    get '/foo'
    assert_equal 'foo global', body

    get '/'
    assert_equal 'global', body
  end

  it 'should works with optionals params' do
    mock_app do
      get('/foo(/:bar)?') { params[:bar] }
    end

    get '/foo/bar'
    assert_equal 'bar', body

    get '/foo'
    assert_equal '', body
  end

  it 'should work with multiple dashed params' do
    mock_app do
      get '/route/:foo/:bar/:baz', provides: :html do
        "#{params[:foo]};#{params[:bar]};#{params[:baz]}"
      end
    end

    get '/route/foo/bar/baz'
    assert_equal 'foo;bar;baz', body

    get '/route/foo/bar-whatever/baz'
    assert_equal 'foo;bar-whatever;baz', body
  end

  it 'should work with arbitrary params' do
    mock_app do
      get(:testing) { params[:foo] }
    end

    url = @app.url(:testing, foo: 'bar')
    assert_equal '/testing?foo=bar', url
    get url
    assert_equal 'bar', body
  end

  it 'should ignore nil params' do
    mock_app do
      get(:testing, provides: %i[html json]) do
      end
    end
    assert_equal '/testing.html', @app.url(:testing, format: :html)
    assert_equal '/testing', @app.url(:testing, format: nil)
  end

  it 'should be able to access params in a before filter' do
    username_from_before_filter = nil

    mock_app do
      before do
        username_from_before_filter = params[:username]
      end

      get :users, with: :username do
      end
    end
    get '/users/josh'
    assert_equal 'josh', username_from_before_filter
  end

  it 'should be able to access params normally when a before filter is specified' do
    mock_app do
      before {}
      get :index do
        params.to_json
      end
    end
    get '/?test=what'
    assert_equal '{"test":"what"}', body
  end

  it 'should work only for the given controller and route when using before-filter with route name' do
    mock_app do
      controller :foo do
        before(:index) { @a = 'only to :index' }
        get(:index) { @a }
        get(:main) { @a }
      end
    end
    get '/foo/'
    assert_equal 'only to :index', body
    get '/foo/main'
    assert_equal '', body
  end

  it 'should work only for the given controller and route when using after-filter with route name' do
    mock_app do
      controller :after_controller do
        global = 'global variable'
        get(:index) { global }
        get(:main) { global }
        after(:index) { global = nil }
      end
    end
    get '/after_controller'
    assert_equal 'global variable', body
    get '/after_controller'
    assert_equal '', body
  end

  it 'should execute the before/after filters when they are inserted after the target route' do
    mock_app do
      controller :after_test do
        global = +'global variable'
        get(:index) { global }
        get(:foo) { global }
        before(:index) { global.delete!(' ') }
        after(:index) { global = 'after' }
      end
    end
    get '/after_test'
    assert_equal 'globalvariable', body
    get '/after_test/foo'
    assert_equal 'after', body
  end

  it 'should work with controller and arbitrary params' do
    mock_app do
      get(:testing) { params[:foo] }
      controller :test1 do
        get(:url1) { params[:foo] }
        get(:url2, provides: %i[html json]) { params[:foo] }
      end
    end

    url = @app.url(:test1, :url1, foo: 'bar1')
    assert_equal '/test1/url1?foo=bar1', url
    get url
    assert_equal 'bar1', body

    url = @app.url(:test1, :url2, foo: 'bar2')
    assert_equal '/test1/url2?foo=bar2', url
    get url
    assert_equal 'bar2', body
  end

  it 'should parse two routes with the same path but different http verbs' do
    mock_app do
      get(:index) { 'This is the get index' }
      post(:index) { 'This is the post index' }
    end
    get '/'
    assert_equal 'This is the get index', body
    post '/'
    assert_equal 'This is the post index', body
  end

  it 'should use optionals params' do
    mock_app do
      get(:index, map: '/:foo(/:bar)?') { "#{params[:foo]}-#{params[:bar]}" }
    end
    get '/foo'
    assert_equal 'foo-', body
    get '/foo/bar'
    assert_equal 'foo-bar', body
  end

  it 'should parse two routes with the same path but different http verbs and provides' do
    mock_app do
      get(:index, provides: %i[html json]) { "This is the get index.#{content_type}" }
      post(:index, provides: %i[html json]) { "This is the post index.#{content_type}" }
    end
    get '/'
    assert_equal 'This is the get index.html', body
    post '/'
    assert_equal 'This is the post index.html', body
    get '/.json'
    assert_equal 'This is the get index.json', body
    get '/.js'
    assert_equal 404, status
    post '/.json'
    assert_equal 'This is the post index.json', body
    post '/.js'
    assert_equal 404, status
  end

  it 'should allow controller level mapping' do
    mock_app do
      controller map: 'controller-:id' do
        get(:url3) { params[:id].to_s }
        get(:url4, map: 'test-:id2') { "#{params[:id]}, #{params[:id2]}" }
      end
    end

    url = @app.url(:url3, id: 1)
    assert_equal '/controller-1/url3', url
    get url
    assert_equal '1', body

    url = @app.url(:url4, 1, 2)
    assert_equal '/controller-1/test-2', url
    get url
    assert_equal '1, 2', body
  end

  it 'should replace name of named controller with mapping path' do
    mock_app do
      controller :ugly, map: '/pretty/:id' do
        get(:url3) { params[:id].to_s }
        get(:url4, map: 'test-:id2') { "#{params[:id]}, #{params[:id2]}" }
      end
      controller :voldemort, map: '' do
        get(:url5) { 'okay' }
      end
    end

    url = @app.url(:ugly, :url3, id: 1)
    assert_equal '/pretty/1/url3', url
    get url
    assert_equal '1', body

    url = @app.url(:ugly, :url4, 3, 5)
    assert_equal '/pretty/3/test-5', url
    get url
    assert_equal '3, 5', body

    url = @app.url(:voldemort, :url5)
    assert_equal '/url5', url
    get url
    assert_equal 'okay', body
  end

  it 'should use absolute and relative maps' do
    mock_app do
      controller :one do
        parent :three
        get :index, map: 'one' do; end
        get :index2, map: '/one' do; end
      end

      controller :two, map: 'two' do
        parent :three
        get :index, map: 'two' do; end
        get :index2, map: '/two', with: :id do; end
      end
    end
    assert_equal '/three/three_id/one', @app.url(:one, :index, 'three_id')
    assert_equal '/one', @app.url(:one, :index2)
    assert_equal '/two/three/three_id/two', @app.url(:two, :index, 'three_id')
    assert_equal '/two/four_id', @app.url(:two, :index2, 'four_id')
  end

  it 'should work with params and parent options' do
    mock_app do
      controller :test2, parent: :parent1, parent1_id: 1 do
        get(:url3) { params[:foo] }
        get(:url4, with: :with1) { params[:foo] }
        get(:url5, with: :with2, provides: [:html]) { params[:foo] }
      end
    end

    url = @app.url(:test2, :url3, foo: 'bar3')
    assert_equal '/parent1/1/test2/url3?foo=bar3', url
    get url
    assert_equal 'bar3', body

    url = @app.url(:test2, :url4, with1: 'awith1', foo: 'bar4')
    assert_equal '/parent1/1/test2/url4/awith1?foo=bar4', url
    get url
    assert_equal 'bar4', body

    url = @app.url(:test2, :url5, with2: 'awith1', foo: 'bar5')
    assert_equal '/parent1/1/test2/url5/awith1?foo=bar5', url
    get url
    assert_equal 'bar5', body
  end

  it 'should parse params without explicit provides for every matching route' do
    mock_app do
      get(:index, map: '/foos/:bar') { "get bar = #{params[:bar]}" }
      post :create, map: '/foos/:bar', provides: %i[html js] do
        "post bar = #{params[:bar]}"
      end
    end

    get '/foos/hello'
    assert_equal 'get bar = hello', body
    post '/foos/hello'
    assert_equal 'post bar = hello', body
    post '/foos/hello.js'
    assert_equal 'post bar = hello', body
  end

  it 'should properly route to first foo with two similar routes' do
    mock_app do
      controllers do
        get('/foo/') { 'this is foo' }
        get(:show, map: '/foo/:bar/:id') { "/foo/#{params[:bar]}/#{params[:id]}" }
      end
    end
    get '/foo'
    assert_equal 'this is foo', body
    get '/foo/'
    assert_equal 'this is foo', body
    get '/foo/5/10'
    assert_equal '/foo/5/10', body
  end

  it 'should index routes should be optional when nested' do
    mock_app do
      controller '/users', provides: [:json] do
        get '/' do
          'foo'
        end
      end
    end
    get '/users.json'
    assert_equal 'foo', body
  end

  it 'should use provides as conditional' do
    mock_app do
      provides :json
      get '/' do
        'foo'
      end
    end
    get '/.json'
    assert_equal 'foo', body
  end

  it 'should reset provides for routes that did not use it' do
    mock_app do
      get('/foo', provides: :js) {}
      get('/bar') {}
    end
    get '/foo'
    assert ok?
    get '/foo.js'
    assert ok?
    get '/bar'
    assert ok?
    get '/bar.js'
    assert_equal 404, status
  end

  it 'should pass controller conditions to each route' do
    counter = 0

    mock_app do
      self.class.send(:define_method, :increment!) do |*_args|
        condition { counter += 1 }
      end

      controller :posts, conditions: { increment!: true } do
        get('/foo') { 'foo' }
        get('/bar') { 'bar' }
      end
    end

    get '/posts/foo'
    get '/posts/bar'
    assert_equal 2, counter
  end

  it 'should allow controller conditions to be overridden' do
    counter = 0

    mock_app do
      self.class.send(:define_method, :increment!) do |increment|
        condition { counter += 1 } if increment
      end

      controller :posts, conditions: { increment!: true } do
        get('/foo') { 'foo' }
        get('/bar', increment!: false) { 'bar' }
      end
    end

    get '/posts/foo'
    get '/posts/bar'
    assert_equal 1, counter
  end

  describe 'with options hashes and lists reused or frozen' do
    def mock_app_needing_ok(&block)
      mock_app do
        set(:needs_ok) { |on| condition { halt 403, 'no ok' unless params[:ok] } if on }
        instance_eval(&block)
      end
    end

    it 'should apply the options to each controller and leave the hash unchanged' do
      opts = { conditions: { needs_ok: true }, map: '/area' }
      mock_app_needing_ok do
        controller(:a, opts) { get(:one) { 'one' } }
        controllers(:b, opts) { get(:two) { 'two' } }
      end
      %w[one two].each do |name|
        get "/area/#{name}"
        assert_equal 'no ok', body
        get "/area/#{name}", ok: 1
        assert_equal name, body
      end
      assert_equal({ conditions: { needs_ok: true }, map: '/area' }, opts)
    end

    it 'should accept a frozen options hash' do
      opts = { conditions: { needs_ok: true } }.freeze
      mock_app_needing_ok do
        controller(:a, opts) { get(:index) { 'a' } }
        controller(:b, opts) { get(:index) { 'b' } }
      end
      %w[a b].each do |name|
        get "/#{name}"
        assert_equal 'no ok', body
        get "/#{name}", ok: 1
        assert_equal name, body
      end
    end

    it 'should accept a frozen parent list and a parent declared inside the controller' do
      mock_app do
        controller(:product, parent: [:shop].freeze) do
          parent :category
          get(:show) { 'product' }
        end
      end
      get '/shop/1/category/2/product/show'
      assert_equal 'product', body
    end

    it 'should leave the options given to a parent unchanged' do
      opts = { map: 'store', optional: true }.freeze
      first = Padrino::Routing::Parent.new(:a, opts)
      second = Padrino::Routing::Parent.new(:b, opts)
      assert_equal ['store', true], [first.map, first.optional]
      assert_equal ['store', true], [second.map, second.optional]
    end

    it 'should keep the fragment of a params hash used for several urls' do
      mock_app { get(:show, with: :id) { 'show' } }
      params = { id: 1, fragment: 'top' }
      assert_equal '/show/1#top', @app.url(:show, params)
      assert_equal '/show/1#top', @app.url(:show, params)
      assert_equal '/show/1', @app.url(:show, { id: 1 }.freeze)
    end

    it 'should not add a parent declared in a controller to the parents it was given' do
      parents = [:shop]
      mock_app do
        controller(:product, parent: parents) do
          parent :category
          get(:show) { 'product' }
        end
        controller(:item, parent: parents) { get(:show) { 'item' } }
      end
      get '/shop/1/category/2/product/show'
      assert_equal 'product', body
      get '/shop/1/item/show'
      assert_equal 'item', body
      get '/shop/1/category/2/item/show'
      assert_equal 404, status
      assert_equal [:shop], parents
    end
  end

  describe 'nested controller conditions' do
    def mock_protected_app(&block)
      mock_app do
        set(:protect) { |on| condition { halt 403, 'no ok' unless params[:ok] } if on }
        set(:vip) { |on| condition { halt 403, 'no vip' unless params[:vip] } if on }
        instance_eval(&block)
      end
    end

    it 'should add the nested controller conditions to the outer ones' do
      mock_protected_app do
        controller :admin, conditions: { protect: true } do
          controller :posts, conditions: { vip: true } do
            get(:index) { 'posts' }
            controller(:comments) { get(:index) { 'comments' } }
          end
        end
      end
      %w[/posts /comments].each do |path|
        get path, vip: 1
        assert_equal 'no ok', body
        get path, ok: 1
        assert_equal 'no vip', body
        get path, ok: 1, vip: 1
        assert_equal 200, status
      end
    end

    it 'should let the nested controller conditions override the same outer key' do
      mock_protected_app do
        controller :admin, conditions: { protect: true, vip: true } do
          controller(:posts, conditions: { protect: false }) { get(:index) { 'posts' } }
        end
      end
      get '/posts'
      assert_equal 'no vip', body
      get '/posts', vip: 1
      assert_equal 'posts', body
    end

    it 'should apply the outer conditions to a nested controller unless a route overrides them' do
      mock_protected_app do
        controller :admin, conditions: { protect: true } do
          controller :posts do
            get(:index) { 'posts' }
            get(:open, protect: false) { 'open' }
          end
        end
      end
      get '/posts'
      assert_equal 'no ok', body
      get '/posts', ok: 1
      assert_equal 'posts', body
      get '/posts/open'
      assert_equal 'open', body
    end

    it 'should restore the outer and top-level conditions after a nested controller' do
      mock_protected_app do
        controller :admin, conditions: { protect: true } do
          controller(:posts, conditions: { vip: true }) { get(:index) { 'posts' } }
          get(:show) { 'show' }
        end
        get(:top) { 'top' }
      end
      get '/posts', vip: 1
      assert_equal 'no ok', body
      get '/admin/show'
      assert_equal 'no ok', body
      get '/admin/show', ok: 1
      assert_equal 'show', body
      get '/top'
      assert_equal 'top', body
    end
  end

  it 'should parse params with class level provides' do
    mock_app do
      controllers :posts, provides: %i[html js] do
        post(:create, map: '/foo/:bar/:baz/:id') do
          "POST CREATE #{params[:bar]} - #{params[:baz]} - #{params[:id]}"
        end
      end
      controllers :topics, provides: %i[js html] do
        get(:show, map: '/foo/:bar/:baz/:id') { render 'topics/show' }
        post(:create, map: '/foo/:bar/:baz') { "TOPICS CREATE #{params[:bar]} - #{params[:baz]}" }
      end
    end
    post '/foo/bar/baz.js'
    assert_equal 'TOPICS CREATE bar - baz', body, 'should parse params with explicit .js'
    post @app.url(:topics, :create, format: :js, bar: 'bar', baz: 'baz')
    assert_equal 'TOPICS CREATE bar - baz', body, 'should parse params from generated url'
    post '/foo/bar/baz/5.js'
    assert_equal 'POST CREATE bar - baz - 5', body
    post @app.url(:posts, :create, format: :js, bar: 'bar', baz: 'baz', id: 5)
    assert_equal 'POST CREATE bar - baz - 5', body
  end

  it 'should parse params properly with inline provides' do
    mock_app do
      controllers :posts do
        post(:create, map: '/foo/:bar/:baz/:id', provides: %i[html js]) do
          "POST CREATE #{params[:bar]} - #{params[:baz]} - #{params[:id]}"
        end
      end
      controllers :topics do
        get(:show, map: '/foo/:bar/:baz/:id', provides: %i[html js]) { render 'topics/show' }
        post(:create, map: '/foo/:bar/:baz', provides: %i[html js]) { "TOPICS CREATE #{params[:bar]} - #{params[:baz]}" }
      end
    end
    post @app.url(:topics, :create, format: :js, bar: 'bar', baz: 'baz')
    assert_equal 'TOPICS CREATE bar - baz', body, 'should properly post to topics create action'
    post @app.url(:posts, :create, format: :js, bar: 'bar', baz: 'baz', id: 5)
    assert_equal 'POST CREATE bar - baz - 5', body, 'should properly post to create action'
  end

  it 'should have overideable format' do
    ::Rack::Mime::MIME_TYPES['.other'] = 'text/html'
    mock_app do
      before do
        params[:format] ||= :other
      end
      get('/format_test', provides: %i[html other]) { content_type.to_s }
    end
    get '/format_test'
    assert_equal 'other', body
    ::Rack::Mime::MIME_TYPES.delete('.other')
  end

  it 'should invokes handlers registered with ::error when raised' do
    mock_app do
      set :raise_errors, false
      error(FooError) { 'Foo!' }
      get '/' do
        raise FooError
      end
    end
    get '/'
    assert_equal 500, status
    assert_equal 'Foo!', body
  end

  it 'should have MethodOverride middleware' do
    mock_app do
      put('/') { 'okay' }
    end
    assert @app.method_override?
    post '/', { '_method' => 'PUT' }, {}
    assert_equal 200, status
    assert_equal 'okay', body
  end

  it 'should return value from params' do
    mock_app do
      get('/foo/:bar') { raise "'bar' should be a string" unless params[:bar].is_a? String }
    end
    get '/foo/50'
    assert ok?
  end

  it 'should return params as a HashWithIndifferentAccess object via GET' do
    mock_app do
      get('/foo/:bar') { "#{params['bar']} #{params[:bar]}" }
      get(:foo, map: '/prefix/:var') { "#{params['var']} #{params[:var]}" }
    end

    get('/foo/some_text')
    assert_equal 'some_text some_text', body

    get('/prefix/var')
    assert_equal 'var var', body
  end

  it 'should return params as a HashWithIndifferentAccess object via POST' do
    mock_app do
      post('/user') do
        "#{params['user']['full_name']} #{params[:user][:full_name]}"
      end
    end

    post '/user', { user: { full_name: 'example user' } }
    assert_equal 'example user example user', body

    post '/user', { 'user' => { 'full_name' => 'example user' } }
    assert_equal 'example user example user', body
  end

  it 'should have MethodOverride middleware with more options' do
    mock_app do
      put('/hi', provides: [:json]) { 'hi' }
    end
    post '/hi', { '_method' => 'PUT' }
    assert_equal 200, status
    assert_equal 'hi', body
    post '/hi.json', { '_method' => 'PUT' }
    assert_equal 200, status
    assert_equal 'hi', body
    post '/hi.json'
    assert_equal 405, status
  end

  it 'should parse nested params' do
    mock_app do
      get(:index) { format('%s %s', params[:account][:name], params[:account][:surname]) }
    end
    get "/?#{Padrino::Utils.build_uri_query(account: { name: 'foo', surname: 'bar' })}"
    assert_equal 'foo bar', body
    get @app.url(:index, 'account[name]' => 'foo', 'account[surname]' => 'bar')
    assert_equal 'foo bar', body
  end

  it 'should render sinatra NotFound page' do
    mock_app { set :environment, :development }
    get '/'
    assert_equal 404, status
    assert_match(/Not Found/, body)
  end

  it 'should render a custom NotFound page' do
    mock_app do
      error(Sinatra::NotFound) { 'not found' }
    end
    get '/'
    assert_equal 404, status
    assert_match(/not found/, body)
  end

  it 'should render a custom 404 page using not_found' do
    mock_app do
      not_found { 'custom 404 not found' }
    end
    get '/'
    assert_equal 404, status
    assert_equal 'custom 404 not found', body
  end

  it 'should render a custom error page using error method' do
    mock_app do
      error(404) { 'custom 404 error' }
    end
    get '/'
    assert_equal 404, status
    assert_equal 'custom 404 error', body
  end

  it 'should render a custom 403 page' do
    mock_app do
      error(403) { 'custom 403 not found' }
      get('/') { status 403 }
    end
    get '/'
    assert_equal 403, status
    assert_equal 'custom 403 not found', body
  end

  it 'should recognize paths' do
    mock_app do
      controller :foo do
        get(:bar, map: '/my/:id/custom-route') {}
      end
      get(:simple, map: '/simple/:id') {}
      get(:with_format, with: :id, provides: :js) {}
    end
    assert_equal [:"foo bar", { 'id' => 'fantastic' }], @app.recognize_path(@app.url(:foo, :bar, id: :fantastic))
    assert_equal [:"foo bar", { 'id' => '18' }], @app.recognize_path(@app.url(:foo, :bar, id: 18))
    assert_equal [:simple, { 'id' => 'bar' }], @app.recognize_path(@app.url(:simple, id: 'bar'))
    assert_equal [:simple, { 'id' => 'true' }], @app.recognize_path(@app.url(:simple, id: true))
    assert_equal [:simple, { 'id' => '9' }], @app.recognize_path(@app.url(:simple, id: 9))
    assert_equal [:with_format, { 'id' => 'bar', 'format' => 'js' }], @app.recognize_path(@app.url(:with_format, id: 'bar', format: :js))
    assert_equal [:with_format, { 'id' => 'true', 'format' => 'js' }], @app.recognize_path(@app.url(:with_format, id: true, format: 'js'))
    assert_equal [:with_format, { 'id' => '9', 'format' => 'js' }], @app.recognize_path(@app.url(:with_format, id: 9, format: :js))
  end

  it 'should recognize an encoded path as a request to it is routed' do
    mock_app do
      get(:show, map: '/:name/q') { params[:name] }
      get(:cafe, map: "/caf\u00e9/x") { 'cafe' }
    end
    get '/caf%C3%A9/x'
    assert_equal 'cafe', body
    assert_equal [:cafe, {}], @app.recognize_path('/caf%C3%A9/x')
    get '/a%2520b/q'
    assert_equal 'a%20b', body
    assert_equal [:show, { 'name' => 'a%20b' }], @app.recognize_path('/a%2520b/q')
    assert_equal [:show, { 'name' => "caf\u00e9" }], @app.recognize_path(@app.url(:show, name: "caf\u00e9"))
  end

  it 'should recognize no route for a path no route matches' do
    mock_app { get(:show, map: '/:name/q') {} }
    assert_nil @app.recognize_path('/o')
    assert_nil @app.recognize_path('/%ff/q')
  end

  it 'should not route a non-ASCII path to a Regexp route fixed to another encoding' do
    mock_app do
      get(%r{/caf\xC3\xA9}n) { 'bytes' }
      get('/:name') { "name #{params[:name]}" }
    end
    get '/caf%C3%A9'
    assert_equal [200, "name caf\u00e9"], [status, body]
    get '/cafe'
    assert_equal [200, 'name cafe'], [status, body]
  end

  it 'should not route a short non-ASCII path to a Regexp route fixed to another encoding' do
    mock_app do
      get(%r{/\xC3\xA9}n) { 'bytes' }
      get(:show, map: '/:name') { "name #{params[:name]}" }
    end
    get '/%C3%A9'
    assert_equal [200, "name \u00e9"], [status, body]
    assert_equal [:show, { 'name' => "\u00e9" }], @app.recognize_path('/%C3%A9')
  end

  it 'should keep a numbered backreference in a Regexp route' do
    mock_app do
      get(%r{/(\w)\1}) { "double #{params[:captures].first}" }
      get('/:name') { "name #{params[:name]}" }
    end
    get '/aa'
    assert_equal 'double a', body
    get '/ab'
    assert_equal 'name ab', body
  end

  it 'should have current_path' do
    mock_app do
      controller :foo do
        get(:index) { current_path }
        get :bar, map: '/paginate/:page' do
          current_path
        end
        get(:after) { current_path }
      end
    end
    get '/paginate/10'
    assert_equal '/paginate/10', body
    get '/foo/after'
    assert_equal '/foo/after', body
    get '/foo'
    assert_equal '/foo', body
  end

  it 'should accept :map and :parent' do
    mock_app do
      controller :posts do
        get :show, parent: :users, map: 'posts/:id' do
          "#{params[:user_id]}-#{params[:id]}"
        end
      end
    end
    get '/users/123/posts/321'
    assert_equal '123-321', body
  end

  it 'should change params in current_path' do
    mock_app do
      get :index, map: '/paginate/:page' do
        current_path(page: 66)
      end
    end
    get @app.url(:index, page: 10)
    assert_equal '/paginate/66', body
  end

  it 'should not route get :users, with: :id to /users//' do
    mock_app do
      get(:users, with: :id) { 'boo' }
    end
    get '/users//'
    assert_equal 404, status
  end

  it 'should support splat params' do
    mock_app do
      get '/say/*/to/*' do
        params[:splat].inspect
      end
    end
    get '/say/hello/to/world'
    assert_equal %(["hello", "world"]), body
  end

  it 'should recognize the route containing splat params if path is ended with slash' do
    mock_app do
      get '/splat/*' do
        'slash!'
      end
    end
    get '/splat'
    assert_equal 404, status
    get '/splat/'
    assert_equal 'slash!', body
  end

  it 'should match correctly paths even if the free regex route exists' do
    mock_app do
      get %r{/b/(?<aa>\w+)/(?<bb>\w+)} do
        'free regex'
      end

      put '/b/:b/:c', csrf_protection: false do
        params.to_json
      end
    end
    put '/b/x/y'
    assert_equal '{"b":"x","c":"y"}', body
  end

  it 'should support named captures like %r{/hello/(?<person>[^/?#]+)} on Ruby >= 1.9' do
    mock_app do
      get Regexp.new('/hello/(?<person>[^/?#]+)') do
        "Hello #{params['person']}"
      end
    end
    get '/hello/Frank'
    assert_equal 'Hello Frank', body
  end

  it 'supports regular expression look-alike routes' do
    mock_app do
      get(RegexpLookAlike.new) do
        [params[:one], params[:two], params[:three], params[:four]].join(' ')
      end
    end

    get '/this/is/a/test/'
    assert ok?
    assert_equal 'this is a test', body
  end

  it 'uses optional block passed to pass as route block if no other route is found' do
    mock_app do
      get '/' do
        pass do
          'this'
        end
        'not this'
      end
    end

    get '/'
    assert ok?
    assert_equal 'this', body
  end

  it 'supports mixing multiple splat params like /*/foo/*/* as block parameters' do
    mock_app do
      get '/*/foo/*/*' do |foo, bar, baz|
        "#{foo}, #{bar}, #{baz}"
      end
    end

    get '/bar/foo/bling/baz/boom'
    assert ok?
    assert_equal 'bar, bling, baz/boom', body
  end

  it 'should be able to use PathRouter#recognize to recognize routes' do
    mock_app do
      get(:sample) {}
    end
    env = Rack::MockRequest.env_for('/sample')
    request = Rack::Request.new(env)
    assert_equal :sample, @app.router.recognize(request).first.name
  end

  it 'should be able to use PathRouter#recognize to recognize routes by using Rack::MockRequest' do
    mock_app do
      get(:mock_sample) {}
    end
    env = Rack::MockRequest.env_for('/mock_sample')
    assert_equal :mock_sample, @app.router.recognize(env).first.name
    env = Rack::MockRequest.env_for('/invalid')
    assert_empty @app.router.recognize(env)
  end

  it 'should be able to use params after sending request' do
    mock_app do
      get('/foo/:id') { params.inspect }
    end
    get '/foo/123'
    assert_equal({ 'id' => '123' }, Thread.current['padrino.instance'].instance_variable_get(:@params))
  end

  it 'should raise an exception if block arity is not same with captured params size' do
    assert_raises(Padrino::Routing::BlockArityError) do
      mock_app do
        get('/sample/:a/:b') { |a| }
      end
    end
  end

  it 'should pass Regexp captures as block parameters when the Regexp has other groups' do
    mock_app do
      get(%r{/(?:x|y)/(\d+)}) { |id| "id=#{id}" }
      get(%r{/(?i:case)/(\d+)/(\w+)}) { |id, name| "#{id}-#{name}" }
      get(%r{/look(?=ahead)ahead/(\d+)}) { |id| "ahead=#{id}" }
    end
    get '/y/7'
    assert_equal 'id=7', body
    get '/CASE/8/ada'
    assert_equal '8-ada', body
    get '/lookahead/9'
    assert_equal 'ahead=9', body
  end

  it 'should count only the capture groups of a Regexp route with escaped parentheses' do
    mock_app do
      get(%r{/plain}) { 'plain' }
      get(%r{/a\(b\)/(\d+)}) { |id| "escaped=#{id}" }
    end
    get '/plain'
    assert_equal 'plain', body
    get '/a(b)/6'
    assert_equal 'escaped=6', body
  end

  it 'should define a binary Regexp route with a byte that is not valid UTF-8' do
    mock_app do
      get(%r{/\xff/(\d+)}n) { |id| id }
    end
    get '/plain-miss'
    assert_equal 404, status
  end

  it 'should pass one value per name for a Regexp route with a repeated capture name' do
    mock_app do
      get(%r{/alt/(?<a>x)|/alt/(?<a>y)}) { |a| "a=#{a}:#{params[:a]}" }
      get(%r{/seq/(?<b>\w+)/(?<b>\w+)}) { |b| "b=#{b}" }
      get(%r{/after/(?<c>x)|/after/(?<c>y)/(?<z>\d+)}) { |c, z| "c=#{c} z=#{z}:#{params[:z]}" }
      get(%r{/uni/(?<ñ>x)|/uni/(?<ñ>y)}) { |n| "n=#{n}:#{params['ñ']}" }
    end
    get '/alt/y'
    assert_equal 'a=y:y', body
    get '/seq/x/y'
    assert_equal 'b=x', body
    get '/after/y/7'
    assert_equal 'c=y z=7:7', body
    get '/uni/y?%C3%B1=q'
    assert_equal 'n=y:y', body
  end

  it 'should count only the names of a Regexp route with named and other groups' do
    mock_app do
      get(Regexp.new('/mix/(?<a>\\w+)/(\\d+)')) { |a| "a=#{a}" }
      get(%r{/nest/(?<a>(?<b>x)y)}) { |a, b| "#{a}-#{b}" }
    end
    get '/mix/q/5'
    assert_equal 'a=q', body
    get '/nest/xy'
    assert_equal 'xy-x', body
  end

  it 'should raise an exception if block arity is not the Regexp capture count' do
    assert_raises(Padrino::Routing::BlockArityError) do
      mock_app do
        get(%r{/(?:x|y)/(\d+)}) { |a, b| }
      end
    end
    assert_raises(Padrino::Routing::BlockArityError) do
      mock_app do
        get(%r{/plain}) { |a| }
      end
    end
    assert_raises(Padrino::Routing::BlockArityError) do
      mock_app do
        get(%r{/(?<a>x)|/(?<a>y)}) { |a, b| }
      end
    end
  end

  it 'should pass format value as a block parameter' do
    mock_app do
      get '/sample/:a/:b', provides: :xml do |a, b, format|
        "#{a}, #{b}, #{format}"
      end
    end
    get '/sample/foo/bar'
    assert_equal 'foo, bar, ', body
    get '/sample/foo/bar.xml'
    assert_equal 'foo, bar, xml', body
  end

  it 'should allow negative arity in route block' do
    mock_app do
      get('/:a/sample/*/*') { |*all| }
    end
  end

  it 'should be able to use splat and named captues' do
    mock_app do
      get('/:a/:b/*/*/*') { |a, b, *splats| "#{a}, #{b}, (#{splats * ','})" }
    end
    get '/123/456/a/b/c'
    assert_equal '123, 456, (a,b,c)', body
  end

  it 'can modify the request' do
    mock_app do
      get('/foo') { request.path_info = '/bar'; pass }
      get('/bar') { 'bar' }
    end

    get '/foo'
    assert ok?
    assert_equal 'bar', body
  end

  it 'should generate urls and absolute urls' do
    mock_app do
      get(:index) { settings.url(:index) }
      get(:absolute) { settings.absolute_url(:absolute) }
    end
    get '/'
    assert_equal '/', body
    get '/absolute'
    assert_equal 'http://localhost/absolute', body
    @app.set :base_url, 'http://example.com'
    get '/absolute'
    assert_equal 'http://example.com/absolute', body
  end

  it 'should not match if route regexps matches with incorrect_path[0..2]' do
    mock_app do
      get(:index) { 'bork' }
      get('/foo') { 'foo' }
    end
    get '/'
    assert_equal 200, status
    get '/a'
    assert_equal 404, status
    get '/foo'
    assert_equal 200, status
    get '/fo'
    assert_equal 404, status
  end

  it "should maintain Sinatra's params indifference" do
    mock_app do
      get '/update', with: :id do
        "#{params[:product]['title']}==#{params[:product][:title]}"
      end
    end
    get '/update/1?product[title]=test'
    assert_equal 'test==test', body
  end

  it 'prevent overwriting params by given query' do
    mock_app do
      get '/prohibit/:id' do
        params[:id]
      end
    end
    get '/prohibit/123?id=456'
    assert_equal '123', body
  end

  it 'functions in a standalone app' do
    mock_app(Sinatra::Application) do
      register Padrino::Routing
      get(:index) { 'Standalone' }
    end
    get '/'
    assert_equal 200, status
  end

  it 'functions in a standalone app that has a public folder' do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, 'public'))
      File.write(File.join(root, 'public', 'a.txt'), 'static')
      mock_app(Sinatra::Application) do
        set :root, root
        register Padrino::Routing
        get(:index) { 'Standalone' }
      end
      get '/'
      assert_equal 200, status
      assert_equal 'Standalone', body
      get '/a.txt'
      assert_equal 'static', body
    end
  end

  describe "env['sinatra.route']" do
    it 'names the root route /' do
      mock_app do
        get(:index) { env['sinatra.route'] }
        controller(:admin) { get(:index) { env['sinatra.route'] } }
      end
      get '/'
      assert_equal 'GET /', body
      get '/admin'
      assert_equal 'GET /admin', body
    end

    it 'holds the verb and the pattern, as Sinatra writes it' do
      mock_app do
        get(:index, map: '/posts') { env['sinatra.route'] }
        get('/posts/:id') { env['sinatra.route'] }
        post('/posts/:id') { env['sinatra.route'] }
      end
      get '/posts'
      assert_equal 'GET /posts', body
      get '/posts/1'
      assert_equal 'GET /posts/:id', body
      post '/posts/1'
      assert_equal 'POST /posts/:id', body
    end

    it 'writes a regexp the way Sinatra does' do
      mock_app do
        get(%r{/plain/(\d+)}) { env['sinatra.route'] }
        get(%r{/flagged/(\d+)}i) { env['sinatra.route'] }
        get(%r{/spaced/ (\d+)}x) { env['sinatra.route'] }
      end
      get '/plain/1'
      assert_equal 'GET \/plain\/(\d+)', body
      get '/flagged/1'
      assert_equal 'GET (?i-mx:\/flagged\/(\d+))', body
      get '/spaced/1'
      assert_equal 'GET /spaced/(\d+)', body
    end

    it 'names a regexp with anchors, which Sinatra refuses' do
      mock_app do
        get(%r{^/anchored$}) { env['sinatra.route'] }
      end
      get '/anchored'
      assert_equal 'GET ^\/anchored$', body
    end

    it 'includes the controller prefix, the parent and the with params' do
      mock_app do
        controller :admin do
          get(:index) { env['sinatra.route'] }
          get(:show, with: :id) { env['sinatra.route'] }
        end
        controller :items, parent: :user do
          get(:index) { env['sinatra.route'] }
        end
      end
      get '/admin'
      assert_equal 'GET /admin', body
      get '/admin/show/1'
      assert_equal 'GET /admin/show/:id', body
      get '/user/1/items'
      assert_equal 'GET /user/:user_id/items', body
    end

    it 'keeps the format of a route with provides in the pattern' do
      mock_app do
        get(:index, map: '/feed', provides: %i[html json]) { env['sinatra.route'] }
      end
      get '/feed.json'
      assert_equal 'GET /feed(.:format)?', body
      get '/feed'
      assert_equal 'GET /feed(.:format)?', body
    end

    it 'is set for after filters, and not yet for before filters, as in Sinatra' do
      seen = []
      mock_app do
        before { seen << [:before, env['sinatra.route']] }
        after { seen << [:after, env['sinatra.route']] }
        controller :admin do
          before { seen << [:controller_before, env['sinatra.route']] }
          after { seen << [:controller_after, env['sinatra.route']] }
          get(:show, with: :id) { 'ok' }
        end
      end
      get '/admin/show/1'
      assert_equal 200, status
      assert_equal [
        [:before, nil],
        [:controller_before, nil],
        [:controller_after, 'GET /admin/show/:id'],
        [:after, 'GET /admin/show/:id']
      ], seen
    end

    it 'stays unset when a before filter halts' do
      mock_app do
        before { halt 403, env.key?('sinatra.route').to_s }
        get('/secret') { 'never' }
      end
      get '/secret'
      assert_equal 403, status
      assert_equal 'false', body
    end

    it 'reaches an error handler reached from a route' do
      mock_app do
        set :raise_errors, false
        set :show_exceptions, false
        error(FooError) { env['sinatra.route'] }
        get('/boom/:id') { raise FooError }
      end
      get '/boom/1'
      assert_equal 500, status
      assert_equal 'GET /boom/:id', body
    end

    it 'names the route that answers after a pass' do
      seen = []
      mock_app do
        after { seen << env['sinatra.route'] }
        get('/posts/:id') { pass }
        get('/posts/*rest') { env['sinatra.route'] }
      end
      get '/posts/1'
      assert_equal 'GET /posts/*rest', body
      assert_equal ['GET /posts/*rest'], seen
    end

    it 'names a HEAD request as HEAD' do
      seen = []
      mock_app do
        after { seen << env['sinatra.route'] }
        get('/posts/:id') { 'ok' }
      end
      head '/posts/1'
      assert_equal 200, status
      assert_equal ['HEAD /posts/:id'], seen
    end

    it 'stays unset for a request that matches no route' do
      seen = []
      mock_app do
        before { seen << env.key?('sinatra.route') }
        not_found { env.key?('sinatra.route').to_s }
        get('/posts') { 'ok' }
      end
      get '/nothing'
      assert_equal 404, status
      assert_equal 'false', body
      assert_equal [false], seen
    end

    it 'stays unset when only the verb differs' do
      mock_app do
        error(405) { env.key?('sinatra.route').to_s }
        get('/posts') { 'ok' }
      end
      post '/posts'
      assert_equal 405, status
      assert_equal 'false', body
    end

    it 'stays unset when the only matching route fails its condition' do
      mock_app do
        not_found { env.key?('sinatra.route').to_s }
        get('/feed', provides: :json) { 'ok' }
        condition { false }
        get('/hidden') { 'ok' }
        get('/bots', agent: /bot/) { 'ok' }
      end
      ['/feed.xml', '/hidden', '/bots'].each do |path|
        get path
        assert_equal 404, status
        assert_equal 'false', body
      end
    end

    it 'stays unset when a condition calls pass' do
      mock_app do
        not_found { env.key?('sinatra.route').to_s }
        condition { pass }
        get('/cp') { 'never' }
      end
      get '/cp'
      assert_equal 404, status
      assert_equal 'false', body
    end

    it 'keeps the passed route when the next route fails its condition' do
      mock_app do
        not_found { env['sinatra.route'] }
        get('/posts/:id') { pass }
        condition { false }
        get('/posts/*rest') { 'never' }
      end
      get '/posts/1'
      assert_equal 404, status
      assert_equal 'GET /posts/:id', body
    end

    it 'leaves out the mount path, at the root and under a sub-path' do
      mock_app do
        get('/posts/:id') { env['sinatra.route'] }
      end
      map = Padrino::Router.new({ path: '/', to: @app }, { path: '/blog', to: @app })
      outer_env = nil
      outer = lambda { |env|
        outer_env = env
        map.call(env)
      }

      assert_equal 'GET /posts/:id', Rack::MockRequest.new(outer).get('/posts/1').body
      assert_equal 'GET /posts/:id', Rack::MockRequest.new(outer).get('/blog/posts/1').body
      assert_equal 'GET /posts/:id', outer_env['sinatra.route']
    end
  end

  describe 'route matching' do
    it 'matches the path a route rewrote before passing' do
      mock_app do
        get(:rewrite, map: '/rewrite/:id') do
          request.path_info = '/target'
          pass
        end
        get(:in_place, map: '/in_place/:id') do
          request.path_info.replace('/target')
          pass
        end
        get(:target, map: '/target') { 'target' }
      end
      get '/rewrite/1'
      assert_equal 200, status
      assert_equal 'target', body
      get '/in_place/1'
      assert_equal 200, status
      assert_equal 'target', body
    end

    it 'keeps serving its routes when a route is added after a request' do
      mock_app do
        get('/first') { 'first' }
      end
      get '/first'
      @app.get('/second') { 'second' }
      get '/first'
      assert_equal 'first', body
      get '/m'
      assert_equal 404, status
      get '/missing'
      assert_equal 404, status
    end

    it 'keeps serving its routes when routes are removed or inserted after a request' do
      mock_app do
        get(:gone, map: '/gone') { 'gone' }
        get(:abc, map: '/abc') { 'abc' }
        get(:cap, map: '/:x') { 'cap' }
      end
      get '/abc'
      @app.router.routes.reject! { |route| route.name == :gone }
      get '/abc'
      assert_equal 'abc', body
      get '/zz'
      assert_equal 'cap', body
      @app.router.routes.unshift(Padrino::PathRouter::Route.new('/new', :get))
      get '/abc'
      assert_equal 'abc', body
      get '/gone'
      assert_equal 'cap', body
    end

    it 'keeps serving its routes when routes are reordered after a request' do
      mock_app do
        get('/abc') { 'abc' }
        get('/abd') { 'abd' }
        get('/zzz') { 'zzz' }
      end
      get '/abc'
      routes = @app.router.routes
      first = routes.index { |route| route.original_path == '/abc' && route.verb == 'GET' }
      last = routes.rindex { |route| route.original_path == '/zzz' && route.verb == 'GET' }
      routes[first], routes[last] = routes[last], routes[first]
      get '/abc'
      assert_equal 200, status
      assert_equal 'abc', body
      get '/zzz'
      assert_equal 'zzz', body
    end

    it 'matches routes whose pattern starts with an optional or variable part' do
      mock_app do
        get('/colou?r') { 'color' }
        get('/xy?z') { 'optional' }
        get('/one|/two') { 'union' }
        get('/:lang/start') { 'capture' }
        get('/*/files') { 'splat' }
        get('/ab') { 'short' }
        get(%r{/rx[0-9]+}) { 'regexp' }
      end
      { '/color' => 'color', '/colour' => 'color', '/xz' => 'optional', '/xyz' => 'optional', '/two' => 'union', '/de/start' => 'capture',
        '/a/b/files' => 'splat', '/ab' => 'short', '/ab/' => 'short', '/rx12' => 'regexp' }.each do |path, expected|
        get path
        assert_equal expected, body, path
      end
    end

    it 'picks the routes to try by the decoded path' do
      mock_app do
        get('/abc/first') { 'first' }
        get('/ABC/x') { 'upper' }
        get('/a/') { 'slash' }
      end
      get '/%61bc/first'
      assert_equal 200, status
      assert_equal 'first', body
      get '/ABC/x'
      assert_equal 200, status
      assert_equal 'upper', body
      get '/a/'
      assert_equal 200, status
      assert_equal 'slash', body
    end

    it 'lets a StopIteration raised in a route reach the error handlers' do
      mock_app do
        set :raise_errors, false
        set :show_exceptions, false
        get('/boom') { [].each.next }
        error(StopIteration) { 'handled' }
      end
      get '/boom'
      assert_equal 500, status
      assert_equal 'handled', body
    end

    it 'serves a route when an earlier route for another verb matches the path' do
      mock_app do
        set :raise_errors, false
        set :show_exceptions, false
        post('(/:lang)?') { 'post' }
        get('/') { 'root' }
      end
      get '/'
      assert_equal 200, status
      assert_equal 'root', body
    end

    it 'tries routes in the order they were defined, whatever their pattern starts with' do
      mock_app do
        get('/abc/first') { 'literal' }
        get('/:name/first') { 'capture' }
        get('/:name/second') { 'capture' }
        get('/abc/second') { 'literal' }
      end
      get '/abc/first'
      assert_equal 'literal', body
      get '/abc/second'
      assert_equal 'capture', body
    end
  end

  describe 'url generation after routes change' do
    it 'finds a renamed route by its new name' do
      mock_app do
        get(:old, map: '/page') { 'page' }
      end
      assert_equal '/page', @app.url(:old)
      @app.routes.each { |route| route.name = :new if route.name == :old }
      assert_equal '/page', @app.url(:new)
      assert_raises(Padrino::Routing::UnrecognizedException) { @app.url(:old) }
    end

    it 'uses the routes defined after reset_routes!' do
      mock_app do
        get(:page, map: '/old') { 'old' }
      end
      assert_equal '/old', @app.url(:page)
      @app.reset_routes!
      assert_raises(Padrino::Routing::UnrecognizedException) { @app.url(:page) }
      @app.get(:page, map: '/new') { 'new' }
      assert_equal '/new', @app.url(:page)
    end

    it 'finds no route deleted from the routes' do
      mock_app do
        get(:gone, map: '/gone') { 'gone' }
      end
      assert_equal '/gone', @app.url(:gone)
      @app.router.routes.reject! { |route| route.name == :gone }
      assert_raises(Padrino::Routing::UnrecognizedException) { @app.url(:gone) }
    end

    it 'finds a route pushed onto the routes by its new name after a rename' do
      mock_app do
        get(:index) { 'index' }
      end
      route = Padrino::PathRouter::Route.new('/page', :get, name: :old)
      @app.router.routes << route
      assert_equal '/page', @app.url(:old)
      route.name = :new
      assert_equal '/page', @app.url(:new)
      assert_raises(Padrino::Routing::UnrecognizedException) { @app.url(:old) }
    end

    it 'keeps the router a route was added to when another router indexes it' do
      owner = Padrino::PathRouter.new
      route = owner.add(:get, '/shared', name: :old)
      owner.path(:old)
      other = Padrino::PathRouter.new
      other.routes << route
      other.path(:old)
      route.name = :new
      assert_equal '/shared', owner.path(:new)
    end

    it 'finds a route added to the router with a name' do
      router = Padrino::PathRouter.new
      router.add(:get, '/one', name: :one)
      assert_equal '/one', router.path(:one)
      router.add(:get, '/two', name: :two)
      assert_equal '/two', router.path(:two)
      router.routes.pop
      router.add(:get, '/three', name: :three)
      assert_equal '/three', router.path(:three)
    end

    it 'finds the routes added to the router after reset!' do
      router = Padrino::PathRouter.new
      router.add(:get, '/old', name: :page)
      assert_equal '/old', router.path(:page)
      router.reset!
      router.routes << Padrino::PathRouter::Route.new('/new', :get, name: :page)
      assert_equal '/new', router.path(:page)
    end

    it 'picks the first route of a name in the order requests try them' do
      mock_app do
        get(:page, map: '/low', priority: :low) { 'low' }
        get(:page, map: '/normal') { 'normal' }
      end
      @app.url(:page)
      get '/normal'
      assert_equal '/normal', @app.url(:page)
    end

    it 'picks the route of a name that takes the params given' do
      mock_app do
        get(:show, map: '/show/:id') { 'id' }
        get(:show, map: '/show/:id/:slug') { 'slug' }
      end
      2.times do
        assert_equal '/show/1', @app.url(:show, id: 1)
        assert_equal '/show/1/x', @app.url(:show, id: 1, slug: 'x')
        assert_equal '/show/1?ref=a', @app.url(:show, id: 1, ref: 'a')
      end
    end

    it 'expands the same url for each form of the params' do
      mock_app do
        get(:item, map: '/item/:id(.:format)?') { 'item' }
        get(:opt, map: '/opt(/:a(/:b))?') { 'opt' }
      end
      2.times do
        assert_equal '/item/7', @app.url(:item, id: 7)
        assert_equal '/item/7', @app.url(:item, 'id' => 7)
        assert_equal '/item/-7', @app.url(:item, id: -7)
        assert_equal '/item/7.json', @app.url(:item, id: '7', format: :json)
        assert_equal '/item/a%20b', @app.url(:item, id: 'a b')
        assert_equal '/opt/1/2', @app.url(:opt, a: 1, b: 2)
        assert_equal '/opt?b=2', @app.url(:opt, b: 2)
        assert_equal '/opt?b=2', @app.url(:opt, a: nil, b: 2)
        assert_equal '/opt/1/2', @app.routes.find { |route| route.name == :opt }.path(a: 1, b: 2)
        assert_equal '/opt?b=2', @app.routes.find { |route| route.name == :opt }.path(a: nil, b: 2)
      end
    end

    it 'expands values other than Strings, Symbols and Integers as before' do
      list = Class.new(Array)
      value = Class.new { def to_s; 'v1'; end }.new
      mock_app do
        get(:files, map: '/files/*') { 'files' }
        get(:opt, map: '/opt(/:a(/:b))?') { 'opt' }
      end
      2.times do
        assert_equal '/files/x', @app.url(:files, splat: 'x')
        assert_equal '/files/x', @app.url(:files, splat: list['x'])
        assert_equal '/opt/1/2', @app.url(:opt, a: 1, b: 2)
        assert_equal '/opt/v1/2', @app.url(:opt, a: value, b: 2)
        assert_equal '/opt/false/2', @app.url(:opt, a: false, b: 2)
      end
    end
  end

  describe 'single percent-decoding of route captures' do
    let(:segments) do
      {
        '%2525' => '%25',
        'a%252Fb' => 'a%2Fb',
        'a%2Fb' => 'a/b',
        'a%252Fb%2Fc' => 'a%2Fb/c',
        '%25FF' => '%FF',
        '%2541' => '%41',
        'plain' => 'plain',
        'caf%C3%A9' => "caf\u00e9",
        'caf%C3%A9%2Fx' => "caf\u00e9/x",
        '%F0%9F%98%80%2F%E2%82%AC' => "\u{1F600}/\u20AC",
        '%252e%252e' => '%2e%2e',
        'a%2F' => 'a/',
        '%2F' => '/'
      }
    end

    def build_apps
      pad = Class.new(Padrino::Application) do
        set :logging, false
        get(:param, map: '/param/:id') { params[:id] }
        get(:block, map: '/block/:id') { |id| id }
        get(:splat, map: '/splat/*') { JSON.generate(params[:splat]) }
        get(:named_splat, map: '/named_splat/*path') { params[:path] }
        get(:with_param, map: '/with', with: :id) { params[:id] }
        controller :posts, parent: :users do
          get(:show, with: :id) { JSON.generate([params[:user_id], params[:id]]) }
        end
      end
      sin = Class.new(Sinatra::Base) do
        set :protection, except: :path_traversal
        get('/param/:id') { params[:id] }
        get('/block/:id') { |id| id }
        get('/splat/*') { JSON.generate(params[:splat]) }
        get('/named_splat/*') { params[:splat].first }
        get('/with/:id') { params[:id] }
      end
      [pad, sin]
    end

    it 'decodes named params, block args, splats, with, parent, and recognize_path once as Sinatra does' do
      pad, sin = build_apps
      pad_req = Rack::MockRequest.new(pad)
      sin_req = Rack::MockRequest.new(sin)

      segments.each do |raw, expected|
        %w[/param /block /named_splat /with].each do |prefix|
          path = "#{prefix}/#{raw}"
          pad_res = pad_req.get(path)
          sin_res = sin_req.get(path)
          assert_equal 200, pad_res.status, path
          assert_equal sin_res.body, pad_res.body, path
          assert_equal expected, pad_res.body, path
          assert pad_res.body.valid_encoding?, path
        end

        splat_path = "/splat/#{raw}"
        pad_splat = pad_req.get(splat_path)
        sin_splat = sin_req.get(splat_path)
        assert_equal 200, pad_splat.status, splat_path
        assert_equal sin_splat.body, pad_splat.body, splat_path
        assert_equal [expected], JSON.parse(pad_splat.body), splat_path

        parent_res = pad_req.get("/users/#{raw}/posts/show/#{raw}")
        assert_equal 200, parent_res.status, raw
        assert_equal [expected, expected], JSON.parse(parent_res.body), raw

        recognized = pad.recognize_path("/param/#{raw}")
        assert_equal [:param, { 'id' => expected }], recognized, raw
      end
    end

    it 'decodes multiple splats independently without double decoding' do
      pad = Class.new(Padrino::Application) do
        set :logging, false
        get('/files/*.*') { JSON.generate(params[:splat]) }
      end
      sin = Class.new(Sinatra::Base) do
        set :protection, except: :path_traversal
        get('/files/*.*') { JSON.generate(params[:splat]) }
      end
      path = '/files/a%2Fb.c%252Fd'
      pad_res = Rack::MockRequest.new(pad).get(path)
      sin_res = Rack::MockRequest.new(sin).get(path)
      assert_equal 200, pad_res.status
      assert_equal sin_res.body, pad_res.body
      assert_equal ['a/b', 'c%2Fd'], JSON.parse(pad_res.body)
    end

    it 'does not match provides with a double-encoded format extension' do
      mock_app do
        get('/doc', provides: %i[json html]) { "doc:#{content_type}" }
        get('/anydoc', provides: :any) { "any:#{content_type}" }
      end
      get '/doc.%256Ason'
      assert_equal 404, status
      get '/anydoc.%256Ason'
      assert_equal 404, status
      get '/doc.%6Ason'
      assert_equal [200, 'doc:json'], [status, body]
      get '/anydoc.%6Ason'
      assert_equal [200, 'any:json'], [status, body]
    end

    it 'keeps rejecting invalid UTF-8 on single decode while preserving valid %FF from %25FF' do
      mock_app do
        get('/param/:id') { "#{params[:id]}:#{params[:id].valid_encoding?}" }
      end
      get '/param/%FF'
      assert_equal 404, status
      get '/param/%25FF'
      assert_equal [200, '%FF:true'], [status, body]
    end

    it 'decodes encoded slashes once with trailing slashes and after a filter rewrites path_info' do
      mock_app do
        get('/param/:id') { params[:id] }
        get('/rewrite/:id') do
          request.path_info = '/target/x%2Fy%252Fz'
          pass
        end
        get('/target/:id') { params[:id] }
      end
      get '/param/a%2Fb/'
      assert_equal [200, 'a/b'], [status, body]
      get '/param/a%252Fb/'
      assert_equal [200, 'a%2Fb'], [status, body]
      get '/rewrite/a%252Fb'
      assert_equal [200, 'x/y%2Fz'], [status, body]
    end

    it 'should compare an agent: Regexp that has non-ASCII characters or bytes with the bytes of the header' do
      mock_app do
        get(:by_agent, map: '/agent', agent: /café/) { 'agent' }
        get(:by_bytes, map: '/bytes', agent: /\xFF/n) { 'bytes' }
      end

      get '/agent', {}, 'HTTP_USER_AGENT' => "Bot/\xFF".b
      assert_equal 404, status

      get '/agent', {}, 'HTTP_USER_AGENT' => "Bot/caf\xC3\xA9".b
      assert_equal [200, 'agent'], [status, body]

      get '/bytes', {}, 'HTTP_USER_AGENT' => "Bot/\xFF".b
      assert_equal [200, 'bytes'], [status, body]
    end
  end

  describe 'static_headers' do
    it 'applies static_headers on GET, HEAD, Range, 304, and alongside static_cache_control' do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, 'hello.txt'), '0123456789')
        mock_app do
          set :public_folder, dir
          set :static, true
          set :static_cache_control, [:public, { max_age: 60 }]
          set :static_headers, { 'x-s' => 'yes', 'x-extra' => 'ok' }
        end

        get '/hello.txt'
        assert_equal 200, status
        assert_equal 'yes', response['x-s']
        assert_equal 'ok', response['x-extra']
        assert_equal 'public, max-age=60', response['cache-control']
        last_mod = response['last-modified']

        head '/hello.txt'
        assert_equal 200, status
        assert_equal 'yes', response['x-s']
        assert_equal '', body

        get '/hello.txt', {}, { 'HTTP_RANGE' => 'bytes=0-3' }
        assert_equal 206, status
        assert_equal 'yes', response['x-s']
        assert_equal '0123', body

        get '/hello.txt', {}, { 'HTTP_IF_MODIFIED_SINCE' => last_mod }
        assert_equal 304, status
        assert_equal 'yes', response['x-s']
        assert_equal 'public, max-age=60', response['cache-control']
      end
    end
  end

  describe 'content_type across pass' do
    it 'resets content-type and content_type reader after a route body passes' do
      mock_app do
        get('/x') { content_type :json; pass }
        get('/x') { "html ct=#{content_type.inspect}" }
      end

      get '/x'
      assert_equal 200, status
      assert_equal 'text/html;charset=utf-8', response['content-type']
      assert_equal 'html ct=nil', body
    end

    it 'resets content-type set by provides:, custom condition, or controller before when passing outside' do
      mock_app do
        set(:set_ct_cond) { |v| condition { content_type :json; v } }

        get('/prov', provides: :json) { pass }
        get('/prov') { "prov ct=#{content_type.inspect} accept=#{request.accept.first}" }

        get('/cond', set_ct_cond: false) { 'first' }
        get('/cond') { "cond ct=#{content_type.inspect}" }

        controller do
          before { content_type :json }
          get('/ctrl') { pass }
        end
        get('/ctrl') { "outside ct=#{content_type.inspect}" }
      end

      get '/prov', {}, { 'HTTP_ACCEPT' => 'application/json, text/html' }
      assert_equal 'text/html;charset=utf-8', response['content-type']
      assert_equal 'prov ct=nil accept=application/json', body

      get '/cond'
      assert_equal 'text/html;charset=utf-8', response['content-type']
      assert_equal 'cond ct=nil', body

      get '/ctrl'
      assert_equal 'text/html;charset=utf-8', response['content-type']
      assert_equal 'outside ct=nil', body
    end

    it 'keeps the content-type across pass once an app before filter set one, as Sinatra does' do
      mock_app do
        before('/app') { content_type :json }
        get('/app') { content_type :xml; pass }
        get('/app') { "app ct=#{content_type.inspect}" }

        before(:r1) { content_type :json }
        get(:r1, map: '/route_filter') { pass }
        get(:r2, map: '/route_filter') { "rf ct=#{content_type.inspect}" }

        controller do
          before { content_type :json }
          get('/same_ctrl') { content_type :xml; pass }
          get('/same_ctrl') { "ctrl ct=#{content_type.inspect}" }
        end
      end

      get '/app'
      assert_match %r{\Aapplication/xml}, response['content-type']
      assert_equal 'app ct=:xml', body

      get '/route_filter'
      assert_equal 'application/json', response['content-type']
      assert_equal 'rf ct=:json', body

      get '/same_ctrl'
      assert_equal 'application/json', response['content-type']
      assert_equal 'ctrl ct=:json', body
    end

    it 'resets content-type before pass { block }, 404, after filter, and parent app, while keeping it for error handlers' do
      after_ct = nil
      parent = Class.new(Padrino::Application) do
        get('/parent') { "parent ct=#{content_type.inspect}" }
      end
      child = Class.new(parent) do
        set :show_exceptions, false
        set :raise_errors, false
        after { after_ct = [content_type, response['content-type']] }
        not_found { "nf ct=#{content_type.inspect}" }
        error(RuntimeError) { "err ct=#{content_type.inspect}" }

        get('/parent') { content_type :json; pass }
        get('/blk') { content_type :json; pass { "blk ct=#{content_type.inspect}" } }
        get('/miss') { content_type :json; pass }
        get('/boom') { content_type :json; raise 'boom' }
      end
      @app = child

      get '/parent'
      assert_equal 'text/html;charset=utf-8', response['content-type']
      assert_equal 'parent ct=nil', body
      assert_equal [nil, nil], after_ct

      get '/blk'
      assert_equal 'text/html;charset=utf-8', response['content-type']
      assert_equal 'blk ct=nil', body

      get '/miss'
      assert_equal 404, status
      assert_equal 'text/html;charset=utf-8', response['content-type']
      assert_equal 'nf ct=nil', body

      get '/boom'
      assert_equal 500, status
      assert_equal 'application/json', response['content-type']
      assert_equal 'err ct=:json', body
    end

    it 'keeps to a before filter set type when a route deletes the header and passes' do
      mock_app do
        before { content_type :json }
        get('/x') { response.delete_header('content-type'); pass }
        get('/x') { content_type :xml; pass }
        get('/x') { "ct=#{content_type.inspect}" }
      end

      get '/x'
      assert_equal 'ct=:xml', body
    end

    it 'keeps the type an app filter sets for a later route when that route passes' do
      mock_app do
        before(:two) { content_type :json }
        get(:one, map: '/x') { pass }
        get(:two, map: '/x') { content_type(:csv) && pass }
        get(:three, map: '/x') { 'three' }
      end
      get '/x'
      assert_equal 'three', body
      assert_includes response['Content-Type'], 'text/csv'
    end

    it 'keeps the content-type a before filter set when the filter itself passes' do
      mock_app do
        before(%r{\A/api/}) { content_type :json; pass { halt 401, '{}' } }
        get('/api/me') { 'me' }
      end

      get '/api/me'
      assert_equal [401, 'application/json', '{}'], [status, response['content-type'], body]
    end

    it 'keeps the content-type an app before filter set for the routes of a parent app' do
      parent = Class.new(Padrino::Application) do
        get('/shared') { "shared ct=#{content_type.inspect}" }
        get('/once') { "once ct=#{content_type.inspect}" }
      end
      @app = Class.new(parent) do
        before('/shared') { content_type :json }
        before('/once') { content_type :json unless @done; @done = true }
        get('/shared') { pass }
        get('/once') { pass }
      end

      get '/shared'
      assert_equal ['application/json', 'shared ct=:json'], [response['content-type'], body]
      get '/once'
      assert_equal ['application/json', 'once ct=:json'], [response['content-type'], body]
    end
  end

  describe 'frozen params in dispatch!' do
    it 'copies a hash and array that already are what the request uses' do
      kept = Sinatra::IndifferentHash['tags' => ['a'.freeze]]
      middleware = Struct.new(:app) do
        define_method(:call) do |env|
          env['rack.request.query_string'] = env['QUERY_STRING']
          env['rack.request.query_hash'] = { 'filter' => kept }
          app.call(env)
        end
      end
      mock_app do
        use middleware
        get('/') { (params[:filter][:tags] << 'b').join(',') }
      end
      2.times do
        get '/'
        assert_equal 'a,b', body
        assert_equal ['a'], kept['tags']
        kept.each_value(&:freeze).freeze
      end
    end

    it 'copies a frozen param value from middleware instead of raising FrozenError' do
      frozen_val = "caf\xC3\xA9".b.freeze

      mw = Class.new do
        define_method(:initialize) { |app| @app = app }
        define_method(:call) do |env|
          env['rack.request.query_string'] = 'a=1'
          env['rack.request.query_hash'] = { 'a' => frozen_val, 'num' => 7, 'user' => { 'name' => frozen_val, 'tags' => [frozen_val, { 'n' => frozen_val }].freeze }.freeze }
          @app.call(env)
        end
      end

      mock_app do
        use mw
        get('/frz') do
          user = params[:user]
          values = [params[:a], user[:name], user[:tags][0], user[:tags][1][:n]]
          "#{values.map { |value| "#{value}:#{value.encoding.name}" }.uniq.join(',')}|#{params[:num]}"
        end
      end

      get '/frz?a=1'
      assert_equal 200, status
      assert_equal 'café:UTF-8|7', body.dup.force_encoding(Encoding::UTF_8)
      assert_equal Encoding::ASCII_8BIT, frozen_val.encoding
    end
  end
end
