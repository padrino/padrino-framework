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

  it 'should successfully filter hashes' do
    result = nil
    mock_app do
      post :family, params: [persons: [:name]] do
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
      post :family, params: [names: []] do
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
      post :i, params: [gotta: [:what]] do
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
      post :i, params: [gotta: [:what]] do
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

  it 'should apply the outer controller list to a nested controller unless it gives its own' do
    result = nil
    mock_app do
      controller :persons, params: [:name] do
        controller :admins do
          post(:create) { result = params; '' }
        end
        controller :guests, params: %i[name position] do
          post(:create) { result = params; '' }
        end
        controller :open, params: true do
          post(:create) { result = params; '' }
        end
      end
    end
    post "/admins/create?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'] }, result)
    post "/guests/create?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'], 'position' => @jack['position'] }, result)
    post "/open/create?#{@jack_query}"
    assert_equal(@jack, result)
  end

  it 'should keep the with: and parent: captures as strings unless the list types them, and other captures only when listed' do
    result = nil
    mock_app do
      controller :products, parent: :user do
        get(:show, with: :id, params: [:name]) { result = params; '' }
        get(:edit, with: :id, params: [{ id: Integer }]) { result = params; '' }
      end
      get(:category, map: '/category/:category', params: [:name]) { |category| result = [params, category]; '' }
      get(:listed, map: '/listed/:category', params: [:category]) { result = params; '' }
      get(:feed, provides: %i[html json], params: [:name]) { result = params; '' }
      get(:formats, provides: %i[html json], params: %i[name format]) { result = params; '' }
    end
    get '/user/1/products/show/2?name=Jack&admin=1'
    assert_equal({ 'user_id' => '1', 'id' => '2', 'name' => 'Jack' }, result)
    get '/user/1/products/edit/2'
    assert_equal({ 'user_id' => '1', 'id' => 2 }, result)
    get '/category/books?name=Jack'
    assert_equal([{ 'name' => 'Jack' }, 'books'], result)
    get '/listed/books'
    assert_equal({ 'category' => 'books' }, result)
    get '/feed.json?name=Jack'
    assert_equal({ 'name' => 'Jack' }, result)
    get '/formats.json?name=Jack'
    assert_equal({ 'name' => 'Jack', 'format' => 'json' }, result)
  end

  it 'should keep a with: or parent: capture only when the path gives it' do
    result = nil
    mock_app do
      get(:item, with: '(:id)?', params: [:name]) { result = params; '' }
      get(:listed, with: '(:id)?', params: [:id]) { result = params; '' }
      get(:required, with: :id, params: [:name]) { result = params; '' }
      controller :projects do
        parent :shop, optional: true
        get(:index, params: [:name]) { result = params; '' }
      end
    end
    get '/item/7?name=Jack'
    assert_equal({ 'id' => '7', 'name' => 'Jack' }, result)
    get '/item/?id=5&name=Jack'
    assert_equal({ 'name' => 'Jack' }, result)
    get '/item/?id[a]=5'
    assert_empty(result)
    get '/listed/?id=5'
    assert_equal({ 'id' => '5' }, result)
    get '/required/7?id=5'
    assert_equal({ 'id' => '7' }, result)
    get '/shop/3/projects?name=Jack'
    assert_equal({ 'shop_id' => '3', 'name' => 'Jack' }, result)
    get '/projects?shop_id=5&name=Jack'
    assert_equal({ 'name' => 'Jack' }, result)
  end

  it 'should keep a splat capture the path gives' do
    result = nil
    mock_app do
      get(:files, with: '*', params: [:name]) { result = params; '' }
    end
    get '/files/a/b?name=Jack'
    assert_equal({ 'splat' => ['a/b'], 'name' => 'Jack' }, result)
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

  it 'should empty a hash given under the name of a capture the path left out, for a reference taken before filtering' do
    kept = nil
    mock_app do
      before { kept = params[:id] }
      post(:item, with: '(:id)?', params: [:name]) { kept.inspect }
    end
    post '/item/?id[a]=5&name=Jack'
    assert_equal({}.inspect, body)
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
end
