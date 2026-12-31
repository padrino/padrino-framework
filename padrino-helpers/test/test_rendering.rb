require_relative 'helper'
require 'slim'
require 'liquid'
require 'open3'
require 'sinatra/indifferent_hash'

describe 'Rendering' do
  def setup
    Padrino::Rendering::DEFAULT_RENDERING_OPTIONS[:strict_format] = false
    I18n.enforce_available_locales = true
  end

  def teardown
    I18n.locale = :en
    remove_views
  end

  describe 'for application layout functionality' do
    it 'should get no layout' do
      mock_app do
        get('/') { 'no layout' }
      end

      get '/'
      assert_equal 'no layout', body
    end

    it 'should be compatible with sinatra layout' do
      mock_app do
        layout do
          'this is a <%= yield %>'
        end

        get('/') { render :erb, 'sinatra layout', layout: true }
      end

      get '/'
      assert_equal 'this is a sinatra layout', body
    end

    it 'should use rails way layout' do
      with_layout :application, 'this is a <%= yield %>' do
        mock_app do
          get('/') { render :erb, 'rails way layout' }
        end

        get '/'
        assert_equal 'this is a rails way layout', body
      end
    end

    it 'should use rails way for a custom layout' do
      with_layout 'layouts/custom', 'this is a <%= yield %>' do
        mock_app do
          layout :custom
          get('/') { render :erb, 'rails way custom layout' }
        end

        get '/'
        assert_equal 'this is a rails way custom layout', body
      end
    end

    it 'should not use layout' do
      with_layout :application, 'this is an <%= yield %>' do
        with_view :index, 'index' do
          mock_app do
            get('/with/layout') { render :index }
            get('/without/layout') { render :index, layout: false }
          end
          get '/with/layout'
          assert_equal 'this is an index', body
          get '/without/layout'
          assert_equal 'index', body
        end
      end
    end

    it 'should not use layout with js format' do
      create_layout :application, 'this is an <%= yield %>'
      create_view :foo, 'erb file'
      create_view :foo, 'js file', format: :js
      mock_app do
        get('/layout_test', provides: %i[html js]) { render :foo }
      end
      get '/layout_test'
      assert_equal 'this is an erb file', body
      get '/layout_test.js'
      assert_equal 'js file', body
    end

    it 'should set and restore layout in controllers' do
      create_layout :boo, 'boo is a <%= yield %>'
      create_layout :moo, 'moo is a <%= yield %>'
      create_view :foo, 'liquid file', format: :liquid
      mock_app do
        layout :boo
        controller :moo do
          layout :moo
          get('/liquid') { render :foo }
        end
        controller :boo do
          get('/liquid') { render :foo }
        end
      end
      get '/moo/liquid'
      assert_equal 'moo is a liquid file', body
      get '/boo/liquid'
      assert_equal 'boo is a liquid file', body
    end

    it 'should use correct layout for each format' do
      create_layout :application, 'this is an <%= yield %>'
      create_layout :application, 'document start <%= yield %> end', format: :xml
      create_view :foo, 'erb file'
      create_view :foo, 'xml file', format: :xml
      mock_app do
        get('/layout_test', provides: %i[html xml]) { render :foo }
      end
      get '/layout_test'
      assert_equal 'this is an erb file', body
      get '/layout_test.xml'
      assert_equal 'document start xml file end', body
    end

    it 'should by default use html file when no other is given' do
      create_layout :baz, 'html file', format: :html

      mock_app do
        get('/content_type_test', provides: %i[html xml]) { render :baz }
      end

      get '/content_type_test'
      assert_equal 'html file', body
      get '/content_type_test.html'
      assert_equal 'html file', body
      get '/content_type_test.xml'
      assert_equal 'html file', body
    end

    it 'should find proper templates when content_type is set by string' do
      create_layout :error, 'layout<%= yield %>'
      create_view :e404, '404 file'

      mock_app do
        not_found do
          content_type 'text/html'
          render 'e404', layout: :error
        end
      end
      get '/missing'
      assert_equal 'layout404 file', body
    end

    it 'should work with set content type not contained in rack-types' do
      create_view 'index.md.erb', 'Hello'
      mock_app do
        get('/') do
          content_type 'text/x-markdown; charset=UTF-8'
          render 'index.erb', { layout: nil }
        end
      end
      get '/'
      assert_equal 'Hello', body
    end

    it 'should not use html file when DEFAULT_RENDERING_OPTIONS[:strict_format] == true' do
      create_layout :foo, 'html file', format: :html

      mock_app do
        get('/default_rendering_test', provides: %i[html xml]) { render :foo }
      end

      @save = Padrino::Rendering::DEFAULT_RENDERING_OPTIONS
      Padrino::Rendering::DEFAULT_RENDERING_OPTIONS[:strict_format] = true

      get '/default_rendering_test'
      assert_equal 'html file', body
      assert_raises Padrino::Rendering::TemplateNotFound do
        get '/default_rendering_test.xml'
      end

      Padrino::Rendering::DEFAULT_RENDERING_OPTIONS.merge!(@save)
    end

    it 'should use correct layout with each controller' do
      create_layout :foo, 'foo layout at <%= yield %>'
      create_layout :bar, 'bar layout at <%= yield %>'
      create_layout :baz, 'baz layout at <%= yield %>'
      create_layout :application, 'default layout at <%= yield %>'
      mock_app do
        get('/') { render :erb, 'application' }
        controller :foo do
          layout :foo
          get('/') { render :erb, 'foo' }
        end
        controller :bar do
          layout :bar
          get('/') { render :erb, 'bar' }
        end
        controller :baz do
          layout :baz
          get('/') { render :erb, 'baz', layout: true }
        end
        controller :none do
          get('/') { render :erb, 'none' }
          get('/with_foo_layout') { render :erb, 'none with layout', layout: :foo }
        end
      end
      get '/foo'
      assert_equal 'foo layout at foo', body
      get '/bar'
      assert_equal 'bar layout at bar', body
      get '/baz'
      assert_equal 'baz layout at baz', body
      get '/none'
      assert_equal 'default layout at none', body
      get '/none/with_foo_layout'
      assert_equal 'foo layout at none with layout', body
      get '/'
      assert_equal 'default layout at application', body
    end

    it 'should use a class-level layout given as an absolute path' do
      absolute_layout = File.expand_path('fixtures/layouts/layout', __dir__)
      create_view :foo, 'erb file'
      create_view :foo, 'js file', format: :js
      mock_app do
        layout absolute_layout
        get('/layout_test', provides: %i[html js]) { render :foo }
      end
      get '/layout_test'
      assert_equal 'erb file absolute layout', body
      get '/layout_test.js'
      assert_equal 'js file', body
    end

    it 'should use a class-level absolute layout with cached templates' do
      absolute_layout = File.expand_path('fixtures/layouts/layout', __dir__)
      create_layout :"layouts/layout", 'relative layout <%= yield %>'
      create_view :foo, 'erb file'
      mock_app do
        disable :reload_templates
        layout absolute_layout
        get('/absolute') { render :foo }
        get('/relative') { render :foo, layout: :layout }
      end
      2.times do
        get '/absolute'
        assert_equal 'erb file absolute layout', body
        get '/relative'
        assert_equal 'relative layout erb file', body
      end
    end
  end

  it 'should solve layout in layouts paths' do
    create_layout :foo, 'foo layout <%= yield %>'
    create_layout :"layouts/bar", 'bar layout <%= yield %>'
    mock_app do
      get('/') { render :erb, 'none' }
      get('/foo') { render :erb, 'foo', layout: :foo }
      get('/bar') { render :erb, 'bar', layout: :bar }
    end
    get '/'
    assert_equal 'none', body
    get '/foo'
    assert_equal 'foo layout foo', body
    get '/bar'
    assert_equal 'bar layout bar', body
  end

  it 'should allow to render template with layout option that using other template engine.' do
    create_layout :"layouts/foo", 'application layout for <%= yield %>', format: :erb
    create_view :slim, '| slim', format: :slim
    create_view :haml, 'haml', format: :haml
    create_view :erb, 'erb', format: :erb
    mock_app do
      get('/slim') { render('slim.slim', layout: 'foo.erb') }
      get('/haml') { render('haml.haml', layout: 'foo.erb') }
      get('/erb') { render('erb.erb', layout: 'foo.erb') }
    end
    get '/slim'
    assert_equal 'application layout for slim', body.chomp
    get '/haml'
    assert_equal 'application layout for haml', body.chomp
    get '/erb'
    assert_equal 'application layout for erb', body.chomp
  end

  it 'should allow to use extension with layout method.' do
    create_layout :"layouts/bar", 'application layout for <%= yield %>', format: :erb
    create_view :slim, '| slim', format: :slim
    create_view :haml, 'haml', format: :haml
    create_view :erb, 'erb', format: :erb
    mock_app do
      layout 'bar.erb'
      get('/slim') { render('slim.slim') }
      get('/haml') { render('haml.haml') }
      get('/erb') { render('erb.erb') }
    end
    get '/slim'
    assert_equal 'application layout for slim', body.chomp
    get '/haml'
    assert_equal 'application layout for haml', body.chomp
    get '/erb'
    assert_equal 'application layout for erb', body.chomp
  end

  it 'should find a layout by symbol' do
    create_layout :"layouts/bar", 'application layout for <%= yield %>', format: :erb
    create_view :slim, '| slim', format: :slim
    create_view :haml, 'haml', format: :haml
    create_view :erb, 'erb', format: :erb
    mock_app do
      layout :bar
      get('/slim') { render('slim.slim') }
      get('/haml') { render('haml.haml') }
      get('/erb') { render('erb.erb') }
    end
    get '/slim'
    assert_equal 'application layout for slim', body.chomp
    get '/haml'
    assert_equal 'application layout for haml', body.chomp
    get '/erb'
    assert_equal 'application layout for erb', body.chomp
  end

  it 'should not apply default layout to unsupported layout engines' do
    create_layout :application, 'erb template <%= yield %>', format: :erb
    create_view 'foo', 'xml.instruct!', format: :builder
    mock_app do
      get('/layout_test.xml') { render :foo }
    end
    get '/layout_test.xml'
    refute_match(/erb template/, body)
    assert_match '<?xml', body
  end

  describe 'for application render functionality' do
    it 'should work properly with logging and missing layout' do
      create_view :index, '<%= foo %>'
      mock_app do
        enable :logging
        get('/') { render 'index', { layout: nil }, { foo: 'bar' } }
      end
      get '/'
      assert_equal 'bar', body
    end

    it 'should render with logging and a logger without Padrino::Logger::Extensions' do
      create_template :index, 'plain logger'
      log = StringIO.new
      save_logger = Padrino.logger
      Padrino.logger = Logger.new(log)
      mock_app do
        enable :logging
        get('/') { render(:index, layout: false) }
      end
      get '/'
      assert_equal 200, status
      assert_equal 'plain logger', body
      assert_match(/TEMPLATE \(\d+\.\d+s\) .*index/, log.string)
    ensure
      Padrino.logger = save_logger
      remove_views
    end

    it 'should work properly with logging and layout' do
      create_layout :application, 'layout <%= yield %>'
      create_view :index, '<%= foo %>'
      mock_app do
        enable :logging
        get('/') { render 'index', { layout: true }, { foo: 'bar' } }
      end
      get '/'
      assert_equal 'layout bar', body
    end

    it 'should be compatible with sinatra render' do
      mock_app do
        get('/') { render :erb, '<%= 1+2 %>' }
      end
      get '/'
      assert_equal '3', body
    end

    it 'should support passing locals into render' do
      create_layout :application, 'layout <%= yield %>'
      create_view :index, '<%= foo %>'
      mock_app do
        get('/') { render 'index', { layout: true }, { foo: 'bar' } }
      end
      get '/'
      assert_equal 'layout bar', body
    end

    it 'should support passing locals into sinatra render' do
      create_layout :application, 'layout <%= yield %>'
      create_view :index, '<%= foo %>'
      mock_app do
        get('/') { render :erb, :index, { layout: true }, { foo: 'bar' } }
      end
      get '/'
      assert_equal 'layout bar', body
    end

    it 'should support passing locals into special nil engine render' do
      create_layout :application, 'layout <%= yield %>'
      create_view :index, '<%= foo %>'
      mock_app do
        get('/') { render nil, :index, { layout: true }, { foo: 'bar' } }
      end
      get '/'
      assert_equal 'layout bar', body
    end

    it 'should be compatible with sinatra views' do
      with_view :index, '<%= 1+2 %>' do
        mock_app do
          get('/foo') { render :erb, :index }
          get('/bar') { erb :index }
          get('/dir') { '3' }
          get('/inj') { erb '<%= 2+1 %>' }
          get('/rnj') { render :erb, '<%= 2+1 %>' }
        end
        get '/foo'
        assert_equal '3', body
        get '/bar'
        assert_equal '3', body
        get '/dir'
        assert_equal '3', body
        get '/inj'
        assert_equal '3', body
        get '/rnj'
        assert_equal '3', body
      end
    end

    it 'should resolve template engine' do
      with_view :index, '<%= 1+2 %>' do
        mock_app do
          get('/foo') { render :index }
          get('/bar') { render '/index' }
        end
        get '/foo'
        assert_equal '3', body
        get '/bar'
        assert_equal '3', body
      end
    end

    it 'should resolve template content type' do
      create_view :foo, 'Im Js', format: :js
      create_view :foo, 'Im Erb'
      mock_app do
        get('/foo', provides: :js) { render :foo }
        get('/bar.js') { render :foo }
      end
      get '/foo.js'
      assert_equal 'Im Js', body
      # TODO: implement this!
      # get "/bar.js"
      # assert_equal "Im Js", body
    end

    it 'should resolve with explicit template format' do
      create_view :foo, 'Im Js', format: :js
      create_view :foo, 'Im Haml', format: :haml
      create_view :foo, 'Im Xml', format: :xml
      mock_app do
        get('/foo_normal', provides: :js) { render 'foo' }
        get('/foo_haml', provides: :js) { render 'foo.haml' }
        get('/foo_xml', provides: :js) { render 'foo.xml' }
      end
      get '/foo_normal.js'
      assert_equal 'Im Js', body
      get '/foo_haml.js'
      assert_equal "Im Haml\n", body
      get '/foo_xml.js'
      assert_equal 'Im Xml', body
    end

    it 'should resolve without explict template format' do
      create_view :foo, 'Im Html'
      create_view :foo, 'xml.rss', format: :rss
      mock_app do
        get(:index, map: '/', provides: %i[html rss]) { render 'foo' }
      end
      get '/', {}, { 'HTTP_ACCEPT' => 'text/html;q=0.9' }
      assert_equal 'Im Html', body
      get '.rss'
      assert_equal "<rss/>\n", body
    end

    it 'should ignore files ending in tilde and not render them' do
      create_view :foo, 'Im Wrong', format: 'haml~'
      create_view :foo, 'Im Haml',  format: :haml
      create_view :bar, 'Im Haml backup', format: 'haml~'
      mock_app do
        get('/foo') { render 'foo' }
        get('/bar') { render 'bar' }
      end
      get '/foo'
      assert_equal "Im Haml\n", body
      assert_raises(Padrino::Rendering::TemplateNotFound) { get '/bar' }
    end

    it 'should resolve template locale' do
      create_view :foo, 'Im English', locale: :en
      create_view :foo, 'Im Italian', locale: :it
      mock_app do
        get('/foo') { render :foo }
      end
      I18n.locale = :en
      get '/foo'
      assert_equal 'Im English', body
      I18n.locale = :it
      get '/foo'
      assert_equal 'Im Italian', body
    end

    it 'should resolve template content_type and locale' do
      create_view :foo, 'Im Erb'
      create_view :foo, 'Im English Erb',              locale: :en
      create_view :foo, 'Im Italian Erb',              locale: :it
      create_view :foo, 'Im Js',          format: :js
      create_view :foo, 'Im English Js',  format: :js, locale: :en
      create_view :foo, 'Im Italian Js',  format: :js, locale: :it

      mock_app do
        get('/foo', provides: %i[html js]) { render :foo }
      end

      I18n.enforce_available_locales = false
      I18n.locale = :none
      get '/foo.js'
      assert_equal 'Im Js', body
      get '/foo'
      assert_equal 'Im Erb', body
      I18n.enforce_available_locales = true

      I18n.locale = :en
      get '/foo'
      assert_equal 'Im English Erb', body
      I18n.locale = :it
      get '/foo'
      assert_equal 'Im Italian Erb', body
      I18n.locale = :en
      get '/foo.js'
      assert_equal 'Im English Js', body
      I18n.locale = :it
      get '/foo.js'
      assert_equal 'Im Italian Js', body
      I18n.locale = :en
      get '/foo.pk'
      assert_equal 404, status
    end

    it 'should resolve layouts from specific application' do
      require File.expand_path("#{__dir__}/fixtures/apps/render")
      @app = RenderDemo2
      get '/blog/override'
      assert_equal 'otay', body
    end

    it 'should resolve templates and layouts located in absolute paths' do
      mock_app do
        get('/foo') { render 'apps/views/blog/post', layout: 'layout', views: "#{__dir__}/fixtures" }
      end
      get '/foo'
      assert_match(/okay absolute layout/, body)
    end

    it 'should leave the options it is given as they are' do
      options = { layout_options: { locals: {} }.freeze }.freeze
      Dir.mktmpdir do |dir|
        %w[first second].each do |folder|
          FileUtils.mkdir_p("#{dir}/#{folder}")
          File.write("#{dir}/#{folder}/layout.erb", "#{folder} <%= yield %>")
        end
        mock_app do
          get('/layout/:folder') { render 'apps/views/blog/post', { layout: "#{dir}/#{params[:folder]}/layout", views: "#{__dir__}/fixtures" }.merge(options) }
          get('/inline') { render :str, 'inline', options }
        end
        assert_equal(['first okay', 'second okay', 'inline'], %w[/layout/first /layout/second /inline].map { |path| get(path) && body.strip })
      end
    end

    it 'should resolve template content_type and locale with layout' do
      create_layout :foo, 'Hello <%= yield %> in a Js layout',     format: :js
      create_layout :foo, 'Hello <%= yield %> in a Js-En layout',  format: :js, locale: :en
      create_layout :foo, 'Hello <%= yield %> in a Js-It layout',  format: :js, locale: :it
      create_layout :foo, 'Hello <%= yield %> in a Erb-En layout', locale: :en
      create_layout :foo, 'Hello <%= yield %> in a Erb-It layout', locale: :it
      create_layout :foo, 'Hello <%= yield %> in a Erb layout'

      create_view   :bar, 'Im Erb'
      create_view   :bar, 'Im English Erb',              locale: :en
      create_view   :bar, 'Im Italian Erb',              locale: :it
      create_view   :bar, 'Im Js',          format: :js
      create_view   :bar, 'Im English Js',  format: :js, locale: :en
      create_view   :bar, 'Im Italian Js',  format: :js, locale: :it
      create_view   :bar, 'Im a json',      format: :json

      mock_app do
        layout :foo
        get('/bar', provides: %i[html js json]) { render :bar }
      end

      I18n.enforce_available_locales = false
      I18n.locale = :none
      get '/bar.js'
      assert_equal 'Hello Im Js in a Js layout', body
      get '/bar'
      assert_equal 'Hello Im Erb in a Erb layout', body
      I18n.enforce_available_locales = true

      I18n.locale = :en
      get '/bar'
      assert_equal 'Hello Im English Erb in a Erb-En layout', body
      I18n.locale = :it
      get '/bar'
      assert_equal 'Hello Im Italian Erb in a Erb-It layout', body
      I18n.locale = :en
      get '/bar.js'
      assert_equal 'Hello Im English Js in a Js-En layout', body
      I18n.locale = :it
      get '/bar.js'
      assert_equal 'Hello Im Italian Js in a Js-It layout', body
      I18n.locale = :en
      get '/bar.json'
      assert_equal 'Im a json', body
      get '/bar.pk'
      assert_equal 404, status
    end

    it 'should resolve template location relative to controller name' do
      require File.expand_path("#{__dir__}/fixtures/apps/render")
      @app = RenderDemo2
      get '/blog'
      assert_equal 'okay', body
    end

    it 'should resolve nested template location relative to controller name' do
      require File.expand_path("#{__dir__}/fixtures/apps/render")
      @app = RenderDemo2
      get '/article/comment'
      assert_equal 'okay comment', body
    end

    it 'should renders erb with blocks' do
      mock_app do
        helpers do
          def container
            @_out_buf << 'THIS.'
            yield
            @_out_buf << 'SPARTA!'
          end

          def is; 'IS.'; end
        end

        get '/' do
          render :erb, '<% container do %> <%= is %> <% end %>'
        end
      end

      get '/'
      assert ok?
      assert_equal 'THIS. IS. SPARTA!', body
    end

    it 'should render erb to a SafeBuffer' do
      mock_app do
        layout do
          'this is a <%= yield %>'
        end
        get '/' do
          render :erb, '<p><%= %q{<script lang="ronin">alert("https://github.com/ronin-ruby/ronin")</script>} %></p>', layout: false
        end
        get '/with_layout' do
          render :erb, '<span>span</span>', layout: true
        end
      end
      get '/'
      assert ok?
      assert_equal '<p>&lt;script lang=&quot;ronin&quot;&gt;alert(&quot;https://github.com/ronin-ruby/ronin&quot;)&lt;/script&gt;</p>', body

      get '/with_layout'
      assert ok?
      assert_equal 'this is a <span>span</span>', body
    end

    it 'should render unescaped html on == token (Erubi)' do
      skip if ENV['ERB_ENGINE'] == 'stdlib'
      mock_app do
        layout do
          '<%= yield %>'
        end

        get '/' do
          render :erb, '<%== "<script></script>" %>'
        end
      end

      get '/'
      assert ok?
      assert_equal '<script></script>', body
    end

    it 'should render values that are not strings on == token (Erubi)' do
      skip if ENV['ERB_ENGINE'] == 'stdlib'
      mock_app do
        get('/nil') { render :erb, '[<%== nil %>]' }
        get('/number') { render :erb, '[<%== 5 %>]' }
        get('/symbol') { render :erb, '[<%== :"<b>" if true %>]' }
      end

      assert_equal '[]', get('/nil').body
      assert_equal '[5]', get('/number').body
      assert_equal '[<b>]', get('/symbol').body
    end

    { 'a proc' => [proc { { locals: { who: 'me' } } }, 'after'],
      'a configuration file' => [Sinatra::IndifferentHash['locals' => { 'who' => 'me' }], 'before', 'after'] }.each do |source, (options, *orders)|
      orders.each do |order|
        it "should escape in erb views and layouts when #{source} sets the options for erb #{order} Padrino::Helpers is registered" do
          create_layout :around, "<% content_tag(:i) do %><%= '<b>' %><%= who %><%= yield %><% end %>"
          app = Sinatra.new(Padrino::Application) do
            set :erb, options if order == 'before'
            register Padrino::Helpers
            set :erb, options if order == 'after'
            set :views, "#{__dir__}/views"
            get('/') { render :erb, "<%= '<b>' %><%= who %>", layout: :around }
            get('/string') { render 'erb', "<%= '<b>' %><%= who %>", layout: false }
          end

          [app, Class.new(app)].each do |rack_app|
            assert_equal '<i>&lt;b&gt;me&lt;b&gt;me</i>', Rack::MockRequest.new(rack_app).get('/').body
            assert_equal '&lt;b&gt;me', Rack::MockRequest.new(rack_app).get('/string').body
          end
        end
      end
    end

    it 'should find the layout in the folder that a configuration file sets in the options for erb' do
      create_layout :around, 'views <%= yield %>', format: :erb
      Dir.mktmpdir do |folder|
        File.write("#{folder}/around.erb", 'other <%= yield %>')
        app = Sinatra.new(Padrino::Application) do
          register Padrino::Helpers
          set :erb, Sinatra::IndifferentHash['layout_options' => { 'views' => folder }]
          set :views, "#{__dir__}/views"
          get('/') { render :erb, "<%= '<b>' %>", layout: :around }
        end

        assert_equal 'other &lt;b&gt;', Rack::MockRequest.new(app).get('/').body
      end
    end

    it 'should leave the options for erb of an app that only includes the module as they are' do
      app = Sinatra.new do
        helpers Padrino::Rendering, Padrino::Helpers
        set :erb, trim: '-'
        get('/') { render :erb, "<%= '<b>' %>", layout: false }
      end

      assert_equal '<b>', Rack::MockRequest.new(app).get('/').body
    end

    it "should prefer the app's options for erb to Padrino's when they come from a proc (Erubi)" do
      skip if ENV['ERB_ENGINE'] == 'stdlib'
      loud = Class.new(Padrino::Rendering::SafeErubi) do
        def add_text(text)
          super(text.upcase)
        end
      end
      app = Sinatra.new(Padrino::Application) do
        register Padrino::Helpers
        set :erb, proc { { engine_class: loud } }
        get('/') { render :erb, 'text' }
      end

      assert_equal 'TEXT', Rack::MockRequest.new(app).get('/').body
    end

    describe 'with an ERB engine that is not built on SafeErubi (Erubi)' do
      before do
        skip if ENV['ERB_ENGINE'] == 'stdlib'
        @engine = engine = Class.new(::Erubi::Engine) do
          def add_text(text)
            @src << " @_out_buf.safe_concat '#{text.upcase}';"
          end
        end
        @app = Sinatra.new(Padrino::Application) do
          register Padrino::Helpers
          get('/') { render :erb, '<i><%= "<b>" %></i>' }
          get('/given') { render :erb, '<i><%= "<b>" %></i>', engine_class: engine }
          get('/plain') { render :erb, '<i><%= "<b>" %></i>', engine_class: ::Erubi::Engine, bufval: "''.dup", bufvar: '@own' }
        end
      end

      def body_of(app, path = '/')
        Rack::MockRequest.new(app).get(path).body
      end

      it "should render with it and with Padrino's buffer when it is set later, or given to render" do
        engine = @engine
        assert_equal '<I>&lt;b&gt;</I>', body_of(Class.new(@app) { set :erb, engine_class: engine })
        assert_equal '<I>&lt;b&gt;</I>', body_of(@app, '/given')
      end

      it 'should render with it and with its own buffer when that is set later, or given to render' do
        plain = { engine_class: ::Erubi::Engine, bufval: "''.dup", bufvar: '@own' }
        assert_equal '<i><b></i>', body_of(Class.new(@app) { set :erb, plain })
        assert_equal '<i><b></i>', body_of(Class.new(@app) { set(:erb) { plain } })
        assert_equal '<i><b></i>', body_of(Class.new(@app) { set(:erb) { { engine_class: ::Erubi::Engine } } })
        assert_equal '<i><b></i>', body_of(@app, '/plain')
        assert_equal '<i><b></i>', body_of(Class.new(@app) { set(:erb) { { trim: true } } }, '/plain')
      end

      it "should escape with Padrino's engine when it was set ahead of the helpers or with a string key" do
        engine = @engine
        [{ engine_class: engine }, { engine_class: ::Erubi::Engine, bufvar: '@_out_buf' }, proc { { engine_class: engine } }].each do |options|
          app = Sinatra.new(Padrino::Application) do
            set :erb, options
            register Padrino::Helpers
            get('/') { render :erb, '<i><%= "<b>" %></i>' }
          end
          assert_equal '<i>&lt;b&gt;</i>', body_of(app)
        end
        twice = Class.new(@app) do
          set :erb, engine_class: engine
          register Padrino::Helpers
        end
        assert_equal '<i>&lt;b&gt;</i>', body_of(twice)
        assert_equal '<i>&lt;b&gt;</i>', body_of(Class.new(@app) { set :erb, Sinatra::IndifferentHash['engine_class' => engine] })
        assert_equal '<i>&lt;b&gt;</i>', body_of(Class.new(@app) { set(:erb) { { 'engine_class' => 'Erubi::Engine' } } })
      end
    end

    it 'should only take options with symbols for keys in a call of render' do
      queries = ['', '?trim=1', '?locals=1', '?views=1', '?engine_class', '?engine_class=1', '?bufval=1', '?src=1']
      own_engine = { 'engine_class' => ::Erubi::Engine } if defined?(::Erubi::Engine)
      [{ 'trim' => false }, own_engine].compact.each do |options|
        indifferent = Sinatra::IndifferentHash[options]
        [[options], [indifferent], [proc { indifferent }], [indifferent, { trim: false }]].each do |ahead, behind|
          app = Sinatra.new(Padrino::Application) do
            set :erb, ahead if behind
            register Padrino::Helpers
            set :erb, behind || ahead
            get('/') { render :erb, "<% if true %>\n<%= '<b>' %><% end %>", params }
          end
          bodies = queries.map { |query| Rack::MockRequest.new(app).get("/#{query}").body }
          assert_equal [bodies.first], bodies.uniq
          assert_includes bodies.first, 'b'
        end
      end
    end

    it "should prefer the options of render to the app's with string keys" do
      app = Sinatra.new(Padrino::Application) do
        set :erb, locals: { who: 'app' }
        register Padrino::Helpers
        set :erb, 'locals' => { who: 'file' }
        get('/') { render :erb, '<%= who %>', locals: { who: 'call' } }
      end
      assert_equal 'call', Rack::MockRequest.new(app).get('/').body
    end

    it 'should have the block helpers write to the page when the options for erb name another variable' do
      app = Sinatra.new(Padrino::Application) do
        register Padrino::Helpers
        set(:erb) { { bufvar: '@other', outvar: '@other' } }
        get('/') { render :erb, '<% content_tag(:p) do %><%= "<b>" %><% end %>' }
      end
      assert_equal '<p>&lt;b&gt;</p>', Rack::MockRequest.new(app).get('/').body
    end

    it "should prefer the options for erb of render to the app's" do
      mock_app do
        set(:erb) { { locals: { who: 'app' }, trim: false } }
        get('/') { render :erb, "<% if true %>\n<%= who %><% end %>", trim: true, locals: { who: 'call' } }
        get('/app') { render :erb, "<% if true %>\n<%= who %><% end %>" }
      end
      assert_equal 'call', get('/').body
      assert_equal "\napp", get('/app').body
    end

    { 'another buffer' => { bufval: "''.dup", bufvar: '@other' }, 'no safe buffer' => { safe_buffer: false }, 'no engine class' => { engine_class: nil } }.each do |name, options|
      it "should escape when the options for erb ask for #{name}" do
        app = Sinatra.new(Padrino::Application) do
          register Padrino::Helpers
          get('/') { render :erb, '<h1><%= "<b>" %></h1>' }
          get('/given') { render :erb, '<h1><%= "<b>" %></h1>', options }
        end
        by_hash = Class.new(app) { set :erb, options }
        by_proc = Class.new(app) { set(:erb) { options } }
        [[app, '/given'], [by_hash, '/'], [by_proc, '/']].each do |rack_app, path|
          assert_equal '<h1>&lt;b&gt;</h1>', Rack::MockRequest.new(rack_app).get(path).body
        end
      end
    end

    %i[escape escape_html].each do |option|
      it "should escape on = token and not on == token with the #{option} option (Erubi)" do
        skip if ENV['ERB_ENGINE'] == 'stdlib'
        mock_app do
          set :erb, option => true
          get('/') { render :erb, '<%= "<b>" %><%== "<i>" %>' }
        end

        assert_equal '&lt;b&gt;<i>', get('/').body
      end

      it "should escape on = token and not on == token with the #{option} option of render (Erubi)" do
        skip if ENV['ERB_ENGINE'] == 'stdlib'
        mock_app do
          get('/') { render :erb, '<%= "<b>" %><%== "<i>" %>', option => true }
        end

        assert_equal '&lt;b&gt;<i>', get('/').body
      end
    end

    it 'should render haml to a SafeBuffer' do
      mock_app do
        layout do
          '%p= yield'
        end
        get '/' do
          render :haml, '%p= %s{<script lang="ronin">alert("https://github.com/ronin-ruby/ronin")</script>}', layout: false
        end
        get '/with_layout' do
          render :haml, "%div\n  foo", layout: true
        end
      end
      get '/'
      assert ok?
      assert_equal '<p>&lt;script lang=&quot;ronin&quot;&gt;alert(&quot;https://github.com/ronin-ruby/ronin&quot;)&lt;/script&gt;</p>', body.strip

      get 'with_layout'
      assert ok?
      assert_equal '<p><div>foo</div></p>', body.gsub(/\s+/, '')
    end

    it 'should render slim to a SafeBuffer' do
      mock_app do
        layout do
          'p= yield'
        end
        get '/' do
          render :slim, 'p = %q{<script lang="ronin">alert("https://github.com/ronin-ruby/ronin")</script>}', layout: false
        end
        get '/with_layout' do
          render :slim, 'div foo', layout: true
        end
      end
      get '/'
      assert ok?
      assert_equal '<p>&lt;script lang=&quot;ronin&quot;&gt;alert(&quot;https://github.com/ronin-ruby/ronin&quot;)&lt;/script&gt;</p>', body.strip

      get '/with_layout'
      assert ok?
      assert_equal '<p><div>foo</div></p>', body.strip
    end

    it 'should render correct erb when use sinatra as middleware' do
      class Bar < Sinatra::Base
        get '/' do
          render :erb, "<&'>"
        end
      end
      mock_app do
        use Bar
      end
      get '/'
      assert_equal "<&'>", body
    end
  end

  describe 'standalone Sinatra usage of Rendering' do
    before do
      Sinatra::Request.class_eval { alias_method :monkey_controller, :controller; undef :controller }
    end
    after do
      Sinatra::Request.class_eval { alias_method :controller, :monkey_controller; undef :monkey_controller }
    end
    it 'should work with Sinatra::Base' do
      class Application < Sinatra::Base
        register Padrino::Rendering
        get '/' do
          render :post, views: "#{__dir__}/fixtures/apps/views/blog"
        end
      end
      @app = Application.new
      get '/'
      assert_equal 'okay', body
    end
  end

  describe 'locating of template paths' do
    it 'should locate controller templates' do
      mock_app do
        disable :reload_templates
        set :views, "#{__dir__}/fixtures/apps/views"
        controller :test do
          get :index do
            render 'test/post'
          end
        end
      end
      get '/test'
    end

    it 'should properly cache template path' do
      mock_app do
        disable :reload_templates
        set :views, "#{__dir__}/fixtures/apps/views"
        controller :blog do
          get :index do
            render :post
          end
        end
        controller :test do
          get :index do
            render 'post'
          end
        end
      end
      get '/blog'
      get '/test'
      assert_equal 'test', body
    end

    it 'should read and write the cached paths one thread at a time' do
      # Counts the times a thread reads or writes while another is still inside: on JRuby,
      # where threads run at once, that can drop entries or raise.
      overlap_counting_hash = Class.new(Hash) do
        attr_reader :overlaps

        def initialize
          super
          @inside = 0
          @overlaps = 0
          @count_lock = Mutex.new
        end

        def [](key)
          visit { super }
        end

        def []=(key, value)
          visit { super }
        end

        private

        def visit
          @count_lock.synchronize { @overlaps += 1 if (@inside += 1) > 1 }
          sleep 0.005
          yield
        ensure
          @count_lock.synchronize { @inside -= 1 }
        end
      end
      create_layout :application, 'layout <%= yield %>'
      create_view :index, 'page'
      mock_app do
        disable :reload_templates
        get('/') { render :index }
      end
      # Build the app's prototype first, as a server does before taking requests.
      @app.prototype
      caches = %i[@_cached_templates @_cached_layout].map do |name|
        @app.instance_variable_set(name, overlap_counting_hash.new)
      end
      threads = Array.new(4) { Thread.new { Rack::MockRequest.new(@app).get('/').body } }
      assert_equal ['layout page'] * 4, threads.map(&:value)
      assert_equal [0, 0], caches.map(&:overlaps)
      assert(caches.all? { |cache| cache.size.positive? })
    end
  end

  describe 'rendering bug in some' do
    it 'should raise error on registering things to Padrino::Application' do
      assert_raises(RuntimeError) do
        Padrino::Application.register Padrino::Rendering
      end
    end
  end

  describe 'sinatra template helpers' do
    it 'should respect default_content_type option defined by sinatra' do
      mock_app do
        get(:index) { builder 'xml.foo' }
      end
      get '/'
      assert_equal 'application/xml;charset=utf-8', response['Content-Type']
    end
  end

  describe 'when loading padrino-helpers' do
    # Stands in for the erubis gem next to a Tilt that still has its Erubis template (2.4 and older).
    def erubis_stub
      "require 'tilt'\nmodule Erubis; class Eruby; end; end\n" \
        "class Tilt::ErubisTemplate < Tilt::Template; end unless defined?(Tilt::ErubisTemplate)\n"
    end

    def hidden
      "raise LoadError, 'hidden'\n"
    end

    # Loads padrino-helpers in a subprocess with stub libraries on the load path (a stub that
    # raises LoadError hides a gem the bundle has) after running prelude, runs first, renders ERB,
    # runs check and returns the body.
    def render_erb_with(stubs, prelude: '', check: '', first: '', core_first: true, setting: '')
      script = <<~RUBY
        #{prelude}
        #{"require 'padrino-core'" if core_first}
        require 'padrino-helpers'
        require 'padrino-core'
        #{first}
        app = Sinatra.new(Padrino::Application) do
          register Padrino::Helpers
          #{setting}
          get('/') { render :erb, '<%= "<b>" %><% content_tag(:p) do %>ok<% end %>' }
        end
        File.write('body.html', Rack::MockRequest.new(app).get('/').body)
        #{check}
      RUBY
      Dir.mktmpdir do |dir|
        stubs.each { |name, code| File.write(File.join(dir, "#{name}.rb"), code) }
        env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
        _out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-I', dir, '-e', script, chdir: dir)
        assert status.success?, err
        File.read(File.join(dir, 'body.html'))
      end
    end

    it 'should still render erb with Erubi when the erubis gem is loaded' do
      skip 'erubi is not bundled' if ENV['ERB_ENGINE'] == 'stdlib'
      check = <<~'RUBY'
        abort "erb is #{Tilt['erb']}" unless Tilt['erb'] == Padrino::Rendering::ErubiTemplate
      RUBY
      assert_equal '&lt;b&gt;<p>ok</p>', render_erb_with({ 'erubis' => erubis_stub }, prelude: "require 'erubis'", check: check)
    end

    it "should escape erb with Ruby's ERB when the app sets erb options and erubi is missing" do
      check = <<~'RUBY'
        body = ->(rack_app) { Rack::MockRequest.new(rack_app).get('/').body }
        options = { trim: '-', locals: { who: 'me' } }
        { hash: options, proc: proc { options } }.each do |kind, value|
          app = Sinatra.new(Padrino::Application) do
            register Padrino::Helpers
            set :erb, value
            get('/') { render :erb, "<% if true -%>\nx<%= '<b>' %><%= who %>\n<% end -%>" }
          end
          abort "#{kind}: #{body[app]}" unless body[app] == "x&lt;b&gt;me\n"
        end
      RUBY
      ["set :erb, trim: '-'", 'set :erb, layout: false', 'set(:erb) { { layout: false } }'].each do |setting|
        assert_equal '&lt;b&gt;<p>ok</p>', render_erb_with({ 'erubi' => hidden }, setting: setting, check: check)
      end
    end

    it 'should escape in an email of a mailer that renders erb first when erubi is missing' do
      first = <<~'RUBY'
        require 'padrino-mailer'
        mailer = Sinatra.new(Padrino::Application) do
          register Padrino::Mailer
          register Padrino::Helpers
          set :delivery_method, :test
          mailer(:notes) { email(:hello) { to 'you@padrino.com'; from 'app@padrino.com'; render :erb, '<%= "<b>" %>' } }
        end
        mailer.deliver(:notes, :hello)
        body = Mail::TestMailer.deliveries.last.body.to_s
        abort "email: #{body}" unless body == '&lt;b&gt;'
      RUBY
      assert_equal '&lt;b&gt;<p>ok</p>', render_erb_with({ 'erubi' => hidden }, first: first)
    end

    it 'should not warn about trim: false when erubi is missing' do
      prelude = "require 'stringio'\n$stderr = StringIO.new\n"
      check = "exit 1 if $stderr.string.include?('trim mode')\n"
      assert_equal '&lt;b&gt;<p>ok</p>', render_erb_with({ 'erubi' => hidden }, prelude: prelude, setting: 'set :erb, trim: false', check: check)
    end

    [false, true].each do |without_erubi|
      engine = without_erubi ? "Ruby's ERB" : 'Erubi'

      it "should escape and use the default layout with #{engine} when the app only includes the module" do
        skip 'erubi is not bundled' if !without_erubi && ENV['ERB_ENGINE'] == 'stdlib'
        check = <<~'RUBY'
          Dir.mkdir('views')
          Dir.mkdir('views/layouts')
          File.write('views/layouts/application.erb', '[<%= yield %>]')
          File.write('views/page.erb', '<%= "<b>" %><% content_tag(:p) do %>ok<% end %>')
          routes = proc do
            set :views, File.expand_path('views')
            get('/') { render 'page' }
            get('/string') { render :erb, '<%= "<b>" %>' }
            get('/lines') { render :erb, "<%= 'a' %>\n<%= 'b' %>\n" }
          end
          # Only Erubi keeps these line breaks.
          lines = defined?(::Erubi) ? "[a\nb\n]" : '[ab]'
          apps = { helpers: Sinatra.new { helpers Padrino::Rendering, Padrino::Helpers },
                   include: Sinatra.new { include Padrino::Rendering, Padrino::Helpers } }
          apps.each do |kind, app|
            app.class_eval(&routes)
            bodies = %w[/ /string /lines].map { |path| Rack::MockRequest.new(app).get(path).body }
            abort "#{kind}: #{bodies}" unless bodies == ['[&lt;b&gt;<p>ok</p>]', '[&lt;b&gt;]', lines]
          end
        RUBY
        render_erb_with(without_erubi ? { 'erubi' => hidden } : {}, check: check)
      end

      it "should escape with #{engine} when the engine is a String and the options come from a block" do
        skip 'erubi is not bundled' if !without_erubi && ENV['ERB_ENGINE'] == 'stdlib'
        check = <<~'RUBY'
          app = Sinatra.new(Padrino::Application) do
            register Padrino::Helpers
            set(:erb) { { locals: { who: 'me' } } }
            get('/') { render 'erb', '<%= "<b>" %><%= who %>' }
          end
          body = Rack::MockRequest.new(app).get('/').body
          abort body unless body == '&lt;b&gt;me'
        RUBY
        render_erb_with(without_erubi ? { 'erubi' => hidden } : {}, check: check)
      end
    end

    it "should escape in an erb layout around a haml view with Ruby's ERB, whatever rendered first" do
      check = <<~'RUBY'
        Dir.mkdir('views') unless Dir.exist?('views')
        File.write('views/around.erb', '<%= "<i>" %><%= yield %>')
        make = lambda do |options|
          Sinatra.new(Padrino::Application) do
            register Padrino::Helpers
            set :erb, options if options
            set :views, File.expand_path('views')
            get('/') { render :haml, '%p= "<b>"', layout: 'around' }
          end
        end
        bodies = [nil, { trim: '-' }].map { |options| Rack::MockRequest.new(make[options]).get('/').body }
        abort bodies.inspect unless bodies == ["&lt;i&gt;<p>&lt;b&gt;</p>\n"] * 2
      RUBY
      render_erb_with({ 'erubi' => hidden }, check: check)
      render_erb_with({ 'erubi' => hidden }, first: check)
    end

    it "should leave the erb templates of other libraries alone with Ruby's ERB" do
      check = <<~'RUBY'
        other = Sinatra.new { get('/') { erb '<%= "<b>" %>' } }
        bodies = [Rack::MockRequest.new(other).get('/').body, Tilt['erb'].new { '<%= "<b>" %>' }.render]
        abort bodies.inspect unless bodies == ['<b>', '<b>']
      RUBY
      render_erb_with({ 'erubi' => hidden }, first: check, check: check)
    end

    it "should render erb with Ruby's ERB when the app loads the erubis gem and erubi is missing" do
      check = <<~'RUBY'
        abort "erb is #{Tilt['erb']}" unless Tilt['erb'] == Padrino::Rendering::ERBTemplate && !defined?(Erubi)
      RUBY
      assert_equal '&lt;b&gt;<p>ok</p>', render_erb_with({ 'erubis' => erubis_stub, 'erubi' => hidden }, prelude: "require 'erubis'", check: check)
    end

    it 'should load before padrino-core when nothing else loads Tilt' do
      stubs = %w[haml hamlit slim].to_h { |name| [name, hidden] }
      assert_equal '&lt;b&gt;<p>ok</p>', render_erb_with(stubs, core_first: false)
    end
  end

  describe 'rendering with helpers that use render' do
    %w[erb haml slim].each do |engine|
      it "should work with #{engine}" do
        @app = RenderDemo
        get "/double_dive_#{engine}"
        assert_response_has_tag '.outer .wrapper form .inner .core'
      end
    end
  end

  describe 'Haml < 6 rejection' do
    it 'raises a clear error when Haml < 6 is loaded with padrino-helpers and succeeds on Haml 6+ or without Haml' do
      env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../Gemfile', __dir__) }

      Dir.mktmpdir do |dir|
        File.write(File.join(dir, 'haml.rb'), "module Haml\n  VERSION = '5.2.2'\nend\n")
        _out, err, status = Open3.capture3(env, RbConfig.ruby, '-W0', '-rbundler/setup', '-I', dir, '-e', "require 'padrino-helpers'")
        refute status.success?, "expected Haml 5 to fail loading padrino-helpers, got exit 0:\n#{err}"
        assert_includes err, 'Padrino needs Haml 6 or later, and Haml 5.2.2 is loaded. Upgrade Haml, or remove it from your Gemfile'
      end

      _out, err, status = Open3.capture3(env, RbConfig.ruby, '-W0', '-rbundler/setup', '-e', "require 'padrino-helpers'")
      assert status.success?, err
      refute_match(/Haml 5/, err)

      Dir.mktmpdir do |dir|
        File.write(File.join(dir, 'haml.rb'), "raise LoadError, 'no haml'\n")
        _out2, err2, status2 = Open3.capture3(env, RbConfig.ruby, '-W0', '-rbundler/setup', '-I', dir, '-e', "require 'padrino-helpers'")
        assert status2.success?, err2
        refute_match(/Haml 5/, err2)
      end
    end
  end

  describe 'Hamlit deprecation warning' do
    it 'warns once when Hamlit is loaded and stays quiet without it' do
      env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../Gemfile', __dir__) }
      script = "require 'padrino-helpers'; load $LOADED_FEATURES.grep(/hamlit_template/).first.to_s if defined?(Hamlit)"
      stubs = {
        "require 'temple'\nrequire 'tilt'\nmodule Hamlit; Template = Class.new(Tilt::Template) { def prepare; end }; end\n" => 1,
        "raise LoadError, 'no hamlit'\n" => 0
      }
      stubs.each do |stub, warnings|
        Dir.mktmpdir do |dir|
          File.write(File.join(dir, 'hamlit.rb'), stub)
          _out, err, status = Open3.capture3(env, RbConfig.ruby, '-W0', '-rbundler/setup', '-I', dir, '-e', script)
          assert status.success?, err
          assert_equal warnings, err.scan('WARNING! Hamlit support is deprecated and will be removed in Padrino 1.0. Remove the hamlit gem and use haml 6 or later').size, err
        end
      end
    end
  end

  describe 'frozen template output with content_type' do
    it 'duplicates frozen output before attaching content_type and preserves SafeBuffer safety' do
      frozen_template = Class.new(Tilt::Template) do
        def prepare; end

        def evaluate(_scope, _locals, &_block)
          data.dup.freeze
        end
      end
      frozen_safe_template = Class.new(Tilt::Template) do
        def prepare; end

        def evaluate(_scope, _locals, &_block)
          Padrino::SafeBuffer.new(data).freeze
        end
      end

      Tilt.register(frozen_template, 'padrino_frozen_test')
      Tilt.register(frozen_safe_template, 'padrino_frozen_safe_test')

      begin
        safe_result = nil
        mock_app do
          set :raise_errors, true
          set :show_exceptions, false
          get('/css') { render :padrino_frozen_test, 'body { color: red }', layout: false, content_type: :css }
          get('/safe') do
            safe_result = render :padrino_frozen_safe_test, '<b>ok</b>', layout: false, content_type: :html
          end
        end

        get '/css'
        assert_equal 200, status
        assert_equal 'text/css;charset=utf-8', response['Content-Type']
        assert_equal 'body { color: red }', body

        get '/safe'
        assert_equal 200, status
        assert_equal 'text/html;charset=utf-8', response['Content-Type']
        assert_equal '<b>ok</b>', body
        assert_kind_of Padrino::SafeBuffer, safe_result
        assert safe_result.html_safe?
      ensure
        Tilt.default_mapping.unregister('padrino_frozen_test', 'padrino_frozen_safe_test')
      end
    end
  end

  describe 'exclude_outvar option handling' do
    it 'strips :exclude_outvar before passing options to Tilt and preserves engine buffer settings' do
      seen_options = nil
      spy_template = Class.new(Tilt::Template) do
        define_method(:prepare) { seen_options = options.dup }
        define_method(:evaluate) { |_scope, _locals, &_block| data }
      end

      Tilt.register(spy_template, 'padrino_spy_test')
      begin
        mock_app do
          set :slim, { buffer: '@_custom_slim_buf' }
          get('/spy') { render :padrino_spy_test, 'ok', layout: false, exclude_outvar: true }
          get('/haml') { render :haml, "%p ok\n", layout: false, exclude_outvar: true }
          get('/slim') { render :slim, "p= defined?(@_custom_slim_buf) ? 'custom' : 'default'\n", layout: false, exclude_outvar: true }
        end

        get '/spy'
        assert_equal 200, status
        assert_equal 'ok', body
        refute seen_options.key?(:exclude_outvar), "expected :exclude_outvar to be stripped, got #{seen_options.inspect}"

        _out, err = capture_io do
          get '/haml'
          assert_equal 200, status
          assert_equal "<p>ok</p>\n", body

          get '/slim'
          assert_equal 200, status
          assert_equal '<p>custom</p>', body
        end
        refute_match(/exclude_outvar/, err)
      ensure
        Tilt.default_mapping.unregister('padrino_spy_test')
      end
    end
  end

  describe 'stdlib ERBTemplate compatibility with Tilt 2' do
    it 'renders without :outvar, respects :freeze, and leaves :trim option unmutated' do
      script = <<~RUBY
        require 'padrino-core'
        require 'padrino-helpers'
        require 'padrino/rendering/erb_template'
        abort "expected ERBTemplate, got \#{Tilt[:erb]}" unless Tilt[:erb] == Padrino::Rendering::ERBTemplate

        padrino_app = Sinatra.new(Padrino::Application) do
          register Padrino::Helpers
          set :raise_errors, true
          set :show_exceptions, false
          get('/nil_outvar') { render :erb, 'ok=<%= 1 + 1 %>', layout: false, outvar: nil }
          get('/freeze_on')  { render :erb, '<%= "lit".frozen? %>', layout: false, freeze: true }
          get('/freeze_off') { render :erb, '<%= "lit".frozen? %>', layout: false, freeze: false }
          get('/trim_opt') do
            opts = { layout: false, trim: true }
            body = render :erb, "a\n<% if true %>\nb\n<% end %>", opts
            "\#{body}|trim=\#{opts[:trim].inspect}"
          end
        end

        sinatra_app = Class.new(Sinatra::Base) do
          set :raise_errors, true
          set :show_exceptions, false
          get('/excl') { erb 'sin=<%= 2 + 2 %>', layout: false, exclude_outvar: true }
        end

        mr = Rack::MockRequest.new(padrino_app)
        sr = Rack::MockRequest.new(sinatra_app)
        File.write('result.txt', [
          mr.get('/nil_outvar').body,
          mr.get('/freeze_on').body,
          mr.get('/freeze_off').body,
          mr.get('/trim_opt').body,
          sr.get('/excl').body
        ].join('||'))
      RUBY

      Dir.mktmpdir do |dir|
        File.write(File.join(dir, 'erubi.rb'), "raise LoadError, 'hidden'\n")
        env = {
          'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../Gemfile', __dir__),
          'RUBYOPT' => nil
        }
        _out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-I', dir, '-e', script, chdir: dir)
        assert status.success?, err
        assert_equal "ok=2||true||false||a\nb\n|trim=true||sin=4", File.read(File.join(dir, 'result.txt'))
      end
    end
  end
end
