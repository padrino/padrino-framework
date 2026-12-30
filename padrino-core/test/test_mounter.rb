require_relative 'helper'

describe 'Mounter' do
  class ::TestApp < Padrino::Application; end

  def setup
    $VERBOSE, @_verbose_was = nil, $VERBOSE
    Padrino.clear!
  end

  def teardown
    $VERBOSE = @_verbose_was
  end

  describe 'for mounter functionality' do
    it 'should check methods' do
      mounter = Padrino::Mounter.new('test_app', app_file: '/path/to/test.rb')
      mounter.to('/test_app')
      assert_kind_of Padrino::Mounter, mounter
      assert_respond_to Padrino::Mounter, :new
      assert_respond_to mounter, :to
      assert_respond_to mounter, :map_onto
      assert_equal 'test_app', mounter.name
      assert_equal 'TestApp', mounter.app_class
      assert_equal '/path/to/test.rb', mounter.app_file
      assert_equal '/test_app', mounter.uri_root
      assert_equal Padrino.root, mounter.app_root
    end

    it 'should use app.root if available' do
      require File.expand_path("#{__dir__}/fixtures/apps/kiq")
      mounter = Padrino::Mounter.new('kiq', app_class: 'Kiq')
      mounter.to('/test_app')
      assert_equal '/weird', mounter.app_root
    end

    it 'should keep the root of an application when the one it inherits from is set up later with an app_root' do
      parent = Class.new(Padrino::Application)
      child = Class.new(parent)
      mounters = [[child, {}], [parent, { app_root: '/weird' }]].map do |app, options|
        Padrino::Mounter.new('test_app', app_obj: app, app_file: __FILE__, **options).to('/test_app')
      end
      mounters.each(&:setup_application!)
      assert_equal [__dir__, '/weird'], [child.root, parent.root]
    end

    it 'should check locate_app_file with __FILE__' do
      mounter = Padrino::Mounter.new('test_app', app_file: __FILE__)
      mounter.to('/test_app')
      assert_equal 'test_app', mounter.name
      assert_equal 'TestApp', mounter.app_class
      assert_equal __FILE__, mounter.app_file
      assert_equal '/test_app', mounter.uri_root
      assert_equal File.dirname(mounter.app_file), mounter.app_root
    end

    it 'should mount an app' do
      class ::AnApp < Padrino::Application; end
      Padrino.mount('an_app').to('/')
      assert_equal AnApp, Padrino.mounted_apps.first.app_obj
      assert_equal ['an_app'], Padrino.mounted_apps.map(&:name)
    end

    it 'should correctly mount an app in a namespace' do
      module ::SomeNamespace
        class AnApp < Padrino::Application; end
      end
      Padrino.mount('some_namespace/an_app').to('/')
      assert_equal SomeNamespace::AnApp, Padrino.mounted_apps.first.app_obj
      assert_equal ['some_namespace/an_app'], Padrino.mounted_apps.map(&:name)
    end

    it 'should correctly set a name of a namespaced app' do
      module ::SomeNamespace2
        class AnApp < Padrino::Application
          get(:index) { settings.app_name }
        end
      end
      Padrino.mount('SomeNamespace2::AnApp').to('/')
      res = Rack::MockRequest.new(Padrino.application).get('/')
      assert_equal 'some_namespace2/an_app', res.body
    end

    it 'should mount a primary app to root uri' do
      mounter = Padrino.mount('test_app', app_file: __FILE__).to('/')
      assert_equal 'test_app', mounter.name
      assert_equal 'TestApp', mounter.app_class
      assert_equal TestApp, mounter.app_obj
      assert_equal __FILE__, mounter.app_file
      assert_equal '/', mounter.uri_root
      assert_equal File.dirname(mounter.app_file), mounter.app_root
    end

    it 'should mount a primary app to sub_uri' do
      mounter = Padrino.mount('test_app', app_file: __FILE__).to('/me')
      assert_equal 'test_app', mounter.name
      assert_equal 'TestApp', mounter.app_class
      assert_equal TestApp, mounter.app_obj
      assert_equal __FILE__, mounter.app_file
      assert_equal '/me', mounter.uri_root
      assert_equal File.dirname(mounter.app_file), mounter.app_root
    end

    it 'should raise error when app has no located file' do
      # TODO: enabling this screws minitest
      # assert_raises(Padrino::Mounter::MounterException) { Padrino.mount("tester_app").to('/test') }
      assert_equal 0, Padrino.mounted_apps.size
    end

    it 'should raise error when app has no located object' do
      assert_raises(Padrino::Mounter::MounterException) { Padrino.mount('tester_app', app_file: '/path/to/file.rb').to('/test') }
      assert_equal 0, Padrino.mounted_apps.size
    end

    it 'should mount multiple apps' do
      class ::OneApp < Padrino::Application; end
      class ::TwoApp < Padrino::Application; end

      Padrino.mount('one_app').to('/one_app')
      Padrino.mount('two_app').to('/two_app')
      # And testing no duplicates
      Padrino.mount('one_app').to('/one_app')
      Padrino.mount('two_app').to('/two_app')

      assert_equal OneApp, Padrino.mounted_apps[0].app_obj
      assert_equal TwoApp, Padrino.mounted_apps[1].app_obj
      assert_equal 2, Padrino.mounted_apps.size, 'should not mount duplicate apps'
      assert_equal %w[one_app two_app], Padrino.mounted_apps.map(&:name)
    end

    it 'should mount app with the same name as the module' do
      Padrino.mount('Demo::App',  app_file: File.expand_path("#{__dir__}/fixtures/apps/demo_app.rb")).to('/app')
      Padrino.mount('Demo::Demo', app_file: File.expand_path("#{__dir__}/fixtures/apps/demo_demo.rb")).to('/')

      Padrino.mounted_apps.each do |app|
        assert_equal app.app_obj.setup_application!, true
      end
    end

    it 'should apply the mount settings when setting up the app' do
      class ::SubMountedApp < Padrino::Application
        get(:hello) { 'hello' }
      end
      mounter = Padrino.mount('SubMountedApp', app_file: __FILE__).to('/sub')
      mounter.setup_application!
      assert_equal '/sub/hello', SubMountedApp.url(:hello)
    end

    it 'should change mounted_root' do
      Padrino.mounted_root = 'fixtures'
      assert_equal Padrino.root('fixtures', 'test', 'app.rb'), Padrino.mounted_root('test', 'app.rb')
      Padrino.mounted_root = 'apps'
      assert_equal Padrino.root('apps', 'test', 'app.rb'), Padrino.mounted_root('test', 'app.rb')
      Padrino.mounted_root = nil
      assert_equal Padrino.root('test', 'app.rb'), Padrino.mounted_root('test', 'app.rb')
    end

    it 'should be able to access routes data for mounted apps' do
      class ::OneApp < Padrino::Application
        get('/test') { 'test' }
        get(:index, provides: %i[js json]) { 'index' }
        get(%r{/foo|/baz}) { 'regexp' }

        controllers :posts do
          get(:index) { 'index' }
          get(:new, provides: :js) { 'new' }
          get(:show, provides: %i[js html], with: :id) { 'show' }
          post(:create, provides: :js, with: :id) { 'create' }
          get(:regexp, map: %r{/foo|/baz}) { 'regexp' }
        end
      end

      class ::TwoApp < Padrino::Application
        controllers :users do
          get(:index) { 'users' }
          get(:new) { 'users new' }
          post(:create) { 'users create' }
          put(:update) { 'users update' }
          delete(:destroy) { 'users delete' }
        end

        controllers :foo_bar do
          get(:index) { 'foo bar index' }
          get(:new) { 'foo bar new' }
          post(:create) { 'foo bar create' }
          put(:update) { 'foo bar update' }
          delete(:destroy) { 'foo bar delete' }
        end

        controllers :test, :nested do
          get(:test1) { 'test1' }
        end
      end

      Padrino.mount('one_app').to('/')
      Padrino.mount('two_app').to('/two_app')

      assert_equal 15, Padrino.mounted_apps[0].routes.size
      assert_equal 16, Padrino.mounted_apps[1].routes.size
      assert_equal 6, Padrino.mounted_apps[0].named_routes.size
      assert_equal 11, Padrino.mounted_apps[1].named_routes.size

      first_route = Padrino.mounted_apps[0].named_routes[3]
      assert_instance_of Padrino::Mounter::NamedRoute, first_route
      assert_kind_of Struct, first_route
      refute_kind_of OpenStruct, first_route if defined?(OpenStruct)
      assert_equal 'posts show', first_route.identifier.to_s
      assert_equal '(:posts, :show)', first_route.name
      assert_equal 'GET', first_route.verb
      assert_equal '/posts/show/:id(.:format)?', first_route.path
      assert_equal first_route, Padrino::Mounter::NamedRoute.new(
        verb: 'GET', identifier: first_route.identifier, name: '(:posts, :show)', path: '/posts/show/:id(.:format)?'
      )
      assert_includes first_route.inspect, 'Padrino::Mounter::NamedRoute'
      assert_includes first_route.inspect, 'verb="GET"'
      another_route = Padrino.mounted_apps[1].named_routes[2]
      assert_equal 'users create', another_route.identifier.to_s
      assert_equal '(:users, :create)', another_route.name
      assert_equal 'POST', another_route.verb
      assert_equal '/two_app/users/create', another_route.path
      regexp_route = Padrino.mounted_apps[0].named_routes[5]
      assert_equal 'posts regexp', regexp_route.identifier.to_s
      assert_equal '(:posts, :regexp)', regexp_route.name
      assert_equal '/\\/foo|\\/baz/', regexp_route.path
      foo_bar_route = Padrino.mounted_apps[1].named_routes[5]
      assert_equal '(:foo_bar, :index)', foo_bar_route.name
      nested_route = Padrino.mounted_apps[1].named_routes[10]
      assert_equal '(:test_nested, :test1)', nested_route.name
    end

    it 'should list the named routes of Sinatra applications that register the routing, and none of plain ones' do
      plain = Class.new(Sinatra::Base) { get('/hi') { 'hi' } }
      routed = Class.new(Sinatra::Base) do
        register Padrino::Routing
        get(:hello, map: '/hi') { 'hi' }
        get('/unnamed') { 'hi' }
      end

      Padrino.mount('plain', app_file: __FILE__, app_obj: plain).to('/plain')
      Padrino.mount('routed', app_file: __FILE__, app_obj: routed).to('/routed')
      Padrino.mount('callable', app_file: __FILE__, app_obj: ->(_env) { [200, {}, []] }).to('/callable')

      routes = Padrino.mounted_apps.map { |app| app.named_routes.map { |route| [route.verb, route.name, route.path] } }
      assert_equal [[], [['GET', '(:hello)', '/routed/hi']], []], routes
    end

    it 'should configure cascade apps' do
      class ::App1 < Padrino::Application
        get(:index) { halt 404, 'index1' }
      end

      class ::App2 < Padrino::Application
        get(:index) { halt 404, 'index2' }
      end

      class ::App3 < Padrino::Application
        get(:index) { halt 404, 'index3' }
      end

      Padrino.mount('app1', cascade: true).to('/foo')
      Padrino.mount('app2').to('/foo')
      Padrino.mount('app3').to('/foo')
      res = Rack::MockRequest.new(Padrino.application).get('/foo')
      assert_equal 'index2', res.body
    end

    it 'should correctly instantiate a new padrino application' do
      mock_app do
        get('/demo_1') { 'Im Demo 1' }
        get('/demo_2') { 'Im Demo 2' }
      end

      get '/demo_1'
      assert_equal 'Im Demo 1', response.body
      get '/demo_2'
      assert_equal 'Im Demo 2', response.body
    end

    it 'should not clobber the public setting when mounting an app' do
      class ::PublicApp < Padrino::Application
        set :root, '/root'
        set :public_folder, __dir__
      end

      Padrino.mount('public_app').to('/public')
      res = Rack::MockRequest.new(Padrino.application).get('/public/test_mounter.rb')
      assert res.ok?
      assert_equal File.read(__FILE__), res.body
    end

    describe 'serving static assets under a sub-path' do
      def with_public_files(*files, &block)
        Dir.mktmpdir do |root|
          files.each do |file|
            path = File.join(root, 'public', file)
            FileUtils.mkdir_p(File.dirname(path))
            File.write(path, file)
          end
          Padrino.stub(:root, proc { |*args| File.expand_path(File.join(root, *args)) }, &block)
        end
      ensure
        Padrino.clear! # or the reloader takes the files of the tests for ones that a request loaded
      end

      it 'should serve assets from the project public folder' do
        class ::StaticSubApp < Padrino::Application; end
        with_public_files('stylesheets/site.css') do
          Padrino.mount('static_sub_app').to('/myapp')
          res = Rack::MockRequest.new(Padrino.application).get('/myapp/stylesheets/site.css')
          assert res.ok?
          assert_equal 'stylesheets/site.css', res.body
        end
      end

      it 'should serve assets from a public folder named after the uri root' do
        class ::StaticOwnApp < Padrino::Application; end
        with_public_files('stylesheets/site.css', 'myapp/stylesheets/site.css') do
          Padrino.mount('static_own_app').to('/myapp')
          res = Rack::MockRequest.new(Padrino.application).get('/myapp/stylesheets/site.css')
          assert res.ok?
          assert_equal 'myapp/stylesheets/site.css', res.body
        end
      end

      it 'should fall back to the project public folder for files missing from the uri root folder' do
        class ::StaticPartialApp < Padrino::Application; end
        with_public_files('stylesheets/site.css', 'myapp/.keep') do
          Padrino.mount('static_partial_app').to('/myapp')
          res = Rack::MockRequest.new(Padrino.application).get('/myapp/stylesheets/site.css')
          assert res.ok?
          assert_equal 'stylesheets/site.css', res.body
        end
      end

      it 'should keep serving shared assets when the application is built again' do
        class ::StaticRebuiltApp < Padrino::Application; end
        with_public_files('stylesheets/site.css') do
          Padrino.mount('static_rebuilt_app').to('/myapp')
          3.times do
            res = Rack::MockRequest.new(Padrino.application).get('/myapp/stylesheets/site.css')
            assert res.ok?
            assert_equal 'stylesheets/site.css', res.body
          end
        end
      end

      it 'should serve assets and routes when the app has a helper named like an internal method' do
        class ::StaticHelperApp < Padrino::Application
          helpers(Module.new { define_method(:public_file) { |name| "/files/#{name}" } })
          get('/page') { public_file('a') }
        end
        with_public_files('stylesheets/site.css') do
          Padrino.mount('static_helper_app').to('/myapp')
          assert_equal 'stylesheets/site.css', Rack::MockRequest.new(Padrino.application).get('/myapp/stylesheets/site.css').body
          assert_equal '/files/a', Rack::MockRequest.new(Padrino.application).get('/myapp/page').body
        end
      end

      it 'should not fall back from a custom public folder' do
        class ::StaticCustomApp < Padrino::Application; end
        with_public_files('stylesheets/site.css', 'custom/.keep') do
          StaticCustomApp.set :public_folder, Padrino.root('public', 'custom')
          Padrino.mount('static_custom_app').to('/myapp')
          res = Rack::MockRequest.new(Padrino.application).get('/myapp/stylesheets/site.css')
          assert_equal 404, res.status
        end
      end

      it 'should serve assets for an app mounted at the root' do
        class ::StaticRootApp < Padrino::Application; end
        with_public_files('stylesheets/site.css') do
          Padrino.mount('static_root_app').to('/')
          res = Rack::MockRequest.new(Padrino.application).get('/stylesheets/site.css')
          assert res.ok?
          assert_equal 'stylesheets/site.css', res.body
        end
      end
    end

    it 'should load apps from gems' do
      spec_file = Padrino.root('fixtures', 'app_gem', 'app_gem.gemspec')
      spec = Gem::Specification.load(spec_file)
      spec.activate
      def spec.full_gem_path
        Padrino.root('fixtures', 'app_gem')
      end

      require Padrino.root('fixtures', 'app_gem', 'lib', 'app_gem')

      Padrino.mount('AppGem::App').to('/from_gem')
      mounter = Padrino.mounted_apps[0]
      assert_equal AppGem::App, mounter.app_obj
      assert_equal Padrino.root('public'), mounter.app_obj.public_folder
    end

    it 'should support the Rack Application' do
      path = File.expand_path("#{__dir__}/fixtures/apps/mountable_apps/rack_apps")
      require path
      Padrino.mount('rack_app', app_class: 'RackApp', app_file: path).to('/rack_app')
      Padrino.mount('rack_app2', app_class: 'RackApp2', app_file: path).to('/rack_app2')
      Padrino.mount('sinatra_app', app_class: 'SinatraApp', app_file: path).to('/sinatra_app')
      app = Padrino.application
      res = Rack::MockRequest.new(app).get('/rack_app')
      assert_equal 'hello rack app', res.body
      res = Rack::MockRequest.new(app).get('/rack_app2')
      assert_equal 'hello rack app2', res.body
      res = Rack::MockRequest.new(app).get('/sinatra_app')
      assert_equal 'hello sinatra app', res.body
      res = Rack::MockRequest.new(app).get('/sinatra_app/static.html')
      assert_equal "hello static file\n", res.body
      assert_empty RackApp.prerequisites
    end

    it 'should name a mounted Sinatra application without String inflections' do
      path = File.expand_path("#{__dir__}/fixtures/apps/mountable_apps/rack_apps")
      require path
      mounter = Padrino.mount('sinatra_app', app_class: 'SinatraApp', app_file: path)
      app_name = without_string_inflections { mounter.app_obj.app_name }
      assert_equal :sinatra_app, app_name
    end

    it 'should support the Rack Application with cascading style' do
      path = File.expand_path("#{__dir__}/fixtures/apps/mountable_apps/rack_apps")
      require path
      Padrino.mount('rack_app', app_class: 'RackApp', app_file: path, cascade: false).to('/rack_app')
      Padrino.mount('sinatra_app', app_class: 'SinatraApp', app_file: path).to('/')
      app = Padrino.application
      res = Rack::MockRequest.new(app).get('/rack_app/404')
      assert_equal 'not found ;(', res.body
    end

    it 'should support the Rack Application inside padrino project' do
      path = File.expand_path("#{__dir__}/fixtures/apps/demo_project/app")
      api_path = File.expand_path("#{__dir__}/fixtures/apps/demo_project/api/app")
      require path
      require api_path
      Padrino.mount('api_app', app_class: 'DemoProject::API', app_file: api_path).to('/api')
      Padrino.mount('main_app', app_class: 'DemoProject::App').to('/')
      app = Padrino.application
      res = Rack::MockRequest.new(app).get('/')
      assert_equal 'padrino app', res.body
      res = Rack::MockRequest.new(app).get('/api/hey')
      assert_equal 'api app', res.body
      assert defined?(DemoProject::APILib)
    end

    it "should not load dependency files if app's root isn't started with Padrino.root" do
      path = File.expand_path("#{__dir__}/fixtures/apps/demo_project/app")
      fake_path = File.expand_path("#{__dir__}/fixtures/apps/external_apps/fake_root")

      require path
      require fake_path

      Padrino.mount('fake_root', app_class: 'FakeRoot').to('/fake_root')
      Padrino.mount('main_app', app_class: 'DemoProject::App').to('/')
      Padrino.stub(:root, File.expand_path("#{__dir__}/fixtures/apps/demo_project")) do
        Padrino.application
      end

      refute defined?(FakeLib)
    end
  end
end
