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

  it 'should filter each hash of an array with the nested list' do
    result = nil
    mock_app do
      post :family, params: [{ persons: [:name, { age: Integer }] }] do
        result = params
        ''
      end
    end
    post '/family?persons[][name]=Jack&persons[][position]=agent&persons[][age]=50&persons[][name]=Kim'
    assert_equal({ 'persons' => [{ 'name' => 'Jack', 'age' => 50 }, { 'name' => 'Kim' }] }, result)
  end

  it 'should keep only the elements of an array that match the nested list' do
    result = nil
    mock_app do
      post :family, params: [{ persons: [:name] }, { names: [] }] do
        result = params
        ''
      end
    end
    post '/family?persons[]=Jack&persons[][name]=Kim&names[]=Teri&names[][name]=Chloe'
    assert_equal({ 'persons' => [{ 'name' => 'Kim' }], 'names' => ['Teri'] }, result)
    post '/family?persons[][]=Jack&names[][]=Teri'
    assert_equal({ 'persons' => [], 'names' => [] }, result)
  end

  it 'should drop an array or a hash given for an Integer' do
    result = nil
    mock_app do
      post :basic, params: [{ id: Integer }] do
        result = params
        ''
      end
    end
    post '/basic?id[]=1&id[]=2'
    assert_empty(result)
    post '/basic?id[a]=1'
    assert_empty(result)
    post '/basic?id=3'
    assert_equal({ 'id' => 3 }, result)
  end

  it 'should keep only a string given for a String' do
    result = nil
    mock_app do
      post :basic, params: [{ name: String }] do
        result = params
        ''
      end
    end
    post '/basic?name[]=Jack'
    assert_empty(result)
    post '/basic?name[first]=Jack'
    assert_empty(result)
    post '/basic?name=Jack'
    assert_equal({ 'name' => 'Jack' }, result)
  end

  it 'should cast an Integer given without a value to nil' do
    result = nil
    mock_app do
      post :basic, params: [{ id: Integer }] do
        result = params
        ''
      end
    end
    post '/basic?id'
    assert_equal({ 'id' => nil }, result)
  end

  it 'should drop the entries of a collection that are not hashes' do
    result = nil
    mock_app do
      post :family, params: [{ persons: [:name] }] do
        result = params
        ''
      end
    end
    post '/family?persons[1][name]=Jack&persons[1][position]=agent&persons[2]=Kim'
    assert_equal({ 'persons' => { '1' => { 'name' => 'Jack' } } }, result)
    post '/family?persons[2]=Kim&persons[1][name]=Jack&persons[1][position]=agent'
    assert_equal({ 'persons' => { '1' => { 'name' => 'Jack' } } }, result)
    input = StringIO.new(''.b)
    post '/family', {}, 'rack.input' => input, 'rack.request.form_input' => input,
                        'rack.request.form_hash' => JSON.parse('{"persons":{"bad":"x","0":{"name":"Jack","admin":true}}}')
    assert_equal({ 'persons' => { '0' => { 'name' => 'Jack' } } }, result)
  end

  it 'should drop a hash given for an empty nested list' do
    result = nil
    mock_app do
      post :family, params: [{ tags: [] }, { keep: [] }] do
        result = params
        ''
      end
      post :nested, params: [{ items: [{ tags: [] }] }] do
        result = params
        ''
      end
    end
    post '/family?tags[a]=1'
    assert_empty(result)
    post '/family?tags[0][a]=1&tags[1][b]=2'
    assert_empty(result)
    post '/family?tags=plain'
    assert_empty(result)
    input = StringIO.new(''.b)
    post '/family', {}, 'rack.input' => input, 'rack.request.form_input' => input,
                        'rack.request.form_hash' => JSON.parse('{"tags":{"a":1},"keep":["x",1]}')
    assert_equal({ 'keep' => ['x', 1] }, result)
    post '/family', {}, 'rack.input' => input, 'rack.request.form_input' => input,
                        'rack.request.form_hash' => JSON.parse('{"tags":{}}')
    assert_empty(result)
    post '/nested?items[0][tags][0][a]=1'
    assert_equal({ 'items' => { '0' => {} } }, result)
  end

  it 'should filter a nested hash as one record when the list names one of its keys' do
    result = nil
    mock_app do
      post :item, params: [{ news: [:name, { child: [:name] }] }] do
        result = params
        ''
      end
    end
    post '/item?news[name]=Jack&news[child][name]=Kim&news[child][x]=1'
    assert_equal({ 'news' => { 'name' => 'Jack', 'child' => { 'name' => 'Kim' } } }, result)
    post '/item?news[child][name]=Kim&news[child][x]=1&news[name]=Jack'
    assert_equal({ 'news' => { 'child' => { 'name' => 'Kim' }, 'name' => 'Jack' } }, result)
    post '/item?news[bad]=x&news[0][name]=Jack&news[0][child][name]=Kim&news[0][child][x]=1'
    assert_equal({ 'news' => { '0' => { 'name' => 'Jack', 'child' => { 'name' => 'Kim' } } } }, result)
    post '/item?news[0][name]=Jack&news[0][child][name]=Kim&news[0][child][x]=1&news[1][name]=Kim'
    assert_equal({ 'news' => { '0' => { 'name' => 'Jack', 'child' => { 'name' => 'Kim' } }, '1' => { 'name' => 'Kim' } } }, result)
  end

  it 'should keep only listed keys in a record whose values are hashes, whatever the key is called' do
    result = nil
    mock_app do
      post(:settings, params: [{ settings: [:theme] }]) { result = params; '' }
      post(:news, params: [{ news: %i[title meta] }]) { result = params; '' }
      post(:person, params: [{ person: [:name] }]) { result = params; '' }
    end
    post '/settings?settings[admin][theme]=x'
    assert_equal({ 'settings' => {} }, result)
    post '/settings?settings[theme]=dark&settings[admin][theme]=x'
    assert_equal({ 'settings' => { 'theme' => 'dark' } }, result)
    post '/settings?settings[admin][theme]=x&settings[theme]=dark'
    assert_equal({ 'settings' => { 'theme' => 'dark' } }, result)
    post '/news?news[title]=x&news[meta][a]=1'
    assert_equal({ 'news' => { 'title' => 'x', 'meta' => { 'a' => '1' } } }, result)
    post '/person?person[0][name]=Jack&person[0][admin]=1&person[1][name]=Kim'
    assert_equal({ 'person' => { '0' => { 'name' => 'Jack' }, '1' => { 'name' => 'Kim' } } }, result)
    post '/person?person[-1][name]=Kim'
    assert_equal({ 'person' => {} }, result)
  end

  it 'should filter the params a before filter kept a reference to' do
    kept = nil
    mock_app do
      before { kept = [params[:user], params[:users], params[:tags]] }
      post(:update, params: [{ user: [:name] }, { users: [:name] }, { tags: [] }]) { kept.inspect }
    end
    post '/update?user[name]=Jack&user[admin]=1&users[][name]=Kim&users[][admin]=1&users[]=x&tags[]=a&tags[][admin]=1'
    assert_equal [{ 'name' => 'Jack' }, [{ 'name' => 'Kim' }], ['a']].inspect, body
  end

  it 'should drop a collection key that is not valid UTF-8' do
    result = nil
    mock_app do
      post(:family, params: [{ persons: [:name] }]) { result = params; '' }
    end
    post '/family?persons[%FF][name]=x&persons[0][name]=Jack&admin=1'
    assert_equal 200, status
    assert_equal({ 'persons' => { '0' => { 'name' => 'Jack' } } }, result)
  end

  it 'should leave an error handler no params when a list stops partway' do
    mock_app do
      disable :raise_errors
      disable :show_exceptions
      error(NoMethodError) { params.inspect }
      post(:item, params: [:id, { name: proc(&:upcase) }]) { 'ok' }
    end
    post '/item?id=1&name[]=a&admin=1'
    assert_equal '{}', body
  end

  it 'should give the next route the values a passing route kept' do
    result = nil
    mock_app do
      post(:a, params: [{ users: [:name] }, { user: [:name] }]) { pass }
      post(:a) { result = params; '' }
    end
    post '/a?users[][name]=x&users[][age]=1&user[name]=y&user[age]=2&extra=1'
    assert_equal({ 'users' => [{ 'name' => 'x' }], 'user' => { 'name' => 'y' }, 'extra' => '1' }, result)
  end

  it 'should read a hash as one record when the list names its numeric keys' do
    result = nil
    mock_app do
      post(:survey, params: [{ answers: { '1' => String, '2' => [:text] } }]) { result = params; '' }
    end
    post '/survey?answers[1]=yes&answers[2][text]=hi&answers[2][x]=1'
    assert_equal({ 'answers' => { '1' => 'yes', '2' => { 'text' => 'hi' } } }, result)
    post '/survey?answers[1]=yes&answers[3][text]=hi'
    assert_equal({ 'answers' => { '1' => 'yes' } }, result)
  end

  it 'should drop the entries of a collection that are not under number keys' do
    result = nil
    mock_app do
      post(:family, params: [{ persons: [:name] }]) { result = params; '' }
    end
    post '/family?persons[p-1][name]=Jack&persons[p-2][name]=Kim'
    assert_equal({ 'persons' => {} }, result)
    post '/family?persons[0][name]=Jack&persons[new][name]=Kim&persons[1x][name]=Chloe&persons[2%0A][name]=Tony&persons[%D9%A1][name]=Ali'
    assert_equal({ 'persons' => { '0' => { 'name' => 'Jack' } } }, result)
    post '/family?persons[][name]=Jack&persons[][name]=Kim'
    assert_equal({ 'persons' => [{ 'name' => 'Jack' }, { 'name' => 'Kim' }] }, result)
  end

  it 'should call a proc with an array value' do
    result = nil
    mock_app do
      post :family, params: [{ names: proc { |v| Array(v).join(',') } }] do
        result = params
        ''
      end
    end
    post '/family?names[]=Jack&names[]=Kim'
    assert_equal({ 'names' => 'Jack,Kim' }, result)
  end

  it 'should keep the type given for a :with parameter' do
    result = nil
    mock_app do
      get :show, with: :id, params: [:name, { id: Integer }] do
        result = params
        ''
      end
      controller :persons, params: [:name, { id: Integer }] do
        get :edit, with: :id do
          result = params
          ''
        end
      end
    end
    get '/show/24?name=Jack&position=agent'
    assert_equal({ 'name' => 'Jack', 'id' => 24 }, result)
    get '/persons/edit/42?name=Kim&position=daughter'
    assert_equal({ 'name' => 'Kim', 'id' => 42 }, result)
  end

  it 'should keep the :parent parameters of a route with a params list' do
    result = nil
    mock_app do
      controller :posts, params: [:title] do
        controller :comments, parent: :post do
          get(:index) { result = params; '' }
        end
      end
      controller :notes, parent: :post, params: [:title] do
        get(:index) { result = params; '' }
      end
    end
    get '/post/7/comments?title=t&x=1'
    assert_equal({ 'title' => 't', 'post_id' => '7' }, result)
    get '/post/8/notes?title=t&x=1'
    assert_equal({ 'title' => 't', 'post_id' => '8' }, result)
  end

  it 'should keep a :with or :parent parameter only as a string' do
    result = nil
    mock_app do
      get(:list, with: '(:cat)?', params: [:title]) { result = params; '' }
      controller :products, params: [:title] do
        parent :shop, optional: true
        get(:index) { result = params; '' }
      end
    end
    get '/list/?title=t&cat[name]=x'
    assert_equal({ 'title' => 't' }, result)
    get '/list/?title=t&cat[]=x'
    assert_equal({ 'title' => 't' }, result)
    get '/list/?title=t&cat=x'
    assert_equal({ 'title' => 't', 'cat' => 'x' }, result)
    get '/list/books?title=t'
    assert_equal({ 'title' => 't', 'cat' => 'books' }, result)
    get '/products?title=t&shop_id[name]=x'
    assert_equal({ 'title' => 't' }, result)
    get '/shop/3/products?title=t'
    assert_equal({ 'title' => 't', 'shop_id' => '3' }, result)
  end

  it 'should keep the other captures of a route only when listed' do
    result = nil
    mock_app do
      get(:list, map: '/people/list(/:cat)?', params: [:title]) { result = params; '' }
      get(:items, map: '/items(.:format)?', params: [:title]) { result = params; '' }
    end
    get '/people/list?title=t&cat[name]=x'
    assert_equal({ 'title' => 't' }, result)
    get '/people/list/books?title=t'
    assert_equal({ 'title' => 't' }, result)
    get '/items?title=t&format[name]=x'
    assert_equal({ 'title' => 't' }, result)
    get '/items.json?title=t'
    assert_equal({ 'title' => 't' }, result)
  end

  it 'should pass the captures of a route to its action' do
    result = nil
    mock_app do
      get(:list, map: '/people/:cat/list', params: [:title]) { |cat| result = [cat, params]; '' }
      get(:show, map: '/people/:cat/show', params: %i[title cat]) { result = params; '' }
    end
    get '/people/books/list?title=t'
    assert_equal(['books', { 'title' => 't' }], result)
    get '/people/books/show?title=t'
    assert_equal({ 'title' => 't', 'cat' => 'books' }, result)
  end

  it 'should keep an Integer given for an Integer' do
    result = nil
    mock_app do
      post(:create, params: [{ id: Integer }]) { result = params; '' }
    end
    input = StringIO.new(''.b)
    post '/create', {}, 'rack.input' => input, 'rack.request.form_input' => input, 'rack.request.form_hash' => { 'id' => 5 }
    assert_equal({ 'id' => 5 }, result)
  end

  it 'should filter a collection of hashes under the documented key' do
    result = nil
    mock_app do
      post(:update, params: [{ users: %i[name age] }]) { result = params; '' }
    end
    post '/update?users[0][name]=a&users[0][age]=1&users[0][x]=1&users[1][name]=b'
    assert_equal({ 'users' => { '0' => { 'name' => 'a', 'age' => '1' }, '1' => { 'name' => 'b' } } }, result)
  end

  it 'should filter the routes of a nested controller with the outer list' do
    result = nil
    mock_app do
      controller :persons, params: [:name] do
        controller :children do
          get(:index) { result = params; '' }
        end
        controller :parents, params: [:position] do
          get(:index) { result = params; '' }
        end
        controller :all, params: true do
          get(:index) { result = params; '' }
        end
        get(:index) { result = params; '' }
      end
      get(:top) { result = params; '' }
    end
    get "/children?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'] }, result)
    get "/parents?#{@jack_query}"
    assert_equal({ 'position' => @jack['position'] }, result)
    get "/all?#{@jack_query}"
    assert_equal(@jack, result)
    get "/persons?#{@jack_query}"
    assert_equal({ 'name' => @jack['name'] }, result)
    get "/top?#{@jack_query}"
    assert_equal(@jack, result)
  end
end
