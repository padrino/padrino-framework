require_relative '../helper'
require 'json'
require 'nokogiri'
require 'open3'
require 'rack/test'
require 'securerandom'

describe 'AdminOrmKeys' do
  def setup
    @apptmp = "#{Dir.tmpdir}/padrino-tests/#{SecureRandom.hex(8)}"
    FileUtils.mkdir_p(@apptmp)
  end

  def teardown
    FileUtils.rm_rf(@apptmp)
  end

  it 'uses the primary key in admin_record_label for Sequel models with a non-id key and skips keyless models' do
    require 'sequel'
    db = Sequel.mock
    db.columns = %i[code title]
    custom_class = Class.new(Sequel::Model(db[:items]))
    custom_class.set_primary_key(:code)
    custom = custom_class.load(code: 'sku-1', title: '')

    keyless_class = Class.new(Sequel::Model(db[:items]))
    keyless_class.no_primary_key
    keyless = keyless_class.load(code: 'sku-2', title: '')

    helper = Class.new { include Padrino::Admin::Helpers::ViewHelpers }.new
    assert_equal 'sku-1', helper.admin_record_label(custom, :title)
    assert_equal 'sku-1', helper.admin_record_label(custom)
    assert_equal '', helper.admin_record_label(keyless, :title)
  end

  it 'stores a custom-key Sequel account pk in the session and stays logged in' do
    require 'sequel'
    db = Sequel.mock
    db.columns = %i[code role]
    model = Class.new(Sequel::Model(db[:custom_accounts])) do
      set_primary_key :code
      class << self
        attr_accessor :records
      end
      def self.find_by_id(key)
        records[key]
      end
    end
    acc = model.load(code: 'acc-1', role: 'admin')
    model.records = { 'acc-1' => acc }
    Object.const_set(:CustomKeyAccount, model)

    @app = Sinatra.new(Padrino::Application) do
      register Padrino::Admin::AccessControl
      enable :sessions
      disable :protect_from_csrf
      set :admin_model, 'CustomKeyAccount'
      access_control.roles_for(:any) { |a| a.protect '/'; a.allow '/login' }
      access_control.roles_for(:admin) { |a| a.allow '/' }
      get('/login') { set_current_account(CustomKeyAccount.find_by_id('acc-1')); 'ok' }
      get('/me') { current_account.pk }
    end

    get '/login'
    assert_equal 200, last_response.status
    get '/me'
    assert_equal 200, last_response.status
    assert_equal 'acc-1', last_response.body
  ensure
    Object.send(:remove_const, :CustomKeyAccount) if defined?(CustomKeyAccount)
  end

  it 'runs plugin before_save hooks and drives full CRUD on a Sequel project with string primary keys' do
    skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'

    capture_io { generate(:project, 'sq_keys_app', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
    project = "#{@apptmp}/sq_keys_app"
    capture_io { generate(:admin_app, '-e=erb', "--root=#{project}") }

    script = <<~'RUBY'
      ENV['RACK_ENV'] = 'development'
      require 'json'
      require 'nokogiri'
      require 'rack/test'
      require 'sequel'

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

      DB = Sequel.sqlite
      DB.create_table(:accounts) do
        String :code, primary_key: true
        String :name
        String :surname
        String :email, unique: true
        String :crypted_password
        String :role
      end
      DB.create_table(:items) do
        String :code, primary_key: true
        String :title
      end

      File.write('config/database.rb', "Sequel::Model.raise_on_save_failure = false\nSequel::Model.db = DB\n")
      File.write('models/item.rb', "class Item < Sequel::Model\n  unrestrict_primary_key\nend\n")

      # Reopen generated Account with unrestrict_primary_key and a plugin module defining before_save.
      account_src = File.read('models/account.rb')
      account_src.sub!("class Account < Sequel::Model\n", "class Account < Sequel::Model\n  unrestrict_primary_key\n")
      File.write('models/account.rb', account_src)

      require './config/boot'
      require 'thor/group'
      require 'padrino-gen'
      Padrino::Generators.load_components!
      Padrino::Generators::AdminPage.start(['item', '-r=.'])
      load 'admin/controllers/items.rb'

      plugin_mod = Module.new do
        def before_save
          @plugin_before_save_ran = true
          super
        end
      end
      Account.include(plugin_mod)

      admin = Account.new(
        code: 'adm-1', name: 'Ada', surname: 'Lovelace',
        email: 'ada@example.com', password: 'password123',
        password_confirmation: 'password123', role: 'admin'
      )
      admin.save
      plugin_hook_ran = admin.instance_variable_get(:@plugin_before_save_ran) == true

      Item.create(code: 'sku-1', title: 'Alpha')
      Item.create(code: 'sku-3', title: 'Gamma')

      browser = Rack::Test::Session.new(Rack::MockSession.new(Padrino.application))
      csrf = lambda { |html| Nokogiri::HTML(html).at_css('input[name="authenticity_token"]')&.[]('value') }

      # 1. Login and stay logged in with string-key Account
      browser.get('/admin/sessions/new')
      browser.post('/admin/sessions/create', authenticity_token: csrf.call(browser.last_response.body), email: 'ada@example.com', password: 'password123')
      login_status = browser.last_response.status

      browser.get('/admin/')
      dashboard_status = browser.last_response.status

      browser.get('/admin/profile')
      profile_get = browser.last_response.status
      browser.put('/admin/profile', authenticity_token: csrf.call(browser.last_response.body), account: { name: 'Augusta', surname: 'Lovelace', email: 'ada@example.com' })
      profile_put = browser.last_response.status
      profile_name = Account['adm-1'].name

      # 2. List, show, edit
      browser.get('/admin/items')
      index_status = browser.last_response.status
      index_doc = Nokogiri::HTML(browser.last_response.body)
      index_has_show = !index_doc.at_css('a[href="/admin/items/show/sku-1"]').nil?

      browser.get('/admin/items/show/sku-1')
      show_status = browser.last_response.status

      browser.get('/admin/items/edit/sku-1')
      edit_status = browser.last_response.status

      # 3. Create with save_and_continue
      browser.get('/admin/items/new')
      browser.post('/admin/items/create', authenticity_token: csrf.call(browser.last_response.body), item: { code: 'sku-2', title: 'Beta' }, save_and_continue: '1')
      create_loc = browser.last_response['Location']

      # 4. Update with save_and_continue
      browser.get('/admin/items/edit/sku-2')
      browser.put('/admin/items/update/sku-2', authenticity_token: csrf.call(browser.last_response.body), item: { code: 'sku-2', title: 'Beta Updated' }, save_and_continue: '1')
      update_loc = browser.last_response['Location']
      updated_title = Item['sku-2']&.title

      # 5. Delete one
      browser.get('/admin/items')
      del_token = csrf.call(browser.last_response.body)
      browser.delete('/admin/items/destroy/sku-2', authenticity_token: del_token)
      after_delete_one = Item.select_map(:code).sort

      # 6. Delete selected (destroy_many)
      browser.get('/admin/items')
      bulk_token = csrf.call(browser.last_response.body)
      browser.delete('/admin/items/destroy_many', authenticity_token: bulk_token, item_ids: %w[sku-1 sku-3])
      after_delete_many = Item.select_map(:code).sort

      puts "RESULTS #{JSON.generate(
        plugin_hook_ran: plugin_hook_ran,
        login_status: login_status,
        dashboard_status: dashboard_status,
        profile_get: profile_get,
        profile_put: profile_put,
        profile_name: profile_name,
        index_status: index_status,
        index_has_show: index_has_show,
        show_status: show_status,
        edit_status: edit_status,
        create_loc: create_loc,
        update_loc: update_loc,
        updated_title: updated_title,
        after_delete_one: after_delete_one,
        after_delete_many: after_delete_many
      )}"
    RUBY

    env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__) }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: project)
    raw = out[/^RESULTS (.*)$/, 1]
    assert raw, "#{status}\n#{out}\n#{err}"
    res = JSON.parse(raw)

    assert res['plugin_hook_ran'], 'expected Sequel Account#before_save to call super for plugin hooks'
    assert_equal 302, res['login_status']
    assert_equal 200, res['dashboard_status']
    assert_equal 200, res['profile_get']
    assert_equal 302, res['profile_put']
    assert_equal 'Augusta', res['profile_name']
    assert_equal 200, res['index_status']
    assert res['index_has_show']
    assert_equal 200, res['show_status']
    assert_equal 200, res['edit_status']
    assert_match %r{/admin/items/edit/sku-2\z}, res['create_loc'].to_s
    assert_match %r{/admin/items/edit/sku-2\z}, res['update_loc'].to_s
    assert_equal 'Beta Updated', res['updated_title']
    assert_equal %w[sku-1 sku-3], res['after_delete_one']
    assert_empty res['after_delete_many']
  end

  it 'generates legacy Sequel templates using pk and keeps Active Record and Mongoid using id' do
    %w[erb haml slim].each do |renderer|
      project = "#{@apptmp}/legacy_sq_#{renderer}"
      capture_io { generate(:project, "legacy_sq_#{renderer}", "--root=#{@apptmp}", '-d=sequel', "-e=#{renderer}") }
      FileUtils.mkdir_p("#{project}/admin")
      File.write("#{project}/admin/app.rb", "module LegacySq#{renderer.capitalize}\n  class Admin < Padrino::Application\n    register Padrino::Admin::AccessControl\n  end\nend\n")
      Thor::LineEditor.stubs(:readline).returns(*['y'] * 60, nil)
      capture_io { generate(:admin_app, "-e=#{renderer}", "--root=#{project}") }

      index_src = File.read("#{project}/admin/views/accounts/index.#{renderer}")
      edit_src = File.read("#{project}/admin/views/accounts/edit.#{renderer}")
      ctrl_src = File.read("#{project}/admin/controllers/accounts.rb")
      layout_src = File.read("#{project}/admin/views/layouts/application.#{renderer}")

      assert_includes index_src, 'value: account.pk'
      assert_includes index_src, 'url(:accounts, :edit, id: account.pk)'
      assert_includes index_src, 'url(:accounts, :destroy, id: account.pk)'
      assert_includes edit_src, '@account.pk'
      refute_includes edit_src, '@account.id'
      assert_includes ctrl_src, '@account.pk'
      refute_includes ctrl_src, '@account.id'
      assert_includes layout_src, 'current_account.pk'
    end

    %w[activerecord mongoid].each do |orm|
      project = "#{@apptmp}/v2_#{orm}"
      capture_io { generate(:project, "v2_#{orm}", "--root=#{@apptmp}", "-d=#{orm}", '-e=erb') }
      capture_io { generate(:admin_app, "--root=#{project}") }

      index_src = File.read("#{project}/admin/views/accounts/index.erb")
      show_src = File.read("#{project}/admin/views/accounts/show.erb")
      edit_src = File.read("#{project}/admin/views/accounts/edit.erb")
      ctrl_src = File.read("#{project}/admin/controllers/accounts.rb")
      profile_src = File.read("#{project}/admin/controllers/profile.rb")

      assert_includes index_src, 'account.id'
      assert_includes show_src, '@account.id'
      assert_includes edit_src, '@account.id'
      assert_includes ctrl_src, '@account.id'
      assert_includes profile_src, 'current_account.id'
    end
  end

  it 'allows sorting by id on Mongoid accounts list and maps sort orders to _id without exposing id to search' do
    script = <<~'RUBY'
      require 'json'
      require 'padrino-admin/helpers/list_helpers'

      module Mongoid
        module Document; end
        class Criteria
          attr_reader :klass, :options, :last_order, :selector
          def initialize(klass, opts = {}, selector = {})
            @klass = klass
            @options = opts
            @selector = selector
            @last_order = nil
          end
          def order_by(hash)
            c = Criteria.new(@klass, @options.merge(sort: hash), @selector)
            c.instance_variable_set(:@last_order, hash)
            c
          end
          def reorder(hash)
            order_by(hash)
          end
          def skip(_n); self; end
          def limit(_n); self; end
          def to_a; []; end
          def count; 0; end
        end
      end

      class MoAccount
        include Mongoid::Document
        def self.fields
          { '_id' => Object.new, 'name' => Object.new, 'surname' => Object.new, 'email' => Object.new }
        end
        def self.all
          Mongoid::Criteria.new(self)
        end
      end

      host_class = Class.new do
        include Padrino::Admin::Helpers::ListHelpers
        attr_accessor :get_params
        def request
          params = @get_params
          Struct.new(:GET).new(params)
        end
      end

      host = host_class.new
      host.get_params = {}
      default_list = host.admin_list(MoAccount.all, sort: %w[id name surname email], search: %w[id name])

      host.get_params = { 'sort' => 'id' }
      asc_list = host.admin_list(MoAccount.all, sort: %w[id name surname email], search: %w[name])

      ordered_scope = host.send(:admin_list_apply_order, :mongoid, MoAccount.all, 'id', :asc, ['_id'], false)

      puts "RESULTS #{JSON.generate(
        default_sortable_id: default_list.sortable?('id'),
        default_aria_id: default_list.aria_sort('id'),
        default_sort_param: default_list.sort_param,
        default_searchable: default_list.searchable_columns,
        asc_aria_id: asc_list.aria_sort('id'),
        asc_sort_param: asc_list.sort_param,
        ordered_keys: ordered_scope.last_order
      )}"
    RUBY

    env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__) }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script)
    raw = out[/^RESULTS (.*)$/, 1]
    assert raw, "#{status}\n#{out}\n#{err}"
    res = JSON.parse(raw)

    assert res['default_sortable_id'], 'expected id to be sortable on Mongoid accounts list'
    assert_equal 'descending', res['default_aria_id']
    assert_nil res['default_sort_param']
    assert_equal ['name'], res['default_searchable']
    assert_equal 'ascending', res['asc_aria_id']
    assert_equal 'id', res['asc_sort_param']
    assert_equal({ '_id' => 'asc' }, res['ordered_keys'])
  end
end
