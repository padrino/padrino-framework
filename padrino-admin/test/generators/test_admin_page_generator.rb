require_relative '../helper'
require_relative '../fixtures/sequel'
require 'json'
require 'nokogiri'
require 'open3'
require 'padrino-gen/generators/cli'

describe 'AdminPageGenerator' do
  before do
    @apptmp = "#{Dir.tmpdir}/padrino-tests/#{SecureRandom.hex}"
    `mkdir -p #{@apptmp}`
  end

  after do
    `rm -rf #{@apptmp}`
  end

  describe 'the admin page generator' do
    it 'should stop with a message in a project without an app' do
      capture_io { generate(:project, 'sample_project', '--lean', "--root=#{@apptmp}", '-d', 'sequel', '-e', 'erb') }
      out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'foo', "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/Unable to locate 'App' application/, out)
    end

    it 'should fail outside app root' do
      out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'foo', "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/not at the root/, out)
      assert_no_file_exists("#{@apptmp}/admin")
    end

    it 'should fail when the admin app does not exist' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel') }
      out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'friend', "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/Unable to locate 'Admin' application/, out)
      assert_no_dir_exists("#{@apptmp}/sample_project/admin")
    end

    %w[minirecord ohm].each do |removed_orm|
      it "should fail without writing anything when the project orm is no longer supported (#{removed_orm})" do
        capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord') }
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
        components = "#{@apptmp}/sample_project/.components"
        File.write(components, File.read(components).sub(':orm: activerecord', ":orm: #{removed_orm}"))
        out, = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'friend', "-r=#{@apptmp}/sample_project") }.status }
        assert_match(/only supports activerecord or mongoid or sequel\. Sorry!/, out)
        assert_no_dir_exists("#{@apptmp}/sample_project/admin/views/friends")
      end
    end

    it 'should fail without an existent model' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'foo', "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/Model 'Foo' could not be found/, err)
      assert_no_dir_exists("#{@apptmp}/sample_project/admin/views/foos")
      assert_no_file_exists("#{@apptmp}/sample_project/admin/controllers/foos.rb")
      assert_no_match_in_file(/project_module :foos/, "#{@apptmp}/sample_project/admin/app.rb")
    end

    it 'should fail without an existent model whose name repeats a namespace' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      Object.const_set(:RepeatedPageShop, Module.new)
      RepeatedPageShop.const_set(:Order, Module.new)
      _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'repeated_page_shop/order/order', "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/Model 'RepeatedPageShop::Order::Order' could not be found/, err)
    ensure
      Object.send(:remove_const, :RepeatedPageShop) if Object.const_defined?(:RepeatedPageShop, false)
    end

    %w[erb haml slim].each do |renderer|
      it "should destroy pages whose models were already removed (#{renderer})" do
        Object.const_set(:GoneWidget, Class.new(Sequel::Model(:friends)))
        Object.const_set(:GoneGadget, Class.new(Sequel::Model(:pages)))
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', "-e=#{renderer}") }
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
        capture_io { generate(:admin_page, 'gone_widget', 'gone_gadget', "--root=#{@apptmp}/sample_project") }
        admin = "#{@apptmp}/sample_project/admin"
        assert_file_exists("#{admin}/views/gone_widgets/index.#{renderer}")
        assert_match_in_file("role.project_module :gone_gadgets, '/gone_gadgets'", "#{admin}/app.rb")

        Object.send(:remove_const, :GoneWidget)
        Object.send(:remove_const, :GoneGadget)
        status = nil
        _, err = capture_io do
          generate(:admin_page, 'gone_widget', 'gone_gadget', "--root=#{@apptmp}/sample_project", '-d')
        rescue SystemExit => e
          status = e.status
        end
        assert_nil status, err
        %w[gone_widgets gone_gadgets].each do |page|
          assert_no_file_exists("#{admin}/controllers/#{page}.rb")
          assert_no_dir_exists("#{admin}/views/#{page}")
          assert_no_match_in_file(/project_module :#{page}/, "#{admin}/app.rb")
        end
        assert_match_in_file("role.project_module :accounts, '/accounts'", "#{admin}/app.rb")
      ensure
        Object.send(:remove_const, :GoneWidget) if Object.const_defined?(:GoneWidget, false)
        Object.send(:remove_const, :GoneGadget) if Object.const_defined?(:GoneGadget, false)
      end
    end

    it 'should fail when the model does not match the project orm' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'friend', "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/Friend.*activerecord/m, err)
    end

    it 'should stop before the first file when the columns of the model cannot be read' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=activerecord') }
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      model = Class.new do
        def self.ancestors; super + [Struct.new(:name).new('ActiveRecord::Base')]; end
        def self.columns; raise "Could not find table 'unmigrateds'"; end
      end
      Object.const_set(:Unmigrated, model)
      _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'unmigrated', "--root=#{@apptmp}/sample_project") }.status }
      assert_match(/The columns of 'Unmigrated' could not be read!\nRuntimeError: Could not find table 'unmigrateds'\n.*rake db:migrate/, err)
      assert_no_file_exists("#{@apptmp}/sample_project/admin/controllers/unmigrateds.rb")
      assert_no_dir_exists("#{@apptmp}/sample_project/admin/views/unmigrateds")

      # As a Sequel model with `require_valid_table = false`.
      model.define_singleton_method(:columns) { [] }
      _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'unmigrated', "--root=#{@apptmp}/sample_project") }.status }
      assert_match(/The columns of 'Unmigrated' could not be read!\nIt has none.\n.*rake db:migrate/, err)
      assert_no_file_exists("#{@apptmp}/sample_project/admin/controllers/unmigrateds.rb")
    ensure
      Object.send(:remove_const, :Unmigrated) if Object.const_defined?(:Unmigrated, false)
    end

    it 'should stop for a model named Session, whose page would take the place of the one for signing in' do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=activerecord', '-e=haml') }
      capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
      controller = File.read("#{@apptmp}/sample_project/admin/controllers/sessions.rb")
      [%w[session], %w[blog/session], %w[session -d]].each do |arguments|
        _, err = capture_io { assert_raises(SystemExit) { generate(:admin_page, *arguments, "--root=#{@apptmp}/sample_project") } }
        assert_match(%r{signing in at /sessions, so \S*Session can't have one there}, err)
      end
      assert_equal controller, File.read("#{@apptmp}/sample_project/admin/controllers/sessions.rb")
    end

    it 'should destroy a page even when the model does not match the project orm' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=activerecord') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      FileUtils.mkdir_p("#{@apptmp}/sample_project/admin/views/friends")
      capture_io { generate(:admin_page, 'friend', "-r=#{@apptmp}/sample_project", '-d') }
      assert_no_dir_exists("#{@apptmp}/sample_project/admin/views/friends")
    end

    it 'should report a model that fails to load with the project instead of a missing one' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      File.write("#{@apptmp}/sample_project/models/broken_widget.rb", "class BrokenWidget < Sequel::Modle; end\n")
      File.write("#{@apptmp}/sample_project/config/boot.rb", "require_relative '../models/broken_widget'\n")
      capture_io { Padrino::Generators::Cli.new([], root: "#{@apptmp}/sample_project").load_boot }
      _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'broken_widget', "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/Model 'BrokenWidget' could not be loaded because the project failed to load!\nNameError: uninitialized constant Sequel::Modle/, err)
      refute_match(/could not be found/, err)
      assert_no_dir_exists("#{@apptmp}/sample_project/admin/views/broken_widgets")
    ensure
      Padrino::Generators.boot_error = nil
    end

    it 'should report the error of a model that fails to load when looked up' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      File.write("#{@apptmp}/broken_page_sample.rb", "module BrokenPageSample; class Gadget; MissingConcern; end; end\n")
      Object.autoload(:BrokenPageSample, "#{@apptmp}/broken_page_sample.rb")
      _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'broken_page_sample/gadget', "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/Model 'BrokenPageSample::Gadget' could not be loaded!\nNameError: uninitialized constant BrokenPageSample::Gadget::MissingConcern/, err)
    ensure
      Object.send(:remove_const, :BrokenPageSample) if Object.const_defined?(:BrokenPageSample, false)
    end

    it 'should fail when the project has no orm and the model is not activerecord' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      components = "#{@apptmp}/sample_project/.components"
      File.write(components, File.read(components).sub(/^:orm:.*\n/, ''))
      _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { generate(:admin_page, 'friend', "-r=#{@apptmp}/sample_project") }.status }
      assert_match(/not based on/, err)
    end

    it 'should correctly generate a new page' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel', '-e=haml') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      capture_io { generate(:admin_page, 'friend', "--root=#{@apptmp}/sample_project") }
      assert_file_exists "#{@apptmp}/sample_project/admin/controllers/friends.rb"
      assert_match_in_file 'SampleProject::Admin.controllers :friends do', "#{@apptmp}/sample_project/admin/controllers/friends.rb"
      assert_match_in_file "role.project_module :friends, '/friends'", "#{@apptmp}/sample_project/admin/app.rb"
      assert_no_match_in_file(/bypass/, "#{@apptmp}/sample_project/admin/controllers/sessions.rb")
    end

    # users can override certain templates from a generators/templates folder in the destination_root
    it 'should use custom generator templates from the project root, if they exist' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel', '-e=haml') }
      custom_template_path = "#{@apptmp}/sample_project/generators/templates/haml/page/"
      `mkdir -p #{custom_template_path} && echo "%h1= 'Hello, custom generator' " > #{custom_template_path}index.haml.tt`
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      capture_io { generate(:admin_page, 'friend', "--root=#{@apptmp}/sample_project") }
      assert_match_in_file(/Hello, custom generator/, "#{@apptmp}/sample_project/admin/views/friends/index.haml")
    end

    it "should keep the check on deleting your own account with a project's own controller template" do
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      template = "#{@apptmp}/sample_project/generators/templates/page/controller.rb.tt"
      FileUtils.mkdir_p(File.dirname(template))
      # As the page template was up to Padrino 0.19.
      File.write(template, <<~'ERB')
        delete :destroy do
          if <%= @orm.destroy %>
          end
        end
        delete :destroy_many do
          <% if @orm.name_singular == @admin_model %>
          if <%= @orm.name_plural %>.include? current_account
          <% end %>
        end
      ERB
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      controller = File.read("#{@apptmp}/sample_project/admin/controllers/accounts.rb")
      assert_includes controller, 'if account != current_account && account.destroy'
      assert_includes controller, 'if accounts.include? current_account'
    end

    it 'should look up and delete the selected records of a Mongoid model by criteria' do
      orm = Padrino::Admin::Generators::Orm.new('blog/note', :mongoid, [])
      assert_equal 'Blog::Note.in(_id: ids)', orm.find_by_ids('ids')
      assert_equal 'notes.any? && notes.map(&:destroy).all?', orm.multiple_destroy('notes')
    end

    describe 'renderers' do
      it 'should correctly generate a new page with haml' do
        capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel', '-e=haml') }
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
        capture_io { generate(:admin_page, 'friend', "--root=#{@apptmp}/sample_project") }
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/_form.haml"
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/edit.haml"
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/index.haml"
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/new.haml"
        %w[name age email].each do |field|
          assert_match_in_file "label :#{field}", "#{@apptmp}/sample_project/admin/views/friends/_form.haml"
          assert_match_in_file "text_field :#{field}", "#{@apptmp}/sample_project/admin/views/friends/_form.haml"
        end
        assert_no_match_in_file(/bypass/, "#{@apptmp}/sample_project/admin/views/sessions/new.haml")
      end

      it 'should correctly generate a new page with erb' do
        capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
        capture_io { generate(:admin_page, 'friend', "--root=#{@apptmp}/sample_project") }
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/_form.erb"
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/edit.erb"
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/index.erb"
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/new.erb"
        %w[name age email].each do |field|
          assert_match_in_file "label :#{field}", "#{@apptmp}/sample_project/admin/views/friends/_form.erb"
          assert_match_in_file "text_field :#{field}", "#{@apptmp}/sample_project/admin/views/friends/_form.erb"
        end
        assert_no_match_in_file(/bypass/, "#{@apptmp}/sample_project/admin/views/sessions/new.erb")
      end

      it 'should correctly generate a new page with slim' do
        capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel', '-e=slim') }
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
        capture_io { generate(:admin_page, 'friend', "--root=#{@apptmp}/sample_project") }
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/_form.slim"
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/edit.slim"
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/index.slim"
        assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/new.slim"
        %w[name age email].each do |field|
          assert_match_in_file "label :#{field}", "#{@apptmp}/sample_project/admin/views/friends/_form.slim"
          assert_match_in_file "text_field :#{field}", "#{@apptmp}/sample_project/admin/views/friends/_form.slim"
        end
        assert_no_match_in_file(/bypass/, "#{@apptmp}/sample_project/admin/views/sessions/new.slim")
      end
    end

    it 'should tell decimal column types apart from the others' do
      orm = Padrino::Admin::Generators::Orm.new('price', :sequel, [])
      mongoid_decimal = Class.new { def self.to_s; 'Mongoid::BigDecimal'; end }
      [:decimal, BigDecimal, mongoid_decimal].each { |type| assert orm.decimal?(type), "#{type} holds decimals" }
      [nil, :string, :integer, :float, :boolean, String, Float].each { |type| refute orm.decimal?(type), "#{type.inspect} doesn't hold decimals" }
    end

    %w[erb haml slim].each do |renderer|
      # Mongoid reports a decimal field's type as the class BigDecimal, not as :decimal.
      [false, true].each do |mongoid_types|
        it "should show decimal columns in the list in plain decimal notation (#{renderer}#{', Mongoid types' if mongoid_types})" do
          Sequel::Model.db.create_table!(:prices) do
            primary_key :id
            BigDecimal :amount, size: [12, 4]
            Integer :quantity
          end
          Object.const_set(:Price, Class.new(Sequel::Model(:prices)))
          # Built in memory, so every adapter gives the list the same values.
          rows = [
            Price.load(id: 1, amount: BigDecimal('9.99'), quantity: 3),
            Price.load(id: 2, amount: BigDecimal('10'), quantity: nil),
            Price.load(id: 3, amount: BigDecimal('-0.0001'), quantity: nil),
            Price.load(id: 4, amount: nil, quantity: nil)
          ]
          capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', "-e=#{renderer}") }
          capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
          # A decimal column can hold other values: Active Record reads a decimal with scale 0 as an Integer.
          types = { quantity: :decimal }
          types[:amount] = BigDecimal if mongoid_types
          columns = Price.db_schema.map { |name, info| Padrino::Admin::Generators::Orm::Column.new(name, types.fetch(name, info[:type])) }
          Padrino::Admin::Generators::Orm.any_instance.stubs(:columns).returns(columns)
          capture_io { generate(:admin_page, 'price', "--root=#{@apptmp}/sample_project") }
          views = "#{@apptmp}/sample_project/admin/views"
          mock_app do
            set :views, views
            helpers Padrino::Admin::Helpers::ViewHelpers
            controllers :prices do
              get(:index) do
                @prices = rows
                render 'prices/index', layout: false
              end
              get(:new) {}
              get(:edit, with: :id) {}
              delete(:destroy, with: :id) {}
              delete(:destroy_many) {}
            end
          end
          get '/prices'
          assert_equal 200, last_response.status
          page = Nokogiri::HTML(last_response.body)
          headers = page.css('#list thead th').map { |th| th.text.strip }
          cells = ->(name) { page.css('#list tbody tr').map { |row| row.css('td')[headers.index(name)] } }
          texts = ->(name) { cells.call(name).map { |cell| cell.text.strip } }
          assert_equal ['9.99', '10', '-0.0001', ''], texts.call('Amount')
          assert_equal ['3', '', '', ''], texts.call('Quantity')
          assert_equal [%w[list-column]], (cells.call('Amount') + cells.call('Quantity')).map { |cell| cell['class'].split }.uniq
        ensure
          Object.send(:remove_const, :Price) if Object.const_defined?(:Price, false)
          Sequel::Model.db.drop_table?(:prices)
        end
      end

      it "should render the list menu with the same classes as the stylesheet and script expect (#{renderer})" do
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', "-e=#{renderer}") }
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
        capture_io { generate(:admin_page, 'friend', "--root=#{@apptmp}/sample_project") }
        views = "#{@apptmp}/sample_project/admin/views"
        mock_app do
          set :views, views
          helpers Padrino::Admin::Helpers::ViewHelpers
          controllers :friends do
            get(:index) { @friends = []; render 'friends/index', layout: false }
            get(:new) {}
            delete(:destroy_many) {}
          end
        end
        get '/friends'
        assert_equal 200, last_response.status
        page = Nokogiri::HTML(last_response.body)
        classes = ->(node) { node['class'].split }
        assert_equal %w[list-menu-toggle dropdown-toggle], classes.call(page.at_css('[data-toggle=dropdown]'))
        assert_equal 'menu', page.at_css('ul.dropdown-menu')['role']
        assert_equal %w[list-menu-wrapper], classes.call(page.at_css('#select-all').parent)
        %w[#deselect-all #delete-selected].each do |link|
          assert_equal %w[list-menu-wrapper list-menu-wrapper-disabled], classes.call(page.at_css(link).parent)
        end
      end

      # Mongoid reports a boolean field's type as the class Mongoid::Boolean, not as :boolean.
      [nil, 'Mongoid::Boolean'].each do |type_name|
        it "should show boolean columns in the list as icons the stylesheet draws (#{renderer}#{", #{type_name}" if type_name})" do
          Sequel::Model.db.create_table!(:switches) do
            primary_key :id
            String :name
            TrueClass :enabled
          end
          # JRuby's jdbc-sqlite stores booleans as integers and loads 0 as 0, which is truthy.
          Object.const_set(:Switch, Class.new(Sequel::Model(:switches)) { plugin :typecast_on_load, :enabled })
          Switch.create(name: 'on', enabled: true)
          Switch.create(name: 'off', enabled: false)
          Switch.create(name: 'unset', enabled: nil)
          capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', "-e=#{renderer}") }
          capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
          if type_name
            boolean = Class.new
            boolean.define_singleton_method(:to_s) { type_name }
            columns = Switch.db_schema.map { |name, info| Padrino::Admin::Generators::Orm::Column.new(name, name == :enabled ? boolean : info[:type]) }
            Padrino::Admin::Generators::Orm.any_instance.stubs(:columns).returns(columns)
          end
          capture_io { generate(:admin_page, 'switch', "--root=#{@apptmp}/sample_project") }
          views = "#{@apptmp}/sample_project/admin/views"
          mock_app do
            set :views, views
            helpers Padrino::Admin::Helpers::ViewHelpers
            controllers :switches do
              get(:index) do
                @switches = Switch.order(:id).all
                render 'switches/index', layout: false
              end
              get(:new) {}
              get(:edit, with: :id) {}
              delete(:destroy, with: :id) {}
              delete(:destroy_many) {}
            end
          end
          get '/switches'
          assert_equal 200, last_response.status
          page = Nokogiri::HTML(last_response.body)
          column = page.css('#list thead th').map { |th| th.text.strip }.index('Enabled')
          on, off, unset = page.css('#list tbody tr').map { |row| row.css('td')[column] }
          icons = ->(cell) { cell.css('i.fa').flat_map { |icon| icon['class'].split - ['fa'] } }
          refute_empty icons.call(on)
          refute_empty icons.call(off)
          refute_equal icons.call(on), icons.call(off)
          assert_equal 'true', on.at_css('.sr-only')&.text
          assert_equal 'false', off.at_css('.sr-only')&.text
          assert_empty unset.children.to_s.strip
          stylesheet = File.read("#{@apptmp}/sample_project/public/admin/stylesheets/application.css")
          undrawn = (icons.call(on) + icons.call(off)).reject { |icon| stylesheet.include?(".#{icon}:before") }
          assert_empty undrawn, 'the stylesheet draws no glyph for these icons'
        ensure
          Object.send(:remove_const, :Switch) if Object.const_defined?(:Switch, false)
          Sequel::Model.db.drop_table?(:switches)
        end
      end

      it "should generate a form with an input for each column type, no placeholder help, and Save back to the list (#{renderer})" do
        skip 'the sqlite3 gem is only bundled on MRI' if RUBY_ENGINE == 'jruby'
        # Without the fixture's Account, the admin generator adds the account model and its migration.
        account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', "-e=#{renderer}") }
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
        project = "#{@apptmp}/sample_project"
        File.write("#{project}/db/migrate/002_create_gadgets.rb", <<~'RUBY')
          Sequel.migration do
            up do
              create_table :gadgets do
                primary_key :id
                String :name
                Text :notes
                Integer :quantity
                Decimal :price
                Float :weight
                Date :released_on
                DateTime :published_at
                Time :opens_at, only_time: true
                TrueClass :active
              end
            end
          end
        RUBY
        File.write("#{project}/models/gadget.rb", "class Gadget < Sequel::Model; end\n")
        db = Sequel.sqlite("#{project}/db/sample_project_test.db")
        Sequel.extension :migration
        Sequel::Migrator.run(db, "#{project}/db/migrate")
        Object.const_set(:Gadget, Class.new(Sequel::Model(db[:gadgets])))
        capture_io { generate(:admin_page, 'gadget', "--root=#{project}") }
        script = <<~'RUBY'
          ENV['RACK_ENV'] = 'test'
          %w[json sequel haml slim nokogiri rack/test].each { |lib| require lib }
          require File.expand_path('config/boot')
          account_id = Account.dataset.insert(email: 'admin@example.com', role: 'admin', crypted_password: 'unused')
          browser = Rack::Test::Session.new(Padrino.application)
          browser.env('rack.session', SampleProject::Admin.session_id => account_id)
          page = lambda do |path|
            browser.get(path)
            raise "#{path} answered #{browser.last_response.status}" unless browser.last_response.status == 200
            Nokogiri::HTML(browser.last_response.body)
          end
          inputs = lambda do |html|
            html.css('form .controls input:not([type=hidden]), form .controls textarea').to_h do |input|
              [input['name'][/\[(.*)\]/, 1], [input.name == 'textarea' ? 'textarea' : input['type'], input['step'], input['value']]]
            end
          end
          location = ->(response) { URI(response['Location']).path }
          attributes = { name: 'Widget', quantity: '7', price: '9.99', weight: '1.25', released_on: '2026-11-11',
                         published_at: '2026-11-11T10:30', opens_at: '09:15', active: '1' }
          new_page = page.call('/admin/gadgets/new')
          results = { 'new' => inputs.call(new_page), 'help' => new_page.css('.help-inline').map { |help| help.text.strip } }
          browser.post('/admin/gadgets/create', gadget: attributes)
          results['create'] = location.call(browser.last_response)
          browser.post('/admin/gadgets/create', gadget: attributes, save_and_continue: 'Save and continue')
          results['create and continue'] = location.call(browser.last_response)
          browser.put('/admin/gadgets/update/1', gadget: { quantity: '8' })
          results['update'] = location.call(browser.last_response)
          browser.put('/admin/gadgets/update/1', gadget: { quantity: '9' }, save_and_continue: 'Save and continue')
          results['update and continue'] = location.call(browser.last_response)
          results['edit'] = inputs.call(page.call('/admin/gadgets/edit/1'))
          puts "RESULTS #{JSON.generate(results)}"
        RUBY
        env = { 'BUNDLE_GEMFILE' => File.expand_path('../../../Gemfile', __dir__) }
        out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: project)
        results = out[/^RESULTS (.*)$/, 1]
        assert results, "#{status}\n#{out}\n#{err}"
        results = JSON.parse(results)
        types = results['new'].transform_values { |(type, step)| [type, step] }
        assert_equal({ 'name' => ['text', nil], 'notes' => ['textarea', nil], 'quantity' => ['number', nil],
                       'price' => %w[number any], 'weight' => %w[number any], 'released_on' => ['date', nil],
                       'published_at' => ['datetime-local', nil], 'opens_at' => ['time', nil], 'active' => ['checkbox', nil] }, types)
        assert_equal [''] * 9, results['help']
        assert_equal '/admin/gadgets', results['create']
        assert_equal '/admin/gadgets/edit/2', results['create and continue']
        assert_equal '/admin/gadgets', results['update']
        assert_equal '/admin/gadgets/edit/1', results['update and continue']
        values = results['edit'].transform_values(&:last)
        assert_equal '9', values['quantity']
        assert_equal 9.99, Float(values['price'])
        assert_equal '2026-11-11', values['released_on']
        assert_equal '2026-11-11T10:30:00', values['published_at']
        assert_equal '09:15:00.000', values['opens_at']
      ensure
        Object.send(:remove_const, :Gadget) if Object.const_defined?(:Gadget, false)
        Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
        Object.const_set(:Account, account) if account
        db&.disconnect
      end
    end

    describe 'the form field of a column' do
      def form_fields(orm, types)
        columns = types.each_with_index.map { |type, index| Padrino::Admin::Generators::Orm::Column.new(:"column#{index}", type) }
        Padrino::Admin::Generators::Orm.new('friend', orm, columns).column_fields.map { |column| [column[:field_type], column[:step]].compact }
      end

      def named_class(name)
        Class.new.tap { |klass| klass.define_singleton_method(:to_s) { name } }
      end

      it 'should have a form that Ruby reads for a column with an apostrophe in its name' do
        capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
        capture_io { generate(:admin_app, "--root=#{@apptmp}/sample_project") }
        columns = [Padrino::Admin::Generators::Orm::Column.new(:"it's", :datetime)]
        page = Padrino::Generators::AdminPage.new(['friend'], root: "#{@apptmp}/sample_project")
        page.default_orm = Padrino::Admin::Generators::PageModel.new('friend', :sequel, columns, [{ name: :"it's", field_type: :datetime_local_field }])
        capture_io { page.invoke_all }
        form = File.read("#{@apptmp}/sample_project/admin/views/friends/_form.erb")
        assert_includes form, %('aria-describedby' => "friend_it's_hint")
        form.scan(/<%=? (.*?) %>/).flatten.grep(/it's/).each { |code| RubyVM::InstructionSequence.compile(code) } if RUBY_ENGINE == 'ruby'
      end

      it 'should match the Active Record column type' do
        types = %i[string text integer float decimal date datetime timestamptz time boolean binary]
        expected = [[:text_field], [:text_area], [:number_field], [:number_field, 'any'], [:number_field, 'any'], [:date_field],
                    [:datetime_local_field], [:datetime_local_field], [:time_field], [:check_box], [:text_field]]
        assert_equal expected, form_fields(:activerecord, types)
      end

      it 'should match the Mongoid field type, keeping a text field for times, which carry an offset' do
        types = [String, Integer, Float, BigDecimal, named_class('BSON::Decimal128'), Date, DateTime, Time, named_class('ActiveSupport::TimeWithZone'),
                 named_class('Mongoid::Boolean'), Object]
        expected = [[:text_field], [:number_field], *([[:number_field, 'any']] * 3), [:date_field],
                    [:text_field], [:text_field], [:text_field], [:check_box], [:text_field]]
        assert_equal expected, form_fields(:mongoid, types)
      end

      it 'should match the Sequel column type when the model is not loaded' do
        columns = %i[integer string].map { |type| Padrino::Admin::Generators::Orm::Column.new(type, type) }
        fields = Padrino::Admin::Generators::Orm.new('not_loaded_model', :sequel, columns).column_fields.map { |column| column[:field_type] }
        assert_equal %i[number_field text_field], fields
      end

      it "should fill a Sequel enum column's field with the stored value, since its reader returns a name" do
        Object.const_set(:EnumGadget, Class.new(Sequel::Model(:friends)) do
          plugin :enum
          enum :age, { young: 1, old: 2 }
          enum :name, { short: 1 }, override_accessors: false
        end)
        Object.const_set(:EnumGadgetPart, Class.new(EnumGadget))
        columns = %i[age name email].map { |name| Padrino::Admin::Generators::Orm::Column.new(name, :integer) }
        %w[enum_gadget enum_gadget_part].each do |model|
          cols = Padrino::Admin::Generators::Orm.new(model, :sequel, columns).column_fields
          assert_equal %i[number_field number_field number_field], cols.map { |column| column[:field_type] }, model
          assert_equal ['value: f.object[:age].to_s', nil, nil], cols.map { |column| column[:value] }, model
        end
      ensure
        Object.send(:remove_const, :EnumGadgetPart) if Object.const_defined?(:EnumGadgetPart, false)
        Object.send(:remove_const, :EnumGadget) if Object.const_defined?(:EnumGadget, false)
      end
    end

    it 'should not carry a flash over to the next page when a record is not found' do
      saved = Object.send(:remove_const, :SampleProject) if Object.const_defined?(:SampleProject, false)
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      capture_io { generate(:admin_page, 'friend', "--root=#{@apptmp}/sample_project") }
      mock_app do
        enable :sessions
        helpers Padrino::Admin::Helpers::ViewHelpers
        get(:flash) { flash.keys.join(',') }
      end
      Object.const_set(:SampleProject, Module.new).const_set(:Admin, @app)
      load "#{@apptmp}/sample_project/admin/controllers/friends.rb"
      get '/friends/edit/999'
      assert_equal 404, last_response.status
      put '/friends/update/999'
      assert_equal 404, last_response.status
      delete '/friends/destroy/999'
      assert_equal 404, last_response.status
      get '/flash'
      assert_equal '', last_response.body
    ensure
      Object.send(:remove_const, :SampleProject) if Object.const_defined?(:SampleProject, false)
      Object.const_set(:SampleProject, saved) if saved
    end

    it 'should keep a text field for an Active Record enum, whose value survives an edit and save' do
      skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=activerecord', '-e=erb') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      # Active Record is loaded in a separate process so that it stays out of the other tests.
      script = <<~'RUBY'
        require 'json'
        require 'nokogiri'
        require 'active_record'
        require 'thor/group'
        require 'padrino-admin'
        require 'padrino-gen'
        Padrino::Generators.load_components!
        ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
        ActiveRecord::Schema.verbose = false
        ActiveRecord::Schema.define do
          create_table(:posts) { |t| t.string :title; t.integer :status; t.integer :views }
        end
        class Post < ActiveRecord::Base
          enum :status, { draft: 0, published: 1 }
        end
        Padrino::Generators::AdminPage.start(%w[post -r=.])
        module SampleProject
          Admin = Sinatra.new(Padrino::Application) do
            register Padrino::Helpers
            enable :sessions
            helpers Padrino::Admin::Helpers::ViewHelpers
            set :views, File.expand_path('admin/views')
          end
        end
        # The admin layout needs the whole admin app (accounts, sessions, project modules).
        File.write('admin/views/layouts/application.erb', '<%= yield %>')
        load 'admin/controllers/posts.rb'
        browser = Rack::MockRequest.new(SampleProject::Admin)
        id = Post.create!(title: 'kept', status: :published, views: 3).id
        form = Nokogiri::HTML(browser.get("/posts/edit/#{id}").body)
        fields = form.css('form input[name^="post["]').to_h { |input| [input['name'][/\[(.*)\]/, 1], [input['type'], input['value']]] }
        # Submit the form unchanged, as a browser would.
        response = browser.request('PUT', "/posts/update/#{id}", params: { 'post' => fields.transform_values(&:last) }, lint: true)
        post = Post.find(id)
        puts "RESULTS #{JSON.generate(fields: fields, status: response.status, saved: [post.title, post.status, post.views])}"
      RUBY
      env = { 'RACK_ENV' => 'test', 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: "#{@apptmp}/sample_project")
      results = out[/^RESULTS (.*)$/, 1]
      assert results, "#{status}\n#{out}\n#{err}"
      results = JSON.parse(results)
      assert_equal({ 'title' => %w[text kept], 'status' => %w[text published], 'views' => %w[number 3] }, results['fields'])
      assert_equal 303, results['status']
      assert_equal ['kept', 'published', 3], results['saved']
    end

    %w[erb haml slim].each do |engine|
      it "should keep Sequel enum values across an unchanged edit and save in #{engine} admin forms" do
        skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'
        project = "sequel_enum_#{engine}"
        capture_io { generate(:project, project, "--root=#{@apptmp}", '-d=sequel', "-e=#{engine}") }
        capture_io { generate_legacy_admin("#{@apptmp}/#{project}", "-e=#{engine}") }
        script = <<~'RUBY'
          require 'json'
          require 'nokogiri'
          require 'sequel'
          require 'thor/group'
          require 'padrino-admin'
          require 'padrino-gen'
          engine = ARGV[0]
          require engine unless engine == 'erb'
          Padrino::Generators.load_components!
          Sequel::Model.db = Sequel.sqlite
          Sequel::Model.db.create_table(:accounts) { primary_key :id }
          Sequel::Model.db.create_table(:articles) do
            primary_key :id
            String :title
            Integer :status
            Integer :priority
            String :kind
            TrueClass :featured
            Integer :keys
          end
          class Article < Sequel::Model
            plugin :enum
            enum :status, { draft: 0, published: 1, archived: 2 }
            enum :priority, { low: 10, high: 20 }
            enum :kind, { blog: 'b', news: 'n' }
            enum :featured, { yes: true, no: false }
            enum :keys, { flat: 1, raised: 2 } # also a method of every record
          end
          Padrino::Generators::AdminPage.start(%w[article -r=.])
          app_mod = Object.const_set(ARGV[1], Module.new)
          admin_app = Sinatra.new(Padrino::Application) do
            register Padrino::Helpers
            enable :sessions
            helpers Padrino::Admin::Helpers::ViewHelpers
            set :views, File.expand_path('admin/views')
          end
          app_mod.const_set(:Admin, admin_app)
          layout_body = engine == 'erb' ? '<%= yield %>' : '= yield'
          File.write("admin/views/layouts/application.#{engine}", "#{layout_body}\n")
          load 'admin/controllers/articles.rb'
          browser = Rack::MockRequest.new(admin_app)

          art = Article.create(title: 'kept', status: 1, priority: 20, kind: 'n', featured: false, keys: 2)
          form = Nokogiri::HTML(browser.get("/articles/edit/#{art.id}").body)
          fields = form.css('form input[name^="article["]').to_h { |input| [input['name'][/\[(.*)\]/, 1], [input['type'], input['value']]] }
          response = browser.request('PUT', "/articles/update/#{art.id}", params: { 'article' => fields.transform_values(&:last) }, lint: true)
          art.refresh

          nil_art = Article.create(title: 'unset', status: nil, priority: 10, kind: 'b')
          nil_form = Nokogiri::HTML(browser.get("/articles/edit/#{nil_art.id}").body)
          nil_fields = nil_form.css('form input[name^="article["]').to_h { |input| [input['name'][/\[(.*)\]/, 1], input['value'].to_s] }
          nil_resp = browser.request('PUT', "/articles/update/#{nil_art.id}", params: { 'article' => nil_fields }, lint: true)
          nil_art.refresh

          puts "RESULTS #{JSON.generate(
            fields: fields,
            status: response.status,
            raw: [art[:status], art[:priority], art[:kind], art[:featured], art[:keys]],
            read: [art.status.to_s, art.priority.to_s, art.kind.to_s],
            nil_case: [nil_resp.status, nil_art[:status], nil_art.status, nil_art[:featured]]
          )}"
        RUBY
        env = { 'RACK_ENV' => 'test', 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__) }
        mod_name = "SequelEnum#{engine.capitalize}"
        out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, engine, mod_name, chdir: "#{@apptmp}/#{project}")
        results = out[/^RESULTS (.*)$/, 1]
        assert results, "#{status}\n#{out}\n#{err}"
        results = JSON.parse(results)
        assert_equal({ 'title' => %w[text kept], 'status' => %w[number 1], 'priority' => %w[number 20], 'kind' => %w[text n], 'featured' => %w[text false], 'keys' => %w[number 2] }, results['fields'])
        assert_equal 303, results['status']
        assert_equal [1, 20, 'n', false, 2], results['raw']
        assert_equal %w[published high news], results['read']
        assert_equal [303, nil, nil, nil], results['nil_case']
      end
    end

    it 'should answer a missing record with 404, and still find and delete existing ones with activerecord' do
      skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=activerecord', '-e=erb') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      # Active Record is loaded in a separate process so that it stays out of the other tests.
      # Entry has a primary key other than id.
      script = <<~'RUBY'
        require 'json'
        require 'active_record'
        require 'thor/group'
        require 'padrino-admin'
        require 'padrino-gen'
        Padrino::Generators.load_components!
        ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
        ActiveRecord::Schema.verbose = false
        ActiveRecord::Schema.define do
          create_table(:posts) { |t| t.string :title }
          create_table(:entries, id: false) { |t| t.primary_key :code; t.string :title }
          create_table(:notes) { |t| t.string :title }
          create_table(:accounts) do |t|
            t.string :name
            t.string :surname
            t.string :email
            t.string :crypted_password
            t.string :role
          end
        end
        class Record < ActiveRecord::Base
          self.abstract_class = true
          before_destroy { throw :abort if title == 'locked' }
        end
        class Post < Record; end
        class Entry < Record
          self.primary_key = 'code'
        end
        module Blog
          class Note < Record; end
        end
        require File.expand_path('models/account')
        File.delete('admin/controllers/accounts.rb')
        FileUtils.rm_rf('admin/views/accounts')
        Padrino::Generators::AdminPage.start(%w[post entry blog/note account -r=.])
        module SampleProject
          Admin = Sinatra.new(Padrino::Application) do
            register Padrino::Helpers
            enable :sessions
            helpers Padrino::Admin::Helpers::ViewHelpers
            set :views, File.expand_path('admin/views')
            helpers { def current_account; Account.find_by(email: 'me@example.com'); end }
            after { headers 'x-flash' => flash.next.keys.join }
          end
        end
        # The admin layout needs the whole admin app (accounts, sessions, project modules).
        File.write('admin/views/layouts/application.erb', '<%= yield %>')
        load 'admin/controllers/posts.rb'
        load 'admin/controllers/entries.rb'
        load 'admin/controllers/notes.rb'
        load 'admin/controllers/accounts.rb'
        browser = Rack::MockRequest.new(SampleProject::Admin)
        status = lambda do |verb, path, params = {}|
          browser.request(verb, path, params: params, lint: true).status
        rescue StandardError => e
          "#{e.class.name}: #{e.message}"
        end
        results = {}
        { 'posts' => [Post, 'post'], 'entries' => [Entry, 'entry'], 'notes' => [Blog::Note, 'blog_note'] }.each do |plural, (model, param)|
          id = model.create!(title: 'kept').id
          results[plural] = [
            status.call('GET', "/#{plural}/edit/#{id}"),
            status.call('PUT', "/#{plural}/update/#{id}", param => { title: 'changed' }),
            model.find(id).title,
            status.call('GET', "/#{plural}/edit/999"),
            status.call('PUT', "/#{plural}/update/999"),
            status.call('DELETE', "/#{plural}/destroy/999"),
            status.call('DELETE', "/#{plural}/destroy/#{id}"),
            model.exists?(id)
          ]
          ids = %w[first second third fourth fifth locked].to_h { |title| [title, model.create!(title: title).id] }
          key = "#{param.delete_prefix('blog_')}_ids"
          [%w[first], %w[second third], %w[locked], %w[fourth locked]].each do |titles|
            response = browser.request('DELETE', "/#{plural}/destroy_many", params: { key => ids.values_at(*titles).join(',') }, lint: true)
            results[plural] << [response.status, response['x-flash'], model.pluck(:title)]
          end
          ['', ' , ', '999', "#{ids['fifth']},999"].each do |raw_ids|
            response = browser.request('DELETE', "/#{plural}/destroy_many", params: { key => raw_ids }, lint: true)
            results[plural] << [response.status, response['x-flash'], model.pluck(:title)]
          end
        end
        me = Account.create!(email: 'me@example.com', role: 'admin', crypted_password: 'x')
        other = Account.create!(email: 'other@example.com', role: 'admin', crypted_password: 'x')
        results['accounts'] = []
        [
          ['DELETE', "/accounts/destroy/#{me.id}", {}],
          ['DELETE', '/accounts/destroy_many', { 'account_ids' => "#{other.id},#{me.id}" }],
          ['DELETE', '/accounts/destroy_many', { 'account_ids' => '999' }],
          ['DELETE', '/accounts/destroy_many', { 'account_ids' => "#{other.id},999" }]
        ].each do |verb, path, params|
          response = browser.request(verb, path, params: params, lint: true)
          results['accounts'] << [response.status, response['x-flash'], Account.order(:id).pluck(:email)]
        end
        puts "RESULTS #{JSON.generate(results)}"
      RUBY
      env = { 'RACK_ENV' => 'test', 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: "#{@apptmp}/sample_project")
      results = out[/^RESULTS (.*)$/, 1]
      assert results, "#{status}\n#{out}\n#{err}"
      expected = [
        200, 303, 'changed', 404, 404, 404, 303, false,
        [303, 'success', %w[second third fourth fifth locked]],
        [303, 'success', %w[fourth fifth locked]],
        [303, 'error', %w[fourth fifth locked]],
        [303, 'error', %w[fifth locked]],
        [303, 'error', %w[fifth locked]],
        [303, 'error', %w[fifth locked]],
        [303, 'error', %w[fifth locked]],
        [303, 'success', %w[locked]]
      ]
      expected_accounts = [
        [303, 'error', %w[me@example.com other@example.com]],
        [303, 'error', %w[me@example.com other@example.com]],
        [303, 'error', %w[me@example.com other@example.com]],
        [303, 'success', %w[me@example.com]]
      ]
      assert_equal({ 'posts' => expected, 'entries' => expected, 'notes' => expected, 'accounts' => expected_accounts }, JSON.parse(results))
    end

    it 'should guard the model the admin signs in with when admin_page is run by hand' do
      skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'
      saved_user = Object.send(:remove_const, :User) if Object.const_defined?(:User, false)
      saved_account = Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project", '-m=User') }
      db = Sequel.sqlite
      db.create_table(:users) { primary_key :id; String :email; String :role }
      db.create_table(:accounts) { primary_key :id; String :email }
      Object.const_set(:User, Class.new(Sequel::Model(db[:users])))
      Object.const_set(:Account, Class.new(Sequel::Model(db[:accounts])))
      File.delete("#{@apptmp}/sample_project/admin/controllers/users.rb")
      FileUtils.rm_rf("#{@apptmp}/sample_project/admin/views/users")
      capture_io { generate(:admin_page, 'user', 'account', "--root=#{@apptmp}/sample_project") }
      assert_includes File.read("#{@apptmp}/sample_project/admin/app.rb"), "set :admin_model, 'User'"
      users_ctrl = File.read("#{@apptmp}/sample_project/admin/controllers/users.rb")
      accounts_ctrl = File.read("#{@apptmp}/sample_project/admin/controllers/accounts.rb")
      assert_includes users_ctrl, 'if user != current_account && user.destroy'
      assert_includes users_ctrl, 'if users.include?(current_account)'
      refute_includes accounts_ctrl, 'current_account'

      # The setting can also be a Symbol, name the constant from the top level or come as an option. The last one that
      # names a model counts, whatever else the file does with the setting.
      app_file = "#{@apptmp}/sample_project/admin/app.rb"
      app_source = File.read(app_file)
      ['set :admin_model, :User', "set :admin_model, '::User'", "set admin_model: 'User'", 'set(admin_model: :User)', "set :admin_model => 'User'",
       "set :admin_model, 'User'\n    before { @login = settings.admin_model }", "set :admin_model, 'User' unless test?",
       "configure(:test) { set :admin_model, 'Fake' }\n    set :admin_model, 'User'", "set :admin_model, 'Account'\n    set :admin_model, 'User'.freeze"].each do |setting|
        File.write(app_file, app_source.sub("set :admin_model, 'User'", setting))
        File.delete("#{@apptmp}/sample_project/admin/controllers/users.rb")
        FileUtils.rm_rf("#{@apptmp}/sample_project/admin/views/users")
        capture_io { generate(:admin_page, 'user', "--root=#{@apptmp}/sample_project") }
        assert_includes File.read("#{@apptmp}/sample_project/admin/controllers/users.rb"), 'if user != current_account && user.destroy'
      end

      # Another admin has its own model, and a commented-out setting doesn't count.
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project", '-m=Account', name: 'backoffice') }
      File.write("#{@apptmp}/sample_project/backoffice/app.rb", "\n# set :admin_model, 'User'\n", mode: 'a')
      FileUtils.rm_rf(%w[controllers/accounts.rb views/accounts].map { |path| "#{@apptmp}/sample_project/backoffice/#{path}" })
      capture_io { generate(:admin_page, 'user', 'account', '-a=backoffice', "--root=#{@apptmp}/sample_project") }
      refute_includes File.read("#{@apptmp}/sample_project/backoffice/controllers/users.rb"), 'current_account'
      assert_includes File.read("#{@apptmp}/sample_project/backoffice/controllers/accounts.rb"), 'if account != current_account && account.destroy'
    ensure
      Object.send(:remove_const, :User) if Object.const_defined?(:User, false)
      Object.send(:remove_const, :Account) if Object.const_defined?(:Account, false)
      Object.const_set(:User, saved_user) if saved_user
      Object.const_set(:Account, saved_account) if saved_account
    end

    it 'should delete selected records on a Sequel model with a custom primary key' do
      skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'
      saved_app = Object.send(:remove_const, :SampleProject) if Object.const_defined?(:SampleProject, false)
      saved_entry = Object.send(:remove_const, :SequelEntry) if Object.const_defined?(:SequelEntry, false)
      capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=sequel', '-e=erb') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      db = Sequel.sqlite
      db.create_table(:sequel_entries) { primary_key :code; String :title }
      db.create_table(:comments) { String :text }
      db[:comments].insert(text: 'on the locked entry')
      entry_model = Class.new(Sequel::Model(db[:sequel_entries])) do
        self.raise_on_save_failure = false # as in a generated project
        define_method(:before_destroy) do
          raise 'broken hook' if title == 'broken'

          super()
          next unless title == 'locked'

          db[:comments].delete
          cancel_action
        end
      end
      Object.const_set(:SequelEntry, entry_model)
      capture_io { generate(:admin_page, 'sequel_entry', "--root=#{@apptmp}/sample_project") }
      mock_app do
        enable :sessions
        helpers Padrino::Admin::Helpers::ViewHelpers
        after { headers 'x-flash' => flash.next.keys.join }
      end
      Object.const_set(:SampleProject, Module.new).const_set(:Admin, @app)
      load "#{@apptmp}/sample_project/admin/controllers/sequel_entries.rb"
      first = entry_model.create(title: 'first')
      second = entry_model.create(title: 'second')
      locked = entry_model.create(title: 'locked')

      [[locked], [second, locked]].each do |entries|
        delete '/sequel_entries/destroy_many', sequel_entry_ids: entries.map(&:pk).join(',')
        assert_equal 302, last_response.status
        assert_equal 'error', last_response['x-flash']
        assert_equal %w[first second locked], entry_model.select_map(:title)
        assert_equal 1, db[:comments].count
      end
      # An app's own transaction around the request goes on.
      db.transaction do
        delete '/sequel_entries/destroy_many', sequel_entry_ids: locked.pk.to_s
        assert_equal 'error', last_response['x-flash']
        second.delete
      end
      assert_equal %w[first locked], entry_model.select_map(:title)

      broken = entry_model.create(title: 'broken')
      assert_raises(RuntimeError) { delete '/sequel_entries/destroy_many', sequel_entry_ids: "#{first.pk},#{broken.pk}" }
      assert_equal %w[first locked broken], entry_model.select_map(:title)
      broken.delete

      delete '/sequel_entries/destroy_many', sequel_entry_ids: ''
      assert_equal 302, last_response.status
      assert_equal 'error', last_response['x-flash']

      delete '/sequel_entries/destroy_many', sequel_entry_ids: '999'
      assert_equal 302, last_response.status
      assert_equal 'error', last_response['x-flash']

      delete '/sequel_entries/destroy_many', sequel_entry_ids: "#{first.pk},999"
      assert_equal 302, last_response.status
      assert_equal 'success', last_response['x-flash']
      assert_equal [locked.pk], entry_model.select_map(:code)
    ensure
      Object.send(:remove_const, :SampleProject) if Object.const_defined?(:SampleProject, false)
      Object.send(:remove_const, :SequelEntry) if Object.const_defined?(:SequelEntry, false)
      Object.const_set(:SampleProject, saved_app) if saved_app
      Object.const_set(:SequelEntry, saved_entry) if saved_entry
    end

    it 'should correctly generate a new padrino admin application with multiple models at the same time' do
      capture_io { generate(:project, 'sample_project', '-e=slim', "--root=#{@apptmp}", '-d=sequel', '-e=haml') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      capture_io { generate(:admin_page, 'friend', 'page', "--root=#{@apptmp}/sample_project") }
      # For Friend
      assert_file_exists "#{@apptmp}/sample_project/admin/controllers/friends.rb"
      assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/_form.haml"
      assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/edit.haml"
      assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/index.haml"
      assert_file_exists "#{@apptmp}/sample_project/admin/views/friends/new.haml"
      %w[name age email].each do |field|
        assert_match_in_file "label :#{field}", "#{@apptmp}/sample_project/admin/views/friends/_form.haml"
        assert_match_in_file "text_field :#{field}", "#{@apptmp}/sample_project/admin/views/friends/_form.haml"
      end
      assert_match_in_file "role.project_module :friends, '/friends'", "#{@apptmp}/sample_project/admin/app.rb"
      # For Page
      assert_file_exists "#{@apptmp}/sample_project/admin/controllers/pages.rb"
      assert_file_exists "#{@apptmp}/sample_project/admin/views/pages/_form.haml"
      assert_file_exists "#{@apptmp}/sample_project/admin/views/pages/edit.haml"
      assert_file_exists "#{@apptmp}/sample_project/admin/views/pages/index.haml"
      assert_file_exists "#{@apptmp}/sample_project/admin/views/pages/new.haml"
      %w[name body].each do |field|
        assert_match_in_file "label :#{field}", "#{@apptmp}/sample_project/admin/views/pages/_form.haml"
        assert_match_in_file "text_field :#{field}", "#{@apptmp}/sample_project/admin/views/pages/_form.haml"
      end
      assert_match_in_file "role.project_module :pages, '/pages'", "#{@apptmp}/sample_project/admin/app.rb"
    end

    %w[haml slim].each do |renderer|
      it "should warn once when generating admin pages in #{renderer}, and stay silent on destroy" do
        capture_io { generate(:project, 'sample_project', "-e=#{renderer}", "--root=#{@apptmp}", '-d=sequel') }
        capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
        out, = capture_io { generate(:admin_page, 'friend', 'page', "--root=#{@apptmp}/sample_project") }
        assert_equal 1, out.scan("Admin templates in #{renderer} are deprecated").size, out
        assert_includes out, 'keep their templates'

        destroy_out, = capture_io { generate(:admin_page, 'friend', 'page', '--destroy', "--root=#{@apptmp}/sample_project") }
        refute_includes destroy_out, 'are deprecated'
      end
    end

    it 'should not warn when generating admin pages in erb' do
      capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
      capture_io { generate_legacy_admin("#{@apptmp}/sample_project") }
      out, = capture_io { generate(:admin_page, 'friend', "--root=#{@apptmp}/sample_project") }
      refute_includes out, 'are deprecated'
    end

    describe 'admin_ui template set selection' do
      it 'should generate legacy or v2 files per admin app and fall back to legacy when absent, hand-edited, or missing' do
        capture_io { generate(:project, 'sample_project', '-e=erb', "--root=#{@apptmp}", '-d=sequel') }
        project = "#{@apptmp}/sample_project"
        components_path = "#{project}/.components"
        capture_io { generate(:admin_app, "--root=#{project}") }

        # New UI 2 admin generates v2 ERB pages
        capture_io { generate(:admin_page, 'friend', "--root=#{project}") }
        assert_match_in_file 'admin_list_cell', "#{project}/admin/views/friends/index.erb"
        assert_no_match_in_file 'list-menu-popover', "#{project}/admin/views/friends/index.erb"

        # Another admin app without an entry stays legacy, with the renderer 0.19 recorded for it, also with the helpers of a new one
        File.write(components_path, YAML.load_file(components_path).merge(admin_renderer: 'erb').to_yaml)
        FileUtils.mkdir_p("#{project}/staff_panel")
        File.write("#{project}/staff_panel/app.rb", <<~RUBY)
          module SampleProject
            class StaffPanel < Padrino::Application
              register Padrino::Admin::Pages
              access_control.roles_for :admin do |role|
              end
            end
          end
        RUBY
        capture_io { generate(:admin_page, 'friend', '-a=StaffPanel', "--root=#{project}") }
        assert_match_in_file 'list-menu-popover', "#{project}/staff_panel/views/friends/index.erb"
        assert_no_match_in_file 'admin_list_cell', "#{project}/staff_panel/views/friends/index.erb"

        # An admin whose folder got another name has no entry either, but registers the pages of a new one
        FileUtils.cp_r("#{project}/admin", "#{project}/office")
        FileUtils.rm_rf("#{project}/office/views/friends")
        Thor::LineEditor.stubs(:readline).returns(nil)
        capture_io { generate(:admin_page, 'friend', '-a=Office', '-e=erb', "--root=#{project}") }
        assert_match_in_file 'admin_list_cell', "#{project}/office/views/friends/index.erb"

        # Hand-edited capitalized/string map entry selects v2 for StaffPanel only, leaving admin legacy; a comment registers nothing
        File.write("#{project}/admin/app.rb", File.read("#{project}/admin/app.rb").sub('register Padrino::Admin::Pages', '# \0'))
        config = YAML.load_file(components_path)
        config[:admin_ui] = { 'StaffPanel' => '2' }
        File.write(components_path, config.to_yaml)
        FileUtils.rm_rf("#{project}/staff_panel/views/friends")
        FileUtils.rm_rf("#{project}/admin/views/friends")
        capture_io { generate(:admin_page, 'friend', '-a=StaffPanel', "--root=#{project}") }
        capture_io { generate(:admin_page, 'friend', "--root=#{project}") }
        assert_match_in_file 'admin_list_cell', "#{project}/staff_panel/views/friends/index.erb"
        assert_match_in_file 'list-menu-popover', "#{project}/admin/views/friends/index.erb"

        # Hand-edited non-hash admin_ui falls back to legacy
        config[:admin_ui] = 2
        File.write(components_path, config.to_yaml)
        FileUtils.rm_rf("#{project}/admin/views/friends")
        capture_io { generate(:admin_page, 'friend', "--root=#{project}") }
        assert_match_in_file 'list-menu-popover', "#{project}/admin/views/friends/index.erb"

        # Missing admin_ui key (pre-1.0 project) falls back to legacy
        config.delete(:admin_ui)
        File.write(components_path, config.to_yaml)
        FileUtils.rm_rf("#{project}/admin/views/friends")
        capture_io { generate(:admin_page, 'friend', "--root=#{project}") }
        assert_match_in_file 'list-menu-popover', "#{project}/admin/views/friends/index.erb"

        # Missing .components file falls back to legacy without raising
        File.delete(components_path)
        FileUtils.rm_rf("#{project}/admin/views/friends")
        capture_io do
          page_gen = Padrino::Generators::AdminPage.new(['friend'], root: project)
          page_gen.default_orm = Padrino::Admin::Generators::Orm.new('friend', :sequel)
          page_gen.invoke_all
        end
        assert_match_in_file 'list-menu-popover', "#{project}/admin/views/friends/index.haml"
      end
    end

    describe 'columns a text field cannot hold' do
      def orm(adapter, columns, klass = nil)
        orm = Padrino::Admin::Generators::Orm.new('gadget', adapter)
        orm.instance_variable_set(:@klass, klass || Class.new)
        orm.instance_variable_set(:@columns, columns.map { |name, type| Padrino::Admin::Generators::Orm::Column.new(name, type) })
        orm
      end

      it 'should go by the type Sequel converts the column to' do
        subject = orm(:sequel, title: :string, note: nil, choice: :set, photo: :blob, meta: :json, data: :jsonb, attrs: :hstore, tags: :string_array, span: :int4range)
        assert_equal(%i[title note choice span], subject.form_columns.map { |column| column[:name] })
      end

      it 'should leave out a text list that Sequel converts' do
        model = Class.new { def self.db_schema; { tags: { type: :string_array, db_type: 'text[]' }, raw: { type: nil, db_type: 'text[]' } }; end }
        subject = Padrino::Admin::Generators::Orm.new('gadget', :sequel)
        subject.instance_variable_set(:@klass, model)
        assert_equal(%i[raw], subject.form_columns.map { |column| column[:name] })
      end

      it 'should leave the lists, hashes and bytes of a Mongoid model out' do
        binary = Class.new { def self.to_s; 'BSON::Binary'; end }
        custom = Class.new { def self.to_s; 'Geo::Set'; end }
        subject = orm(:mongoid, title: String, meta: Hash, tags: Array, ids: Set, raw: binary, area: custom)
        assert_equal(%i[title area], subject.form_columns.map { |column| column[:name] })
      end

      it 'should leave out a Mongoid field that can hold anything, but keep the key of a link' do
        subject = orm(:mongoid, title: String, meta: Object)
        key = Struct.new(:name, :type) { def foreign_key?; true; end }
        subject.columns.push(key.new('author_id', Object), key.new('tag_ids', Array))
        assert_equal([:title, 'author_id'], subject.form_columns.map { |column| column[:name] })
      end

      it 'should not look at the model when the columns are given' do
        model = Class.new { def self.type_for_attribute(*); raise 'no table yet'; end }
        columns = [Padrino::Admin::Generators::Orm::Column.new(:email, :string)]
        subject = Padrino::Admin::Generators::Orm.new('account', :activerecord, columns)
        subject.instance_variable_set(:@klass, model)
        assert subject.text_editable?(:email)
        assert subject.text_editable?(:password), 'a form field that is not a column'
      end

      %w[erb legacy_erb haml slim].each do |admin|
        renderer = admin.delete_prefix('legacy_')
        it "should leave them out of #{admin} forms and say so" do
          skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'

          capture_io { generate(:project, 'sample_project', "-e=#{renderer}", "--root=#{@apptmp}", '-d=sequel') }
          capture_io { admin == 'erb' ? generate(:admin_app, "--root=#{@apptmp}/sample_project") : generate_legacy_admin("#{@apptmp}/sample_project") }

          db = Sequel.sqlite
          db.create_table!(:sq_json_items) do
            primary_key :id
            File :payload
            String :title
            column :meta, :json # plain text without an extension that converts it
            String :api_token
          end
          Object.const_set(:SqJsonItem, Class.new(Sequel::Model(db[:sq_json_items])))

          page = -> { capture_io { generate(:admin_page, 'sq_json_item', "--root=#{@apptmp}/sample_project") }.first }
          path = "#{@apptmp}/sample_project/admin/views/sq_json_items/_form.#{renderer}"
          advice = page.call
          assert_includes advice, "can't hold these SqJsonItem columns: payload. New"
          refute_includes advice, 'With no field left'
          form = File.read(path)
          refute_includes form, ':payload'
          assert_match(/text_field :title.*autofocus: true/, form)
          assert_includes form, 'text_field :meta'
          controller = File.read("#{@apptmp}/sample_project/admin/controllers/sq_json_items.rb")
          assert_includes controller, admin == 'erb' ? 'admin_save(@record, params[:sq_json_item])' : 'SqJsonItem.new(params[:sq_json_item])'
          if admin == 'erb'
            assert_includes advice, 'the form leave them out: api_token. To show one, add it to index.erb and show.erb in admin/views/sq_json_items. To let people ' \
                                  'type one, add a field to _form.erb there and its name to `fields` in admin/controllers/sq_json_items.rb.'
            refute_includes form, 'api_token'
            assert_includes controller, "admin_page 'SqJsonItem', title: :title,\n             fields: [:title, :meta]"
          else
            assert_includes form, 'text_field :api_token'
            # Missing values are an error, not an update of nothing, unless the form has no fields.
            refute_includes controller, '|| {}'

            db.alter_table(:sq_json_items) do
              drop_column :title
              drop_column :meta
              drop_column :api_token
            end
            SqJsonItem.set_dataset(db[:sq_json_items])
            FileUtils.rm_rf(["#{@apptmp}/sample_project/admin/controllers/sq_json_items.rb", File.dirname(path)])
            assert_includes page.call, 'With no field left, a controller you kept needs `params[:sq_json_item] || {}`.'
            controller = File.read("#{@apptmp}/sample_project/admin/controllers/sq_json_items.rb")
            assert_includes controller, 'SqJsonItem.new(params[:sq_json_item] || {})'
            assert_match(/update(_attributes)?\(params\[:sq_json_item\] \|\| {}\)/, controller)
          end

          out, = capture_io { generate(:admin_page, 'sq_json_item', '--destroy', "--root=#{@apptmp}/sample_project") }
          refute_includes out, 'text field'
        ensure
          Object.send(:remove_const, :SqJsonItem) if Object.const_defined?(:SqJsonItem, false)
        end
      end

      it 'should preserve Active Record json and binary columns on untouched edit saves in erb, haml, and slim' do
        skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'

        %w[erb haml slim].each do |renderer|
          proj = "ar_json_#{renderer}"
          capture_io { generate(:project, proj, "-e=#{renderer}", "--root=#{@apptmp}", '-d=activerecord') }
          capture_io { generate_legacy_admin("#{@apptmp}/#{proj}") }

          script = <<~RUBY
            require 'cgi'
            require 'json'
            require 'active_record'
            require 'thor/group'
            require 'padrino-admin'
            require 'padrino-gen'
            Padrino::Generators.load_components!
            begin
              ActiveSupport::JSON.encode('x')
              ActiveSupport::JSON.decode('"x"')
            rescue ArgumentError
              # ActiveSupport 7.1 passes quirks_mode: true, removed in json 3.x.
              ActiveSupport::JSON::Encoding.json_encoder = Class.new(ActiveSupport::JSON::Encoding::JSONGemEncoder) do
                def stringify(jsonified)
                  ::JSON.generate(jsonified, max_nesting: false)
                end
              end
              ActiveSupport::JSON.singleton_class.define_method(:decode) { |json| ::JSON.parse(json) }
            end
            ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
            ActiveRecord::Schema.verbose = false
            ActiveRecord::Schema.define do
              create_table :gadgets do |t|
                t.json :meta
                t.json :req_meta, null: false
                t.binary :payload
                t.text :notes
                t.json :raw_json
                t.json :conf
                t.string :settings
                t.string :title
              end
              create_table(:memos) { |t| t.json :data }
            end
            class Gadget < ActiveRecord::Base
              attribute :notes, :json
              attribute :raw_json, :string
              ActiveRecord.version >= Gem::Version.new('7.1') ? serialize(:settings, coder: JSON) : serialize(:settings, JSON)
              attribute :conf, Class.new(ActiveRecord::Type::Value) { def deserialize(value); value && JSON.parse(value); end }.new
            end
            class Memo < ActiveRecord::Base; end
            Padrino::Generators::AdminPage.start(['gadget', 'memo', '-r', Dir.pwd])

            module #{proj.camelize}
              class Admin < Padrino::Application
                register Padrino::Helpers
                enable :sessions
                helpers Padrino::Admin::Helpers::ViewHelpers
                set :views, File.expand_path('admin/views')
              end
            end
            layout_ext = #{renderer.inspect}
            layout_body = case layout_ext
                          when 'erb'  then '<%= yield %>'
                          when 'haml' then '= yield'
                          else '= yield'
                          end
            File.write("admin/views/layouts/application.\#{layout_ext}", layout_body)
            load 'admin/controllers/gadgets.rb'
            load 'admin/controllers/memos.rb'
            browser = Rack::MockRequest.new(#{proj.camelize}::Admin)

            cases = [
              ['hash', { 'a' => 1 }],
              ['array', %w[x y]],
              ['nested', { 'a' => [1, { 'b' => true }] }],
              ['nil', nil],
              ['string', 'hello']
            ]
            raw_bytes = "\\x89PNG\\r\\n\\x1a\\n\\x00\\xFF\\xFE".b
            out_cases = {}
            cases.each do |label, val|
              g = Gadget.create!(title: "t-\#{label}", meta: val, req_meta: { 'k' => 1 }, settings: { 'k' => 1 }, payload: raw_bytes, raw_json: '{"a": 1}')
              get_res = browser.request('GET', "/gadgets/edit/\#{g.id}", lint: true)
              html = get_res.body
              submitted = {}
              html.scan(/<input\\b([^>]*)>/im) do |attrs,|
                name = attrs[/\\bname=["']([^"']*)["']/i, 1]
                next unless name && name =~ /\\Agadget\\[([^\\]]+)\\]\\z/
                field = Regexp.last_match(1)
                type = (attrs[/\\btype=["']([^"']*)["']/i, 1] || 'text').downcase
                next if %w[submit button reset image].include?(type)
                v = attrs[/\\bvalue=["']([^"']*)["']/i, 1]
                submitted[field] = v ? CGI.unescapeHTML(v) : ''
              end
              put_res = browser.request('PUT', "/gadgets/update/\#{g.id}", params: { 'gadget' => submitted }, lint: true)
              g.reload
              out_cases[label] = {
                get: get_res.status,
                put: put_res.status,
                meta_kept: g.meta == val,
                req_meta_kept: g.req_meta == { 'k' => 1 },
                settings_kept: g.settings == { 'k' => 1 },
                raw_json_kept: g.raw_json == '{"a": 1}',
                payload_kept: g.payload == raw_bytes,
                submitted_keys: submitted.keys.sort
              }
            end
            # A PostgreSQL array column, and one the model reads as a string.
            list = Struct.new(:name, :type, :array)
            lists = Padrino::Admin::Generators::Orm.new('gadget', :activerecord)
            lists.instance_variable_set(:@columns, [list.new('tags', :string, true), list.new('raw', :string, true), list.new('attrs', :hstore, false), list.new('words', :text, false),
                                                     list.new('doc', :jsonb, false), list.new('ids', :integer, true), list.new('txt', :json, false)])
            types = { 'attrs' => Struct.new(:type).new(:hstore), 'tags' => Struct.new(:type, :delimiter).new(:string, ','), 'words' => Struct.new(:type, :delimiter).new(:string, ','), 'raw' => ActiveModel::Type::String.new,
                      'doc' => ActiveModel::Type::Value.new, 'ids' => ActiveModel::Type::Value.new, 'txt' => ActiveRecord::Type::Text.new }
            lists.instance_variable_set(:@klass, Class.new { define_singleton_method(:type_for_attribute) { |name| types[name] } })
            puts "LISTS \#{lists.form_columns.map { |column| column[:name] }.inspect}"

            # A form with no fields left sends no params for the model.
            memo = Memo.create!(data: { 'a' => 1 })
            created = browser.request('POST', '/memos/create', lint: true).status
            updated = browser.request('PUT', "/memos/update/\#{memo.id}", lint: true).status
            puts "NO FIELDS \#{created} \#{updated} \#{Memo.count} \#{memo.reload.data == { 'a' => 1 }}"
            puts "RESULTS \#{JSON.generate(out_cases)}"
          RUBY

          env = { 'RACK_ENV' => 'test', 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__) }
          out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: "#{@apptmp}/#{proj}")
          assert_includes out, "can't hold these Gadget columns: meta, req_meta, payload, notes, conf, settings. New", "#{out}\n#{err}"
          results = out[/^RESULTS (.*)$/, 1]
          assert results, "#{renderer}: #{status}\n#{out}\n#{err}"
          assert_includes out, 'LISTS ["raw", "txt"]', "#{out}\n#{err}"
          assert_includes out, 'NO FIELDS 303 303 2 true', renderer
          parsed = JSON.parse(results)
          parsed.each do |label, res|
            assert_equal 200, res['get'], "#{renderer}/#{label}"
            assert_equal 303, res['put'], "#{renderer}/#{label}"
            assert res['meta_kept'], "#{renderer}/#{label} meta was corrupted"
            assert res['req_meta_kept'], "#{renderer}/#{label} req_meta was corrupted"
            assert res['settings_kept'], "#{renderer}/#{label} settings was corrupted"
            assert res['raw_json_kept'], "#{renderer}/#{label} raw_json was corrupted"
            assert res['payload_kept'], "#{renderer}/#{label} payload was corrupted"
            assert_equal %w[raw_json title], res['submitted_keys'], "#{renderer}/#{label}"
          end
        end
      end
    end
  end
end
