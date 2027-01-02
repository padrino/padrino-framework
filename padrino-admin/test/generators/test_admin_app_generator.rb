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
          File.write(app, File.read(app).sub(/^ *set :admin_model.*\n/, "    # set :admin_model, 'Member'\n"))
          before = files
          admin('-a=team_desk')
          admin('-a=team_desk', '-d')
          assert_empty changed(before)
        end

        {
          'for both models' => "puts 'Member has been successfully created, now you can login with:'; Account.first", 'that name none' => "load 'db/people.rb'"
        }.each do |kind, seeds|
          it "should leave seeds #{kind}" do
            admin
            admin('-a=team_desk', '-m=Member')
            File.write("#{@project}/db/seeds.rb", seeds)
            admin('-a=team_desk', '-m=Member', '-d')
            assert_equal seeds, File.read("#{@project}/db/seeds.rb")
          end
        end

        it 'should give a model with a namespace pages under its own name' do
          admin('-m=Shop::Member')
          controller = File.read("#{@project}/admin/controllers/members.rb")
          profile = %w[controllers/profile.rb views/profile/edit.erb].map { |file| File.read("#{@project}/admin/#{file}") }.join
          assert_includes File.read("#{@project}/admin/app.rb"), "role.project_module :members, '/members'\n"
          refute_includes File.read("#{@project}/admin/app.rb"), ':shop/'
          assert_includes controller, 'params[:shop_member]'
          assert_includes profile, 'params[:shop_member]'
          assert_includes profile, "'shop_member[email]'"
          assert_includes profile, 'as: :shop_member,'
          refute_match(/shop.member(?!\]|\[|,)/, profile)
          refute_includes profile, 'shop/member'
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
            refute_includes admin('-d', '-m=::User'), 'stay'
            assert_no_file_exists("#{@project}/models/user.rb")
            assert_no_file_exists("#{@project}/db/seeds.rb")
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
          Thor::LineEditor.stubs(:readline).returns('y')
          admin('-a=shop')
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

        it 'should leave the seeds in place when one that registers only the pages is generated again' do
          admin
          app = "#{@project}/admin/app.rb"
          File.write(app, File.read(app).gsub(/^ *(register Padrino::Admin::AccessControl|set :admin_model,.*)\n/, ''))
          File.write("#{@project}/db/seeds.rb", "puts 'mine'\n")
          admin
          assert_equal "puts 'mine'\n", File.read("#{@project}/db/seeds.rb")
          refute_path_exists "#{@project}/db/seeds.old"
        end

        it 'should find the accounts of one that registers only the pages' do
          admin
          app = "#{@project}/admin/app.rb"
          File.write(app, File.read(app).sub(/^ *register Padrino::Admin::AccessControl\n/, ''))
          before = files
          admin('-a=team_desk')
          assert_includes admin('-a=team_desk', '-d'), 'Another admin uses Account'
          assert_empty changed(before)
        end

        it 'should not read the columns of the accounts' do
          admin
          admin('-a=team_desk')
          refute_includes admin('-a=team_desk', '-d'), "can't be read"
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
      assert_file_exists("#{@apptmp}/sample_project/public/admin/stylesheets/bootstrap.min.css")
      assert_file_exists("#{@apptmp}/sample_project/public/admin/javascripts/application.js")
      assert_file_exists("#{@apptmp}/sample_project/public/admin/javascripts/bootstrap.bundle.min.js")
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

    # New admins read a project's own templates from generators/templates/v2/ (and account/), older ones from generators/templates/.
    it 'should use custom v2 templates from generators/templates/v2 and ignore legacy overrides for a new admin' do
      capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
      project = "#{@apptmp}/sample_project"
      gem_templates = File.expand_path('../../lib/padrino-admin/generators/templates', __dir__)

      # Legacy overrides placed at generators/templates/ must not shadow v2 templates
      FileUtils.mkdir_p("#{project}/generators/templates/erb/app/layouts")
      FileUtils.cp("#{gem_templates}/legacy/erb/app/layouts/application.erb.tt",
                   "#{project}/generators/templates/erb/app/layouts/application.erb.tt")
      FileUtils.cp_r("#{gem_templates}/legacy/app", "#{project}/generators/templates/app")

      # V2 overrides placed at generators/templates/v2/ must be picked up
      v2_layout_dir = "#{project}/generators/templates/v2/erb/app/layouts"
      FileUtils.mkdir_p(v2_layout_dir)
      v2_layout = File.read("#{gem_templates}/v2/erb/app/layouts/application.erb.tt")
      File.write("#{v2_layout_dir}/application.erb.tt", v2_layout.sub('<body>', '<body class="custom-v2">'))

      # Shared account/ override at generators/templates/account/ still applies
      acct_dir = "#{project}/generators/templates/account"
      FileUtils.mkdir_p(acct_dir)
      acct_tpl = File.read("#{gem_templates}/account/sequel.rb.tt")
      File.write("#{acct_dir}/sequel.rb.tt", "# custom account override\n#{acct_tpl}")

      capture_io { generate(:admin_app, "--root=#{project}") }
      assert_match_in_file(/custom-v2/, "#{project}/admin/views/layouts/application.erb")
      assert_match_in_file(/admin_set_theme/, "#{project}/admin/controllers/base.rb")
      assert_match_in_file(/# custom account override/, "#{project}/models/account.rb")
    end

    it 'should prefer generators/templates/v2/account over generators/templates/account for a new admin' do
      capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
      project = "#{@apptmp}/sample_project"
      gem_templates = File.expand_path('../../lib/padrino-admin/generators/templates', __dir__)
      acct_tpl = File.read("#{gem_templates}/account/sequel.rb.tt")

      FileUtils.mkdir_p("#{project}/generators/templates/account")
      File.write("#{project}/generators/templates/account/sequel.rb.tt", "# shared account override\n#{acct_tpl}")
      FileUtils.mkdir_p("#{project}/generators/templates/v2/account")
      File.write("#{project}/generators/templates/v2/account/sequel.rb.tt", "# v2 account override\n#{acct_tpl}")

      capture_io { generate(:admin_app, "--root=#{project}") }
      assert_match_in_file(/# v2 account override/, "#{project}/models/account.rb")
    end

    it 'should keep applying generators/templates overrides to an existing legacy admin and ignore v2 overrides' do
      capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
      project = "#{@apptmp}/sample_project"
      gem_templates = File.expand_path('../../lib/padrino-admin/generators/templates', __dir__)

      legacy_layout = File.read("#{gem_templates}/legacy/erb/app/layouts/application.erb.tt")
      FileUtils.mkdir_p("#{project}/generators/templates/erb/app/layouts")
      File.write("#{project}/generators/templates/erb/app/layouts/application.erb.tt",
                 legacy_layout.sub('Padrino Admin', 'Custom Legacy Admin'))

      v2_layout = File.read("#{gem_templates}/v2/erb/app/layouts/application.erb.tt")
      FileUtils.mkdir_p("#{project}/generators/templates/v2/erb/app/layouts")
      File.write("#{project}/generators/templates/v2/erb/app/layouts/application.erb.tt",
                 v2_layout.sub('Padrino Admin', 'Should Not Be Used'))

      capture_io { generate_legacy_admin(project) }
      assert_match_in_file(/Custom Legacy Admin/, "#{project}/admin/views/layouts/application.erb")
      assert_no_match_in_file(/Should Not Be Used/, "#{project}/admin/views/layouts/application.erb")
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
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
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
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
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
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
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
          capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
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
          capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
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
          capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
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
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project", '-m=User') }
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
      it "should stay silent when destroying a new admin in a #{renderer} project" do
        capture_io { generate(:project, 'sample_project', "-e=#{renderer}", "--root=#{@apptmp}", '-d=sequel') }
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        Thor::LineEditor.stubs(:readline).returns(nil)
        destroy_out, = capture_io { generate(:admin_app, '--destroy', "--root=#{@apptmp}/sample_project") }
        refute_includes destroy_out, 'no longer supported'
        refute_includes destroy_out, 'are deprecated'
      end

      it "should warn once when re-running admin_app on an existing legacy #{renderer} admin, and stay silent on destroy" do
        capture_io { generate(:project, 'sample_project', "-e=#{renderer}", "--root=#{@apptmp}", '-d=sequel') }
        project = "#{@apptmp}/sample_project"
        out, = capture_io { generate_legacy_admin(project) }
        assert_equal 1, out.scan("Admin templates in #{renderer} are deprecated").size, out
        assert_includes out, 'new admins use ERB templates'
        assert_includes out, 'keep their templates'

        destroy_out, = capture_io { generate(:admin_app, '--destroy', "--root=#{project}") }
        refute_includes destroy_out, 'are deprecated'
      end
    end

    it 'should not warn when generating admin templates in erb' do
      capture_io { generate(:project, 'sample_project', '-e=haml', "--root=#{@apptmp}", '-d=sequel') }
      out, = capture_io { generate(:admin_app, '-e=erb', "--root=#{@apptmp}/sample_project") }
      refute_includes out, 'are deprecated'
      refute_includes out, 'no longer supported'
    end

    describe 'admin_ui template set selection' do
      it 'should record admin_ui, and no admin_renderer, on a new admin' do
        capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        components = YAML.load_file("#{@apptmp}/sample_project/.components")
        assert_equal({ 'admin' => 2 }, components[:admin_ui])
        refute components.key?(:admin_renderer)
      end

      %w[haml slim].each do |renderer|
        it "should refuse #{renderer} pages for a new admin" do
          capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
          out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_app, "-e=#{renderer}", "--root=#{@apptmp}/sample_project") }.status }
          assert_includes out, "Admin templates in #{renderer} are no longer supported"
          assert_no_dir_exists("#{@apptmp}/sample_project/admin")
        end

        it "should generate ERB pages in a #{renderer} project, also when run again" do
          capture_io { generate(:project, 'sample_project', "-e=#{renderer}", "--root=#{@apptmp}", '-d=sequel') }
          Thor::LineEditor.stubs(:readline).returns(nil)
          2.times do
            capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
            assert_equal ['.erb'], Dir["#{@apptmp}/sample_project/admin/views/**/*.*"].map { |view| File.extname(view) }.uniq
          end
          assert_equal renderer, YAML.load_file("#{@apptmp}/sample_project/.components")[:renderer].to_s
        end
      end

      %w[none erb].each do |renderer|
        it "should remove all the files of a new admin in a project with the renderer #{renderer}, also with another model for its accounts" do
          capture_io { generate(:project, 'sample_project', "-e=#{renderer}", "--root=#{@apptmp}", '-d=sequel') }
          project = "#{@apptmp}/sample_project"
          capture_io { generate(:admin_app, '-m=User', "--root=#{project}") }
          assert_match_in_file 'admin_find(User,', "#{project}/admin/controllers/users.rb"
          assert_file_exists "#{project}/admin/views/profile/edit.erb"
          Thor::LineEditor.stubs(:readline).returns(nil)
          capture_io { generate(:admin_app, '-m=User', '--destroy', "--root=#{project}") }
          assert_empty(Dir["#{project}/{admin,public/admin}/**/*"].select { |path| File.file?(path) })
          assert_no_file_exists "#{project}/db/seeds.rb"
          seeds = "User.create(login: 'ann')\nputs 'Account has been successfully created, now you can login with:'\n"
          File.write("#{project}/db/seeds.rb", seeds)
          capture_io do # again: nothing is left to remove, and the project's own seeds stay
            generate(:admin_app, '-m=User', '--destroy', "--root=#{project}")
          rescue SystemExit
            flunk 'it stops'
          end
          assert_equal seeds, File.read("#{project}/db/seeds.rb")
          refute YAML.load_file("#{project}/.components").key?(:admin_ui)
        end
      end

      it 'should add no page of the new design to an older admin' do
        capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
        pages = Dir.chdir("#{@apptmp}/sample_project/admin/views") { Dir['**/*.erb'].sort }
        assert_equal %w[accounts/_form.erb accounts/edit.erb accounts/index.erb accounts/new.erb base/index.erb errors/403.erb errors/404.erb errors/500.erb layouts/application.erb
                        layouts/error.erb sessions/new.erb], pages
      end

      it 'should not record admin_ui when g admin exits early or runs with --destroy on a legacy admin' do
        capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
        components_path = "#{@apptmp}/sample_project/.components"
        capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_app, '-e=liquid', "--root=#{@apptmp}/sample_project") }.status }
        assert_nil YAML.load_file(components_path)[:admin_ui]

        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
        Thor::LineEditor.stubs(:readline).returns(nil)
        capture_io { generate(:admin_app, '--destroy', "--root=#{@apptmp}/sample_project") }
        assert_nil YAML.load_file(components_path)[:admin_ui]
      end

      it 'should know a new admin without its record, as after its folder got another name' do
        capture_io { generate(:project, 'sample_project', '-e=haml', "--root=#{@apptmp}", '-d=sequel') }
        project = "#{@apptmp}/sample_project"
        capture_io { generate(:admin_app, "--root=#{project}") }
        config = YAML.load_file("#{project}/.components")
        config.delete(:admin_ui)
        File.write("#{project}/.components", config.to_yaml)
        Thor::LineEditor.stubs(:readline).returns(nil)
        capture_io { generate(:admin_app, '--destroy', "--root=#{project}") }
        assert_empty(Dir["#{project}/{admin,public/admin}/**/*"].select { |file| File.file?(file) })
      end

      it 'should keep a legacy admin without admin_ui on legacy templates when g admin runs again' do
        capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
        project = "#{@apptmp}/sample_project"
        capture_io { generate_legacy_admin(project) }
        components_path = "#{project}/.components"
        File.delete("#{project}/admin/views/layouts/application.erb")

        Thor::LineEditor.stubs(:readline).returns(nil)
        capture_io { generate(:admin_app, "--root=#{project}") }
        refute YAML.load_file(components_path).key?(:admin_ui)
        assert_match_in_file 'jquery-3.7.1.min', "#{project}/admin/views/layouts/application.erb"
        assert_no_match_in_file 'data-bs-theme', "#{project}/admin/views/layouts/application.erb"
      end

      it 'should record the new renderer when g admin moves a legacy admin to ERB' do
        capture_io { generate(:project, 'sample_project', '-e=haml', "--root=#{@apptmp}", '-d=sequel') }
        project = "#{@apptmp}/sample_project"
        components_path = "#{project}/.components"
        capture_io { generate_legacy_admin(project) }
        Thor::LineEditor.stubs(:readline).returns(nil)
        capture_io { generate(:admin_app, '-e=erb', "--root=#{project}") }
        components = YAML.load_file(components_path)
        assert_equal 'erb', components[:admin_renderer]
        refute components.key?(:admin_ui)
        assert_file_exists "#{project}/admin/views/layouts/application.erb"
        assert_file_exists "#{project}/admin/views/accounts/index.erb"
      end

      it 'should isolate admin_ui per admin app, preserve legacy admin_renderer, and clean up only the destroyed app' do
        capture_io { generate(:project, 'sample_project', '-e=haml', "--root=#{@apptmp}", '-d=sequel') }
        project = "#{@apptmp}/sample_project"
        components_path = "#{project}/.components"

        capture_io { generate_legacy_admin(project) }

        # A second admin, its name in capitals: ERB pages, and the older one stays in Haml.
        Thor::LineEditor.stubs(:readline).returns(nil)
        capture_io { generate(:admin_app, '-a=StaffPanel', '-e=erb', "--root=#{project}") }
        updated = YAML.load_file(components_path)
        assert_equal 'haml', updated[:admin_renderer]
        assert_equal({ 'staff_panel' => 2 }, updated[:admin_ui])
        assert_file_exists "#{project}/staff_panel/views/layouts/application.erb"
        assert_file_exists "#{project}/public/staff_panel/stylesheets/bootstrap.min.css"

        capture_io { generate(:admin_app, '-a=billing_admin', '-e=erb', "--root=#{project}") }
        assert_equal({ 'staff_panel' => 2, 'billing_admin' => 2 }, YAML.load_file(components_path)[:admin_ui])
        assert_file_exists "#{project}/billing_admin/views/layouts/application.erb"

        # Without one of the two new admins, the other stays marked and the older one unmarked.
        capture_io { generate(:admin_app, '-a=StaffPanel', '--destroy', "--root=#{project}") }
        assert_equal({ 'billing_admin' => 2 }, YAML.load_file(components_path)[:admin_ui])
        assert_equal 'haml', YAML.load_file(components_path)[:admin_renderer]
        assert_no_file_exists "#{project}/staff_panel/views/layouts/application.erb"

        # An admin generated again under the older one's name is a new one.
        capture_io { generate(:admin_app, '--destroy', "--root=#{project}") }
        assert_equal({ 'billing_admin' => 2 }, YAML.load_file(components_path)[:admin_ui])
        capture_io { generate(:admin_app, '-e=erb', "--root=#{project}") }
        assert_equal({ 'billing_admin' => 2, 'admin' => 2 }, YAML.load_file(components_path)[:admin_ui])
        assert_file_exists "#{project}/admin/views/layouts/application.erb"
        assert_file_exists "#{project}/public/admin/stylesheets/bootstrap.min.css"
      end
    end
  end
end
