require_relative 'helper'
require 'open3'
require 'timeout'
require 'tmpdir'

describe 'Padrino::Cache optional moneta' do
  def run_without_moneta(script)
    Dir.mktmpdir do |dir|
      env = ENV.keys.grep(/\ABUNDLE|\ARUBY(OPT|LIB)\z/).to_h { |key| [key, nil] }
      env['GEM_HOME'] = dir
      env['GEM_PATH'] = dir
      paths = $LOAD_PATH.reject { |path| File.exist?(File.join(path, 'moneta.rb')) || path.include?('/moneta-') }
      args = paths.flat_map { |path| ['-I', path] } + ['-e', script]
      out, err, status = Open3.capture3(env, RbConfig.ruby, *args, chdir: dir)
      [out, err.gsub(/^WARNING! Haml 5 support is deprecated[^\n]*\n/, ''), status]
    end
  end

  it 'runs built-in stores and page/fragment/object caching when moneta is not installed' do
    out, err, status = run_without_moneta(<<~'RUBY')
      begin
        require 'moneta'
        abort 'moneta unexpectedly loadable'
      rescue LoadError
        # expected
      end

      require 'tmpdir'
      require 'rack/test'
      require 'padrino-cache'

      abort 'Moneta constant should not be defined' if defined?(Moneta)

      Padrino.cache['global'] = 'ok'
      abort 'global store failed' unless Padrino.cache['global'] == 'ok'

      Dir.mktmpdir do |dir|
        stores = [
          Padrino::Cache.new(:LRUHash),
          Padrino::Cache.new(:Memory),
          Padrino::Cache.new(:File, dir: dir)
        ]
        stores.each do |store|
          store['k'] = 'v'
          store['nil_key'] = nil
          abort "value mismatch in #{store.class}" unless store['k'] == 'v'
          abort "nil key missing in #{store.class}" unless store.key?('nil_key') && store['nil_key'].nil?
          store.delete('k')
          abort "delete failed in #{store.class}" if store.key?('k')
          store.store('ttl', 'temp', expires: 10)
          abort "ttl value missing in #{store.class}" unless store['ttl'] == 'temp'
        end

        calls = 0
        app = Class.new(Padrino::Application) do
          register Padrino::Cache
          register Padrino::Helpers
          enable :caching
          set :cache, Padrino::Cache.new(:File, dir: File.join(dir, 'app_cache'))

          get('/page', cache: true) { "page #{calls += 1}" }
          get('/frag') { erb '<%= cache(:f) { "<b>safe</b>".html_safe } %>' }
          get('/obj') { cache_object(:o) { { n: 7 } }[:n].to_s }
          get('/exp') { expire('/page'); 'expired' }
        end

        session = Rack::Test::Session.new(Rack::MockSession.new(app))
        results = [
          session.get('/page').body,
          session.get('/page').body,
          session.get('/exp').body,
          session.get('/page').body,
          session.get('/frag').body,
          session.get('/frag').body,
          session.get('/obj').body,
          session.get('/obj').body
        ]
        print results.join('|')
      end
    RUBY

    assert status.success?, err
    assert_equal 'page 1|page 1|expired|page 2|<b>safe</b>|<b>safe</b>|7|7', out
    assert_equal '', err
  end

  it 'raises a clear LoadError for Moneta adapters and Moneta-only options when moneta is not installed' do
    out, err, status = run_without_moneta(<<~'RUBY')
      require 'padrino-cache'

      messages = []
      [
        -> { Padrino::Cache.new(:Redis) },
        -> { Padrino::Cache.new(:Memcached, server: '127.0.0.1:11211') },
        -> { Padrino::Cache.new(:Memory, prefix: 'app:') },
        -> { Padrino::Cache.new(:Memory, dir: '/tmp') },
        -> { Padrino::Cache.new(Object.new) }
      ].each do |call|
        begin
          call.call
          abort 'expected LoadError'
        rescue LoadError => e
          messages << e.message
        end
      end

      print messages.join("\n")
    RUBY

    assert status.success?, err
    lines = out.lines.map(&:chomp)
    assert_equal 5, lines.size
    assert_includes lines[0], ':Redis'
    assert_includes lines[0], "gem 'moneta'"
    assert_includes lines[1], ':Memcached'
    assert_includes lines[1], "gem 'moneta'"
    assert_includes lines[2], ':Memory'
    assert_includes lines[2], ':prefix'
    assert_includes lines[2], "gem 'moneta'"
    assert_includes lines[3], ':Memory'
    assert_includes lines[3], ':dir'
    assert_includes lines[3], "gem 'moneta'"
    assert_includes lines[4], "gem 'moneta'"
    assert_equal '', err
  end

  it 'does not load moneta when using built-in stores even if moneta is installed' do
    Dir.mktmpdir do |dir|
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      script = <<~'RUBY'
        require 'tmpdir'
        require 'padrino-cache'
        Dir.mktmpdir do |cache_dir|
          Padrino::Cache.new(:LRUHash)
          Padrino::Cache.new(:Memory)
          Padrino::Cache.new(:File, dir: cache_dir)
          print defined?(Moneta).inspect
        end
      RUBY
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: dir)
      assert status.success?, err
      # The Gemfile prints the versions it was asked for on CI.
      assert_equal 'nil', out.lines.last
      refute_includes err.gsub(/^WARNING! Haml 5 support is deprecated[^\n]*\n/, ''), 'deprecated'
    end
  end

  it 'supports full CRUD, expiration, create, increment, each_key, and re-entrant locking across built-in stores' do
    Dir.mktmpdir do |dir|
      stores = [
        Padrino::Cache.new(:Memory, expires: 10),
        Padrino::Cache.new(:LRUHash, expires: 10),
        Padrino::Cache.new(:File, dir: File.join(dir, 'file_store'), expires: 10, threadsafe: true)
      ]

      stores.each do |store|
        now = Time.now
        Time.stub(:now, now) do
          store['a'] = 'alpha'
          store[:a] = 'symbol-alpha'
          store['nil_val'] = nil
          assert_equal 'alpha', store['a']
          assert_equal 'alpha', store['a'.b]
          assert_equal 'symbol-alpha', store[:a]
          assert store.key?('nil_val')
          assert_nil store['nil_val']

          assert_equal 'fallback', store.fetch('missing', 'fallback')
          assert_equal 'computed:missing', store.fetch('missing') { |k| "computed:#{k}" }
          assert_equal 'alpha', store.fetch('a', 'fallback')

          refute store.create('a', 'other')
          assert store.create('created', 'yes')
          assert_equal 'yes', store['created']

          assert_equal 1, store.increment('counter')
          assert_equal 4, store.increment('counter', 3)
          assert_equal 2, store.decrement('counter', 2)

          key = ['list']
          store[key] = 'by value'
          key << 'changed'
          assert_equal 'by value', store[['list']]
          assert_nil store[key]

          store.store('forever', 'kept', expires: false)
          store.store('short', 'gone', expires: 2)
          store.store('limited', 1, expires: 2)
          assert_equal 2, store.increment('limited')

          # Re-entrant lock check: reading/deleting inside each_key must not deadlock.
          seen = []
          store.each_key do |k|
            seen << k
            store[k]
          end
          assert_includes seen, 'a'
          assert_includes seen, :a
          assert_includes seen, 'forever'
          assert_includes seen, ['list']
        end

        Time.stub(:now, now + 5) do
          refute store.key?('short')
          assert_nil store['short']
          assert_equal 1, store.increment('limited')
          assert_equal 'alpha', store['a']
          assert_equal 'kept', store['forever']
        end

        Time.stub(:now, now + 15) do
          refute store.key?('a')
          assert_nil store['a']
          assert_equal 'kept', store['forever']
        end

        assert_raises(ArgumentError) { store.store('bad', 'v', expires: -1) }
        assert_raises(ArgumentError) { store.store('bad', 'v', expires: 'soon') }

        store.clear
        assert_empty store.each_key.to_a
        assert_nil store.close
      end
    end
  end

  it 'evicts least-recently-used entries in Store::LRUHash and drops oversized values' do
    store = Padrino::Cache::Store::LRUHash.new(expires: true, threadsafe: true, max_count: 2, max_size: 120)
    store['a'] = '1'
    store['b'] = '2'
    assert_equal '1', store['a'] # refresh 'a'
    store['c'] = '3' # evicts 'b'
    assert_equal '1', store['a']
    assert_nil store['b']
    assert_equal '3', store['c']

    store['huge'] = 'x' * 200
    assert_nil store['huge']

    # Entries that were cleared, replaced or deleted no longer count towards max_size.
    store.clear
    2.times { store['a'] = 'x' * 75 }
    store.delete('a')
    store['a'] = 'x' * 75
    store['b'] = '2'
    assert store.key?('a')

    # The entries together stay below max_size too.
    store = Padrino::Cache::Store::LRUHash.new(max_size: 200)
    %w[a b c].each { |key| store[key] = 'x' * 75 }
    assert_equal %w[b c], store.each_key.to_a
    store.clear
    %w[a b].each { |key| store[key] = 'x' * 75 }
    assert_equal %w[a b], store.each_key.to_a
  end

  it 'follows the time limit of the store and of each call, counters included' do
    Dir.mktmpdir do |dir|
      build = ->(name, options) { Padrino::Cache.new(name, name == :File ? options.merge(dir: dir) : options) }
      %i[Memory LRUHash File].each do |name|
        now = Time.now
        at = ->(seconds, &block) { Time.stub(:now, now + seconds, &block) }

        store = build[name, { expires: 10 }]
        at[0] do
          store.increment('hits')
          store.increment('kept', 1, expires: false)
          store.increment('extended')
          store.store('raw', 1, raw: true)
          store['renewed'] = 1
          store['unlimited'] = 1
        end
        at[5] do
          assert_equal 2, store.increment('hits'), name
          assert_equal 2, store.increment('extended', 1, expires: 20), name
          store.load('renewed', expires: 20)
          store.load('unlimited', expires: false)
        end
        at[12] do
          assert_equal 1, store.increment('hits'), name
          assert_equal 2, store.increment('kept'), name
          assert_equal 3, store.increment('extended'), name
          assert_nil store['raw'], name
          assert_equal 1, store['renewed'], name
        end
        at[100] { assert_equal %w[kept unlimited], store.each_key.sort, name }
        store.clear

        # `expires: false` on the store turns limits off, also the ones of a call.
        store = build[name, { expires: false }]
        at[0] { store.store('key', 1, expires: 5) }
        at[100] { assert_equal 1, store['key'], name }
        store.clear

        # A limit of 0 turns caching off for the store, and keeps an entry for good on a call.
        store = build[name, { expires: 0 }]
        at[0] { store['off'] = 1 }
        at[0.001] { assert_nil store['off'], name }
        store.store('on', 1, expires: 0)
        at[100] { assert_equal 1, store['on'], name }
        store.clear

        assert_raises(ArgumentError) { build[name, { expires: -1 }] }
        assert_raises(ArgumentError) { build[name, { expires: 'soon' }] }
      end
    end
  end

  it 'accepts max_count and max_size on Padrino::Cache.new(:LRUHash) without moneta' do
    out, err, status = run_without_moneta(<<~'RUBY')
      require 'padrino-cache'

      store = Padrino::Cache.new(:LRUHash, max_count: 2, max_size: 120)
      store['a'] = '1'
      store['b'] = '2'
      store['a']
      store['c'] = '3'
      store['huge'] = 'x' * 200

      unbounded = Padrino::Cache.new(:LRUHash, max_count: nil, max_size: nil)
      unbounded['big'] = 'y' * 200

      print [store.class.name, store['a'], store['b'], store['c'], store['huge'], unbounded['big'].bytesize].map(&:inspect).join('|')
    RUBY

    assert status.success?, err
    assert_equal '"Padrino::Cache::Store::LRUHash"|"1"|nil|"3"|nil|200', out
    assert_equal '', err
  end

  it 'validates :dir and isolates unsafe or long keys in Store::File' do
    assert_raises(ArgumentError) { Padrino::Cache.new(:File) }
    assert_raises(ArgumentError) { Padrino::Cache.new(:File, dir: '') }
    assert_raises(SystemCallError) { Padrino::Cache.new(:File, dir: __FILE__) }

    Dir.mktmpdir do |dir|
      cache_dir = File.join(dir, 'cache')
      store = Padrino::Cache.new(:File, dir: cache_dir)
      weird_keys = ['../../escape', '/leading/slash', "null\0byte", 'k' * 500, :sym_key]
      weird_keys.each_with_index do |key, i|
        store[key] = "v#{i}"
        assert_equal "v#{i}", store[key]
      end

      assert_equal weird_keys.size, (Dir.children(cache_dir) - ['.lock']).size
      refute File.exist?(File.join(dir, 'escape'))
    end
  end

  it 'caches and expires pages, fragments, and timed entries in an app without moneta' do
    out, err, status = run_without_moneta(<<~'RUBY')
      require 'tmpdir'
      require 'rack/test'
      require 'padrino-cache'

      Dir.mktmpdir do |dir|
        page_hits = 0
        frag_hits = 0
        ttl_hits = 0

        app = Class.new(Padrino::Application) do
          register Padrino::Cache
          register Padrino::Helpers
          enable :caching
          set :cache, Padrino::Cache.new(:File, dir: File.join(dir, 'app_cache'))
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

        # The test moves this clock instead of sleeping.
        real_now = Time.method(:now)
        elapsed = 0
        Time.define_singleton_method(:now) { real_now.call + elapsed }

        session = Rack::Test::Session.new(Rack::MockSession.new(app))
        results = [
          session.get('/page').body,
          session.get('/page').body,
          session.get('/frag').body,
          session.get('/frag').body,
          session.get('/expire').body,
          session.get('/page').body,
          session.get('/frag').body,
          session.get('/ttl').body,
          session.get('/ttl').body
        ]
        elapsed = 61
        results << session.get('/ttl').body
        print results.join('|')
      end
    RUBY

    assert status.success?, err
    assert_equal 'page-1|page-1|frag-1|frag-1|expired|page-2|frag-2|ttl-1|ttl-1|ttl-2', out
    assert_equal '', err
  end

  it 'handles concurrent reads and writes across threads in built-in memory, lru_hash, and file stores' do
    Dir.mktmpdir do |dir|
      stores = [
        Padrino::Cache.new(:Memory),
        Padrino::Cache.new(:LRUHash),
        Padrino::Cache.new(:File, dir: File.join(dir, 'file_default')),
        Padrino::Cache.new(:File, dir: File.join(dir, 'file_threadsafe'), threadsafe: true)
      ]

      stores.each do |store|
        assert_kind_of Padrino::Cache::Store::Base, store
        errors = Queue.new
        threads = Array.new(8) do |ti|
          Thread.new do
            40.times do |i|
              own_key = "k_#{ti}_#{i % 4}"
              shared_key = "shared_#{i % 3}"
              store[own_key] = "v_#{ti}_#{i}"
              raise "unexpected own value for #{own_key}" unless store[own_key] == "v_#{ti}_#{i}"

              store[shared_key] = "s_#{ti}_#{i}"
              shared_val = store[shared_key]
              raise "corrupt shared value #{shared_val.inspect}" unless shared_val.nil? || shared_val.start_with?('s_')

              store.delete(own_key) if (i % 7).zero?
              store.increment("cnt_#{ti}")
            end
          rescue StandardError => e
            errors << e
          end
        end

        threads.each(&:join)
        assert_empty Array.new(errors.size) { errors.pop }
        8.times { |ti| assert_equal 40, store["cnt_#{ti}"] }
      end
    end
  end

  it 'counts every increment of a file store shared by several stores' do
    Dir.mktmpdir do |dir|
      Padrino::Cache.new(:File, dir: dir).increment('hits')
      threads = Array.new(4) do
        # A store of its own per thread, as each process of a clustered server has.
        store = Padrino::Cache.new(:File, dir: dir)
        Thread.new { 100.times { store.increment('hits') } }
      end
      threads.each(&:join)
      store = Padrino::Cache.new(:File, dir: dir)
      assert_equal 401, store['hits']
      assert_equal ['hits'], store.each_key.to_a
    end
  end

  it 'waits for another process that is creating or counting before it creates a key' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      creating = nil
      File.open(File.join(dir, '.lock'), File::RDWR | File::CREAT) do |lock|
        lock.flock(File::LOCK_EX)
        creating = Thread.new { Padrino::Cache.new(:File, dir: dir).create('key', 'second') }
        Thread.pass until creating.stop?
        Dir.mktmpdir do |other|
          Padrino::Cache.new(:File, dir: other)['key'] = 'first'
          FileUtils.cp(Dir.glob(File.join(other, '*')), dir)
        end
      end
      refute creating.value
      assert_equal 'first', store['key']
    end
  end

  it 'keeps only counts and creates waiting for one in another process' do
    calls = {
      store: ->(store) { store['key'] = 'new' }, delete: ->(store) { store.delete('key') }, clear: lambda(&:clear),
      load: ->(store) { store['key'] }, renew: ->(store) { store.load('key', expires: 60) },
      list: ->(store) { store.each_key.to_a }
    }
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir, expires: true)
      waiting = nil
      File.open(File.join(dir, '.lock'), File::RDWR | File::CREAT) do |lock|
        lock.flock(File::LOCK_EX)
        calls.each do |name, call|
          store['key'] = 'value'
          assert Thread.new { call.call(store) }.join(10), "#{name} waits"
        end
        waiting = [->(other) { other.increment('hits') }, ->(other) { other.create('new', 1) }].map do |call|
          Thread.new { call.call(Padrino::Cache.new(:File, dir: dir)) }
        end
        waiting.each { |thread| refute thread.join(0.05) }
      end
      assert_equal [1, true], waiting.map(&:value)
    end
  end

  it 'keeps what another process stores while it creates the key' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      link = File.method(:link)
      late = lambda do |*args|
        store['key'] = 'stored'
        link.call(*args)
      end
      File.stub(:link, late) { refute store.create('key', 'created') }
      assert_equal 'stored', store['key']
    end
  end

  it 'creates a key once where the file system has no links' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      File.stub(:link, ->(*) { raise Errno::EPERM }) do
        assert_equal([true, false], Array.new(2) { |i| store.create('key', i) })
      end
      assert_equal 0, store['key']
    end
  end

  it 'keeps working when its folder is deleted' do
    calls = {
      clear: [lambda(&:clear), Padrino::Cache::Store::File], each_key: [->(store) { store.each_key.to_a }, Array],
      load: [->(store) { store['key'] }, NilClass], delete: [->(store) { store.delete('key') }, NilClass],
      store: [->(store) { store.store('key', 2) }, Integer], increment: [->(store) { store.increment('hits') }, Integer],
      create: [->(store) { store.create('key', 1) }, TrueClass]
    }
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: File.join(dir, 'cache'))
      calls.each do |name, (call, result)|
        store['key'] = 1
        FileUtils.rm_r(File.join(dir, 'cache'))
        assert_kind_of result, call.call(store), name
      end
    end
  end

  it 'releases its lock while a process forked meanwhile still runs' do
    skip 'needs fork' unless Process.respond_to?(:fork)
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      rename = File.method(:rename)
      child = nil
      forking = lambda do |*args|
        child ||= fork { sleep }
        rename.call(*args)
      end
      begin
        File.stub(:rename, forking) { store.increment('hits') }
        counting = Thread.new { Padrino::Cache.new(:File, dir: dir).increment('hits') }
        assert counting.join(10), 'the lock is still held'
        assert_equal 2, counting.value
      ensure
        counting&.kill
        Process.kill(:KILL, child)
        Process.wait(child)
      end
    end
  end

  it 'counts in a folder whose lock file another user made' do
    Dir.mktmpdir do |dir|
      open_file = File.method(:open)
      readable_only = lambda do |path, *args, &block|
        raise Errno::EACCES, path if path.end_with?('.lock') && args.any?

        open_file.call(path, *args, &block)
      end
      File.write(File.join(dir, '.lock'), '')
      store = Padrino::Cache.new(:File, dir: dir)
      File.stub(:open, readable_only) { assert_equal 1, store.increment('hits') }
    end
  end

  it 'makes a lock file that other users can lock, whatever the umask' do
    Dir.mktmpdir do |dir|
      umask = File.umask(0o077)
      begin
        Padrino::Cache.new(:File, dir: dir).increment('hits')
      ensure
        File.umask(umask)
      end
      assert File.world_readable?(File.join(dir, '.lock'))
    end
  end

  it 'clears a folder that another process clears or deletes at the same time' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      store['key'] = 1
      Dir.stub(:children, ['gone', *Dir.children(dir)]) { assert_same store, store.clear }
      assert_nil store['key']
    end
  end

  it "doesn't list files that aren't its entries" do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      store['key'] = 1
      FileUtils.cp(Dir.glob("#{dir}/*").first, "#{dir}/.tmp-1-2-3")
      File.binwrite("#{dir}/#{'a' * 64}", "\0" * 40)
      Dir.mkdir("#{dir}/#{'b' * 64}")
      assert_equal ['key'], store.each_key.to_a
    end
  end

  it 'takes a write whose folder is cleared meanwhile for cleared' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      %i[rename link].each do |method|
        original = File.method(method)
        cleared = lambda do |*args|
          store.clear
          original.call(*args)
        end
        File.stub(method, cleared) { assert method == :link ? store.create('key', 1) : store.store('key', 1) }
        assert_nil store['key']
      end
    end
  end

  it 'gives a deleted value to one caller only' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      claims = Array.new(50) do |i|
        store["token#{i}"] = 'unused'
        Array.new(4) { Thread.new { store.delete("token#{i}") } }.map(&:value).compact.size
      end
      assert_equal [1], claims.uniq
    end
  end

  it 'finds, renews, lists and removes an entry whose value cannot be loaded' do
    Dir.mktmpdir do |dir|
      [[:Memory, {}], [:LRUHash, {}], [:File, { dir: dir }]].each do |name, options|
        store = Padrino::Cache.new(name, options)
        Object.const_set(:CacheGoneClass, Class.new)
        begin
          store['gone'] = CacheGoneClass.new
        ensure
          Object.send(:remove_const, :CacheGoneClass)
        end
        store['kept'] = 1
        assert_equal %w[gone kept], store.each_key.sort, name
        assert store.key?('gone', expires: 60), name
        refute store.create('gone', 2), name
        assert_raises(ArgumentError) { store['gone'] }
        assert_raises(ArgumentError) { store.delete('gone') }
        assert_equal ['kept'], store.each_key.to_a, name
        assert_nil store['gone'], name
      end
    end
  end

  it 'leaves expired entries out of each_key' do
    Dir.mktmpdir do |dir|
      [[:Memory, {}], [:LRUHash, {}], [:File, { dir: dir }]].each do |name, options|
        store = Padrino::Cache.new(name, options)
        store.store('old', 1, expires: 0.001)
        store['new'] = 1
        sleep 0.002
        assert_nil store.delete('old'), name
        store.store('old', 1, expires: 0.001)
        sleep 0.002
        assert_equal ['new'], store.each_key.to_a, name
        store.delete('old')
      end
      assert_equal 1, Dir.children(dir).size
    end
  end

  it 'takes a file that was cut short for no entry' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      store['key'] = 'value'
      file = Dir.glob(File.join(dir, '*')).first
      whole = File.size(file)
      [0, 1, 5, whole - 9, whole - 1].each do |size|
        File.truncate(file, size)
        assert_nil store['key'], size
        assert_empty store.each_key.to_a, size
        assert store.create('key', 'again'), size
        assert_equal 'again', store['key'], size
      end
    end
  end

  it 'refuses :prefix on a call, which only Moneta stores can keep apart' do
    Dir.mktmpdir do |dir|
      [[:Memory, {}], [:LRUHash, {}], [:File, { dir: dir }]].each do |name, options|
        store = Padrino::Cache.new(name, options)
        calls = {
          store: ->(option) { store.store('key', 1, option) },
          create: ->(option) { store.create('key', 1, option) },
          increment: ->(option) { store.increment('key', 1, option) },
          load: ->(option) { store.load('key', option) },
          fetch: ->(option) { store.fetch('key', 1, option) },
          key?: ->(option) { store.key?('key', option) },
          delete: ->(option) { store.delete('key', option) }
        }
        [false, true].each do |existing|
          store['key'] = 1 if existing
          calls.each do |call, run|
            error = assert_raises(ArgumentError, "#{name} #{call}") { run.call(prefix: 'a:') }
            assert_includes error.message, ':prefix'
          end
        end
        assert_equal 1, store['key']
      end
    end
  end

  it 'reads counters and strings with raw: true, as Moneta stores need it' do
    Dir.mktmpdir do |dir|
      [[:Memory, {}], [:LRUHash, {}], [:File, { dir: dir }]].each do |name, options|
        store = Padrino::Cache.new(name, options)
        assert_equal 5, store.increment('hits', 5), name
        assert_equal '5', store.load('hits', raw: true), name
        assert_equal '5', store.fetch('hits', '0', raw: true), name
        store.store('number', 7, raw: true)
        assert_equal '7', store['number'], name
        assert_equal 8, store.increment('number', 1, raw: true), name
        assert store.create('new', 1, raw: true), name
        assert_equal '1', store['new'], name
        assert_equal '1', store.delete('new', raw: true), name
        assert_equal '5', store.delete('hits', raw: true), name
        assert_nil store.load('hits', raw: true), name
        assert_equal '0', store.fetch('hits', '0', raw: true), name
      end
    end
  end

  it 'writes inside a write of the same thread, as a signal handler does' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      rename = File.method(:rename)
      wrote = false
      nested = lambda do |*args|
        rename.call(*args)
        next if wrote

        wrote = true
        store['inner'] = 1
      end
      Timeout.timeout(5) { File.stub(:rename, nested) { store['outer'] = 1 } }
      assert_equal %w[inner outer], store.each_key.sort
    end
  end

  it 'leaves no temporary file behind a write that was interrupted' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      File.stub(:rename, ->(*) { throw :interrupted }) { catch(:interrupted) { store['key'] = 1 } }
      assert_empty Dir.children(dir)
    end
  end

  it 'raises when clear cannot remove an entry' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      # No file system can look this name up, so removing it fails, for root too.
      Dir.stub(:children, ['a' * 5000]) do
        assert_raises(Errno::ENAMETOOLONG) { store.clear }
      end
    end
  end

  it 'counts inside each_key while another thread counts' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir, threadsafe: true)
      store['page'] = 'cached'
      other = nil
      counting = Thread.new do
        store.each_key do
          other ||= Thread.new { store.increment('hits') }
          Thread.pass until other.stop?
          store.increment('seen')
        end
      end
      finished = counting.join(10) && other.join(10)
      [counting, other].compact.each(&:kill) unless finished
      assert finished, 'two threads wait for each other'
      assert_equal 1, store['hits']
    end
  end

  it 'finds a file store entry by the bytes of its key' do
    Dir.mktmpdir do |dir|
      store = Padrino::Cache.new(:File, dir: dir)
      store["/caf\u00e9".b] = 'page'
      assert_equal 'page', store["/caf\u00e9"]
      assert_equal 'page', store.delete("/caf\u00e9")
      refute store.key?("/caf\u00e9".b)
    end
  end

  it 'shares a built-in file store across two processes without corrupting reads or writes' do
    Dir.mktmpdir do |dir|
      shared_dir = File.join(dir, 'shared_file_store')
      parent_store = Padrino::Cache.new(:File, dir: shared_dir)
      assert_kind_of Padrino::Cache::Store::File, parent_store
      parent_store['from_parent'] = 'hello_child'

      child_script = <<~RUBY
        require 'padrino-cache'
        store = Padrino::Cache.new(:File, dir: #{shared_dir.inspect})
        seen = store['from_parent']
        store['from_child'] = 'hello_parent'
        created = store.create('once_key', 'child')
        60.times do |i|
          store["race_\#{i % 4}"] = "child_\#{i}"
          val = store["race_\#{i % 4}"]
          abort "corrupt child read: \#{val.inspect}" unless val.nil? || val.start_with?('child_', 'parent_')
        end
        print "\#{seen}|\#{created}"
      RUBY

      child_result = nil
      child_thread = Thread.new { child_result = run_without_moneta(child_script) }

      parent_created = parent_store.create('once_key', 'parent')
      60.times do |i|
        parent_store["race_#{i % 4}"] = "parent_#{i}"
        val = parent_store["race_#{i % 4}"]
        assert(val.nil? || val.start_with?('child_', 'parent_'), "corrupt parent read: #{val.inspect}")
      end

      child_thread.join
      out, err, status = child_result
      assert status.success?, err
      assert_equal '', err

      child_seen, child_created = out.split('|')
      assert_equal 'hello_child', child_seen
      assert_equal 'hello_parent', parent_store['from_child']
      assert_equal 1, [parent_created, child_created == 'true'].count(true)
    end
  end
end
