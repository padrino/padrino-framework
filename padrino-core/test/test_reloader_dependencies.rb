require_relative 'helper'
require 'tmpdir'

describe 'Reloading models and other dependencies' do
  before do
    @dir = File.realpath(Dir.mktmpdir('reloader-dependencies'))
    @apps = []
    @clock = Time.now
    # Padrino.load! in another test excludes the classes it finds, such as ones these tests removed.
    Padrino::Reloader.exclude_constants.delete_if { |name| name.to_s.start_with?('Reloader') }
    # Like the macros of an ORM, which refuse to define an enum twice or add a callback twice.
    Object.const_set(:ReloaderMacro, Module.new do
      def macro(name, value = name)
        raise ArgumentError, "#{name} is already defined" if method_defined?(name)
        define_method(name) { value }
      end
    end)
  end

  after do
    storage = Padrino::Reloader::Storage
    storage.tracked_files.select { |file| file.start_with?(@dir) }.each { |file| storage.remove(file) }
    Padrino::Reloader::MTIMES.delete_if { |file, _| file.start_with?(@dir) }
    Padrino::Reloader.send(:unloaded_files).clear
    Padrino::Reloader.send(:hidden_modules).clear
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
    paths = %w[lib models].map { |folder| "#{@dir}/#{folder}/**/*.rb" }
    Padrino.stub(:root, root) do
      Padrino.stub(:dependency_paths, paths) { Padrino.stub(:mounted_apps, @apps, &block) }
    end
  end

  def boot
    in_project { Padrino.require_dependencies(Padrino.dependency_paths) }
  end

  def reload
    in_project { Padrino::Reloader.reload! }
  end

  def changed?
    in_project { Padrino::Reloader.changed? }
  end

  # Mounts an application of the project, from app/app.rb.
  def mount_app
    write('app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n    set :reload, true\n  end\nend\n")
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

    it 'should give subclasses the edited superclass, running each file once in the order boot settled on' do
      Object.const_set(:ReloaderRuns, [])
      write('models/reloader_a_special.rb', "ReloaderRuns << :special\nclass ReloaderASpecial < ReloaderOrder\nend\n")
      write('models/reloader_order.rb', "ReloaderRuns << :order\nclass ReloaderOrder\n  def label; 'old'; end\nend\n")
      boot
      ReloaderRuns.clear

      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderASpecial.new.label
      assert_same ReloaderOrder, ReloaderASpecial.superclass
      assert_equal %i[order special], ReloaderRuns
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

    it 'should not keep the classes it replaced' do
      write_associated_models
      boot
      old = ReloaderOrder
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      storage = Padrino::Reloader::Storage
      held = storage.instance_variables.flat_map do |name|
        value = storage.instance_variable_get(name)
        value.is_a?(Hash) ? value.values.flat_map { |entry| entry[:constants].to_a } : value.to_a
      end
      refute(held.any? { |klass| old.equal?(klass) })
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

    it 'should run the edited included hook of a module again in the models, and keep the module' do
      write_module('models', 'models/reloader_order.rb')
      boot
      kept = ReloaderTagged
      location = Object.const_source_location(:ReloaderTagged)
      %w[new newer].each_with_index do |tag, index|
        edit('models/reloader/tagged.rb', %w[old new][index], tag)
        reload
        assert_equal tag, ReloaderOrder.new.tag
      end
      assert_same kept, ReloaderTagged
      assert_equal location, Object.const_source_location(:ReloaderTagged)
    end

    it 'should run the edited included hook of a module in lib again in the classes there' do
      write_module('lib', 'lib/reloader_order.rb')
      boot
      edit('lib/reloader/tagged.rb', 'old', 'new')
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

    it 'should leave a namespace that holds classes of files it does not reload' do
      write('models/reloader_space/order.rb', "module ReloaderSpace\n  class Order; end\nend\n")
      write('app/other.rb', "module ReloaderSpace\n  class Other; end\nend\n")
      boot
      require "#{@dir}/app/other.rb"
      other = ReloaderSpace::Other
      # This file runs first, so the reload stops before the one that names the module.
      write('models/reloader_broken.rb', "raise 'broken'\n")
      capture_io { assert_raises(RuntimeError) { reload } }
      assert_same other, ReloaderSpace::Other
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

    it 'should raise the error of the edited file, not of the files that wait for it' do
      write('models/reloader_order.rb', @good.sub("Order\n", "Order\n  no_such_macro :x\n"))
      2.times do
        capture_io do
          assert_match(/no_such_macro/, assert_raises(NameError) { reload }.message)
        end
      end
      assert_recovers
    end

    it 'should apply another edit made at the same time' do
      write('models/reloader_order.rb', 'class ReloaderOrder <')
      edit('models/reloader_customer.rb', "Customer\n", "Customer\n  def edited; end\n")
      capture_io { assert_raises(SyntaxError) { reload } }
      assert_recovers
      assert ReloaderCustomer.method_defined?(:edited)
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
      write('models/reloader_order_price.rb', "class ReloaderOrder\n  def price; 1; end\nend\n")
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
  end
end
