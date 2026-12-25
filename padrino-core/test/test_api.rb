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
        ['{', '{"a":NaN}', "\xFF", "{\"a\":\"\xFF\"}", "\xEF\xBB\xBF{}"].each do |bad|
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
          get('/message') { raise Sinatra::NotFound, 'No such note' }
          get('/raise') { raise 'secret' }
          get('/html') { halt 409, { 'content-type' => 'text/html', 'content-length' => '4' }, ['<h1>'] }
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
          '/message' => [404, { 'error' => 'No such note' }],
          '/raise' => [500, { 'error' => 'Internal Server Error' }],
          '/html' => [409, { 'error' => '<h1>' }],
          '/down' => [503, { 'error' => 'Back at 5pm' }]
        }.each do |path, (status, error)|
          get path
          assert_equal [status, 'application/json', error], answer, path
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

      it 'should show an exception where the app does' do
        json_app { get('/') { raise 'visible' } }
        assert_equal('visible', assert_raises(RuntimeError) { get '/' }.message)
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
