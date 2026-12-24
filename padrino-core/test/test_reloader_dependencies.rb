require_relative 'helper'
require 'tmpdir'

describe 'Reloading models and other dependencies' do
  before do
    Padrino.clear! # an application that another test left mounted would reload once these clear the reloader
    @dir = File.realpath(Dir.mktmpdir('reloader-dependencies'))
    @paths = %w[lib models].map { |folder| "#{@dir}/#{folder}/**/*.rb" }
    @apps = []
    @clock = Time.now
    # Like the macros of an ORM, which refuse to define an enum twice or add a callback twice.
    Object.const_set(:ReloaderMacro, Module.new do
      def macro(name, value = name)
        raise ArgumentError, "#{name} is already defined" if method_defined?(name)
        define_method(name) { value }
      end
    end)
  end

  after do
    in_project { Padrino::Reloader.clear! }
    $LOADED_FEATURES.delete_if { |file| file.start_with?(@dir) }
    Object.constants.grep(/\AReloader[A-Z]/).each { |name| Object.send(:remove_const, name) }
    FileUtils.rm_rf(@dir)
  end

  # Writes a file of the project, with a later modification time each time.
  def write(path, source)
    file = "#{@dir}/#{path}"
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, source)
    @clock += 1
    File.utime(@clock, @clock, file)
  end

  def edit(path, from, to)
    source = File.read("#{@dir}/#{path}")
    assert_includes source, from
    write(path, source.sub(from) { to })
  end

  def in_project(&block)
    root = ->(*args) { File.expand_path(File.join(@dir, *args)) }
    Padrino.stub(:root, root) do
      Padrino.stub(:dependency_paths, @paths) { Padrino.stub(:mounted_apps, @apps, &block) }
    end
  end

  def boot
    in_project { Padrino.require_dependencies(Padrino.dependency_paths) }
  end

  def reload
    in_project { Padrino.reload! }
  end

  def get(path)
    in_project { Rack::MockRequest.new(ReloaderShop::App).get(path) }
  end

  def changed?
    in_project { Padrino::Reloader.changed? }
  end

  # Mounts an application of the project, from app/app.rb.
  def mount_app(body = '', reload: true)
    write('app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n    set :reload, #{reload}\n#{body}  end\nend\n")
    in_project do
      @apps << Padrino::Mounter.new('ReloaderShop::App', app_file: "#{@dir}/app/app.rb")
      ReloaderShop::App.setup_application!
    end
  end

  # Two models that keep each other's class once they looked it up, as ORMs do for associations.
  def write_associated_models(order = 'models/reloader_order.rb')
    write('models/reloader_customer.rb', <<-RUBY)
      class ReloaderCustomer
        def self.order_class
          @order_class ||= ReloaderOrder
        end
      end
    RUBY
    write(order, <<-RUBY)
      class ReloaderOrder
        def self.customer_class
          @customer_class ||= ReloaderCustomer
        end

        def label
          'old'
        end
      end
    RUBY
  end

  def assert_associated(label)
    assert_equal label, ReloaderCustomer.order_class.new.label
    assert_same ReloaderCustomer, ReloaderOrder.customer_class
    assert_same ReloaderOrder, ReloaderCustomer.order_class
  end

  describe 'between models' do
    it 'should refresh a model that keeps the class of an edited one, each time' do
      write_associated_models
      boot
      assert_associated 'old'

      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_associated 'new'
      edit('models/reloader_order.rb', 'new', 'newer')
      reload
      assert_associated 'newer'
      refute changed?, 'the files count as changed after the reload'
    end

    it 'should find a new dataset method of a Sequel model through an association' do
      begin
        require 'sequel'
      rescue LoadError
        skip 'Sequel is not available'
      end
      Object.const_set(:ReloaderDB, Sequel.mock(columns: %i[id customer_id]))
      write('models/reloader_customer.rb', <<-RUBY)
        class ReloaderCustomer < Sequel::Model(ReloaderDB[:customers])
          one_to_many :orders, class: :ReloaderOrder, key: :customer_id
        end
      RUBY
      write('models/reloader_order.rb', <<-RUBY)
        class ReloaderOrder < Sequel::Model(ReloaderDB[:orders])
          many_to_one :customer, class: :ReloaderCustomer, key: :customer_id
        end
      RUBY
      boot
      customer = ReloaderCustomer.load(id: 1)
      refute_respond_to customer.orders_dataset, :recent

      edit('models/reloader_order.rb', '  many_to_one', "  dataset_module { def recent; limit(1); end }\n  many_to_one")
      reload
      customer = ReloaderCustomer.load(id: 1)
      assert_match(/customer_id = 1\) LIMIT 1/, customer.orders_dataset.recent.sql.tr('."', ''))
      assert_same ReloaderCustomer, ReloaderOrder.association_reflection(:customer).associated_class
    end

    it 'should give subclasses the edited superclass' do
      write('models/reloader_a_special.rb', "class ReloaderASpecial < ReloaderOrder\nend\n")
      write('models/reloader_order.rb', "class ReloaderOrder\n  def label; 'old'; end\nend\n")
      boot
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderASpecial.new.label
      assert_same ReloaderOrder, ReloaderASpecial.superclass
    end

    it 'should keep every part of a model split over files, and run each part once' do
      write('models/reloader_order.rb', "class ReloaderOrder\n  extend ReloaderMacro\n  macro :paid\n  def label; 'old'; end\nend\n")
      write('models/reloader_order_price.rb', "class ReloaderOrder\n  macro :price, 1\nend\n")
      write('models/reloader_order/line.rb', "class ReloaderOrder\n  class Line; end\nend\n")
      boot

      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal ['new', 1], [ReloaderOrder.new.label, ReloaderOrder.new.price]
      assert ReloaderOrder.const_defined?(:Line, false), 'the class nested by another file is gone'
      edit('models/reloader_order_price.rb', '1', '2')
      reload
      assert_equal ['new', 2], [ReloaderOrder.new.label, ReloaderOrder.new.price]
    end

    it 'should let a model load again on its own afterwards' do
      write('models/reloader_order.rb', "class ReloaderOrder\n  extend ReloaderMacro\n  macro :status, 'old'\nend\n")
      boot
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      in_project { Padrino.require_dependencies("#{@dir}/models/reloader_order.rb", force: true) }
      assert_equal 'new', ReloaderOrder.new.status
    end

    it 'should replace a model that is a Struct, whose superclass is new each time' do
      write('models/reloader_point.rb', "class ReloaderPoint < Struct.new(:x)\nend\n")
      write('models/reloader_order.rb', "class ReloaderOrder\n  def label; 'old'; end\nend\n")
      boot
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      edit('models/reloader_point.rb', ':x', ':y')
      reload
      assert_equal %i[y], ReloaderPoint.members
    end
  end

  describe 'with modules' do
    # The model's file is loaded before the module's, which is in a deeper folder.
    def write_module(folder, model)
      write("#{folder}/reloader/tagged.rb", <<-RUBY)
        module ReloaderTagged
          def self.included(base)
            base.define_method(:tag) { 'old' }
          end
        end
      RUBY
      write(model, "class ReloaderOrder\n  include ReloaderTagged\nend\n")
    end

    it 'should run the edited included hook of a module again in the models, and drop its removed methods' do
      write_module('models', 'models/reloader_order.rb')
      edit('models/reloader/tagged.rb', "Tagged\n", "Tagged\n  def removed; end\n")
      boot
      assert_respond_to ReloaderOrder.new, :removed
      edit('models/reloader/tagged.rb', "  def removed; end\n", '')
      edit('models/reloader/tagged.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderOrder.new.tag
      refute_respond_to ReloaderOrder.new, :removed
    end

    it 'should run the edited included hook of a module in lib again in the classes there' do
      write_module('lib', 'lib/reloader_order.rb')
      boot
      edit('lib/reloader/tagged.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderOrder.new.tag
    end

    it 'should run the edited hook of a nested module for a model that did not include it before' do
      # JRuby's ObjectSpace.each_object(Module) calls each module's own hash, and fails on this one.
      write('models/reloader_a_space.rb', <<-RUBY)
        module ReloaderSpace
          SPACE = self
          module Nested; end
          def self.hash(key); key; end
        end
      RUBY
      write_module('models', 'models/reloader_order.rb')
      write('models/reloader/tagged.rb', "module ReloaderSpace\n#{File.read("#{@dir}/models/reloader/tagged.rb")}end\n")
      write('models/reloader_order.rb', "class ReloaderOrder\nend\n")
      boot
      edit('models/reloader/tagged.rb', 'old', 'new')
      edit('models/reloader_order.rb', "Order\n", "Order\n  include ReloaderSpace::ReloaderTagged\n")
      reload
      assert_equal 'new', ReloaderOrder.new.tag
      assert_same ReloaderSpace, ReloaderSpace::SPACE
    end

    it 'should keep running the hook of a module with a class of its own in a model that starts including it' do
      write_module('models', 'models/reloader_order.rb')
      edit('models/reloader/tagged.rb', "Tagged\n", "Tagged\n  class Failed < StandardError; end\n")
      edit('models/reloader_order.rb', "  include ReloaderTagged\n", '')
      boot
      edit('models/reloader_order.rb', "Order\n", "Order\n  include ReloaderTagged\n")
      reload
      assert_equal 'old', ReloaderOrder.new.tag
      edit('models/reloader/tagged.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderOrder.new.tag
    end

    it 'should apply the included block of a concern a model did not include before' do
      begin
        require 'active_support/concern'
      rescue LoadError
        skip 'ActiveSupport is not available'
      end
      write('models/reloader_order.rb', "class ReloaderOrder\nend\n")
      write('models/reloader/tagged.rb', <<-RUBY)
        module ReloaderTagged
          extend ActiveSupport::Concern
          included { define_method(:tag) { 'tag' } }
        end
      RUBY
      boot
      edit('models/reloader_order.rb', "Order\n", "Order\n  include ReloaderTagged\n")
      reload
      assert_equal 'tag', ReloaderOrder.new.tag
    end

    it 'should leave a namespace that holds what files it does not reload set' do
      write('models/reloader_space/order.rb', "module ReloaderSpace\n  class Order\n    def label; 'old'; end\n  end\nend\n")
      write('config/keys.rb', "module ReloaderSpace\n  KEY = 'secret'\nend\n")
      Padrino::Reloader.exclude << "#{@dir}/config"
      boot
      in_project { require "#{@dir}/config/keys.rb" }
      edit('models/reloader_space/order.rb', 'old', 'new')
      reload
      assert_equal %w[new secret], [ReloaderSpace::Order.new.label, ReloaderSpace::KEY]
    ensure
      Padrino::Reloader.exclude.delete("#{@dir}/config")
    end

    it 'should reload a frozen module' do
      write('models/reloader_rates.rb', "module ReloaderRates\n  class Rate; end\n  VAT = 20\n  freeze\nend\n")
      boot
      edit('models/reloader_rates.rb', '20', '21')
      reload
      assert_equal 21, ReloaderRates::VAT
    end

    it 'should reload a class that a project file defines inside a module of a gem' do
      gem_dir = Dir.mktmpdir
      File.write("#{gem_dir}/reloader_gem.rb", "module ReloaderGem\n  def self.version; 1; end\nend\n")
      load "#{gem_dir}/reloader_gem.rb"
      write('lib/reloader_plugin.rb', "module ReloaderGem\n  class Plugin < Struct.new(:x)\n  end\nend\n")
      boot
      edit('lib/reloader_plugin.rb', ':x', ':y')
      reload
      assert_equal %i[y], ReloaderGem::Plugin.members
      assert_equal 1, ReloaderGem.version
    ensure
      FileUtils.rm_rf(gem_dir)
    end
  end

  describe 'with modules in use by what stays' do
    # Without a new copy of the module each time, which the application would have on top of the old ones.
    it 'should open a helper module again, with the values it keeps' do
      write('lib/reloader_marks.rb', <<-'RUBY')
        module ReloaderMarks
          class << self; attr_accessor :key; end
          def mark; "#{super if defined?(super)}#{ReloaderOrder.new.label}1"; end
        end
      RUBY
      write_associated_models
      boot
      mount_app("    helpers ReloaderMarks\n    get(:mark) { mark }\n")
      ReloaderMarks.key = 7
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new1', get('/mark').body
      edit('lib/reloader_marks.rb', '1', '2')
      reload
      assert_equal ['new2', 7], [get('/mark').body, ReloaderMarks.key]
      assert_equal(1, ReloaderShop::App.ancestors.count { |mod| mod.name == 'ReloaderMarks' })
    end

    it 'should open a module again that extends or prepends a class of a gem' do
      Object.const_set(:ReloaderClient, Class.new { def word; 'client'; end })
      write('lib/reloader_marks.rb', "module ReloaderMarks\n  def word; \"\#{super} 1\"; end\nend\nReloaderClient.prepend ReloaderMarks\n")
      write('lib/reloader_kinds.rb', "module ReloaderKinds\n  def kinds; singleton_class.ancestors.grep(Module).map(&:name).count('ReloaderKinds'); end\nend\nReloaderClient.extend ReloaderKinds\n")
      boot
      edit('lib/reloader_marks.rb', '1', '2')
      edit('lib/reloader_kinds.rb', '  def', "  def edited; end\n  def")
      reload
      assert_equal 'client 2', ReloaderClient.new.word
      assert_equal 1, ReloaderClient.kinds
      assert_respond_to ReloaderClient, :edited
    end

    it 'should run its edited hook for a class whose file loads before it' do
      write('lib/reloader_a_card.rb', "class ReloaderACard\n  include ReloaderMarks\nend\n")
      write('lib/reloader_marks.rb', "module ReloaderMarks\n  def self.included(base); base.define_method(:mark) { 'old' }; end\nend\n")
      boot
      mount_app("    helpers ReloaderMarks\n    get(:mark) { mark }\n")
      edit('lib/reloader_marks.rb', 'old', 'new')
      reload
      assert_equal %w[new new], [ReloaderACard.new.mark, get('/mark').body]
    end

    it 'should open the classes that applications inherit from again, without their old filters and routes' do
      write('lib/reloader_base.rb', "class ReloaderBase < Padrino::Application\n  before { ReloaderOrder }\n  get(:mark) { '' }\nend\n")
      write('lib/reloader_plain.rb', "class ReloaderPlain < Sinatra::Base\n  before { ReloaderOrder }\n  get('/mark') { '' }\nend\n")
      write('lib/reloader_api.rb', "class ReloaderApi < ReloaderPlain\nend\n")
      write_associated_models
      boot
      in_project { @apps << Padrino::Mounter.new('ReloaderApi', app_file: "#{@dir}/lib/reloader_api.rb") }
      classes = [ReloaderBase, ReloaderPlain]
      added = -> { classes.map { |app| [app.filters[:before].size, app.routes.size] } }
      before = added.call
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal before, added.call
      assert_equal classes, [ReloaderBase, ReloaderPlain]
      assert_same ReloaderPlain, ReloaderApi.superclass
    end
  end

  describe 'in lib' do
    it 'should reload the subclasses and nested classes of an edited class, and nothing else there' do
      Object.const_set(:ReloaderRuns, [])
      write('lib/reloader_animal.rb', "class ReloaderAnimal\n  def label; 'old'; end\nend\n")
      write('lib/reloader_animal/food.rb', "class ReloaderAnimal\n  class Food; end\nend\n")
      write('lib/reloader_cat.rb', "class ReloaderCat < ReloaderAnimal\nend\n")
      write('lib/reloader_kitten.rb', "class ReloaderKitten < ReloaderCat\nend\n")
      write('lib/reloader_stone.rb', "ReloaderRuns << :stone\nclass ReloaderStone\nend\n")
      boot

      edit('lib/reloader_animal.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderKitten.new.label
      assert_same ReloaderAnimal, ReloaderCat.superclass
      assert ReloaderAnimal.const_defined?(:Food, false), 'the class nested by another file is gone'
      assert_equal [:stone], ReloaderRuns

      File.delete("#{@dir}/lib/reloader_cat.rb")
      # The subclass of a deleted class fails to load, as at boot.
      capture_io { assert_match(/ReloaderCat/, assert_raises(NameError) { reload }.message) }
    end

    it 'should run the files again that name something reloaded, and only those' do
      Object.const_set(:ReloaderRuns, [])
      write('models/reloader_order.rb', "class ReloaderOrder\n  VERSION = 1\n  def label; 'old'; end\nend\n")
      write('models/reloader_größe.rb', "class ReloaderGröße\nend\n")
      {
        extends: 'ReloaderOrder.class_eval { def extended; end }',
        string: "Object.const_get('ReloaderOrder')",
        accents: 'ReloaderGröße.name',
        longer: 'class ReloaderOrderLine; end; class ReloaderÄReloaderOrder; end',
        nested: 'class ReloaderStone; VERSION = 1; end'
      }.each { |name, source| write("lib/reloader/#{name}.rb", "#{source}\nReloaderRuns << :#{name}\n") }
      File.binwrite("#{@dir}/lib/reloader/latin.rb", "# encoding: iso-8859-1\n# caf\xE9\nReloaderRuns << :latin\n".b)
      boot
      ReloaderRuns.clear

      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal %i[accents extends string], ReloaderRuns.uniq.sort
      assert_respond_to ReloaderOrder.new, :extended
    end

    it 'should run no other file again when the edited one defines nothing' do
      Object.const_set(:ReloaderRuns, [])
      write('lib/reloader_empty.rb', "ReloaderRuns << :empty\n")
      write('lib/reloader_other.rb', "ReloaderRuns << :other\n")
      boot
      ReloaderRuns.clear
      edit('lib/reloader_empty.rb', ':empty', ':edited')
      reload
      assert_equal %i[edited], ReloaderRuns
    end

    it 'should recover from an error in a file that others name' do
      write('lib/reloader_rate.rb', "class ReloaderRate\n  WORD = 'old'\nend\n")
      write('lib/reloader_price.rb', "class ReloaderPrice\n  RATE = ReloaderRate\nend\n")
      boot
      write('lib/reloader_rate.rb', "class ReloaderRate\n  raise 'broken'\nend\n")
      2.times { capture_io { assert_equal 'broken', assert_raises(RuntimeError) { reload }.message } }
      write('lib/reloader_rate.rb', "class ReloaderRate\n  WORD = 'new'\nend\n")
      reload
      assert_equal 'new', ReloaderPrice::RATE::WORD
      refute changed?
    end

    it 'should refresh the models that keep an edited class, and the subclasses of a model' do
      write('lib/reloader_check.rb', "class ReloaderCheck\n  def self.word; 'old'; end\nend\n")
      write('lib/reloader_big_order.rb', "class ReloaderBigOrder < ReloaderOrder\nend\n")
      write('models/reloader_order.rb', "class ReloaderOrder\n  CHECK = ReloaderCheck\n  def label; 'old'; end\nend\n")
      boot
      edit('lib/reloader_check.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderOrder::CHECK.word
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderBigOrder.new.label
    end
  end

  describe 'with files that require others' do
    it 'should run a model once when another file requires it, at boot and on reload' do
      write('models/reloader_customer.rb', "require_relative 'reloader_order'\nclass ReloaderCustomer\n  ORDER = ReloaderOrder\nend\n")
      write('models/reloader_order.rb', "class ReloaderOrder\n  extend ReloaderMacro\n  macro :status, 'old'\nend\n")
      boot
      assert_equal 'old', ReloaderOrder.new.status
      %w[new newer].each_with_index do |status, index|
        edit('models/reloader_order.rb', %w[old new][index], status)
        reload
        assert_equal status, ReloaderCustomer::ORDER.new.status
        assert_same ReloaderOrder, ReloaderCustomer::ORDER
      end
    end

    it 'should run a required file again when the file that requires it fails and is tried again' do
      write('models/reloader_order.rb', "class ReloaderOrder; end\n")
      boot
      write('models/reloader_a.rb', "require_relative 'reloader_b'\nclass ReloaderA\n  extend ReloaderMacro\n  macro :a\n  ReloaderZ\nend\n")
      write('models/reloader_b.rb', "class ReloaderB\n  extend ReloaderMacro\n  macro :b\nend\n")
      write('models/reloader_z.rb', "class ReloaderZ; end\n")
      reload
      assert_equal %i[a b], [ReloaderA.new.a, ReloaderB.new.b]
    end
  end

  describe 'with files outside the watched folders' do
    it 'should reload a file that only a file in lib requires' do
      write('support/reloader_rate.rb', "class ReloaderRate < Struct.new(:old)\nend\n")
      write('lib/reloader_rates.rb', "require_relative '../support/reloader_rate'\nmodule ReloaderRates\nend\n")
      boot
      edit('support/reloader_rate.rb', ':old', ':new')
      assert changed?, 'the edited file was not noticed'
      reload
      assert_equal %i[new], ReloaderRate.members
      refute changed?
    end

    it 'should reload a file that a controller requires, alone or with the controller' do
      write('app/support/reloader_words.rb', "class ReloaderWords\n  def self.word; 'old'; end\nend\n")
      write('app/controllers/home.rb', "require_relative '../support/reloader_words'\nReloaderShop::App.get(:home) { ReloaderWords.word }\n")
      mount_app
      assert_equal 'old', get('/home').body
      edit('app/support/reloader_words.rb', 'old', 'new')
      reload
      assert_equal 'new', get('/home').body
      edit('app/support/reloader_words.rb', 'new', 'newer')
      edit('app/controllers/home.rb', '{ ', '{ :a.to_s; ')
      reload
      assert_equal 'newer', get('/home').body
    end

    it 'should run a file that the application file requires again with it, for its routes' do
      write('app/routes/extra.rb', "ReloaderShop::App.get(:extra) { 'extra' }\n")
      write('app/controllers/home.rb', "ReloaderShop::App.get(:home) { 'old' }\n")
      mount_app
      write('app/app.rb', "#{File.read("#{@dir}/app/app.rb")}require_relative 'routes/extra'\n")
      reload
      assert_equal 200, get('/extra').status
      edit('app/controllers/home.rb', 'old', 'new')
      reload
      assert_equal %w[new extra], [get('/home').body, get('/extra').body]
    end

    it 'should not count a dependency outside the project as changed once it is deleted' do
      outside = Dir.mktmpdir('reloader-outside')
      file = "#{outside}/reloader_outside.rb"
      File.write(file, "class ReloaderOutside; end\n")
      write('models/reloader_order.rb', "class ReloaderOrder\nend\n")
      @paths << "#{outside}/*.rb"
      boot
      order = ReloaderOrder
      in_project { File.utime(@clock + 1, @clock + 1, file) && Padrino::Reloader.reload! }
      refute changed?, 'the file still counts as changed after the reload'
      assert_same order, ReloaderOrder
      File.delete(file)
      refute changed?, 'the deleted file counts as changed'
      assert Object.const_defined?(:ReloaderOutside, false)
    ensure
      Padrino::Reloader::MTIMES.delete(file)
      FileUtils.rm_rf(outside)
    end

    it 'should not run the gems installed in the project again' do
      write('vendor/bundle/gems/reloader_gem/reloader_gem.rb', <<-RUBY)
        module ReloaderGem
          RUNS ||= []
          RUNS << 1
          # As ActiveSupport::Concern does for class_methods, for ReloaderClient.
          def self.extended(base)
            base.const_set(:ClassMethods, Module.new) unless base.const_defined?(:ClassMethods, false)
          end
        end
      RUBY
      write('lib/reloader_client.rb', <<-RUBY)
        require '#{@dir}/vendor/bundle/gems/reloader_gem/reloader_gem'
        module ReloaderClient
          extend ReloaderGem
          def self.removed; end
        end
      RUBY
      excluded = Padrino::Reloader.exclude
      Padrino::Reloader.instance_variable_set(:@_exclude, nil)
      Gem.stub(:path, ["#{@dir}/vendor/bundle"]) do
        boot
        edit('lib/reloader_client.rb', "  def self.removed; end\n", '')
        reload
      end
      refute_respond_to ReloaderClient, :removed
      assert_equal [1], ReloaderGem::RUNS
    ensure
      Padrino::Reloader.instance_variable_set(:@_exclude, excluded)
    end
  end

  describe 'with constants to keep' do
    it 'should keep what was defined before Padrino.load!, running only its edited file again' do
      source = "ReloaderRuns << :settings\nmodule ReloaderSettings\n  class << self; attr_accessor :key; end\n  def self.order; ReloaderOrder; end\nend\n" \
               "class ReloaderAccount\n  extend ReloaderMacro\n  macro :status\nend\n"
      Object.const_set(:ReloaderRuns, [])
      write('models/reloader_account.rb', source)
      write('models/reloader_order.rb', "class ReloaderOrder\n  def label; 'old'; end\nend\n")
      locked = Padrino::Reloader.send(:locked_files).dup
      require "#{@dir}/models/reloader_account.rb"
      ReloaderSettings.key = 7
      Padrino::Reloader.lock!
      boot
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal ['new', 7, [:settings]], [ReloaderOrder.new.label, ReloaderSettings.key, ReloaderRuns]

      write('models/reloader_account.rb', source.sub('  macro :status', '  def edited; end'))
      account = ReloaderAccount
      reload
      assert_equal 7, ReloaderSettings.key
      assert_same account, ReloaderAccount
      assert_respond_to ReloaderAccount.new, :edited

      Padrino::Reloader.include_constants << 'ReloaderAccount'
      write('models/reloader_account.rb', source)
      reload
      refute_same account, ReloaderAccount
      assert_equal 7, ReloaderSettings.key
    ensure
      Padrino::Reloader.include_constants.delete('ReloaderAccount')
      Padrino::Reloader.send(:locked_files).replace(locked)
    end

    it 'should keep the excluded constants' do
      write('lib/reloader_settings.rb', "module ReloaderSettings\n  class << self; attr_accessor :key; end\n  WORD = 'old'\nend\n")
      Padrino::Reloader.exclude_constants << 'ReloaderSettings'
      boot
      ReloaderSettings.key = 7
      edit('lib/reloader_settings.rb', 'old', 'new')
      reload
      assert_equal [7, 'new'], [ReloaderSettings.key, ReloaderSettings::WORD]
    ensure
      Padrino::Reloader.exclude_constants.delete('ReloaderSettings')
    end

    it 'should keep a setting that an after_load block puts on a model' do
      write('models/reloader_order.rb', "class ReloaderOrder\n  class << self; attr_accessor :per; end\nend\n")
      boot
      ReloaderOrder.per = 7
      callbacks = Padrino.after_load.dup
      Padrino.after_load.replace([-> { ReloaderOrder.per = 7 }])
      edit('models/reloader_order.rb', "end\nend", "end\n  def edited; end\nend")
      reload
      assert_equal 7, ReloaderOrder.per
      assert ReloaderOrder.method_defined?(:edited)
    ensure
      Padrino.after_load.replace(callbacks)
    end

    it 'should raise the error of a before_load or after_load block until it is fixed' do
      write_associated_models
      boot
      %i[before_load after_load].each do |name|
        callbacks = Padrino.public_send(name).dup
        broken = true
        ran = []
        Padrino.public_send(name).replace([-> { raise IOError if broken }, -> { ran << name }])
        edit('models/reloader_order.rb', "end\n", "end \n")
        2.times { assert_raises(IOError) { reload } }
        broken = false
        reload
        assert_equal [name], ran
        refute changed?
      ensure
        Padrino.public_send(name).replace(callbacks)
      end
    end
  end

  describe 'when a file fails' do
    before do
      write_associated_models
      write('models/reloader_a_special.rb', "class ReloaderASpecial < ReloaderOrder\nend\n")
      boot
      @good = File.read("#{@dir}/models/reloader_order.rb").sub('old', 'new')
    end

    def assert_recovers
      assert changed?, 'the reload that failed is not tried again'
      write('models/reloader_order.rb', @good)
      reload
      assert_associated 'new'
      assert_same ReloaderOrder, ReloaderASpecial.superclass
      refute changed?
    end

    it 'should raise a syntax error until it is fixed, then have every class again' do
      write('models/reloader_order.rb', 'class ReloaderOrder <')
      2.times { capture_io { assert_raises(SyntaxError) { reload } } }
      assert_recovers
    end

    it 'should raise the error of the broken file, not of the files that wait for it' do
      write('models/reloader_z_special.rb', "class ReloaderZSpecial < ReloaderOrder\nend\n")
      %w[no_such_macro ReloaderTypo].each do |name|
        write('models/reloader_order.rb', @good.sub("Order\n", "Order\n  #{name}\n"))
        2.times { capture_io { assert_equal name, assert_raises(NameError) { reload }.name.to_s } }
      end
      in_project { Padrino::Reloader.clear! }
      capture_io { assert_equal :ReloaderTypo, assert_raises(NameError) { boot }.name }
      assert_recovers
    end

    it 'should raise the error of the first file of a chain that wait for each other' do
      write('models/reloader_order.rb', "class ReloaderOrder < ReloaderBase\nend\n")
      write('models/reloader_y_special.rb', "ReloaderYSpecial = Class.new(ReloaderOrder)\n")
      write('models/reloader_z_special.rb', "class ReloaderZSpecial < ReloaderYSpecial\nend\n")
      capture_io { assert_equal :ReloaderBase, assert_raises(NameError) { reload }.name }
      assert_recovers
    end

    it 'should not count as changed once Padrino is cleared, which unloads everything' do
      write('lib/reloader_marks.rb', "module ReloaderMarks; end\n")
      write('models/reloader_order.rb', 'class ReloaderOrder <')
      capture_io { assert_raises(SyntaxError) { reload } }
      assert defined?(ReloaderMarks)
      in_project { Padrino::Reloader.clear! }
      refute defined?(ReloaderMarks)
      FileUtils.rm_rf("#{@dir}/lib")
      FileUtils.rm_rf("#{@dir}/models")
      refute changed?
    end

    it 'should apply another edit made at the same time' do
      write('models/reloader_order.rb', 'class ReloaderOrder <')
      edit('models/reloader_customer.rb', "Customer\n", "Customer\n  def edited; end\n")
      capture_io { assert_raises(SyntaxError) { reload } }
      assert_recovers
      assert ReloaderCustomer.method_defined?(:edited)
    end
  end

  describe 'when a superclass changes for a class that the reload does not find' do
    it 'should replace a private class of a module that stays' do
      write('lib/reloader_marks.rb', <<-'RUBY')
        module ReloaderMarks
          class Row < Struct.new(:order); def mark; "#{order.label}1"; end; end
          class Special < ReloaderOrder; end
          private_constant :Row, :Special
          def mark; Row.new(Special.new).mark; end
        end
      RUBY
      write_associated_models
      boot
      mount_app("    helpers ReloaderMarks\n    get(:mark) { mark }\n")
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new1', get('/mark').body
      edit('lib/reloader_marks.rb', '1', '2')
      reload
      assert_equal 'new2', get('/mark').body
    end

    it 'should raise the mismatch of a file that is wrong until it is fixed' do
      write_associated_models
      boot
      write('lib/reloader_point.rb', <<-RUBY)
        class ReloaderPoint < ReloaderOrder; end
        Object.private_constant :ReloaderPoint
        class ReloaderPoint < ReloaderCustomer; end
      RUBY
      2.times { capture_io { assert_raises(TypeError) { reload } } }
      write('lib/reloader_point.rb', "class ReloaderPoint < Struct.new(:x); end\n")
      reload
      refute changed?
    end

    it 'should leave a class to keep, or of another file or a gem, and raise the mismatch' do
      gem_dir = File.realpath(Dir.mktmpdir('reloader-gem'))
      File.write("#{gem_dir}/client.rb", "class ReloaderClient < Struct.new(:x); end\n")
      write('lib/reloader_a_point.rb', "class ReloaderPoint; end\n")
      write('lib/reloader_kept.rb', "class ReloaderKept < Struct.new(:x); end\n")
      Padrino::Reloader.exclude_constants << 'ReloaderKept'
      boot
      load "#{gem_dir}/client.rb"
      classes = [ReloaderPoint, ReloaderKept, ReloaderClient]
      ['class ReloaderPoint < Struct.new(:x); end', "load '#{@dir}/lib/reloader_kept.rb'", "load '#{gem_dir}/client.rb'"].each do |source|
        write('lib/reloader_wrong.rb', source)
        capture_io { assert_raises(TypeError) { reload } }
      end
      assert_equal classes, [ReloaderPoint, ReloaderKept, ReloaderClient]
    ensure
      Padrino::Reloader.exclude_constants.delete('ReloaderKept')
      FileUtils.rm_rf(gem_dir)
    end
  end

  describe 'when files come and go' do
    before do
      write_associated_models
      write('models/reloader_item.rb', "class ReloaderItem < ReloaderOrder\nend\n")
      boot
    end

    it 'should remove the class of a deleted file' do
      File.delete("#{@dir}/models/reloader_item.rb")
      assert changed?, 'the deleted file was not noticed'
      reload
      refute Object.const_defined?(:ReloaderItem, false)
      refute changed?
    end

    it 'should load a deleted file again when it comes back as it was' do
      file = "#{@dir}/models/reloader_item.rb"
      File.rename(file, "#{file}.old")
      reload
      File.rename("#{file}.old", file)
      assert changed?, 'the file that came back was not noticed'
      reload
      assert_same ReloaderOrder, ReloaderItem.superclass
    end

    it 'should remove the old name of a renamed class' do
      edit('models/reloader_item.rb', 'ReloaderItem', 'ReloaderThing')
      reload
      refute Object.const_defined?(:ReloaderItem, false)
      assert_same ReloaderOrder, ReloaderThing.superclass
    end

    it 'should run the macros of a model once when its file is renamed' do
      edit('models/reloader_item.rb', "\n", "\n  extend ReloaderMacro\n  macro :sold\n")
      reload
      File.rename("#{@dir}/models/reloader_item.rb", "#{@dir}/models/reloader_goods.rb")
      reload
      assert_equal :sold, ReloaderItem.new.sold
    end

    it 'should define a model before its other parts when its file is renamed' do
      write('models/reloader_order.rb', "class ReloaderOrder < Struct.new(:id)\nend\n")
      # In a folder of its own, since Dir.glob sorts the files of a folder only on Ruby 3.0+.
      write('models/reloader_order/price.rb', "class ReloaderOrder\n  def price; 1; end\nend\n")
      reload
      File.rename("#{@dir}/models/reloader_order.rb", "#{@dir}/models/reloader_an_order.rb")
      reload
      assert_equal [2, 1], [ReloaderOrder.new(2).id, ReloaderOrder.new.price]
    end

    it 'should bring every class back when a new file that fails is deleted' do
      write('models/reloader_a_broken.rb', "raise 'broken'\n")
      capture_io { assert_raises(RuntimeError) { reload } }
      File.delete("#{@dir}/models/reloader_a_broken.rb")
      assert changed?, 'the reload that failed is not tried again'
      reload
      assert_associated 'old'
    end

    it 'should let a new file use an edited model' do
      write('models/reloader_a_gift.rb', "class ReloaderAGift < ReloaderOrder\nend\n")
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderAGift.new.label
      assert_associated 'new'
    end
  end

  describe 'in an application' do
    before { write('app/controllers/home.rb', "ReloaderShop::App.get(:home) { 'home' }\n") }

    it 'should reload the models of the project and of the application together' do
      write_associated_models('app/models/reloader_order.rb')
      boot
      mount_app
      assert_associated 'old'
      edit('app/models/reloader_order.rb', 'old', 'new')
      reload
      assert_associated 'new'
      edit('models/reloader_customer.rb', "Customer\n", "Customer\n  def edited; end\n")
      reload
      assert_associated 'new'
      assert ReloaderCustomer.method_defined?(:edited)

      File.delete("#{@dir}/app/models/reloader_order.rb")
      reload
      assert_raises(NameError) { ReloaderCustomer.order_class }
    end

    it 'should leave the models alone when a controller or the application file changes' do
      write_associated_models('app/models/reloader_order.rb')
      boot
      mount_app
      models = [ReloaderCustomer, ReloaderOrder]
      %w[app/controllers/home.rb app/app.rb].each do |file|
        write(file, "#{File.read("#{@dir}/#{file}")}# edited\n")
        reload
        models.zip([ReloaderCustomer, ReloaderOrder]).each { |before, after| assert_same before, after }
      end
    end

    it 'should run a controller once when it is edited together with a model' do
      Object.const_set(:ReloaderRuns, [])
      write_associated_models
      boot
      mount_app
      write('app/controllers/home.rb', "ReloaderRuns << :home\nReloaderShop::App.get(:home) { ReloaderOrder.new.label }\n")
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal ['new', [:home]], [get('/home').body, ReloaderRuns]
    end

    it 'should load a concern of the helpers again after a clear, moved' do
      begin
        require 'active_support/concern'
      rescue LoadError
        skip 'ActiveSupport is not available'
      end
      write('app/helpers/labels.rb', "module ReloaderLabels\n  extend ActiveSupport::Concern\n  included { define_method(:label) { 'old' } }\nend\n")
      mount_app("    get(:label) { label }\n")
      ReloaderShop::App.helpers ReloaderLabels
      in_project { Padrino::Reloader.clear! }
      edit('app/helpers/labels.rb', '  included', "\n  included")
      in_project { Padrino.require_dependencies("#{@dir}/app/helpers/labels.rb", track: true) }
      assert_equal 'old', get('/label').body
    end

    it 'should remove the routes of a deleted controller' do
      write('app/controllers/reports.rb', "ReloaderShop::App.get(:reports) { 'reports' }\n")
      boot
      mount_app
      File.delete("#{@dir}/app/controllers/reports.rb")
      assert changed?, 'the deleted file was not noticed'
      reload
      assert_equal [200, 404], [get('/home').status, get('/reports').status]
      refute changed?
    end

    it 'should reload a model nested in the application, which keeps its class' do
      write('app/models/reloader_order.rb', <<-RUBY)
        module ReloaderShop
          class App
            class Order
              extend ReloaderMacro
              macro :status, 'old'
            end
          end
        end
      RUBY
      mount_app
      app = ReloaderShop::App
      edit('app/models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderShop::App::Order.new.status
      assert_same app, ReloaderShop::App
    end

    it 'should keep running the included block of a concern in the helpers for a file loaded before it' do
      begin
        require 'active_support/concern'
      rescue LoadError
        skip 'ActiveSupport is not available'
      end
      write('app/helpers/a_card.rb', "class ReloaderCard\n  include ReloaderLabels\nend\n")
      write('app/helpers/labels.rb', "module ReloaderLabels\n  extend ActiveSupport::Concern\n  included { define_method(:label) { 'label' } }\nend\n")
      mount_app
      edit('app/controllers/home.rb', "'home'", 'ReloaderCard.new.label')
      reload
      assert_equal 'label', get('/home').body
      edit('app/helpers/labels.rb', '  included', "\n  included")
      reload
      assert_equal 'label', get('/home').body
    end

    it 'should give the application the edited model where it keeps the class' do
      write('lib/reloader_locked.rb', "class ReloaderLocked < StandardError; end\n")
      write_associated_models
      boot
      mount_app("    set :account_class, ReloaderOrder\n    error(ReloaderLocked) { 'locked' }\n" \
                "    get(:label) { settings.account_class.new.label }\n    get(:fail) { raise ReloaderLocked }\n")
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new', get('/label').body
      edit('lib/reloader_locked.rb', '; end', "\nend")
      reload
      assert_equal 'locked', get('/fail').body
    end

    it 'should apply the global configuration again, before what the application sets' do
      write_associated_models
      boot
      configurations = Padrino.global_configurations.dup
      Padrino.configure_apps do
        before { (@order ||= []) << 'global' }
        not_found { 'nothing here' }
        set :order_class, ReloaderOrder
        set :word, 'global'
      end
      mount_app("    before { @order << 'app' }\n    set :word, 'app'\n    get(:order) { [@order, settings.order_class.new.label, settings.word].join(' ') }\n")
      assert_equal 'global app old app', get('/order').body
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'global app new app', get('/order').body
      write('app/controllers/home.rb', "ReloaderShop::App.get(:home) { @order.join(' ') }\n")
      reload
      assert_equal ['global app', 'nothing here'], [get('/home').body, get('/missing').body]
    ensure
      Padrino.global_configurations.replace(configurations)
    end

    it 'should raise the error of a file of the application until it is fixed, then serve it all' do
      write('app/controllers/reports.rb', "ReloaderShop::App.get(:reports) { ReloaderOrder.new.label }\n")
      write_associated_models
      boot
      mount_app
      edit('models/reloader_order.rb', 'old', 'new')
      write('app/controllers/home.rb', 'ReloaderShop::App.get(:home) {')
      2.times { capture_io { assert_raises(SyntaxError) { reload } } }
      assert changed?
      write('app/controllers/home.rb', "ReloaderShop::App.get(:home) { 'fixed' }\n")
      reload
      assert_equal %w[fixed new], [get('/home').body, get('/reports').body]
      refute changed?
    end

    it 'should finish a reload that was interrupted' do
      write('app/controllers/reports.rb', "ReloaderShop::App::ORDER = ReloaderOrder\nReloaderShop::App.get(:reports) { settings::ORDER.new.label }\n")
      write_associated_models
      boot
      mount_app
      edit('models/reloader_order.rb', 'old', 'new')
      ReloaderShop::App.stub(:reload!, -> { raise Interrupt }) { assert_raises(Interrupt) { reload } }
      assert changed?
      reload
      assert_equal 'new', get('/reports').body
      refute changed?
    end

    it 'should run a file of the application once when another one requires it' do
      write('app/helpers/reloader_words.rb', "class ReloaderWords\n  extend ReloaderMacro\n  macro :word, 'old'\nend\n")
      write('app/controllers/home.rb', "require_relative '../helpers/reloader_words'\nReloaderShop::App::WORDS = ReloaderWords\nReloaderShop::App.get(:home) { settings::WORDS.new.word }\n")
      mount_app
      assert_same ReloaderWords, ReloaderShop::App::WORDS
      edit('app/helpers/reloader_words.rb', 'old', 'new')
      reload
      assert_same ReloaderWords, ReloaderShop::App::WORDS
      assert_equal 'new', get('/home').body
    end

    it 'should reload the files that the application file requires with Padrino.require_dependencies' do
      write('services/reloader_rate.rb', "class ReloaderRate\n  WORD = 'old'\nend\n")
      mount_app("    Padrino.require_dependencies('#{@dir}/services/*.rb')\n    get(:rate) { ReloaderRate::WORD }\n")
      %w[old new newer].each_cons(2) do |from, to|
        edit('services/reloader_rate.rb', from, to)
        assert changed?
        reload
        assert_equal to, get('/rate').body
      end
    end

    it 'should reload an application file that is saved again while it reloads' do
      mount_app("    get(:word) { 'old' }\n")
      edit('app/app.rb', 'old', 'new')
      reload_app = ReloaderShop::App.method(:reload!)
      ReloaderShop::App.stub(:reload!, -> { reload_app.call && edit('app/app.rb', 'new', 'newer') }) { reload }
      assert changed?
      reload
      assert_equal 'newer', get('/word').body
    end

    it 'should reload the files that name a class of the prerequisites, which the application file requires' do
      write('app/services/reloader_rate.rb', "class ReloaderRate\n  WORD = 'old'\nend\n")
      write('lib/reloader_prices.rb', "class ReloaderPrices\n  def self.rate; @rate ||= ReloaderRate; end\nend\n")
      boot
      mount_app("    set :prerequisites, ['#{@dir}/app/services/*.rb']\n    require '#{@dir}/app/services/reloader_rate'\n")
      assert_equal 'old', ReloaderPrices.rate::WORD
      edit('app/services/reloader_rate.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderPrices.rate::WORD
    end

    it 'should reload a locale file and a model edited at the same time' do
      write('app/locale/en.yml', "en:\n  reloader_word: old\n")
      write_associated_models
      boot
      mount_app
      special_files = Padrino::Reloader.special_files.dup
      Padrino::Reloader.special_files += ["#{@dir}/app/locale/en.yml"]
      reload
      models = ReloaderOrder
      write('app/locale/en.yml', "en:\n  reloader_word: new\n")
      reload
      assert_same models, ReloaderOrder, 'a locale file reloaded the models'
      write('app/locale/en.yml', "en:\n  reloader_word: newer\n")
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_associated 'new'
      refute changed?
    ensure
      Padrino::Reloader.special_files = special_files
    end

    it 'should leave an application that does not reload alone, and reload the models it uses' do
      write('lib/reloader_marks.rb', "module ReloaderMarks\n  def mark; 'old'; end\nend\n")
      write('app/controllers/reports.rb', "class ReloaderReport; include ReloaderMarks; end\nReloaderShop::App.get(:reports) { ReloaderReport.name }\n")
      write_associated_models
      boot
      mount_app(reload: false)
      report = ReloaderReport
      edit('models/reloader_order.rb', 'old', 'new')
      edit('lib/reloader_marks.rb', 'old', 'new')
      write('app/controllers/home.rb', "raise 'should not run'\n")
      reload
      assert_associated 'new'
      assert_equal 'new', ReloaderReport.new.mark
      File.delete("#{@dir}/app/controllers/reports.rb")
      refute changed?
      assert_same report, ReloaderReport
      assert_equal 'home', get('/home').body
    end

    it 'should keep the routes of an application that does not reload when lib defines it' do
      source = "module ReloaderShop\n  class App < Padrino::Application\n    set :reload, false\n    set :root, '#{@dir}/app'\n    set :word, 'old'\n  end\nend\n"
      write('lib/reloader_shop.rb', source)
      boot
      in_project do
        @apps << Padrino::Mounter.new('ReloaderShop::App', app_file: "#{@dir}/lib/reloader_shop.rb")
        ReloaderShop::App.setup_application!
      end
      edit('lib/reloader_shop.rb', 'old', 'new')
      reload
      assert_equal %w[new home], [ReloaderShop::App.word, get('/home').body]
    end

    it 'should keep the class of a mounted Sinatra application that lib defines' do
      write('lib/reloader_api.rb', "class ReloaderApi < Sinatra::Base\n  def word; 'old'; end\nend\n")
      boot
      app = in_project { Padrino::Mounter.new('ReloaderApi', app_file: "#{@dir}/lib/reloader_api.rb") }
      @apps << app
      edit('lib/reloader_api.rb', 'old', 'new')
      reload
      assert_same app.app_obj, ReloaderApi
      assert_equal 'new', ReloaderApi.new!.word
    end

    it 'should reload the models when a mounted Sinatra application holds the whole project' do
      File.delete("#{@dir}/app/controllers/home.rb")
      write_associated_models
      write('app.rb', "class ReloaderSinatra < Sinatra::Base; end\n")
      boot
      order = ReloaderOrder
      in_project do
        @apps << Padrino::Mounter.new('ReloaderSinatra', app_file: "#{@dir}/app.rb", app_root: @dir)
        ReloaderSinatra.set :root, @dir
        ReloaderSinatra.setup_application!
      end
      assert_same order, ReloaderOrder
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_associated 'new'
      refute changed?
    end
  end
end
