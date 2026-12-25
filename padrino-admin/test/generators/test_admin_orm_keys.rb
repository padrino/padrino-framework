require_relative '../helper'
require 'json'
require 'nokogiri'
require 'open3'
require 'rack/test'
require 'securerandom'
require 'sequel'

describe 'AdminOrmKeys' do
  def setup
    @apptmp = "#{Dir.tmpdir}/padrino-tests/#{SecureRandom.hex(8)}"
    FileUtils.mkdir_p(@apptmp)
  end

  def teardown
    FileUtils.rm_rf(@apptmp)
  end

  # Generates pages of the older designs for models with different keys, then uses them the way a browser does.
  def visit_pages(renderer)
    project = "#{@apptmp}/sample_project"
    capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', "-e=#{renderer}") }
    capture_io { generate_legacy_admin(project) }

    script = <<~'RUBY'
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
        end
      end

      DB = Sequel.sqlite
      DB.create_table(:accounts) do
        primary_key :id
        %i[name surname email crypted_password role].each { |name| String name }
      end
      DB.create_table(:items) { String :code, primary_key: true; String :title }
      DB.create_table(:products) { primary_key :product_id; String :title }
      DB.create_table(:countries) { String :code, primary_key: true; String :title }
      DB.create_table(:years) { Integer :year, primary_key: true; String :title }
      DB.create_table(:details) { foreign_key :product_id, :products, primary_key: true; String :title }
      DB.create_table(:tokens) { String :token, primary_key: true, default: 'new'; String :title }
      DB.create_table(:logs) { Integer :id; String :title }
      DB.create_table(:events) { Integer :id; Integer :year; String :title; primary_key %i[id year] }

      File.write('config/database.rb', "Sequel::Model.raise_on_save_failure = false\nSequel::Model.db = DB\n")
      File.write('models/item.rb', <<~MODEL)
        class Item < Sequel::Model
          def before_create
            self.code ||= title.downcase
            super
          end
        end
      MODEL
      %w[Country Year].each { |name| File.write("models/#{name.downcase}.rb", "class #{name} < Sequel::Model\n  unrestrict_primary_key\nend\n") }
      File.write('models/detail.rb', "class Detail < Sequel::Model\n  many_to_one :product\nend\n")
      %w[Product Log Event Token].each { |name| File.write("models/#{name.downcase}.rb", "class #{name} < Sequel::Model; end\n") }

      require './config/boot'
      require 'thor/group'
      require 'padrino-gen'
      Padrino::Generators.load_components!
      said = []
      generate = lambda do |name|
        output = $stdout
        $stdout = StringIO.new
        Padrino::Generators::AdminPage.start([name, '-r=.'])
        said << name if $stdout.string.include?("the key of #{name.capitalize}: Sequel doesn't let a form set it")
        $stdout = output
      end
      %w[item product log event token country year detail].each(&generate)
      # What the message says to do.
      Detail.unrestrict_primary_key
      File.write('models/detail.rb', File.read('models/detail.rb').sub("Sequel::Model\n") { |line| "#{line}  unrestrict_primary_key\n" })
      File.delete(*Dir['admin/views/details/_form.*'])
      generate.call('detail')
      %w[item product log event country year detail].each { |name| load "admin/controllers/#{name.pluralize}.rb" }

      Account.include(Module.new { def before_save; self.surname = 'from a plugin'; super; end })
      Account.create(email: 'ada@example.com', password: 'password123', password_confirmation: 'password123', role: 'admin')
      Item.create(title: 'Alpha')
      Item.create(title: 'Beta')
      DB[:products].multi_insert([{ title: 'Alpha' }, { title: 'Beta' }])
      DB[:logs].insert(id: 1, title: 'Alpha')
      DB[:events].insert(id: 1, year: 2026, title: 'Alpha')

      browser = Rack::Test::Session.new(Rack::MockSession.new(Padrino.application))
      page = lambda do |path|
        browser.get(path)
        Nokogiri::HTML(browser.last_response.body)
      end
      submit = lambda do |form, changes|
        fields = form.css('input[name]:not([disabled])').reject { |input| input['type'] == 'checkbox' }.to_h { |input| [input['name'], input['value'].to_s] }
        browser.post(form['action'], fields.merge(changes))
        browser.last_response.status
      end
      submit.call(page.call('/admin/sessions/new').at_css('form[action*=create]'), 'email' => 'ada@example.com', 'password' => 'password123')

      results = { plugin: Account.first.surname, said: said }
      { 'item' => 'alpha', 'product' => '1' }.each do |name, key|
        list = page.call("/admin/#{name}s")
        results[name] = {
          boxes: list.css('tbody input[type=checkbox]').map { |box| box['value'] }.sort,
          linked: !list.at_css("a[href*='/admin/#{name}s/edit/#{key}']").nil?,
          created: submit.call(page.call("/admin/#{name}s/new").at_css("form[action*='#{name}s/create']"), "#{name}[title]" => 'Gamma', 'save_and_continue' => '1'),
          continued: browser.last_response['Location'],
          updated: submit.call(page.call("/admin/#{name}s/edit/#{key}").at_css("form[action*='#{name}s/update']"), "#{name}[title]" => 'Changed'),
          key_field: !page.call("/admin/#{name}s/edit/#{key}").at_css("[name='#{name}[code]'], [name='#{name}[product_id]']").nil?,
          rows: DB[:"#{name}s"].map(&:values)
        }
        token = page.call("/admin/#{name}s").at_css('input[name=authenticity_token]')['value']
        browser.delete("/admin/#{name}s/destroy/#{key}", 'authenticity_token' => token)
        results[name][:left] = DB[:"#{name}s"].count
      end
      # Keys that a person types or chooses.
      results[:typed] = { 'countrie' => %w[country code nl], 'year' => %w[year year 1999], 'detail' => %w[detail product_id 3] }.map do |path, (name, key, value)|
        form = page.call("/admin/#{path}s/new").at_css('form[action*=create]')
        created = submit.call(form, "#{name}[#{key}]" => value, "#{name}[title]" => 'New') unless form.css("[name='#{name}[#{key}]']:not([disabled])").empty?
        form = page.call("/admin/#{path}s/edit/#{value}").at_css('form[action*=update]')
        field = form.at_css("[name='#{name}[#{key}]']")
        [created, field && !field['disabled'].nil?, submit.call(form, "#{name}[title]" => 'Changed'), DB[:"#{path}s"].map(&:values)]
      end
      # Too many products for a menu.
      DB[:products].multi_insert(Array.new(201) { { title: 'More' } })
      results[:long] = %w[new edit/3].map { |path| page.call("/admin/details/#{path}").at_css("[name='detail[product_id]']").then { |field| [field.name, !field['disabled'].nil?] } }
      results[:lists] = %w[logs events].map { |path| page.call("/admin/#{path}"); browser.last_response.status }
      puts "RESULTS #{JSON.generate(results)}"
    RUBY

    env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__), 'RACK_ENV' => 'development' }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: project)
    raw = out[/^RESULTS (.*)$/, 1]
    assert raw, "#{status}\n#{out}\n#{err}"
    JSON.parse(raw)
  end

  %w[erb haml slim].each do |renderer|
    it "makes working pages for Sequel models whose key isn't id (#{renderer})" do
      skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'

      results = visit_pages(renderer)
      assert_equal 'from a plugin', results['plugin']
      assert_equal %w[item detail], results['said']
      assert_equal [[302, true, 302, [%w[nl Changed]]], [302, true, 302, [[1999, 'Changed']]], [302, true, 302, [[3, 'Changed']]]], results['typed']
      { 'item' => %w[alpha beta gamma], 'product' => [1, 2, 3] }.each do |name, keys|
        result = results[name]
        assert_equal keys.first(2).map(&:to_s), result['boxes']
        assert result['linked']
        assert_equal [302, 302], result.values_at('created', 'updated')
        assert_match %r{/admin/#{name}s/edit/#{keys.last}\z}, result['continued']
        refute result['key_field']
        assert_equal keys.zip(%w[Changed Beta Gamma]), result['rows'].sort
        assert_equal 2, result['left']
      end
      assert_equal [['input', false], ['input', true]], results['long']
      assert_equal [200, 200], results['lists']
    end
  end
end
