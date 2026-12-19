require_relative 'helper'

describe 'Padrino::ParamsProtection' do
  before do
    @teri = { 'name' => 'Teri Bauer', 'position' => 'baby' }
    @kim = { 'name' => 'Kim Bauer', 'position' => 'daughter', 'child' => @teri }
    @jack = { 'name' => 'Jack Bauer', 'position' => 'terrorist', 'child' => @kim }
    @family = { 'name' => 'Bauer', 'persons' => { 1 => @teri, 2 => @kim, 3 => @jack } }
    @jack_query = Padrino::Utils.build_uri_query(@jack)
  end

  it 'should drop all parameters except allowed ones' do
    result = nil
    mock_app do
      post :basic, params: [:name] do
        result = params
        ''
      end
    end
    post "/basic?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'] }, result)
  end

  it 'should preserve original params' do
    result = nil
    mock_app do
      post :basic, params: [:name] do
        result = original_params
        ''
      end
    end
    post "/basic?#{@jack_query}"
    assert_equal(@jack, result)
  end

  it 'should work with recursive data' do
    result = nil
    mock_app do
      post :basic, params: [:name, { child: [:name, { child: [:name] }] }] do
        result = [params, original_params]
        ''
      end
    end
    post "/basic?#{@jack_query}"
    assert_equal(
      [
        { 'name' => @jack['name'], 'child' => { 'name' => @kim['name'], 'child' => { 'name' => @teri['name'] } } },
        @jack
      ],
      result
    )
  end

  it 'should be able to process the data' do
    result = nil
    mock_app do
      post :basic, params: [:name, { position: proc { |v| "anti-#{v}" } }] do
        result = params
        ''
      end
    end
    post "/basic?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'], 'position' => 'anti-terrorist' }, result)
  end

  it 'should pass :with parameters' do
    result = nil
    mock_app do
      post :basic, with: %i[id tag], params: [:name] do
        result = params
        ''
      end
    end
    post "/basic/24/42?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'], 'id' => '24', 'tag' => '42' }, result)
  end

  it 'should not fail if :with is not an Array' do
    result = nil
    mock_app do
      post :basic, with: :id, params: [:id] do
        result = params
        ''
      end
    end
    post "/basic/24?#{@jack_query}"
    assert_equal({ 'id' => '24' }, result)
  end

  it 'should understand true or false values' do
    result = nil
    mock_app do
      get :hide, with: [:id], params: false do
        result = params
        ''
      end
      get :show, with: [:id], params: true do
        result = params
        ''
      end
    end
    get "/hide/1?#{@jack_query}"
    assert_equal({ 'id' => '1' }, result)
    get "/show/1?#{@jack_query}"
    assert_equal({ 'id' => '1' }.merge(@jack), result)
  end

  it 'should be configurable with controller options' do
    result = nil
    mock_app do
      controller :persons, params: [:name] do
        post :create, params: %i[name position] do
          result = params
          ''
        end
        post :update, with: [:id] do
          result = params
          ''
        end
        post :delete, params: true do
          result = params
          ''
        end
        post :destroy, with: [:id], params: false do
          result = params
          ''
        end
      end
      controller :noparam, params: false do
        get :index do
          result = params
          ''
        end
      end
    end
    post "/persons/create?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'], 'position' => 'terrorist' }, result)
    post '/persons/update/1?name=Chloe+O\'Brian&position=hacker'
    assert_equal({ 'id' => '1', 'name' => 'Chloe O\'Brian' }, result)
    post "/persons/delete?#{@jack_query}"
    assert_equal(@jack, result)
    post "/persons/destroy/1?#{@jack_query}"
    assert_equal({ 'id' => '1' }, result)
    get '/noparam?a=1;b=2'
    assert_empty(result)
  end

  it 'drops every param for params: nil on a controller, as on a route' do
    result = nil
    mock_app do
      controller :nilparam, params: nil do
        get :index do
          result = params
          ''
        end
        get :show, with: :id do
          result = params
          ''
        end
        get :open, params: true do
          result = params
          ''
        end
      end
      get :route_nil, params: nil do
        result = params
        ''
      end
    end
    get '/nilparam?a=1;b=2'
    assert_empty(result)
    get '/nilparam/show/7?a=1'
    assert_equal({ 'id' => '7' }, result)
    get '/nilparam/open?a=1'
    assert_equal({ 'a' => '1' }, result)
    get '/route_nil?a=1'
    assert_empty(result)
  end

  it 'should successfully filter hashes' do
    result = nil
    mock_app do
      post :family, params: [{ persons: [:name] }] do
        result = params
        ''
      end
    end
    post "/family?#{Padrino::Utils.build_uri_query(@family)}"
    assert_equal({ 'persons' => { '3' => { 'name' => @jack['name'] }, '2' => { 'name' => @kim['name'] }, '1' => { 'name' => @teri['name'] } } }, result)
  end

  it 'should pass arrays' do
    result = nil
    mock_app do
      post :family, params: [{ names: [] }] do
        result = params
        ''
      end
    end
    post "/family?#{Padrino::Utils.build_uri_query(names: %w[Jack Kim Teri])}"
    assert_equal({ 'names' => %w[Jack Kim Teri] }, result)
  end

  it 'should tolerate weird inflections' do
    result = nil
    mock_app do
      post :i, params: [{ gotta: [:what] }] do
        result = params
        ''
      end
    end
    post "/i?#{Padrino::Utils.build_uri_query(gotta: { what: 'go', who: 'self' })}"
    assert_equal({ 'gotta' => { 'what' => 'go' } }, result)
  end

  it 'should drop the key if the data type does not match route configuration' do
    result = nil
    mock_app do
      post :i, params: [{ gotta: [:what] }] do
        result = params
        ''
      end
    end
    post '/i?gotta=go'
    assert_empty(result)
  end

  it 'should keep only listed keys in a record whose values are hashes, whatever the key is called' do
    result = nil
    mock_app do
      post(:settings, params: [{ settings: [:theme] }]) { result = params; '' }
      post(:news, params: [{ news: %i[title meta] }]) { result = params; '' }
    end
    post '/settings?settings[admin][theme]=x'
    assert_equal({ 'settings' => {} }, result)
    post '/settings?settings[theme]=dark&settings[admin][theme]=x'
    assert_equal({ 'settings' => { 'theme' => 'dark' } }, result)
    post '/settings?settings[admin][theme]=x&settings[theme]=dark'
    assert_equal({ 'settings' => { 'theme' => 'dark' } }, result)
    post '/news?news[title]=x&news[meta][a]=1'
    assert_equal({ 'news' => { 'title' => 'x', 'meta' => { 'a' => '1' } } }, result)
  end

  it 'should read a collection from the entries under digit keys only' do
    result = nil
    mock_app do
      post(:family, params: [{ persons: [:name] }]) { result = params; '' }
    end
    post '/family?persons[0][name]=Jack&persons[0][admin]=1&persons[1][name]=Kim'
    assert_equal({ 'persons' => { '0' => { 'name' => 'Jack' }, '1' => { 'name' => 'Kim' } } }, result)
    post '/family?persons[p-1][name]=Jack&persons[p-2][name]=Kim'
    assert_equal({ 'persons' => {} }, result)
    post '/family?persons[0]=x&persons[1][name]=Kim'
    assert_equal({ 'persons' => { '1' => { 'name' => 'Kim' } } }, result)
    post '/family?persons[0][name]=Jack&persons[new][name]=Kim&persons[1x][name]=Chloe&persons[2%0A][name]=Tony&persons[%D9%A1][name]=Ali&persons[-1][name]=Bill'
    assert_equal({ 'persons' => { '0' => { 'name' => 'Jack' } } }, result)
    post '/family?persons[%FF][name]=x&persons[0][name]=Jack&admin=1'
    assert_equal 200, status
    assert_equal({ 'persons' => { '0' => { 'name' => 'Jack' } } }, result)
  end

  it 'should read a hash as one record when the list names its numeric keys' do
    result = nil
    mock_app do
      post(:survey, params: [{ answers: { '1' => true, '2' => [:text] } }]) { result = params; '' }
    end
    post '/survey?answers[1]=yes&answers[2][text]=hi&answers[2][x]=1'
    assert_equal({ 'answers' => { '1' => 'yes', '2' => { 'text' => 'hi' } } }, result)
  end

  it 'should filter each hash of an array by the nested list' do
    result = nil
    mock_app do
      post(:family, params: [{ persons: [:name] }, { tags: [] }]) { result = params; '' }
    end
    post '/family?persons[][name]=Jack&persons[][admin]=1&persons[]=x&tags[]=a&tags[][admin]=1'
    assert_equal({ 'persons' => [{ 'name' => 'Jack' }], 'tags' => ['a'] }, result)
    post '/family?tags[][]=a&tags[]=b'
    assert_equal({ 'tags' => ['b'] }, result)
  end

  it 'should filter the params a before filter kept a reference to' do
    kept = nil
    mock_app do
      before { kept = [params[:user], params[:users], params[:tags]] }
      post(:update, params: [{ user: [:name] }, { users: [:name] }, { tags: [] }]) { kept.inspect }
    end
    post '/update?user[name]=Jack&user[admin]=1&users[][name]=Kim&users[][admin]=1&tags[]=a&tags[][admin]=1'
    assert_equal [{ 'name' => 'Jack' }, [{ 'name' => 'Kim' }], ['a']].inspect, body
  end

  it 'should leave an error handler no params when a list stops partway' do
    mock_app do
      disable :raise_errors
      disable :show_exceptions
      error(NoMethodError) { params.inspect }
      post(:item, params: [:id, { name: proc(&:upcase) }]) { 'ok' }
    end
    post '/item?id=1&name[a]=b&admin=1'
    assert_equal '{}', body
  end

  it 'should drop a value an Integer entry cannot convert, and call a proc with an array' do
    result = nil
    mock_app do
      post(:item, params: [{ id: Integer }, { role: proc { |v| %w[user editor].include?(v) ? v : nil } }]) { result = params; '' }
    end
    post '/item?id[]=1&id[][admin]=x&role[]=admin'
    assert_equal({ 'role' => nil }, result)
    post '/item?id[a]=1&role=admin'
    assert_equal 200, status
    assert_equal({ 'role' => nil }, result)
    post '/item?id=7&role=user'
    assert_equal({ 'id' => 7, 'role' => 'user' }, result)
    post '/item?id'
    assert_equal({ 'id' => nil }, result)
    input = StringIO.new(''.b)
    post '/item', {}, 'rack.input' => input, 'rack.request.form_input' => input,
                      'rack.request.form_hash' => JSON.parse('{"id":5,"role":"editor"}')
    assert_equal({ 'id' => 5, 'role' => 'editor' }, result)
    post '/item', {}, 'rack.input' => input, 'rack.request.form_input' => input,
                      'rack.request.form_hash' => JSON.parse('{"id":1.5}')
    assert_empty(result)
  end

  it 'should keep a value for a String entry only when it is a string' do
    result = nil
    mock_app do
      post(:item, params: [{ name: String }]) { result = params; '' }
    end
    post '/item?name=Jack&admin=1'
    assert_equal({ 'name' => 'Jack' }, result)
    post '/item?name[]=Jack'
    assert_empty(result)
    post '/item?name[first]=Jack'
    assert_empty(result)
    post '/item?name'
    assert_empty(result)
    input = StringIO.new(''.b)
    post '/item', {}, 'rack.input' => input, 'rack.request.form_input' => input,
                      'rack.request.form_hash' => JSON.parse('{"name":5}')
    assert_empty(result)
  end

  it 'should drop a hash or a plain value given for an empty nested list, and a plain value for a non-empty one' do
    result = nil
    mock_app do
      post(:family, params: [{ tags: [] }, { user: [:name] }]) { result = params; '' }
    end
    post '/family?tags[a]=1&tags[0]=x&tags[1][a]=1&user=Jack'
    assert_empty(result)
    post '/family?tags=x&user[name]=Jack&user[admin]=1'
    assert_equal({ 'user' => { 'name' => 'Jack' } }, result)
    post '/family?tags[]=x&user[0][name]=Jack&user[0][admin]=1'
    assert_equal({ 'tags' => ['x'], 'user' => { '0' => { 'name' => 'Jack' } } }, result)
  end

  it 'should empty a hash or an array a list drops for a key it names, for a reference taken before filtering' do
    result = nil
    kept = nil
    mock_app do
      before { kept = [params[:id], params[:name], params[:tags], params[:other]] }
      post(:update, params: [{ id: Integer }, { name: String }, { tags: [] }]) { result = params; kept.inspect }
    end
    post '/update?id[a]=1&name[]=x&tags[0][a]=1&other[a]=1'
    assert_equal [{}, [], {}, { 'a' => '1' }].inspect, body
    assert_empty(result)
  end

  it "should check a list after the route's other conditions, whatever order the options are in" do
    result = nil
    seen = nil
    mock_app do
      def self.flag(value)
        condition { value }
      end
      define_singleton_method(:record) { |_| condition { seen = params.to_h; true } }
      post(:a, params: [{ users: [:name] }], flag: false) { 'A' }
      post(:a, params: [{ users: %i[name age] }]) { result = params; 'B' }
      post(:b, flag: false, params: [{ users: [:name] }]) { 'A' }
      post(:b, params: [{ users: %i[name age] }]) { result = params; 'B' }
      post(:c, params: [{ users: [:name] }], provides: :json) { 'A' }
      post(:c, params: [{ users: %i[name age] }], provides: :html) { result = params; 'B' }
      post(:d, provides: :json, params: [{ users: [:name] }]) { 'A' }
      post(:d, params: [{ users: %i[name age] }], provides: :html) { result = params; 'B' }
      post(:e, params: [:name], record: true) { result = params; '' }
    end
    %w[/a /b /c.html /d.html].each do |path|
      post "#{path}?users[][name]=Jack&users[][age]=1"
      assert_equal 'B', body, path
      assert_equal({ 'users' => [{ 'name' => 'Jack', 'age' => '1' }] }, result, path)
    end
    post '/e?name=Jack&admin=1'
    assert_equal({ 'name' => 'Jack', 'admin' => '1' }, seen)
    assert_equal({ 'name' => 'Jack' }, result)
  end

  it 'should hand a route reached by pass from a route body the nested values its list kept' do
    result = nil
    mock_app do
      post(:update, params: [{ users: [:name] }]) { pass }
      post(:update) { result = params; '' }
    end
    post '/update?users[][name]=Jack&users[][age]=1&admin=1'
    assert_equal({ 'users' => [{ 'name' => 'Jack' }], 'admin' => '1' }, result)
  end

  it 'inherits controller params: in nested controllers, allows overrides and opt-out, and restores outer params:' do
    result = nil
    mock_app do
      controller :outer, params: [:name] do
        controller :inherited do
          get(:show) { result = params; '' }
          controller :deep do
            get(:show) { result = params; '' }
          end
        end

        controller :override, params: [:position] do
          get(:show) { result = params; '' }
        end

        controller :drop_nil, params: nil do
          get(:show, with: :id) { result = params; '' }
        end

        controller :drop_false, params: false do
          get(:show, with: :id) { result = params; '' }
        end

        controller :open, params: true do
          get(:show) { result = params; '' }
          controller :nested_open do
            get(:show) { result = params; '' }
          end
        end

        get(:after) { result = params; '' }
      end

      controller :outer_nil, params: nil do
        controller :inner_nil do
          get(:show, with: :id) { result = params; '' }
        end
      end

      controller :outer_false, params: false do
        controller :inner_false do
          get(:show, with: :id) { result = params; '' }
        end
      end
    end

    get "/inherited/show?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'] }, result)
    get "/deep/show?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'] }, result)
    get "/override/show?#{@jack_query}"
    assert_equal({ 'position' => @jack['position'] }, result)
    get "/drop_nil/show/3?#{@jack_query}"
    assert_equal({ 'id' => '3' }, result)
    get "/drop_false/show/4?#{@jack_query}"
    assert_equal({ 'id' => '4' }, result)
    get "/open/show?#{@jack_query}"
    assert_equal(@jack, result)
    get "/nested_open/show?#{@jack_query}"
    assert_equal(@jack, result)
    get "/outer/after?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'] }, result)
    get "/inner_nil/show/7?#{@jack_query}"
    assert_equal({ 'id' => '7' }, result)
    get "/inner_false/show/8?#{@jack_query}"
    assert_equal({ 'id' => '8' }, result)
  end

  it 'allows parent: path captures under a list, with:, nil, false, [], and inherited controller params:' do
    result = nil
    mock_app do
      controller :posts, parent: :user, params: [:name] do
        get(:index) { result = params; '' }
        get(:show, with: :id) { result = params; '' }
        get(:nil_list, params: nil) { result = params; '' }
        get(:false_list, params: false) { result = params; '' }
        get(:empty_list, params: []) { result = params; '' }
        get(:abs, map: '/abs/:lang') { result = params; '' }
      end

      controller :outer, params: [:name] do
        controller :comments, parent: :users do
          get(:show, with: :id) { result = params; '' }
        end
      end
    end

    get "/user/5/posts?#{@jack_query}"
    assert_equal({ 'user_id' => '5', 'name' => @jack['name'] }, result)
    get "/user/5/posts/show/9?#{@jack_query}"
    assert_equal({ 'user_id' => '5', 'id' => '9', 'name' => @jack['name'] }, result)
    get "/user/5/posts/nil_list?#{@jack_query}"
    assert_equal({ 'user_id' => '5' }, result)
    get "/user/5/posts/false_list?#{@jack_query}"
    assert_equal({ 'user_id' => '5' }, result)
    get "/user/5/posts/empty_list?#{@jack_query}"
    assert_equal({ 'user_id' => '5' }, result)
    get "/abs/en?user_id=99&#{@jack_query}"
    assert_equal({ 'lang' => 'en', 'name' => @jack['name'] }, result)
    get "/users/4/comments/show/12?#{@jack_query}"
    assert_equal({ 'user_id' => '4', 'id' => '12', 'name' => @jack['name'] }, result)
  end

  it 'allows named map:, string, controller map:, and regexp path captures under a list, with:, nil, false, and []' do
    result = nil
    block_arg = nil
    mock_app do
      get(:m_list, map: '/m/:lang', params: [:name]) { |lang| block_arg = lang; result = params; '' }
      get(:m_with, map: '/mw/:lang', with: :id, params: [:name]) { result = params; '' }
      get(:m_nil, map: '/mn/:lang', params: nil) { result = params; '' }
      get(:m_false, map: '/mf/:lang', params: false) { |lang| block_arg = lang; result = params; '' }
      get(:m_empty, map: '/me/:lang', params: []) { result = params; '' }
      get('/s/:lang', params: [:name]) { result = params; '' }
      get(%r{/r/(?<lang>[a-z]+)}, params: [:name]) { result = params; '' }
      get(:m_fmt, map: '/mf2/:lang', provides: :json, params: [:name]) { result = params; '' }

      controller :docs, map: '/:locale/docs', params: [:name] do
        get(:show, with: :id) { result = params; '' }
      end
    end

    get "/m/en?#{@jack_query}"
    assert_equal 'en', block_arg
    assert_equal({ 'lang' => 'en', 'name' => @jack['name'] }, result)
    get "/mw/fr/3?#{@jack_query}"
    assert_equal({ 'lang' => 'fr', 'id' => '3', 'name' => @jack['name'] }, result)
    get "/mn/de?#{@jack_query}"
    assert_equal({ 'lang' => 'de' }, result)
    get "/mf/es?#{@jack_query}"
    assert_equal 'es', block_arg
    assert_equal({ 'lang' => 'es' }, result)
    get "/me/it?#{@jack_query}"
    assert_equal({ 'lang' => 'it' }, result)
    get "/s/ja?#{@jack_query}"
    assert_equal({ 'lang' => 'ja', 'name' => @jack['name'] }, result)
    get "/r/pt?#{@jack_query}"
    assert_equal({ 'lang' => 'pt', 'name' => @jack['name'] }, result)
    get "/mf2/ko.json?#{@jack_query}"
    assert_equal({ 'lang' => 'ko', 'name' => @jack['name'] }, result)
    get "/uk/docs/show/42?#{@jack_query}"
    assert_equal({ 'locale' => 'uk', 'id' => '42', 'name' => @jack['name'] }, result)
  end

  it 'allows named splat and brace captures but not the unnamed splat, while keeping block args' do
    result = nil
    block_args = nil
    mock_app do
      get('/files/*', params: [:name]) { |path| block_args = [path]; result = params; '' }
      get('/named/*path', params: false) { |path| block_args = [path]; result = params; '' }
      get('/mixed/:lang/*rest', params: [:name]) { |lang, rest| block_args = [lang, rest]; result = params; '' }
      get('/brace/{id}', params: [:name]) { result = params; '' }
    end

    get "/files/a/b?#{@jack_query}"
    assert_equal ['a/b'], block_args
    assert_equal({ 'name' => @jack['name'] }, result)
    get "/files/a/b?splat=z&#{@jack_query}"
    assert_equal({ 'name' => @jack['name'] }, result)
    get "/named/a/b?#{@jack_query}"
    assert_equal ['a/b'], block_args
    assert_equal({ 'path' => 'a/b' }, result)
    get "/mixed/en/x/y?#{@jack_query}"
    assert_equal ['en', 'x/y'], block_args
    assert_equal({ 'lang' => 'en', 'rest' => 'x/y', 'name' => @jack['name'] }, result)
    get "/brace/5?#{@jack_query}"
    assert_equal({ 'id' => '5', 'name' => @jack['name'] }, result)
  end

  it 'lets explicit type or proc entries in params: take precedence over auto-allowed path captures' do
    result = nil
    mock_app do
      get(:by_with, with: :id, params: [{ id: Integer }]) { result = params; '' }
      get(:by_parent, parent: :user, params: [{ user_id: Integer }]) { result = params; '' }
      get(:by_map, map: '/m/:lang', params: [{ lang: proc(&:upcase) }]) { result = params; '' }
    end

    get "/by_with/7?#{@jack_query}"
    assert_equal({ 'id' => 7 }, result)
    get "/user/5/by_parent?#{@jack_query}"
    assert_equal({ 'user_id' => 5 }, result)
    get "/m/en?#{@jack_query}"
    assert_equal({ 'lang' => 'EN' }, result)
  end

  it 'keeps only values the path captured, not query or body values under a capture name' do
    result = nil
    mock_app do
      get(:opt, map: '/opt(/:id)?', params: [:name]) { result = params; '' }
      get('/opt2/:id?', params: [:name]) { result = params; '' }
      post(:p, map: '/p(/:id)?', params: [:name]) { result = params; '' }
      get(%r{/rx(?:/(?<id>\d+))?}, params: [:name]) { result = params; '' }
      get('/brace/{id}', params: [:name]) { result = params; '' }
      get('/bp/{+rest}', params: [:x]) { result = params; '' }
      get('/fmt(.:format)?', params: [:name]) { result = params; '' }
      get(:w, with: :id, params: [:name]) { result = params; '' }
      controller :items, params: [:title] do
        parent :shop, optional: true
        get(:index) { result = params; '' }
      end
    end

    get '/opt?name=a&id[admin]=1'
    assert_equal({ 'name' => 'a' }, result)
    get '/opt/7?name=a&id[admin]=1'
    assert_equal({ 'name' => 'a', 'id' => '7' }, result)
    get '/opt2/?name=a&id=9'
    assert_equal({ 'name' => 'a' }, result)
    post '/p?name=a', 'id[role]' => 'admin'
    assert_equal({ 'name' => 'a' }, result)
    get '/rx?id[x]=1&name=a'
    assert_equal({ 'name' => 'a' }, result)
    get '/rx/4?id=9&name=a'
    assert_equal({ 'name' => 'a', 'id' => '4' }, result)
    get '/brace/5?id[admin]=1&name=a'
    assert_equal({ 'name' => 'a', 'id' => '5' }, result)
    get '/brace/5?id=1'
    assert_equal({ 'id' => '5' }, result)
    get '/bp/a/b?rest[r]=Q&x=1'
    assert_equal({ 'x' => '1', 'rest' => 'a/b' }, result)
    get '/fmt?format=evil&name=a'
    assert_equal({ 'name' => 'a' }, result)
    get '/w/5?id[x]=1'
    assert_equal({ 'id' => '5' }, result)
    get '/items?title=t&shop_id[x]=9'
    assert_equal({ 'title' => 't' }, result)
    get '/shop/3/items?title=t&shop_id=9'
    assert_equal({ 'title' => 't', 'shop_id' => '3' }, result)
  end

  it 'keeps what a before filter set or removed under a path-captured name' do
    result = nil
    mock_app do
      before do
        params['id'] = params['id'].to_i if request.path_info.start_with?('/cast/')
        params.delete('id') if request.path_info.start_with?('/drop/')
      end
      get('/cast/:id', params: [:name]) { result = params; '' }
      get('/drop/:id', params: [:name]) { result = params; '' }
    end

    get '/cast/12?name=a'
    assert_equal({ 'name' => 'a', 'id' => 12 }, result)
    get '/drop/12?name=a&id=9'
    assert_equal({ 'name' => 'a' }, result)
  end

  it 'gives a listed path capture the path value, not a query value of the same name' do
    result = nil
    mock_app do
      get('/lb/{id}', params: [:id]) { result = params; '' }
      get('/li/{id}', params: { id: Integer }) { result = params; '' }
      get('/lc/:id', params: [:id]) { result = params; '' }
    end

    get '/lb/5?id=9'
    assert_equal({ 'id' => '5' }, result)
    get '/li/5?id=9'
    assert_equal({ 'id' => 5 }, result)
    get '/lc/5?id=9'
    assert_equal({ 'id' => '5' }, result)
  end

  it 'allows a path-captured name only on the route that captured it, after a pass' do
    result = nil
    mock_app do
      get('/pp/:id', params: [:name]) { pass }
      get('/pp/*', params: [:name]) { result = params; '' }
    end

    get '/pp/5?name=a&id=9'
    assert_equal({ 'name' => 'a' }, result)
  end

  it 'lets a path capture win over a query value of the same name without a params filter' do
    result = nil
    mock_app do
      get('/ub/{id}') { result = params['id']; '' }
      get(%r{/ur/(?<id>\d+)}) { result = params['id']; '' }
      get('/uc/:id') { result = params['id']; '' }
      get('/us/*') { result = params['splat']; '' }
    end

    get '/ub/5?id=9'
    assert_equal '5', result
    get '/ur/5?id=9'
    assert_equal '5', result
    get '/uc/5?id=9'
    assert_equal '5', result
    get '/us/a/b?splat=q'
    assert_equal ['a/b'], result
  end
end
