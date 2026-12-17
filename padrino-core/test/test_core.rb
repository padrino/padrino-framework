require_relative 'helper'
require 'open3'
require 'tmpdir'

describe 'Core' do
  def setup
    Padrino.clear!
  end

  describe 'for core functionality' do
    it 'should check some global methods' do
      assert_respond_to Padrino, :root
      assert_respond_to Padrino, :env
      assert_respond_to Padrino, :application
      assert_respond_to Padrino, :load!
      assert_respond_to Padrino, :reload!
      assert_respond_to Padrino, :version
      assert_respond_to Padrino, :configure_apps
    end

    it 'should validate global helpers' do
      assert_equal :test, Padrino.env
      assert_match(%r{/test}, Padrino.root)
      assert Padrino.version
    end

    it 'should raise application error if I instantiate a new padrino application without mounted apps' do
      text = capture_io { Padrino.application }
      assert_match(/No apps are mounted/, text.to_s)
    end

    it 'should check before/after padrino load hooks' do
      Padrino.before_load { @_foo  = 1 }
      Padrino.after_load  { @_foo += 1 }
      Padrino.load!
      assert_equal 1, Padrino.before_load.size
      assert_equal 1, Padrino.after_load.size
      assert_equal 2, @_foo
    end

    it 'should add middlewares in front if specified' do
      test = Class.new do
        def initialize(app)
          @app = app
        end

        def call(env)
          status, headers, body = @app.call(env)
          headers['Middleware-Called'] = 'yes'
          [status, headers, body]
        end
      end

      class Foo < Padrino::Application; end

      Padrino.use(test)
      Padrino.mount(Foo).to('/')

      res = Rack::MockRequest.new(Padrino.application).get('/')
      assert_equal 'yes', res['Middleware-Called']
    end

    it 'should properly set default options' do
      mock_app do
        default :foo, :bar
        default :zoo, :baz
        set :foo, :bam
        set :moo, :bam
        default :moo, :ban
      end
      assert_equal @app.settings.foo, :bam
      assert_equal @app.settings.zoo, :baz
      assert_equal @app.settings.moo, :bam
    end

    it 'should return a friendly 500' do
      mock_app do
        enable :show_exceptions
        get(:index) { raise StandardError }
      end

      get '/'
      assert_equal 500, status
      assert_includes body, 'StandardError'
      assert_includes body, '<code>show_exceptions</code> setting'
    end
  end

  describe 'for removed shims' do
    # Runs script in a new process, as PADRINO_ENV is read when padrino-core loads.
    def run_script(script)
      Dir.mktmpdir do |dir|
        env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
        lib = File.expand_path('../lib', __dir__)
        Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-I', lib, '-e', script, chdir: dir)
      end
    end

    it 'should not define Padrino.set_encoding' do
      refute_respond_to Padrino, :set_encoding
      assert_raises(NoMethodError) { Padrino.set_encoding }
    end

    it 'should not define a default images_path setting' do
      mock_app
      refute_respond_to @app, :images_path
      refute_respond_to @app, :images_path?
      assert_raises(NoMethodError) { @app.images_path }
    end

    it 'should still allow an app to set images_path itself without warnings' do
      mock_app { set :images_path, 'pictures' }
      _out, err = capture_io { assert_equal 'pictures', @app.images_path }
      assert @app.images_path?
      refute_includes err, 'images_path'
    end

    it 'should refuse to start when PADRINO_ENV names another environment than RACK_ENV' do
      [
        "ENV['PADRINO_ENV'] = 'staging'",
        "ENV['RACK_ENV'] = 'development'; ENV['PADRINO_ENV'] = 'production'",
        "PADRINO_ENV = 'staging'",
        "ENV['RACK_ENV'] = 'production'; PADRINO_ENV = 'staging'"
      ].each do |padrino_env|
        _out, err, status = run_script(<<~RUBY)
          ENV.delete('RACK_ENV')
          ENV.delete('PADRINO_ENV')
          #{padrino_env}
          require 'padrino-core'
        RUBY
        refute status.success?, "expected failure for #{padrino_env}"
        assert_match(/Padrino no longer reads PADRINO_ENV \("(staging|production)"\) since 1.0. Set RACK_ENV=\1 instead and remove PADRINO_ENV./, err)
      end
    end

    it 'should start when PADRINO_ENV is empty or names the same environment as RACK_ENV' do
      [
        "ENV['RACK_ENV'] = 'test'; ENV['PADRINO_ENV'] = ''",
        "ENV['RACK_ENV'] = 'test'; ENV['PADRINO_ENV'] = 'test'",
        "ENV['RACK_ENV'] = 'test'; PADRINO_ENV = 'test'"
      ].each do |padrino_env|
        out, err, status = run_script(<<~RUBY)
          ENV.delete('RACK_ENV')
          ENV.delete('PADRINO_ENV')
          #{padrino_env}
          require 'padrino-core'
          print RACK_ENV
        RUBY
        assert status.success?, err
        assert_equal 'test', out.lines.last
        refute_includes err, 'PADRINO_ENV'
      end
    end
  end
end
