require_relative '../helper'
require 'json'
require 'nokogiri'
require 'open3'
require 'uri'
require 'padrino-gen/generators/cli'

describe 'AdminProfile' do
  before do
    @apptmp = "#{Dir.tmpdir}/padrino-tests/#{SecureRandom.hex}"
    FileUtils.mkdir_p(@apptmp)
  end

  after do
    FileUtils.rm_rf(@apptmp)
  end

  def run_project_script(project_dir, script)
    env = {
      'RACK_ENV' => 'test',
      'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__)
    }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: project_dir)
    results = out[/^RESULTS (.*)$/, 1]
    assert results, "Script failed (#{status}):\nSTDOUT:\n#{out}\nSTDERR:\n#{err}"
    JSON.parse(results)
  end

  %w[activerecord sequel].each do |orm|
    describe "real generated v2 project (#{orm})" do
      it 'enforces auth, allows zero-module roles, slices permitted params, renews session on password change, and shows missing current password once' do
        saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
        skip 'sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'

        project = "#{@apptmp}/profile_#{orm}_app"
        capture_io { generate(:project, "profile_#{orm}_app", "--root=#{@apptmp}", "-d=#{orm}", '-e=erb') }
        capture_io { generate(:admin_app, "--root=#{project}") }

        if orm == 'activerecord'
          acct_mig = "#{project}/db/migrate/001_create_accounts.rb"
          File.write(acct_mig, File.read(acct_mig).sub(/< ActiveRecord::Migration\b(?!\[)/, '< ActiveRecord::Migration[6.0]'))
        end

        app_rb = File.read("#{project}/admin/app.rb")
        app_rb = app_rb.sub(
          "    access_control.roles_for :admin do |role|\n",
          "    access_control.roles_for :viewer do |role|\n    end\n\n    access_control.roles_for :admin do |role|\n"
        )
        File.write("#{project}/admin/app.rb", app_rb)

        app_const = "Profile#{orm.capitalize}App"
        migrate_code = if orm == 'activerecord'
                         <<~'RUBY'
                           require 'active_record'
                           require File.expand_path('config/boot')
                           ActiveRecord::Migration.verbose = false
                           ActiveRecord::MigrationContext.new('db/migrate').migrate
                         RUBY
                       else
                         <<~'RUBY'
                           require 'sequel'
                           Sequel.extension :migration
                           Sequel.sqlite("db/profile_sequel_app_test.db") { |db| Sequel::Migrator.run(db, 'db/migrate') }
                           require File.expand_path('config/boot')
                         RUBY
                       end

        script = <<~RUBY
          ENV['RACK_ENV'] = 'test'
          %w[json nokogiri rack/test uri].each { |lib| require lib }
          module BCrypt
            class Password < String
              def self.create(secret)
                new("hashed:\#{secret}")
              end

              def ==(other)
                to_s == "hashed:\#{other}"
              end
              alias is_password? ==
            end
          end
          #{migrate_code}

          viewer = Account.create(name: 'Sam', surname: 'Reader', email: 'viewer@example.com',
                                  password: 'oldpassword123', password_confirmation: 'oldpassword123', role: 'viewer')
          original_id = viewer.id
          original_hash = viewer.crypted_password

          # 1. Signed-out visitor -> redirected to login.
          anon = Rack::Test::Session.new(Padrino.application)
          anon.get('/admin/profile')
          anon_get = [anon.last_response.status, URI(anon.last_response['Location'].to_s).path]
          anon.put('/admin/profile', account: { name: 'Hacker' })
          anon_put = [anon.last_response.status, URI(anon.last_response['Location'].to_s).path]

          # 2. Signed-in zero-module role reaches /admin/profile.
          browser = Rack::Test::Session.new(Padrino.application)
          browser.env('rack.session', #{app_const}::Admin.session_id => viewer.id)
          browser.get('/admin/profile')
          get_status = browser.last_response.status
          html = Nokogiri::HTML(browser.last_response.body)
          nav_href = html.at_css('.admin-nav-account a')&.[]('href')
          hint_text = html.at_css('#current-password-hint')&.text.to_s.strip
          email_type = html.at_css('input[name="account[email]"]')&.then { |input| [input['type'], input['inputmode']] }

          # 3. Update name/surname without current_password AND attempt mass-assignment of role/id/crypted_password.
          browser.put('/admin/profile', account: {
            name: 'Samuel', surname: 'Updated', email: 'viewer@example.com',
            password: '', password_confirmation: '',
            role: 'admin', id: '9999', crypted_password: 'hashed:injected'
          })
          name_update_status = browser.last_response.status
          renewed_for_a_name = browser.last_request.env['rack.session.options'][:renew] == true
          viewer = Account.find_by_id(original_id)
          after_name = [viewer.id, viewer.name, viewer.surname, viewer.role, viewer.crypted_password == original_hash]

          # 4. Email change without current_password -> 200 OK, sentence shown ONCE (not duplicated as both error and hint).
          browser.put('/admin/profile', account: {
            name: 'Samuel', surname: 'Updated', email: 'hijacked@example.com',
            password: '', password_confirmation: ''
          }, current_password: '')
          email_no_pw_status = browser.last_response.status
          email_no_pw_body = browser.last_response.body
          email_no_pw_html = Nokogiri::HTML(email_no_pw_body)
          email_no_pw_invalid = !email_no_pw_html.at_css('#current_password.is-invalid').nil?
          email_no_pw_msg = email_no_pw_html.at_css('#current-password-hint.invalid-feedback')&.text.to_s.strip
          email_no_pw_occurrences = email_no_pw_body.scan('Required when changing your email address or password.').size
          email_no_pw_form_text_count = email_no_pw_html.css('#current_password ~ .form-text').size
          email_no_pw_nav_email = email_no_pw_html.at_css('.admin-nav-account a span')&.text.to_s.strip
          email_after_no_pw = Account.find_by_id(original_id).email

          # 5. Email change with wrong current_password -> 200 OK, inline error, DB unchanged.
          browser.put('/admin/profile', account: {
            name: 'Samuel', surname: 'Updated', email: 'hijacked@example.com',
            password: '', password_confirmation: ''
          }, current_password: 'wrongpassword')
          email_wrong_pw_status = browser.last_response.status
          email_wrong_pw_html = Nokogiri::HTML(browser.last_response.body)
          email_wrong_pw_invalid = !email_wrong_pw_html.at_css('#current_password.is-invalid').nil?
          email_wrong_pw_msg = email_wrong_pw_html.at_css('#current-password-hint.invalid-feedback')&.text.to_s.strip
          email_after_wrong_pw = Account.find_by_id(original_id).email

          # 6. Email change with valid current_password -> 302, DB updated.
          browser.put('/admin/profile', account: {
            name: 'Samuel', surname: 'Updated', email: 'sam.new@example.com',
            password: '', password_confirmation: ''
          }, current_password: 'oldpassword123')
          email_ok_status = browser.last_response.status
          email_after_ok = Account.find_by_id(original_id).email

          # 7. Password change with wrong current_password -> 200 OK, old password still works.
          browser.put('/admin/profile', account: {
            name: 'Samuel', surname: 'Updated', email: 'sam.new@example.com',
            password: 'newpassword456', password_confirmation: 'newpassword456'
          }, current_password: 'wrongpassword')
          pw_wrong_status = browser.last_response.status
          pw_wrong_invalid = !Nokogiri::HTML(browser.last_response.body).at_css('#current_password.is-invalid').nil?
          old_pw_still_works = !Account.authenticate('sam.new@example.com', 'oldpassword123').nil?

          # 8. Password change with mismatched confirmation -> 200 OK, old password still works.
          browser.put('/admin/profile', account: {
            name: 'Samuel', surname: 'Updated', email: 'sam.new@example.com',
            password: 'newpassword456', password_confirmation: 'different789'
          }, current_password: 'oldpassword123')
          pw_mismatch_status = browser.last_response.status
          typed_password_back = Nokogiri::HTML(browser.last_response.body).at_css('input[name="account[password]"]')['value']
          pw_mismatch_still_old = !Account.authenticate('sam.new@example.com', 'oldpassword123').nil?

          # Only a confirmation, or a new password of spaces, changes nothing and says so. Fields that are not a form are ignored.
          blank_passwords = [['', 'newpassword456'], ['   ', '   ']].map do |password, confirmation|
            browser.put('/admin/profile', account: { name: 'Samuel', password: password, password_confirmation: confirmation }, current_password: 'oldpassword123')
            [browser.last_response.status, !Nokogiri::HTML(browser.last_response.body).at_css('input[name="account[password]"].is-invalid').nil?]
          end
          not_a_form = ['x', { password: %w[a b] }].map do |values|
            browser.put('/admin/profile', account: values)
            browser.last_response.status
          end

          # A save writes only what the form changed, not the rest of the account as it was when the request began.
          Account.class_eval do
            alias_method :plain_has_password?, :has_password?
            define_method(:has_password?) do |password|
              #{orm == 'sequel' ? "Account.dataset.update(role: 'demoted')" : "Account.update_all(role: 'demoted')"}
              plain_has_password?(password)
            end
          end
          browser.put('/admin/profile', account: { name: 'Samuel', email: 'sam.third@example.com' }, current_password: 'oldpassword123')
          meanwhile = [browser.last_response.status, Account.find_by_id(original_id).email, Account.find_by_id(original_id).role]
          Account.class_eval { alias_method :has_password?, :plain_has_password? }
          #{orm == 'sequel' ? "Account.dataset.update(role: 'viewer', email: 'sam.new@example.com')" : "Account.update_all(role: 'viewer', email: 'sam.new@example.com')"}

          # 9. Password change with valid current_password -> 302, session renewed, new password authenticates.
          browser.put('/admin/profile', account: {
            name: 'Samuel', surname: 'Updated', email: 'sam.new@example.com',
            password: 'newpassword456', password_confirmation: 'newpassword456',
            role: 'admin'
          }, current_password: 'oldpassword123')
          pw_ok_status = browser.last_response.status
          session_renewed = browser.last_request.env['rack.session.options'][:renew] == true
          new_pw_works = !Account.authenticate('sam.new@example.com', 'newpassword456').nil?
          old_pw_rejected = Account.authenticate('sam.new@example.com', 'oldpassword123').nil?
          role_still_viewer = Account.find_by_id(original_id).role

          # A name the model computes and can't set has no input, and one sent anyway is left out.
          Account.class_eval do
            #{orm == 'sequel' ? 'undef_method :name=' : 'connection.rename_column(:accounts, :name, :first_name); reset_column_information'}
            define_method(:name) { "Computed \#{surname}" }
          end
          browser.get('/admin/profile')
          computed_inputs = Nokogiri::HTML(browser.last_response.body).css('input[name^="account["]').map { |input| input['name'] }
          browser.put('/admin/profile', account: { name: 'Typed', surname: 'Saved' })
          computed = [browser.last_response.status, Account.find_by_id(original_id).surname]
          Account.class_eval { private :email }
          browser.put('/admin/profile', account: { email: 'unread@example.com' })
          Account.class_eval { public :email }
          computed.push(browser.last_response.status, Account.find_by_id(original_id).email)
          Account.class_eval { define_method(:#{orm == 'sequel' ? 'validate' : 'run_validations!'}) { super(); errors.add(:name, 'is taken'); false } }
          browser.put('/admin/profile', account: { surname: 'Other' })
          computed += [browser.last_response.status, browser.last_response.body.include?('is taken')]

          puts "RESULTS \#{JSON.generate(
            anon_get: anon_get,
            anon_put: anon_put,
            get_status: get_status,
            nav_href: nav_href,
            hint_text: hint_text,
            email_type: email_type, renewed_for_a_name: renewed_for_a_name, typed_password_back: typed_password_back,
            name_update_status: name_update_status,
            after_name: after_name,
            original_id: original_id,
            email_no_pw: [email_no_pw_status, email_no_pw_invalid, email_no_pw_msg, email_no_pw_occurrences, email_no_pw_form_text_count, email_no_pw_nav_email, email_after_no_pw],
            email_wrong_pw: [email_wrong_pw_status, email_wrong_pw_invalid, email_wrong_pw_msg, email_after_wrong_pw],
            email_ok: [email_ok_status, email_after_ok],
            pw_wrong: [pw_wrong_status, pw_wrong_invalid, old_pw_still_works],
            pw_mismatch: [pw_mismatch_status, pw_mismatch_still_old],
            computed_inputs: computed_inputs, computed: computed, blank_passwords: blank_passwords, not_a_form: not_a_form, meanwhile: meanwhile,
            pw_ok: [pw_ok_status, session_renewed, new_pw_works, old_pw_rejected, role_still_viewer]
          )}"
        RUBY

        res = run_project_script(project, script)
        assert_equal [302, '/admin/sessions/new'], res['anon_get']
        assert_equal [302, '/admin/sessions/new'], res['anon_put']
        assert_equal 200, res['get_status']
        assert_equal '/admin/profile', res['nav_href']
        assert_equal 'Required when changing your email address or password.', res['hint_text']
        assert_equal %w[text email], res['email_type']
        refute res['renewed_for_a_name']
        assert_equal '', res['typed_password_back'].to_s

        assert_equal 302, res['name_update_status']
        assert_equal [res['original_id'], 'Samuel', 'Updated', 'viewer', true], res['after_name']

        assert_equal [200, true, 'Required when changing your email address or password.', 1, 0, 'viewer@example.com', 'viewer@example.com'], res['email_no_pw']
        assert_equal [200, true, 'Current password is not correct.', 'viewer@example.com'], res['email_wrong_pw']
        assert_equal [302, 'sam.new@example.com'], res['email_ok']
        assert_equal [200, true, true], res['pw_wrong']
        assert_equal [200, true], res['pw_mismatch']
        assert_equal [302, true, true, true, 'viewer'], res['pw_ok']
        assert_equal [[200, true], [200, true]], res['blank_passwords']
        assert_equal [302, 302], res['not_a_form']
        assert_equal %w[account[surname] account[email] account[password] account[password_confirmation]], res['computed_inputs']
        assert_equal [302, 'Saved', 302, 'sam.new@example.com', 200, true], res['computed']
        assert_equal [302, 'sam.third@example.com', 'demoted'], res['meanwhile']
      ensure
        Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
        Object.const_set(:Account, saved_account) if saved_account
      end
    end
  end

  describe 'custom admin name, sub-path mount, and Slim app renderer' do
    it 'generates ERB profile in a Slim project and serves /profile under /portal/backoffice for a zero-module role' do
      saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      skip 'sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'

      project = "#{@apptmp}/subpath_slim_app"
      # Slim project gets v2 ERB admin pages by default without passing -e erb.
      capture_io { generate(:project, 'subpath_slim_app', "--root=#{@apptmp}", '-d=sequel', '-e=slim') }
      capture_io { generate(:admin_app, '-a=backoffice', "--root=#{project}") }
      assert_file_exists "#{project}/backoffice/views/profile/edit.erb"

      apps_rb = File.read("#{project}/config/apps.rb")
      File.write("#{project}/config/apps.rb", apps_rb.sub(".to('/backoffice')", ".to('/portal/backoffice')"))

      app_rb = File.read("#{project}/backoffice/app.rb")
      app_rb = app_rb.sub(
        "    access_control.roles_for :admin do |role|\n",
        "    access_control.roles_for :guest do |role|\n    end\n\n    access_control.roles_for :admin do |role|\n"
      )
      File.write("#{project}/backoffice/app.rb", app_rb)

      script = <<~'RUBY'
        ENV['RACK_ENV'] = 'test'
        %w[json nokogiri rack/test uri sequel].each { |lib| require lib }
        module BCrypt
          class Password < String
            def self.create(secret)
              new("hashed:#{secret}")
            end

            def ==(other)
              to_s == "hashed:#{other}"
            end
            alias is_password? ==
          end
        end
        Sequel.extension :migration
        Sequel.sqlite('db/subpath_slim_app_test.db') { |db| Sequel::Migrator.run(db, 'db/migrate') }
        require File.expand_path('config/boot')

        guest = Account.create(name: 'Pat', surname: 'Guest', email: 'pat@example.com',
                               password: 'secretpassword', password_confirmation: 'secretpassword', role: 'guest')

        anon = Rack::Test::Session.new(Padrino.application)
        anon.get('/portal/backoffice/profile')
        anon_res = [anon.last_response.status, URI(anon.last_response['Location'].to_s).path]

        browser = Rack::Test::Session.new(Padrino.application)
        browser.env('rack.session', SubpathSlimApp::Backoffice.session_id => guest.id)
        browser.get('/portal/backoffice/profile')
        get_status = browser.last_response.status
        html = Nokogiri::HTML(browser.last_response.body)
        nav_href = html.at_css('.admin-nav-account a')&.[]('href')
        form_action = html.at_css('form[action*="profile"]')&.[]('action')

        browser.put('/portal/backoffice/profile', account: { name: 'Patricia', surname: 'Guest', email: 'pat@example.com' })
        put_status = browser.last_response.status
        put_location = URI(browser.last_response['Location'].to_s).path
        saved_name = Account.find_by_id(guest.id).name

        puts "RESULTS #{JSON.generate(
          anon: anon_res,
          get_status: get_status,
          nav_href: nav_href,
          form_action: form_action,
          put_status: put_status,
          put_location: put_location,
          saved_name: saved_name
        )}"
      RUBY

      res = run_project_script(project, script)
      assert_equal [302, '/portal/backoffice/sessions/new'], res['anon']
      assert_equal 200, res['get_status']
      assert_equal '/portal/backoffice/profile', res['nav_href']
      assert_equal '/portal/backoffice/profile', res['form_action']
      assert_equal 302, res['put_status']
      assert_equal '/portal/backoffice/profile', res['put_location']
      assert_equal 'Patricia', res['saved_name']
    ensure
      Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      Object.const_set(:Account, saved_account) if saved_account
    end
  end

  describe 'custom admin model and destroy / legacy guards' do
    it 'supports -m User and removes profile files on --destroy' do
      project = "#{@apptmp}/custom_model_app"
      capture_io { generate(:project, 'custom_model_app', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      capture_io { generate(:admin_app, '-m=User', "--root=#{project}") }

      assert_file_exists "#{project}/admin/controllers/profile.rb"
      assert_file_exists "#{project}/admin/views/profile/edit.erb"
      assert_match_in_file 'User.find_by_id', "#{project}/admin/controllers/profile.rb"
      assert_match_in_file 'form_for :user, url(:profile, :update)', "#{project}/admin/views/profile/edit.erb"

      Thor::LineEditor.stubs(:readline).returns(nil)
      capture_io { generate(:admin_app, '-m=User', '--destroy', "--root=#{project}") }
      assert_no_file_exists "#{project}/admin/controllers/profile.rb"
      assert_no_file_exists "#{project}/admin/views/profile/edit.erb"
    end

    it 'does not generate profile files or change navbar link on legacy 0.19.0 admin' do
      project = "#{@apptmp}/legacy_profile_app"
      capture_io { generate(:project, 'legacy_profile_app', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      FileUtils.mkdir_p("#{project}/admin")
      File.write("#{project}/admin/app.rb", "module LegacyProfileApp\n  class Admin < Padrino::Application\n    register Padrino::Admin::AccessControl\n  end\nend\n")
      Thor::LineEditor.stubs(:readline).returns(*['y'] * 60, nil)
      capture_io { generate(:admin_app, "--root=#{project}") }

      assert_no_file_exists "#{project}/admin/controllers/profile.rb"
      assert_no_file_exists "#{project}/admin/views/profile/edit.erb"
      layout = File.read("#{project}/admin/views/layouts/application.erb")
      assert_includes layout, 'url(:accounts, :edit, id: current_account.pk)'
    end
  end
end
