require_relative 'helper'

describe 'Sinatra and Rack contracts' do
  before { Padrino.clear! }

  describe 'Padrino::ShowExceptions#frame_class' do
    it 'is invoked by Sinatra::ShowExceptions when rendering an HTML error page' do
      mock_app do
        enable :show_exceptions
        disable :raise_errors
        get('/boom') { raise 'contract boom' }
      end

      get '/boom', {}, { 'HTTP_ACCEPT' => 'text/html' }
      assert_equal 500, status
      assert_match(%r{<li class="frame-info framework">\s*<code>[^<]*lib/padrino-core/}, body)
    end
  end

  describe 'Padrino::Application.callers_to_ignore' do
    it 'is consulted by Sinatra::Base.caller_files to filter Padrino frames' do
      assert_respond_to Sinatra::Base, :callers_to_ignore
      assert_includes Sinatra::Base.private_methods, :cleaned_caller

      captured = nil
      Padrino.before_load { captured = Padrino::Application.caller_files }
      begin
        Padrino.load!
      ensure
        Padrino.clear!
      end

      refute_empty captured
      refute captured.any? { |path| path.include?('lib/padrino-core/') },
             "expected Padrino frames to be filtered from caller_files, got: #{captured.inspect}"
    end
  end

  describe 'Sinatra::Base middleware setup hooks' do
    it 'adds the session middleware through setup_sessions' do
      mock_app do
        enable :sessions
        set :session_secret, 'a' * 64
        get('/set') { session[:seen] = 'yes' }
        get('/get') { session[:seen].to_s }
      end

      get '/set'
      get '/get'
      assert_equal 'yes', body
    end

    it 'uses the session store given with use: and its config:' do
      store = Struct.new(:app, :config) do
        def call(env)
          app.call(env.merge('rack.session' => { 'store' => config[:name] }))
        end
      end
      mock_app do
        set :sessions, use: store, config: { name: 'mine' }
        get('/get') { session['store'].to_s }
      end

      get '/get'
      assert_equal 'mine', body
    end

    it 'wires Rack::Protection through Sinatra::Base.setup_protection on requests' do
      mock_app do
        set :protection, true
        get('/safe') { 'ok' }
      end

      get '/safe'
      assert_equal 200, status
      assert_equal 'nosniff', response['X-Content-Type-Options']
    end
  end

  describe 'Sinatra::Base.invoke_hook(:route_added)' do
    it 'notifies registered extensions with verb, path, and block when routes are added' do
      recorded = []
      ext = Module.new do
        define_singleton_method(:route_added) do |verb, path, block|
          recorded << [verb, path, block]
        end
      end

      route_block = proc { 'hooked' }
      mock_app do
        register ext
        get('/hooked', &route_block)
      end

      pairs = recorded.map { |verb, path, _| [verb, path] }
      assert_equal [['GET', '/hooked'], ['HEAD', '/hooked']], pairs
      assert(recorded.all? { |_, _, blk| blk.is_a?(Proc) })
    end
  end

  describe 'Sinatra::Base#route_missing forwarding as Rack middleware' do
    it 'forwards unmatched requests to the downstream @app' do
      downstream = proc { |env| [200, { 'content-type' => 'text/plain' }, ["downstream:#{env['PATH_INFO']}"]] }
      middleware_class = Class.new(Padrino::Application) do
        get('/handled') { 'padrino' }
      end

      @app = middleware_class.new(downstream)

      get '/handled'
      assert_equal 200, status
      assert_equal 'padrino', body

      get '/unmatched'
      assert_equal 200, status
      assert_equal 'downstream:/unmatched', body
    end
  end

  describe 'Sinatra::Base#force_encoding in dispatch!' do
    it 'transcodes @params string values to settings.default_encoding' do
      inject_binary_param = Class.new do
        def initialize(app)
          @app = app
        end

        def call(env)
          env['rack.request.query_string'] = 'name=raw'
          env['rack.request.query_hash'] = { 'name' => String.new("caf\xC3\xA9", encoding: Encoding::ASCII_8BIT) }
          @app.call(env)
        end
      end

      mock_app do
        use inject_binary_param
        get('/enc') { "#{params[:name].encoding.name}:#{params[:name]}" }
      end

      get '/enc?name=raw'
      assert_equal 200, status
      assert_equal 'UTF-8:café', body.dup.force_encoding(Encoding::UTF_8)
    end
  end

  describe 'Padrino::Logger::Rack env["rack.logger"] contract' do
    it 'exposes Padrino.logger through env["rack.logger"] and request.logger' do
      original_logger = Padrino.logger
      io = StringIO.new
      Padrino.logger = Padrino::Logger.new(stream: io, log_level: :debug)

      seen_env_logger = nil
      seen_req_logger = nil
      mock_app do
        enable :logging
        get('/log') do
          seen_env_logger = env['rack.logger']
          seen_req_logger = request.logger
          'logged'
        end
      end

      get '/log'
      assert_equal 200, status
      assert_same Padrino.logger, seen_env_logger
      assert_same Padrino.logger, seen_req_logger
    ensure
      Padrino.logger = original_logger
    end
  end

  describe 'Sinatra::Base.reset! ivar contract' do
    it 'clears @prototype, @extensions, @filters, and @conditions so the app rebuilds cleanly' do
      mock_app do
        before { @before_ran = true }
        get('/ping') { @before_ran ? 'pong' : 'missed' }
        condition { true } # left over: no route follows it
      end

      get '/ping'
      assert_equal 'pong', body
      assert @app.instance_variable_get(:@prototype)
      assert_includes @app.instance_variable_get(:@extensions), Padrino::Flash

      refute_empty @app.instance_variable_get(:@conditions)

      @app.reset!
      @app.reset_router!

      assert_nil @app.instance_variable_get(:@prototype)
      assert_empty @app.instance_variable_get(:@extensions)
      assert_empty @app.instance_variable_get(:@filters)[:before]
      assert_empty @app.instance_variable_get(:@filters)[:after]
      assert_empty @app.instance_variable_get(:@conditions)

      @app.get('/rebuilt') { 'fresh' }
      get '/rebuilt'
      assert_equal 'fresh', body
      assert_equal 1, @app.instance_variable_get(:@extensions).count(Padrino::Flash)
      assert_equal 1, @app.filters[:after].size
    end
  end
end
