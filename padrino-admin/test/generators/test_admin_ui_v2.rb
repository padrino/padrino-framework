require_relative '../helper'
require 'json'
require 'nokogiri'
require 'open3'

describe 'AdminUiV2' do
  before do
    @apptmp = "#{Dir.tmpdir}/padrino-tests/#{SecureRandom.hex}"
    FileUtils.mkdir_p(@apptmp)
  end

  after do
    FileUtils.rm_rf(@apptmp)
  end

  describe 'ERB-only enforcement on new admins' do
    %w[haml slim].each do |renderer|
      it "stops with a clear message when running g admin -e #{renderer} on a new admin" do
        capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
        out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_app, "-e=#{renderer}", "--root=#{@apptmp}/sample_project") }.status }
        assert_includes out, "Admin templates in #{renderer} are no longer supported"
        assert_includes out, "Leave out -e #{renderer}"
        assert_no_dir_exists("#{@apptmp}/sample_project/admin")
      end

      it "generates ERB pages without -e in a #{renderer} project, also when run again" do
        capture_io { generate(:project, 'sample_project', "-e=#{renderer}", "--root=#{@apptmp}", '-d=sequel') }
        Thor::LineEditor.stubs(:readline).returns(nil)
        2.times do
          capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
          assert_equal ['.erb'], Dir["#{@apptmp}/sample_project/admin/views/**/*.*"].map { |view| File.extname(view) }.uniq
        end
        components = YAML.load_file("#{@apptmp}/sample_project/.components")
        assert_equal({ 'admin' => 2 }, components[:admin_ui])
        assert_equal renderer, components[:renderer].to_s
      end
    end

    it 'always generates ERB pages for a UI 2 admin even when a legacy sibling admin uses haml' do
      capture_io { generate(:project, 'sample_project', '-e=haml', "--root=#{@apptmp}", '-d=sequel') }
      project = "#{@apptmp}/sample_project"
      components_path = "#{project}/.components"

      # Existing legacy Haml admin (no admin_ui entry)
      FileUtils.mkdir_p("#{project}/admin")
      File.write("#{project}/admin/app.rb", <<~RUBY)
        module SampleProject
          class Admin < Padrino::Application
            register Padrino::Admin::AccessControl
            access_control.roles_for :admin do |role|
            end
          end
        end
      RUBY
      config = YAML.load_file(components_path)
      config[:admin_renderer] = 'haml'
      File.write(components_path, config.to_yaml)

      # Second admin (UI 2, ERB) leaves legacy admin_renderer untouched
      Thor::LineEditor.stubs(:readline).returns(nil)
      capture_io { generate(:admin_app, '-a=StaffPanel', '-e=erb', "--root=#{project}") }
      assert_equal 'haml', YAML.load_file(components_path)[:admin_renderer]
      assert_equal({ 'staff_panel' => 2 }, YAML.load_file(components_path)[:admin_ui])

      # Generating pages for each admin uses its own template set and renderer
      columns = [Padrino::Admin::Generators::Orm::Column.new(:id, :integer), Padrino::Admin::Generators::Orm::Column.new(:title, :string)]
      fields = [{ name: :title, field_type: :text_field }]
      capture_io do
        staff_page = Padrino::Generators::AdminPage.new(['post'], root: project, admin_name: 'StaffPanel')
        staff_page.default_orm = Padrino::Admin::Generators::Orm.new('post', :sequel, columns, fields)
        staff_page.invoke_all

        legacy_page = Padrino::Generators::AdminPage.new(['post'], root: project)
        legacy_page.default_orm = Padrino::Admin::Generators::Orm.new('post', :sequel, columns, fields)
        legacy_page.invoke_all
      end
      assert_file_exists("#{project}/staff_panel/views/posts/index.erb")
      assert_match_in_file 'bulk-delete-form', "#{project}/staff_panel/views/posts/index.erb"
      assert_file_exists("#{project}/admin/views/posts/index.haml")
      assert_match_in_file 'list-menu-popover', "#{project}/admin/views/posts/index.haml"
    end
  end

  describe 'vendored Bootstrap 5.3 assets and shell markup' do
    it 'generates Bootstrap 5.3 assets with no jQuery, no web fonts, inline SVG sprite, and native confirm dialog' do
      capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      project = "#{@apptmp}/sample_project"

      assert_file_exists("#{project}/public/admin/stylesheets/bootstrap.min.css")
      assert_file_exists("#{project}/public/admin/stylesheets/application.css")
      assert_file_exists("#{project}/public/admin/javascripts/bootstrap.bundle.min.js")
      assert_file_exists("#{project}/public/admin/javascripts/application.js")
      assert_no_file_exists("#{project}/public/admin/javascripts/jquery-3.7.1.min.js")
      assert_no_dir_exists("#{project}/public/admin/stylesheets/fonts")
      assert_no_dir_exists("#{project}/public/admin/images/font")

      assert_match_in_file(/Bootstrap\s+v5\.3\./, "#{project}/public/admin/stylesheets/bootstrap.min.css")
      assert_match_in_file(/data-bs-theme/, "#{project}/admin/views/layouts/application.erb")
      assert_match_in_file(/prefers-color-scheme: dark/, "#{project}/admin/views/layouts/application.erb")
      assert_match_in_file(/Bootstrap Icons/, "#{project}/admin/views/layouts/application.erb")
      assert_match_in_file(/<dialog id="admin-confirm-dialog"/, "#{project}/admin/views/layouts/application.erb")
      assert_no_match_in_file(/border-lg-0/, "#{project}/admin/views/layouts/application.erb")
      assert_no_match_in_file(/bi-grid/, "#{project}/admin/views/layouts/application.erb")
      assert_no_match_in_file(/bi-grid/, "#{project}/admin/views/base/index.erb")
      assert_no_match_in_file(/data-method/, "#{project}/admin/views/accounts/index.erb")
    end
  end

  describe 'end-to-end CSRF, escaping, CRUD, bulk delete, dashboard counts, and error pages' do
    %w[sequel activerecord].each do |orm|
      it "runs full admin workflow with CSRF protection and strict HTML escaping (#{orm})" do
        skip 'the sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'
        saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
        capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", "-d=#{orm}", '-a=sqlite') }
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        project = "#{@apptmp}/sample_project"

        if orm == 'sequel'
          File.write("#{project}/db/migrate/002_create_posts.rb", <<~'RUBY')
            Sequel.migration do
              up { create_table(:posts) { primary_key :id; String :title, null: false; Text :body; TrueClass :published } }
              down { drop_table(:posts) }
            end
          RUBY
          File.write("#{project}/models/post.rb", <<~'RUBY')
            class Post < Sequel::Model
              def validate
                super
                errors.add(:title, 'cannot be empty') if title.to_s.strip.empty?
              end
            end
          RUBY
        else
          File.write("#{project}/db/migrate/002_create_posts.rb", <<~'RUBY')
            class CreatePosts < ActiveRecord::Migration[6.0]
              def change
                create_table(:posts) { |t| t.string :title, null: false; t.text :body; t.boolean :published }
              end
            end
          RUBY
          File.write("#{project}/models/post.rb", <<~'RUBY')
            class Post < ActiveRecord::Base
              validates :title, presence: true
              before_destroy { throw :abort if title == 'locked' }
            end
          RUBY
          File.write("#{project}/db/migrate/003_create_notes.rb", <<~'RUBY')
            class CreateNotes < ActiveRecord::Migration[6.0]
              def change
                create_table(:notes) { |t| t.string :title }
                create_table(:titles) { |t| t.string :name }
              end
            end
          RUBY
          File.write("#{project}/models/title.rb", "class Title < ActiveRecord::Base\nend\n")
          FileUtils.mkdir_p("#{project}/models/blog")
          File.write("#{project}/models/blog/note.rb", <<~'RUBY')
            module Blog
              class Note < ActiveRecord::Base
                before_destroy { throw :abort if title == 'locked' }
              end
            end
          RUBY
        end

        script = <<~'RUBY'
              ENV['RACK_ENV'] = 'development'
              require 'json'
              require 'nokogiri'
              require 'rack/test'
              require 'thor/group'
              require 'padrino-admin'
              require 'thor/group'
          require 'padrino-gen'
              Padrino::Generators.load_components!

              module BCrypt
                class Password < String
                  def self.create(secret); new("hashed:#{secret}"); end
                  def ==(other); to_s == "hashed:#{other}"; end
                  alias is_password? ==
                end
              end

              if ENV['ORM'] == 'sequel'
                require 'sequel'
                Sequel.extension :migration
                Sequel.sqlite('db/sample_project_development.db') { |db| Sequel::Migrator.run(db, 'db/migrate') }
              else
                require 'active_record'
                ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: 'db/sample_project_development.db')
                ActiveRecord::Migration.verbose = false
                Dir['db/migrate/*.rb'].sort.each do |file|
                  code = File.read(file).sub(/< ActiveRecord::Migration$/, '< ActiveRecord::Migration[ActiveRecord::Migration.current_version]')
                  File.write(file, code)
                end
                ActiveRecord::MigrationContext.new('db/migrate').migrate
              end

              File.write('admin/controllers/base.rb', File.read('admin/controllers/base.rb').sub(/end\s*\z/, <<~'EXTRA'))
                  get :forbidden_check, map: '/forbidden_check' do
                    halt 403
                  end
                  get :boom, map: '/boom' do
                    raise 'intentional 500'
                  end
                end
              EXTRA
              File.write('admin/app.rb', File.read('admin/app.rb').sub("access_control.roles_for :admin do |role|\n", <<~'ROLE'))
                disable :show_exceptions
                access_control.roles_for :admin do |role|
                  role.allow '/forbidden_check'
                  role.allow '/boom'
              ROLE

              require File.expand_path('config/boot')
              Padrino::Generators::AdminPage.start(%w[post -r .])
              load 'admin/controllers/posts.rb'
              SampleProject::Admin.access_control.roles_for(:admin) { |role| role.project_module :posts, '/posts' }
              if ENV['ORM'] == 'activerecord'
                Padrino::Generators::AdminPage.start(%w[blog/note -r .])
                load 'admin/controllers/notes.rb'
                SampleProject::Admin.access_control.roles_for(:admin) { |role| role.project_module :notes, '/notes' }
                Padrino::Generators::AdminPage.start(%w[title -r .])
                load 'admin/controllers/titles.rb'
                SampleProject::Admin.access_control.roles_for(:admin) { |role| role.project_module :titles, '/titles' }
              end

              Account.create(name: 'Ada', surname: 'Lovelace', email: 'ada@example.com', role: 'admin',
                             password: 'password123', password_confirmation: 'password123')
              Account.create(name: 'Bob', surname: 'Reader', email: 'bob@example.com', role: 'guest',
                             password: 'password123', password_confirmation: 'password123')

              browser = Rack::Test::Session.new(Padrino.application)
              extract_token = lambda do |html, form_selector = 'form'|
                doc = Nokogiri::HTML(html)
                form = doc.at_css(form_selector)
                raise "Missing form #{form_selector}" unless form
                input = form.at_css('input[name="authenticity_token"]')
                raise "Missing CSRF token in #{form_selector}" unless input
                input['value']
              end

              # 1. CSRF rejection without token & login autofocus + dynamic html lang
              browser.get('/admin/sessions/new')
              login_status = browser.last_response.status
              login_doc = Nokogiri::HTML(browser.last_response.body)
              login_h1 = login_doc.css('h1').size
              login_email_autofocus = !login_doc.at_css('input#email[autofocus]').nil?
              login_lang_default = login_doc.at_css('html')['lang']
              login_labels = login_doc.css('form label').map { |l| l.text.strip }
              token = extract_token.call(browser.last_response.body)
              browser.post('/admin/sessions/create', email: 'ada@example.com', password: 'password123')
              csrf_refused_status = browser.last_response.status

              # 2. Wrong password preserves email without double escaping
              browser.get('/admin/sessions/new')
              token = extract_token.call(browser.last_response.body)
              browser.post('/admin/sessions/create', authenticity_token: token, email: 'a"b@example.com', password: 'wrong')
              wrong_pw_status = browser.last_response.status
              email_input = Nokogiri::HTML(browser.last_response.body).at_css('input[name="email"]')
              raise "Unexpected wrong_pw response (#{wrong_pw_status}):\n#{browser.last_response.body[0, 1200]}" unless email_input
              wrong_pw_email_val = email_input['value']

              # 3. Valid login + dashboard real counts
              token = extract_token.call(browser.last_response.body)
              browser.post('/admin/sessions/create', authenticity_token: token, email: 'ada@example.com', password: 'password123')
              browser.follow_redirect!
              dash_doc = Nokogiri::HTML(browser.last_response.body)
              dash_h1 = dash_doc.css('h1').size
              dash_counts = dash_doc.css('.admin-card').to_h { |c| [c.at_css('h2')&.text&.strip, c.at_css('.admin-stat-count')&.text&.strip] }

              # 4. Invalid form shows validation error; form labels have no trailing colon
              browser.get('/admin/posts/new')
              new_doc = Nokogiri::HTML(browser.last_response.body)
              form_labels = new_doc.css('form label').map { |l| l.text.strip }
              token = extract_token.call(browser.last_response.body, 'form[action*="/posts/create"]')
              browser.post('/admin/posts/create', authenticity_token: token, post: { title: '', body: 'x' })
              invalid_has_feedback = !Nokogiri::HTML(browser.last_response.body).at_css('.invalid-feedback').nil?

              # 5. Create XSS payload record & verify escaping across list, edit form, title, flash, confirm dialog
              xss_title = '<script>alert(1)</script>'
              xss_body = '"><img src=x onerror=alert(1)> {{7*7}}'
              token = extract_token.call(browser.last_response.body, 'form[action*="/posts/create"]')
              browser.post('/admin/posts/create', authenticity_token: token, post: { title: xss_title, body: xss_body, published: '1' })
              browser.follow_redirect!
              list_html = browser.last_response.body
              list_doc = Nokogiri::HTML(list_html)
              list_has_raw_script = list_html.include?('<script>alert(1)</script>')
              list_has_raw_img = list_html.include?('<img src=x onerror=alert(1)>')
              list_cell_texts = list_doc.css('#list tbody td').map { |td| td.text.strip }
              list_flash = list_doc.at_css('.alert-success')&.text.to_s
              confirm_attr = list_doc.at_css('form[action*="/posts/destroy/"]')['data-confirm'].to_s

              post_id = Post.first.id
              browser.get("/admin/posts/edit/#{post_id}")
              edit_html = browser.last_response.body
              edit_doc = Nokogiri::HTML(edit_html)
              edit_has_raw_script = edit_html.include?('<script>alert(1)</script>')
              edit_title_text = edit_doc.at_css('title').text
              edit_input_val = edit_doc.at_css('input[name="post[title]"]')['value']
              edit_body_val = edit_doc.at_css('textarea[name="post[body]"]').text.sub(/\A\n/, '')

              # 6. Create two more records and test bulk delete with array params (no-JS path)
              token = extract_token.call(list_html, '#bulk-delete-form')
              p2 = Post.create(title: 'Second', body: 'Two', published: false)
              p3 = Post.create(title: 'Third', body: 'Three', published: true)
              browser.delete('/admin/posts/destroy_many', authenticity_token: token, post_ids: '')
              browser.follow_redirect!
              empty_bulk_error = !Nokogiri::HTML(browser.last_response.body).at_css('.alert-danger').nil?

              token = extract_token.call(browser.last_response.body, '#bulk-delete-form')
              browser.delete('/admin/posts/destroy_many', authenticity_token: token, post_ids: ['999999'])
              browser.follow_redirect!
              missing_only_bulk_error = !Nokogiri::HTML(browser.last_response.body).at_css('.alert-danger').nil?

              token = extract_token.call(browser.last_response.body, '#bulk-delete-form')
              browser.delete('/admin/posts/destroy_many', authenticity_token: token, post_ids: [p2.id.to_s, p3.id.to_s, '999999'])
              browser.follow_redirect!
              count_after_bulk = Post.count
              mixed_missing_bulk_ok = !Nokogiri::HTML(browser.last_response.body).at_css('.alert-success').nil? && count_after_bulk == 1

              # 6a. Regenerating accounts controller via admin_page keeps self-delete guards on v2
              File.delete('admin/controllers/accounts.rb')
              FileUtils.rm_rf('admin/views/accounts')
              Padrino::Generators::AdminPage.start(%w[account -r=.])
              load 'admin/controllers/accounts.rb'
              browser.get('/admin/accounts')
              acct_html = browser.last_response.body
              me = Account.where(email: 'ada@example.com').first
              token = extract_token.call(acct_html, "form[action*='/accounts/destroy/#{me.id}']")
              browser.delete("/admin/accounts/destroy/#{me.id}", authenticity_token: token)
              browser.follow_redirect!
              self_single_blocked = !Nokogiri::HTML(browser.last_response.body).at_css('.alert-danger').nil? && Account.where(email: 'ada@example.com').count == 1
              token = extract_token.call(browser.last_response.body, '#bulk-delete-form')
              browser.delete('/admin/accounts/destroy_many', authenticity_token: token, account_ids: [me.id.to_s])
              browser.follow_redirect!
              self_bulk_blocked = !Nokogiri::HTML(browser.last_response.body).at_css('.alert-danger').nil? && Account.where(email: 'ada@example.com').count == 1
              browser.get('/admin/posts')

              # 6b. Refusing record & namespaced model (blog/note) via array note_ids[] on Active Record
              refused_flash_error = nil
              namespaced_bulk_ok = nil
              title_model = nil
              if ENV['ORM'] == 'activerecord'
                locked = Post.create!(title: 'locked', body: 'keep')
                token = extract_token.call(browser.last_response.body, '#bulk-delete-form')
                browser.delete('/admin/posts/destroy_many', authenticity_token: token, post_ids: [locked.id.to_s])
                browser.follow_redirect!
                refused_doc = Nokogiri::HTML(browser.last_response.body)
                refused_flash_error = !refused_doc.at_css('.alert-danger').nil? && Post.exists?(locked.id)
                Post.where(id: locked.id).delete_all

                n1 = Blog::Note.create!(title: 'first')
                n2 = Blog::Note.create!(title: 'locked')
                browser.get('/admin/notes')
                notes_html = browser.last_response.body
                notes_doc = Nokogiri::HTML(notes_html)
                cb_name = notes_doc.at_css('.admin-row-checkbox')&.[]('name')
                token = extract_token.call(notes_html, '#bulk-delete-form')
                browser.delete('/admin/notes/destroy_many', authenticity_token: token, note_ids: [n1.id.to_s, n2.id.to_s])
                browser.follow_redirect!
                after_notes_doc = Nokogiri::HTML(browser.last_response.body)
                # A model named Title keeps its record apart from the page's title
                title = Title.create!(name: 'Editor')
                browser.get("/admin/titles/edit/#{title.id}")
                title_doc = Nokogiri::HTML(browser.last_response.body)
                title_model = [browser.last_response.status, title_doc.at_css('h1')&.text&.strip, title_doc.at_css('input[name="title[name]"]')&.[]('value')]
                token = extract_token.call(browser.last_response.body, 'form[action*="/titles/update"]')
                browser.put("/admin/titles/update/#{title.id}", authenticity_token: token, title: { name: 'Chief editor' })
                title_model += [browser.last_response.status, title.reload.name]
                browser.get("/admin/titles/show/#{title.id}")
                title_model += [browser.last_response.status, Nokogiri::HTML(browser.last_response.body).at_css('h1')&.text&.strip]
                namespaced_bulk_ok = (cb_name == 'note_ids[]') && !after_notes_doc.at_css('.alert-danger').nil? && (Blog::Note.pluck(:title) == ['locked'])
                browser.get('/admin/posts')
              end

              # 7. Single delete
              token = extract_token.call(browser.last_response.body, "form[action*='/posts/destroy/#{post_id}']")
              browser.delete("/admin/posts/destroy/#{post_id}", authenticity_token: token)
              browser.follow_redirect!
              count_after_single = Post.count

              # 8. 404, 403, and 500 error pages & localized <html lang="...">
              browser.get('/admin/does-not-exist')
              status_404 = browser.last_response.status
              h1_404 = Nokogiri::HTML(browser.last_response.body).css('h1').size
              browser.get('/admin/forbidden_check')
              status_403 = browser.last_response.status
              h1_403 = Nokogiri::HTML(browser.last_response.body).css('h1').size
              browser.get('/admin/boom')
              status_500 = browser.last_response.status
              h1_500 = Nokogiri::HTML(browser.last_response.body).css('h1').size

              saved_locale = I18n.locale
              begin
                I18n.locale = :pt_br
                browser.get('/admin/')
                dash_lang_pt_br = Nokogiri::HTML(browser.last_response.body).at_css('html')['lang']
                browser.get('/admin/does-not-exist')
                err_lang_pt_br = Nokogiri::HTML(browser.last_response.body).at_css('html')['lang']
                browser.get('/admin/sessions/new')
                login_lang_pt_br = Nokogiri::HTML(browser.last_response.body).at_css('html')['lang']
              ensure
                I18n.locale = saved_locale
              end

              # 9. Log out & guest role denied access to /admin/posts
              browser.get('/admin/')
              token = extract_token.call(browser.last_response.body, 'form[action*="/sessions/destroy"]')
              browser.delete('/admin/sessions/destroy', authenticity_token: token)
              browser.get('/admin/sessions/new')
              token = extract_token.call(browser.last_response.body)
              browser.post('/admin/sessions/create', authenticity_token: token, email: 'bob@example.com', password: 'password123')
              browser.get('/admin/posts')
              guest_denied_status = browser.last_response.status

              puts "RESULTS #{JSON.generate(
                login_status: login_status, login_h1: login_h1, login_email_autofocus: login_email_autofocus,
                login_lang_default: login_lang_default, login_labels: login_labels,
                csrf_refused_status: csrf_refused_status,
                wrong_pw_status: wrong_pw_status, wrong_pw_email_val: wrong_pw_email_val,
                dash_h1: dash_h1, dash_counts: dash_counts, form_labels: form_labels,
                invalid_has_feedback: invalid_has_feedback,
                list_has_raw_script: list_has_raw_script, list_has_raw_img: list_has_raw_img,
                list_cell_texts: list_cell_texts, list_flash: list_flash, confirm_attr: confirm_attr,
                edit_has_raw_script: edit_has_raw_script, edit_title_text: edit_title_text,
                edit_input_val: edit_input_val, edit_body_val: edit_body_val,
                count_after_bulk: count_after_bulk, count_after_single: count_after_single,
                empty_bulk_error: empty_bulk_error, missing_only_bulk_error: missing_only_bulk_error,
                mixed_missing_bulk_ok: mixed_missing_bulk_ok, self_single_blocked: self_single_blocked,
                self_bulk_blocked: self_bulk_blocked,
                refused_flash_error: refused_flash_error, namespaced_bulk_ok: namespaced_bulk_ok,
                title_model: title_model,
                status_404: status_404, h1_404: h1_404, status_403: status_403, h1_403: h1_403,
                status_500: status_500, h1_500: h1_500, guest_denied_status: guest_denied_status,
                dash_lang_pt_br: dash_lang_pt_br, err_lang_pt_br: err_lang_pt_br, login_lang_pt_br: login_lang_pt_br
              )}"
        RUBY

        env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__), 'ORM' => orm }
        out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: project)
        raw = out[/^RESULTS (.*)$/, 1]
        assert raw, "#{status}\n#{out}\n#{err}"
        r = JSON.parse(raw)

        assert_equal 200, r['login_status']
        assert_equal 1, r['login_h1']
        assert r['login_email_autofocus']
        assert_equal 'en', r['login_lang_default']
        assert(r['login_labels'].none? { |l| l.end_with?(':') }, "login labels had trailing colon: #{r['login_labels']}")
        assert_equal 403, r['csrf_refused_status']
        assert_equal 200, r['wrong_pw_status']
        assert_equal 'a"b@example.com', r['wrong_pw_email_val']
        assert_equal 1, r['dash_h1']
        expected_counts = orm == 'activerecord' ? { 'Accounts' => '2', 'Posts' => '0', 'Notes' => nil, 'Titles' => '0' } : { 'Accounts' => '2', 'Posts' => '0' }
        assert_equal expected_counts, r['dash_counts']
        assert_equal %w[Title Body Published], r['form_labels']
        assert r['invalid_has_feedback']
        refute r['list_has_raw_script']
        refute r['list_has_raw_img']
        assert_includes r['list_cell_texts'], '<script>alert(1)</script>'
        assert_includes r['list_cell_texts'], '"><img src=x onerror=alert(1)> {{7*7}}'
        assert_includes r['list_flash'], '<script>alert(1)</script>'
        assert_includes r['confirm_attr'], '<script>alert(1)</script>'
        refute r['edit_has_raw_script']
        assert_includes r['edit_title_text'], '<script>alert(1)</script>'
        assert_equal '<script>alert(1)</script>', r['edit_input_val']
        assert_equal '"><img src=x onerror=alert(1)> {{7*7}}', r['edit_body_val']
        assert_equal 1, r['count_after_bulk']
        assert r['empty_bulk_error'], 'expected error flash on empty bulk delete selection'
        assert r['missing_only_bulk_error'], 'expected error flash when all selected ids are missing'
        assert r['mixed_missing_bulk_ok'], 'expected existing selected records to be deleted when mixed with a missing id'
        assert r['self_single_blocked'], 'expected regenerated v2 accounts controller to block single self-delete'
        assert r['self_bulk_blocked'], 'expected regenerated v2 accounts controller to block bulk self-delete'
        assert_equal 0, r['count_after_single']
        if orm == 'activerecord'
          assert r['refused_flash_error'], 'expected error flash and record preserved when before_destroy aborts'
          assert r['namespaced_bulk_ok'], 'expected namespaced blog/note to post note_ids[] and report error when a record refuses delete'
          assert_equal [200, 'Editing title Editor', 'Editor', 302, 'Chief editor', 200, 'Title: Chief editor'], r['title_model']
        end
        assert_equal 404, r['status_404']
        assert_equal 1, r['h1_404']
        assert_equal 403, r['status_403']
        assert_equal 1, r['h1_403']
        assert_equal 500, r['status_500']
        assert_equal 1, r['h1_500']
        assert_equal 302, r['guest_denied_status']
        assert_equal 'pt-br', r['dash_lang_pt_br']
        assert_equal 'pt-br', r['err_lang_pt_br']
        assert_equal 'pt-br', r['login_lang_pt_br']
      ensure
        Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
        Object.const_set(:Account, saved_account) if saved_account
      end
    end
  end

  it 'should leave out of the form the columns a text field cannot edit, and binary ones out of the list too' do
    project = "#{@apptmp}/sample_project"
    capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
    capture_io { generate(:admin_app, "--root=#{project}") }
    column = Struct.new(:name, :type, :array)
    [[:activerecord, :binary, false], [:sequel, :blob, false], [:activerecord, :json, true], [:sequel, :jsonb, true],
     [:mongoid, Hash, true], [:mongoid, Array, true], [:activerecord, [:string], true]].each do |adapter, type, listed|
      photo = type.is_a?(Array) ? column.new(:photo, type.first, true) : column.new(:photo, type)
      page = Padrino::Generators::AdminPage.new(['attachment'], root: project, force: true)
      page.default_orm = Padrino::Admin::Generators::Orm.new('attachment', adapter, [column.new(:id, :integer), photo, column.new(:caption, :string)])
      capture_io { page.invoke_all }
      names = %w[controllers/attachments.rb views/attachments/_form.erb views/attachments/index.erb views/attachments/show.erb]
      controller, form, list, show = names.map { |file| File.read("#{project}/admin/#{file}") }
      [controller, form, list, show].each { |content| assert_includes content, 'caption' }
      [controller, form].each { |content| refute_match(/[:.]photo\b/, content, type.inspect) }
      [list, show].each { |content| assert_equal listed, content.match?(/[:.]photo\b/), type.inspect }
    end
  end

  it 'should shorten long and multibyte first text columns in flash, titles, headings, aria-labels, and confirm dialogs' do
    skip 'the sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'
    saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
    capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-a=sqlite', '-e=erb') }
    project = "#{@apptmp}/sample_project"
    capture_io { generate(:admin_app, "--root=#{project}") }
    capture_io { generate(:model, 'entry', 'body:text', "--root=#{project}") }

    db_path = File.join(project, 'db/sample_project_test.sqlite3')
    File.write(File.join(project, 'config/database.rb'), "Sequel::Model.db = Sequel.sqlite(#{db_path.inspect})\n")

    require 'sequel'
    Sequel.extension :migration
    db = Sequel.sqlite(db_path)
    Sequel::Migrator.run(db, File.join(project, 'db/migrate'))
    db.disconnect

    script = <<~'RUBY'
      require 'json'
      require 'nokogiri'
      require 'rack/test'
      require 'sequel'
      require File.expand_path('config/boot')

      # Generate admin_page for Entry (whose first text column is body)
      require 'thor/group'
      require 'padrino-gen'
      require 'padrino-gen/generators/cli'
      Padrino::Generators.load_components!
      Padrino::Generators::AdminPage.start(['entry', "-r=#{Dir.pwd}"])
    RUBY
    env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__), 'RACK_ENV' => 'test' }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: project)
    assert status.success?, "setup failed:\n#{out}\n#{err}"

    verify_script = <<~'RUBY'
      require 'json'
      require 'nokogiri'
      require 'rack/test'
      require 'sequel'
      module BCrypt
        class Password < String
          def self.create(secret); new("hashed:#{secret}"); end
          def ==(other); to_s == "hashed:#{other}"; end
        end
      end
      require File.expand_path('config/boot')

      admin = Account.create(name: 'Ada', surname: 'Lovelace', email: 'ada@example.com',
                             password: 'password123', password_confirmation: 'password123', role: 'admin')

      session = Rack::Test::Session.new(Padrino.application)
      # Sign in through real cookie session so Rack::Session::Cookie enforces the 4 KB limit
      session.get '/admin/sessions/new'
      session.post '/admin/sessions/create', email: 'ada@example.com', password: 'password123'
      abort "login failed: #{session.last_response.status}" unless session.last_response.status == 302

      long_body = "<script>alert(1)</script> #{'lorem ipsum ' * 400}"
      session.post '/admin/entries/create', entry: { body: long_body }
      create_status = session.last_response.status
      session.get session.last_response['Location']
      list_doc = Nokogiri::HTML(session.last_response.body)
      flash_el = list_doc.at_css('.alert-success')
      flash_text = flash_el ? flash_el.text.strip : ''

      entry = Entry.first
      cb_label = list_doc.at_css("input.admin-row-checkbox[value='#{entry.id}']")['aria-label']
      edit_label = list_doc.at_css("a[href='/admin/entries/edit/#{entry.id}']")['aria-label']
      del_form = list_doc.at_css("form[action='/admin/entries/destroy/#{entry.id}']")
      del_confirm = del_form['data-confirm']
      del_label = del_form.at_css('button')['aria-label']

      session.get "/admin/entries/edit/#{entry.id}"
      edit_doc = Nokogiri::HTML(session.last_response.body)
      edit_title = edit_doc.at_css('title').text.strip
      edit_h1 = edit_doc.at_css('h1').text.strip
      edit_has_raw_script = edit_doc.css('script').any? { |s| s.text.include?('alert(1)') }

      # Multibyte text (Japanese + Cyrillic + 4-byte emoji)
      mb_body = "#{'日本語テスト' * 5}#{'🚀привет' * 10}"
      session.post '/admin/entries/create', entry: { body: mb_body }
      session.get session.last_response['Location']
      mb_list_doc = Nokogiri::HTML(session.last_response.body)
      mb_flash = mb_list_doc.at_css('.alert-success')&.text.to_s.strip
      mb_entry = Entry.order(:id).last
      mb_confirm = mb_list_doc.at_css("form[action='/admin/entries/destroy/#{mb_entry.id}']")['data-confirm']
      session.get "/admin/entries/edit/#{mb_entry.id}"
      mb_h1 = Nokogiri::HTML(session.last_response.body).at_css('h1').text.strip

      # Text that a SQLite column holds as a blob comes back as raw bytes.
      short, long = ["\u00e9t\u00e9 raw", "\u00e9" * 300].map { |body| Entry.dataset.insert(body: Sequel.blob(body)) }
      session.get '/admin/entries'
      raw_pages = [session.last_response]
      [short, long].each { |id| session.get "/admin/entries/edit/#{id}"; raw_pages << session.last_response }
      invalid_id = "caf\xE9"
      invalid_id_statuses = [invalid_id, [invalid_id]].map { |ids| session.delete('/admin/entries/destroy_many', entry_ids: ids); session.last_response.status }
      Entry.class_eval { def validate; super; errors.add(:base, 'Closed <today>'); errors.add(:photo, 'is missing'); end }
      session.post '/admin/entries/create', entry: { body: 'x' }
      errors_page = Nokogiri::HTML(session.last_response.body)
      Account.dataset.update(email: '<i>ada</i>@example.com')
      session.get '/admin/entries'
      last_list = Nokogiri::HTML(session.last_response.body)
      raw_text = raw_pages.map { |page| page.body.dup.force_encoding('UTF-8') }

      puts "RESULTS #{JSON.generate(
        other_errors: errors_page.css('form .alert-danger div').map(&:text),
        nav_email: last_list.at_css('.admin-nav-email').inner_html,
        remembered_boxes: last_list.css('input[type=checkbox]').reject { |box| box['autocomplete'] == 'off' }.size,
        raw_statuses: raw_pages.map(&:status),
        invalid_id_statuses: invalid_id_statuses,
        raw_cells: raw_text[0].include?('>??t?? raw</a></td>'),
        raw_h1: Nokogiri::HTML(raw_text[1], nil, 'UTF-8').at_css('h1').text.strip,
        raw_field: raw_text[1].include?("\u00e9t\u00e9 raw</textarea>"),
        create_status: create_status,
        flash_present: !flash_text.empty?,
        flash_text: flash_text,
        cb_label: cb_label,
        edit_label: edit_label,
        del_confirm: del_confirm,
        del_label: del_label,
        cells: list_doc.css('tbody td').map { |cell| cell.text.strip.length }.max,
        edit_title: edit_title,
        edit_h1: edit_h1,
        edit_has_raw_script: edit_has_raw_script,
        mb_flash: mb_flash,
        mb_confirm: mb_confirm,
        mb_h1: mb_h1,
        mb_valid_utf8: [mb_flash, mb_confirm, mb_h1].all?(&:valid_encoding?)
      )}"
    RUBY

    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', verify_script, chdir: project)
    raw = out[/^RESULTS (.*)$/, 1]
    assert raw, "#{status}\n#{out}\n#{err}"
    r = JSON.parse(raw)

    assert_equal ['Closed <today>', 'Photo is missing'], r['other_errors']
    assert_equal [200, 200, 200], r['raw_statuses'], err
    assert_equal [302, 302], r['invalid_id_statuses'], err
    assert_equal '&lt;i&gt;ada&lt;/i&gt;@example.com', r['nav_email']
    assert_equal 0, r['remembered_boxes'], 'a browser would tick other records after a delete'
    assert r['raw_cells']
    assert_includes r['raw_h1'], '??t?? raw'
    assert r['raw_field'], 'expected the form field to keep the stored bytes'
    assert_equal 302, r['create_status']
    assert r['flash_present'], 'expected success flash to survive session cookie limit for 4,500-char body'
    assert_operator r['flash_text'].length, :<=, 120
    assert_includes r['flash_text'], '<script>alert(1)</script>'
    assert_includes r['flash_text'], "\u2026"
    refute r['edit_has_raw_script']
    assert_operator r['edit_h1'].length, :<=, 100
    assert_includes r['edit_h1'], "\u2026"
    assert_operator r['edit_title'].length, :<=, 120
    assert_operator r['cb_label'].length, :<=, 100
    assert_operator r['edit_label'].length, :<=, 100
    assert_operator r['del_confirm'].length, :<=, 100
    assert_operator r['del_label'].length, :<=, 100
    assert_operator r['cells'], :<=, 120

    assert r['mb_valid_utf8']
    assert_includes r['mb_flash'], '日本語テスト'
    assert_includes r['mb_flash'], "\u2026"
    assert_operator r['mb_h1'].length, :<=, 100
    assert_includes r['mb_h1'], '🚀'
    assert_includes r['mb_confirm'], "\u2026"
  ensure
    Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
    Object.const_set(:Account, saved_account) if saved_account
  end

  it 'should not let pre-1.0 templates in generators/templates break a new admin dashboard or list page' do
    skip 'the sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'
    saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
    capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-a=sqlite', '-e=erb') }
    project = "#{@apptmp}/sample_project"
    gem_templates = File.expand_path('../../lib/padrino-admin/generators/templates', __dir__)

    # Copy realistic 0.19-style app/ controllers and index.erb.tt into generators/templates/
    FileUtils.mkdir_p("#{project}/generators/templates/erb/page")
    FileUtils.cp_r("#{gem_templates}/legacy/app", "#{project}/generators/templates/app")
    FileUtils.cp("#{gem_templates}/legacy/erb/page/index.erb.tt",
                 "#{project}/generators/templates/erb/page/index.erb.tt")

    capture_io { generate(:admin_app, "--root=#{project}") }
    db_path = File.join(project, 'db/sample_project_test.sqlite3')
    File.write(File.join(project, 'config/database.rb'), "Sequel::Model.db = Sequel.sqlite(#{db_path.inspect})\n")

    require 'sequel'
    Sequel.extension :migration
    db = Sequel.sqlite(db_path)
    Sequel::Migrator.run(db, File.join(project, 'db/migrate'))
    db.disconnect

    verify_script = <<~'RUBY'
      require 'json'
      require 'nokogiri'
      require 'rack/test'
      require 'sequel'
      module BCrypt
        class Password < String
          def self.create(secret); new("hashed:#{secret}"); end
          def ==(other); to_s == "hashed:#{other}"; end
        end
      end
      require File.expand_path('config/boot')

      admin = Account.create(name: 'Ada', surname: 'Lovelace', email: 'ada@example.com',
                             password: 'password123', password_confirmation: 'password123', role: 'admin')
      session = Rack::Test::Session.new(Padrino.application)
      session.env('rack.session', SampleProject::Admin.session_id => admin.id)

      session.get '/admin'
      dash_status = session.last_response.status

      session.get '/admin/accounts'
      list_status = session.last_response.status
      list_doc = Nokogiri::HTML(session.last_response.body)
      edit_link = list_doc.at_css("table#list a[href='/admin/accounts/edit/#{admin.id}']")
      edit_text = edit_link ? edit_link.text.strip : ''

      puts "RESULTS #{JSON.generate(dash_status: dash_status, list_status: list_status, edit_text: edit_text)}"
    RUBY

    env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__), 'RACK_ENV' => 'test' }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', verify_script, chdir: project)
    raw = out[/^RESULTS (.*)$/, 1]
    assert raw, "#{status}\n#{out}\n#{err}"
    r = JSON.parse(raw)

    assert_equal 200, r['dash_status'], 'legacy generators/templates/app must not break v2 dashboard with 500'
    assert_equal 200, r['list_status']
    assert_equal 'Edit', r['edit_text'], 'legacy generators/templates/erb/page/index.erb.tt must not hide v2 Edit link'
  ensure
    Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
    Object.const_set(:Account, saved_account) if saved_account
  end

  it 'should render unescaped aria-current, data-confirm-bulk, no-JS nav/theme fallbacks, and survive missing dashboard tables' do
    skip 'the sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'
    saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
    capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-a=sqlite', '-e=erb') }
    project = "#{@apptmp}/sample_project"
    capture_io { generate(:admin_app, "--root=#{project}") }

    js = File.read("#{project}/public/admin/javascripts/application.js")
    css = File.read("#{project}/public/admin/stylesheets/application.css")
    err_layout = File.read("#{project}/admin/views/layouts/error.erb")
    assert_includes js, "document.documentElement.classList.add('admin-js')"
    assert_includes js, 'applyTheme(media);'
    assert_includes err_layout, "javascript_include_tag 'application'"
    refute_includes css, ':root:not([data-bs-theme])'
    assert_includes css, 'html:not(.admin-js) .admin-navbar .navbar-collapse'

    db_path = File.join(project, 'db/sample_project_test.sqlite3')
    File.write(File.join(project, 'config/database.rb'), "Sequel::Model.db = Sequel.sqlite(#{db_path.inspect})\n")

    require 'sequel'
    Sequel.extension :migration
    db = Sequel.sqlite(db_path)
    Sequel::Migrator.run(db, File.join(project, 'db/migrate'))
    db.disconnect

    verify_script = <<~'RUBY'
      require 'json'
      require 'nokogiri'
      require 'rack/test'
      require 'sequel'
      module BCrypt
        class Password < String
          def self.create(secret); new("hashed:#{secret}"); end
          def ==(other); to_s == "hashed:#{other}"; end
        end
      end
      require File.expand_path('config/boot')

      # Constant whose .count raises a database error (missing table) must not 500 the dashboard
      class Phantom
        def self.count
          raise Sequel::DatabaseError, 'no such table: phantoms'
        end
      end
      SampleProject::Admin.access_control.roles_for :admin do |role|
        role.project_module :phantoms, '/phantoms'
      end

      admin = Account.create(name: 'Ada', surname: 'Lovelace', email: 'ada@example.com',
                             password: 'password123', password_confirmation: 'password123', role: 'admin')
      session = Rack::Test::Session.new(Padrino.application)
      session.env('rack.session', SampleProject::Admin.session_id => admin.id)

      session.get '/admin'
      dash_status = session.last_response.status
      dash_body = session.last_response.body
      dash_doc = Nokogiri::HTML(dash_body)
      dash_aria = dash_doc.at_css('a.nav-link.active')&.[]('aria-current')
      phantom_card = dash_doc.css('.admin-card').find { |card| card.text.include?('Phantoms') }
      phantom_count = phantom_card&.at_css('.admin-stat-count')&.text

      session.get '/admin/accounts'
      list_body = session.last_response.body
      list_doc = Nokogiri::HTML(list_body)
      list_aria = list_doc.at_css('a.nav-link.active')&.[]('aria-current')
      bulk_confirm = list_doc.at_css('form#bulk-delete-form')&.[]('data-confirm-bulk')

      puts "RESULTS #{JSON.generate(
        dash_status: dash_status,
        dash_escaped_aria: dash_body.include?('&quot;page&quot;'),
        dash_aria: dash_aria,
        phantom_card_present: !phantom_card.nil?,
        phantom_count: phantom_count,
        list_escaped_aria: list_body.include?('&quot;page&quot;'),
        list_aria: list_aria,
        bulk_confirm: bulk_confirm
      )}"
    RUBY

    env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__), 'RACK_ENV' => 'test' }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', verify_script, chdir: project)
    raw = out[/^RESULTS (.*)$/, 1]
    assert raw, "#{status}\n#{out}\n#{err}"
    r = JSON.parse(raw)

    assert_equal 200, r['dash_status'], 'missing table on a dashboard module must not return 500'
    refute r['dash_escaped_aria'], 'aria-current must not be double-escaped'
    assert_equal 'page', r['dash_aria']
    assert r['phantom_card_present']
    assert_nil r['phantom_count']
    refute r['list_escaped_aria'], 'aria-current must not be double-escaped on module pages'
    assert_equal 'page', r['list_aria']
    assert_equal 'true', r['bulk_confirm']
  ensure
    Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
    Object.const_set(:Account, saved_account) if saved_account
  end

  it 'should define all v2 admin UI strings in all 21 admin locale files' do
    required = %w[dashboard skip_to_content toggle_navigation primary_navigation close select actions empty_list back_to_dashboard]
    locale_files = Dir.glob(File.expand_path('../../lib/padrino-admin/locale/admin/*.yml', __dir__)).sort
    assert_equal 21, locale_files.size
    locale_files.each do |file|
      data = YAML.load_file(file)
      admin = data.values.first.fetch('padrino').fetch('admin')
      required.each do |key|
        value = admin[key]
        assert value.is_a?(String) && !value.strip.empty?, "missing #{key} in #{File.basename(file)}"
      end
    end
  end
end
