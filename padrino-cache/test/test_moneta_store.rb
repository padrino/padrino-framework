require_relative 'helper'
require 'tmpdir'

describe 'Padrino::Cache - Moneta store' do
  def setup
    @test_key = "val_#{Time.now.to_i}"
  end

  def teardown
    Padrino.cache.clear
  end

  class Foo
    def bar; 'bar'; end
  end

  it "return nil trying to get a value that doesn't exist" do
    Padrino.cache.clear
    assert_nil Padrino.cache[@test_key]
  end

  it 'set and get an object with marshal' do
    Padrino.cache[@test_key] = Foo.new
    assert_equal 'bar', Padrino.cache[@test_key].bar
  end

  it 'set and get a nil value' do
    Padrino.cache[@test_key] = nil
    assert_equal '', Padrino.cache[@test_key].to_s
  end

  it 'set and get a raw value' do
    Padrino.cache[@test_key] = 'foo'
    assert_equal 'foo', Padrino.cache[@test_key]
  end

  it 'set a value that expires' do
    init_time = Time.now - 20
    Time.stub(:now, init_time) { Padrino.cache.store(@test_key, 'test', expires: 1) }
    Time.stub(:now, init_time + 20) { assert_nil Padrino.cache[@test_key] }
  end

  it 'be able to cache forever' do
    Padrino.cache.store('forever', 'cached', expires: false)
    2.times { assert_equal 'cached', Padrino.cache['forever'] }
  end

  it 'delete a value' do
    Padrino.cache[@test_key] = 'test'
    assert_equal 'test', Padrino.cache[@test_key]
    Padrino.cache.delete(@test_key)
    assert_nil Padrino.cache[@test_key]
  end
end

describe 'Padrino::Cache - thread safety' do
  # Holds the store's lock (if it has one) inside each_key while another thread writes,
  # and returns whether that write had to wait for the lock.
  def write_waits_for_lock?(store)
    store.clear
    store['held'] = 'x'
    inside = Queue.new
    release = Queue.new
    holder = Thread.new { store.each_key { inside << true; release.pop } }
    inside.pop
    writer = Thread.new { store['other'] = 'y' }
    waited = writer.join(0.2).nil?
    release << true
    [holder, writer].each(&:join)
    assert_equal 'y', store['other']
    waited
  ensure
    release&.push(true)
  end

  it 'locks the default store' do
    assert write_waits_for_lock?(Padrino.cache)
  ensure
    Padrino.cache.clear
  end

  it 'locks the in-memory stores' do
    assert write_waits_for_lock?(Padrino::Cache.new(:LRUHash))
    assert write_waits_for_lock?(Padrino::Cache.new(:Memory))
  end

  it 'keeps an explicit threadsafe option' do
    refute write_waits_for_lock?(Padrino::Cache.new(:LRUHash, threadsafe: false))
    assert write_waits_for_lock?(Padrino::Cache.new(:Memory, threadsafe: true))
  end

  it 'leaves other stores unlocked' do
    Dir.mktmpdir do |dir|
      refute write_waits_for_lock?(Padrino::Cache.new(:File, dir: dir))
    end
  end
end

describe 'Padrino::Cache - Moneta adapters when moneta is installed' do
  it 'delegates Moneta adapters and Moneta-only options without deprecation warnings' do
    _, err = capture_io do
      null_store = Padrino::Cache.new(:Null)
      assert_nil null_store['missing']

      prefixed = Padrino::Cache.new(:Memory, prefix: 'app:')
      prefixed['k'] = 'v'
      assert_equal 'v', prefixed['k']
      assert_kind_of Moneta::Proxy, prefixed
    end
    assert_equal '', err
  end

  it 'caches and expires pages, fragments, and timed entries when a Moneta store is passed as :cache' do
    require 'moneta'
    Dir.mktmpdir do |dir|
      page_hits = 0
      frag_hits = 0
      ttl_hits = 0

      _, err = capture_io do
        app = Class.new(Padrino::Application) do
          register Padrino::Cache
          register Padrino::Helpers
          enable :caching
          set :cache, Moneta.new(:File, dir: File.join(dir, 'moneta_cache'), expires: true)
          define_method(:next_frag) { frag_hits += 1 }

          get('/page', cache: true) { "page-#{page_hits += 1}" }
          get('/frag') { erb '<% cache("my_frag") do %>frag-<%= next_frag %><% end %>' }
          get('/ttl', cache: true) do
            expires 60
            "ttl-#{ttl_hits += 1}"
          end
          get('/expire') do
            expire('/page')
            expire('my_frag')
            'expired'
          end
        end

        assert_kind_of Moneta::Proxy, app.cache
        session = Rack::Test::Session.new(Rack::MockSession.new(app))
        assert_equal 'page-1', session.get('/page').body
        assert_equal 'page-1', session.get('/page').body
        assert_equal 'frag-1', session.get('/frag').body
        assert_equal 'frag-1', session.get('/frag').body
        assert_equal 'expired', session.get('/expire').body
        assert_equal 'page-2', session.get('/page').body
        assert_equal 'frag-2', session.get('/frag').body
        assert_equal 'ttl-1', session.get('/ttl').body
        assert_equal 'ttl-1', session.get('/ttl').body
        Time.stub(:now, Time.now + 61) { assert_equal 'ttl-2', session.get('/ttl').body }
      end

      assert_equal '', err
    end
  end

  it 'treats legacy Moneta :File entries in the same folder as cache misses without breaking 1.0 reads, writes, or clear' do
    require 'moneta'
    Dir.mktmpdir do |dir|
      legacy = Moneta.new(:File, dir: dir, expires: true)
      legacy['plain_key'] = 'v019'
      legacy['/page'] = { body: '<h1>old</h1>', content_type: 'text/html' }
      legacy.store('expiring', 'bye', expires: 60)

      store = Padrino::Cache.new(:File, dir: dir)
      assert_kind_of Padrino::Cache::Store::File, store
      assert_nil store['plain_key']
      refute store.key?('plain_key')
      assert_nil store['/page']
      assert_nil store['expiring']

      store['plain_key'] = 'v100'
      assert_equal 'v100', store['plain_key']

      store.clear
      assert_empty Dir.children(dir)
    end
  end

  it 'skips non-64-hex legacy Moneta :File entries in each_key without misreading or raising' do
    require 'moneta'
    Dir.mktmpdir do |dir|
      legacy = Moneta.new(:File, dir: dir, expires: true)
      legacy['plain_key'] = 'v019'
      legacy['/page'] = { body: '<h1>old</h1>', content_type: 'text/html' }
      legacy.store('expiring', 'bye', expires: 60)
      legacy.increment('raw_counter')
      legacy['arr3'] = [1, 2, 'not_a_time']
      # Moneta keeps a key of 64 hex digits as the file's name.
      legacy['a' * 64] = true

      store = Padrino::Cache.new(:File, dir: dir)
      assert_kind_of Padrino::Cache::Store::File, store
      store['v10_key'] = 'ok'

      assert_equal ['v10_key'], store.each_key.to_a
    end
  end
end
