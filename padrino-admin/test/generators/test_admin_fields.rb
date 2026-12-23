require_relative '../helper'
require 'json'
require 'nokogiri'
require 'open3'
require 'padrino-gen/generators/cli'

describe 'AdminFields' do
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

  describe 'FieldHelpers namespace hygiene' do
    it 'exposes only admin_field-prefixed view helpers and no custom save wrapper' do
      public_methods = Padrino::Admin::Helpers::FieldHelpers.public_instance_methods(false).map(&:to_s)
      refute_empty public_methods
      non_prefixed = public_methods.reject { |m| m.start_with?('admin_field') }
      assert_empty non_prefixed
      refute_includes public_methods, 'admin_field_save'
    end
  end

  describe 'labels of linked records and enum values' do
    it 'cuts long names, keeps to one line, and survives bytes that are not text' do
      helper = Object.new.extend(Padrino::Admin::Helpers::ViewHelpers, Padrino::Admin::Helpers::FieldHelpers)
      label = ->(record) { helper.send(:admin_field_record_label, record, :id) }
      named = Struct.new(:id, :name)
      person = Struct.new(:id, :name, :surname)

      assert_equal 'One two', label.call(named.new(1, " One\n\ntwo "))
      assert_equal 60, label.call(named.new(1, 'x' * 500)).length
      assert_equal 60, label.call(person.new(1, 'x' * 500, 'y' * 500)).length
      assert_equal 'Ada Lovelace', label.call(person.new(1, 'Ada', 'Lovelace'))
      assert_equal "caf\uFFFD", label.call(named.new(1, "caf\xE9"))
      assert_equal 'caf??', label.call(named.new(1, "caf\u00e9".b))
      assert_equal '#7', label.call(Class.new { def id; 7; end }.new)
    end
  end

  describe 'v2 email column heuristics' do
    it 'asks for an email keyboard only on the account page' do
      columns = [
        Padrino::Admin::Generators::Orm::Column.new(:email, :string),
        Padrino::Admin::Generators::Orm::Column.new(:contact_email, :string),
        Padrino::Admin::Generators::Orm::Column.new(:support_EMAIL, :string),
        Padrino::Admin::Generators::Orm::Column.new(:email_verified, :boolean),
        Padrino::Admin::Generators::Orm::Column.new(:email_count, :integer),
        Padrino::Admin::Generators::Orm::Column.new(:emails, :string),
        Padrino::Admin::Generators::Orm::Column.new(:email_subject, :string)
      ]
      orm = Padrino::Admin::Generators::Orm.new('not_loaded_contact', :activerecord, columns)
      mapping = orm.v2_column_fields.to_h { |f| [f[:name], f[:field_type]] }
      keyboards = lambda do |admin_model|
        Padrino::Admin::Generators::Orm.new('not_loaded_contact', :activerecord, columns).v2_column_fields(admin_model: admin_model).select { |f| f[:inputmode] }.map { |f| f[:name] }
      end
      assert_equal [[], [:email]], [keyboards.call('account'), keyboards.call('not_loaded_contact')]
      assert_equal({
                     email: :text_field,
                     contact_email: :text_field,
                     support_EMAIL: :text_field,
                     email_verified: :check_box,
                     email_count: :number_field,
                     emails: :text_field,
                     email_subject: :text_field
                   }, mapping)
    end
  end

  describe 'Active Record real generated v2 project' do
    it 'renders email, enum select, bounded belongs_to select by class, role select, and hand-generated account page' do
      saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'

      project = "#{@apptmp}/ar_fields_app"
      capture_io { generate(:project, 'ar_fields_app', "--root=#{@apptmp}", '-d=activerecord', '-e=erb') }
      capture_io { generate(:admin_app, "--root=#{project}") }

      acct_mig = "#{project}/db/migrate/001_create_accounts.rb"
      File.write(acct_mig, File.read(acct_mig).sub(/< ActiveRecord::Migration\b(?!\[)/, '< ActiveRecord::Migration[6.0]'))

      File.write("#{project}/db/migrate/002_create_fields_models.rb", <<~'RUBY')
        class CreateFieldsModels < ActiveRecord::Migration[6.0]
          def change
            create_table :authors do |t|
              t.string :name, null: false
              t.string :slug
            end
            create_table :categories do |t|
              t.string :title, null: false
            end
            create_table :countries, id: false do |t|
              t.text :code, primary_key: true
              t.string :name
            end
            create_table :articles do |t|
              t.string :title, null: false
              t.string :contact_email
              t.text :email
              t.integer :status, null: false, default: 0
              t.integer :priority
              t.integer :author_id
              t.text :country_code
              t.integer :category_id
              t.string :author_slug
              t.integer :ghost_id
              t.integer :commentable_id
              t.string :commentable_type
            end
          end
        end
      RUBY

      File.write("#{project}/models/author.rb", "class Author < ActiveRecord::Base\n  validates :name, presence: true\nend\n")
      File.write("#{project}/models/country.rb", "class Country < ActiveRecord::Base\nend\n")
      File.write("#{project}/models/category.rb", <<~'RUBY')
        class Category < ActiveRecord::Base
          validates :title, presence: true

          def name
            raise 'no name yet'
          end

          def code(prefix)
            prefix
          end

          def to_s
            raise 'no text'
          end
        end
      RUBY
      File.write("#{project}/models/article.rb", <<~'RUBY')
        class Article < ActiveRecord::Base
          enum :status, { draft: 0, published: 1, archived: 2 }
          enum :priority, { low: 0, high: 1 }
          belongs_to :author, optional: false
          belongs_to :country, foreign_key: :country_code, optional: true
          belongs_to :category, optional: true
          belongs_to :by_slug, class_name: 'Author', foreign_key: :author_slug, primary_key: :slug, optional: true
          belongs_to :ghost, class_name: 'MissingGhostModel', optional: true
          belongs_to :commentable, polymorphic: true, optional: true
          validates :title, presence: true

          def priority
            super == 'low' ? 'high' : super
          end
        end
      RUBY

      app_rb = File.read("#{project}/admin/app.rb")
      app_rb = app_rb.sub(
        "    access_control.roles_for :admin do |role|\n",
        "    access_control.roles_for :editor do |role|\n    end\n\n    access_control.roles_for :admin do |role|\n"
      )
      File.write("#{project}/admin/app.rb", app_rb)

      gen_script = <<~'RUBY'
        ENV['RACK_ENV'] = 'test'
        %w[json active_record thor/group padrino-admin padrino-gen].each { |lib| require lib }
        Padrino::Generators.load_components!
        ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: 'db/ar_fields_app_test.db')
        ActiveRecord::Migration.verbose = false
        ActiveRecord::MigrationContext.new('db/migrate').migrate
        Dir['models/*.rb'].sort.each { |f| require File.expand_path(f) }
        File.delete('admin/controllers/accounts.rb')
        FileUtils.rm_rf('admin/views/accounts')
        Padrino::Generators::AdminPage.start(%w[article account -r=.])
        puts 'RESULTS {"generated":true}'
      RUBY
      assert_equal({ 'generated' => true }, run_project_script(project, gen_script))

      # Generated view names the target class directly; controller keeps plain AR create/update.
      form_src = File.read("#{project}/admin/views/articles/_form.erb")
      ctrl_src = File.read("#{project}/admin/controllers/articles.rb")
      assert_includes form_src, 'admin_field_association(f, :author_id, ::Author, include_blank: false'
      assert_includes form_src, 'admin_field_association(f, :category_id, ::Category, include_blank: true'
      refute_includes form_src, 'admin_field_association(f, :author_slug'
      assert_includes ctrl_src, 'Article.new(params[:article] || {})'
      assert_includes ctrl_src, '@article.update(params[:article] || {})'
      refute_includes form_src, 'admin_field_association(f, :country_code'
      refute_includes ctrl_src, 'admin_field_save'

      script = <<~'RUBY'
        ENV['RACK_ENV'] = 'test'
        %w[json nokogiri rack/test active_record].each { |lib| require lib }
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
        require File.expand_path('config/boot')

        admin = Account.create!(name: 'Ada', surname: 'Lovelace', email: 'ada@example.com',
                                password: 'password123', password_confirmation: 'password123', role: 'admin')
        custom_acct = Account.create!(name: 'Grace', surname: 'Hopper', email: 'grace@example.com',
                                      password: 'password123', password_confirmation: 'password123', role: 'legacy_auditor')
        author1 = Author.create!(name: 'Jane Austen', slug: 'austen')
        Author.create!(name: 'Mary Shelley', slug: 'shelley')
        cat1 = Category.create!(title: 'Fiction')

        browser = Rack::Test::Session.new(Padrino.application)
        browser.env('rack.session', ArFieldsApp::Admin.session_id => admin.id)

        queries = []
        sub = ActiveSupport::Notifications.subscribe('sql.active_record') do |_n, _s, _f, _id, payload|
          next if payload[:name] == 'SCHEMA' || payload[:sql].start_with?('PRAGMA')
          queries << payload[:sql]
        end
        browser.get('/admin/articles/new')
        ActiveSupport::Notifications.unsubscribe(sub)
        new_status = browser.last_response.status
        new_html = Nokogiri::HTML(browser.last_response.body)
        author_queries_small = queries.count { |sql| sql.include?('"authors"') }

        status_options = new_html.css('select[name="article[status]"] option').map { |o| [o['value'], o.text] }
        priority_options = new_html.css('select[name="article[priority]"] option').map { |o| [o['value'], o.text] }
        author_options = new_html.css('select[name="article[author_id]"] option').map { |o| [o['value'], o.text] }
        category_options = new_html.css('select[name="article[category_id]"] option').map { |o| [o['value'], o.text] }
        contact_email_type = new_html.at_css('input[name="article[contact_email]"]')&.[]('type')
        slug_type = new_html.at_css('input[name="article[author_slug]"]')&.[]('type')
        ghost_type = new_html.at_css('input[name="article[ghost_id]"]')&.[]('type')
        commentable_type = new_html.at_css('input[name="article[commentable_id]"]')&.[]('type')

        # Valid create (optional category blank) & model validation error on blank title.
        browser.post('/admin/articles/create', article: {
          title: '', contact_email: 'editor@example.com', status: 'published', author_id: author1.id.to_s
        })
        invalid_title_status = browser.last_response.status

        browser.post('/admin/articles/create', article: {
          title: 'Good Post', contact_email: 'editor@example.com', status: 'published', priority: '',
          author_id: author1.id.to_s, category_id: ''
        })
        valid_create_status = browser.last_response.status
        article = Article.last

        # > 200 rows fallback: seed up to 205 authors, assign article to #205, verify 1+1 queries & hint.
        203.times { |i| Author.create!(name: "Author #{i + 3}") }
        last_author = Author.order(:id).last
        article.update!(author_id: last_author.id, category_id: cat1.id)

        queries_large = []
        sub2 = ActiveSupport::Notifications.subscribe('sql.active_record') do |_n, _s, _f, _id, payload|
          next if payload[:name] == 'SCHEMA' || payload[:sql].start_with?('PRAGMA')
          queries_large << payload[:sql]
        end
        browser.get("/admin/articles/edit/#{article.id}")
        ActiveSupport::Notifications.unsubscribe(sub2)
        large_html = Nokogiri::HTML(browser.last_response.body)
        author_queries_large = queries_large.count { |sql| sql.include?('"authors"') }

        # What a browser sends for a form nobody touched: a select sends its first option when none is
        # selected, and a number input only a number.
        untouched = lambda do |html, model|
          form = Nokogiri::HTML(html).at_css("form[action*='/update/']")
          fields = form.css("input[name^='#{model}['], textarea[name^='#{model}[']").to_h do |input|
            value = input.name == 'textarea' ? input.text.sub(/\A\n/, '') : input['value'].to_s
            [input['name'], input['type'] == 'number' && value !~ /\A-?[\d.]+\z/ ? '' : value]
          end
          form.css("select[name^='#{model}[']").each { |menu| fields[menu['name']] = (menu.css('option[selected]').last || menu.at_css('option'))['value'].to_s }
          fields
        end
        article.update_columns(country_code: '', email: "a@b.co\nc@d.co", priority: 0)
        browser.get("/admin/articles/edit/#{article.id}")
        browser.put("/admin/articles/update/#{article.id}", untouched.call(browser.last_response.body, 'article'))
        kept = [browser.last_response.status] + Article.connection.select_rows("SELECT country_code, email, priority FROM articles WHERE id = #{article.id}").first
        Category.insert_all!(Array.new(200) { |i| { title: i.zero? ? '' : "<i>Category #{i}</i>" } })
        article.update_columns(category_id: Category.find_by(title: '<i>Category 77</i>').id)
        browser.get("/admin/articles/edit/#{article.id}")
        hint_escaped = browser.last_response.body.include?('Current: &lt;i&gt;Category 77&lt;/i&gt;')
        Category.where(title: '<i>Category 199</i>').delete_all
        browser.get("/admin/articles/edit/#{article.id}")
        category_menu = Nokogiri::HTML(browser.last_response.body).css('select[name="article[category_id]"] option')
        at_limit = category_menu.size
        unnamed = category_menu.find { |o| o['value'] == Category.find_by(title: '').id.to_s }.text

        # A required link that isn't set, a stored state the enum no longer has, and an account without a role stay as they are.
        Author.where.not(id: [author1.id, author1.id + 1]).delete_all
        article.update_columns(author_id: nil)
        browser.get("/admin/articles/edit/#{article.id}")
        browser.put("/admin/articles/update/#{article.id}", untouched.call(browser.last_response.body, 'article'))
        unset_link = [browser.last_response.status, article.reload.author_id]
        article.update_columns(author_id: author1.id)
        Article.connection.execute("UPDATE articles SET status = 9 WHERE id = #{article.id}")
        browser.get("/admin/articles/edit/#{article.id}")
        browser.put("/admin/articles/update/#{article.id}", untouched.call(browser.last_response.body, 'article'))
        unknown_state = [browser.last_response.status, Article.connection.select_value("SELECT status FROM articles WHERE id = #{article.id}")]
        custom_acct.update_columns(role: nil)
        browser.get("/admin/accounts/edit/#{custom_acct.id}")
        browser.put("/admin/accounts/update/#{custom_acct.id}", untouched.call(browser.last_response.body, 'account'))
        no_role = [browser.last_response.status, custom_acct.reload.role]
        custom_acct.update_columns(role: 'legacy_auditor')

        # Hand-generated account page: email keyboard, password/confirmation (no crypted_password), role select keeping custom role.
        browser.get("/admin/accounts/edit/#{custom_acct.id}")
        acct_html = Nokogiri::HTML(browser.last_response.body)
        acct_roles = acct_html.css('select[name="account[role]"] option').map { |o| [o['value'], !o['selected'].nil?] }
        browser.put("/admin/accounts/update/#{custom_acct.id}", account: {
          name: 'Grace M.', surname: 'Hopper', email: 'grace@example.com', password: '', password_confirmation: '', role: 'legacy_auditor'
        })
        acct_save_status = browser.last_response.status
        custom_acct.reload

        puts "RESULTS #{JSON.generate(
          new_status: new_status,
          author_queries_small: author_queries_small,
          status_options: status_options,
          priority_options: priority_options,
          author_options: author_options,
          category_options: category_options,
          contact_email_type: contact_email_type,
          slug_type: slug_type,
          ghost_type: ghost_type,
          commentable_type: commentable_type,
          invalid_title_status: invalid_title_status,
          valid_create_status: valid_create_status,
          hint_escaped: hint_escaped, kept: kept, unnamed: unnamed, at_limit: at_limit,
          unset_link: unset_link, unknown_state: unknown_state, no_role: no_role,
          large: [
            browser.last_response.status,
            author_queries_large,
            !large_html.at_css('select[name="article[author_id]"]').nil?,
            large_html.at_css('input[name="article[author_id]"]')&.[]('type'),
            large_html.at_css('input[name="article[author_id]"]')&.[]('value'),
            large_html.at_css('#article_author_id_hint')&.text.to_s.strip,
            last_author.id.to_s,
            last_author.name
          ],
          account: [
            acct_html.at_css('input[name="account[email]"]')&.then { |input| [input['type'], input['inputmode']] },
            !acct_html.at_css('input[name="account[crypted_password]"]').nil?,
            acct_html.at_css('input[name="account[password]"]')&.[]('type'),
            acct_html.at_css('input[name="account[password_confirmation]"]')&.[]('type'),
            acct_roles,
            acct_save_status,
            custom_acct.name,
            custom_acct.role
          ]
        )}"
      RUBY

      res = run_project_script(project, script)
      assert_equal 200, res['new_status']
      assert_equal 1, res['author_queries_small'], 'expected 1 query for <= 200 belongs_to options'
      assert_equal [%w[draft Draft], %w[published Published], %w[archived Archived]], res['status_options']
      assert_equal [['', ''], %w[low Low], %w[high High]], res['priority_options']
      assert_equal [['', ''], ['1', 'Jane Austen'], ['2', 'Mary Shelley']], res['author_options'], 'expected no record to be chosen for a new article'
      assert res['hint_escaped']
      assert_equal [302, '', "a@b.co\nc@d.co", 0], res['kept'], 'expected an untouched save to keep what the form shows'
      assert_match(/\A#\d+\z/, res['unnamed'])
      assert_equal 201, res['at_limit'], 'expected a menu of 200 records and a blank'
      assert_equal [200, nil], res['unset_link']
      assert_equal 9, res['unknown_state'][1]
      assert_equal [200, nil], res['no_role']
      assert_equal [['', ''], ['1', 'Fiction']], res['category_options']
      assert_equal 'text', res['contact_email_type']
      assert_equal 'text', res['slug_type'], 'non-PK belongs_to must stay a plain input'
      assert_equal 'number', res['ghost_type']
      assert_equal 'number', res['commentable_type']
      assert_equal 200, res['invalid_title_status']
      assert_equal 302, res['valid_create_status']

      _, author_q_large, large_select, large_type, large_val, large_hint, last_id, last_name = res['large']
      assert_equal 2, author_q_large, 'expected 1 query for LIMIT 201 + 1 query for current label'
      refute large_select
      assert_equal 'number', large_type
      assert_equal last_id, large_val
      assert_includes large_hint, "Current: #{last_name}"

      email_type, has_crypted, pw_type, pwc_type, roles, acct_save_status, acct_name, acct_role = res['account']
      assert_equal %w[text email], email_type
      refute has_crypted
      assert_equal 'password', pw_type
      assert_equal 'password', pwc_type
      assert_equal [['editor', false], ['admin', false], ['legacy_auditor', true]], roles
      assert_equal 302, acct_save_status
      assert_equal 'Grace M.', acct_name
      assert_equal 'legacy_auditor', acct_role
    ensure
      Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      Object.const_set(:Account, saved_account) if saved_account
    end
  end

  describe 'Sequel real generated v2 project (with Haml app renderer)' do
    it 'generates ERB admin pages by default in a Haml project, lets before_validation populate NOT NULL FKs, and renders bounded many_to_one selects' do
      saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      skip 'sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'

      project = "#{@apptmp}/seq_haml_app"
      # Haml project gets v2 ERB admin pages by default without passing -e erb.
      capture_io { generate(:project, 'seq_haml_app', "--root=#{@apptmp}", '-d=sequel', '-e=haml') }
      capture_io { generate(:admin_app, "--root=#{project}") }
      assert_file_exists "#{project}/admin/views/accounts/_form.erb"

      File.write("#{project}/db/migrate/002_create_fields_models.rb", <<~'RUBY')
        Sequel.migration do
          change do
            create_table :teams do
              primary_key :id
              String :name, null: false
              String :slug
            end
            create_table :categories do
              primary_key :id
              String :title, null: false
            end
            create_table :slots do
              Time :starts_at, primary_key: true
              String :name
            end
            create_table :languages do
              String :code, primary_key: true
            end
            create_table :templates do
              primary_key :id
              String :name
            end
            create_table :posts do
              primary_key :id
              String :title, null: false
              String :contact_email
              foreign_key :template_id, :templates
              foreign_key :slot_at, :slots, type: Time
              foreign_key :language_code, :languages, type: String
              Integer :keyless_id
              Integer :status
              foreign_key :team_id, :teams, null: false
              foreign_key :category_id, :categories
              String :team_slug
              Integer :ghost_id
            end
          end
        end
      RUBY

      File.write("#{project}/models/team.rb", "class Team < Sequel::Model; end\n")
      File.write("#{project}/models/category.rb", "class Category < Sequel::Model; end\n")
      # Tilt::Template is what a view finds first under this name.
      File.write("#{project}/models/slot.rb", "class Slot < Sequel::Model; unrestrict_primary_key; end\n")
      File.write("#{project}/models/language.rb", "class Language < Sequel::Model; end\n")
      File.write("#{project}/models/keyless.rb", "class Keyless < Sequel::Model(:slots); no_primary_key; end\n")
      File.write("#{project}/models/template.rb", "class Template < Sequel::Model; end\n")
      File.write("#{project}/models/post.rb", <<~'RUBY')
        class Post < Sequel::Model
          plugin :enum
          plugin :validation_helpers
          enum :status, { draft: 0, published: 1 }
          many_to_one :team
          many_to_one :category
          many_to_one :template
          many_to_one :slot, key: :slot_at
          many_to_one :language, key: :language_code
          many_to_one :keyless
          many_to_one :by_slug, class: :Team, key: :team_slug, primary_key: :slug
          many_to_one :ghost, class: :MissingGhostModel

          def before_validation
            self.team_id = Team.first&.id if team_id.nil? || team_id.to_s.empty?
            super
          end

          def validate
            super
            validates_presence :title
          end
        end
      RUBY

      app_rb = File.read("#{project}/admin/app.rb")
      app_rb = app_rb.sub(
        "    access_control.roles_for :admin do |role|\n",
        "    access_control.roles_for :reviewer do |role|\n    end\n\n    access_control.roles_for :admin do |role|\n"
      )
      File.write("#{project}/admin/app.rb", app_rb)

      gen_script = <<~'RUBY'
        ENV['RACK_ENV'] = 'test'
        %w[json sequel thor/group padrino-admin padrino-gen].each { |lib| require lib }
        Padrino::Generators.load_components!
        Sequel.extension :migration
        Sequel::Model.db = Sequel.sqlite('db/seq_haml_app_test.db')
        Sequel::Migrator.run(Sequel::Model.db, 'db/migrate')
        Dir['models/*.rb'].sort.each { |f| require File.expand_path(f) }
        File.delete('admin/controllers/accounts.rb')
        FileUtils.rm_rf('admin/views/accounts')
        Padrino::Generators::AdminPage.start(%w[post account -r=.])
        puts 'RESULTS {"generated":true}'
      RUBY
      assert_equal({ 'generated' => true }, run_project_script(project, gen_script))

      assert_file_exists "#{project}/admin/views/posts/_form.erb"
      form_src = File.read("#{project}/admin/views/posts/_form.erb")
      assert_includes form_src, 'admin_field_association(f, :team_id, ::Team, include_blank: false'
      assert_includes form_src, 'admin_field_association(f, :category_id, ::Category, include_blank: true'
      refute_match(/admin_field_association\(f, :(team_slug|slot_at|language_code|keyless_id)/, form_src)

      script = <<~'RUBY'
        ENV['RACK_ENV'] = 'test'
        %w[json nokogiri rack/test sequel].each { |lib| require lib }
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
        require File.expand_path('config/boot')

        admin = Account.create(name: 'Alan', surname: 'Turing', email: 'alan@example.com',
                               password: 'password123', password_confirmation: 'password123', role: 'admin')
        custom_acct = Account.create(name: 'Linus', surname: 'Torvalds', email: 'linus@example.com',
                                     password: 'password123', password_confirmation: 'password123', role: 'custom_ops')
        default_team = Team.create(name: 'Core', slug: 'core')
        cat1 = Category.create(title: 'Updates')
        long_read = Template.create(name: 'Long read')

        browser = Rack::Test::Session.new(Padrino.application)
        browser.env('rack.session', SeqHamlApp::Admin.session_id => admin.id)

        queries = []
        logger = Object.new
        logger.define_singleton_method(:info) { |msg| queries << msg.to_s }
        logger.define_singleton_method(:error) { |_msg| }
        logger.define_singleton_method(:warn) { |_msg| }
        Sequel::Model.db.loggers << logger

        browser.get('/admin/posts/new')
        new_status = browser.last_response.status
        new_html = Nokogiri::HTML(browser.last_response.body)
        team_queries_small = queries.count { |sql| sql.include?('`teams`') || sql.include?('"teams"') }

        # Model before_validation fills in team_id even when blank is submitted.
        browser.post('/admin/posts/create', post: {
          title: 'Auto Team Post', contact_email: 'team@example.com', status: 'published',
          team_id: '', category_id: '', template_id: ''
        })
        auto_team_status = browser.last_response.status
        post = Post.last
        blank_links = [post&.template_id]
        post&.update(template_id: long_read.id)
        browser.put("/admin/posts/update/#{post&.id}", post: { title: 'Auto Team Post', template_id: '' })
        blank_links += [browser.last_response.status, post&.refresh&.template_id]
        template_options = new_html.css('select[name="post[template_id]"] option').map { |o| [o['value'], o.text] }
        auto_team_id = post&.team_id

        # > 200 rows fallback & 1+1 query count.
        204.times { |i| Team.create(name: "Team #{i + 2}") }
        last_team = Team.order(:id).last
        post.update(team_id: last_team.id, category_id: cat1.id)

        queries.clear
        browser.get("/admin/posts/edit/#{post.id}")
        large_html = Nokogiri::HTML(browser.last_response.body)
        team_queries_large = queries.count { |sql| sql.include?('`teams`') || sql.include?('"teams"') }

        # A linked record the list leaves out, here a deleted one, stays selected.
        cat1.db.run('PRAGMA foreign_keys = OFF')
        cat1.delete
        browser.get("/admin/posts/edit/#{post.id}")
        gone = Nokogiri::HTML(browser.last_response.body).at_css('select[name="post[category_id]"] option[selected]')

        browser.get("/admin/accounts/edit/#{custom_acct.id}")
        acct_html = Nokogiri::HTML(browser.last_response.body)
        acct_roles = acct_html.css('select[name="account[role]"] option').map { |o| [o['value'], !o['selected'].nil?] }

        puts "RESULTS #{JSON.generate(
          blank_links: blank_links, template_options: template_options,
          gone: gone && [gone['value'], gone.text],
          new_status: new_status,
          team_queries_small: team_queries_small,
          status_input_type: new_html.at_css('input[name="post[status]"]')&.[]('type'),
          contact_email_type: new_html.at_css('input[name="post[contact_email]"]')&.[]('type'),
          slug_type: new_html.at_css('input[name="post[team_slug]"]')&.[]('type'),
          ghost_type: new_html.at_css('input[name="post[ghost_id]"]')&.[]('type'),
          team_options: new_html.css('select[name="post[team_id]"] option').map { |o| [o['value'], o.text] },
          category_options: new_html.css('select[name="post[category_id]"] option').map { |o| [o['value'], o.text] },
          auto_team: [auto_team_status, auto_team_id, default_team.id],
          large: [
            team_queries_large,
            !large_html.at_css('select[name="post[team_id]"]').nil?,
            large_html.at_css('input[name="post[team_id]"]')&.[]('type'),
            large_html.at_css('input[name="post[team_id]"]')&.[]('value'),
            large_html.at_css('#post_team_id_hint')&.text.to_s.strip,
            last_team.id.to_s,
            last_team.name
          ],
          account: [
            acct_html.at_css('input[name="account[email]"]')&.then { |input| [input['type'], input['inputmode']] },
            !acct_html.at_css('input[name="account[crypted_password]"]').nil?,
            acct_roles
          ]
        )}"
      RUBY

      res = run_project_script(project, script)
      assert_equal 200, res['new_status']
      assert_equal 1, res['team_queries_small']
      assert_equal [['', ''], ['1', 'Long read']], res['template_options']
      assert_equal [nil, 302, nil], res['blank_links']
      assert_equal 'text', res['status_input_type'], 'Sequel enum must remain text_field'
      assert_equal 'text', res['contact_email_type']
      assert_equal 'text', res['slug_type'], 'non-PK many_to_one must stay a plain input'
      assert_equal 'number', res['ghost_type']
      assert_equal [['', ''], %w[1 Core]], res['team_options']
      assert_equal [['', ''], %w[1 Updates]], res['category_options']
      assert_equal [302, res['auto_team'][2], res['auto_team'][2]], res['auto_team']

      team_q_large, large_select, large_type, large_val, large_hint, last_id, last_name = res['large']
      assert_equal 2, team_q_large
      refute large_select
      assert_equal 'number', large_type
      assert_equal last_id, large_val
      assert_includes large_hint, "Current: #{last_name}"

      assert_equal %w[1 #1], res['gone']

      email_type, has_crypted, roles = res['account']
      assert_equal %w[text email], email_type
      refute has_crypted
      assert_equal [['reviewer', false], ['admin', false], ['custom_ops', true]], roles
    ensure
      Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      Object.const_set(:Account, saved_account) if saved_account
    end
  end

  describe 'the key a link points by' do
    it 'gives a menu to an integer, a UUID or an ObjectId only' do
      column = Padrino::Admin::Generators::Orm::Column.new(:author_id, :string)
      types = { integer: :association_select, uuid: :association_select, 'BSON::ObjectId' => :association_select,
                string: :text_field, datetime: :text_field, nil => :text_field }
      types.each do |key_type, expected|
        orm = Padrino::Admin::Generators::Orm.new('account', :activerecord, [column])
        orm.stubs(:belongs_to_association).returns({ key_type: key_type, target_class_name: 'Author', optional: true, fallback_type: :text_field })
        assert_equal expected, orm.v2_column_fields.first[:field_type], key_type.inspect
      end
    end
  end

  describe 'Mongoid field generation' do
    it 'maps email and _id belongs_to with text_field fallback and skips non-_id, polymorphic, and missing targets' do
      mongoid_mod = Module.new
      doc_mod = Module.new
      mongoid_mod.const_set(:Document, doc_mod)
      Object.const_set(:Mongoid, mongoid_mod) unless Object.const_defined?(:Mongoid, false)

      rel_class = Class.new do
        attr_reader :name, :foreign_key, :options, :primary_key

        def self.name
          'Mongoid::Association::Referenced::BelongsTo'
        end

        def initialize(name:, foreign_key:, klass_proc:, optional: false, polymorphic: false, primary_key: '_id')
          @name = name
          @foreign_key = foreign_key
          @klass_proc = klass_proc
          @options = { optional: optional }
          @polymorphic = polymorphic
          @primary_key = primary_key
        end

        def polymorphic?
          @polymorphic
        end

        def klass
          @klass_proc.call
        end
      end

      field_struct = Struct.new(:name, :type)
      bson_id_type = Class.new { def self.to_s; 'BSON::ObjectId'; end }
      author_klass, country_klass = [bson_id_type, String].map do |key_type|
        Class.new do
          include Mongoid::Document
          define_singleton_method(:fields) { { '_id' => field_struct.new('_id', key_type) } }
        end
      end
      Object.const_set(:MongoidAuthor, author_klass)
      Object.const_set(:MongoidCountry, country_klass)
      Object.const_set(:MongoidKeyless, Class.new { include Mongoid::Document; define_singleton_method(:fields) { {} } })

      post_klass = Class.new do
        include Mongoid::Document
        define_singleton_method(:fields) do
          {
            '_id' => field_struct.new('_id', bson_id_type),
            'contact_email' => field_struct.new('contact_email', String),
            'author_id' => field_struct.new('author_id', Object),
            'editor_id' => field_struct.new('editor_id', Object),
            'country_id' => field_struct.new('country_id', Object),
            'keyless_id' => field_struct.new('keyless_id', Object),
            'author_slug' => field_struct.new('author_slug', String),
            'ghost_id' => field_struct.new('ghost_id', bson_id_type),
            'parent_id' => field_struct.new('parent_id', bson_id_type)
          }
        end
        define_singleton_method(:relations) do
          {
            'author' => rel_class.new(name: 'author', foreign_key: 'author_id', klass_proc: -> { MongoidAuthor }, optional: false),
            'editor' => rel_class.new(name: 'editor', foreign_key: 'editor_id', klass_proc: -> { MongoidAuthor }, optional: true),
            'country' => rel_class.new(name: 'country', foreign_key: 'country_id', klass_proc: -> { MongoidCountry }, optional: true),
            'keyless' => rel_class.new(name: 'keyless', foreign_key: 'keyless_id', klass_proc: -> { MongoidKeyless }, optional: true),
            'by_slug' => rel_class.new(name: 'by_slug', foreign_key: 'author_slug', klass_proc: -> { MongoidAuthor }, primary_key: 'slug'),
            'ghost' => rel_class.new(name: 'ghost', foreign_key: 'ghost_id', klass_proc: -> { raise NameError, 'uninitialized constant Ghost' }),
            'parent' => rel_class.new(name: 'parent', foreign_key: 'parent_id', klass_proc: -> { MongoidAuthor }, polymorphic: true)
          }
        end
      end
      Object.const_set(:MongoidPost, post_klass)

      orm = Padrino::Admin::Generators::Orm.new('mongoid_post', :mongoid)
      fields = orm.v2_column_fields.to_h { |f| [f[:name], f] }

      assert_equal :text_field, fields['contact_email'][:field_type]
      assert_equal :association_select, fields['author_id'][:field_type]
      assert_equal 'MongoidAuthor', fields['author_id'][:target_class_name]
      refute fields['author_id'][:include_blank]
      assert_equal :text_field, fields['author_id'][:fallback_type]
      assert_equal :association_select, fields['editor_id'][:field_type]
      assert fields['editor_id'][:include_blank]
      assert_equal :text_field, fields['country_id'][:field_type]
      assert_equal :text_field, fields['keyless_id'][:field_type]
      assert_equal :text_field, fields['author_slug'][:field_type]
      assert_equal :text_field, fields['ghost_id'][:field_type]
      assert_equal :text_field, fields['parent_id'][:field_type]
    ensure
      Object.send(:remove_const, :MongoidPost) if Object.const_defined?(:MongoidPost, false)
      Object.send(:remove_const, :MongoidKeyless) if Object.const_defined?(:MongoidKeyless, false)
      Object.send(:remove_const, :MongoidCountry) if Object.const_defined?(:MongoidCountry, false)
      Object.send(:remove_const, :MongoidAuthor) if Object.const_defined?(:MongoidAuthor, false)
      Object.send(:remove_const, :Mongoid) if defined?(mongoid_mod) && Object.const_defined?(:Mongoid, false) && Object.const_get(:Mongoid).equal?(mongoid_mod)
    end
  end

  describe 'legacy 0.19.0 output untouched' do
    it 'keeps legacy admin forms on text_field for email and role' do
      project = "#{@apptmp}/legacy_fields_app"
      capture_io { generate(:project, 'legacy_fields_app', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      FileUtils.mkdir_p("#{project}/admin")
      File.write("#{project}/admin/app.rb", "module LegacyFieldsApp\n  class Admin < Padrino::Application\n    register Padrino::Admin::AccessControl\n  end\nend\n")
      Thor::LineEditor.stubs(:readline).returns(*['y'] * 60, nil)
      capture_io { generate(:admin_app, "--root=#{project}") }

      form = File.read("#{project}/admin/views/accounts/_form.erb")
      assert_includes form, 'f.text_field :email'
      assert_includes form, 'f.text_field :role'
      refute_includes form, 'email_field'
      refute_includes form, 'admin_field_role_options'
    end
  end
end
