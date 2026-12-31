require_relative 'helper'
require 'rb-readline'
require 'timeout'
require 'erb'
require 'json'
require 'open3'
require 'shellwords'

describe 'ProjectGenerator' do
  def setup
    @apptmp = "#{Dir.tmpdir}/padrino-tests/#{SecureRandom.hex}"
    `mkdir -p #{@apptmp}`
    stub_static_files
  end

  def teardown
    `rm -rf #{@apptmp}`
  end

  describe 'the project generator' do
    it 'should set SameSite=Lax and Secure in production on the session cookie' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}") }
      assert_match_in_file(/^    set :sessions, same_site: :lax, secure: Padrino\.env == :production$/, "#{@apptmp}/sample_project/app/app.rb")
      assert_no_match_in_file(/^\s*enable :sessions/, "#{@apptmp}/sample_project/app/app.rb")
    end

    it 'should read the session secret from SESSION_SECRET with a generated fallback' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}") }
      capture_io { generate(:project, 'tiny_project', '--tiny', "--root=#{@apptmp}") }
      secrets = %w[sample_project tiny_project].map do |name|
        apps_rb = File.read("#{@apptmp}/#{name}/config/apps.rb")
        assert_match(/^  set :session_secret, ENV\.fetch\('SESSION_SECRET'\) \{ '\h{64}' \}$/, apps_rb)
        apps_rb[/\{ '(\h{64})' \}/, 1]
      end
      refute_equal secrets[0], secrets[1], 'each project should get its own fallback secret'
    end

    it 'should allow simple generator to run and create base_app with no options' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}") }
      assert_dir_exists("#{@apptmp}/sample_project")
      assert_match_in_file(/module SampleProject/, "#{@apptmp}/sample_project/app/app.rb")
      assert_match_in_file(/class App < Padrino::Application/, "#{@apptmp}/sample_project/app/app.rb")
      assert_match_in_file("Padrino.mount('SampleProject::App', app_file: Padrino.root('app/app.rb')).to('/')", "#{@apptmp}/sample_project/config/apps.rb")
      assert_match_in_file('set :protect_from_csrf, Padrino.env != :test', "#{@apptmp}/sample_project/config/apps.rb")
      assert_file_exists("#{@apptmp}/sample_project/config/boot.rb")
      assert_file_exists("#{@apptmp}/sample_project/Rakefile")
      assert_file_exists("#{@apptmp}/sample_project/exe/sample_project")
      assert_file_exists("#{@apptmp}/sample_project/public/favicon.ico")
      assert_dir_exists("#{@apptmp}/sample_project/public/images")
      assert_dir_exists("#{@apptmp}/sample_project/public/javascripts")
      assert_dir_exists("#{@apptmp}/sample_project/public/stylesheets")
      assert_dir_exists("#{@apptmp}/sample_project/app/views")
      assert_dir_exists("#{@apptmp}/sample_project/app/views/layouts")
    end

    it 'should generate a valid name' do
      capture_io { generate(:project, 'project.com', "--root=#{@apptmp}") }
      assert_dir_exists("#{@apptmp}/project.com")
      assert_match_in_file(/module ProjectCom/, "#{@apptmp}/project.com/app/app.rb")
      assert_match_in_file(/class App < Padrino::Application/, "#{@apptmp}/project.com/app/app.rb")
      assert_match_in_file("Padrino.mount('ProjectCom::App', app_file: Padrino.root('app/app.rb')).to('/')", "#{@apptmp}/project.com/config/apps.rb")

      capture_io { generate(:app, 'ws-dci-2011', "--root=#{@apptmp}/project.com") }
      assert_dir_exists("#{@apptmp}/project.com/ws_dci_2011")
      assert_match_in_file(/module ProjectCom/, "#{@apptmp}/project.com/ws_dci_2011/app.rb")
      assert_match_in_file(/class WsDci2011 < Padrino::Application/, "#{@apptmp}/project.com/ws_dci_2011/app.rb")
      assert_match_in_file("Padrino.mount('ProjectCom::WsDci2011', app_file: Padrino.root('ws_dci_2011/app.rb')).to('/ws_dci_2011')", "#{@apptmp}/project.com/config/apps.rb")
    end

    it 'should generate nested path with dashes in name' do
      capture_io { generate(:project, 'sample-project', "--root=#{@apptmp}") }
      assert_dir_exists("#{@apptmp}/sample-project")
      assert_match_in_file(/module SampleProject/, "#{@apptmp}/sample-project/app/app.rb")
      assert_match_in_file(/class App < Padrino::Application/, "#{@apptmp}/sample-project/app/app.rb")
      assert_match_in_file("Padrino.mount('SampleProject::App', app_file: Padrino.root('app/app.rb')).to('/')", "#{@apptmp}/sample-project/config/apps.rb")

      capture_io { generate(:app, 'ws-dci-2011', "--root=#{@apptmp}/sample-project") }
      assert_dir_exists("#{@apptmp}/sample-project/ws_dci_2011")
      assert_match_in_file(/module SampleProject/, "#{@apptmp}/sample-project/ws_dci_2011/app.rb")
      assert_match_in_file(/class WsDci2011 < Padrino::Application/, "#{@apptmp}/sample-project/ws_dci_2011/app.rb")
      assert_match_in_file("Padrino.mount('SampleProject::WsDci2011', app_file: Padrino.root('ws_dci_2011/app.rb')).to('/ws_dci_2011')", "#{@apptmp}/sample-project/config/apps.rb")
    end

    it 'should raise an Error when given invalid constant names' do
      _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:project, '123asdf', "--root=#{@apptmp}") }.status }
      assert_match(/Constant name 123asdf cannot start with numbers/, err)
      _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:project, './sample_project', "--root=#{@apptmp}") }.status }
      assert_match(%r{Constant name \./sample_project cannot start with non-word character}, err)
      assert_no_dir_exists("#{@apptmp}/123asdf")
    end

    it 'should display the right path' do
      out, = capture_io { generate(:project, 'project', "--root=#{@apptmp}") }
      assert_dir_exists("#{@apptmp}/project")
      assert_match(%r{cd #{@apptmp}/project}, out)
    end

    it 'should run bundle install then bundle binstubs --all with --bundle' do
      generator = Padrino::Generators::Project.any_instance
      generator.stubs(:run)
      generator.expects(:run).with { |command, *| command == 'bundle install' }.once
      generator.expects(:run).with { |command, *| command == 'bundle binstubs --all' }.once
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--bundle') }
    end

    it "should bundle with the project's Gemfile and without the caller's Bundler setup" do
      saved = ENV.to_h
      # ENV when Bundler loaded, and what the caller's `bundle exec` or binstub exported to its children
      Bundler.stubs(:original_env).returns('PATH' => ENV['PATH'], 'RUBYOPT' => '-W0', 'BUNDLE_PATH' => 'vendor/bundle',
                                           'RUBYLIB' => '/user/lib')
      ENV.update('BUNDLE_GEMFILE' => '/caller/Gemfile', 'BUNDLE_LOCKFILE' => '/caller/Gemfile.lock', 'RUBYOPT' => '-rbundler/setup -W0',
                 'BUNDLER_SETUP' => '/caller/bundler/setup', 'BUNDLE_PATH' => 'vendor/bundle',
                 'PATH' => "/caller/vendor/bundle/bin:#{ENV['PATH']}", 'GEM_HOME' => '/caller/vendor/bundle/ruby', 'GEM_PATH' => '',
                 'RUBYLIB' => '/caller/bundler/lib:/user/lib')
      seen = {}
      Padrino::Generators::Project.any_instance.stubs(:run).with do |command, config = {}|
        seen[command] = ENV.to_h.merge(config[:env] || {})
        true
      end
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--bundle') }
      assert_equal ['bundle install', 'bundle binstubs --all'], seen.keys
      expected = { 'PATH' => saved['PATH'], 'RUBYOPT' => '-W0', 'BUNDLE_PATH' => 'vendor/bundle', 'RUBYLIB' => '/user/lib',
                   'BUNDLE_GEMFILE' => "#{@apptmp}/sample_project/Gemfile", 'BUNDLE_LOCKFILE' => "#{@apptmp}/sample_project/Gemfile.lock" }
      seen.each_value { |env| assert_equal expected, env.slice(*expected.keys, 'BUNDLER_SETUP', 'GEM_HOME', 'GEM_PATH') }
      assert_equal '/caller/Gemfile', ENV['BUNDLE_GEMFILE']
      assert_equal '-rbundler/setup -W0', ENV['RUBYOPT']
    ensure
      ENV.replace(saved)
    end

    it 'should tell the user to run bundle binstubs --all without --bundle' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}") }
      assert_match(/\$ bundle install && bundle binstubs --all/, out)
      refute_match(/--binstubs/, out)
    end

    it 'should allow specifying alternate application name' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--app=base_app') }
      assert_dir_exists("#{@apptmp}/sample_project")
      assert_match_in_file(/module SampleProject/, "#{@apptmp}/sample_project/app/app.rb")
      assert_match_in_file(/class BaseApp < Padrino::Application/, "#{@apptmp}/sample_project/app/app.rb")
      assert_match_in_file("Padrino.mount('SampleProject::BaseApp', app_file: Padrino.root('app/app.rb')).to('/')", "#{@apptmp}/sample_project/config/apps.rb")
      assert_file_exists("#{@apptmp}/sample_project/config/boot.rb")
      assert_file_exists("#{@apptmp}/sample_project/public/favicon.ico")
    end

    it 'should add database tasks to Rakefile if an ORM is defined' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--app=base_app', '--orm=activerecord') }
      assert_match_in_file('PadrinoTasks.use(:database)', "#{@apptmp}/sample_project/Rakefile")
    end

    it 'should avoid add database tasks on Rakefile if no ORM is specified' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--app=base_app') }
      assert_no_match_in_file('PadrinoTasks.use(:database)', "#{@apptmp}/sample_project/Rakefile")
    end

    it 'should generate lean project' do
      capture_io { generate(:project, 'sample_project', '--lean', "--root=#{@apptmp}") }
      assert_file_exists("#{@apptmp}/sample_project/public/favicon.ico")
      assert_file_exists("#{@apptmp}/sample_project/config/boot.rb")
      assert_no_file_exists("#{@apptmp}/sample_project/app/app.rb")
      assert_no_match_in_file(/Padrino.mount\('SampleProject::App'/, "#{@apptmp}/sample_project/config/apps.rb")
    end

    it 'should generate lean project correctly even if the component is specified' do
      _, err = capture_io { generate(:project, 'sample_project', '--lean', "--root=#{@apptmp}", '--orm=activerecord', '--stylesheet=scss') }
      assert_match('', err)
    end

    it 'should generate an api project without sessions or CSRF protection' do
      capture_io { generate(:project, 'sample_project', '--api', "--root=#{@apptmp}") }
      assert_no_match_in_file(/set :sessions/, "#{@apptmp}/sample_project/app/app.rb")
      assert_match_in_file(/^\s*set :protect_from_csrf, proc \{ sessions\? && Padrino\.env != :test \}$/, "#{@apptmp}/sample_project/config/apps.rb")
    end

    it 'should take padrino-support from the checkout in a --dev api project' do
      capture_io { generate(:project, 'sample_project', '--api', '--dev', "--root=#{@apptmp}") }
      %w[core support gen].each do |name|
        assert_match_in_file(%r{^gem 'padrino-#{name}', path: '[^']+/padrino-#{name}'$}, "#{@apptmp}/sample_project/Gemfile")
      end
    end

    it 'should generate a tiny api project without mailers' do
      capture_io { generate(:project, 'sample_project', '--api', '--tiny', "--root=#{@apptmp}") }
      assert_no_file_exists("#{@apptmp}/sample_project/app/mailers.rb")
    end

    it 'should record an api project in .components, and leave the key out of other projects' do
      capture_io { generate(:project, 'api_project', '--api', "--root=#{@apptmp}") }
      capture_io { generate(:project, 'web_project', "--root=#{@apptmp}") }
      assert_same true, YAML.load_file("#{@apptmp}/api_project/.components")[:api]
      refute_includes YAML.load_file("#{@apptmp}/web_project/.components").keys, :api
    end

    it 'should stop an api project with a renderer before writing anything' do
      stop = nil
      _, err = capture_io { stop = assert_raises(SystemExit) { generate(:project, 'sample_project', '--api', '-e=haml', '-c=scss', "--root=#{@apptmp}") } }
      assert_equal 1, stop.status
      assert_match(/An --api project has no views, so it takes no renderer component \(--renderer=haml\)\. Leave out --api/, err)
      assert_no_dir_exists("#{@apptmp}/sample_project")
    end

    it 'should stop an api project with an invalid renderer before prompting' do
      Padrino::Generators::Project.any_instance.expects(:ask_valid_option).never
      _, err = capture_io { assert_raises(SystemExit) { generate(:project, 'sample_project', '--api', '--renderer=bogus', "--root=#{@apptmp}") } }
      assert_match(/no renderer component \(--renderer=bogus\)/, err)
      assert_no_dir_exists("#{@apptmp}/sample_project")
    end

    it 'should stop an api project when a renderer is chosen at the prompt' do
      Padrino::Generators::Project.any_instance.stubs(:ask_valid_option).returns('haml')
      stop = nil
      _, err = capture_io { stop = assert_raises(SystemExit) { generate(:project, 'sample_project', '--api', '--renderer=', "--root=#{@apptmp}") } }
      assert_equal 1, stop.status
      assert_match(/An --api project has no views, so it takes no renderer component \(--renderer=haml\)\. Leave out --api/, err)
      assert_no_dir_exists("#{@apptmp}/sample_project")
    end

    { script: %w[htmx ujs jquery vite], stylesheet: %w[sass scss tailwind] }.each do |type, choices|
      choices.each do |choice|
        it "should take the #{choice} #{type} component in an api project" do
          capture_io { generate(:project, 'sample_project', '--api', "--#{type}=#{choice}", "--root=#{@apptmp}") }
          assert_equal choice, YAML.load_file("#{@apptmp}/sample_project/.components")[type]
        end
      end
    end

    it 'should take none for a view component in an api project' do
      capture_io { generate(:project, 'sample_project', '--api', '--renderer=none', '--script=none', '--stylesheet=none', "--root=#{@apptmp}") }
      assert_file_exists("#{@apptmp}/sample_project/app/app.rb")
    end

    it 'should generate tiny skeleton' do
      capture_io { generate(:project, 'sample_project', '--tiny', "--root=#{@apptmp}") }
      assert_dir_exists("#{@apptmp}/sample_project")
      assert_dir_exists("#{@apptmp}/sample_project/app")
      assert_file_exists("#{@apptmp}/sample_project/app/controllers.rb")
      assert_file_exists("#{@apptmp}/sample_project/app/helpers.rb")
      assert_file_exists("#{@apptmp}/sample_project/app/mailers.rb")
      assert_dir_exists("#{@apptmp}/sample_project/public/images")
      assert_dir_exists("#{@apptmp}/sample_project/public/javascripts")
      assert_dir_exists("#{@apptmp}/sample_project/public/stylesheets")
      assert_match_in_file(/:notifier/, "#{@apptmp}/sample_project/app/mailers.rb")
      assert_match_in_file(/module Helper/, "#{@apptmp}/sample_project/app/helpers.rb")
      assert_match_in_file(/helpers Helper/, "#{@apptmp}/sample_project/app/helpers.rb")
      assert_no_file_exists("#{@apptmp}/sample_project/demo/helpers")
      assert_no_file_exists("#{@apptmp}/sample_project/demo/controllers")
    end

    it 'should generate gemspec and special files if gem is expected' do
      capture_io { generate(:project, 'sample_gem', '--gem', "--root=#{@apptmp}") }
      assert_file_exists("#{@apptmp}/sample_gem/sample_gem.gemspec")
      assert_match_in_file(/^gemspec/, "#{@apptmp}/sample_gem/Gemfile")
      assert_match_in_file(/^module SampleGem/, "#{@apptmp}/sample_gem/app/app.rb")
      assert_match_in_file(/class App/, "#{@apptmp}/sample_gem/app/app.rb")
      assert_file_exists("#{@apptmp}/sample_gem/README.md")
      assert_no_file_exists("#{@apptmp}/sample_gem/tmp/.keep")
      assert_no_file_exists("#{@apptmp}/sample_gem/log/.keep")
    end

    it 'should generate gemspec and special files with dashes in name' do
      capture_io { generate(:project, 'sample-gem', '--gem', "--root=#{@apptmp}") }
      assert_file_exists("#{@apptmp}/sample-gem/sample-gem.gemspec")
      assert_file_exists("#{@apptmp}/sample-gem/README.md")
      assert_match_in_file(%r{/lib/sample-gem/version}, "#{@apptmp}/sample-gem/sample-gem.gemspec")
      assert_match_in_file(/"sample-gem"/, "#{@apptmp}/sample-gem/sample-gem.gemspec")
      assert_match_in_file(/SampleGem::VERSION/, "#{@apptmp}/sample-gem/sample-gem.gemspec")
      assert_match_in_file(/^# SampleGem/, "#{@apptmp}/sample-gem/README.md")
      assert_match_in_file(/SampleGem::App/, "#{@apptmp}/sample-gem/README.md")
      assert_match_in_file(/^module SampleGem/, "#{@apptmp}/sample-gem/lib/sample-gem.rb")
      assert_match_in_file(/gem! "sample-gem"/, "#{@apptmp}/sample-gem/lib/sample-gem.rb")
      assert_match_in_file(/^module SampleGem/, "#{@apptmp}/sample-gem/lib/sample-gem/version.rb")
      assert_match_in_file(/^module SampleGem/, "#{@apptmp}/sample-gem/app/app.rb")
      assert_match_in_file(/class App/, "#{@apptmp}/sample-gem/app/app.rb")
    end

    it 'should not create models folder if no orm is chosen' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=none', '--orm=none') }
      assert_no_dir_exists("#{@apptmp}/sample_project/models")
    end

    it 'should not create tests folder if no test framework is chosen' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=none', '--test=none') }
      assert_no_dir_exists("#{@apptmp}/sample_project/test")
    end

    it 'should place app specific names into correct files' do
      capture_io { generate(:project, 'warepedia', "--root=#{@apptmp}", '--script=none') }
      assert_match_in_file(/module Warepedia/m, "#{@apptmp}/warepedia/app/app.rb")
      assert_match_in_file(/class App < Padrino::Application/m, "#{@apptmp}/warepedia/app/app.rb")
      assert_match_in_file("Padrino.mount('Warepedia::App', app_file: Padrino.root('app/app.rb')).to('/')", "#{@apptmp}/warepedia/config/apps.rb")
    end

    it 'should store and apply session_secret' do
      capture_io { generate(:project, 'sample_project', '--tiny', "--root=#{@apptmp}") }
      assert_match_in_file(/^  set :session_secret, ENV\.fetch\('SESSION_SECRET'\) \{ '\h{64}' \}$/, "#{@apptmp}/sample_project/config/apps.rb")
    end

    it 'should create components file containing options chosen with defaults' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}") }
      components_chosen = YAML.load_file("#{@apptmp}/sample_project/.components")
      assert_equal 'none', components_chosen[:orm]
      assert_equal 'none', components_chosen[:test]
      assert_equal 'none', components_chosen[:mock]
      assert_equal 'none', components_chosen[:script]
      assert_equal 'none', components_chosen[:renderer]
    end

    it 'should create components file containing options chosen' do
      component_options = ['--orm=sequel', '--test=rspec', '--mock=mocha', '--script=jquery', '--renderer=erb', '--stylesheet=sass']
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", *component_options) }
      components_chosen = YAML.load_file("#{@apptmp}/sample_project/.components")
      assert_equal 'sequel', components_chosen[:orm]
      assert_equal 'rspec',      components_chosen[:test]
      assert_equal 'mocha',      components_chosen[:mock]
      assert_equal 'jquery',     components_chosen[:script]
      assert_equal 'erb',        components_chosen[:renderer]
      assert_equal 'sass',       components_chosen[:stylesheet]
    end

    it 'should output to log components being applied' do
      component_options = ['--orm=sequel', '--test=rspec', '--mock=mocha', '--script=jquery', '--renderer=erb', '--stylesheet=sass']
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", *component_options) }
      assert_match(/applying.*?sequel.*?orm/, out)
      assert_match(/applying.*?rspec.*?test/, out)
      assert_match(/applying.*?mocha.*?mock/, out)
      assert_match(/applying.*?jquery.*?script/, out)
      assert_match(/applying.*?erb.*?renderer/, out)
      assert_match(/applying.*?sass.*?stylesheet/, out)
    end

    it 'should output gem files for base app' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=none') }
      assert_match_in_file(/gem 'padrino'/, "#{@apptmp}/sample_project/Gemfile")
    end

    it 'should create .keep files for empty directories that are required for running application' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--stylesheet=sass', '--orm=sequel') }
      assert_file_exists("#{@apptmp}/sample_project/tmp/.keep")
      assert_file_exists("#{@apptmp}/sample_project/log/.keep")
    end

    it 'should allow to pass upcased name as the app name' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--app=API') }
      assert_file_exists("#{@apptmp}/sample_project/app/app.rb")
      assert_match_in_file(/class API < Padrino::Application/, "#{@apptmp}/sample_project/app/app.rb")
    end
  end

  describe 'the generated .gitignore' do
    it 'should ignore .env and leave out the Sass cache' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}") }
      assert_match_in_file(/^\.env$/, "#{@apptmp}/sample_project/.gitignore")
      assert_no_match_in_file(/sass-cache/, "#{@apptmp}/sample_project/.gitignore")
    end
  end

  describe 'the /up health route' do
    # Boots the project in production, as a load balancer sees it, and prints what each request answers.
    def request_in_production(*requests)
      project = "#{@apptmp}/sample_project"
      script = <<~RUBY
        PADRINO_ROOT = #{project.inspect}
        RACK_ENV = 'production'
        require 'padrino-core'
        require 'padrino-helpers'
        require 'padrino-mailer'
        require 'rack/mock'
        require File.join(PADRINO_ROOT, 'config/apps.rb')
        Padrino.load!
        #{requests.inspect}.each do |verb, path, env|
          response = Rack::MockRequest.new(Padrino.application).request(verb, path, { 'HTTP_HOST' => 'lb.internal:8080' }.merge(env || {}))
          puts [verb, path, response.status, response.media_type, response.body.inspect].join(' ')
          puts "Set-Cookie \#{response['set-cookie']}" if response['set-cookie']
        end
      RUBY
      out, = Open3.capture2e({ 'RACK_ENV' => 'production' }, RbConfig.ruby, '-rbundler/setup', '-e', script)
      out
    end

    { 'default' => [], 'tiny' => %w[--tiny], 'api' => %w[--api], 'tiny api' => %w[--tiny --api] }.each do |shape, flags|
      it "should answer GET and HEAD in a #{shape} project" do
        capture_io { generate(:project, 'sample_project', *flags, "--root=#{@apptmp}") }
        out = request_in_production(%w[GET /up], %w[HEAD /up])
        assert_includes out, %(GET /up 200 text/plain "OK"\n)
        assert_includes out, %(HEAD /up 200 text/plain ""\n)
      end
    end

    it 'should not start a session for a probe behind a TLS proxy' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}") }
      out = request_in_production(['GET', '/up', { 'HTTP_X_FORWARDED_PROTO' => 'https' }])
      assert_match(%r{^GET /up 200 }, out)
      refute_match(/Set-Cookie/, out)
    end

    it 'should not be added to a second app' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}") }
      capture_io { generate(:app, 'demo', "--root=#{@apptmp}/sample_project") }
      out = request_in_production(%w[GET /up], %w[GET /demo/up])
      assert_match(%r{^GET /up 200 }, out)
      assert_match(%r{^GET /demo/up 404 }, out)
    end
  end

  describe 'a generator for mock component' do
    it 'should load rr after minitest for rr and minitest' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--mock=rr', '--test=minitest', '--script=none') }
      assert_match(/applying.*?rr.*?mock/, out)
      assert_match_in_file(/gem 'rr', require: false, group: 'test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_no_match_in_file(/test-unit-rr/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(%r{^require_relative '../config/boot'\nrequire 'rr'\n}, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_no_match_in_file(/RR::Adapters/, "#{@apptmp}/sample_project/test/test_config.rb")
    end

    it 'should warn once that rr is deprecated, and not for other mocks' do
      warning = "The rr mock component is deprecated and will be removed in a future release. Use mocha (-m mocha) or your test framework's own mocks instead."
      out, = capture_io { generate(:project, 'rr_project', "--root=#{@apptmp}", '--mock=rr', '--test=minitest', '--script=none') }
      assert_equal 1, out.scan(warning).size
      out, = capture_io { generate(:project, 'mocha_project', "--root=#{@apptmp}", '--mock=mocha', '--test=minitest', '--script=none') }
      refute_match(/deprecated/, out)
    end

    it 'should use the rspec rr adapter for rr and rspec' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=rspec', '--mock=rr', '--script=none') }
      assert_match(/applying.*?rr.*?mock/, out)
      assert_match_in_file(/gem 'rr', require: false, group: 'test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/^RSpec.configure do \|conf\|\n  conf.mock_with :rr\n.*\n  RSpec::Core::ExampleGroup.include RR::DSL\n/, "#{@apptmp}/sample_project/spec/spec_helper.rb")
    end

    it 'should load test-unit-rr for rr and testunit' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=testunit', '--mock=rr', '--script=none') }
      assert_match_in_file(/gem 'test-unit-rr', require: false, group: 'test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(%r{^require_relative '../config/boot'\nrequire 'test/unit/rr'\n}, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_no_match_in_file(/RR::Adapters/, "#{@apptmp}/sample_project/test/test_config.rb")
    end

    it 'should explain how to set up rr for test components without an rr integration' do
      %w[cucumber none].each do |test|
        out, = capture_io { generate(:project, "project_#{test}", "--root=#{@apptmp}", "--test=#{test}", '--mock=rr', '--script=none') }
        assert_match(/RR is in the Gemfile but not set up for the '#{test}' test component/, out)
        assert_match_in_file(/gem 'rr'/, "#{@apptmp}/project_#{test}/Gemfile")
      end
      assert_no_match_in_file(/RR/, "#{@apptmp}/project_cucumber/spec/spec_helper.rb")
    end

    it 'should properly generate for mocha and rspec' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=rspec', '--mock=mocha', '--script=none') }
      assert_match(/applying.*?mocha.*?mock/, out)
      assert_match_in_file(/gem 'mocha'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/conf.mock_with :mocha/m, "#{@apptmp}/sample_project/spec/spec_helper.rb")
    end

    it 'should load the mocha minitest integration for minitest' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=minitest', '--mock=mocha', '--script=none') }
      assert_match(/applying.*?mocha.*?mock/, out)
      assert_match_in_file(/gem 'mocha', group: 'test', require: false/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(%r{^require_relative '../config/boot'\nrequire 'mocha/minitest'\n}, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_no_match_in_file(/Mocha::API/, "#{@apptmp}/sample_project/test/test_config.rb")
    end

    it 'should load the mocha test-unit integration for testunit' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=testunit', '--mock=mocha', '--script=none') }
      assert_match_in_file(%r{^require_relative '../config/boot'\nrequire 'mocha/test_unit'\n}, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_no_match_in_file(/Mocha::API/, "#{@apptmp}/sample_project/test/test_config.rb")
    end

    it 'should explain how to set up mocha for test components without a mocha integration' do
      %w[cucumber none].each do |test|
        out, = capture_io { generate(:project, "project_#{test}", "--root=#{@apptmp}", "--test=#{test}", '--mock=mocha', '--script=none') }
        assert_match(/Mocha is in the Gemfile but not set up for the '#{test}' test component/, out)
        assert_match_in_file(/gem 'mocha'/, "#{@apptmp}/project_#{test}/Gemfile")
      end
      assert_no_match_in_file(/mocha|Mocha/, "#{@apptmp}/project_cucumber/spec/spec_helper.rb")
    end

    it 'should set up the mock for the test component it applies when generated again over a project whose .components is kept' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=minitest', '--mock=mocha', '--script=none') }
      Readline.stubs(:readline).returns('n')
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=rspec', '--mock=rr', '--script=none') }
      assert_match(/skip\s+\.components/, out)
      assert_match_in_file(/^  conf\.mock_with :rr\n/, "#{@apptmp}/sample_project/spec/spec_helper.rb")
      assert_no_match_in_file(/require 'rr'/, "#{@apptmp}/sample_project/test/test_config.rb")
    end
  end

  describe 'the generator for HTTP server' do
    it 'should properly generate for puma by default' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}") }
      assert_match_in_file(/# Server requirements\ngem 'puma'\n/, "#{@apptmp}/sample_project/Gemfile")
      assert_no_match_in_file(/gem 'webrick'/, "#{@apptmp}/sample_project/Gemfile")
    end

    it 'should properly generate for webrick' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=webrick') }
      assert_match_in_file(/# Server requirements\ngem 'webrick'\n/, "#{@apptmp}/sample_project/Gemfile")
      assert_no_match_in_file(/gem 'puma'/, "#{@apptmp}/sample_project/Gemfile")
    end

    it 'should properly generate for puma' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=puma') }
      assert_match_in_file(/# Server requirements\ngem 'puma'\n/, "#{@apptmp}/sample_project/Gemfile")
    end

    it 'should properly generate for falcon' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=falcon') }
      assert_match_in_file(/# Server requirements\ngem 'falcon', '>= 0.43'\n/, "#{@apptmp}/sample_project/Gemfile")
    end

    it 'should enable fiber concurrency for sequel on falcon' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=falcon', '--orm=sequel') }
      assert_match_in_file(/\A# Falcon serves each request in a fiber.*\nSequel\.extension :fiber_concurrency\n\n/, "#{@apptmp}/sample_project/config/database.rb")
    end

    it 'should not enable fiber concurrency for sequel on other servers' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=puma', '--orm=sequel') }
      assert_no_match_in_file(/fiber_concurrency/, "#{@apptmp}/sample_project/config/database.rb")
    end

    it 'should enable fiber isolation for activerecord on falcon' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=falcon', '--orm=activerecord') }
      assert_match_in_file(/\A# Falcon serves each request in a fiber.*\nActiveSupport::IsolatedExecutionState\.isolation_level = :fiber\n\n/, "#{@apptmp}/sample_project/config/database.rb")
    end

    it 'should not enable fiber isolation for activerecord on other servers' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=puma', '--orm=activerecord') }
      assert_no_match_in_file(/isolation_level/, "#{@apptmp}/sample_project/config/database.rb")
    end

    it 'should enable fiber isolation for mongoid on falcon' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=falcon', '--orm=mongoid') }
      assert_match_in_file(/\A# Falcon serves each request in a fiber(.*\n)+?Mongoid::Config\.isolation_level = :fiber if /, "#{@apptmp}/sample_project/config/database.rb")
    end

    it 'should not enable fiber isolation for mongoid on other servers' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=puma', '--orm=mongoid') }
      assert_no_match_in_file(/isolation_level/, "#{@apptmp}/sample_project/config/database.rb")
    end

    it 'should properly generate for thin' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=thin') }
      assert_match_in_file(/# Server requirements\ngem 'thin'\n/, "#{@apptmp}/sample_project/Gemfile")
    end

    {
      %w[--server=mongrel] => 'mongrel', %w[--server=spider-gazelle] => 'spider-gazelle', %w[--server=trinidad] => 'trinidad',
      %w[--server=Mongrel] => 'Mongrel', %w[--server=spider_gazelle] => 'spider_gazelle', %w[-s mongrel] => 'mongrel'
    }.each do |option, server|
      it "should stop naming the supported servers for #{option.join(' ')}" do
        stop = nil
        _, err = capture_io { stop = assert_raises(SystemExit) { generate(:project, 'sample_project', "--root=#{@apptmp}", *option) } }
        assert_equal 1, stop.status
        assert_match(/\AThe #{server} server was removed from Padrino; use one of .*\bwebrick\b.*\n\z/, err)
        assert_no_dir_exists("#{@apptmp}/sample_project")
      end
    end

    %w[unicorn Puma bad'gem].push('').each do |server|
      it "should stop naming the supported servers for unknown --server=#{server}" do
        stop = nil
        _, err = capture_io { stop = assert_raises(SystemExit) { generate(:project, 'sample_project', "--root=#{@apptmp}", "--server=#{server}") } }
        assert_equal 1, stop.status
        assert_match(/Unknown server '#{Regexp.escape(server)}'; use one of #{Padrino::SERVERS.join(', ')}\./, err)
        assert_no_dir_exists("#{@apptmp}/sample_project")
      end
    end
  end

  describe 'the generator for orm components' do
    describe 'for sequel' do
      it 'should properly generate default' do
        @app.send(:undef, :setup_orm) if @app.respond_to?(:setup_orm)
        out, = capture_io { generate(:project, 'project.com', "--root=#{@apptmp}", '--orm=sequel', '--script=none') }
        assert_match(/applying.*?sequel.*?orm/, out)
        assert_match_in_file(/gem 'sequel'/, "#{@apptmp}/project.com/Gemfile")
        assert_match_in_file(/gem 'sqlite3'/, "#{@apptmp}/project.com/Gemfile")
        assert_match_in_file(/Sequel.connect/, "#{@apptmp}/project.com/config/database.rb")
        assert_match_in_file(%r{sqlite://}, "#{@apptmp}/project.com/config/database.rb")
        assert_match_in_file(/project_com/, "#{@apptmp}/project.com/config/database.rb")
      end

      it 'should properly generate mysql (default to mysql2)' do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=sequel', '--adapter=mysql') }
        assert_match_in_file(/gem 'mysql2'/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(%r{"mysql2://}, "#{@apptmp}/sample_project/config/database.rb")
        assert_match_in_file(/sample_project_development/, "#{@apptmp}/sample_project/config/database.rb")
      end

      it 'should properly generate mysql2' do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=sequel', '--adapter=mysql2') }
        assert_match_in_file(/gem 'mysql2'/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(%r{"mysql2://}, "#{@apptmp}/sample_project/config/database.rb")
        assert_match_in_file(/sample_project_development/, "#{@apptmp}/sample_project/config/database.rb")
      end

      it 'should properly generate trilogy' do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=sequel', '--adapter=trilogy') }
        assert_match_in_file(/gem 'trilogy'/, "#{@apptmp}/sample_project/Gemfile")
        assert_no_match_in_file(/gem 'mysql/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(%r{"trilogy://root@127.0.0.1/sample_project_development"}, "#{@apptmp}/sample_project/config/database.rb")
        assert_equal 'trilogy', YAML.load_file("#{@apptmp}/sample_project/.components")[:adapter]
      end

      it 'should properly generate sqlite3' do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=sequel', '--adapter=sqlite') }
        assert_match_in_file(/gem 'sqlite3'/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(%r{sqlite://}, "#{@apptmp}/sample_project/config/database.rb")
        assert_match_in_file(/sample_project_development/, "#{@apptmp}/sample_project/config/database.rb")
      end

      it 'should properly generate postgres' do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=sequel', '--adapter=postgres') }
        assert_match_in_file(/gem 'pg'/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(%r{"postgres://}, "#{@apptmp}/sample_project/config/database.rb")
        assert_match_in_file(/sample_project_development/, "#{@apptmp}/sample_project/config/database.rb")
      end

      # Sequel tests a new connection by default, so a missing database would fail the boot
      # before sq:create could create it.
      %w[postgres mysql2 trilogy sqlite].each do |adapter|
        it "should not test the #{adapter} connection at boot" do
          capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=sequel', "--adapter=#{adapter}") }
          require 'sequel'
          connections = []
          Sequel.stubs(:connect).with { |_url, options| connections << options }
          Object.new.tap { |config| def config.logger; end }.instance_eval(File.read("#{@apptmp}/sample_project/config/database.rb"))
          assert_equal 1, connections.size
          assert_equal({ test: false }, connections.first.slice(:test))
        end
      end

      it 'should connect to DATABASE_URL in production only' do
        require 'sequel'
        previous = ENV.delete('DATABASE_URL')
        urls = []
        Sequel.stubs(:connect).with { |url, _options| urls << url }
        connect = lambda do |adapter, env|
          Padrino.stubs(:env).returns(env)
          Object.new.tap { |config| def config.logger; end }.instance_eval(File.read("#{@apptmp}/#{adapter}/config/database.rb"))
          urls.last
        end
        %w[postgres mysql2 trilogy sqlite].each do |adapter|
          capture_io { generate(:project, adapter, "--root=#{@apptmp}", '--orm=sequel', "--adapter=#{adapter}") }
          ENV.delete('DATABASE_URL')
          assert_match(/#{adapter}_production/, connect.call(adapter, :production))
          ENV['DATABASE_URL'] = 'postgres://db.example.com/shop'
          assert_equal 'postgres://db.example.com/shop', connect.call(adapter, :production)
          assert_match(/#{adapter}_development/, connect.call(adapter, :development))
          assert_match(/#{adapter}_test/, connect.call(adapter, :test))
        end
      ensure
        ENV['DATABASE_URL'] = previous
      end
    end

    describe 'for activerecord' do
      it 'should properly generate default' do
        out, = capture_io { generate(:project, 'project.com', "--root=#{@apptmp}", '--orm=activerecord', '--script=none') }
        assert_match(/applying.*?activerecord.*?orm/, out)
        assert_match_in_file(/gem 'activerecord', '>= 6.0', require: 'active_record'/, "#{@apptmp}/project.com/Gemfile")
        assert_match_in_file(/gem 'sqlite3'/, "#{@apptmp}/project.com/Gemfile")
        assert_match_in_file(/^ActiveRecord::Base\.establish_connection\(Padrino\.env\)$/, "#{@apptmp}/project.com/config/database.rb")
        assert_no_match_in_file(/ActiveRecord::VERSION/, "#{@apptmp}/project.com/config/database.rb")
        assert_match_in_file(/project_com/, "#{@apptmp}/project.com/config/database.rb")
      end

      it 'should properly generate mysql (default to mysql2)' do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=activerecord', '--adapter=mysql') }
        assert_match_in_file(/gem 'mysql2'/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(/sample_project_development/, "#{@apptmp}/sample_project/config/database.rb")
        assert_match_in_file(/adapter:   'mysql2'/, "#{@apptmp}/sample_project/config/database.rb")
      end

      it 'should properly generate mysql2' do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=activerecord', '--adapter=mysql2') }
        assert_match_in_file(/gem 'mysql2'/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(/sample_project_development/, "#{@apptmp}/sample_project/config/database.rb")
        assert_match_in_file(/adapter:   'mysql2'/, "#{@apptmp}/sample_project/config/database.rb")
      end

      # Active Record added the trilogy adapter in 7.1.
      it 'should properly generate trilogy' do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=activerecord', '--adapter=trilogy') }
        assert_match_in_file(/gem 'trilogy'/, "#{@apptmp}/sample_project/Gemfile")
        assert_no_match_in_file(/gem 'mysql/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(/gem 'activerecord', '>= 7.1', require: 'active_record'/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(/adapter:   'trilogy'/, "#{@apptmp}/sample_project/config/database.rb")
        assert_match_in_file(/sample_project_development/, "#{@apptmp}/sample_project/config/database.rb")
        assert_match_in_file(/^ *host:      '127.0.0.1'$/, "#{@apptmp}/sample_project/config/database.rb")
        assert_no_match_in_file(/^ *socket:/, "#{@apptmp}/sample_project/config/database.rb")
        assert_equal 'trilogy', YAML.load_file("#{@apptmp}/sample_project/.components")[:adapter]
      end

      it 'should properly generate sqlite3' do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=activerecord', '--adapter=sqlite') }
        assert_match_in_file(/gem 'sqlite3'/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(/sample_project_development.db/, "#{@apptmp}/sample_project/config/database.rb")
        assert_match_in_file(/adapter: 'sqlite3'/, "#{@apptmp}/sample_project/config/database.rb")
      end

      it 'should properly generate postgres' do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=activerecord', '--adapter=postgres') }
        assert_match_in_file(/gem 'pg'$/, "#{@apptmp}/sample_project/Gemfile")
        assert_match_in_file(/sample_project_development/, "#{@apptmp}/sample_project/config/database.rb")
        assert_match_in_file(/adapter:   'postgresql'/, "#{@apptmp}/sample_project/config/database.rb")
      end
    end

    it 'should properly generate for mongoid' do
      out, = capture_io { generate(:project, 'project.com', "--root=#{@apptmp}", '--orm=mongoid', '--script=none') }
      assert_match(/applying.*?mongoid.*?orm/, out)
      assert_match_in_file(/^gem 'mongoid', '>= 7\.0'$/, "#{@apptmp}/project.com/Gemfile")
      assert_match_in_file(/^Mongoid::Config\.load_configuration clients: database_settings$/, "#{@apptmp}/project.com/config/database.rb")
      assert_no_match_in_file(/Mongoid::Config\.sessions|Mongoid::VERSION/, "#{@apptmp}/project.com/config/database.rb")
    end

    it 'should set a process-wide default time zone for mongoid' do
      capture_io { generate(:project, 'project.com', "--root=#{@apptmp}", '--orm=mongoid', '--script=none') }
      database = File.read("#{@apptmp}/project.com/config/database.rb")
      assert_equal 1, database.scan(/^Time\.zone_default \|\|= Time\.find_zone!\('UTC'\)$/).size
    end
  end

  describe 'an invalid component option' do
    # Returns what the generator printed on stderr; it must stop with status 1, without prompting again.
    def generate_at_end_of_input(*params)
      Thor::LineEditor.stubs(:readline).returns(nil).then.raises(RuntimeError, 'prompted again at end of input')
      stop = nil
      _, err = Timeout.timeout(30) do
        capture_io { stop = assert_raises(SystemExit) { generate(:project, 'sample_project', "--root=#{@apptmp}", *params) } }
      end
      assert_equal 1, stop.status
      err
    end

    %w[bogus ohm].each do |orm|
      it "should stop with the valid choices at the end of input for --orm=#{orm}" do
        assert_match(/No input left to choose a valid --orm; pass one of: .*\bsequel\b/, generate_at_end_of_input("--orm=#{orm}"))
        assert_no_dir_exists("#{@apptmp}/sample_project")
      end
    end

    {
      '--script=dojo' => /The dojo script component was removed from Padrino; use ujs \(no dependencies\), htmx or jquery instead\./,
      '--script=mootools' => /The mootools script component was removed from Padrino; use ujs \(no dependencies\), htmx or jquery instead\./,
      '--script=prototype' => /The prototype script component was removed from Padrino; use ujs \(no dependencies\), htmx or jquery instead\./,
      '--orm=minirecord' => /The minirecord orm component was removed from Padrino; use activerecord or sequel instead\./,
      '--orm=dynamoid' => /The dynamoid orm component was removed from Padrino; use activerecord or sequel instead\./,
      '--stylesheet=less' => /The less stylesheet component was removed from Padrino; use sass, scss or tailwind instead\./
    }.each do |option, message|
      it "should stop naming the replacement for the removed component in #{option} without asking" do
        assert_match(message, generate_at_end_of_input(option))
        assert_no_dir_exists("#{@apptmp}/sample_project")
      end
    end

    it 'should name the replacement for a removed component typed at the prompt and ask again' do
      Thor::LineEditor.stubs(:readline).returns('dojo').then.returns('jquery')
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=foo') }
      assert_match(/The dojo script component was removed from Padrino; use ujs \(no dependencies\), htmx or jquery instead\./, out)
      assert_equal 'jquery', YAML.load_file("#{@apptmp}/sample_project/.components")[:script]
    end

    %w[sequel activerecord].each do |orm|
      it "should stop with the valid #{orm} adapters at the end of input" do
        err = generate_at_end_of_input("--orm=#{orm}", '--adapter=bogus')
        assert_match(/No input left to choose a valid --adapter; pass one of: mysql, mysql2, trilogy, postgres, sqlite/, err)
      end
    end

    { '--test=bacon' => 'The bacon test component was removed from Padrino; use minitest or rspec instead.',
      '--test=shoulda' => 'The shoulda test component was removed from Padrino; use minitest or testunit instead.',
      '--adapter=mysql-gem' => 'The mysql-gem adapter was removed from Padrino; use mysql2 or trilogy instead.' }.each do |option, message|
      it "should stop without asking or writing anything for the removed #{option}" do
        Thor::LineEditor.stubs(:readline).raises(RuntimeError, 'prompted for a removed choice')
        _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=sequel', option) }.status }
        assert_equal message, err.strip
        assert_no_dir_exists("#{@apptmp}/sample_project")
      end
    end

    it 'should name the replacement for a removed adapter typed at the prompt and ask again' do
      Thor::LineEditor.stubs(:readline).returns('mysql-gem').then.returns('sqlite')
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=sequel', '--adapter=foo', '--script=none') }
      assert_match(/The mysql-gem adapter was removed from Padrino; use mysql2 or trilogy instead\./, out)
      assert_equal 'sqlite', YAML.load_file("#{@apptmp}/sample_project/.components")[:adapter]
    end

    it 'should name the replacement for a removed test component typed at the prompt and ask again' do
      Thor::LineEditor.stubs(:readline).returns('bacon').then.returns('minitest')
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=foo') }
      assert_match(/The bacon test component was removed from Padrino; use minitest or rspec instead\./, out)
      assert_equal 'minitest', YAML.load_file("#{@apptmp}/sample_project/.components")[:test]
    end

    it 'should re-ask after an invalid adapter and name the answer given' do
      Thor::LineEditor.stubs(:readline).returns('nope').then.returns('sqlite')
      out, = capture_io { Timeout.timeout(30) { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=sequel', '--adapter=bogus') } }
      assert_match(/--adapter 'nope' is not available/, out)
      assert_match_in_file(%r{sqlite://}, "#{@apptmp}/sample_project/config/database.rb")
    end

    %w[--orm=bogus --renderer=bogus --test=bogus --stylesheet=bogus --adapter=bogus].each do |option|
      it "should write nothing when #{option} has no valid answer at the end of input" do
        generate_at_end_of_input('--orm=sequel', '--test=minitest', option)
        assert_no_dir_exists("#{@apptmp}/sample_project")
      end
    end

    it 'should write nothing for an invalid choice in a tiny project at the end of input' do
      generate_at_end_of_input('--tiny', '--renderer=bogus')
      assert_no_dir_exists("#{@apptmp}/sample_project")
    end

    it 'should ask for a valid choice before writing the project' do
      project = "#{@apptmp}/sample_project"
      Thor::LineEditor.stubs(:readline).with { refute File.exist?(project); true }.returns('haml')
      capture_io { Timeout.timeout(30) { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=sequel', '--renderer=bogus') } }
      assert_match_in_file(/Sequel.connect/, "#{project}/config/database.rb")
      assert_match_in_file(/gem 'haml'/, "#{project}/Gemfile")
      assert_equal 'haml', YAML.load_file("#{project}/.components")[:renderer]
    end

    it 'should ask for a valid adapter before writing the project' do
      project = "#{@apptmp}/sample_project"
      Thor::LineEditor.stubs(:readline).with { refute File.exist?(project); true }.returns('postgres')
      capture_io { Timeout.timeout(30) { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=activerecord', '--adapter=bogus') } }
      assert_match_in_file(/gem 'pg'/, "#{project}/Gemfile")
    end

    it 'should re-ask after an invalid answer and take a piped one' do
      Thor::LineEditor.stubs(:readline).returns('bogus2').then.returns('sequel')
      capture_io { Timeout.timeout(30) { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=bogus') } }
      assert_match_in_file(/Sequel.connect/, "#{@apptmp}/sample_project/config/database.rb")
    end

    it 'should still ask for a valid choice' do
      Thor::LineEditor.stubs(:readline).returns('sequel')
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=bogus') }
      assert_match_in_file(/Sequel.connect/, "#{@apptmp}/sample_project/config/database.rb")
      assert_match_in_file(/PadrinoTasks\.use\(:database\)/, "#{@apptmp}/sample_project/Rakefile")
      assert_match_in_file(/PadrinoTasks\.use\(:sequel\)/, "#{@apptmp}/sample_project/Rakefile")
      assert_no_match_in_file(/PadrinoTasks\.use\(:bogus\)/, "#{@apptmp}/sample_project/Rakefile")
    end

    it 'should omit database tasks from Rakefile when --orm is corrected to none at the prompt' do
      Thor::LineEditor.stubs(:readline).returns('none')
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=bogus') }
      assert_no_match_in_file(/PadrinoTasks\.use\(:database\)/, "#{@apptmp}/sample_project/Rakefile")
      assert_no_match_in_file(/PadrinoTasks\.use\(:bogus\)/, "#{@apptmp}/sample_project/Rakefile")
      assert_no_match_in_file(/PadrinoTasks\.use\(:none\)/, "#{@apptmp}/sample_project/Rakefile")
    end
  end

  describe 'the generator for renderer component' do
    it 'should properly generate for erb' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--renderer=erb', '--script=none') }
      assert_match(/applying.*?erb.*?renderer/, out)
      assert_match_in_file(/gem 'erubi'/, "#{@apptmp}/sample_project/Gemfile")
    end

    it 'should properly generate for haml' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--renderer=haml', '--script=none') }
      assert_match(/applying.*?haml.*?renderer/, out)
      assert_match_in_file(/gem 'haml'/, "#{@apptmp}/sample_project/Gemfile")
    end

    it 'should properly generate for liquid' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--renderer=liquid', '--script=none') }
      assert_match(/applying.*?liquid.*?renderer/, out)
      assert_match_in_file(/gem 'liquid'/, "#{@apptmp}/sample_project/Gemfile")
    end

    it 'should require a liquid that Tilt renders with, and not liquify' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--renderer=liquid', '--script=none') }
      gemfile = File.read("#{@apptmp}/sample_project/Gemfile")
      requirement = gemfile[/^gem 'liquid', '([^']+)'/, 1]
      require 'tilt/liquid'
      assert Gem::Requirement.new(requirement).satisfied_by?(Gem::Version.new(Liquid::VERSION)), "liquid #{Liquid::VERSION} is outside #{requirement}"
      assert_equal 'Hello PADRINO', Tilt::LiquidTemplate.new { 'Hello {{ name | upcase }}' }.render(nil, name: 'padrino')
      refute_match(/gem 'liquify'/, gemfile)
    end

    it 'should properly generate for slim' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--renderer=slim', '--script=none') }
      assert_match(/applying.*?slim.*?renderer/, out)
      assert_match_in_file(/gem 'slim'/, "#{@apptmp}/sample_project/Gemfile")
    end
  end

  describe 'the generator for script component' do
    it 'should properly generate for jquery' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=jquery') }
      assert_match(/applying.*?jquery.*?script/, out)
      assert_file_exists("#{@apptmp}/sample_project/public/javascripts/jquery.js")
      assert_file_exists("#{@apptmp}/sample_project/public/javascripts/jquery-ujs.js")
      assert_file_exists("#{@apptmp}/sample_project/public/javascripts/application.js")
    end

    it 'should generate jquery with the -s alias' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-s', 'jquery') }
      assert_file_exists("#{@apptmp}/sample_project/public/javascripts/jquery.js")
      assert_no_match_in_file(/gem 'jquery'/, "#{@apptmp}/sample_project/Gemfile")
    end

    it 'should point -s with a server name at --server instead of prompting' do
      Padrino::Generators::Project.any_instance.stubs(:ask).raises('prompted for a script')
      stop = nil
      _, err = capture_io { stop = assert_raises(SystemExit) { generate(:project, 'sample_project', "--root=#{@apptmp}", '-s', 'puma') } }
      assert_equal 1, stop.status
      assert_match(/--server=puma/, err)
      assert_no_dir_exists("#{@apptmp}/sample_project")
    end

    it 'should stop with a message when the project constant already exists' do
      stop = nil
      _, err = capture_io { stop = assert_raises(SystemExit) { generate(:project, 'kernel', "--root=#{@apptmp}") } }
      assert_equal 1, stop.status
      assert_match(/Constant `Kernel` already exists/, err)
      assert_no_dir_exists("#{@apptmp}/kernel")
    end

    it 'should properly generate for ujs without fetching anything' do
      WebMock.reset_executed_requests!
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=ujs') }
      assert_match(/applying.*?ujs.*?script/, out)
      assert_match(/csrf_meta_tags/, out)
      assert_match_in_file(/data-method/, "#{@apptmp}/sample_project/public/javascripts/ujs.js")
      assert_file_exists("#{@apptmp}/sample_project/public/javascripts/application.js")
      assert_no_file_exists("#{@apptmp}/sample_project/public/javascripts/jquery.js")
      assert_equal 'ujs', YAML.load_file("#{@apptmp}/sample_project/.components")[:script]
      WebMock::API.assert_not_requested(:get, /padrino-static/)
    end

    # CI has no JavaScript runtime, so this only ties the script to the helpers' output. It proves no behaviour.
    it 'should install a ujs script that reads what the helpers emit' do
      view = Class.new do
        include Padrino::Helpers::OutputHelpers
        include Padrino::Helpers::TagHelpers
        include Padrino::Helpers::AssetTagHelpers
        include Padrino::Helpers::FormHelpers

        def session
          @session ||= {}
        end
      end.new
      link = view.link_to('x', '/x', method: :delete, confirm: 'Sure?', remote: true)
      attributes = link.scan(/data-[a-z]+/)
      assert_equal %w[data-confirm data-method data-remote], attributes.sort
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=ujs') }
      code = File.read("#{@apptmp}/sample_project/public/javascripts/ujs.js").sub(%r{\A/\*.*?\*/}m, '').gsub(%r{^\s*//.*$}, '')
      assert_includes code, 'a[data-confirm], a[data-remote="true"], a[data-method]'
      attributes.each { |attribute| assert_includes code, "getAttribute('#{attribute}')" }
      view.csrf_meta_tags.scan(/name="([^"]+)"/).flatten.each { |name| assert_includes code, "meta('#{name}')" }
    end

    it 'should generate ujs in a tiny project' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=ujs', '--tiny') }
      assert_match_in_file(/data-method/, "#{@apptmp}/sample_project/public/javascripts/ujs.js")
      assert_equal 'ujs', YAML.load_file("#{@apptmp}/sample_project/.components")[:script]
    end

    it 'should properly generate for vite' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=vite') }
      assert_match(/applying.*?vite.*?script/, out)
      assert_match(/vite_javascript_tag 'application'/, out)
      assert_match(/Run `npm install`/, out)
      assert_match(/<%= vite_client_tag %>/, out)
      assert_match_in_file(/gem 'vite_padrino', '~> 3.0'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/^gem 'activesupport', '>= 6.0'$/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(%r{^Bundler\.require\(:default, RACK_ENV\)\nrequire 'active_support/core_ext/object/try'}, "#{@apptmp}/sample_project/config/boot.rb")
      assert_match_in_file(/register VitePadrino/, "#{@apptmp}/sample_project/app/app.rb")
      assert_match_in_file(/"publicOutputDir": "vite-dev"/, "#{@apptmp}/sample_project/config/vite.json")
      assert_match_in_file(/RubyPlugin\(\)/, "#{@apptmp}/sample_project/vite.config.ts")
      assert_match_in_file(/"vite-plugin-ruby"/, "#{@apptmp}/sample_project/package.json")
      assert_equal "web: bundle exec padrino start\nvite: bundle exec vite dev\n", File.read("#{@apptmp}/sample_project/Procfile.dev")
      assert_match_in_file(/ViteRuby.install_tasks/, "#{@apptmp}/sample_project/Rakefile")
      assert_match_in_file(%r{/public/vite\*}, "#{@apptmp}/sample_project/.gitignore")
      assert_file_exists("#{@apptmp}/sample_project/app/frontend/entrypoints/application.js")
    end
  end

  describe 'the generator for test component' do
    it 'should properly generate for rspec' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=rspec', '--script=none') }
      assert_match(/applying.*?rspec.*?test/, out)
      assert_match_in_file(/gem 'rack-test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(%r{require: 'rack/test'}, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/group: 'test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/gem 'rspec'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/RACK_ENV = 'test' unless defined\?\(RACK_ENV\)/, "#{@apptmp}/sample_project/spec/spec_helper.rb")
      assert_match_in_file(/RSpec.configure/, "#{@apptmp}/sample_project/spec/spec_helper.rb")
      assert_match_in_file(%r{mounted_apps\.each .*require_dependencies\(File\.join\(app\.app_root, '\{helpers\.rb,helpers/\*\*/\*\.rb\}'\)\)}, "#{@apptmp}/sample_project/spec/spec_helper.rb")
      assert_file_exists("#{@apptmp}/sample_project/spec/spec.rake")
      assert_match_in_file(/RSpec::Core::RakeTask\.new\("spec:\#/, "#{@apptmp}/sample_project/spec/spec.rake")
      assert_match_in_file(/task 'spec' => spec_tasks/, "#{@apptmp}/sample_project/spec/spec.rake")
    end

    it 'should properly generate for minitest' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=minitest', '--script=none') }
      assert_match(/applying.*?minitest.*?test/, out)
      assert_match_in_file(/gem 'rack-test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(%r{require: 'rack/test'}, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/group: 'test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/gem 'minitest'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/include Rack::Test::Methods/, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_match_in_file(/RACK_ENV = 'test' unless defined\?\(RACK_ENV\)/, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_match_in_file(/^class Minitest::Test$/, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_match_in_file(%r{mounted_apps\.each .*require_dependencies\(File\.join\(app\.app_root, '\{helpers\.rb,helpers/\*\*/\*\.rb\}'\)\)}, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_match_in_file(/SampleProject::App\.tap/, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_file_exists("#{@apptmp}/sample_project/test/test.rake")
      assert_match_in_file(/Rake::TestTask\.new\("test:\#/, "#{@apptmp}/sample_project/test/test.rake")
      assert_match_in_file(/task 'test' => test_tasks/, "#{@apptmp}/sample_project/test/test.rake")
    end # minitest

    it 'should properly generate for cucumber' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=cucumber', '--script=none') }
      assert_match(/applying.*?cucumber.*?test/, out)
      assert_match_in_file(/gem 'rack-test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(%r{require: 'rack/test'}, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/group: 'test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/gem 'rspec'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/gem 'cucumber'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/RACK_ENV = 'test' unless defined\?\(RACK_ENV\)/, "#{@apptmp}/sample_project/spec/spec_helper.rb")
      assert_match_in_file(/RACK_ENV = 'test' unless defined\?\(RACK_ENV\)/, "#{@apptmp}/sample_project/features/support/env.rb")
      assert_match_in_file(/gem 'capybara'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/RSpec.configure/, "#{@apptmp}/sample_project/spec/spec_helper.rb")
      assert_match_in_file(/Capybara.app = /, "#{@apptmp}/sample_project/features/support/env.rb")
      assert_match_in_file(%r{mounted_apps\.each .*require_dependencies\(File\.join\(app\.app_root, '\{helpers\.rb,helpers/\*\*/\*\.rb\}'\)\)}, "#{@apptmp}/sample_project/features/support/env.rb")
      assert_match_in_file(/World\(Cucumber::Web::URLs\)/, "#{@apptmp}/sample_project/features/support/url.rb")
      assert_file_exists("#{@apptmp}/sample_project/spec/spec.rake")
      assert_match_in_file(/RSpec::Core::RakeTask\.new\("spec:\#/, "#{@apptmp}/sample_project/spec/spec.rake")
      assert_match_in_file(/task 'spec' => spec_tasks/, "#{@apptmp}/sample_project/spec/spec.rake")
      assert_file_exists("#{@apptmp}/sample_project/features/support/env.rb")
      assert_file_exists("#{@apptmp}/sample_project/features/add.feature")
      assert_file_exists("#{@apptmp}/sample_project/features/step_definitions/add_steps.rb")
    end

    it 'should generate cucumber profiles that current and older cucumbers accept' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=cucumber', '--script=none') }
      yml = File.read("#{@apptmp}/sample_project/cucumber.yml")
      profiles = lambda do |version|
        # cucumber reads cucumber.yml through ERB, then YAML, then splits each profile like a shell
        scope = Module.new
        scope.const_set(:Cucumber, Module.new)
        scope::Cucumber.const_set(:VERSION, version)
        YAML.safe_load(ERB.new(yml, trim_mode: '%').result(scope.module_eval('binding', __FILE__, __LINE__))).transform_values { |args| Shellwords.split(args) }
      end
      assert_equal ['--tags', 'not @wip', 'features'], profiles.call('12.0.0')['default']
      assert_equal ['--tags', 'not @wip', '--format', 'html', '--out=features_report.html', 'features'], profiles.call('12.0.0')['html_report']
      assert_equal ['--strict', '--tags', 'not @wip', 'features'], profiles.call('9.2.1')['default']
      assert_equal ['--strict', '--tags', 'not @wip', '--format', 'html', '--out=features_report.html', 'features'], profiles.call('11.1.1')['html_report']
      assert_match_in_file(/gem 'cucumber', '>= 3.0'/, "#{@apptmp}/sample_project/Gemfile")
    end

    it 'should test the whole --lean project with cucumber until it has its app' do
      capture_io { generate(:project, 'sample_project', '--lean', "--root=#{@apptmp}", '--test=cucumber', '--script=none') }
      tested = File.read("#{@apptmp}/sample_project/features/support/env.rb")[/^Capybara\.app = (.*)$/, 1]
      Padrino.stubs(:application).returns(:all_apps)
      assert_equal :all_apps, Object.class_eval(tested)
      Object.const_set(:SampleProject, Module.new).const_set(:App, :the_app)
      assert_equal :the_app, Object.class_eval(tested)
    ensure
      Object.send(:remove_const, :SampleProject) if Object.const_defined?(:SampleProject, false)
    end

    it 'should resolve cucumber url helpers across mounted apps when Capybara.app is Padrino.application' do
      capture_io { generate(:project, 'sample_project', '--lean', "--root=#{@apptmp}", '--test=cucumber', '--script=none') }
      url_code = File.read("#{@apptmp}/sample_project/features/support/url.rb")

      capybara = Module.new do
        class << self
          attr_accessor :app
        end
      end
      had_capybara = Object.const_defined?(:Capybara, false)
      saved_capybara = Object.const_get(:Capybara) if had_capybara
      Object.send(:remove_const, :Capybara) if had_capybara
      Object.const_set(:Capybara, capybara)

      had_cucumber = Object.const_defined?(:Cucumber, false)
      saved_cucumber = Object.const_get(:Cucumber) if had_cucumber
      Object.send(:remove_const, :Cucumber) if had_cucumber

      world_mods = []
      loader = Object.new
      loader.stubs(:World).with { |mod| world_mods << mod; true }
      loader.instance_eval(url_code, 'features/support/url.rb')

      world = Object.new
      world_mods.each { |mod| world.extend(mod) }

      admin = Class.new(Padrino::Application)
      admin.controllers(:posts) { get(:index) { 'admin posts' }; get(:show, map: '/post/:slug') { 'admin post' } }
      admin.get(:sessions) { 'sign in' }
      main = Class.new(Padrino::Application)
      main.controllers(:posts) { get(:index) { 'posts' }; get(:show, map: '/post/:id') { 'post' } }
      main.get(:broken) { 'broken' }
      main.singleton_class.prepend(Module.new { def url_for(*names); names == %i[broken] ? raise(KeyError, 'in the app') : super; end })
      mounted = { '/files' => Class.new(Sinatra::Base), '/admin' => admin, '/' => main }.map do |path, app|
        app.set :uri_root, path
        Struct.new(:app_obj, :uri_root).new(app, path)
      end
      Padrino.stubs(:mounted_apps).returns(mounted)

      capybara.app = Padrino::Router.new
      assert_equal '/posts', world.url(:posts, :index)
      assert_equal 'http://www.example.com/posts', world.absolute_url_for(:posts, :index)
      assert_equal '/admin/sessions', world.url_for(:sessions)
      assert_equal 'http://www.example.com/admin/sessions', world.absolute_url(:sessions)
      assert_equal '/post/1', world.url(:posts, :show, id: 1)
      assert_equal '/admin/post/a', world.url(:posts, :show, slug: 'a')
      assert_raises(Mustermann::ExpandError) { world.url(:posts, :show) }
      assert_raises(Padrino::Routing::UnrecognizedException) { world.url(:missing, :route) }
      assert_raises(KeyError) { world.url(:broken) }

      capybara.app = admin
      assert_equal '/admin/posts', world.url_for(:posts, :index)
      assert_equal 'http://www.example.com/admin/posts', world.absolute_url_for(:posts, :index)
    ensure
      Object.send(:remove_const, :Capybara) if Object.const_defined?(:Capybara, false)
      Object.const_set(:Capybara, saved_capybara) if had_capybara
      Object.send(:remove_const, :Cucumber) if Object.const_defined?(:Cucumber, false)
      Object.const_set(:Cucumber, saved_cucumber) if had_cucumber
    end
  end

  describe 'the generator for stylesheet component' do
    %w[sass scss].each do |stylesheet|
      it "should set up Dart Sass with build and watch tasks for #{stylesheet}" do
        out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--renderer=haml', '--script=none', "--stylesheet=#{stylesheet}") }
        project = "#{@apptmp}/sample_project"
        assert_match_in_file(/^gem 'sass-embedded', '~> 1\.63', require: false$/, "#{project}/Gemfile")
        assert_no_match_in_file(/^gem 'sass'/, "#{project}/Gemfile")
        assert_no_match_in_file(/Initializer/, "#{project}/app/app.rb")
        assert_no_file_exists("#{project}/config/initializers/#{stylesheet}.rb")
        assert_dir_exists("#{project}/app/stylesheets")
        assert_equal "web: bundle exec padrino start\ncss: bundle exec rake sass:watch\n", File.read("#{project}/Procfile.dev")
        assert_match(%r{Run `bundle exec rake sass:build` to compile app/stylesheets into public/stylesheets \(or run Procfile\.dev to rebuild on change\)\.}, out)
      end
    end

    # Runs tasks/sass.rake in the project with a stand-in for the sass-embedded gem, which isn't in Padrino's bundle:
    # its sass executable records the directory and arguments it runs with and exits with the given status.
    def run_sass_task(project, task, status = 0)
      gems = "#{@apptmp}/gems"
      exe = "#{gems}/gems/sass-embedded-1.63.1/exe"
      FileUtils.mkdir_p(["#{gems}/specifications", exe])
      spec = Gem::Specification.new do |s|
        s.name = 'sass-embedded'
        s.version = '1.63.1'
        s.summary = 'Stand-in'
        s.bindir = 'exe'
        s.executables = ['sass']
      end
      File.write("#{gems}/specifications/sass-embedded-1.63.1.gemspec", spec.to_ruby)
      File.write("#{exe}/sass", "require 'json'\nFile.open(ENV['SASS_LOG'], 'a') { |log| log.puts(JSON.generate([Dir.pwd, *ARGV])) }\nexit Integer(ENV['SASS_STATUS'])\n")
      log = "#{@apptmp}/sass.log"
      File.write(log, '')
      rake = Gem.loaded_specs.fetch('rake').full_require_paths.map { |path| "-I#{path}" }
      env = { 'GEM_HOME' => gems, 'GEM_PATH' => gems, 'SASS_LOG' => log, 'SASS_STATUS' => status.to_s }
      script = "require 'rake'; Rake.application.run(#{['-f', 'tasks/sass.rake', task].inspect})"
      out, result = Bundler.with_unbundled_env { Open3.capture2e(env, RbConfig.ruby, *rake, '-e', script, chdir: project) }
      [File.readlines(log).map { |line| JSON.parse(line) }, result, out]
    end

    it 'should build and watch app/stylesheets with the sass executable of sass-embedded' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--stylesheet=scss') }
      project = "#{@apptmp}/sample_project"
      args = %w[--no-source-map --load-path=app/stylesheets app/stylesheets:public/stylesheets]
      # A clone has no app/stylesheets until a stylesheet is added, since git drops empty directories.
      FileUtils.rm_rf("#{project}/app/stylesheets")
      { 'sass:build' => ['--no-error-css', *args], 'assets:precompile' => ['--no-error-css', *args], 'sass:watch' => ['--watch', *args] }.each do |task, expected|
        runs, result, out = run_sass_task(project, task)
        assert result.success?, out
        assert_equal [[File.realpath(project), *expected]], runs, task
      end
      assert_dir_exists("#{project}/app/stylesheets")
    end

    it 'should fail the sass build when Dart Sass reports an error' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--stylesheet=sass') }
      runs, result, out = run_sass_task("#{@apptmp}/sample_project", 'sass:build', 65)
      refute result.success?, out
      assert_match(/Command failed with status \(65\)/, out)
      assert_equal 1, runs.size
    end

    it 'should properly generate for tailwind' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--renderer=haml', '--script=none', '--stylesheet=tailwind') }
      assert_match(/rake tailwind:build/, out)
      assert_match(%r{layouts/application\.haml\):\n\s*= stylesheet_link_tag 'application'$}, out)
      assert_match_in_file(/gem 'tailwindcss-ruby', '~> 4.0'$/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/@import "tailwindcss";/, "#{@apptmp}/sample_project/app/stylesheets/application.css")
      assert_match_in_file(/task :build.*task :watch/m, "#{@apptmp}/sample_project/tasks/tailwind.rake")
      assert_match_in_file(/namespace :assets do\n\s*task precompile: 'tailwind:build'$/, "#{@apptmp}/sample_project/tasks/tailwind.rake")
      assert_match_in_file(/^web: bundle exec padrino start\ncss: bundle exec rake tailwind:watch$/, "#{@apptmp}/sample_project/Procfile.dev")
      assert_match_in_file(%r{^public/stylesheets/application\.css$}, "#{@apptmp}/sample_project/.gitignore")
    end

    it 'should print an erb link tag for tailwind with erb' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--renderer=erb', '--stylesheet=tailwind') }
      assert_match(%r{layouts/application\.erb\):\n\s*<%= stylesheet_link_tag 'application' %>$}, out)
    end
  end

  describe 'choices that need a newer Ruby' do
    {
      '--server=falcon' => 'The falcon server uses the falcon gem, which needs Ruby 3.0 or later; bundle install will fail on Ruby 2.7.8.',
      '--stylesheet=tailwind' => 'The tailwind stylesheet uses the tailwindcss-ruby gem, which needs Ruby 3.0 or later; bundle install will fail on Ruby 2.7.8.'
    }.each do |option, warning|
      it "should warn on Ruby 2.7 for #{option} and still generate the project" do
        Padrino::Generators::Project.any_instance.stubs(:running_ruby_version).returns('2.7.8')
        out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", option) }
        assert_includes out, warning
        assert_match(/is ready for development!/, out)
      end

      it "should not warn on Ruby 3.0 for #{option}" do
        Padrino::Generators::Project.any_instance.stubs(:running_ruby_version).returns('3.0.0')
        out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", option) }
        refute_match(/needs Ruby/, out)
      end
    end

    it 'should not warn on Ruby 2.7 for choices that support it' do
      Padrino::Generators::Project.any_instance.stubs(:running_ruby_version).returns('2.7.8')
      out, = capture_io do
        generate(:project, 'sample_project', "--root=#{@apptmp}", '--server=puma', '--stylesheet=sass', '--orm=sequel', '--renderer=haml', '--script=vite', '--test=rspec', '--mock=mocha')
      end
      refute_match(/needs Ruby/, out)
    end
  end

  describe 'tiny app skeleton generator for test component' do
    { 'minitest' => /skip "add some examples/, 'testunit' => /pend "add some examples/ }.each do |test, pending|
      it "should mark the tiny skeleton's #{test} placeholders pending, so a new project passes its own tests" do
        capture_io { generate(:project, 'sample_project', '--tiny', "--root=#{@apptmp}", "--test=#{test}") }
        %w[controllers/controllers_test.rb helpers/helpers_test.rb].each do |file|
          assert_match_in_file(pending, "#{@apptmp}/sample_project/test/app/#{file}")
        end
      end
    end

    %w[minitest rspec testunit].each do |test|
      it "should substitute every marker in the tiny skeleton's #{test} tests" do
        capture_io { generate(:project, 'sample_project', '--tiny', "--root=#{@apptmp}", "--test=#{test}") }
        dir = test == 'rspec' ? 'spec' : 'test'
        Dir["#{@apptmp}/sample_project/#{dir}/app/**/*.rb"].each { |file| assert_no_match_in_file(/![A-Z_]+!/, file) }
      end
    end

    it 'should properly generate for rspec' do
      capture_io { generate(:project, 'sample_project', '--tiny', "--root=#{@apptmp}", '--test=rspec') }
      assert_dir_exists("#{@apptmp}/sample_project/spec/")
      assert_file_exists("#{@apptmp}/sample_project/spec/app/controllers/controllers_spec.rb")
      assert_file_exists("#{@apptmp}/sample_project/spec/app/helpers/helpers_spec.rb")
      assert_match_in_file(%r{mounted_apps\.each .*require_dependencies\(File\.join\(app\.app_root, '\{helpers\.rb,helpers/\*\*/\*\.rb\}'\)\)}, "#{@apptmp}/sample_project/spec/spec_helper.rb")
      assert_match_in_file(/RSpec\.describe "Controller" do/, "#{@apptmp}/sample_project/spec/app/controllers/controllers_spec.rb")
      assert_match_in_file(%r{get "/"}, "#{@apptmp}/sample_project/spec/app/controllers/controllers_spec.rb")
      assert_match_in_file(/RSpec.describe "SampleProject::App::Helper" do/, "#{@apptmp}/sample_project/spec/app/helpers/helpers_spec.rb")
    end

    it 'should properly generate for cucumber' do
      capture_io { generate(:project, 'sample_project', '--tiny', "--root=#{@apptmp}", '--test=cucumber') }
      assert_dir_exists("#{@apptmp}/sample_project/spec/")
      assert_file_exists("#{@apptmp}/sample_project/spec/app/controllers/controllers_spec.rb")
      assert_file_exists("#{@apptmp}/sample_project/spec/app/helpers/helpers_spec.rb")
      assert_match_in_file(%r{mounted_apps\.each .*require_dependencies\(File\.join\(app\.app_root, '\{helpers\.rb,helpers/\*\*/\*\.rb\}'\)\)}, "#{@apptmp}/sample_project/spec/spec_helper.rb")
      assert_match_in_file(/describe "Controller" do/, "#{@apptmp}/sample_project/spec/app/controllers/controllers_spec.rb")
      assert_match_in_file(/describe "SampleProject::App::Helper" do/, "#{@apptmp}/sample_project/spec/app/helpers/helpers_spec.rb")
    end

    it 'should properly generate for minitest' do
      capture_io { generate(:project, 'sample_project', '--tiny', "--root=#{@apptmp}", '--test=minitest') }
      assert_dir_exists("#{@apptmp}/sample_project/test/")
      assert_file_exists("#{@apptmp}/sample_project/test/app/controllers/controllers_test.rb")
      assert_file_exists("#{@apptmp}/sample_project/test/app/helpers/helpers_test.rb")
      assert_match_in_file(%r{mounted_apps\.each .*require_dependencies\(File\.join\(app\.app_root, '\{helpers\.rb,helpers/\*\*/\*\.rb\}'\)\)}, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_match_in_file(/describe "Controller" do/, "#{@apptmp}/sample_project/test/app/controllers/controllers_test.rb")
      assert_match_in_file(/describe "SampleProject::App::Helper"/, "#{@apptmp}/sample_project/test/app/helpers/helpers_test.rb")
    end

    it 'should skip tiny test files when the project has no application' do
      capture_io { generate(:project, 'sample_project', '--tiny', '--lean', "--root=#{@apptmp}", '--test=rspec') }
      assert_no_file_exists("#{@apptmp}/sample_project/spec/app")
    end

    it 'should skip tiny test files when --test=none is passed explicitly' do
      capture_io { generate(:project, 'sample_project', '--tiny', "--root=#{@apptmp}", '--test=none') }
      assert_no_file_exists("#{@apptmp}/sample_project/test")
      assert_no_file_exists("#{@apptmp}/sample_project/spec")
    end

    it 'should skip tiny test files when the test component lacks one of the templates' do
      generator = Padrino::Generators::Project.new(['sample_project'], ['--tiny', "--root=#{@apptmp}"])
      generator.destination_root = "#{@apptmp}/sample_project"
      generator.instance_variable_set(:@_components, { test: 'custom' })
      generator.singleton_class.const_set(:CUSTOM_CONTROLLER_TEST, 'test')
      assert_nil generator.setup_test_files
      assert_no_file_exists("#{@apptmp}/sample_project/test")
      assert_no_file_exists("#{@apptmp}/sample_project/spec")
    end

    it 'should omit database tasks from Rakefile when --orm=none is passed explicitly' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--orm=none') }
      assert_no_match_in_file(/PadrinoTasks\.use\(:database\)/, "#{@apptmp}/sample_project/Rakefile")
      assert_no_match_in_file(/PadrinoTasks\.use\(:none\)/, "#{@apptmp}/sample_project/Rakefile")
    end

    it 'should properly generate for testunit' do
      out, = capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--test=testunit', '--script=none', '--tiny') }
      assert_match(/applying.*?testunit.*?test/, out)
      assert_match_in_file(/gem 'rack-test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(%r{require: 'rack/test'}, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/group: 'test'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/gem 'test-unit'/, "#{@apptmp}/sample_project/Gemfile")
      assert_match_in_file(/RACK_ENV = 'test' unless defined\?\(RACK_ENV\)/, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_file_exists("#{@apptmp}/sample_project/test/test.rake")
      assert_match_in_file(/task 'test' => test_tasks/, "#{@apptmp}/sample_project/test/test.rake")
      assert_match_in_file(%r{mounted_apps\.each .*require_dependencies\(File\.join\(app\.app_root, '\{helpers\.rb,helpers/\*\*/\*\.rb\}'\)\)}, "#{@apptmp}/sample_project/test/test_config.rb")
      assert_match_in_file(/class ControllerTest < Test::Unit::TestCase/, "#{@apptmp}/sample_project/test/app/controllers/controllers_test.rb")
      assert_match_in_file(/class SampleProject::App::HelperTest < Test::Unit::TestCase/, "#{@apptmp}/sample_project/test/app/helpers/helpers_test.rb")
    end
  end
  describe 'the project generator with a local template' do
    it 'should stop with a non-zero exit when the template project call is refused' do
      template_path = "#{@apptmp}/refused_template.rb"
      File.write(template_path, <<~RUBY)
        components = {
          test: :shoulda,
          orm: :activerecord,
          renderer: :haml
        }
        project components
        run_bundler
      RUBY

      exit_error = nil
      out, err = capture_subprocess_io do
        exit_error = assert_raises(SystemExit) do
          generate(:project, 'sample_blog', "--root=#{@apptmp}", "-p=#{template_path}")
        end
      end
      combined = out + err
      assert_equal 1, exit_error.status
      assert_match(/The shoulda test component was removed from Padrino/, combined)
      refute_match(/Bundling application dependencies/, combined)
      refute_match(/No such file or directory/, combined)
      refute Dir.exist?("#{@apptmp}/sample_blog"), 'target directory should not be created when project is refused'
    end

    it 'should finish a --tiny project from a template' do
      template_path = "#{@apptmp}/tiny_template.rb"
      File.write(template_path, "project test: :none, orm: :none\n")
      _, err = capture_subprocess_io { generate(:project, 'sample_tiny', "--root=#{@apptmp}", "-p=#{template_path}", '--tiny') }
      assert_empty err.lines.grep_v(/not a git repository/) # the gemspecs ask git for their files
      assert_file_exists("#{@apptmp}/sample_tiny/Rakefile")
      assert_file_exists("#{@apptmp}/sample_tiny/app/controllers.rb")
      assert_file_exists("#{@apptmp}/sample_tiny/app/helpers.rb")
      assert_no_dir_exists("#{@apptmp}/sample_tiny/app/controllers")
      assert_no_file_exists("#{@apptmp}/sample_tiny/test")
    end

    it 'should let a template override --tiny with tiny: false' do
      template_path = "#{@apptmp}/full_template.rb"
      File.write(template_path, "project test: :none, orm: :none, 'tiny' => false\n")
      out, err = capture_subprocess_io { generate(:project, 'sample_full', "--root=#{@apptmp}", "-p=#{template_path}", '--tiny') }
      refute_includes out, '--tiny=true'
      assert_empty err.lines.grep_v(/not a git repository/) # the gemspecs ask git for their files
      assert_dir_exists("#{@apptmp}/sample_full/app/controllers")
      assert_no_file_exists("#{@apptmp}/sample_full/app/controllers.rb")
    end

    it 'should run a valid local template to completion' do
      template_path = "#{@apptmp}/valid_template.rb"
      File.write(template_path, <<~RUBY)
        project orm: :none, test: :minitest
        generate :controller, 'posts get:index'
      RUBY

      out, = capture_subprocess_io do
        generate(:project, 'sample_valid', "--root=#{@apptmp}", "-p=#{template_path}")
      end
      refute_match(/could not be loaded/, out)
      assert_file_exists("#{@apptmp}/sample_valid/Gemfile")
      assert_file_exists("#{@apptmp}/sample_valid/app/controllers/posts.rb")
    end
  end

  describe 'the project generator with --docker' do
    it 'should not create Dockerfile or .dockerignore by default' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=none') }
      assert_no_file_exists("#{@apptmp}/sample_project/Dockerfile")
      assert_no_file_exists("#{@apptmp}/sample_project/.dockerignore")
    end

    it 'should generate Dockerfile and .dockerignore for sequel with sqlite' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-a=sqlite', '--script=none', '--docker') }
      dockerfile = File.read("#{@apptmp}/sample_project/Dockerfile")
      dockerignore = File.read("#{@apptmp}/sample_project/.dockerignore")

      assert_includes dockerfile, "FROM ruby:#{RUBY_VERSION}-slim AS build"
      assert_includes dockerfile, 'Gemfile.lock'
      assert_includes dockerfile, 'bundle lock --add-platform'
      assert_includes dockerfile, 'SESSION_SECRET'
      assert_includes dockerfile, 'Padrino::Logger::Config[:production][:stream] = :stdout'
      assert_equal 1, dockerfile.scan('SESSION_SECRET').size
      assert_match(/^# Run:   docker run .*SESSION_SECRET/, dockerfile)
      assert_match(%r{^COPY --from=build --chown=app:app /app /app$}, dockerfile)
      assert_match(/^RUN mkdir -p log tmp db storage && chown app:app \. log tmp db storage\n\nUSER app$/, dockerfile)
      assert_includes dockerfile, 'run `bundle exec rake sq:migrate` in a container'
      assert_includes dockerfile, 'A SQLite database is lost with its container'
      assert_includes dockerfile, 'a file in storage/, and add `-v sample-project-storage:/app/storage`'
      refute_includes dockerfile, 'localhost'
      assert_equal 2, dockerfile.scan(/RACK_ENV=production/).size
      steps = ['RUN bundle install', 'COPY . .', 'RUN useradd', 'COPY --from=build /usr/local/bundle /usr/local/bundle'].map { |step| dockerfile.index("\n#{step}") }
      assert_equal steps.compact.sort, steps
      refute_includes dockerfile, 'assets:precompile'
      assert_includes dockerfile, 'CMD ["bundle", "exec", "padrino", "start", "-e", "production", "-a", "puma", "-h", "0.0.0.0", "-p", "3000"]'
      assert_includes dockerignore, '.git'
      assert_includes dockerignore, '.env'
      %w[.db .db-wal .db-shm .sqlite3].each do |extension|
        file = "db/sample_project_development#{extension}"
        assert(dockerignore.split.any? { |pattern| File.fnmatch(pattern, file, File::FNM_PATHNAME) }, "#{file} would be copied into the image")
      end
      assert_includes dockerignore, 'Dockerfile'
    end

    it 'should show a MySQL address that Sequel accepts' do
      capture_io { generate(:project, 'my_app', "--root=#{@apptmp}", '-d=sequel', '-a=mysql', '--script=none', '--docker') }
      assert_match(%r{^#   -e DATABASE_URL="mysql2://USER:PASSWORD@HOST/DATABASE"$}, File.read("#{@apptmp}/my_app/Dockerfile"))
    end

    it 'should tailor Dockerfile packages and server for activerecord postgres, mongoid, none, and vite' do
      capture_io { generate(:project, 'pg_app', "--root=#{@apptmp}", '-d=activerecord', '-a=postgres', '--server=falcon', '--script=none', '--docker') }
      pg_docker = File.read("#{@apptmp}/pg_app/Dockerfile")
      assert_match(%r{^#   -e DATABASE_URL="postgres://USER:PASSWORD@HOST/DATABASE"$}, pg_docker)
      refute_match(/password/, pg_docker)
      assert_includes pg_docker, 'run `bundle exec rake ar:create ar:migrate` in a container'
      assert_includes pg_docker, 'libpq-dev'
      assert_includes pg_docker, 'libpq5'
      assert_includes pg_docker, '"-a", "falcon"'

      capture_io { generate(:project, 'mongo_app', "--root=#{@apptmp}", '-d=mongoid', '--script=none', '--docker') }
      mongo_docker = File.read("#{@apptmp}/mongo_app/Dockerfile")
      assert_includes mongo_docker, '`-e MONGO_URI=mongodb://HOST:27017/DATABASE`'
      refute_includes mongo_docker, 'libpq'
      refute_includes mongo_docker, 'libmariadb'

      capture_io { generate(:project, 'none_app', "--root=#{@apptmp}", '-d=none', '--server=webrick', '--script=none', '--docker') }
      none_docker = File.read("#{@apptmp}/none_app/Dockerfile")
      assert_includes none_docker, '"-a", "webrick"'

      capture_io { generate(:project, 'vite_app', "--root=#{@apptmp}", '-d=none', '-s=vite', '--docker') }
      vite_docker = File.read("#{@apptmp}/vite_app/Dockerfile")
      assert_includes vite_docker, 'COPY --from=node:'
      assert_includes vite_docker, 'npm ci'
      assert_includes vite_docker, 'bundle exec rake assets:precompile'
    end

    it 'should install the client library of each SQL adapter in both stages' do
      { 'mysql2' => %w[default-libmysqlclient-dev libmariadb3], 'postgres' => %w[libpq-dev libpq5] }.each do |adapter, (build, runtime)|
        capture_io { generate(:project, "#{adapter}_app", "--root=#{@apptmp}", '-d=sequel', "-a=#{adapter}", '--script=none', '--docker') }
        first, last = File.read("#{@apptmp}/#{adapter}_app/Dockerfile").split(/^FROM .*-slim$/)[-2..]
        assert_match(/ #{build} /, first)
        assert_match(/ #{runtime} /, last)
        assert_match(/^RUN mkdir -p log tmp && chown app:app \. log tmp$/, last)
      end

      capture_io { generate(:project, 'trilogy_app', "--root=#{@apptmp}", '-d=sequel', '-a=trilogy', '--script=none', '--docker') }
      assert_match(/ libssl-dev zlib1g-dev /, File.read("#{@apptmp}/trilogy_app/Dockerfile"))
    end

    it 'should build the assets of the tailwind, sass and scss stylesheets' do
      %w[tailwind sass scss].each do |stylesheet|
        capture_io { generate(:project, "#{stylesheet}_app", "--root=#{@apptmp}", "-c=#{stylesheet}", '--script=none', '--docker') }
        assert_match(/^RUN bundle exec rake assets:precompile$/, File.read("#{@apptmp}/#{stylesheet}_app/Dockerfile"))
      end
    end

    it 'should name the image in the form Docker takes, and leave the session secret out for an API project' do
      capture_io { generate(:project, 'My App', "--root=#{@apptmp}", '--api', '--docker') }
      comments = File.read("#{@apptmp}/My App/Dockerfile").lines.first(6).join
      assert_match(/^# Build: docker build -t my-app \.$/, comments)
      assert_match(/^# Run:   docker run -p 3000:3000 my-app$/, comments)
    end

    it 'should refuse --docker, --ci and --agents with --template before writing anything' do
      %w[--docker --ci --agents].each do |option|
        _, err = capture_io do
          assert_raises(SystemExit) { generate(:project, 'from_template', "--root=#{@apptmp}", '--template=missing.rb', option) }
        end
        assert_match(/can't be used with --template/, err)
      end
      refute Dir.exist?("#{@apptmp}/from_template")
    end

    it 'should refuse --docker with --gem before writing anything' do
      _, err = capture_io do
        assert_raises(SystemExit) { generate(:project, 'sample_gem', "--root=#{@apptmp}", '--gem', '--script=none', '--docker') }
      end
      assert_match(/can't be used with --gem/, err)
      refute Dir.exist?("#{@apptmp}/sample_gem")
    end

    it 'should keep existing Dockerfile and .dockerignore without overwriting or prompting' do
      FileUtils.mkdir_p("#{@apptmp}/existing_docker")
      File.write("#{@apptmp}/existing_docker/Dockerfile", "# pre-existing dockerfile\n")
      File.write("#{@apptmp}/existing_docker/.dockerignore", "# pre-existing ignore\n")

      out, = capture_io { generate(:project, 'existing_docker', "--root=#{@apptmp}", '-d=none', '--script=none', '--docker') }
      assert_match(/skip\s+Dockerfile/, out)
      assert_match(/skip\s+\.dockerignore/, out)
      assert_equal "# pre-existing dockerfile\n", File.read("#{@apptmp}/existing_docker/Dockerfile")
      assert_equal "# pre-existing ignore\n", File.read("#{@apptmp}/existing_docker/.dockerignore")

      # Re-running the docker setup step on the already-generated project also skips without prompting
      rerun_out, = capture_io do
        gen = Padrino::Generators::Project.new(['existing_docker'], { root: @apptmp, orm: 'none', script: 'none', docker: true }, destination_root: "#{@apptmp}/existing_docker")
        gen.send(:resolve_component_choices)
        gen.setup_docker_files
      end
      assert_match(/skip\s+Dockerfile/, rerun_out)
      assert_match(/skip\s+\.dockerignore/, rerun_out)
      assert_equal "# pre-existing dockerfile\n", File.read("#{@apptmp}/existing_docker/Dockerfile")
      assert_equal "# pre-existing ignore\n", File.read("#{@apptmp}/existing_docker/.dockerignore")
    end
  end

  describe 'the project generator with --ci' do
    it 'should not create .github/workflows/ci.yml by default' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-t=minitest', '--script=none') }
      assert_no_file_exists("#{@apptmp}/sample_project/.github/workflows/ci.yml")
    end

    it 'should refuse --ci when no test framework is selected without writing any files' do
      exit_error = nil
      out, err = capture_io do
        exit_error = assert_raises(SystemExit) do
          generate(:project, 'no_test_ci', "--root=#{@apptmp}", '-t=none', '--script=none', '--ci')
        end
      end
      assert_equal 1, exit_error.status
      assert_match(/--ci requires a test framework/, out + err)
      refute Dir.exist?("#{@apptmp}/no_test_ci"), 'target directory should not be created when --ci is refused'
    end

    it 'should generate valid workflow YAML for sequel sqlite, activerecord postgres, mongoid, none, and vite' do
      require 'yaml'

      sq_out, = capture_io { generate(:project, 'sq_ci', "--root=#{@apptmp}", '-d=sequel', '-a=sqlite', '-t=minitest', '--script=none', '--ci') }
      sq_raw = File.read("#{@apptmp}/sq_ci/.github/workflows/ci.yml")
      sq_yaml = YAML.safe_load(sq_raw)
      sq_steps = sq_yaml['jobs']['test']['steps']
      assert_equal 'actions/checkout@v7', sq_steps[0]['uses']
      assert_equal 'ruby/setup-ruby@v1', sq_steps[1]['uses']
      assert_equal({ 'RACK_ENV' => 'test' }, sq_yaml['jobs']['test']['env'])
      assert_includes sq_steps.map { |s| s['run'] }, 'bundle exec rake sq:migrate'
      assert_includes sq_steps.map { |s| s['run'] }, 'bundle exec rake test'
      refute_match(/Add a database service/, sq_out)

      pg_out, = capture_io { generate(:project, 'pg_ci', "--root=#{@apptmp}", '-d=activerecord', '-a=postgres', '-t=rspec', '--script=none', '--ci') }
      pg_raw = File.read("#{@apptmp}/pg_ci/.github/workflows/ci.yml")
      pg_yaml = YAML.safe_load(pg_raw)
      pg_steps = pg_yaml['jobs']['test']['steps']
      assert_match(%r{^ +# Then add its address to `env:` above: DATABASE_URL: postgres://USER:PASSWORD@127\.0\.0\.1/DATABASE$}, pg_raw)
      assert_match(/^ +# Then create and migrate the database: bundle exec rake ar:create ar:migrate$/, pg_raw)
      assert_includes pg_steps.map { |s| s['run'] }, 'bundle exec rake spec'
      assert_match(/Add a database service/, pg_out)

      mg_out, = capture_io { generate(:project, 'mg_ci', "--root=#{@apptmp}", '-d=mongoid', '-t=cucumber', '--script=none', '--ci') }
      mg_raw = File.read("#{@apptmp}/mg_ci/.github/workflows/ci.yml")
      mg_yaml = YAML.safe_load(mg_raw)
      mg_steps = mg_yaml['jobs']['test']['steps']
      assert_includes mg_raw, 'MONGO_URI'
      assert_includes mg_steps.map { |s| s['run'] }, 'bundle exec rake spec'
      assert_includes mg_steps.map { |s| s['run'] }, 'bundle exec cucumber'
      assert_match(/Add a database service/, mg_out)
      assert_includes mg_raw, '# The sample features/add.feature fails until you replace it'

      capture_io { generate(:project, 'none_ci', "--root=#{@apptmp}", '-d=none', '-t=testunit', '--script=none', '--ci') }
      none_yaml = YAML.safe_load(File.read("#{@apptmp}/none_ci/.github/workflows/ci.yml"))
      none_runs = none_yaml['jobs']['test']['steps'].filter_map { |s| s['run'] }
      assert_equal ['bundle exec rake test'], none_runs

      capture_io { generate(:project, 'vite_ci', "--root=#{@apptmp}", '-d=none', '-t=minitest', '-s=vite', '--ci') }
      vite_yaml = YAML.safe_load(File.read("#{@apptmp}/vite_ci/.github/workflows/ci.yml"))
      vite_steps = vite_yaml['jobs']['test']['steps']
      assert_includes vite_steps.map { |s| s['uses'] }, 'actions/setup-node@v7'
      assert_includes vite_steps.map { |s| s['run'] }, 'npm ci'
      assert_includes vite_steps.map { |s| s['run'] }, 'bundle exec rake test'
    end

    it 'should keep existing .github/workflows/ci.yml without overwriting or prompting' do
      FileUtils.mkdir_p("#{@apptmp}/existing_ci/.github/workflows")
      File.write("#{@apptmp}/existing_ci/.github/workflows/ci.yml", "# custom workflow\n")

      out, = capture_io { generate(:project, 'existing_ci', "--root=#{@apptmp}", '-d=none', '-t=minitest', '--script=none', '--ci') }
      assert_match(%r{skip\s+\.github/workflows/ci\.yml}, out)
      assert_equal "# custom workflow\n", File.read("#{@apptmp}/existing_ci/.github/workflows/ci.yml")

      rerun_out, = capture_io do
        gen = Padrino::Generators::Project.new(['existing_ci'], { root: @apptmp, orm: 'none', test: 'minitest', script: 'none', ci: true }, destination_root: "#{@apptmp}/existing_ci")
        gen.send(:resolve_component_choices)
        gen.setup_ci_files
      end
      assert_match(%r{skip\s+\.github/workflows/ci\.yml}, rerun_out)
      assert_equal "# custom workflow\n", File.read("#{@apptmp}/existing_ci/.github/workflows/ci.yml")
    end
  end

  describe 'the project generator with --agents' do
    it 'should not create AGENTS.md by default' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '--script=none') }
      assert_no_file_exists("#{@apptmp}/sample_project/AGENTS.md")
    end

    it 'should generate concise project-specific AGENTS.md across stacks' do
      capture_io { generate(:project, 'sq_app', "--root=#{@apptmp}", '-d=sequel', '-a=sqlite', '-t=minitest', '--script=none', '--agents') }
      sq_md = File.read("#{@apptmp}/sq_app/AGENTS.md")
      assert_includes sq_md, '# SqApp'
      assert_includes sq_md, 'sequel (sqlite)'
      assert_includes sq_md, 'bundle exec rake sq:migrate'
      assert_includes sq_md, 'bundle exec rake test'
      assert_includes sq_md, 'config/database.rb'
      assert_includes sq_md, '- `test/`: the tests'
      assert_match(/^- Migrations: `bundle exec rake sq:migrate`\n- Migrations for the tests.*: `RACK_ENV=test bundle exec rake sq:migrate`\n- Routes: `bundle exec rake routes`$/, sq_md)
      assert_includes sq_md, '- Server: `bundle exec padrino start`'
      assert_match(/^- Console: `bundle exec padrino c`#{Regexp.escape(" (add `gem 'irb'` to the Gemfile first)") if RUBY_VERSION.to_i >= 4}$/, sq_md)
      assert_includes sq_md, 'SESSION_SECRET'

      capture_io { generate(:project, 'api_app', "--root=#{@apptmp}", '--api', '--agents') }
      refute_includes File.read("#{@apptmp}/api_app/AGENTS.md"), 'SESSION_SECRET'

      capture_io { generate(:project, 'pg_app', "--root=#{@apptmp}", '-d=activerecord', '-a=postgres', '-t=rspec', '--server=falcon', '--script=none', '--agents') }
      pg_md = File.read("#{@apptmp}/pg_app/AGENTS.md")
      assert_includes pg_md, 'activerecord (postgres)'
      assert_includes pg_md, 'server: `falcon`'
      assert_includes pg_md, '- Migrations: `bundle exec rake ar:create ar:migrate`'
      assert_includes pg_md, 'bundle exec rake spec'
      assert_includes pg_md, 'spec/'

      capture_io { generate(:project, 'mg_app', "--root=#{@apptmp}", '-d=mongoid', '-t=cucumber', '--script=none', '--agents') }
      mg_md = File.read("#{@apptmp}/mg_app/AGENTS.md")
      assert_includes mg_md, 'mongoid'
      refute_includes mg_md, 'Migrations:'
      assert_includes mg_md, 'bundle exec rake spec'
      assert_includes mg_md, '- Tests: `bundle exec cucumber` (the sample `features/add.feature` fails until you replace it)'
      assert_includes mg_md, '- `spec/` and `features/`: the tests'

      capture_io { generate(:project, 'lean_cucumber', "--root=#{@apptmp}", '-d=none', '-t=cucumber', '--script=none', '--lean', '--agents', '--ci') }
      assert_match_in_file(%r{until you replace it and name one of your apps in `features/support/env\.rb`\)$}, "#{@apptmp}/lean_cucumber/AGENTS.md")
      assert_match_in_file(%r{with features of your own and name one of your apps in features/support/env\.rb\.$}, "#{@apptmp}/lean_cucumber/.github/workflows/ci.yml")

      capture_io { generate(:project, 'none_app', "--root=#{@apptmp}", '-d=none', '-t=none', '--script=none', '--lean', '--agents') }
      none_md = File.read("#{@apptmp}/none_app/AGENTS.md")
      refute_includes none_md, 'config/database.rb'
      refute_includes none_md, 'app/app.rb'
      refute_includes none_md, 'Tests:'

      capture_io { generate(:project, 'vite_app', "--root=#{@apptmp}", '-d=none', '-t=minitest', '-s=vite', '--agents') }
      vite_md = File.read("#{@apptmp}/vite_app/AGENTS.md")
      assert_includes vite_md, 'script: vite'
      assert_includes vite_md, 'bundle exec rake assets:precompile'
    end

    it 'should keep existing AGENTS.md without overwriting or prompting' do
      FileUtils.mkdir_p("#{@apptmp}/existing_agents")
      File.write("#{@apptmp}/existing_agents/AGENTS.md", "# custom agents\n")

      out, = capture_io { generate(:project, 'existing_agents', "--root=#{@apptmp}", '-d=none', '--script=none', '--agents') }
      assert_match(/skip\s+AGENTS\.md/, out)
      assert_equal "# custom agents\n", File.read("#{@apptmp}/existing_agents/AGENTS.md")

      rerun_out, = capture_io do
        gen = Padrino::Generators::Project.new(['existing_agents'], { root: @apptmp, orm: 'none', script: 'none', agents: true }, destination_root: "#{@apptmp}/existing_agents")
        gen.send(:resolve_component_choices)
        gen.setup_agents_file
      end
      assert_match(/skip\s+AGENTS\.md/, rerun_out)
      assert_equal "# custom agents\n", File.read("#{@apptmp}/existing_agents/AGENTS.md")
    end
  end
end
