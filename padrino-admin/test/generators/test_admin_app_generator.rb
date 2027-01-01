require_relative '../helper'
require 'digest'
require 'open3'

describe 'AdminAppGenerator' do
  before do
    @apptmp = "#{Dir.tmpdir}/padrino-tests/#{SecureRandom.hex}"
    `mkdir -p #{@apptmp}`
  end

  after do
    `rm -rf #{@apptmp}`
  end

  describe 'the admin app generator' do
    before do
      Object.send(:remove_const, :Account) if defined?(Account)
    end

    it 'should stop with a message in a project without an app' do
      capture_io { generate(:project, 'sample_project', '--lean', "--root=#{@apptmp}", '-d', 'sequel', '-e', 'erb') }
      out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_app, "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/Unable to locate 'App' application/, out)
      refute_path_exists "#{@apptmp}/sample_project/admin"
    end

    describe 'when it removes one of several admins' do
      before do
        @project = "#{@apptmp}/sample_project"
        Thor::LineEditor.stubs(:readline).returns(nil)
      end

      def admin(*options)
        capture_io { generate(:admin_app, *options, "--root=#{@project}") }.first
      end

      def files
        Dir["#{@project}/**/*"].select { |file| File.file?(file) }.to_h { |file| [file.delete_prefix("#{@project}/"), Digest::SHA256.file(file).hexdigest] }
      end

      # The names of the files that differ from those before.
      def changed(before)
        now = files
        (before.keys | now.keys).reject { |file| before[file] == now[file] }
      end

      %w[activerecord sequel mongoid].each do |orm|
        it "should leave what the first one needs with #{orm}" do
          capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", "-d=#{orm}", '-e=erb') }
          admin
          before = files
          admin('-a=team_desk')
          refute_empty changed(before)
          assert_includes admin('-a=team_desk', '-d'), 'Another admin uses Account'
          assert_empty changed(before)
          refute_includes admin('-d'), 'Another admin'
          assert_includes changed(before), 'models/account.rb'
          refute_match(/activesupport/, File.read("#{@project}/Gemfile"))
        end
      end

      describe 'with Sequel' do
        before { capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') } }

        # Admin is also a word of each app.rb, and SubAccount holds the other one's name.
        %w[Admin SubAccount].each do |model|
          it "should tell the accounts of one from those of another with the model #{model}" do
            admin
            admin('-a=team_desk', "-m=#{model}")
            before = files
            refute_includes admin('-d'), 'Another admin'
            assert_no_file_exists("#{@project}/models/account.rb")
            assert_match_in_file(/^gem 'activesupport'/, "#{@project}/Gemfile")
            assert_empty changed(before) & ["models/#{model.underscore}.rb", "test/models/#{model.underscore}_test.rb", 'db/seeds.rb', 'team_desk/app.rb']

            admin
            admin('-a=team_desk', "-m=#{model}", '-d')
            assert_no_file_exists("#{@project}/models/#{model.underscore}.rb")
            assert_no_file_exists("#{@project}/db/seeds.rb")
            assert_file_exists("#{@project}/models/account.rb")
          end
        end

        it 'should find the accounts of one that leaves the model at Account' do
          admin
          app = "#{@project}/admin/app.rb"
          File.write(app, File.read(app).sub(/^ *set :admin_model.*\n/, ''))
          before = files
          admin('-a=team_desk')
          admin('-a=team_desk', '-d')
          assert_empty changed(before)
        end

        { 'for both models' => 'Account.first; Member.first', 'that name none' => "load 'db/people.rb'" }.each do |kind, seeds|
          it "should leave seeds #{kind}" do
            admin
            admin('-a=team_desk', '-m=Member')
            File.write("#{@project}/db/seeds.rb", seeds)
            admin('-a=team_desk', '-m=Member', '-d')
            assert_equal seeds, File.read("#{@project}/db/seeds.rb")
          end
        end

        it 'should leave every model when the admin signs in with another one than it is told' do
          capture_io { generate(:model, 'account', 'email:string', "--root=#{@project}") }
          admin('-m=User')
          before = files
          assert_includes admin('-d'), 'This admin signs in with User, not Account'
          assert_empty changed(before).grep(%r{^(models|db|test/models)/|^Gemfile$})
          assert_no_file_exists("#{@project}/admin/app.rb")
        end

        [
          "set login_page: '/x', admin_model: 'User'", "set(:admin_model) { 'User' }", "set :admin_model, ENV['MODEL']",
          "set :admin_model, 'Account' if production?\n    set :admin_model, 'User'", "set :admin_model, 'Account'\n    set :admin_model, 'User'",
          "set :color, '#fff'; set :admin_model, 'User'", '# The model is set in config/apps.rb.'
        ].each do |setting|
          it "should leave every model when it can't read #{setting}" do
            capture_io { generate(:model, 'account', 'email:string', "--root=#{@project}") }
            admin('-m=User')
            app = "#{@project}/admin/app.rb"
            edited = File.read(app).sub(/set :admin_model.*/) { setting }
            File.write(app, edited)
            before = files
            [[], ['-m=User']].each do |model|
              assert_includes admin('-d', *model), "Can't tell from admin/app.rb which model signs in"
              assert_empty changed(before).grep(%r{^(models|db|test/models)/|^Gemfile$})
              assert_no_file_exists(app)
              FileUtils.mkdir_p("#{@project}/admin")
              File.write(app, edited)
            end
          end

          it "should leave a model that another admin may use with #{setting}" do
            admin
            admin('-a=team_desk')
            app = "#{@project}/team_desk/app.rb"
            File.write(app, File.read(app).sub(/set :admin_model.*/) { setting })
            assert_includes admin('-d'), 'Another admin may use Account'
            assert_file_exists("#{@project}/models/account.rb")
          end
        end

        ["'User'", '"User"', ":User # as in the shop\n", 'User', "'::User'"].each do |value|
          it "should take the model along when it is set as #{value.strip}" do
            admin('-m=User')
            app = "#{@project}/admin/app.rb"
            File.write(app, File.read(app).sub("'User'") { value })
            refute_includes admin('-d', '-m=User'), 'stay'
            assert_no_file_exists("#{@project}/models/user.rb")
          end
        end

        it 'should tell a model from one with the same name in a namespace' do
          capture_io { generate(:model, 'user', 'email:string', "--root=#{@project}") }
          FileUtils.mkdir_p("#{@project}/admin")
          File.write("#{@project}/admin/app.rb", "register Padrino::Admin::AccessControl\nset :admin_model, 'Shop::User'\n")
          assert_includes admin('-d', '-m=User'), 'This admin signs in with Shop::User, not User'
          assert_file_exists("#{@project}/models/user.rb")
        end

        it 'should leave a model with a letter outside ASCII that another admin uses' do
          %w[admin team_desk].each do |name|
            FileUtils.mkdir_p("#{@project}/#{name}")
            File.write("#{@project}/#{name}/app.rb", "register Padrino::Admin::AccessControl\nset :admin_model, 'Café'\n")
          end
          FileUtils.mkdir_p("#{@project}/models")
          File.write("#{@project}/models/café.rb", "class Café; end\n")
          assert_includes admin('-d', '-m=Café'.b), 'Another admin uses Café'
          assert_file_exists("#{@project}/models/café.rb")
        end

        it 'should find another admin in a folder of a folder' do
          admin
          FileUtils.mkdir_p("#{@project}/back/office")
          File.write("#{@project}/back/office/app.rb", File.read("#{@project}/admin/app.rb"))
          assert_includes admin('-d'), 'Another admin uses Account'
          assert_file_exists("#{@project}/models/account.rb")
        end

        it 'should set up an app that only mentions the access control in a comment as a new admin' do
          FileUtils.mkdir_p("#{@project}/shop")
          File.write("#{@project}/shop/app.rb", "# Padrino::Admin::AccessControl\n")
          File.write("#{@project}/db/seeds.rb", "load 'db/people.rb'")
          admin('-a=shop', '--force')
          assert_equal "load 'db/people.rb'", File.read("#{@project}/db/seeds.old")
        end

        it 'should remove an admin that has its access control from a base class or in a comment' do
          [['  register Padrino::Admin::AccessControl', ''], ['register Padrino::Admin::AccessControl', '# register Padrino::Admin::AccessControl']].each do |line, edited|
            before = files
            admin
            app = "#{@project}/admin/app.rb"
            assert_includes File.read(app), line
            File.write(app, File.read(app).sub(line, edited))
            admin('-a=team_desk')
            assert_includes admin('-a=team_desk', '-d'), 'Another admin uses Account'
            admin('-d')
            assert_empty changed(before) - %w[.components Gemfile]
          end
        end

        it 'should find a shared model with a namespace' do
          2.times { |index| FileUtils.mkdir_p("#{@project}/admin#{index}") }
          2.times { |index| File.write("#{@project}/admin#{index}/app.rb", "register Padrino::Admin::AccessControl\nset :admin_model, 'Shop::Member'\n") }
          assert_includes admin('-a=admin0', '-m=Shop::Member', '-d'), 'Another admin uses Shop::Member'
        end

        it 'should not take an app that only mentions the access control in a comment for an admin' do
          admin
          FileUtils.mkdir_p("#{@project}/shop")
          File.write("#{@project}/shop/app.rb", "# This one doesn't register Padrino::Admin::AccessControl or set an admin_model.\n")
          refute_includes admin('-d'), 'Another admin'
          assert_no_file_exists("#{@project}/models/account.rb")
        end

        it 'should not write a shared model that is gone' do
          admin
          admin('-a=team_desk')
          File.delete("#{@project}/models/account.rb")
          admin('-a=team_desk', '-d')
          assert_no_file_exists("#{@project}/models/account.rb")
        end
      end
    end

    it 'should stop without writing anything in an api project' do
      capture_io { generate(:project, 'sample_project', '--api', '-d=sequel', "--root=#{@apptmp}") }
      apps = File.read("#{@apptmp}/sample_project/config/apps.rb")
      components = File.read("#{@apptmp}/sample_project/.components")
      out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_app, '-e=erb', "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/The admin needs sessions, views and padrino-helpers, which an --api project doesn't have/, out)
      assert_no_dir_exists("#{@apptmp}/sample_project/admin")
      assert_no_file_exists("#{@apptmp}/sample_project/models/account.rb")
      assert_equal apps, File.read("#{@apptmp}/sample_project/config/apps.rb")
      assert_equal components, File.read("#{@apptmp}/sample_project/.components")
    end

    { 'padrino-helpers without padrino-mailer' => %w[padrino-core padrino-helpers padrino-admin],
      'neither padrino-helpers nor padrino-mailer' => %w[padrino-core padrino-admin] }.each do |shape, gems|
      it "should generate the admin in a project whose Gemfile lists #{shape}" do
        capture_io { generate(:project, 'sample_project', '-d=sequel', '-e=erb', "--root=#{@apptmp}") }
        gemfile = "#{@apptmp}/sample_project/Gemfile"
        File.write(gemfile, File.read(gemfile).sub(/^gem 'padrino',.*$/, gems.map { |gem| "gem '#{gem}'" }.join("\n")))
        capture_io { generate(:admin_app, "-r=#{@apptmp}/sample_project") }
        assert_file_exists("#{@apptmp}/sample_project/admin/app.rb")
        assert_match_in_file(/Padrino.mount\('SampleProject::Admin'/, "#{@apptmp}/sample_project/config/apps.rb")
      end
    end

    it 'should refuse a name without a class of its own, and remove nothing' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      project = "#{@apptmp}/sample_project"
      before = Dir["#{project}/**/*"]
      names = ['', ' ', '.', '..', '/', 'shop/..', '../shop', '../a.shop', '..::Shop', '::Admin', 'shop//admin', 'shop./admin', 'a:b', '2admin', 'shop/2x', '日本']
      names.product([[], ['-d']]).each do |name, destroy|
        out, err = capture_io { assert_raises(SystemExit) { generate(:admin_app, '-a', name, *destroy, "--root=#{project}") } }
        assert_includes out + err, "An admin can't be called '#{name}'"
        assert_equal before, Dir["#{project}/**/*"]
      end
    end

    it 'should remove nothing when there is no admin of that name, or when it is another kind of app' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      project = "#{@apptmp}/sample_project"
      capture_io { generate(:model, 'account', 'email:string', "--root=#{project}") }
      capture_io { generate(:app, 'demo', "--root=#{project}") }
      File.write("#{project}/db/seeds.rb", "Account.create(email: 'info@padrinorb.com')\n")
      contents = -> { Dir["#{project}/**/*"].to_h { |path| [path, File.file?(path) && File.read(path)] } }
      before = contents.call
      { 'admin' => 'There is no admin/app.rb to remove.', 'demo' => "demo/app.rb isn't an admin's", 'config' => 'There is no config/app.rb to remove.' }.each do |name, message|
        out, = capture_io { generate(:admin_app, "-a=#{name}", '-d', "--root=#{project}") }
        assert_includes out, message
        assert_equal before, contents.call
      end
    end

    it 'should take a name with a slash at its end, as the shell completes it' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      project = "#{@apptmp}/sample_project"
      apps = File.read("#{project}/config/apps.rb")
      capture_io { generate(:admin_app, '-a=shop/', "--root=#{project}") }
      assert_match_in_file(/^  class Shop < Padrino::Application/, "#{project}/shop/app.rb")
      capture_io { generate(:admin_app, '-a=shop/', '-d', "--root=#{project}") }
      assert_no_dir_exists("#{project}/shop")
      assert_equal apps, File.read("#{project}/config/apps.rb")
    end

    it 'should take a name with a letter outside ASCII after the first one' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      capture_io { generate(:admin_app, '-a=café', "--root=#{@apptmp}/sample_project") }
      assert_includes File.binread("#{@apptmp}/sample_project/café/app.rb"), 'class Café < Padrino::Application'.b
    end

    it 'should write the pages of an admin whose name has a dash' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=activerecord', '-e=erb') }
      capture_io { generate(:admin_app, '-a=staff-desk', "--root=#{@apptmp}/sample_project") }
      assert_match_in_file(/^SampleProject::StaffDesk\.controllers :accounts/, "#{@apptmp}/sample_project/staff_desk/controllers/accounts.rb")
    end

    it 'should take the mount of a removed admin out of config/apps.rb, whatever its class is called' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=activerecord', '-e=erb') }
      apps = File.read("#{@apptmp}/sample_project/config/apps.rb")
      [%w[API api], %w[my-admin my-admin], ['staff desk', 'staff_desk']].each do |created, removed|
        capture_io { generate(:admin_app, "-a=#{created}", "--root=#{@apptmp}/sample_project") }
        refute_equal apps, File.read("#{@apptmp}/sample_project/config/apps.rb")
        app_file = "#{@apptmp}/sample_project/#{removed.tr('-', '_')}/app.rb"
        assert RubyVM::InstructionSequence.compile_file(app_file) if defined?(RubyVM::InstructionSequence)
        capture_io { generate(:admin_app, "-a=#{removed}", '-d', "--root=#{@apptmp}/sample_project") }
        assert_equal apps, File.read("#{@apptmp}/sample_project/config/apps.rb")
      end
    end

    it 'should mount the admin app in config/apps.rb under frozen string literals' do
      capture_io { generate(:project, 'sample_project', '-d=sequel', '-e=erb', "--root=#{@apptmp}") }
      capture_io { generate(:admin_app, '-e=erb', "-r=#{@apptmp}/sample_project") }
      apps_rb = File.read("#{@apptmp}/sample_project/config/apps.rb")
      assert_match(/\nPadrino\.mount\('SampleProject::Admin',/, apps_rb)
    end

    it 'should fail outside app root' do
      out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_app, "-r=#{@apptmp}") }.status }
      assert_match(/not at the root/, out)
      assert_no_file_exists("#{@apptmp}/admin")
    end

    it "should fail if we don't specify an orm on the project" do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-e=haml') }
      out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_app, "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/Padrino only supports/, out)
    end

    it 'should fail without writing anything when the project orm is no longer supported' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel') }
      components = "#{@apptmp}/sample_project/.components"
      File.write(components, File.read(components).sub(':orm: sequel', ':orm: ohm'))
      out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_app, "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/only supports activerecord or mongoid or sequel\. Sorry!/, out)
      assert_no_dir_exists("#{@apptmp}/sample_project/admin")
      assert_no_file_exists("#{@apptmp}/sample_project/models/account.rb")
    end

    it 'should stop without writing anything when the project test component was removed' do
      capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel', '-t=minitest') }
      components = "#{@apptmp}/sample_project/.components"
      File.write(components, File.read(components).sub(':test: minitest', ':test: shoulda'))
      apps = File.read("#{@apptmp}/sample_project/config/apps.rb")
      out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_app, "-r=#{@apptmp}/sample_project") }.status }
      assert_equal 'The shoulda test component was removed from Padrino; use minitest or testunit instead.', out.strip
      assert_no_dir_exists("#{@apptmp}/sample_project/admin")
      assert_no_dir_exists("#{@apptmp}/sample_project/public/admin")
      assert_equal apps, File.read("#{@apptmp}/sample_project/config/apps.rb")
      assert_nil YAML.load_file(components)[:admin_renderer]
    end

    it 'should list the index step for mongoid only' do
      capture_io { generate(:project, 'mongoid_project', "--root=#{@apptmp}", '-d=mongoid', '-e=erb') }
      capture_io { generate(:project, 'sequel_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      mongoid_out, = capture_io { generate(:admin_app, "--root=#{@apptmp}/mongoid_project") }
      sequel_out, = capture_io { generate(:admin_app, "--root=#{@apptmp}/sequel_project") }
      assert_match(/2\) Run 'bundle exec rake mi:create_indexes'.*3\) Run 'bundle exec rake db:seed'/m, mongoid_out)
      refute_match(/mi:create_indexes/, sequel_out)
    end

    it 'should fail with an unsupported renderer' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=activerecord', '-e=haml') }
      out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_app, "-r=#{@apptmp}/sample_project", '-e=liquid') }.status }
      assert_match(/for admin we only support/, out)
      assert_no_file_exists("#{@apptmp}/sample_project/admin")
    end

    it 'should reuse an existing account model' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=activerecord', '-e=haml') }
      Object.const_set(:Account, Class.new)
      begin
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      rescue SystemExit => e
        flunk "the admin generator exited with status #{e.status}"
      end
      assert_file_exists("#{@apptmp}/sample_project/admin/app.rb")
      assert_match_in_file(/class Account < ActiveRecord::Base/, "#{@apptmp}/sample_project/models/account.rb")
      assert_no_file_exists("#{@apptmp}/sample_project/db/migrate/001_create_accounts.rb")
    ensure
      Object.send(:remove_const, :Account) if defined?(Account)
    end

    it 'should generate the account model test with the project test_config path' do
      capture_io { generate(:project, 'sample_project', '-e=haml', "--root=#{@apptmp}", '-d=activerecord', '-t=minitest') }
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      assert_match_in_file %r{__dir__\}/\.\./test_config\.rb}, "#{@apptmp}/sample_project/test/models/account_test.rb"
    end

    it 'should generate seeds that read the account from piped input' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=haml') }
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      script = <<~RUBY
        require 'thor'
        require 'sequel'
        # Thor's line editor can echo or buffer piped input, so without a terminal the
        # seeds must not ask through it.
        class NoAskShell < Thor::Base.shell
          def ask(*)
            raise 'shell.ask used without a terminal'
          end
        end

        def shell
          @shell ||= NoAskShell.new
        end
        class Account
          def self.where(_conditions)
            []
          end

          def initialize(attributes)
            @attributes = attributes
          end

          def valid?
            true
          end

          def save
            puts "SAVED \#{@attributes[:email]} \#{@attributes[:password] == 'secret123'}"
            true
          end
        end
        load 'db/seeds.rb'
      RUBY
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script,
                                        chdir: "#{@apptmp}/sample_project", stdin_data: "admin@example.com \nsecret123\r\n")
      assert status.success?, err
      assert_includes out.lines.map(&:strip), 'SAVED admin@example.com true'
      refute_includes out, 'secret123'
    end

    it 'should store and apply session_secret' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel', '-e=haml') }
      assert_match_in_file(/^  set :session_secret, ENV\.fetch\('SESSION_SECRET'\) \{ '\h{64}' \}$/, "#{@apptmp}/sample_project/config/apps.rb")
    end

    it 'should set SameSite=Lax and Secure in production on the admin session cookie' do
      capture_io { generate(:project, 'sample_project', '-e=haml', "--root=#{@apptmp}", '-d=activerecord') }
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      assert_match_in_file(/^    set :sessions, same_site: :lax, secure: Padrino\.env == :production$/, "#{@apptmp}/sample_project/admin/app.rb")
      assert_no_match_in_file(/^\s*enable\s+:sessions/, "#{@apptmp}/sample_project/admin/app.rb")
    end

    it 'should generate the admin app' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord') }
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      assert_dir_exists("#{@apptmp}/sample_project")
      assert_dir_exists("#{@apptmp}/sample_project/admin")
      assert_file_exists("#{@apptmp}/sample_project/admin/app.rb")
      assert_dir_exists("#{@apptmp}/sample_project/admin/controllers")
      assert_file_exists("#{@apptmp}/sample_project/admin/controllers/accounts.rb")
      assert_file_exists("#{@apptmp}/sample_project/admin/controllers/base.rb")
      assert_file_exists("#{@apptmp}/sample_project/admin/controllers/sessions.rb")
      assert_dir_exists("#{@apptmp}/sample_project/admin/views")
      assert_dir_exists("#{@apptmp}/sample_project/public/admin")
      assert_dir_exists("#{@apptmp}/sample_project/public/admin/stylesheets")
      assert_file_exists("#{@apptmp}/sample_project/public/admin/stylesheets/application.css")
      assert_file_exists("#{@apptmp}/sample_project/public/admin/stylesheets/bootstrap.css")
      assert_file_exists("#{@apptmp}/sample_project/public/admin/javascripts/application.js")
      assert_file_exists("#{@apptmp}/sample_project/public/admin/javascripts/jquery-3.7.1.min.js")
      assert_file_exists("#{@apptmp}/sample_project/models/account.rb")
      assert_file_exists("#{@apptmp}/sample_project/db/seeds.rb")
      assert_file_exists("#{@apptmp}/sample_project/db/migrate/001_create_accounts.rb")
      assert_match_in_file %(Padrino.mount('SampleProject::Admin', app_file: Padrino.root('admin/app.rb')).to('/admin')), "#{@apptmp}/sample_project/config/apps.rb"
      assert_match_in_file 'module SampleProject', "#{@apptmp}/sample_project/admin/app.rb"
      assert_match_in_file 'class Admin < Padrino::Application', "#{@apptmp}/sample_project/admin/app.rb"
      assert_match_in_file "role.project_module :accounts, '/accounts'", "#{@apptmp}/sample_project/admin/app.rb"
    end

    it 'should generate the master app' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord') }
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project", '--admin-name=master') }
      assert_file_exists("#{@apptmp}/sample_project/master/app.rb")
    end

    # users can override certain templates from a generators/templates folder in the destination_root
    it 'should use custom generator templates from the project root, if they exist' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord') }
      custom_template_path = "#{@apptmp}/sample_project/generators/templates/slim/app/layouts/"
      `mkdir -p #{custom_template_path} && echo "h1 = 'Hello, custom generator' " > #{custom_template_path}application.slim.tt`
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      assert_match_in_file(/Hello, custom generator/, "#{@apptmp}/sample_project/admin/views/layouts/application.slim")
    end

    it 'should generate the account pages in an admin app named with a plural' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel') }
      begin
        capture_io { generate(:admin_app, '-a=admins', "--root=#{@apptmp}/sample_project") }
      rescue SystemExit => e
        flunk "the admin generator exited with status #{e.status}"
      end
      assert_file_exists("#{@apptmp}/sample_project/admins/controllers/accounts.rb")
      assert_no_dir_exists("#{@apptmp}/sample_project/admin")
    end

    it 'should generate the admin app under a different folder' do
      # TODO: FIXME Implement option --admin_root or something. See https://github.com/padrino/padrino-framework/issues/854#issuecomment-14749356
      skip
    end

    describe 'renderers' do
      it 'should correctly generate a new padrino admin application with haml renderer (default)' do
        capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord', '-e=haml') }
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        assert_dir_exists("#{@apptmp}/sample_project/admin/views")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/_form.haml")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/edit.haml")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/index.haml")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/new.haml")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/base/index.haml")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/sessions/new.haml")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/base/index.haml")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/layouts/application.haml")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/sessions/new.haml")
      end

      it 'should correctly generate a new padrino admin application with erb renderer' do
        capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord', '-e=erb') }
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        assert_dir_exists("#{@apptmp}/sample_project/admin/views")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/_form.erb")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/edit.erb")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/index.erb")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/new.erb")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/base/index.erb")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/sessions/new.erb")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/base/index.erb")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/layouts/application.erb")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/sessions/new.erb")
      end

      it 'should correctly generate a new padrino admin application with slim renderer' do
        capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord', '-e=slim') }
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        assert_dir_exists("#{@apptmp}/sample_project/admin/views")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/_form.slim")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/edit.slim")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/index.slim")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/new.slim")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/base/index.slim")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/sessions/new.slim")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/base/index.slim")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/layouts/application.slim")
        assert_file_exists("#{@apptmp}/sample_project/admin/views/sessions/new.slim")
      end

      %w[haml erb slim].each do |engine|
        it "should serve every script the #{engine} admin pages include" do
          skip 'the sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'
          capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', "-e=#{engine}") }
          capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
          script = <<~'RUBY'
            ENV['RACK_ENV'] = 'test'
            %w[sequel haml slim nokogiri rack/test].each { |lib| require lib }
            Sequel.extension :migration
            Sequel.sqlite('db/sample_project_test.db') { |db| Sequel::Migrator.run(db, 'db/migrate') }
            require File.expand_path('config/boot')
            account_id = Account.dataset.insert(email: 'admin@example.com', role: 'admin', crypted_password: 'unused')

            browser = Rack::Test::Session.new(Padrino.application)
            check = lambda do |page|
              browser.get(page)
              puts "PAGE #{page} #{browser.last_response.status}"
              srcs = Nokogiri::HTML(browser.last_response.body).css('script[src]').map { |tag| tag['src'] }
              srcs.select { |src| src.start_with?('/') }.each do |src|
                puts "SCRIPT #{page} #{src} #{browser.get(src).status}"
              end
            end
            check.call('/admin/sessions/new')
            browser.env('rack.session', SampleProject::Admin.session_id => account_id)
            check.call('/admin/')
            check.call('/admin/accounts')
          RUBY
          env = { 'BUNDLE_GEMFILE' => File.expand_path('../../../Gemfile', __dir__) }
          out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: "#{@apptmp}/sample_project")
          assert status.success?, err
          pages = out.lines.grep(/\APAGE /).map(&:split)
          scripts = out.lines.grep(/\ASCRIPT /).map(&:split)
          statuses = pages.map { |line| line[1, 2] }
          assert_equal [['/admin/sessions/new', '200'], ['/admin/', '200'], ['/admin/accounts', '200']], statuses
          pages.each do |(_, page)|
            refute_empty scripts.select { |line| line[1] == page }, "#{page} includes no local scripts"
          end
          scripts.each do |(_, page, src, code)|
            assert_equal '200', code, "#{page} includes #{src}, which is not served"
          end
        end

        it "should load only the admin's own assets on the #{engine} admin pages, with no IE conditional comments" do
          skip 'the sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'
          capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', "-e=#{engine}") }
          capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
          script = <<~'RUBY'
            ENV['RACK_ENV'] = 'test'
            %w[sequel haml slim nokogiri rack/test].each { |lib| require lib }
            Sequel.extension :migration
            Sequel.sqlite('db/sample_project_test.db') { |db| Sequel::Migrator.run(db, 'db/migrate') }
            require File.expand_path('config/boot')
            account_id = Account.dataset.insert(email: 'admin@example.com', role: 'admin', crypted_password: 'unused')

            browser = Rack::Test::Session.new(Padrino.application)
            check = lambda do |page|
              browser.get(page)
              puts "PAGE #{page} #{browser.last_response.status}"
              html = Nokogiri::HTML(browser.last_response.body)
              html.css('link[href], script[src]').each { |tag| puts "ASSET #{page} #{tag['href'] || tag['src']}" }
              html.xpath('//comment()').each { |comment| puts "COMMENT #{page} #{comment.text.split.join(' ')}" }
            end
            check.call('/admin/sessions/new')
            browser.env('rack.session', SampleProject::Admin.session_id => account_id)
            check.call('/admin/')
            check.call('/admin/accounts/edit/0')
          RUBY
          env = { 'BUNDLE_GEMFILE' => File.expand_path('../../../Gemfile', __dir__) }
          out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: "#{@apptmp}/sample_project")
          assert status.success?, err
          statuses = out.lines.grep(/\APAGE /).map { |line| line.split[1, 2] }
          assert_equal [['/admin/sessions/new', '200'], ['/admin/', '200'], ['/admin/accounts/edit/0', '404']], statuses
          assets = out.lines.grep(/\AASSET /).map(&:split)
          refute_empty assets
          assets.each do |(_, page, url)|
            assert_match %r{\A/(?!/)}, url, "#{page} loads #{url} from another site"
          end
          assert_empty out.lines.grep(/\ACOMMENT .*\[if /)
        end

        it "should show the year of the request, not of the generation, in the #{engine} admin footer" do
          skip 'the sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'
          capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', "-e=#{engine}") }
          Time.stubs(:now).returns(Time.new(2001, 2, 3))
          capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
          Time.unstub(:now)
          script = <<~'RUBY'
            ENV['RACK_ENV'] = 'test'
            %w[sequel haml slim nokogiri rack/test].each { |lib| require lib }
            Sequel.extension :migration
            Sequel.sqlite('db/sample_project_test.db') { |db| Sequel::Migrator.run(db, 'db/migrate') }
            require File.expand_path('config/boot')
            account_id = Account.dataset.insert(email: 'admin@example.com', role: 'admin', crypted_password: 'unused')
            browser = Rack::Test::Session.new(Padrino.application)
            browser.env('rack.session', SampleProject::Admin.session_id => account_id)
            browser.get('/admin/')
            puts "YEAR #{Time.now.year}"
            puts "FOOTER #{Nokogiri::HTML(browser.last_response.body).at_css('footer p')&.text.to_s.split.join(' ')}"
          RUBY
          env = { 'BUNDLE_GEMFILE' => File.expand_path('../../../Gemfile', __dir__) }
          out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: "#{@apptmp}/sample_project")
          assert status.success?, err
          footer = out[/^FOOTER (.*)$/, 1]
          assert_includes footer, "Copyright \u00A9 #{out[/^YEAR (\d+)$/, 1]} "
        end
      end
    end

    it 'should name in the admin stylesheet only fonts it loads itself' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      stylesheet = File.read("#{@apptmp}/sample_project/public/admin/stylesheets/application.css")
      loaded = stylesheet.scan(/@font-face\s*\{\s*font-family:\s*['"]([^'"]+)['"]/).flatten
      named = stylesheet.scan(/font-family:([^;}]+)/).flatten.flat_map { |list| list.split(',') }.map { |font| font.strip.delete(%q('")) }
      assert_empty named.uniq - loaded - %w[serif sans-serif monospace system-ui inherit]
    end

    it 'should correctly generate a new padrino admin application with a custom model' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord', '-e=slim') }
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project", '-m=User') }
      assert_no_match_in_file(/[^_]account/i, "#{@apptmp}/sample_project/admin/controllers/users.rb")
      assert_match_in_file(/[^_]user/i, "#{@apptmp}/sample_project/admin/controllers/users.rb")
      assert_no_match_in_file(/[^_]account/i, "#{@apptmp}/sample_project/admin/views/users/_form.slim")
      assert_match_in_file(/[^_]user/i, "#{@apptmp}/sample_project/admin/views/users/_form.slim")
      assert_no_match_in_file(/[^_]account/i, "#{@apptmp}/sample_project/admin/views/users/edit.slim")
      assert_match_in_file(/[^_]user/i, "#{@apptmp}/sample_project/admin/views/users/edit.slim")
      assert_no_match_in_file(/[^_]account/i, "#{@apptmp}/sample_project/admin/views/users/index.slim")
      assert_match_in_file(/[^_]user/i, "#{@apptmp}/sample_project/admin/views/users/index.slim")
      assert_no_match_in_file(/[^_]account/i, "#{@apptmp}/sample_project/admin/views/users/new.slim")
      assert_match_in_file(/[^_]user/i, "#{@apptmp}/sample_project/admin/views/users/new.slim")
      assert_no_match_in_file(/Account/, "#{@apptmp}/sample_project/models/user.rb")
      assert_match_in_file(/User/, "#{@apptmp}/sample_project/models/user.rb")
      assert_file_exists("#{@apptmp}/sample_project/db/migrate/001_create_users.rb")
      assert_no_match_in_file(/[^_]account/i, "#{@apptmp}/sample_project/db/migrate/001_create_users.rb")
      assert_match_in_file "role.project_module :users, '/users'", "#{@apptmp}/sample_project/admin/app.rb"
    end

    it 'should correctly generate a new padrino admin application with model in non-default application path' do
      # TODO: FIXME What's the use case here? Clarify.
      # Remember that --root/-r in the admin_app generator refers to the project's location, not the admin's location
      # inside it. See https://github.com/padrino/padrino-framework/issues/854#issuecomment-14749356
      skip
      # capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord', '-e=haml') }
      # capture_io { generate(:admin_app,"-a=/admin", "--root=#{@apptmp}/sample_project") }
      # assert_dir_exists("#{@apptmp}/sample_project")
      # assert_dir_exists("#{@apptmp}/sample_project/admin")
      # assert_file_exists("#{@apptmp}/sample_project/admin/app.rb")
      # assert_file_exists("#{@apptmp}/sample_project/admin/controllers")
      # assert_file_exists("#{@apptmp}/sample_project/admin/controllers/accounts.rb")
      # assert_file_exists("#{@apptmp}/sample_project/admin/controllers/base.rb")
      # assert_file_exists("#{@apptmp}/sample_project/admin/controllers/sessions.rb")
      # assert_dir_exists("#{@apptmp}/sample_project/admin/views")
      # assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/_form.haml")
      # assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/edit.haml")
      # assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/index.haml")
      # assert_file_exists("#{@apptmp}/sample_project/admin/views/accounts/new.haml")
      # assert_file_exists("#{@apptmp}/sample_project/admin/views/base/index.haml")
      # assert_file_exists("#{@apptmp}/sample_project/admin/views/sessions/new.haml")
      # assert_file_exists("#{@apptmp}/sample_project/admin/views/base/index.haml")
      # assert_file_exists("#{@apptmp}/sample_project/admin/views/layouts/application.haml")
      # assert_file_exists("#{@apptmp}/sample_project/admin/views/sessions/new.haml")
      # assert_dir_exists("#{@apptmp}/sample_project/public/admin")
      # assert_dir_exists("#{@apptmp}/sample_project/public/admin/stylesheets")
      # assert_file_exists("#{@apptmp}/sample_project/models/account.rb")
      # assert_no_file_exists("#{@apptmp}/sample_project/models/account.rb")
      # assert_file_exists("#{@apptmp}/sample_project/db/seeds.rb")
      # assert_file_exists("#{@apptmp}/sample_project/db/migrate/001_create_accounts.rb")
      # assert_match_in_file 'role.project_module :accounts, \'/accounts\'', "#{@apptmp}/sample_project/admin/app.rb"
    end

    describe 'activerecord middleware' do
      it 'should add it for #activerecord' do
        capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord', '-e=haml') }
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        assert_match_in_file(/  use ConnectionPoolManagement/m, "#{@apptmp}/sample_project/admin/app.rb")
      end
    end

    describe 'with the vite script component' do
      def assert_activesupport_listed_once(gemfile)
        Bundler.ui.expects(:warn).never
        dsl = Bundler::Dsl.new
        dsl.eval_gemfile(gemfile)
        assert_equal(1, dsl.dependencies.count { |dep| dep.name == 'activesupport' })
      end

      it 'should list activesupport once when admin is added after vite' do
        capture_io { generate(:project, 'sample_project', '-e=haml', "--root=#{@apptmp}", '-d=sequel', '--script=vite') }
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        assert_activesupport_listed_once("#{@apptmp}/sample_project/Gemfile")
      end

      it 'should list activesupport once when vite is added after admin' do
        capture_io { generate(:project, 'sample_project', '-e=haml', "--root=#{@apptmp}", '-d=sequel') }
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        capture_io { generate(:component, '--script=vite', "-r=#{@apptmp}/sample_project") }
        assert_activesupport_listed_once("#{@apptmp}/sample_project/Gemfile")
      end
    end

    it 'should not conflict with existing seeds file' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord', '-e=erb') }

      # Add seeds file
      FileUtils.mkdir_p "#{@apptmp}/sample_project/db" unless File.exist?("#{@apptmp}/sample_project/db")
      File.open("#{@apptmp}/sample_project/db/seeds.rb", 'w+') do |seeds_rb|
        seeds_rb.puts '# Old Seeds Content'
      end

      out, = capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      refute_match(%r{Overwrite\s.*?/db/seeds.rb}, out)

      assert_file_exists "#{@apptmp}/sample_project/db/seeds.old"
      assert_match_in_file 'Account.new(', "#{@apptmp}/sample_project/db/seeds.rb"
    end

    %w[haml slim].each do |renderer|
      it "should warn once when generating admin templates in #{renderer}, and stay silent on destroy" do
        capture_io { generate(:project, 'sample_project', "-e=#{renderer}", "--root=#{@apptmp}", '-d=sequel') }
        out, = capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        assert_equal 1, out.scan("Admin templates in #{renderer} are deprecated").size, out
        assert_includes out, 'Padrino 1.0'
        assert_includes out, '-e erb'

        Thor::LineEditor.stubs(:readline).returns(nil)
        destroy_out, = capture_io { generate(:admin_app, '--destroy', "--root=#{@apptmp}/sample_project") }
        refute_includes destroy_out, 'are deprecated'
      end
    end

    it 'should not warn when generating admin templates in erb' do
      capture_io { generate(:project, 'sample_project', '-e=haml', "--root=#{@apptmp}", '-d=sequel') }
      out, = capture_io { generate(:admin_app, '-e=erb', "--root=#{@apptmp}/sample_project") }
      refute_includes out, 'are deprecated'
    end

    %w[activerecord sequel].each do |orm|
      it "should generate and destroy an admin with a namespaced model for #{orm}" do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", "-d=#{orm}", '-t=minitest', '-e=erb') }
        capture_io { generate(:admin_app, '-m=::Shop::User', '-e=erb', "--root=#{@apptmp}/sample_project") }

        migration = "#{@apptmp}/sample_project/db/migrate/001_create_shop_users.rb"
        assert_file_exists(migration)
        assert_no_file_exists("#{@apptmp}/sample_project/db/migrate/001_create_shop/users.rb")
        assert_match_in_file(/create_table :shop_users\b/, migration)
        assert_match_in_file(/class CreateShopUsers < ActiveRecord::Migration/, migration) if orm == 'activerecord'

        model_file = "#{@apptmp}/sample_project/models/shop/user.rb"
        if orm == 'activerecord'
          assert_match_in_file(
            /\Aclass Shop::User < ActiveRecord::Base\n  self\.table_name = 'shop_users'\n/,
            model_file
          )
        else
          assert_match_in_file(
            /\Aclass Shop::User < Sequel::Model\(:shop_users\)\n/,
            model_file
          )
        end
        assert_match_in_file("role.project_module :users, '/users'", "#{@apptmp}/sample_project/admin/app.rb")
        assert_no_match_in_file(%r{:shop/users}, "#{@apptmp}/sample_project/admin/app.rb")
        assert_match_in_file('url(:users, :edit,', "#{@apptmp}/sample_project/admin/views/layouts/application.erb")
        assert_no_match_in_file(%r{:shop/users}, "#{@apptmp}/sample_project/admin/views/layouts/application.erb")
        assert_match_in_file('if user != current_account && user.destroy', "#{@apptmp}/sample_project/admin/controllers/users.rb")

        Thor::LineEditor.stubs(:readline).returns(nil)
        capture_io { generate(:admin_app, '-m=Shop::User', '-d', "--root=#{@apptmp}/sample_project") }
        assert_no_file_exists(model_file)
        assert_no_file_exists("#{@apptmp}/sample_project/test/models/shop/user_test.rb")
        assert_no_file_exists(migration)
        assert_no_dir_exists("#{@apptmp}/sample_project/admin")
      end

      it "should name a table in the admin's model only when its migration does for #{orm}" do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", "-d=#{orm}", '-t=minitest', '-e=erb') }
        Thor::LineEditor.stubs(:readline).returns(nil)
        capture_io { generate(:admin_app, '-a=first', '-m=Shop::User', '-s', '-e=erb', "--root=#{@apptmp}/sample_project") }
        assert_no_match_in_file(/shop_users/, "#{@apptmp}/sample_project/models/shop/user.rb")
        # The model is there, so no migration is written; Enter answers every question.
        Thor::LineEditor.stubs(:readline).returns('')
        capture_io { generate(:admin_app, '-a=again', '-m=Shop::User', '-e=erb', "--root=#{@apptmp}/sample_project") }
        assert_no_match_in_file(/shop_users/, "#{@apptmp}/sample_project/models/shop/user.rb")
        assert_no_file_exists("#{@apptmp}/sample_project/db/migrate/001_create_shop_users.rb")
        capture_io { generate(:admin_app, '-a=second', '-m=Shop::VIP', '-e=erb', "--root=#{@apptmp}/sample_project") }
        assert_match_in_file(/create_table :shop_vips\b/, "#{@apptmp}/sample_project/db/migrate/001_create_shop_vips.rb")
        assert_match_in_file(/\bshop_vips\b/, "#{@apptmp}/sample_project/models/shop/vip.rb")
        capture_io { generate(:admin_app, '-a=third', '-m=Member', '-e=erb', "--root=#{@apptmp}/sample_project") }
        assert_match_in_file(orm == 'sequel' ? /class Member < Sequel::Model\n/ : /class Member < ActiveRecord::Base\n  attr/, "#{@apptmp}/sample_project/models/member.rb")
      end

      it "should generate an admin with -m Shop::User beside a model Shop for #{orm}" do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", "-d=#{orm}", '-t=minitest', '-e=erb') }
        capture_io { generate(:model, 'Shop', 'title:string', "-r=#{@apptmp}/sample_project") }
        capture_io { generate(:admin_app, '-m=Shop::User', '-e=erb', "--root=#{@apptmp}/sample_project") }

        migration = "#{@apptmp}/sample_project/db/migrate/002_create_shop_users.rb"
        assert_file_exists(migration)
        assert_match_in_file(/create_table :shop_users\b/, migration)
        assert_match_in_file(
          /\Aclass Shop::User < /,
          "#{@apptmp}/sample_project/models/shop/user.rb"
        )
      end
    end
  end
end
