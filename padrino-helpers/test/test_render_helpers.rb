require_relative 'helper'
require 'ostruct'
require_relative 'fixtures/render_app/app'

describe 'RenderHelpers' do
  def app
    RenderDemo
  end

  describe 'for #partial method and object' do
    before { get '/partial/object' }
    it 'should render partial html with object' do
      assert_response_has_tag 'h1', content: 'User name is John'
    end
    it 'should have no counter index for single item' do
      assert_response_has_no_tag 'p', content: 'My counter is 1'
    end
    it 'should include extra locals information' do
      assert_response_has_tag 'p', content: 'Extra is bar'
    end
  end

  describe 'for #partial method and collection' do
    before { get '/partial/collection' }
    it 'should render partial html with collection' do
      assert_response_has_tag 'h1', content: 'User name is John'
      assert_response_has_tag 'h1', content: 'User name is Billy'
    end
    it 'should include counter which contains item index' do
      assert_response_has_tag 'p', content: 'My counter is 1'
      assert_response_has_tag 'p', content: 'My counter is 2'
    end
    it 'should include extra locals information' do
      assert_response_has_tag 'p', content: 'Extra is bar'
    end
  end

  describe 'for #partial with ext and collection' do
    before { get '/partial/collection.ext' }
    it 'should not fail horribly with `invalid locals key` RuntimeError' do
      assert_response_has_tag 'h1', content: 'User name is John'
    end
  end

  describe 'for #partial method and locals' do
    before { get '/partial/locals' }
    it 'should render partial html with locals' do
      assert_response_has_tag 'h1', content: 'User name is John'
    end
    it 'should have no counter index for single item' do
      assert_response_has_no_tag 'p', content: 'My counter is 1'
    end
    it 'should include extra locals information' do
      assert_response_has_tag 'p', content: 'Extra is bar'
    end
  end

  describe 'for #partial method taking a path starting with forward slash' do
    before { get '/partial/foward_slash' }
    it 'should render partial without throwing an error' do
      assert_response_has_tag 'h1', content: 'User name is John'
    end
  end

  describe 'for #partial method with unsafe engine' do
    it 'should render partial without escaping it' do
      get '/partial/unsafe'
      assert_response_has_tag 'h1', content: 'User name is John'
    end
    it 'should render partial object without escaping it' do
      get '/partial/unsafe_one'
      assert_response_has_tag 'h1', content: 'User name is Mary'
    end
    it 'should render partial collection without escaping it' do
      get '/partial/unsafe_many'
      assert_response_has_tag 'h1', content: 'User name is John'
      assert_response_has_tag 'h1', content: 'User name is Mary'
    end
    it 'should render unsafe partial without escaping it' do
      get '/partial/unsafe?block=%3Cevil%3E'
      assert_response_has_tag 'h1', content: 'User name is John'
      assert_response_has_tag 'evil'
    end
    it 'should render unsafe partial object without escaping it' do
      get '/partial/unsafe_one?block=%3Cevil%3E'
      assert_response_has_tag 'h1', content: 'User name is Mary'
      assert_response_has_tag 'evil'
    end
    it 'should render unsafe partial collection without escaping it' do
      get '/partial/unsafe_many?block=%3Cevil%3E'
      assert_response_has_tag 'h1', content: 'User name is John'
      assert_response_has_tag 'h1', content: 'User name is Mary'
      assert_response_has_tag 'evil'
    end
  end

  describe 'render with block' do
    it 'should render slim with block' do
      get '/render_block_slim'
      assert_response_has_tag 'h1', content: 'prefix'
      assert_response_has_tag 'h3', content: 'postfix'
      assert_response_has_tag '.slim-block'
      assert_response_has_tag 'div', content: 'go block!'
    end
    it 'should render erb with block' do
      get '/render_block_erb'
      assert_response_has_tag 'h1', content: 'prefix'
      assert_response_has_tag 'h3', content: 'postfix'
      assert_response_has_tag '.erb-block'
      assert_response_has_tag 'div', content: 'go block!'
    end
    it 'should render haml with block' do
      get '/render_block_haml'
      assert_response_has_tag 'h1', content: 'prefix'
      assert_response_has_tag 'h3', content: 'postfix'
      assert_response_has_tag '.haml-block'
      assert_response_has_tag 'div', content: 'go block!'
    end
  end

  describe 'partial with block' do
    it 'should show partial slim with block' do
      get '/partial_block_slim'
      assert_response_has_tag 'h1', content: 'prefix'
      assert_response_has_tag 'h3', content: 'postfix'
      assert_response_has_tag '.slim-block'
      assert_response_has_tag 'div', content: 'go block!'
      assert_response_has_tag 'div.deep', content: 'Done'
    end
    it 'should show partial erb with block' do
      get '/partial_block_erb'
      assert_response_has_tag 'h1', content: 'prefix'
      assert_response_has_tag 'h3', content: 'postfix'
      assert_response_has_tag '.erb-block'
      assert_response_has_tag 'div', content: 'go block!'
      assert_response_has_tag 'div.deep', content: 'Done'
    end
    it 'should show partial haml with block' do
      get '/partial_block_haml'
      assert_response_has_tag 'h1', content: 'prefix'
      assert_response_has_tag 'h3', content: 'postfix'
      assert_response_has_tag '.haml-block'
      assert_response_has_tag 'div', content: 'go block!'
      assert_response_has_tag 'div.deep', content: 'Done'
    end
  end

  describe 'for #current_engine method' do
    it 'should detect correctly current engine for a padrino application' do
      get '/current_engine'
      assert_response_has_tag 'p.start',     content: 'haml'
      assert_response_has_tag 'p.haml span', content: 'haml'
      assert_response_has_tag 'p.erb span',  content: 'erb'
      assert_response_has_tag 'p.slim span', content: 'slim'
      assert_response_has_tag 'p.end',       content: 'haml'
    end

    it 'should detect correctly current engine for explicit engine on partials' do
      get '/explicit_engine'
      assert_response_has_tag 'p.start',     content: 'haml'
      assert_response_has_tag 'p.haml span', content: 'haml'
      assert_response_has_tag 'p.erb span',  content: 'erb'
      assert_response_has_tag 'p.slim span', content: 'slim'
      assert_response_has_tag 'p.end',       content: 'haml'
    end

    it 'should capture slim template once and only once' do
      $number_of_captures = 0
      get '/double_capture_slim'
      assert_equal 1, $number_of_captures
    end

    it 'should capture haml template once and only once' do
      $number_of_captures = 0
      get '/double_capture_haml'
      assert_equal 1, $number_of_captures
    end

    it 'should capture erb template once and only once' do
      $number_of_captures = 0
      get '/double_capture_erb'
      assert_equal 1, $number_of_captures
    end

    it 'should fail on wrong erb usage' do
      assert_raises(SyntaxError) do
        get '/wrong_capture_erb'
      end
    end

    it 'should ignore wrong haml usage' do
      get '/wrong_capture_haml'
      assert_response_has_no_tag 'p', content: 'this is wrong'
    end

    it 'should ignore wrong slim usage' do
      get '/wrong_capture_slim'
      assert_response_has_no_tag 'p', content: 'this is wrong'
    end

    it 'should support weird ruby blocks in erb' do
      get '/ruby_block_capture_erb'
      assert_response_has_tag 'b', content: 'c'
    end

    it 'should support weird ruby blocks in haml' do
      get '/ruby_block_capture_haml'
      assert_response_has_tag 'b', content: 'c'
    end

    it 'should support weird ruby blocks in slim' do
      get '/ruby_block_capture_slim'
      assert_response_has_tag 'b', content: 'c'
    end
  end

  describe 'standalone partial rendering' do
    it 'should properly render without Sinatra::Base or Padrino::Application' do
      class Standalone
        include Padrino::Helpers::RenderHelpers
      end
      locals = { user: OpenStruct.new(name: 'Joe') }
      result = Standalone.new.partial(File.join(__dir__, 'fixtures/render_app/views/template/user'), engine: :haml, locals: locals)
      assert_equal '<h1>User name is Joe</h1>', result.chomp
    end

    it 'should render each item with the same options in a Sinatra app that includes the helpers' do
      Dir.mktmpdir do |dir|
        File.write("#{dir}/_item.erb", '<%= item %>,')
        app = Class.new(Sinatra::Base) do
          set :host_authorization, {}
          helpers Padrino::Helpers
          get('/') { partial 'item', engine: :erb, collection: %w[one two], views: dir }
        end
        response = Rack::MockRequest.new(app).get('/')
        assert_equal 200, response.status, response.errors
        assert_equal 'one,two,', response.body
      end
    end

    it 'should leave the options it is given as they are without Sinatra' do
      view = Class.new { include Padrino::Helpers::RenderHelpers }.new
      template = File.join(__dir__, 'fixtures/render_app/views/template/_user.haml')
      assert_includes view.render(:haml, template, { layout: false }.freeze, user: OpenStruct.new(name: 'Joe'), extra: ''), 'User name is Joe'
    end

    it 'should leave the locals it is given as they are' do
      view = Class.new { include Padrino::Helpers::RenderHelpers }.new
      locals = { extra: 'bar' }.freeze
      template = File.join(__dir__, 'fixtures/render_app/views/template/user')
      users = %w[Joe Jane].map { |name| OpenStruct.new(name: name) }
      assert_includes view.partial(template, engine: :haml, object: users.first, locals: locals), 'User name is Joe'
      assert_includes view.partial(template, engine: :haml, collection: users, locals: locals), 'User name is Jane'
    end

    it 'should pass class context to renderer' do
      class Standalone1
        include Padrino::Helpers::RenderHelpers
        def user
          OpenStruct.new(name: 'Jane')
        end
      end

      result = Standalone1.new.partial(File.join(__dir__, 'fixtures/render_app/views/template/user.haml'))
      assert_equal '<h1>User name is Jane</h1>', result.chomp
    end

    it 'should fail on missing template' do
      class Standalone2
        include Padrino::Helpers::RenderHelpers
      end
      assert_raises RuntimeError do
        Standalone2.new.partial('none')
      end
    end

    it 'should render a collection through a render reached by method_missing' do
      scope = Object.new.extend(Padrino::Helpers::RenderHelpers)
      def scope.method_missing(name, *args) # rubocop:disable Style/MissingRespondToMissing
        name == :render ? "#{args[1]}," : super
      end
      assert_equal '_item,_item,', scope.partial('item', collection: [1, 2])
    end

    it 'should not override existing render methods' do
      class Standalone3
        def render(*)
          'existing'
        end
        include Padrino::Helpers::RenderHelpers
      end
      assert_equal 'existing', Standalone3.new.partial('none')
    end

    it 'should not add "./" to partial template name' do
      class Standalone4
        def render(_, file, *)
          file.to_s
        end
        include Padrino::Helpers::RenderHelpers
      end
      assert_equal '_none', Standalone4.new.partial('none')
    end
  end

  describe 'for #partial looking up its template' do
    attr_reader :app

    def teardown
      remove_views
    end

    it 'should look the template up once for a collection' do
      create_template('_item', '<%= item_counter %>:<%= item %>,')
      lookups = []
      mock_app do
        define_method(:resolve_template) do |path, *args|
          lookups << path.to_s
          super(path, *args)
        end
        get('/') { partial 'item', collection: %w[a b c] }
      end
      get '/'
      assert_equal '1:a,2:b,3:c,', body
      assert_equal ['_item'], lookups
    end

    it 'should render a collection with an explicit engine when two engines have the template' do
      create_template('_twin', 'erb<%= twin %>;')
      create_template('_twin', "haml\#{twin}\n", format: :haml)
      mock_app do
        get('/') { partial 'twin', collection: [1, 2], engine: :haml }
      end
      get '/'
      assert_equal "haml1\nhaml2\n", body
    end

    it 'should render a collection in an app with a helper named method' do
      create_template('_item', '<%= item %>,')
      mock_app do
        helpers do
          def method
            request.request_method
          end
        end
        get('/') { partial('item', collection: [1, 2]) + method }
      end
      get '/'
      assert_equal '1,2,GET', body
    end

    it 'should not look the template up for an empty collection' do
      mock_app do
        get('/') { "[#{partial 'missing', collection: []}]" }
      end
      get '/'
      assert_equal '[]', body
    end

    it 'should pass nil and false collection items to their own rows instead of repeating the previous item' do
      create_template('_row', '<%= row.inspect %>,')
      mock_app do
        get('/mixed') { partial 'row', collection: [1, 'b', nil, false] }
        get('/leading') { partial 'row', collection: [nil, false, 1] }
        get('/same_local') { partial 'row', collection: [nil, 1], locals: { row: 'from-locals' } }
      end
      get '/mixed'
      assert_equal '1,&quot;b&quot;,nil,false,', body
      get '/leading'
      assert_equal 'nil,false,1,', body
      get '/same_local'
      assert_equal 'nil,1,', body
    end

    it 'should keep locals precedence and defined? behaviour when called without collection or object' do
      create_template('_row', '<%= defined?(row) ? row.inspect : "undef" %>')
      mock_app do
        get('/with_local') { partial 'row', locals: { row: 'from-locals' } }
        get('/without_local') { partial 'row' }
      end
      get '/with_local'
      assert_equal '&quot;from-locals&quot;', body
      get '/without_local'
      assert_equal 'undef', body
    end
  end

  describe 'partial in an application with layout' do
    it 'should not render with default layout' do
      get '/'
      assert_response_has_tag 'body', count: 1
    end
  end
end
