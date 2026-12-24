require_relative '../helper'
require 'json'
require 'nokogiri'
require 'open3'
require 'padrino-gen/generators/cli'

describe 'AdminShowPage' do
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

  def generate_legacy_admin(project, orm:, renderer:)
    capture_io { generate(:project, File.basename(project), "--root=#{File.dirname(project)}", "-d=#{orm}", "-e=#{renderer}") }
    FileUtils.mkdir_p("#{project}/admin")
    File.write("#{project}/admin/app.rb", "module SampleProject\n  class Admin < Padrino::Application\n    register Padrino::Admin::AccessControl\n  end\nend\n")
    Thor::LineEditor.stubs(:readline).returns(*['y'] * 60, nil)
    capture_io { generate(:admin_app, "--root=#{project}") }
  end

  describe 'Orm show column exclusion and display column selection' do
    it 'leaves out columns that hold a secret by their name, everywhere a column is picked' do
      column = ->(name, type = :string) { Padrino::Admin::Generators::Orm::Column.new(name, type) }
      secret = %i[password crypted_password password_digest password_hash salt password_salt reset_token token otp_secret api_key
                  remember_digest apiToken]
      plain = %i[tokenizer secretary_name keyword digest api_keys_note]
      columns = [column.call(:id, :integer), *secret.map(&column), *plain.map(&column), column.call(:weekly_digest, :boolean),
                 column.call(:token_count, :integer), column.call(:private_key, :text)]
      %i[activerecord sequel mongoid].each do |adapter|
        orm = Padrino::Admin::Generators::Orm.new('not_loaded_member', adapter, columns)
        kept = ['id', *plain.map(&:to_s)]
        assert_equal(kept + %w[weekly_digest token_count], orm.shown_columns.map { |shown| shown.name.to_s })
        assert_equal(kept + %w[weekly_digest token_count], orm.v2_show_columns.map { |shown| shown[:name].to_s })
        assert_equal kept - ['id'], orm.searchable_columns
        assert_equal kept + %w[weekly_digest token_count], orm.sortable_columns
        assert_equal :tokenizer, orm.display_column.name
      end
      only_secret = Padrino::Admin::Generators::Orm.new('not_loaded_member', :activerecord, [column.call(:api_token), column.call(:id, :integer)])
      assert_equal :id, only_secret.link_column.name
    end

    it 'excludes every password and salt column while keeping id' do
      columns = [
        Padrino::Admin::Generators::Orm::Column.new(:id, :integer),
        Padrino::Admin::Generators::Orm::Column.new(:crypted_password, :string),
        Padrino::Admin::Generators::Orm::Column.new(:password_digest, :string),
        Padrino::Admin::Generators::Orm::Column.new(:password_hash, :string),
        Padrino::Admin::Generators::Orm::Column.new(:salt, :string),
        Padrino::Admin::Generators::Orm::Column.new(:encrypted_password, :string),
        Padrino::Admin::Generators::Orm::Column.new(:password_salt, :string),
        Padrino::Admin::Generators::Orm::Column.new(:password, :string),
        Padrino::Admin::Generators::Orm::Column.new(:email, :string)
      ]
      orm = Padrino::Admin::Generators::Orm.new('not_loaded_secret_user', :activerecord, columns)
      shown_names = orm.v2_show_columns.map { |col| col[:name].to_s }
      assert_equal %w[id email], shown_names
      assert_equal :email, orm.display_column.name
    end
  end

  describe 'a column that links to another record' do
    it "is never the record's name, and a link that can't be described doesn't stop the generator" do
      column = ->(name, type = :string) { Padrino::Admin::Generators::Orm::Column.new(name, type) }
      columns = [column.call(:owner_code), column.call(:region_code), column.call(:item_type), column.call(:body, :text)]
      broken = Object.new
      def broken.foreign_key; raise ArgumentError; end
      links = {
        activerecord: [broken, stub(foreign_key: %w[owner_code region_code], polymorphic?: false), stub(foreign_key: 'item_id', foreign_type: 'item_type', polymorphic?: true)],
        mongoid: [broken, stub(foreign_key: %w[owner_code region_code], polymorphic?: false), stub(foreign_key: 'item_id', inverse_type: 'item_type', polymorphic?: true)]
      }
      links[:mongoid].each { |link| link.stubs(:class).returns(stub(name: 'Mongoid::Association::Referenced::BelongsTo')) }

      links.each do |orm_name, list|
        orm = Padrino::Admin::Generators::Orm.new('not_loaded_note', orm_name, columns)
        model = orm_name == :mongoid ? stub(relations: list.each_with_index.to_h { |link, i| [i.to_s, link] }) : stub(reflect_on_all_associations: list)
        orm.instance_variable_set(:@klass, model)
        orm.stubs(:enum?).returns(false)
        assert_equal :body, orm.display_column.name, orm_name.to_s
        assert_equal :body, orm.link_column.name, orm_name.to_s
      end
    end

    it 'gives way to the id, then to a column with a value to read' do
      column = ->(name, type) { Padrino::Admin::Generators::Orm::Column.new(name, type) }
      link = ->(*columns) { Padrino::Admin::Generators::Orm.new('not_loaded_note', :activerecord, columns).link_column.name }

      assert_equal :id, link.call(column.call(:count, :integer), column.call(:id, :integer))
      assert_equal :count, link.call(column.call(:photo, :binary), column.call(:active, :boolean), column.call(:price, :decimal), column.call(:count, :integer))
      assert_equal :active, link.call(column.call(:photo, :binary), column.call(:active, :boolean))
    end
  end

  describe 'Active Record real generated v2 project' do
    it 'serves show page, list links, enums, belongs_to with <=1 query, escaping, list params, 404, and non-shadowing routes' do
      saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'

      project = "#{@apptmp}/ar_show_app"
      capture_io { generate(:project, 'ar_show_app', "--root=#{@apptmp}", '-d=activerecord', '-e=erb') }
      capture_io { generate(:admin_app, "--root=#{project}") }

      acct_mig = "#{project}/db/migrate/001_create_accounts.rb"
      File.write(acct_mig, File.read(acct_mig).sub(/< ActiveRecord::Migration\b(?!\[)/, '< ActiveRecord::Migration[6.0]'))

      File.write("#{project}/db/migrate/002_create_show_models.rb", <<~'RUBY')
        class CreateShowModels < ActiveRecord::Migration[6.0]
          def change
            create_table :authors do |t|
              t.string :name, null: false
              t.string :surname
            end
            create_table :categories do |t|
              t.string :title, null: false
            end
            create_table :texts do |t|
              t.string :author_code
              t.string :mood
              t.string :title
              t.boolean :answer
            end
            create_table :articles do |t|
              t.string :title
              t.text :body
              t.integer :status, null: false, default: 0
              t.boolean :featured
              t.decimal :price, precision: 10, scale: 2
              t.integer :author_id, null: false
              t.integer :category_id
              t.string :crypted_password
              t.string :password_digest
              t.string :password_hash
              t.string :salt
              t.timestamps null: true
            end
            create_table :metrics do |t|
              t.integer :count, null: false
              t.boolean :active
            end
          end
        end
      RUBY

      File.write("#{project}/models/author.rb", "class Author < ActiveRecord::Base\nend\n")
      File.write("#{project}/models/category.rb", "class Category < ActiveRecord::Base\nend\n")
      File.write("#{project}/models/article.rb", <<~'RUBY')
        class Article < ActiveRecord::Base
          enum :status, { draft: 0, in_review: 1, published: 2 }
          belongs_to :author
          belongs_to :category, optional: true
        end
      RUBY
      File.write("#{project}/models/metric.rb", "class Metric < ActiveRecord::Base\nend\n")
      File.write("#{project}/models/text.rb", <<~'RUBY')
        class Text < ActiveRecord::Base
          enum :answer, { positive: true, negative: false }
          enum :mood, { warm: 'warm', cold: 'cold' }
          belongs_to :author, class_name: 'MissingAuthor', foreign_key: :author_code, optional: true
        end
      RUBY

      script = <<~'RUBY'
        require 'json'
        require 'nokogiri'
        require 'rack/test'
        require 'active_record'
        require 'thor/group'
        require 'padrino-gen'
        require 'padrino-gen/generators/cli'
        require 'padrino-admin'
        Padrino::Generators.load_components!

        module BCrypt
          class Password < String
            def self.create(secret)
              new("hashed:#{secret}")
            end
            def ==(other)
              to_s == "hashed:#{other}"
            end
          end
        end

        db_path = File.expand_path('db/ar_show_test.sqlite3')
        ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: db_path)
        Dir[File.expand_path('db/migrate/*.rb')].sort.each { |f| require f }
        CreateAccounts.new.migrate(:up)
        CreateShowModels.new.migrate(:up)
        Dir[File.expand_path('models/*.rb')].sort.each { |f| require f }

        $stdout = StringIO.new
        Padrino::Generators::AdminPage.start(['article', 'metric', 'text', "-r=#{Dir.pwd}"])
        $stdout = STDOUT

        %w[Account Author Category Article Metric Text].each do |c|
          Object.send(:remove_const, c.to_sym) if Object.const_defined?(c.to_sym, false)
        end
        $LOADED_FEATURES.reject! { |f| f.start_with?(File.expand_path('models')) }

        require File.expand_path('config/boot')
        ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: db_path)

        admin = Account.create!(name: 'Admin', surname: 'User', email: 'admin@example.com', password: 'secretpassword', password_confirmation: 'secretpassword', role: 'admin')
        author = Author.create!(name: 'Ada', surname: 'Lovelace')
        cat_live = Category.create!(title: 'Engineering & <Ops>')
        cat_gone = Category.create!(title: 'Temporary')
        gone_id = cat_gone.id

        a1 = Article.create!(
          title: 'Alpha <b>Title</b>',
          body: "Line one\nLine two <script>alert(1)</script>",
          status: :in_review,
          featured: true,
          price: BigDecimal('19.95'),
          author_id: author.id,
          category_id: cat_live.id,
          crypted_password: 'SECRET_CRYPTED_VALUE',
          password_digest: 'SECRET_DIGEST_VALUE',
          password_hash: 'SECRET_HASH_VALUE',
          salt: 'SECRET_SALT_VALUE'
        )
        a2 = Article.create!(
          title: 'Beta Missing Cat',
          body: 'Second',
          status: :draft,
          featured: false,
          price: BigDecimal('10'),
          author_id: author.id,
          category_id: gone_id
        )
        a3 = Article.create!(
          title: '',
          body: 'Blank title & nil cat',
          status: :published,
          featured: nil,
          price: nil,
          author_id: author.id,
          category_id: nil
        )
        cat_gone.destroy!
        metric = Metric.create!(count: 42, active: true)

        c = Rack::Test::Session.new(Padrino.application)
        c.env('rack.session', ArShowApp::Admin.session_id => admin.id)

        # Route non-shadowing & 404
        c.get '/admin/articles/new'
        new_status = c.last_response.status
        c.get "/admin/articles/edit/#{a1.id}"
        edit_status = c.last_response.status
        c.get '/admin/articles/show/999999'
        missing_status = c.last_response.status
        c.get '/admin/articles/show/nonexistent'
        bad_id_status = c.last_response.status

        # List page links (first text column + blank fallback + preserves sort/q)
        c.get '/admin/articles?sort=-title&q=Alpha'
        list_doc = Nokogiri::HTML(c.last_response.body)
        alpha_link = list_doc.at_css('a.admin-record-link')
        c.get '/admin/articles'
        full_list_doc = Nokogiri::HTML(c.last_response.body)
        blank_link = full_list_doc.css('a.admin-record-link').find { |a| a['href'].include?("/show/#{a3.id}") }
        actions_present = !full_list_doc.at_css(".admin-col-actions a[href*='/edit/#{a1.id}']").nil? &&
                          !full_list_doc.at_css(".admin-col-actions form[action*='/destroy/#{a1.id}']").nil?

        # Model with no text columns links via id
        c.get '/admin/metrics'
        metric_doc = Nokogiri::HTML(c.last_response.body)
        metric_link = metric_doc.at_css('a.admin-record-link')

        # A model's name can't clash with a name in the view, a link never shows another record's key, and an
        # enum kept in a boolean column shows its name.
        text = Text.create!(author_code: 'ada', mood: :warm, title: 'Greeting', answer: :negative)
        c.get '/admin/texts'
        text_page = [c.last_response.status, Nokogiri::HTML(c.last_response.body).at_css('a.admin-record-link')&.text]
        c.get "/admin/texts/show/#{text.id}"
        text_doc = Nokogiri::HTML(c.last_response.body)
        text_page += [text_doc.at_css('h1').text.strip, text_doc.css('dl.admin-show-list dd').last.text.strip]

        # Show page for a1 with SQL query counting
        queries = []
        sub = ActiveSupport::Notifications.subscribe('sql.active_record') do |_n, _s, _f, _id, payload|
          next if payload[:name] == 'SCHEMA' || payload[:sql].start_with?('PRAGMA')
          queries << payload[:sql]
        end
        c.get "/admin/articles/show/#{a1.id}?page=2&sort=-title&q=Alpha"
        ActiveSupport::Notifications.unsubscribe(sub)
        show1_status = c.last_response.status
        show1_body = c.last_response.body
        show1_doc = Nokogiri::HTML(show1_body)
        dl1 = show1_doc.css('dl.admin-show-list dt').zip(show1_doc.css('dl.admin-show-list dd')).to_h { |dt, dd| [dt.text.strip, dd] }
        author_queries_a1 = queries.count { |sql| sql.include?('"authors"') }
        category_queries_a1 = queries.count { |sql| sql.include?('"categories"') }

        # Show page for a2 (deleted category -> "#<id>", boolean false)
        c.get "/admin/articles/show/#{a2.id}"
        show2_doc = Nokogiri::HTML(c.last_response.body)
        dl2 = show2_doc.css('dl.admin-show-list dt').zip(show2_doc.css('dl.admin-show-list dd')).to_h { |dt, dd| [dt.text.strip, dd] }

        # Show page for a3 (nil category -> 0 queries on categories, nil boolean)
        queries3 = []
        sub3 = ActiveSupport::Notifications.subscribe('sql.active_record') do |_n, _s, _f, _id, payload|
          next if payload[:name] == 'SCHEMA' || payload[:sql].start_with?('PRAGMA')
          queries3 << payload[:sql]
        end
        c.get "/admin/articles/show/#{a3.id}"
        ActiveSupport::Notifications.unsubscribe(sub3)
        show3_doc = Nokogiri::HTML(c.last_response.body)
        dl3 = show3_doc.css('dl.admin-show-list dt').zip(show3_doc.css('dl.admin-show-list dd')).to_h { |dt, dd| [dt.text.strip, dd] }
        category_queries_a3 = queries3.count { |sql| sql.include?('"categories"') }

        # Account show page never leaks crypted_password
        c.get "/admin/accounts/show/#{admin.id}"
        acct_show_status = c.last_response.status
        acct_show_body = c.last_response.body

        # Delete from show page preserves list params
        del_form = show1_doc.at_css('form[data-confirm]')
        c.delete del_form['action']
        del_redirect = c.last_response.location
        still_exists = Article.exists?(a1.id)

        puts "RESULTS #{JSON.generate({
          new_status: new_status,
          edit_status: edit_status,
          missing_status: missing_status,
          bad_id_status: bad_id_status,
          alpha_href: alpha_link['href'],
          alpha_text: alpha_link.text,
          blank_text: blank_link&.text,
          actions_present: actions_present,
          metric_href: metric_link&.[]('href'),
          metric_text: metric_link&.text,
          text_page: text_page,
          show1_status: show1_status,
          show1_h1: show1_doc.at_css('h1').text.strip,
          show1_labels: dl1.keys,
          show1_body_text: dl1['Body'].text,
          show1_body_classes: dl1['Body']['class'],
          show1_has_script_tag: show1_doc.css('dl script').any?,
          show1_status_val: dl1['Status'].text.strip,
          show1_featured_icon: dl1['Featured'].at_css('svg use')&.[]('href'),
          show1_featured_sr: dl1['Featured'].at_css('.visually-hidden')&.text,
          show1_price: dl1['Price'].text.strip,
          show1_author: dl1['Author'].text.strip,
          show1_category: dl1['Category'].text.strip,
          show1_created_present: !dl1['Created at'].text.strip.empty?,
          show1_leaks_secret: %w[SECRET_CRYPTED_VALUE SECRET_DIGEST_VALUE SECRET_HASH_VALUE SECRET_SALT_VALUE].any? { |s| show1_body.include?(s) },
          author_queries_a1: author_queries_a1,
          category_queries_a1: category_queries_a1,
          show1_list_href: show1_doc.css('a').find { |a| a.text.strip == 'List' }&.[]('href'),
          show1_edit_href: show1_doc.css('a').find { |a| a.text.strip == 'Edit' }&.[]('href'),
          show1_del_action: del_form['action'],
          show1_del_confirm: del_form['data-confirm'],
          show1_del_confirm_title: del_form['data-confirm-title'],
          show2_category: dl2['Category'].text.strip,
          show2_gone_id: gone_id,
          show2_featured_icon: dl2['Featured'].at_css('svg use')&.[]('href'),
          show3_category: dl3['Category'].text.strip,
          show3_featured_empty: dl3['Featured'].text.strip.empty? && dl3['Featured'].at_css('svg').nil?,
          category_queries_a3: category_queries_a3,
          acct_show_status: acct_show_status,
          acct_leaks_password: acct_show_body.include?('hashed:secretpassword') || acct_show_body.include?('Crypted password'),
          del_redirect: del_redirect,
          still_exists: still_exists
        })}"
      RUBY

      res = run_project_script(project, script)
      assert_equal 200, res['new_status']
      assert_equal 200, res['edit_status']
      assert_equal 404, res['missing_status']
      assert_equal 404, res['bad_id_status']
      assert_includes res['alpha_href'], '/admin/articles/show/'
      assert_includes res['alpha_href'], 'sort=-title'
      assert_includes res['alpha_href'], 'q=Alpha'
      assert_equal 'Alpha <b>Title</b>', res['alpha_text']
      assert_match(/\A\d+\z/, res['blank_text'])
      assert_equal [200, 'Greeting', 'Text: Greeting', 'Negative'], res['text_page']
      assert res['actions_present']
      assert_match(%r{\A/admin/metrics/show/\d+\z}, res['metric_href'])
      assert_match(/\A\d+\z/, res['metric_text'])

      assert_equal 200, res['show1_status']
      assert_equal 'Article: Alpha <b>Title</b>', res['show1_h1']
      ['Crypted password', 'Password digest', 'Password hash', 'Salt'].each do |secret_label|
        refute_includes res['show1_labels'], secret_label
      end
      refute res['show1_leaks_secret']
      assert_equal "Line one\nLine two <script>alert(1)</script>", res['show1_body_text']
      assert_includes res['show1_body_classes'], 'admin-show-text'
      refute res['show1_has_script_tag']
      assert_equal 'In review', res['show1_status_val']
      assert_equal '#bi-check-lg', res['show1_featured_icon']
      assert_equal 'true', res['show1_featured_sr']
      assert_equal '19.95', res['show1_price']
      assert_equal 'Ada Lovelace', res['show1_author']
      assert_equal 'Engineering & <Ops>', res['show1_category']
      assert res['show1_created_present']
      assert_operator res['author_queries_a1'], :<=, 1
      assert_operator res['category_queries_a1'], :<=, 1

      assert_includes res['show1_list_href'], '/admin/articles?'
      assert_includes res['show1_list_href'], 'page=2'
      assert_includes res['show1_list_href'], 'sort=-title'
      assert_includes res['show1_list_href'], 'q=Alpha'
      assert_includes res['show1_edit_href'], '/admin/articles/edit/'
      assert_includes res['show1_edit_href'], 'page=2'
      assert_includes res['show1_edit_href'], 'sort=-title'
      assert_includes res['show1_edit_href'], 'q=Alpha'
      assert_includes res['show1_del_action'], '/admin/articles/destroy/'
      assert_includes res['show1_del_action'], 'page=2'
      assert_includes res['show1_del_confirm'], 'Alpha <b>Title</b>'
      assert_equal 'Are you sure?', res['show1_del_confirm_title']

      assert_equal "##{res['show2_gone_id']}", res['show2_category']
      assert_equal '#bi-x-lg', res['show2_featured_icon']
      assert_equal '', res['show3_category']
      assert res['show3_featured_empty']
      assert_equal 0, res['category_queries_a3']

      assert_equal 200, res['acct_show_status']
      refute res['acct_leaks_password']
      assert_includes res['del_redirect'], '/admin/articles?'
      assert_includes res['del_redirect'], 'page=2'
      assert_includes res['del_redirect'], 'sort=-title'
      assert_includes res['del_redirect'], 'q=Alpha'
      refute res['still_exists']
    ensure
      Object.const_set(:Account, saved_account) if saved_account && !Object.const_defined?(:Account, false)
    end
  end

  describe 'Sequel real generated v2 project' do
    it 'serves show page with Sequel enum, many_to_one label/fallback and <=1 query, decimals, booleans, escaping, and id fallback link' do
      saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'

      project = "#{@apptmp}/sq_show_app"
      capture_io { generate(:project, 'sq_show_app', "--root=#{@apptmp}", '-d=sequel', '-e=erb', '-a=sqlite') }
      capture_io { generate(:admin_app, "--root=#{project}") }

      File.write("#{project}/db/migrate/002_create_show_models.rb", <<~'RUBY')
        Sequel.migration do
          change do
            create_table :authors do
              primary_key :id
              String :name, null: false
            end
            create_table :templates do
              primary_key :id
              String :title, null: false
            end
            create_table :articles do
              primary_key :id
              String :title
              String :body, text: true
              Integer :status, null: false, default: 0
              TrueClass :featured
              BigDecimal :price, size: [10, 2]
              Integer :author_id, null: false
              Integer :template_id
              String :crypted_password
              String :salt
              DateTime :created_at
              DateTime :updated_at
            end
            create_table :metrics do
              primary_key :id
              String :author_code
              Integer :count, null: false
            end
          end
        end
      RUBY

      File.write("#{project}/models/author.rb", "class Author < Sequel::Model\nend\n")
      # Tilt::Template is what a view finds first under this name.
      File.write("#{project}/models/template.rb", "class Template < Sequel::Model\nend\n")
      File.write("#{project}/models/article.rb", <<~'RUBY')
        class Article < Sequel::Model
          plugin :enum
          enum :status, draft: 0, in_review: 1, published: 2
          many_to_one :author
          many_to_one :template
        end
      RUBY
      File.write("#{project}/models/metric.rb", "class Metric < Sequel::Model\n  many_to_one :author, key: :author_code\nend\n")

      script = <<~'RUBY'
        require 'json'
        require 'logger'
        require 'nokogiri'
        require 'rack/test'
        require 'sequel'
        require 'thor/group'
        require 'padrino-gen'
        require 'padrino-gen/generators/cli'
        require 'padrino-admin'
        Padrino::Generators.load_components!

        module BCrypt
          class Password < String
            def self.create(secret)
              new("hashed:#{secret}")
            end
            def ==(other)
              to_s == "hashed:#{other}"
            end
          end
        end

        db_path = File.expand_path('db/sq_show_test.sqlite3')
        File.write('config/database.rb', "Sequel::Model.db = Sequel.sqlite(#{db_path.inspect})\n")
        Sequel.extension :migration
        Sequel::Model.db = Sequel.sqlite(db_path)
        Sequel::Migrator.run(Sequel::Model.db, 'db/migrate')
        Dir[File.expand_path('models/*.rb')].sort.each { |f| require f }

        $stdout = StringIO.new
        Padrino::Generators::AdminPage.start(['article', 'metric', "-r=#{Dir.pwd}"])
        $stdout = STDOUT

        %w[Account Author Template Article Metric].each do |c|
          Object.send(:remove_const, c.to_sym) if Object.const_defined?(c.to_sym, false)
        end
        $LOADED_FEATURES.reject! { |f| f.start_with?(File.expand_path('models')) }

        require File.expand_path('config/boot')

        admin = Account.create(name: 'Admin', surname: 'User', email: 'admin@example.com', password: 'secretpassword', password_confirmation: 'secretpassword', role: 'admin')
        author = Author.create(name: 'Grace Hopper')
        cat_live = Template.create(title: 'Compilers')
        cat_gone = Template.create(title: 'Deleted Cat')
        gone_id = cat_gone.id

        a1 = Article.create(
          title: 'Sequel Post',
          body: "First\nSecond <img src=x onerror=alert(1)>",
          status: :in_review,
          featured: true,
          price: BigDecimal('42.50'),
          author_id: author.id,
          template_id: cat_live.id,
          crypted_password: 'SQ_SECRET_PASSWORD',
          salt: 'SQ_SECRET_SALT',
          created_at: Time.now - 60,
          updated_at: Time.now
        )
        a2 = Article.create(
          title: 'Orphaned',
          body: 'Gone template',
          status: :draft,
          featured: false,
          price: BigDecimal('0.25'),
          author_id: author.id,
          template_id: gone_id
        )
        cat_gone.destroy
        metric = Metric.create(author_code: 'ada', count: 7)

        c = Rack::Test::Session.new(Padrino.application)
        c.env('rack.session', SqShowApp::Admin.session_id => admin.id)

        c.get '/admin/articles/new'
        new_status = c.last_response.status
        c.get "/admin/articles/edit/#{a1.id}"
        edit_status = c.last_response.status
        c.get '/admin/articles/show/999999'
        missing_status = c.last_response.status

        sql_log = []
        spy = Object.new
        spy.define_singleton_method(:info) { |msg| sql_log << msg.to_s }
        spy.define_singleton_method(:error) { |_msg| nil }
        Sequel::Model.db.loggers << spy
        c.get "/admin/articles/show/#{a1.id}?page=3&sort=title&q=Seq"
        Sequel::Model.db.loggers.delete(spy)

        show1_status = c.last_response.status
        show1_body = c.last_response.body
        show1_doc = Nokogiri::HTML(show1_body)
        dl1 = show1_doc.css('dl.admin-show-list dt').zip(show1_doc.css('dl.admin-show-list dd')).to_h { |dt, dd| [dt.text.strip, dd] }
        author_queries = sql_log.count { |s| s.include?('`authors`') || s.include?('"authors"') || s.include?('FROM authors') }
        template_queries = sql_log.count { |s| s.include?('`templates`') || s.include?('"templates"') || s.include?('FROM templates') }

        c.get "/admin/articles/show/#{a2.id}"
        show2_doc = Nokogiri::HTML(c.last_response.body)
        dl2 = show2_doc.css('dl.admin-show-list dt').zip(show2_doc.css('dl.admin-show-list dd')).to_h { |dt, dd| [dt.text.strip, dd] }

        c.get '/admin/metrics'
        metric_link = Nokogiri::HTML(c.last_response.body).at_css('a.admin-record-link')

        # SQLite can hold text as a blob, which comes back as raw bytes.
        raw_id = Article.dataset.insert(title: "\u00c9" * 300, body: Sequel.blob("\u00e9 raw\nline"), author_id: author.id, created_at: Time.now, updated_at: Time.now)
        c.get "/admin/articles/show/#{raw_id}"
        raw_status = c.last_response.status
        raw_doc = Nokogiri::HTML(c.last_response.body)
        c.get '/admin/articles'
        long_link = Nokogiri::HTML(c.last_response.body).at_css("a.admin-record-link[href='/admin/articles/show/#{raw_id}']")

        puts "RESULTS #{JSON.generate({
          raw_status: raw_status,
          raw_texts: raw_doc.css('dd.admin-show-text').map(&:text),
          long_link: long_link&.text,
          new_status: new_status,
          edit_status: edit_status,
          missing_status: missing_status,
          show1_status: show1_status,
          show1_status_val: dl1['Status'].text.strip,
          show1_price: dl1['Price'].text.strip,
          show1_author: dl1['Author'].text.strip,
          show1_template: dl1['Template'].text.strip,
          show1_body_text: dl1['Body'].text,
          show1_has_img_tag: show1_doc.css('dl img').any?,
          show1_leaks_secret: show1_body.include?('SQ_SECRET_PASSWORD') || show1_body.include?('SQ_SECRET_SALT') || dl1.key?('Crypted password') || dl1.key?('Salt'),
          author_queries: author_queries,
          template_queries: template_queries,
          show2_template: dl2['Template'].text.strip,
          gone_id: gone_id,
          metric_href: metric_link&.[]('href'),
          metric_text: metric_link&.text
        })}"
      RUBY

      res = run_project_script(project, script)
      assert_equal 200, res['new_status']
      assert_equal 200, res['edit_status']
      assert_equal 404, res['missing_status']
      assert_equal 200, res['show1_status']
      assert_equal 'In review', res['show1_status_val']
      assert_equal '42.5', res['show1_price']
      assert_equal 'Grace Hopper', res['show1_author']
      assert_equal 'Compilers', res['show1_template']
      assert_equal "First\nSecond <img src=x onerror=alert(1)>", res['show1_body_text']
      refute res['show1_has_img_tag']
      refute res['show1_leaks_secret']
      assert_operator res['author_queries'], :<=, 1
      assert_operator res['template_queries'], :<=, 1
      assert_equal "##{res['gone_id']}", res['show2_template']
      assert_equal 200, res['raw_status']
      assert_includes res['raw_texts'], "?? raw\nline"
      assert_includes res['raw_texts'], "\u00c9" * 300
      assert_equal "#{"\u00c9" * 119}\u2026", res['long_link']
      assert_match(%r{\A/admin/metrics/show/\d+\z}, res['metric_href'])
      assert_match(/\A\d+\z/, res['metric_text'])
    ensure
      Object.const_set(:Account, saved_account) if saved_account && !Object.const_defined?(:Account, false)
    end
  end

  describe 'Mongoid generator-level show page' do
    it 'generates show route, show.erb with association/decimal/boolean and no secrets, links in index.erb, and revokes show.erb on destroy' do
      saved_mongoid = Object.const_defined?(:Mongoid, false)
      unless saved_mongoid
        mongoid_mod = Module.new
        mongoid_mod.const_set(:Document, Module.new)
        mongoid_mod.const_set(:Boolean, Class.new)
        Object.const_set(:Mongoid, mongoid_mod)
      end

      field_struct = Struct.new(:name, :type)
      rel_class = Class.new do
        attr_reader :klass, :foreign_key, :primary_key, :options

        def initialize(klass:, foreign_key:)
          @klass = klass
          @foreign_key = foreign_key
          @primary_key = '_id'
          @options = { optional: true }
        end

        def polymorphic?; false; end
      end
      Mongoid.const_set(:MockBelongsTo, rel_class) unless Mongoid.const_defined?(:MockBelongsTo, false)

      author_klass = Class.new do
        include Mongoid::Document
        define_singleton_method(:fields) { { '_id' => field_struct.new('_id', Object) } }
      end
      Object.const_set(:MongoidShowAuthor, author_klass)

      article_klass = Class.new do
        include Mongoid::Document
        define_singleton_method(:fields) do
          {
            '_id' => field_struct.new('_id', String),
            'created_at' => field_struct.new('created_at', Time),
            'author_id' => field_struct.new('author_id', String),
            'title' => field_struct.new('title', String),
            'price' => field_struct.new('price', BigDecimal),
            'published' => field_struct.new('published', Mongoid::Boolean),
            'crypted_password' => field_struct.new('crypted_password', String),
            'salt' => field_struct.new('salt', String)
          }
        end
        define_singleton_method(:relations) do
          { 'author' => Mongoid::MockBelongsTo.new(klass: MongoidShowAuthor, foreign_key: 'author_id') }
        end
      end
      Object.const_set(:MongoidShowArticle, article_klass)

      metric_klass = Class.new do
        include Mongoid::Document
        define_singleton_method(:fields) do
          {
            'active' => field_struct.new('active', Mongoid::Boolean),
            'password_digest' => field_struct.new('password_digest', String),
            'author_id' => field_struct.new('author_id', String),
            'count' => field_struct.new('count', Integer)
          }
        end
        define_singleton_method(:relations) { { 'author' => Mongoid::MockBelongsTo.new(klass: MongoidShowAuthor, foreign_key: 'author_id') } }
      end
      Object.const_set(:MongoidShowMetric, metric_klass)

      project = "#{@apptmp}/mg_show_app"
      capture_io { generate(:project, 'mg_show_app', "--root=#{@apptmp}", '-d=mongoid', '-e=erb') }
      capture_io { generate(:admin_app, "--root=#{project}") }
      capture_io { generate(:admin_page, 'mongoid_show_article', 'mongoid_show_metric', "--root=#{project}") }

      ctrl = File.read("#{project}/admin/controllers/mongoid_show_articles.rb")
      show = File.read("#{project}/admin/views/mongoid_show_articles/show.erb")
      index = File.read("#{project}/admin/views/mongoid_show_articles/index.erb")

      assert_includes ctrl, 'get :show, with: :id do'
      assert_includes ctrl, 'MongoidShowArticle.where(_id: params[:id]).first'
      assert_includes ctrl, 'halt 404'
      assert_includes show, 'admin_field_association_label(@mongoid_show_article.author_id, ::MongoidShowAuthor)'
      assert_includes show, 'content_tag(:dd, @mongoid_show_article.price'
      assert_includes show, 'h(admin_safe_text(@mongoid_show_article.created_at))'
      assert_includes show, '#bi-check-lg'
      refute_includes show, 'crypted_password'
      refute_includes show, '.salt'
      assert_includes index, 'url(:mongoid_show_articles, :show, admin_list_params(id: mongoid_show_article.id))'
      assert_includes index, 'admin_record_label(mongoid_show_article, :title, limit: 120)'
      assert_match(/admin-record-link.*mongoid_show_metric, :count/, File.read("#{project}/admin/views/mongoid_show_metrics/index.erb"))

      capture_io { generate(:admin_page, 'mongoid_show_article', "--root=#{project}", '-d') }
      assert_no_file_exists("#{project}/admin/views/mongoid_show_articles/show.erb")
    ensure
      Object.send(:remove_const, :MongoidShowArticle) if Object.const_defined?(:MongoidShowArticle, false)
      Object.send(:remove_const, :MongoidShowMetric) if Object.const_defined?(:MongoidShowMetric, false)
      Object.send(:remove_const, :MongoidShowAuthor) if Object.const_defined?(:MongoidShowAuthor, false)
      Object.send(:remove_const, :Mongoid) if !saved_mongoid && Object.const_defined?(:Mongoid, false)
    end
  end

  describe 'legacy 0.19.0 design untouched' do
    %w[erb haml slim].each do |renderer|
      it "does not generate show view or route on a legacy #{renderer} admin" do
        project = "#{@apptmp}/legacy_#{renderer}"
        generate_legacy_admin(project, orm: 'sequel', renderer: renderer)
        columns = [
          Padrino::Admin::Generators::Orm::Column.new(:id, :integer),
          Padrino::Admin::Generators::Orm::Column.new(:title, :string)
        ]
        fields = [{ name: :title, field_type: :text_field }]
        capture_io do
          page = Padrino::Generators::AdminPage.new(['post'], root: project)
          page.default_orm = Padrino::Admin::Generators::Orm.new('post', :sequel, columns, fields)
          page.invoke_all
        end
        assert_no_file_exists("#{project}/admin/views/posts/show.#{renderer}")
        assert_no_match_in_file(/get :show/, "#{project}/admin/controllers/posts.rb")
        assert_no_match_in_file(/admin-record-link/, "#{project}/admin/views/posts/index.#{renderer}")
      end
    end
  end
end
