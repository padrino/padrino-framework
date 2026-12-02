require_relative 'helper'
require 'open3'
require 'tmpdir'

describe 'Padrino::Cache moneta deprecation' do
  def deprecation
    'Implicitly bundling moneta for Padrino::Cache is deprecated'
  end

  def run_script(script)
    Dir.mktmpdir do |dir|
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: dir)
      assert status.success?, err
      [out.lines.last, err]
    end
  end

  it 'should stay silent for default and built-in stores with standard options' do
    out, err = run_script(<<~'RUBY')
      require 'tmpdir'
      require 'padrino-cache'
      Dir.mktmpdir do |dir|
        Padrino.cache['k'] = 'v'
        Padrino::Cache.new(:LRUHash, expires: false, threadsafe: true)
        Padrino::Cache.new(:Memory, expires: true, threadsafe: false)
        Padrino::Cache.new(:File, dir: dir, expires: 60, threadsafe: true)
        app = Sinatra.new(Padrino::Application) { register Padrino::Cache }
        print app.cache.nil? ? 'nil' : 'ok'
      end
    RUBY
    assert_equal 'ok', out
    refute_includes err, deprecation
  end

  it 'should warn once per process for a Moneta-only adapter and still return a working store' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-cache'
      store1 = Padrino::Cache.new(:Null)
      store2 = Padrino::Cache.new(:Null)
      print [store1['missing'].nil?, store2['missing'].nil?].join(':')
    RUBY
    assert_equal 'true:true', out
    assert_equal 1, err.scan(deprecation).size, err
    assert_includes err, 'Padrino 1.0'
    assert_includes err, "gem 'moneta'"
    assert_includes err, '(first used at -e:2)'
  end

  it 'should warn once per process for Moneta-only options on a built-in store' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-cache'
      $VERBOSE = nil
      store = Padrino::Cache.new(:Memory, prefix: 'app:')
      store['a'] = '1'
      Padrino::Cache.new(:Memory, prefix: 'other:')
      print store['a']
    RUBY
    assert_equal '1', out
    assert_equal 1, err.scan(deprecation).size, err
    assert_includes err, 'Padrino 1.0'
    assert_includes err, '(first used at -e:3)'
  end

  it 'should stay silent when the Gemfile explicitly lists moneta' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-cache'
      dep = Struct.new(:name).new('moneta')
      fake_def = Struct.new(:dependencies).new([dep])
      original = Bundler.method(:definition)
      begin
        Bundler.define_singleton_method(:definition) { fake_def }
        store = Padrino::Cache.new(:Null)
        print store['missing'].nil?
      ensure
        Bundler.define_singleton_method(:definition, original)
      end
    RUBY
    assert_equal 'true', out
    refute_includes err, deprecation
  end

  it 'should warn without raising when Bundler.definition raises' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-cache'
      original = Bundler.method(:definition)
      begin
        Bundler.define_singleton_method(:definition) { raise 'no gemfile' }
        store = Padrino::Cache.new(:Null)
        print store['missing'].nil?
      ensure
        Bundler.define_singleton_method(:definition, original)
      end
    RUBY
    assert_equal 'true', out
    assert_equal 1, err.scan(deprecation).size, err
  end

  it 'should warn without raising when Bundler is not loaded' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-cache'
      bundler = Object.send(:remove_const, :Bundler) if defined?(Bundler)
      begin
        store = Padrino::Cache.new(:Null)
        print store['missing'].nil?
      ensure
        Object.const_set(:Bundler, bundler) if bundler
      end
    RUBY
    assert_equal 'true', out
    assert_equal 1, err.scan(deprecation).size, err
  end

  it 'should not load a Gemfile when Bundler is loaded but not set up' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'Gemfile'), "puts 'GEMFILE EVALUATED'\n")
      lib = File.expand_path('../lib', __dir__)
      script = "require 'bundler'; require 'padrino-cache'; Padrino::Cache.new(:Null); print ENV['GEM_HOME'].inspect"
      # As if Bundler were loaded but never set up (no bundle exec, no bundler/setup).
      env = ENV.keys.grep(/\ABUNDLE|\ARUBY(OPT|LIB)\z/).to_h { |key| [key, nil] }
      paths = $LOAD_PATH.grep(%r{padrino-|moneta|sinatra|rack|mustermann|tilt|i18n|thor|ostruct|logger|base64|bigdecimal|mutex_m|rackup|activesupport|concurrent})
      args = paths.flat_map { |path| ['-I', path] } + ['-I', lib, '-e', script]
      out, err, status = Open3.capture3(env, RbConfig.ruby, *args, chdir: dir)
      assert status.success?, err
      refute_includes out, 'GEMFILE EVALUATED'
      assert_equal ENV['GEM_HOME'].inspect, out
      assert_includes err, deprecation
    end
  end

end
