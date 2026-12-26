require_relative 'helper'

describe 'Padrino::Api' do
  [Padrino::Application, Sinatra::Base].each do |base|
    describe "in a #{base}" do
      define_method(:json_app) do |&block|
        mock_app(base) do
          set :host_authorization, {}
          set :protect_from_csrf, false
          register Padrino::Api
          class_eval(&block)
        end
      end

      def send_json(verb, path, body, type = 'application/json')
        send(verb, path, {}, 'CONTENT_TYPE' => type, :input => body)
      end

      def answer
        [status, last_response.media_type, JSON.parse(body)]
      end

      it 'should read params from a JSON body' do
        json_app { post('/notes/:id') { json(params.to_h.reject { |key, _| key == 'format' }) } }
        ['application/json', 'application/json; charset=utf-8', 'application/vnd.api+json', 'Application/JSON'].each do |type|
          send_json(:post, '/notes/7?id=1&from=query', '{"id":2,"title":"Café","tags":["a",{"b":null}],"done":true}', type)
          expected = { 'id' => '7', 'from' => 'query', 'title' => 'Café', 'tags' => ['a', { 'b' => nil }], 'done' => true }
          assert_equal [200, 'application/json', expected], answer
        end
      end

      it 'should leave the other kinds of body as they are' do
        json_app do
          post('/') { json(params.to_h) }
          post('/raw') { json([params.to_h, request.body.read]) }
        end
        post '/', title: 'Form'
        assert_equal({ 'title' => 'Form' }, JSON.parse(body))
        send_json(:post, '/raw', '{"a":1}', 'text/plain')
        assert_equal [{}, '{"a":1}'], JSON.parse(body)
      end

      it 'should name a JSON value that is no object, and take an empty body for no params' do
        json_app { post('/') { json(params.to_h) } }
        send_json(:post, '/', '[{"title":"a"}]')
        assert_equal({ '_json' => [{ 'title' => 'a' }] }, JSON.parse(body))
        ['', " \n"].each do |empty|
          send_json(:post, '/', empty)
          assert_equal [200, 'application/json', {}], answer
        end
      end

      it 'should leave the body to read again' do
        json_app { post('/') { json([params[:a], request.body.read]) } }
        send_json(:post, '/', '{"a":1}')
        assert_equal [1, '{"a":1}'], JSON.parse(body)
      end

      it 'should answer 400 to a body that is not JSON, without running the route' do
        ran = false
        json_app { post('/') { ran = true } }
        ['{', '{"a":NaN}', "\xFF", "{\"a\":\"\xFF\"}", "\xEF\xBB\xBF{}", "\0"].each do |bad|
          send_json(:post, '/', bad)
          assert_equal [400, 'application/json', { 'error' => 'The request body is not valid JSON' }], answer
        end
        refute ran
      end

      it 'should answer errors as JSON' do
        json_app do
          set :raise_errors, false
          get('/empty') { halt 409 }
          get('/text') { halt 422, 'title is required' }
          get('/json') { halt 422, json(errors: { title: ['is required'] }) }
          get('/to_json') { halt 422, [1].to_json }
          get('/problem') { halt 422, { 'content-type' => 'application/problem+json' }, '{"title":"x"}' }
          get('/brace') { halt 422, '{title} is required' }
          get('/bytes') { halt 422, "no \xFF".b }
          get('/message') { raise Sinatra::NotFound, "No note 'x' <y>" }
          get('/string') { halt 422, json('a string') }
          get('/template') { halt 422, "\n{\"error\":\"from a template\"}\n" }
          get('/mixed') { halt 422, ['é', "\xFF".b] }
          get('/unknown') { halt 499 }
          get('/raise') { raise 'secret' }
          get('/html') { halt 409, { 'content-type' => 'text/html', 'content-length' => '4' }, ['<h1>'] }
          get('/less') { halt 422, '< 3 letters' }
          get('/down') { halt 503, 'Back at 5pm' }
          get('/ok') { 'fine' }
        end
        {
          '/none' => [404, { 'error' => 'Not Found' }],
          '/empty' => [409, { 'error' => 'Conflict' }],
          '/text' => [422, { 'error' => 'title is required' }],
          '/json' => [422, { 'errors' => { 'title' => ['is required'] } }],
          '/to_json' => [422, [1]],
          '/brace' => [422, { 'error' => '{title} is required' }],
          '/bytes' => [422, { 'error' => 'no �' }],
          '/message' => [404, { 'error' => "No note 'x' <y>" }],
          '/string' => [422, 'a string'],
          '/template' => [422, { 'error' => 'from a template' }],
          '/mixed' => [422, { 'error' => 'é�' }],
          '/unknown' => [499, { 'error' => 'Error' }],
          '/raise' => [500, { 'error' => 'Internal Server Error' }],
          '/html' => [409, { 'error' => 'Conflict' }],
          '/less' => [422, { 'error' => '< 3 letters' }],
          '/down' => [503, { 'error' => 'Back at 5pm' }]
        }.each do |path, (status, error)|
          get path
          assert_equal [status, 'application/json', error], answer, path
          assert_equal body.bytesize.to_s, last_response['content-length'] if last_response['content-length']
        end
        get '/problem'
        assert_equal [422, 'application/problem+json', { 'title' => 'x' }], answer
        get '/ok'
        assert_equal 'fine', body
      end

      it "should let the app's own error blocks answer" do
        json_app do
          set :raise_errors, false
          error(404) { json(code: 'missing') }
          error(ArgumentError) { halt 422, 'bad argument' }
          error { json(code: 'broken') }
          get('/argument') { raise ArgumentError }
          get('/raise') { raise 'secret' }
        end
        get '/none'
        assert_equal [404, 'application/json', { 'code' => 'missing' }], answer
        get '/raise'
        assert_equal [500, 'application/json', { 'code' => 'broken' }], answer
        get '/argument'
        assert_equal [422, 'application/json', { 'error' => 'bad argument' }], answer
      end

      it 'should run the error blocks of a parent class and those defined before it' do
        parent = Class.new(base) do
          error(404) { json(code: 'parent') }
        end
        ran = []
        app = Class.new(parent) do
          set :environment, :production
          set :host_authorization, {}
          set :dump_errors, false
          error do
            ran << env['sinatra.error'].message
            halt 503
          end
          register Padrino::Api
          get('/raise') { raise 'broken' }
        end
        request = Rack::MockRequest.new(app)
        assert_equal '{"code":"parent"}', request.get('/none').body
        assert_equal '{"error":"Service Unavailable"}', request.get('/raise').body
        assert_equal ['broken'], ran
      end

      it "should not depend on the app's own json helper" do
        json_app do
          helpers do
            def json(status, object)
              halt status, object.to_json
            end
          end
        end
        get '/none'
        assert_equal [404, 'application/json', { 'error' => 'Not Found' }], answer
      end

      it 'should leave streams, files and the app behind it alone' do
        json_app do
          get('/stream') { [500, { 'content-type' => 'text/plain' }, Enumerator.new { |out| out << 'streamed' }] }
          get('/file') { send_file __FILE__, status: 404, type: 'text/plain' }
        end
        get '/stream'
        assert_equal [500, 'streamed'], [status, body]
        get '/file'
        assert_equal [404, File.binread(__FILE__)], [status, body.b]

        api = @app
        outer = Rack::Builder.new do
          use api
          run ->(env) { env['PATH_INFO'] == '/page' ? [404, { 'content-type' => 'text/html' }, ['<h1>Mine</h1>']] : [200, {}, [env['rack.input'].read]] }
        end
        request = Rack::MockRequest.new(outer)
        page = request.get('/page')
        assert_equal ['text/html', '<h1>Mine</h1>'], [page.media_type, page.body]
        assert_equal '{"a":1}', request.post('/echo', 'CONTENT_TYPE' => 'application/json', input: '{"a":1}').body
      end

      it 'should read a body that something read before' do
        json_app do
          before { request.body.read }
          post('/a') { call(env.merge('PATH_INFO' => '/b')) }
          post('/b') { json(params.to_h) }
        end
        send_json(:post, '/a', '{"a":1}')
        assert_equal({ 'a' => 1 }, JSON.parse(body))
      end

      it 'should show an exception where the app does' do
        json_app { get('/') { raise 'visible' } }
        assert_equal('visible', assert_raises(RuntimeError) { get '/' }.message)
      end

      it 'should answer with error blocks in development, and show the exceptions they leave' do
        app = Class.new(base) do
          set :environment, :development
          set :host_authorization, {}
          set :dump_errors, false
          register Padrino::Api
          error(ArgumentError) { halt 422, 'bad argument' }
          get('/argument') { raise ArgumentError }
          get('/raise') { raise 'visible' }
        end
        request = Rack::MockRequest.new(app)
        answer = request.get('/argument')
        assert_equal [422, '{"error":"bad argument"}'], [answer.status, answer.body]
        answer = request.get('/raise')
        assert_equal 500, answer.status
        assert_match(/RuntimeError.*visible/, answer.body)

        app = Class.new(base) do
          set :environment, :development
          set :show_exceptions, false
          register Padrino::Api
        end
        refute app.show_exceptions
      end

      it 'should answer with a block for every exception in development' do
        parent = Class.new(base) do
          set :environment, :development
          set :host_authorization, {}
          set :dump_errors, false
          error { json(code: 'broken') }
        end
        app = Class.new(parent) do
          set :environment, :development
          register Padrino::Api
          get('/') { raise 'secret' }
        end
        answer = Rack::MockRequest.new(app).get('/')
        assert_equal [500, '{"code":"broken"}'], [answer.status, answer.body]
      end

      it 'should hide exceptions once the environment is production' do
        define = proc do
          set :host_authorization, {}
          set :dump_errors, false
          set :environment, :development
          register Padrino::Api
          get('/') { raise 'secret' }
        end
        same = Class.new(base, &define)
        same.set :environment, :production
        child = Class.new(Class.new(base, &define)) { set :environment, :production }
        [same, child].each do |app|
          assert_equal '{"error":"Internal Server Error"}', Rack::MockRequest.new(app).get('/').body
        end
      end

      it 'should answer with a Hash as its JSON' do
        json_app do
          helpers { def json(_status, _object); end }
          get('/') { { ok: true } }
          get('/halt') { halt 422, error: 'title is required', field: 'title' }
        end
        get '/'
        assert_equal [200, 'application/json', { 'ok' => true }], answer
        get '/halt'
        assert_equal [422, 'application/json', { 'error' => 'title is required', 'field' => 'title' }], answer
      end

      it 'should leave errors with another type alone, and texts that only look like a page' do
        json_app do
          get('/xml') { halt 422, { 'content-type' => 'application/xml' }, '<error/>' }
          get('/text') { halt 422, '<title> is required' }
          get('/header') { halt 422, '<header> is missing' }
          get('/plain') { halt 409, { 'content-type' => 'text/plain' }, 'taken' }
          get('/empty') { content_type(:csv) && halt(401) }
          get('/page') { halt 404, params[:page] }
          get('/problem') do
            content_type 'application/problem+json'
            halt 422, json(title: 'Invalid')
          end
        end
        get '/xml'
        assert_equal ['application/xml', '<error/>'], [last_response.media_type, body]
        get '/text'
        assert_equal [422, 'application/json', { 'error' => '<title> is required' }], answer
        assert_nil headers['www-authenticate']
        get '/header'
        assert_equal [422, 'application/json', { 'error' => '<header> is missing' }], answer
        get '/problem'
        assert_equal [422, 'application/problem+json', { 'title' => 'Invalid' }], answer
        get '/plain'
        assert_equal [409, 'application/json', { 'error' => 'taken' }], answer
        get '/empty'
        assert_equal [401, 'application/json', { 'error' => 'Unauthorized' }], answer
        assert_equal 'Bearer', headers['www-authenticate']
        ['<!DOCTYPE html><p>x</p>', "\n<HTML>", '<!-- x --><html>', '<?xml version="1.0"?><html>', '<h1>x</h1>'].each do |page|
          get '/page', page: page
          assert_equal [404, 'application/json', { 'error' => 'Not Found' }], answer, page
        end
      end

      it 'should pass options on to the object' do
        json_app do
          note = Object.new
          def note.to_json(options = {})
            JSON.generate(options)
          end
          get('/') { json note, include: :comments }
        end
        get '/'
        assert_equal [200, 'application/json', { 'include' => 'comments' }], answer
      end

      it 'should check a bearer token' do
        json_app do
          before { halt 401 unless bearer_token?('s3cret') || request.path_info == '/token' }
          get('/') { json(ok: true) }
          get('/token') { json([bearer_token, bearer_token&.encoding.to_s, bearer_token?(nil), bearer_token?('')]) }
        end
        get '/'
        assert_equal [401, 'application/json', { 'error' => 'Unauthorized' }], answer
        assert_equal 'Bearer', headers['www-authenticate']
        ['Bearer s3cret', 'bearer  s3cret '].each do |value|
          get '/', {}, 'HTTP_AUTHORIZATION' => value.b
          assert_equal 200, status
        end
        ['Bearer', 'Bearer ', 'Bearer s3cre', 'Bearer s3cret x', 'Basic s3cret', 's3cret', "Bearer s3cret\xFF".b].each do |value|
          get '/', {}, 'HTTP_AUTHORIZATION' => value
          assert_equal 401, status, value
        end
        get '/token', {}, 'HTTP_AUTHORIZATION' => 'Bearer 1|abc=='.b
        assert_equal ['1|abc==', 'UTF-8', false, false], JSON.parse(body)
        get '/token'
        assert_equal [nil, '', false, false], JSON.parse(body)
      end

      it 'should keep another authentication scheme' do
        json_app { get('/') { halt 401, { 'www-authenticate' => 'Basic realm="x"' }, '' } }
        get '/'
        assert_equal 'Basic realm="x"', headers['www-authenticate']
      end
    end
  end

  it "should log an exception with the app's logger in production" do
    logged = StringIO.new
    logger = Padrino.logger
    Padrino.logger = Logger.new(logged)
    app = Class.new(Padrino::Application) do
      set :environment, :production
      set :host_authorization, {}
      set :dump_errors, false
      register Padrino::Api
      get('/') { raise 'boom' }
    end
    answer = Rack::MockRequest.new(app).get('/')
    assert_equal [500, '{"error":"Internal Server Error"}'], [answer.status, answer.body]
    assert_includes logged.string, 'RuntimeError - boom'
  ensure
    Padrino.logger = logger
  end

  it 'should filter a JSON body with the params of a route' do
    mock_app do
      set :protect_from_csrf, false
      register Padrino::Api
      post(:create, map: '/', provides: :json, params: [:title, { count: Integer, notes: [:text] }]) { json(params.to_h) }
    end
    post '/', {}, 'CONTENT_TYPE' => 'application/json', 'HTTP_ACCEPT' => 'application/json',
                  :input => '{"title":"a","count":"2","admin":true,"notes":[{"text":"b","admin":true}]}'
    assert_equal({ 'title' => 'a', 'count' => 2, 'notes' => [{ 'text' => 'b' }] }, JSON.parse(body))
  end

  it 'should answer JSON for a wrong verb and a type the route does not give' do
    mock_app do
      set :protect_from_csrf, false
      register Padrino::Api
      get(:index, map: '/', provides: :json) { json([]) }
    end
    post '/'
    assert_equal [405, { 'error' => 'Method Not Allowed' }], [status, JSON.parse(body)]
    get '/', {}, 'HTTP_ACCEPT' => 'image/png'
    assert_equal [406, { 'error' => 'Not Acceptable' }], [status, JSON.parse(body)]
  end
end
