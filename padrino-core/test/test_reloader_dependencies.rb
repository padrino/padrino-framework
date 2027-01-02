require 'timeout'
require_relative 'helper'
require_relative 'fiber_scheduler'
require 'open3'
require 'tmpdir'

describe 'Reloading models and other dependencies' do
  before do
    Padrino.clear! # an application that another test left mounted would reload once these clear the reloader
    # With the time, since Ruby 2.7 picks a random name that can be that of an earlier test, whose files are still known.
    @dir = File.realpath(Dir.mktmpdir("reloader-dependencies-#{Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)}-"))
    @paths = Padrino::Reloader::List.new(:dependency_paths, %w[lib models].map { |folder| "#{@dir}/#{folder}/**/*.rb" })
    @apps = Padrino::Reloader::List.new(:mounted_apps)
    @clock = Time.now
    @load_path = I18n.load_path.dup
    # Like the macros of an ORM, which refuse to define an enum twice or add a callback twice.
    Object.const_set(:ReloaderMacro, Module.new do
      def macro(name, value = name)
        raise ArgumentError, "#{name} is already defined" if method_defined?(name)
        define_method(name) { value }
      end
    end)
  end

  after do
    in_project { Padrino.clear! }
    $LOADED_FEATURES.delete_if { |file| file.start_with?(@dir) }
    Object.constants.grep(/\AReloader[A-Z]/).each { |name| Object.send(:remove_const, name) }
    I18n.load_path = @load_path # which reloads the texts
    FileUtils.rm_rf(@dir)
  end

  # Writes a file of the project, with a later modification time each time. Returns its path.
  def write(path, source)
    file = "#{@dir}/#{path}"
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, source)
    @clock += 1
    File.utime(@clock, @clock, file)
    file
  end

  def edit(path, from, to)
    source = File.read("#{@dir}/#{path}")
    assert_includes source, from
    write(path, source.sub(from) { to })
  end

  def in_project(&block)
    root = ->(*args) { File.expand_path(File.join(@dir, *args)) }
    swap(Padrino, :root, root) do
      swap(Padrino, :dependency_paths, @paths) { swap(Padrino, :mounted_apps, @apps, &block) }
    end
  end

  LAYERS = {}

  # Like +stub+ of minitest, which on JRuby leaves an alias behind each time: after the thousands of requests here, a call
  # through them all overflows the stack.
  def swap(object, name, value)
    layer = LAYERS[object] ||= Module.new.tap { |mod| object.singleton_class.prepend(mod) }
    outer = layer.instance_method(name) if layer.method_defined?(name)
    layer.send(:define_method, name) { |*args| value.respond_to?(:call) ? value.call(*args) : value }
    yield
  ensure
    outer ? layer.send(:define_method, name, outer) : layer.send(:remove_method, name)
  end

  def boot
    in_project { Padrino.load! || Padrino.require_dependencies(Padrino.dependency_paths) }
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

  # The error that an error page is about. Further down it quotes the code, this file included.
  def heading(response)
    response.body[%r{<h1>.*?</h2>}m].to_s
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
      # JRuby 10's ObjectSpace.each_object(Module) calls each module's own hash, and fails on this one.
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
    ensure
      ReloaderSpace.singleton_class.send(:remove_method, :hash) # for the other tests, on JRuby 10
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

    it 'should not reset an excluded class that has a reset! of its own' do
      write('lib/reloader_counter.rb', "class ReloaderCounter\n  def self.count; @count ||= 0; end\n  def self.add; @count = count + 1; end\n  def self.reset!; @count = 0; end\nend\n")
      write('models/reloader_order.rb', "class ReloaderOrder; end\n")
      excluded = Padrino::Reloader.exclude_constants.dup
      Padrino::Reloader.exclude_constants << 'ReloaderCounter'
      boot
      ReloaderCounter.add
      edit('models/reloader_order.rb', '; end', "\nend")
      reload
      assert_equal 1, ReloaderCounter.count
    ensure
      Padrino::Reloader.exclude_constants.replace(excluded)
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

  describe 'with a gem that opens a module after the project' do
    # Writes a gem, which stays, and runs the block with it on the load path.
    def with_gem(files)
      folder = Dir.mktmpdir('reloader-gem')
      files.each { |name, code| File.write("#{folder}/#{name}.rb", code) }
      $LOAD_PATH.unshift(folder)
      yield
    ensure
      $LOAD_PATH.delete(folder)
      $LOADED_FEATURES.delete_if { |file| file.start_with?(File.realpath(folder)) }
      FileUtils.rm_rf(folder)
    end

    def edit_twice(*labels)
      labels.each_cons(2) do |from, to|
        edit('models/reloader_order.rb', from, to)
        reload
        assert_equal to, ReloaderOrder.new.label
        yield to
      end
    end

    before { write('models/reloader_order.rb', "class ReloaderOrder\n  def label; 'old'; end\nend\n") }

    { 'a class' => 'class Client; end', 'a class by its path' => ['class ReloaderNet::Client; end'], 'a constant' => 'Client = Class.new',
      'one of several constants' => 'Other, Client = Class.new, Class.new', 'a constant that can be there' => 'Client ||= Class.new',
      'an autoload' => "autoload :Client, 'reloader_net_client'", 'a class of one line' => ['module ReloaderNet; class Client; end; end'] }.each do |what, code|
      it "should keep what the gem has in it: #{what}" do
        code = code.is_a?(Array) ? code.first : "module ReloaderNet\n  #{code}\nend"
        with_gem('reloader_net_gem' => "#{code}\n", 'reloader_net_client' => "class ReloaderNet::Client; end\n") do
          write('lib/reloader_a_retry.rb', "module ReloaderNet\n  module Retry\n    TIMES = 1\n    def self.word; 'one'; end\n  end\nend\n")
          write('lib/reloader_weather.rb', "require 'reloader_net_gem'\nmodule ReloaderWeather; end\n")
          boot
          client = ReloaderNet::Client unless what == 'an autoload'
          edit_twice('old', 'new', 'newer') { client ? assert_same(client, ReloaderNet::Client) : assert(ReloaderNet::Client) }
          edit('lib/reloader_a_retry.rb', 'def self.word', 'def self.other')
          reload
          assert_respond_to ReloaderNet::Retry, :other
          refute_respond_to ReloaderNet::Retry, :word, 'the part of the project is new'
        end
      end
    end

    it 'should keep a class and the modules around it too' do
      with_gem('reloader_net_gem' => "module ReloaderNet\n  class Table\n    class Row; end\n  end\nend\n") do
        write('lib/reloader_a_table.rb', "module ReloaderNet\n  class Table\n    def own; 1; end\n  end\nend\nrequire 'reloader_net_gem'\n")
        boot
        row = ReloaderNet::Table::Row
        edit_twice('old', 'new', 'newer') { assert_same row, ReloaderNet::Table::Row }
      end
    end

    it 'should not keep a class or module for an autoload of the project that nothing used yet' do
      line = "autoload :Export, '#{write('services/reloader_export.rb', '')}'"
      write('lib/reloader_words.rb', "module ReloaderWords\n  #{line}\n  def self.word; 1; end\nend\n")
      write('models/reloader_card.rb', "class ReloaderCard < Struct.new(:name)\n  #{line}\n  (@runs ||= []) << 1\n  def self.runs; @runs; end\nend\n")
      boot
      edit_twice('old', 'new', 'newer') { assert_equal [1], ReloaderCard.runs }
      edit('lib/reloader_words.rb', 'self.word', 'self.other')
      reload
      refute_respond_to ReloaderWords, :word
    end

    it 'should not keep a module for an autoload that it declares with ActiveSupport' do
      begin
        require 'active_support/dependencies/autoload'
      rescue LoadError
        skip 'ActiveSupport is not available'
      end
      line = "extend ActiveSupport::Autoload\n  autoload :Export, '#{write('services/reloader_export.rb', '')}'"
      write('lib/reloader_words.rb', "module ReloaderWords\n  #{line}\n  (@runs ||= []) << 1\n  def self.runs; @runs; end\n  def self.word; 1; end\nend\n")
      boot
      edit_twice('old', 'new', 'newer') { assert_equal [1], ReloaderWords.runs }
      edit('lib/reloader_words.rb', 'self.word', 'self.other')
      reload
      refute_respond_to ReloaderWords, :word
    end

    it "should not keep a class for a line of a gem's macro that sets a constant in it" do
      with_gem('reloader_net_gem' => "module ReloaderMade\n  def made\n    class_eval <<-'CODE', __FILE__, __LINE__ + 1\n      KINDS = [:old]\n    CODE\n  end\nend\n") do
        write('models/reloader_card.rb', "require 'reloader_net_gem'\nclass ReloaderCard\n  extend ReloaderMade\n  made\nend\n")
        boot
        card = ReloaderCard
        edit_twice('old', 'new') { refute_same card, ReloaderCard }
      end
    end

    it "should not keep a class for what a gem's method sets in it" do
      with_gem('reloader_net_gem' => "module ReloaderMade\n  def made\n    const_set(:Made, Module.new)\n    mod = const_set(:Other, Module.new)\n    include(mod)\n  end\nend\n") do
        write('models/reloader_card.rb', "require 'reloader_net_gem'\nclass ReloaderCard\n  extend ReloaderMade\n  made\n  extend ReloaderMacro\n  macro :kinds\nend\n")
        write('models/reloader_words.rb', "require 'reloader_net_gem'\nmodule ReloaderWords\n  extend ReloaderMade\n  made\n  extend ReloaderMacro\n  macro :words\nend\n")
        boot
        card = ReloaderCard
        edit_twice('old', 'new') { refute_same card, ReloaderCard }
      end
    end
  end

  describe 'with modules in use by what stays' do
    # Without a new copy of the module each time, which the application would have on top of the old ones.
    it 'should open a helper module again, without the values it kept' do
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
      assert_equal ['new2', nil], [get('/mark').body, ReloaderMarks.key]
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

    it 'should run its edited hook for another module in use whose file loads before it' do
      write('lib/reloader_a_words.rb', "module ReloaderAWords\n  extend ReloaderZMarks\n  helper :mark\nend\n")
      write('lib/reloader_z_marks.rb', "module ReloaderZMarks\n  def self.extended(mod); mod.include(self); end\n  def helper(name); define_method(name) { 'old' }; end\nend\n")
      boot
      mount_app("    helpers ReloaderAWords\n    get(:mark) { mark }\n")
      edit('lib/reloader_z_marks.rb', 'old', 'new')
      reload
      assert_equal 'new', get('/mark').body
    end

    # A concern of models/concerns loads after the models that include it, which wait for it as the server starts.
    describe 'and that a model includes ahead of their file' do
      before do
        write('models/reloader_order.rb', "class ReloaderOrder\n  def label; 'old'; end\nend\n")
        write('models/reloader_card.rb', "class ReloaderCard\n  include ReloaderNet::Marked\nend\n")
        write('models/reloader_client.rb', "class ReloaderClient\n  extend ReloaderExtra\nend\n")
        write('models/reloader_word.rb', "class ReloaderWord\n  prepend ReloaderAhead\nend\n")
        write('models/concerns/reloader_net/marked.rb', "module ReloaderNet\n  module Marked\n    def self.included(base); base.define_singleton_method(:mark) { \"\#{name} old\" }; end\n  end\nend\n")
        write('models/concerns/reloader_extra.rb', "module ReloaderExtra\n  def self.extended(base); base.define_singleton_method(:extra) { 'old' }; end\nend\n")
        write('models/concerns/reloader_ahead.rb', "module ReloaderAhead\n  def self.prepended(base); base.define_singleton_method(:ahead) { 'old' }; end\nend\n")
        write('steady/reloader_row.rb', "class ReloaderRow\n  include ReloaderNet::Marked\n  extend ReloaderExtra\n  prepend ReloaderAhead\nend\n")
        Padrino::Reloader.exclude << "#{@dir}/steady"
        boot
        in_project { require "#{@dir}/steady/reloader_row" }
      end

      def marks
        [ReloaderCard.mark, ReloaderClient.extra, ReloaderWord.ahead]
      end

      it 'should run their hooks for it, whatever is edited' do
        edit('models/reloader_order.rb', 'old', 'new')
        reload
        assert_equal ['ReloaderCard old', 'old', 'old'], marks
        %w[reloader_net/marked reloader_extra reloader_ahead].each { |name| edit("models/concerns/#{name}.rb", 'old', 'new') }
        reload
        assert_equal ['ReloaderCard new', 'new', 'new'], marks
        assert_equal 'ReloaderRow old', ReloaderRow.mark
      end

      it 'should run the block of a concern for it' do
        begin
          require 'active_support/concern'
        rescue LoadError
          skip 'ActiveSupport is not available'
        end
        write('models/concerns/reloader_named.rb', "module ReloaderNamed\n  extend ActiveSupport::Concern\n  included { def self.named; 'old'; end }\nend\n")
        write('models/reloader_rate.rb', "class ReloaderRate\n  include ReloaderNamed\nend\n")
        reload
        ReloaderRow.include ReloaderNamed
        edit('models/reloader_order.rb', 'old', 'new')
        reload
        assert_equal 'old', ReloaderRate.named
        edit('models/concerns/reloader_named.rb', 'old', 'new')
        reload
        assert_equal %w[new old], [ReloaderRate.named, ReloaderRow.named]
      end

      it 'should show what is wrong with the file, until it is repaired' do
        edit('models/concerns/reloader_net/marked.rb', 'module Marked', "module Marked\n    includes")
        2.times { capture_io { assert_match(/includes/, assert_raises(NameError) { reload }.message) } }
        edit('models/concerns/reloader_net/marked.rb', "\n    includes", '')
        reload
        assert_equal 'ReloaderCard old', ReloaderCard.mark
      end

      it 'should include one that no file opens again once they are loaded' do
        File.delete("#{@dir}/models/concerns/reloader_extra.rb")
        File.delete("#{@dir}/models/reloader_client.rb")
        reload
        assert_same ReloaderExtra, Class.new { extend ReloaderExtra }.singleton_class.included_modules.first
      end
    end

    describe 'and that something includes when no list of files brings it' do
      before do
        write('lib/reloader_order.rb', "class ReloaderOrder\n  def label; 'old'; end\nend\n")
        Object.const_set(:ReloaderRow, Class.new) # from outside the project
      end

      it 'should let a before_load hook include one that was there before the boot' do
        in_project { require write('lib/reloader_extra.rb', "module ReloaderExtra\n  def extra; 'old'; end\nend\n") }
        Padrino.before_load { ReloaderRow.include ReloaderExtra }
        boot
        edit('lib/reloader_extra.rb', 'old', 'new')
        reload
        assert_equal 'new', ReloaderRow.new.extra
        edit('lib/reloader_order.rb', 'old', 'new')
        reload
        assert_equal %w[new new], [ReloaderRow.new.extra, ReloaderOrder.new.label]
      end

      it 'should let a hook include one that an autoload brings' do
        write('parts/reloader_extra.rb', "module ReloaderNet\n  module Extra\n    def extra; 'old'; end\n  end\nend\n")
        write('lib/reloader_net.rb', "module ReloaderNet\n  autoload :Extra, '#{@dir}/parts/reloader_extra.rb'\nend\n")
        write('models/reloader_card.rb', "class ReloaderCard\n  include ReloaderNet::Extra\nend\n")
        Padrino.after_load { ReloaderRow.include ReloaderNet::Extra }
        boot
        edit('lib/reloader_order.rb', 'old', 'new')
        reload
        assert_equal %w[old old new], [ReloaderRow.new.extra, ReloaderCard.new.extra, ReloaderOrder.new.label]
      end

      it 'should keep the block of a concern that an autoload brings' do
        begin
          require 'active_support/concern'
        rescue LoadError
          skip 'ActiveSupport is not available'
        end
        write('parts/reloader_extra.rb', "module ReloaderNet\n  module Extra\n    extend ActiveSupport::Concern\n    included { def self.extra; 'old'; end }\n  end\nend\n")
        write('lib/reloader_net.rb', "module ReloaderNet\n  autoload :Extra, '#{@dir}/parts/reloader_extra.rb'\nend\n")
        write('models/reloader_card.rb', "class ReloaderCard\n  include ReloaderNet::Extra\nend\n")
        Padrino.after_load { ReloaderRow.include ReloaderNet::Extra }
        boot
        edit('lib/reloader_order.rb', 'old', 'new')
        reload
        assert_equal 'old', ReloaderCard.extra
      end
    end

    it 'should include one that its file assigns' do
      write('models/reloader_order.rb', "class ReloaderOrder\n  def label; 'old'; end\nend\n")
      write('models/reloader_words.rb', "ReloaderWords ||= Module.new\nmodule ReloaderNet; end\nclass ReloaderCard; include ReloaderWords; end\n")
      Padrino::Reloader.exclude << "#{@dir}/steady"
      write('steady/reloader_row.rb', "class ReloaderRow; include ReloaderWords; end\n")
      boot
      in_project { require "#{@dir}/steady/reloader_row" }
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_includes ReloaderCard.included_modules, ReloaderWords
    end

    it 'should replace the classes that applications inherit from' do
      write('lib/reloader_base.rb', "class ReloaderBase < Padrino::Application\n  before { ReloaderOrder }\n  get(:mark) { '' }\nend\n")
      write('lib/reloader_plain.rb', "class ReloaderPlain < Sinatra::Base\n  before { ReloaderOrder }\n  get('/mark') { '' }\nend\n")
      write('lib/reloader_api.rb', "class ReloaderApi < ReloaderPlain\nend\n")
      write_associated_models
      boot
      in_project { @apps << Padrino::Mounter.new('ReloaderApi', app_file: "#{@dir}/lib/reloader_api.rb") }
      classes = [ReloaderBase, ReloaderPlain]
      added = -> { [ReloaderBase, ReloaderPlain].map { |app| [app.filters[:before].size, app.routes.size] } }
      before = added.call
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal before, added.call
      assert_empty classes & [ReloaderBase, ReloaderPlain]
      assert_same ReloaderPlain, ReloaderApi.superclass
    end
  end

  describe 'in lib' do
    it 'should reload the subclasses and nested classes of an edited class' do
      write('lib/reloader_animal.rb', "class ReloaderAnimal\n  def label; 'old'; end\nend\n")
      write('lib/reloader_animal/food.rb', "class ReloaderAnimal\n  class Food; end\nend\n")
      write('lib/reloader_cat.rb', "class ReloaderCat < ReloaderAnimal\nend\n")
      write('lib/reloader_kitten.rb', "class ReloaderKitten < ReloaderCat\nend\n")
      boot

      edit('lib/reloader_animal.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderKitten.new.label
      assert_same ReloaderAnimal, ReloaderCat.superclass
      assert ReloaderAnimal.const_defined?(:Food, false), 'the class nested by another file is gone'

      File.delete("#{@dir}/lib/reloader_cat.rb")
      # The subclass of a deleted class fails to load, as at boot.
      capture_io { assert_match(/ReloaderCat/, assert_raises(NameError) { reload }.message) }
    end

    it 'should run every file of models and lib again, in the order of the boot, whatever is edited' do
      Object.const_set(:ReloaderRuns, [])
      write('lib/reloader_stone.rb', "class ReloaderStone; end\nReloaderRuns << :stone\n")
      write('lib/reloader/empty.rb', "ReloaderRuns << :empty\n")
      write('models/reloader_order.rb', "ReloaderOrder = 'old'\nReloaderRuns << :order\n")
      write('app/controllers/home.rb', "ReloaderShop::App.get(:home) { ReloaderOrder }\nReloaderRuns << :home\n")
      boot
      mount_app
      assert_equal %i[stone empty order home], ReloaderRuns
      edit('lib/reloader/empty.rb', ':empty', ':edited')
      reload
      assert_equal %i[stone edited order home], ReloaderRuns.drop(4)
      edit('app/controllers/home.rb', '{ R', '{ "#{R')
      edit('app/controllers/home.rb', 'r }', 'r}!" }')
      reload
      assert_equal %i[stone edited order home], ReloaderRuns.drop(8)
      assert_equal 'old!', get('/home').body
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
      edit('models/reloader_order.rb', "Order\n", "Order; \n")
      reload
      in_project { File.utime(@clock + 1, @clock + 1, file) && Padrino::Reloader.reload! }
      refute changed?, 'the file still counts as changed after the reload'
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

    it 'should run the blocks that a file adds to Padrino once, as edited' do
      hooks = [Padrino.before_load, Padrino.after_load, Padrino.global_configurations]
      kept = hooks.map(&:dup)
      Object.const_set(:ReloaderRuns, [])
      write('lib/reloader_hooks.rb', <<-RUBY)
        Padrino.before_load { ReloaderRuns << 'before old' }
        Padrino.after_load { ReloaderRuns << 'after old' }
        Padrino.configure_apps { before { ReloaderRuns << 'filter old' } }
      RUBY
      boot
      Padrino.after_load { ReloaderRuns << 'kept' }
      mount_app("    get(:home) { ReloaderRuns.join(' ') }\n")
      write('lib/reloader_hooks.rb', File.read("#{@dir}/lib/reloader_hooks.rb").gsub('old', 'new'))
      reload
      ReloaderRuns.clear
      write('lib/reloader_other.rb', '')
      reload
      assert_equal 'before new after new kept filter new', get('/home').body
    ensure
      hooks.zip(kept) { |hook, blocks| hook.replace(blocks) }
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

    it 'should raise the error of a broken file whose class has an acronym in its name' do
      write('models/reloader_html_page.rb', "class ReloaderHTMLPage\n  ReloaderTypo\nend\n")
      write('models/reloader_order.rb', "class ReloaderOrder < ReloaderHTMLPage\nend\n")
      write('models/reloader_z_special.rb', "class ReloaderZSpecial < ReloaderHTMLPage\nend\n")
      capture_io { assert_equal :ReloaderTypo, assert_raises(NameError) { reload }.name }
      File.delete("#{@dir}/models/reloader_html_page.rb", "#{@dir}/models/reloader_z_special.rb")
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
      write('models/reloader_z_order.rb', "ReloaderMarks\nraise IOError\n")
      capture_io { assert_raises(IOError) { reload } }
      assert defined?(ReloaderMarks)
      in_project { Padrino::Reloader.clear! }
      refute defined?(ReloaderMarks)
      Padrino::Reloader.raise_error
      FileUtils.rm_rf("#{@dir}/lib")
      FileUtils.rm_rf("#{@dir}/models")
      refute changed?
    end

    it 'should run a file again that was saved while it was loading' do
      Object.const_set(:ReloaderRuns, [])
      write('lib/reloader_saved.rb', "ReloaderRuns << 1\nFile.utime(Time.now, Time.now + 60, __FILE__) if ReloaderRuns.size == 1\n")
      boot
      assert changed?
      reload
      assert_equal 2, ReloaderRuns.size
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

    it 'should define a private class anew in a module that stays, for macros that run once' do
      require write('config/reloader_shop.rb', "module ReloaderMarks; def self.mark; Row.new.paid; end; end\n")
      Padrino::Reloader.lock!
      row = "module ReloaderMarks\n  class Row; extend ReloaderMacro; macro :paid, 1; end\n  private_constant :Row\nend\n"
      write('lib/reloader_row.rb', row)
      write('lib/reloader_client.rb', "class ReloaderClient; def self.hash(key); key; end; end\n")
      boot
      write('models/reloader_order.rb', "class ReloaderOrder; end\n")
      reload
      assert_equal 1, ReloaderMarks.mark
      write('lib/reloader_row.rb', row.sub('1', '2'))
      reload
      assert_equal 2, ReloaderMarks.mark
      write('lib/reloader_row.rb', '')
      reload
      assert_raises(NameError) { ReloaderMarks.mark }
    end

    it 'should drop what a file that failed leaves to autoload' do
      child = write('parts/reloader_child.rb', "class ReloaderChild < ReloaderOrder; end\n")
      write('models/reloader_order.rb', "class ReloaderOrder; end\n")
      boot
      write('lib/reloader_a.rb', "autoload :ReloaderChild, '#{child}'\nraise IOError\n")
      capture_io { assert_raises(IOError) { reload } }
      assert_nil Object.autoload?(:ReloaderChild)
      write('lib/reloader_a.rb', "class ReloaderChild < Struct.new(:x); end\n")
      2.times do
        reload
        assert_equal [:x], ReloaderChild.members
        write('models/reloader_order.rb', "class ReloaderOrder; end\n")
      end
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
      classes = [ReloaderKept, ReloaderClient]
      # The first names ReloaderPoint, so that its file runs ahead of this one.
      ['ReloaderPoint; class ReloaderPoint < Struct.new(:x); end', "load '#{@dir}/lib/reloader_kept.rb'", "load '#{gem_dir}/client.rb'"].each do |source|
        write('lib/reloader_wrong.rb', source)
        capture_io { assert_raises(TypeError) { reload } }
      end
      assert_equal classes, [ReloaderKept, ReloaderClient]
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
      write('app/controllers/labels.rb', "ReloaderShop::App.helpers ReloaderLabels\nReloaderShop::App.get(:label) { label }\n")
      mount_app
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

    it 'should reload a model nested in the application' do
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
      edit('app/models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new', ReloaderShop::App::Order.new.status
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

    it 'should run the edited hook of a module in the helpers for a class whose file loads before it' do
      write('app/helpers/a_card.rb', "class ReloaderCard\n  include ReloaderMarks\nend\n")
      write('app/helpers/marks.rb', "module ReloaderMarks\n  def self.included(base); base.define_method(:mark) { 'old' }; end\nend\nReloaderShop::App.helpers ReloaderMarks\n")
      mount_app("    get(:mark) { ReloaderCard.new.mark + mark }\n")
      assert_equal 'oldold', get('/mark').body
      edit('app/helpers/marks.rb', 'old', 'new')
      reload
      assert_equal 'newnew', get('/mark').body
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

    it 'should keep the constants nested in a class that goes, for the objects that still run its code' do
      write('lib/reloader_guard.rb', "class ReloaderGuard\n  class Denied < StandardError; end\n  LIMIT = 'old'\n  def check; raise Denied; rescue Denied; LIMIT; end\nend\n")
      boot
      guard = ReloaderGuard.new
      edit('lib/reloader_guard.rb', 'old', 'new')
      reload
      assert_equal %w[old new], [guard.check, ReloaderGuard.new.check]
      refute_kind_of ReloaderGuard, guard
    end

    it 'should leave an application alone whose file is excluded' do
      Padrino::Reloader.exclude << "#{@dir}/config"
      write('config/small.rb', "class ReloaderSmall < Padrino::Application\n  set :reload, true\n  get(:up) { 'up' }\nend\n")
      write_associated_models
      boot
      in_project { @apps << Padrino::Mounter.new('ReloaderSmall', app_file: "#{@dir}/config/small.rb") }
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal('up', in_project { Rack::MockRequest.new(ReloaderSmall).get('/up').body })
    ensure
      Padrino::Reloader.exclude.delete("#{@dir}/config")
    end

    it 'should not add twice the filters of a base application, or of another one in the same file' do
      write('app/base.rb', "class ReloaderBase < Padrino::Application\n  before { ReloaderOrder }\nend\n")
      write_associated_models
      boot
      write('app/app.rb', <<-RUBY)
        require_relative 'base'
        module ReloaderShop
          class App < ReloaderBase
            set :reload, true
            before { 1 }
            get(:home) { 'old' }
          end
          class Admin < ReloaderBase
            set :reload, true
            before { 2 }
            get(:home) { 'old' }
          end
        end
      RUBY
      in_project do
        @apps.concat(%w[App Admin].map { |name| Padrino::Mounter.new("ReloaderShop::#{name}", app_file: "#{@dir}/app/app.rb") })
      end
      apps = [ReloaderBase, ReloaderShop::App, ReloaderShop::Admin]
      added = -> { apps.map { |app| [app.filters[:before].size, app.routes.size] } }
      in_project { @apps.each { |app| app.app_obj.setup_application! } }
      before = added.call
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal before, added.call
      edit('app/app.rb', 'old', 'new')
      reload
      assert_equal before, added.call
      in_project { ReloaderShop::App.reload! }
      assert_equal before, added.call
      assert_equal(%w[new old], in_project { @apps.map { |app| Rack::MockRequest.new(app.app_obj).get('/home').body } })
    end

    it 'should clear what a class method of an application memoized' do
      write_associated_models
      boot
      mount_app("    def self.order; @order ||= ReloaderOrder; end\n    get(:order) { settings.order.new.label }\n")
      assert_equal 'old', get('/order').body
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new', get('/order').body
    end

    it 'should send the request that reloads through the middleware as edited' do
      write('lib/reloader_stamp.rb', "class ReloaderStamp\n  def initialize(app) @app = app; end\n  def call(env) @app.call(env.merge('stamp' => 'old')); end\nend\n")
      boot
      mount_app("    use ReloaderStamp\n    get(:stamp) { env['stamp'] }\n")
      served = in_project { @apps.first.to('/') && Rack::MockRequest.new(Padrino.application) }
      stamp = -> { in_project { served.get('/stamp').body } }
      assert_equal 'old', stamp.call
      edit('lib/reloader_stamp.rb', 'old', 'new')
      swap(Time, :now, Time.now + 60) { assert_equal 'new', stamp.call }
    end

    it 'should not reload when no application does' do
      write_associated_models
      boot
      mount_app("    get(:home) { ReloaderOrder.new.label }\n", reload: false)
      served = in_project { @apps.first.to('/') && Rack::MockRequest.new(Padrino.application) }
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal('old', in_project { served.get('/home').body })
    end

    it 'should answer with the error page of the application when an edit fails' do
      write_associated_models
      boot
      mount_app("    set :raise_errors, false\n    set :show_exceptions, true\n    get(:home) { ReloaderOrder.new.label }\n")
      served = in_project { @apps.first.to('/') && Rack::MockRequest.new(Padrino.application) }
      assert_equal('old', in_project { served.get('/home').body })
      write('models/reloader_order.rb', "class ReloaderOrder\n  no_such_macro\nend\n")
      answer = nil
      swap(Time, :now, Time.now + 60) { capture_io { answer = in_project { served.get('/home') } } }
      assert_equal 500, answer.status
      assert_includes heading(answer), 'no_such_macro'
    end

    it 'should run a file again that a request was the first to require' do
      write_associated_models
      write('extras/reloader_big.rb', "class ReloaderBig < ReloaderOrder; end\n")
      boot
      mount_app("    get(:big) { require '#{@dir}/extras/reloader_big'; ReloaderBig.new.label }\n")
      served = in_project { @apps.first.to('/') && Rack::MockRequest.new(Padrino.application) }
      big = -> { in_project { served.get('/big').body } }
      assert_equal 'old', big.call
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_equal 'new', big.call
      assert_same ReloaderOrder, ReloaderBig.superclass
      edit('extras/reloader_big.rb', '; end', '; def label; super + "!"; end; end')
      assert changed?
      reload
      assert_equal 'new!', big.call
    end

    it 'should reload next to an application in the project folder that keeps itself' do
      write('steady.rb', "class ReloaderSteady < Padrino::Application\n  set :reload, false\n  get(:up) { 'up' }\nend\n")
      write('app/controllers/home.rb', "ReloaderShop::App.get(:home) { 'old' }\n")
      write_associated_models
      boot
      mount_app
      write('app/other.rb', "class ReloaderOther < Padrino::Application\n  set :reload, false\nend\n")
      in_project do
        @apps.unshift(Padrino::Mounter.new('ReloaderSteady', app_file: "#{@dir}/steady.rb"))
        @apps.unshift(Padrino::Mounter.new('ReloaderOther', app_file: "#{@dir}/app/other.rb"))
      end
      assert_associated 'old'
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_associated 'new'
      assert_equal 'old', get('/home').body
      edit('app/controllers/home.rb', 'old', 'new')
      reload
      assert_equal 'new', get('/home').body
      assert_equal('up', in_project { Rack::MockRequest.new(ReloaderSteady).get('/up').body })
      refute changed?
      File.delete("#{@dir}/app/controllers/home.rb")
      reload
      assert_equal 404, get('/home').status
    end

    it 'should finish a reload that was interrupted' do
      write('app/controllers/reports.rb', "ReloaderShop::App::ORDER = ReloaderOrder\nReloaderShop::App.get(:reports) { settings::ORDER.new.label }\n")
      write_associated_models
      boot
      mount_app
      edit('models/reloader_order.rb', 'old', 'new')
      @apps.first.stub(:remount, -> { raise Interrupt }) { assert_raises(Interrupt) { reload } }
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
      setup = @apps.first.method(:setup_application!)
      @apps.first.stub(:setup_application!, -> { [setup.call, edit('app/app.rb', 'new', 'newer')] }) { reload }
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
      write('app/locale/en.yml', "en:\n  reloader_word: newer\n")
      edit('models/reloader_order.rb', 'old', 'new')
      reload
      assert_associated 'new'
      refute changed?
    ensure
      Padrino::Reloader.special_files = special_files
    end

    it 'should find the texts of a locale file that an edited application adds' do
      write('texts/en.yml', "en:\n  reloader_word: added\n")
      mount_app("    get(:word) { I18n.t(:reloader_word, locale: :en) }\n")
      refute_equal 'added', get('/word').body
      edit('app/app.rb', "true\n", "true\n    I18n.load_path << '#{@dir}/texts/en.yml'\n")
      reload
      assert_equal 'added', get('/word').body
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
      edit('lib/reloader_shop.rb', "word, 'old'", "word, 'new'")
      reload
      assert_equal %w[new home], [ReloaderShop::App.word, get('/home').body]
    end

    it 'should give the mounter the new class of a Sinatra application that lib defines' do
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

  # What an edit does when config/apps.rb mounts the application, as in a generated project.
  describe 'with config/apps.rb' do
    before do
      Object.const_set(:ReloaderRuns, [])
      write('models/reloader_order.rb', "class ReloaderOrder\n  def label; 'old'; end\nend\n")
      write('app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n    set :reload, true\n  end\nend\n")
      write('app/controllers/order.rb', "ReloaderShop::App.get(:order) { ReloaderOrder.new.label }\n")
      write('config/apps.rb', "Padrino.mount('ReloaderShop::App', app_file: '#{@dir}/app/app.rb').to('/')\n")
      @paths << "#{@dir}/config/apps.rb"
      @lists = [Padrino.before_load, Padrino.after_load, Padrino.global_configurations, Padrino.middleware]
      @kept = @lists.map(&:dup)
      Padrino::Reloader.exclude << "#{@dir}/config"
    end

    after do
      @lists.zip(@kept) { |list, entries| list.replace(entries) }
      Padrino::Reloader.exclude.delete("#{@dir}/config")
    end

    def start
      boot
      in_project { @front = Padrino.application }
    end

    def show_exceptions
      write('config/apps.rb', "Padrino.configure_apps { set :show_exceptions, true }\n#{File.read("#{@dir}/config/apps.rb")}")
    end

    # Sends a request, a minute after the last one.
    def visit(path, app = @front)
      a_minute_later { Rack::MockRequest.new(app).get(path) }
    end

    # Runs the block, which can send several requests at once.
    def a_minute_later(&block)
      @minutes = @minutes.to_i + 1
      swap(Time, :now, Time.now + (@minutes * 60)) { in_project(&block) }
    end

    def bodies(*paths)
      paths.map { |path| visit(path).body }
    end

    def edit_order(from = 'old', to = 'new')
      edit('models/reloader_order.rb', from, to)
    end

    it 'should not load the files again that the boot or the first request loaded' do
      write('app/controllers/runs.rb', "ReloaderRuns << 1\n")
      write('app/locale/en.yml', "en: {}\n")
      boot
      app = ReloaderShop::App
      assert_equal 'old', visit('/order', app).body
      assert_equal [1], ReloaderRuns
      assert_same app, ReloaderShop::App
      @paths.unshift("#{@dir}/config/initializers/*.rb")
      write('config/initializers/late.rb', "ReloaderRuns << :late\n")
      refute changed?, 'a new initializer runs without a restart'
    end

    it 'should run the included block of a concern again for the application' do
      begin
        require 'active_support/concern'
      rescue LoadError
        skip 'ActiveSupport is not available'
      end
      write('lib/reloader_login.rb', <<-RUBY)
        module ReloaderLogin
          extend ActiveSupport::Concern
          included { before { halt 401, 'log in' unless params[:user] } }
        end
      RUBY
      edit('app/app.rb', "true\n", "true\n    include ReloaderLogin\n")
      start
      edit_order
      assert_equal ['log in', 'new'], bodies('/order', '/order?user=1')
      edit('app/controllers/order.rb', '.label }', '.label * 2 }')
      assert_equal ['log in', 'newnew'], bodies('/order', '/order?user=1')
      edit('lib/reloader_login.rb', 'log in', 'sign in')
      assert_equal ['sign in', 'newnew'], bodies('/order', '/order?user=1')
    end

    it 'should run the inherited hook of a base application again' do
      write('lib/reloader_base.rb', "class ReloaderBase < Padrino::Application\n  def self.inherited(app)\n    super\n    app.get('/base') { 'base' }\n  end\nend\n")
      edit('app/app.rb', "Padrino::Application\n", "ReloaderBase\n    set :root, '#{@dir}/app'\n")
      start
      assert_equal %w[base old], bodies('/base', '/order')
      app = ReloaderShop::App
      edit('app/controllers/order.rb', '.label }', '.label.to_s }')
      assert_equal %w[base old], bodies('/base', '/order')
      refute_same app, ReloaderShop::App
      edit_order
      assert_equal %w[base new], bodies('/base', '/order')
      edit('lib/reloader_base.rb', "{ 'base'", "{ 'edited'")
      assert_equal %w[edited new], bodies('/base', '/order')
      edit('app/app.rb', "  end\nend\n", "    get('/own') { 'own' }\n  end\nend\n")
      assert_equal %w[edited own], bodies('/base', '/own')
    end

    it 'should run an application again that takes its folder from its base' do
      write('lib/reloader_base.rb', "class ReloaderBase < Padrino::Application\n  def self.inherited(app)\n    super\n    app.get('/base') { 'base' }\n  end\nend\n")
      edit('app/app.rb', "Padrino::Application\n", "ReloaderBase\n")
      start
      assert_equal %w[base], bodies('/base')
      edit('lib/reloader_base.rb', "{ 'base'", "{ 'edited'")
      assert_equal %w[edited], bodies('/base')
      File.delete("#{@dir}/config/apps.rb")
      assert_equal 404, visit('/base').status
      in_project { Padrino.mount('ReloaderShop::App', app_file: "#{@dir}/app/app.rb").to('/') && @front = Padrino.application }
      edit('lib/reloader_base.rb', 'edited', 'again')
      assert_equal %w[again], bodies('/base')
    end

    it 'should replace an application whose superclass changes' do
      write('lib/reloader_base.rb', "class ReloaderBase < Padrino::Application\n  get('/base') { 'base' }\nend\n")
      start
      edit('app/app.rb', 'Padrino::Application', 'ReloaderBase')
      assert_equal %w[base old], bodies('/base', '/order')
      edit('app/app.rb', 'ReloaderBase', 'Padrino::Application')
      assert_equal [404, 200], [visit('/base').status, visit('/order').status]
    end

    it 'should give the application once what config/apps.rb adds to it, as edited' do
      write('config/apps.rb', <<-RUBY)
        Padrino.configure_apps { set :word, 'global' }
        Padrino.mount('ReloaderShop::App', app_file: '#{@dir}/app/app.rb').to('/')
        ReloaderShop::App.before { @runs = @runs.to_i + 1 }
        ReloaderShop::App.get('/words') { "\#{settings.word} \#{settings.own} \#{@runs}" }
        ReloaderShop::App.set :own, 'own'
      RUBY
      write('app/controllers/runs.rb', "ReloaderRuns << ReloaderShop::App.uri_root\n")
      start
      edit_order
      assert_equal ['global own 1', 'new'], bodies('/words', '/order')
      edit('app/controllers/order.rb', '.label }', '.label * 2 }')
      assert_equal ['global own 1', 'newnew'], bodies('/words', '/order')
      edit('config/apps.rb', "'global'", "'edited'")
      assert_equal ['edited own 1'], bodies('/words')
      edit('config/apps.rb', "to('/')", "to('/shop')")
      assert_equal ['edited own 1'], bodies('/shop/words')
      assert_equal '/shop', ReloaderRuns.last
      assert_equal 1, @apps.size
    end

    it 'should forget the methods, helpers and settings that are removed from the application' do
      write('lib/reloader_words.rb', "module ReloaderWords\n  def word; 'module'; end\nend\n")
      edit('app/app.rb', "true\n", "true\n    set :limit, 5\n    helpers ReloaderWords\n    def word; 'method'; end\n")
      write('app/helpers/names.rb', "ReloaderShop::App.helpers { def name; end }\n")
      write('app/controllers/words.rb', "ReloaderShop::App.get(:words) { [word, respond_to?(:name), settings.respond_to?(:limit)].join(' ') }\n")
      start
      assert_equal ['method true true'], bodies('/words')
      edit('app/app.rb', "    set :limit, 5\n    helpers ReloaderWords\n    def word; 'method'; end\n", "    helpers ReloaderWords\n")
      File.delete("#{@dir}/app/helpers/names.rb")
      assert_equal ['module false false'], bodies('/words')
      edit('lib/reloader_words.rb', "'module'", "'edited'")
      assert_equal ['edited false false'], bodies('/words')
    end

    it 'should load code that reads a text, edited while a locale file goes' do
      require 'i18n'
      texts = I18n.load_path.dup
      I18n.load_path |= [write('config/texts.yml', "en:\n  reloader_word: word\n")]
      write('app/locale/more.yml', "en:\n  reloader_more: more\n")
      write('app/controllers/word.rb', "ReloaderShop::App.get(I18n.t(:reloader_word, locale: :en).to_sym) { ReloaderOrder.new.label }\n")
      start
      assert_equal 200, visit('/word').status
      File.delete("#{@dir}/app/locale/more.yml")
      I18n.reload! # as each application does that sets up its texts
      edit('models/reloader_order.rb', 'def label', "def label\n    return 'new'")
      assert_equal 'new', visit('/word').body
    ensure
      I18n.load_path = texts
    end

    it 'should find the texts of a new locale file, and drop those of a deleted one' do
      write('app/locale/en.yml', "en:\n  reloader_word: old\n")
      write('app/controllers/words.rb', "ReloaderShop::App.get(:words) { %i[reloader_word reloader_more].map { |key| I18n.t(key, default: 'none') }.join(' ') }\n")
      start
      assert_equal ['old none'], bodies('/words')
      write('app/locale/more.yml', "en:\n  reloader_more: more\n")
      assert_equal ['old more'], bodies('/words')
      File.delete("#{@dir}/app/locale/more.yml")
      assert_equal ['old none'], bodies('/words')
    end

    it 'should read the edited texts of a gem, given as special files' do
      gem_dir = Dir.mktmpdir('reloader-gem')
      texts = "#{gem_dir}/en.yml"
      special_files = Padrino::Reloader.special_files
      File.write(texts, "en:\n  reloader_word: old\n")
      write('app/controllers/words.rb', "ReloaderShop::App.get(:words) { I18n.t(:reloader_word) }\n")
      I18n.load_path |= [texts]
      write('config/settings.yml', "- not a text\n")
      Padrino::Reloader.special_files = [texts, "#{@dir}/config/settings.yml"]
      start
      assert_equal %w[old], bodies('/words')
      File.write(texts, "en:\n  reloader_word: new\n")
      File.utime(@clock + 5, @clock + 5, texts)
      assert_equal %w[new], bodies('/words')
      refute changed?
      File.write(texts, "en:\n  reloader_word: newer\n")
      File.utime(@clock + 9, @clock + 9, texts)
      edit_order
      assert_equal %w[newer], bodies('/words')
      refute changed?
      assert_equal %w[new], bodies('/order')
      refute_includes I18n.load_path, "#{@dir}/config/settings.yml"
    ensure
      Padrino::Reloader.special_files = special_files
      FileUtils.rm_rf(gem_dir)
    end

    it 'should reload an application on each edit while reloading is disabled elsewhere' do
      enabled = Padrino::Reloader.instance_variable_get(:@enabled)
      Padrino::Reloader.enabled = false
      edit('config/apps.rb', "to('/')", "to('/')\nReloaderShop::App.get('/apps') { 'apps' }\nPadrino.after_load { ReloaderRuns << 1 }")
      write('app/support/word.rb', "module ReloaderWord\n  WORD = 'one'\nend\n")
      write('app/controllers/word.rb', "require_relative '../support/word'\nReloaderShop::App.get(:word) { ReloaderWord::WORD }\n")
      start
      %w[one two three].each_cons(2) do |from, to|
        edit('app/support/word.rb', from, to)
        assert_equal [to, 'apps'], bodies('/word', '/apps')
        edit('app/app.rb', "true\n", "true\n\n")
        assert_equal [to, 'apps'], bodies('/word', '/apps')
      end
      ReloaderRuns.clear
      Padrino.after_load.each(&:call)
      assert_equal [1], ReloaderRuns, 'the block of config/apps.rb is there twice'
    ensure
      Padrino::Reloader.enabled = enabled
    end

    it 'should keep what Padrino.configure_apps sets while reloading is disabled elsewhere' do
      enabled = Padrino::Reloader.instance_variable_get(:@enabled)
      Padrino::Reloader.enabled = false
      write('app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n    get(:mark) { settings.mark + 'one' }\n  end\nend\n")
      write('config/apps.rb', "Padrino.configure_apps { set :reload, true; set :mark, 'set ' }\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      assert_equal ['set one', 'old'], bodies('/mark', '/order')
      edit('app/controllers/order.rb', '.label', ".label + '!'")
      assert_equal ['set one', 'old!'], bodies('/mark', '/order')
      edit('app/app.rb', "'one'", "'two'")
      assert_equal ['set two', 'old!'], bodies('/mark', '/order')
      edit('app/controllers/order.rb', "'!'", "'?'")
      assert_equal ['set two', 'old?'], bodies('/mark', '/order')
    ensure
      Padrino::Reloader.enabled = enabled
    end

    it 'should run the middleware of Padrino.use as edited, once' do
      write('lib/reloader_mark.rb', <<-RUBY)
        ReloaderMark = Struct.new(:app) do
          def call(env)
            status, headers, body = app.call(env)
            [status, headers.merge('x-mark' => headers['x-mark'].to_s + 'old'), body]
          end
        end
      RUBY
      write('config/apps.rb', "#{File.read("#{@dir}/config/apps.rb")}Padrino.use ReloaderMark\n")
      start
      edit('lib/reloader_mark.rb', 'old', 'new')
      assert_equal 'new', visit('/order').headers['x-mark']
    end

    it 'should reload a mounted Sinatra application, whose file is given without its extension' do
      write('api/api.rb', "class ReloaderApi < Sinatra::Base\n  get('/order') { \"api old \#{ReloaderOrder.new.label}\" }\nend\n")
      write('config/apps.rb', "Padrino.mount('ReloaderApi', app_file: '#{@dir}/api/api').to('/api')\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      edit_order
      assert_equal ['api old new'], bodies('/api/order')
      edit('api/api.rb', 'api old', 'api new')
      assert_equal ['api new new'], bodies('/api/order')
      edit('models/reloader_order.rb', 'def label', 'raise IOError; def label')
      capture_io { assert_raises(IOError) { visit('/api/order') } }
      edit('models/reloader_order.rb', 'raise IOError; ', '')
      assert_equal ['api new new'], bodies('/api/order')
      edit('config/apps.rb', '/api/api', '/app/../api/api.rb')
      assert_equal ['api new new'], bodies('/api/order')
      refute changed?
      write('api/routes.rb', "ReloaderApi.get('/new') { 'one' }\n")
      assert_equal ['one', 'api new new'], bodies('/api/new', '/api/order')
      edit('api/routes.rb', 'one', 'two')
      assert_equal ['two', 'api new new'], bodies('/api/new', '/api/order')
    end

    it 'should take an application in a module without a name for the one that answers' do
      app = Module.new.const_set(:App, Class.new(Padrino::Application))
      assert_same app, Padrino::Reloader.current(app)
    end

    it 'should show the error of an edit for a mounted class with a call of its own' do
      write('api/api.rb', "class ReloaderApi\n  def self.reload; end\n  def self.call(_env) [200, {}, ['api']]; end\nend\n")
      write('config/apps.rb', "Padrino.mount('ReloaderApi', app_file: '#{@dir}/api/api.rb').to('/api')\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      2.times do
        assert_equal %w[api], bodies('/api/')
        write('lib/reloader_word.rb', "raise IOError\n")
        capture_io { assert_raises(IOError) { visit('/api/') } }
        write('lib/reloader_word.rb', '')
      end
    end

    it 'should answer with the page of the error in development for a Sinatra application, whatever error it is' do
      write('api/api.rb', "class ReloaderApi < Sinatra::Base\n  get('/') { 'api' }\nend\n")
      write('config/apps.rb', "Padrino.mount('ReloaderApi', app_file: '#{@dir}/api/api.rb').to('/api')\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      write('lib/reloader_word.rb', "end\n")
      answer = Padrino.stub(:env, :development) { visit('/api/') }
      assert_equal 500, answer.status
      assert_includes answer.body, 'lib/reloader_word.rb'
      write('lib/reloader_word.rb', '')
      assert_equal %w[api], bodies('/api/')
    end

    it 'should stop the start when the file that mounts an application comes ahead of the one that defines it' do
      write('lib/reloader_a.rb', "Padrino.mount('ReloaderApi').to('/api')\n")
      write('lib/shop/reloader_api.rb', "class ReloaderApi < Padrino::Application\n  set :reload, true\nend\n")
      capture_io { assert_match(/'ReloaderApi'/, assert_raises(Padrino::Mounter::MounterException) { boot }.message) }
    end

    it 'should answer with the new classes when a server holds the class of the application' do
      show_exceptions
      boot
      app = ReloaderShop::App
      assert_equal 'old', visit('/order', app).body
      edit_order
      assert_equal 'new', visit('/order', app).body
      edit('app/controllers/order.rb', '.label }', '.label * 2 }')
      assert_equal 'newnew', visit('/order', app).body
      edit('app/controllers/order.rb', 'ReloaderShop', "raise IOError\nReloaderShop")
      capture_io { 2.times { assert_includes heading(visit('/order', app)), 'IOError' } }
      edit('app/controllers/order.rb', "raise IOError\n", '')
      assert_equal 'newnew', visit('/order', app).body
    end

    it 'should leave nothing of the project with an old class, whichever file is edited' do
      write('app/app.rb', <<-RUBY)
        class ReloaderShop::App < Padrino::Application
          set :reload, true
          get(:line) { ReloaderShop::App::Line.label }
          get(:paid) { pay }
          get(:kept) { ReloaderDesk.app.equal?(settings).to_s }
        end
      RUBY
      write('app/lib/line.rb', <<-RUBY)
        class ReloaderShop::App
          Late = Class.new(ReloaderLate)
          class Line; def self.label; 'line'; end; end
          helpers { def pay; ReloaderOrder.new.pay; end }
        end
      RUBY
      write('app/services/pay.rb', "class ReloaderLate < StandardError; end\nclass ReloaderPay; def go; 'old'; end; end\n")
      write('models/reloader_order.rb', <<-RUBY)
        require '#{@dir}/app/services/pay'
        class ReloaderOrder
          PAY = ReloaderPay.new
          def pay; raise ReloaderShop::App::Late; rescue ReloaderLate; PAY.go; end
          def label; 'old'; end
        end
      RUBY
      write('lib/reloader_shop.rb', "module ReloaderShop; end\nclass ReloaderDesk\n  def self.app; @app ||= ReloaderShop::App; end\nend\n")
      start
      assert_equal %w[line old true], bodies('/line', '/paid', '/kept')
      edit('app/controllers/order.rb', '.label }', '.label * 2 }')
      assert_equal %w[oldold line old true], bodies('/order', '/line', '/paid', '/kept')
      edit('app/services/pay.rb', "'old'", "'new'")
      assert_equal %w[line new true], bodies('/line', '/paid', '/kept')
    end

    it 'should load a class again that a request required, with a part that opens it again' do
      write('services/rate.rb', "class ReloaderRate < Struct.new(:amount)\n  require_relative 'rate/word'\nend\n")
      write('services/rate/word.rb', "class ReloaderRate\n  def self.word; 'old'; end\nend\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require '#{@dir}/services/rate'; ReloaderRate.word }\n")
      start
      assert_equal %w[old], bodies('/rate')
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal %w[old], bodies('/rate')
      edit('services/rate/word.rb', 'old', 'edited')
      assert_equal %w[edited], bodies('/rate')
    end

    it 'should find what a line that runs once needs, when its file is required ahead, or its folder excluded or listed' do
      root = Padrino::Reloader.exclude.dup
      { 'Ahead' => "require '#{@dir}/services/ahead'\n", 'Excluded' => "Padrino::Reloader.exclude << '#{@dir}/services/excluded'\n",
        'Listed' => "Padrino.dependency_paths << '#{@dir}/services/listed/*.rb'\n" }.each do |name, line|
        file = "services/#{"#{name.downcase}/" unless name == 'Ahead'}#{name.downcase}"
        write("#{file}.rb", "class Reloader#{name}; def self.label; '#{name}' + ReloaderOrder.new.label; end; end\n")
        write("config/#{name.downcase}.rb", "#{line}module ReloaderPrinter; def self.#{name.downcase}; @#{name.downcase} ||= require('#{@dir}/#{file}') || true; Reloader#{name}.label; end; end\n")
      end
      write('app/controllers/pdf.rb', "ReloaderShop::App.get(:pdf) { [ReloaderPrinter.ahead, ReloaderPrinter.excluded, ReloaderPrinter.listed].join(' ') }\n")
      in_project { %w[ahead excluded listed].each { |name| require "#{@dir}/config/#{name}" } }
      start
      assert_equal ['Aheadold Excludedold Listedold'], bodies('/pdf')
      edit_order
      assert_equal ['Aheadnew Excludednew Listednew'], bodies('/pdf')
      edit('services/listed/listed.rb', "'Listed'", "'Edited'")
      assert_equal ['Aheadnew Excludednew Editednew'], bodies('/pdf')
    ensure
      Padrino::Reloader.exclude.replace(root)
    end

    it 'should run again whatever a request required, with what that keeps' do
      write('services/pdf.rb', "class ReloaderPdf; def self.label; ReloaderOrder.new.label; end; end\n")
      write('config/printer.rb', "module ReloaderPrinter; def self.pdf; @pdf ||= require('#{@dir}/services/pdf'); ReloaderPdf.label; end; end\n")
      write('app/controllers/pdf.rb', "ReloaderShop::App.get(:pdf) { require '#{@dir}/config/printer'; ReloaderPrinter.pdf }\n")
      start
      assert_equal %w[old], bodies('/pdf')
      edit_order
      assert_equal %w[new], bodies('/pdf')
      edit('config/printer.rb', 'ReloaderPdf.label;', "ReloaderPdf.label + '!';")
      assert_equal %w[new!], bodies('/pdf')
    end

    it 'should leave what gems have autoload find alone' do
      Dir.mktmpdir do |gem|
        File.write("#{gem}/reloader_gem.rb", "module ReloaderGem; autoload :Part, '#{gem}/part'; end\n")
        File.write("#{gem}/part.rb", "module ReloaderGem; Part = 'part'; end\n")
        require "#{gem}/reloader_gem"
        write('app/controllers/part.rb', "ReloaderShop::App.get(:part) { ReloaderGem::Part }\n")
        start
        declared = ReloaderGem.const_source_location(:Part)
        assert_equal %w[old], bodies('/order')
        edit_order
        assert_equal %w[new], bodies('/order')
        assert_equal declared, ReloaderGem.const_source_location(:Part)
        assert_equal %w[part], bodies('/part')
      end
    end

    it 'should not mix a class with the one of another file that a request required before' do
      %w[one two].each { |name| write("services/#{name}.rb", "class ReloaderRate < Struct.new(:#{name}); def self.label; members.join; end; end\n") }
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require '#{@dir}/services/one'; ReloaderRate.label }\n")
      start
      assert_equal %w[one], bodies('/rate')
      edit('app/controllers/rate.rb', 'services/one', 'services/two')
      assert_equal %w[two], bodies('/rate')
    end

    ['requires', 'finds with autoload'].each do |how|
      it "should start over with a file that a request #{how} and that raised an error halfway" do
        skip "JRuby can't declare an autoload again once its file failed" if RUBY_ENGINE == 'jruby' && how.include?('autoload')
        write('services/rate.rb', "class ReloaderRate < Struct.new(:amount)\n  oops\n  def self.label; 'rate'; end\nend\n")
        initializer("autoload :ReloaderRate, '#{@dir}/services/rate'\n") unless how == 'requires'
        write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { #{"require '#{@dir}/services/rate'; " if how == 'requires'}ReloaderRate.label }\n")
        start
        2.times { assert_equal :oops, assert_raises(NameError) { visit('/rate') }.name }
        edit('services/rate.rb', "  oops\n", '')
        assert_equal %w[rate old], bodies('/rate', '/order')
      end
    end

    it 'should run a new file once that a hook requires' do
      initializer("Padrino.after_load { Dir['#{@dir}/services/*.rb'].sort.each { |file| require file } }\n")
      start
      assert_equal %w[old], bodies('/order')
      write('services/events.rb', "ReloaderRuns << 'service'\n")
      edit_order
      assert_equal %w[new], bodies('/order')
      edit_order('new', 'newer')
      assert_equal %w[newer], bodies('/order')
      assert_equal %w[service], ReloaderRuns
    end

    it 'should see each edit of a new file that a request requires, when a hook requires its folder' do
      initializer("Padrino.after_load { Dir['#{@dir}/services/*.rb'].sort.each { |file| require file } }\n")
      write('app/controllers/bill.rb', "ReloaderShop::App.get(:bill) { require '#{@dir}/services/bill'; ReloaderBill.label }\n")
      start
      assert_equal %w[old], bodies('/order')
      write('services/bill.rb', "module ReloaderBill; def self.label; '1'; end; end\n")
      assert_equal %w[1], bodies('/bill')
      edit('services/bill.rb', '1', '2')
      assert_equal %w[2], bodies('/bill')
      edit('services/bill.rb', '2', '3')
      assert_equal %w[3], bodies('/bill')
    end

    { 'a new initializer' => 'config/initializers/events.rb', 'a new file of lib' => 'lib/reloader_events.rb' }.each do |what, path|
      it "should run a file of config once that #{what} requires while the server runs" do
        @paths.unshift("#{@dir}/config/initializers/*.rb")
        start
        assert_equal %w[old], bodies('/order')
        write('config/events.rb', "ReloaderRuns << 'config'\n")
        write(path, "require '#{@dir}/config/events'\n")
        edit_order
        assert_equal %w[new], bodies('/order')
        edit_order('new', 'newer')
        assert_equal %w[newer], bodies('/order')
        assert_equal %w[config], ReloaderRuns
      end

      it "should run a file outside config that #{what} requires while the server runs as often as it runs that one" do
        @paths.unshift("#{@dir}/config/initializers/*.rb")
        start
        assert_equal %w[old], bodies('/order')
        write('services/events.rb', "ReloaderRuns << 'service'\n")
        write(path, "require '#{@dir}/services/events'\n")
        edit_order
        assert_equal %w[new], bodies('/order')
        edit_order('new', 'newer')
        assert_equal %w[newer], bodies('/order')
        # As after a restart: the file of lib loads again, and what it requires.
        assert_equal ['service'] * (what =~ /lib/ ? 2 : 1), ReloaderRuns
      end

      it "should run a file of config once that #{what} requires in a reload that fails" do
        @paths.unshift("#{@dir}/config/initializers/*.rb")
        start
        assert_equal %w[old], bodies('/order')
        write('config/events.rb', "ReloaderRuns << 'config'\n")
        write(path, "require '#{@dir}/config/events'\n")
        write('models/reloader_broken.rb', "class ReloaderBroken; oops; end\n")
        edit_order
        assert_raises(NameError) { visit('/order') }
        edit('models/reloader_broken.rb', 'oops; ', '')
        assert_equal %w[new], bodies('/order')
        edit_order('new', 'newer')
        assert_equal %w[newer], bodies('/order')
        assert_equal %w[config], ReloaderRuns
      end
    end

    it 'should start over with a class that such a file left, and that inherits from one of the project' do
      write('services/document.rb', "class ReloaderDocument; end\n")
      write('config/invoice.rb', "class ReloaderInvoice < ReloaderDocument; oops; end\n")
      write('app/controllers/invoice.rb', "ReloaderShop::App.get(:invoice) { require '#{@dir}/services/document'; require '#{@dir}/config/invoice'; ReloaderInvoice.name }\n")
      start
      3.times { assert_equal :oops, assert_raises(NameError) { visit('/invoice') }.name }
      edit('config/invoice.rb', 'oops; ', '')
      assert_equal %w[ReloaderInvoice], bodies('/invoice')
    end

    it 'should start over with a file of config that a request requires and that raised an error halfway' do
      write('config/rate.rb', "class ReloaderRate < Struct.new(:amount)\n  LABEL = 'rate'\nend\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require '#{@dir}/config/rate'; ReloaderRate::LABEL }\n")
      start
      assert_equal %w[rate], bodies('/rate')
      edit('config/rate.rb', 'LABEL', "oops\n  LABEL")
      2.times { assert_equal :oops, assert_raises(NameError) { visit('/rate') }.name }
      edit('config/rate.rb', "oops\n  LABEL = 'rate'", "LABEL = 'new'")
      assert_equal %w[new old], bodies('/rate', '/order')
    end

    it 'should start over with a file that raised an error halfway, also when a mounted Sinatra application shows its own page' do
      write('services/rate.rb', "class ReloaderRate < Struct.new(:amount)\n  oops\n  def self.label; 'rate'; end\nend\n")
      write('lib/reloader_gem.rb', "class ReloaderGem < Sinatra::Base\n  set :show_exceptions, false\n  set :raise_errors, false\n  set :host_authorization, {}\n" \
                                   "  error { 'sorry' }\n  get('/rate') { require '#{@dir}/services/rate'; ReloaderRate.label }\nend\n")
      write('config/apps.rb', "Padrino.mount('ReloaderGem').to('/gem')\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      assert_equal 'sorry', visit('/gem/rate').body
      edit('services/rate.rb', "  oops\n", '')
      assert_equal 'rate', visit('/gem/rate').body
    end

    it 'should not load the code again after an ordinary error of a request, whichever file started the server' do
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { oops }\n")
      write('server.rb', "RELOADER_VISIT.call\n")
      start
      assert_equal %w[old], bodies('/order')
      loads = Padrino::Reloader.loads
      Object.const_set(:RELOADER_VISIT, -> { assert_raises(NameError) { visit('/rate') } })
      2.times { load "#{@dir}/server.rb" }
      assert_equal %w[old], bodies('/order')
      assert_equal loads, Padrino::Reloader.loads
    ensure
      Object.send(:remove_const, :RELOADER_VISIT)
    end

    %w[services config].each do |folder|
      it "should load the file of #{folder} again that one of an excluded folder required during a request" do
        write("#{folder}/pdf.rb", "class ReloaderPdf; def self.label; 'pdf'; end; end\n")
        write('steady/billing.rb', "require '#{@dir}/#{folder}/pdf'\nmodule ReloaderBilling; def self.label; ReloaderPdf.label + ReloaderOrder.new.label; end; end\n")
        write('config/boot.rb', "Padrino::Reloader.exclude << '#{@dir}/steady'\n")
        load "#{@dir}/config/boot.rb"
        write('app/controllers/billing.rb', "ReloaderShop::App.get(:billing) { require '#{@dir}/steady/billing'; ReloaderBilling.label }\n")
        start
        assert_equal %w[pdfold], bodies('/billing')
        edit_order
        assert_equal %w[pdfnew], bodies('/billing')
        edit("#{folder}/pdf.rb", "'pdf'", "'PDF'")
        assert_equal %w[PDFnew], bodies('/billing')
        edit('models/reloader_order.rb', 'new', 'newer')
        assert_equal %w[PDFnewer], bodies('/billing')
      ensure
        Padrino::Reloader.exclude.delete("#{@dir}/steady")
        Object.send(:remove_const, :ReloaderBilling)
      end
    end

    it 'should load what a request required again when a deleted part of that comes back as it was' do
      Padrino::Reloader.exclude << "#{@dir}/steady"
      write('steady/billing.rb', "module ReloaderBilling; def self.label; ReloaderInvoice.label; end; end\n")
      write('services/line.rb', "module ReloaderLine; LINE = 'line'; end\n")
      write('services/invoice/note.rb', "class ReloaderInvoice\n  NOTE = 'note'\nend\n")
      write('services/invoice.rb', <<-RUBY)
        require '#{@dir}/services/line'
        class ReloaderInvoice < ReloaderOrder
          include ReloaderLine
          require '#{@dir}/services/invoice/note'
          def self.label; LINE + NOTE; end
        end
      RUBY
      write('app/controllers/billing.rb', "ReloaderShop::App.get(:billing) { require '#{@dir}/services/invoice'; require '#{@dir}/steady/billing'; ReloaderBilling.label }\n")
      start
      assert_equal %w[linenote], bodies('/billing')
      line = "#{@dir}/services/line.rb"
      File.rename(line, "#{line}.away")
      assert_raises(LoadError) { bodies('/billing') }
      assert_equal %w[old], bodies('/order')
      File.rename("#{line}.away", line)
      assert_equal %w[linenote old], bodies('/billing', '/order')
    ensure
      Padrino::Reloader.exclude.delete("#{@dir}/steady")
      Object.send(:remove_const, :ReloaderBilling)
    end

    it 'should load what a page required as a request finds the application, once it needed an excluded file' do
      write('app/locale/en.yml', "en:\n  reloader_word: hello\n")
      write('config/initializers/key.rb', "Padrino::Reloader.exclude << '#{@dir}/steady'\nPadrino.after_load { $reloader_key = 'key' }\n")
      write('models/key.rb', "$reloader_key = nil\n")
      write('services/client.rb', "class ReloaderClient; NAMES = [$reloader_key, I18n.t(:reloader_word)].join(' '); end\n")
      write('services/link.rb', "class ReloaderLink; HOME = ReloaderShop::App.url(:home); end\n")
      write('steady/billing.rb', "require '#{@dir}/services/link'\nmodule ReloaderBilling; def self.link; ReloaderLink::HOME; end; end\n")
      write('app/controllers/client.rb', <<-RUBY)
        ReloaderShop::App.get(:home, map: '/start') { '' }
        ReloaderShop::App.get(:client) { require '#{@dir}/services/client'; ReloaderClient::NAMES }
        ReloaderShop::App.get(:link) { require '#{@dir}/steady/billing'; ReloaderBilling.link }
      RUBY
      @paths.unshift("#{@dir}/config/initializers/*.rb")
      start
      assert_equal ['key hello', '/start'], bodies('/client', '/link')
      %w[old new newer].each_cons(2) do |from, to|
        edit_order(from, to)
        assert_equal ['key hello', '/start', to], bodies('/client', '/link', '/order')
      end
    ensure
      $reloader_key = nil
      Padrino::Reloader.exclude.delete("#{@dir}/steady")
      Object.send(:remove_const, :ReloaderBilling) if Object.const_defined?(:ReloaderBilling)
    end

    ['', ' < Struct.new(:total)'].each do |superclass|
      it "should load what an excluded file brought to a file of lib ahead of that one, once: class ReloaderInvoice#{superclass}" do
        write('config/initializers/exclude.rb', "Padrino::Reloader.exclude << '#{@dir}/steady'\n")
        write('services/invoice.rb', "class ReloaderInvoice#{superclass}; def self.label; 'invoice'; end; end\n")
        write('steady/billing.rb', "require '#{@dir}/services/invoice'\nmodule ReloaderBilling; def self.label; ReloaderInvoice.label; end; end\n")
        write('lib/early.rb', <<-RUBY)
          Padrino.configure_apps { before { @count = @count.to_i + 1 } }
          require '#{@dir}/steady/billing'
          class ReloaderInvoice; def self.label; 'taxed'; end; end
        RUBY
        write('app/controllers/billing.rb', "ReloaderShop::App.get(:billing) { ReloaderBilling.label }\nReloaderShop::App.get(:count) { @count.to_s }\n")
        @paths.unshift("#{@dir}/config/initializers/*.rb")
        start
        assert_equal %w[taxed 1], bodies('/billing', '/count')
        %w[old new newer].each_cons(2) do |from, to|
          edit_order(from, to)
          assert_equal ['taxed', '1', to], bodies('/billing', '/count', '/order')
        end
      ensure
        Padrino::Reloader.exclude.delete("#{@dir}/steady")
        Object.send(:remove_const, :ReloaderBilling) if Object.const_defined?(:ReloaderBilling)
      end
    end

    {
      'a file of config' => 'config/words',
      'one of an excluded folder' => 'steady/words'
    }.each do |what, file|
      it "should load the parts of the application again that it requires ahead of #{what}" do
        Padrino::Reloader.exclude << "#{@dir}/steady"
        write('app/routes/bill.rb', "module ReloaderShop; class App; get(:bill) { name_of('bill') }; end; end\n")
        write('services/names.rb', "ReloaderShop::App.helpers { def name_of(word); word + ReloaderWords::MARK; end }\n")
        write("#{file}.rb", "module ReloaderWords; MARK = '!'; end\n")
        parts = %w[app/routes/bill services/names].push(file).map { |path| "require '#{@dir}/#{path}'\n" }
        write('app/app.rb', File.read("#{@dir}/app/app.rb") + parts.join)
        start
        assert_equal %w[bill!], bodies('/bill')
        edit_order
        assert_equal %w[bill! new], bodies('/bill', '/order')
        edit('app/routes/bill.rb', "'bill'", "'paid'")
        assert_equal %w[paid!], bodies('/bill')
      ensure
        Padrino::Reloader.exclude.delete("#{@dir}/steady")
        Object.send(:remove_const, :ReloaderWords) if Object.const_defined?(:ReloaderWords)
      end
    end

    it 'should load what a file of an excluded folder brings to a controller ahead of a hook that requests the application' do
      Padrino::Reloader.exclude << "#{@dir}/steady"
      write('services/line.rb', "class ReloaderLine; def self.label; 'line'; end; end\n")
      write('steady/billing.rb', "require '#{@dir}/services/line'\nmodule ReloaderBilling; def self.label; ReloaderLine.label; end; end\n")
      write('app/controllers/billing.rb', "require '#{@dir}/steady/billing'\nReloaderShop::App.set :billing, ReloaderBilling.label\nReloaderShop::App.get(:billing) { settings.billing }\n")
      require write('config/boot.rb', "Padrino.after_load { Rack::MockRequest.new(Padrino.application).get('/billing') }\n")
      start
      assert_equal %w[line], bodies('/billing')
      edit('services/line.rb', "'line'", "'item'")
      assert_equal %w[item old], bodies('/billing', '/order')
      edit_order
      assert_equal %w[item new], bodies('/billing', '/order')
    ensure
      Padrino::Reloader.exclude.delete("#{@dir}/steady")
      Object.send(:remove_const, :ReloaderBilling) if Object.const_defined?(:ReloaderBilling)
    end

    it 'should load what requests loaded again with the classes of lib, when one of them loaded a file that stays' do
      Padrino::Reloader.exclude << "#{@dir}/steady"
      write('steady/client.rb', "class ReloaderClient; end\n")
      write('lib/reloader_service.rb', "class ReloaderService; end\nclass ReloaderProblem < StandardError; end\n")
      write('services/charge.rb', "class ReloaderDeclined < ReloaderProblem; end\nclass ReloaderCharge < ReloaderService; def self.run; raise ReloaderDeclined, 'declined'; end; end\n")
      write('services/charge/part.rb', "require '#{@dir}/services/charge'\nclass ReloaderCharge < ReloaderService; PART = 'part'; end\n")
      write('app/controllers/charge.rb', <<-RUBY)
        ReloaderShop::App.controllers do
          get(:client) { require '#{@dir}/steady/client'; ReloaderClient.name }
          get(:charge) { require '#{@dir}/services/charge'; begin; ReloaderCharge.run; rescue ReloaderProblem => e; e.message; end }
          get(:part) { require '#{@dir}/services/charge/part'; ReloaderCharge::PART }
        end
      RUBY
      start
      assert_equal %w[ReloaderClient declined], bodies('/client', '/charge')
      edit_order
      assert_equal %w[declined part new], bodies('/charge', '/part', '/order')
      edit('services/charge.rb', "'declined'", "'refused'")
      assert_equal %w[refused part], bodies('/charge', '/part')
      # It moves to a folder that loads with the project.
      write('lib/charge.rb', File.read("#{@dir}/services/charge.rb"))
      File.delete("#{@dir}/services/charge.rb")
      edit('app/controllers/charge.rb', "require '#{@dir}/services/charge';", '')
      assert_equal %w[new refused], bodies('/order', '/charge')
    ensure
      Padrino::Reloader.exclude.delete("#{@dir}/steady")
      Object.send(:remove_const, :ReloaderClient) if Object.const_defined?(:ReloaderClient)
    end

    {
      'app/controllers/order.rb' => 'a controller',
      'app/app.rb' => "the application's file"
    }.each do |file, what|
      it "should show the superclass mismatch of #{what} with a class of lib" do
        write('lib/reloader_item.rb', "class ReloaderItem; end\n")
        start
        assert_equal %w[old], bodies('/order')
        source = File.read("#{@dir}/#{file}")
        write(file, "class ReloaderItem < Struct.new(:a); end\n#{source}")
        2.times { assert_match(/superclass mismatch/, assert_raises(TypeError) { visit('/order') }.message) }
        write(file, source)
        assert_equal %w[old], bodies('/order')
      end
    end

    %w[app/controllers/order.rb models/reloader_order.rb config/apps.rb].each do |file|
      it "should let a server build the application again while #{file} is broken, and answer once it is repaired" do
        start
        source = File.read("#{@dir}/#{file}")
        write(file, "end\n#{source}")
        assert_raises(SyntaxError) { visit('/order') }
        front = in_project { Padrino.application }
        2.times { assert_raises(SyntaxError) { visit('/order', front) } }
        assert_equal 500, Padrino.stub(:env, :development) { visit('/order', front).status } if file == 'config/apps.rb'
        write(file, source)
        assert_equal 'old', visit('/order', front).body
        assert_equal %w[old], bodies('/order')
        edit_order
        assert_equal 'new', visit('/order', front).body
      end
    end

    it 'should leave nothing private of a file that waits for another one' do
      start
      write('lib/a.rb', "ReloaderZed\n")
      write('lib/box.rb', "module ReloaderBox\n  class Part; def self.items; @items ||= []; end; items << 1; end\n  private_constant :Part\n  " \
                          "def self.items; Part.items; end\n  ReloaderZed\nend\n")
      write('lib/zed.rb', "class ReloaderZed; end\n")
      assert_equal %w[old], bodies('/order')
      assert_equal [1], ReloaderBox.items
    end

    it 'should leave nothing of a file that waits for another one, in a private module of another file' do
      write('lib/box.rb', "module ReloaderBox\n  module Inner; end\n  private_constant :Inner\n  def self.items; Inner::Part.items; end\nend\n")
      write('models/part.rb', "module ReloaderBox\n  class Inner::Part; def self.items; @items ||= []; end; items << 1; ReloaderZed; end\nend\n")
      write('models/zed.rb', "class ReloaderZed; end\n")
      start
      items = [ReloaderBox.items]
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal [[1], [1]], items << ReloaderBox.items
    end

    it 'should run a file once whose code another one calls while it waits' do
      $reloader_runs = 0
      write('lib/box.rb', "$reloader_runs += 1\nmodule ReloaderBox; def self.add; ReloaderZed.name; end; end\n")
      write('lib/box/part.rb', "require '#{@dir}/lib/box'\nReloaderBox.add\nclass ReloaderPart; end\n")
      write('models/zed.rb', "class ReloaderZed; end\n")
      start
      assert_equal 1, $reloader_runs
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal 2, $reloader_runs
    end

    it 'should run a file once that loads a folder where one waits for another' do
      write('services/part.rb', "class ReloaderPart; ReloaderZed; end\n")
      write('services/zed.rb', "class ReloaderZed; end\n")
      $reloader_runs = 0
      write('lib/box.rb', "$reloader_runs += 1\nclass ReloaderBox; end\nPadrino.require_dependencies('#{@dir}/services/{part,zed}.rb')\nReloaderBox::LOADED = true\n")
      start
      assert_equal 1, $reloader_runs
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal 2, $reloader_runs
    end

    it 'should not go through all modules of the process for each model that waits for a concern' do
      write('models/concerns/reloader_part.rb', "module ReloaderPart; end\n")
      start
      searches = [1, 2, 9].map do |last| # the first one also records the start
        1.upto(last) { |number| write("models/reloader_m#{number}.rb", "class ReloaderM#{number}; include ReloaderPart; end\n") }
        count = 0
        listed = Padrino::Reloader.send(:listed_modules)
        Padrino::Reloader.stub(:listed_modules, -> { (count += 1) && listed }) { visit('/order') }
        count
      end
      assert_equal searches[1], searches[2]
    end

    describe 'when a step of the reload fails without a file that only a request had required' do
      before do
        $reloader_rates = nil
        write('services/invoice.rb', "class ReloaderInvoice; def self.label; 'invoice'; end; end\n")
        write('services/rate.rb', "class ReloaderRate; VALUE = $reloader_rates.fetch(:low); end\n")
        write('steady/billing.rb', "require '#{@dir}/services/invoice'\nmodule ReloaderBilling; def self.label; ReloaderInvoice.label; end; end\n")
        write('steady/rates.rb', "require '#{@dir}/services/rate'\nmodule ReloaderRates; def self.label; ReloaderRate::VALUE; end; end\n")
        write('app/controllers/billing.rb', <<-RUBY)
          ReloaderShop::App.get(:billing) { require '#{@dir}/steady/billing'; ReloaderBilling.label }
          ReloaderShop::App.get(:rate) { require '#{@dir}/steady/rates'; ReloaderRates.label }
        RUBY
      end

      after do
        Padrino::Reloader.exclude.delete("#{@dir}/steady")
        %i[ReloaderBilling ReloaderRates].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
      end

      def start_with(hooks)
        require write('config/boot.rb', "Padrino::Reloader.exclude << '#{@dir}/steady'\n#{hooks}\n")
        start
        assert_equal %w[invoice low], bodies('/billing', '/rate')
      end

      def assert_as_at_a_restart
        Padrino.logger = Logger.new(log = StringIO.new)
        %w[old new newer].each_cons(2) do |from, to|
          yield if block_given?
          edit_order(from, to)
          assert_equal [to, 'invoice', 'low'], bodies('/order', '/billing', '/rate')
        end
        refute_match(/ERROR|WARN/, log.string)
      ensure
        Padrino.logger = nil
      end

      rates = "$reloader_rates = { low: 'low' }"
      { 'before_load' => "Padrino.before_load { ReloaderBilling.label if defined?(ReloaderBilling); #{rates} }",
        'after_load' => "Padrino.after_load { #{rates}; ReloaderBilling.label if defined?(ReloaderBilling) }" }.each do |name, hook|
        it "should load it ahead of the hooks of #{name}" do
          start_with(hook)
          assert_as_at_a_restart
        end
      end

      it 'should load each as soon as it can be, for a step that comes later' do
        start_with(<<-RUBY)
          Padrino.before_load { $reloader_rates = {} }
          Padrino.after_load { ReloaderBilling.label if defined?(ReloaderBilling); $reloader_rates = { low: 'low' } }
        RUBY
        write('app/controllers/early.rb', "require '#{@dir}/steady/rates'\nReloaderShop::App.set :early, ReloaderRates.label\n")
        assert_as_at_a_restart
      end

      it 'should show the error of a file that an initializer loads, while an edit leaves out another file' do
        %w[one two].each { |name| write("services/#{name}.rb", "RELOADER_WORD = '#{name}'\n") }
        write('services/job.rb', "class ReloaderJob; end\n")
        write('lib/gate.rb', "require '#{@dir}/services/one'\n")
        write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { RELOADER_WORD }\n")
        write('config/initializers/job.rb', "Padrino.require_dependencies('#{@dir}/services/job.rb')\n")
        @paths.unshift("#{@dir}/config/initializers/*.rb")
        start_with("$reloader_rates = { low: 'low' }")
        assert_equal %w[one], bodies('/word')
        edit('services/job.rb', 'end', 'end; typo')
        edit('lib/gate.rb', 'one', 'two')
        2.times { assert_equal :typo, assert_raises(NameError) { visit('/word') }.name }
        edit('services/job.rb', '; typo', '')
        assert_equal %w[two old invoice], bodies('/word', '/order', '/billing')
      ensure
        Object.send(:remove_const, :RELOADER_WORD) if Object.const_defined?(:RELOADER_WORD)
      end

      describe 'and the file of the application names a class of the project' do
        before do
          edit('app/app.rb', 'class App < Padrino::Application', "class App < Padrino::Application\n    set :box, ReloaderBox::SIZE")
          write('models/reloader_box.rb', "class ReloaderBox; SIZE = 1; end\n")
          start_with("$reloader_rates = { low: 'low' }")
        end

        it 'should load the application once that class comes to use the one that stays' do
          edit('models/reloader_box.rb', '1;', "(require '#{@dir}/steady/billing'; ReloaderBilling.label);")
          assert_equal %w[old invoice], bodies('/order', '/billing')
          assert_equal 'invoice', ReloaderShop::App.box
          edit_order
          assert_equal %w[new invoice], bodies('/order', '/billing')
        end

        it 'should load what could not load ahead of that class, for a controller' do
          edit('services/invoice.rb', 'class ReloaderInvoice;', 'class ReloaderInvoice; SIZE = ReloaderBox::SIZE;')
          loading = "Padrino.require_dependencies('#{@dir}/services/invoice.rb')"
          write('app/controllers/early.rb', "#{loading}\nReloaderShop::App.set :early, ReloaderInvoice.label\n")
          assert_equal %w[old invoice low], bodies('/order', '/billing', '/rate')
          edit('models/reloader_box.rb', '1;', "(require '#{@dir}/steady/rates'; ReloaderRates.label);")
          assert_equal %w[old invoice low], bodies('/order', '/billing', '/rate')
          assert_equal %w[invoice low], [ReloaderShop::App.early, ReloaderShop::App.box]
        end

        it "should show that class's error" do
          Padrino.logger = Logger.new(log = StringIO.new)
          edit('models/reloader_box.rb', 'SIZE', 'typo; SIZE')
          2.times { assert_equal :typo, assert_raises(NameError) { visit('/order') }.name }
          refute_includes log.string, "Couldn't load #{@dir}/app/app.rb"
          Padrino.logger = nil
          edit('models/reloader_box.rb', 'typo; ', '')
          assert_equal %w[old invoice low], bodies('/order', '/billing', '/rate')
        end
      end

      describe 'and a controller requires it, too' do
        before { write('app/controllers/invoice.rb', "require '#{@dir}/services/invoice'\n") }

        it 'should load it ahead of the hooks' do
          start_with("$reloader_rates = { low: 'low' }\nPadrino.after_load { ReloaderBilling.label if defined?(ReloaderBilling) }")
          assert_as_at_a_restart
        end

        %w[lib/early.rb models/early.rb].each do |early|
          it "should load it when #{early} comes to use the one that stays" do
            start_with("$reloader_rates = { low: 'low' }")
            write(early, "require '#{@dir}/steady/billing'\nclass ReloaderEarly; LABEL = ReloaderBilling.label; end\n")
            assert_as_at_a_restart
            assert_equal 'invoice', ReloaderEarly::LABEL
            ['app/controllers/invoice.rb', early].each { |file| write(file, '') }
            assert_equal %w[newer invoice], bodies('/order', '/billing')
            edit('services/invoice.rb', 'class', "raise 'broken'\nclass")
            assert_equal %w[newer], bodies('/order')
          end
        end
      end

      it 'should load it behind the hooks of before_load, for one of after_load that names it' do
        start_with(<<-RUBY)
          $reloader_low = 'lov'
          Padrino.before_load { $reloader_rates = { low: $reloader_low = $reloader_low.succ } }
          Padrino.after_load { ReloaderRates.label if defined?(ReloaderRates) }
        RUBY
        edit_order
        answers = bodies('/order', '/billing', '/rate')
        assert_equal ['new', 'invoice', $reloader_low], answers
      end

      it 'should only miss the class of a file that is gone' do
        start_with("$reloader_rates = { low: 'low' }\nPadrino.after_load { ReloaderBilling.label if defined?(ReloaderBilling) }")
        write('lib/early.rb', "require '#{@dir}/steady/billing'\nReloaderBilling.label\n")
        assert_equal %w[old], bodies('/order')
        File.delete("#{@dir}/services/invoice.rb")
        assert_equal :ReloaderInvoice, assert_raises(NameError) { visit('/order') }.name
      end

      it 'should find the class of a file that comes back, for a file of an application' do
        start_with("$reloader_rates = { low: 'low' }")
        write('app/controllers/early.rb', "require '#{@dir}/steady/billing'\nReloaderInvoice.name\n")
        assert_equal %w[old], bodies('/order')
        code = File.read("#{@dir}/services/invoice.rb")
        File.delete("#{@dir}/services/invoice.rb")
        assert_equal :ReloaderInvoice, assert_raises(NameError) { visit('/order') }.name
        write('services/invoice.rb', code)
        assert_as_at_a_restart
      end

      it 'should leave a file alone that nothing required, whose class has the same name' do
        $reloader_runs = 0
        load write('server.rb', "$reloader_runs += 1\nclass ReloaderServer; def self.ping; end; end\n")
        write('lib/gateway.rb', "module ReloaderGateway; class ReloaderServer; def self.ping; end; end; end\n")
        write('steady/ping.rb', "module ReloaderPing; ReloaderGateway::ReloaderServer.ping; def self.call; ReloaderGateway::ReloaderServer.ping; end; end\n")
        write('lib/zoo.rb', "require '#{@dir}/steady/ping'\nReloaderPing.call\n")
        start_with("$reloader_rates = { low: 'low' }")
        edit('lib/gateway.rb', 'class ReloaderServer', 'class ReloaderOther')
        assert_match(/ReloaderGateway::ReloaderServer/, assert_raises(NameError) { visit('/order') }.message)
        edit('lib/gateway.rb', 'class ReloaderOther', 'class ReloaderServer')
        assert_as_at_a_restart
        assert_equal 1, $reloader_runs
        assert_nil ReloaderServer.ping
      ensure
        %i[ReloaderServer ReloaderPing].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
      end

      it 'should find the class of a file that comes back with the code that uses it, as when a branch changes' do
        write('steady/billing.rb', "autoload :ReloaderInvoice, '#{@dir}/services/invoice.rb'\nmodule ReloaderBilling; def self.label; ReloaderInvoice.label; end; end\n")
        write('lib/reports.rb', using = "require '#{@dir}/steady/billing'\nmodule ReloaderReports; LABEL = ReloaderBilling.label; end\n")
        start_with("$reloader_rates = { low: 'low' }")
        code = File.read("#{@dir}/services/invoice.rb")
        File.delete("#{@dir}/services/invoice.rb")
        write('lib/reports.rb', "module ReloaderReports; end\n")
        edit_order('old', 'main')
        assert_equal %w[main], bodies('/order')
        write('services/invoice.rb', code)
        write('lib/reports.rb', using)
        edit_order('main', 'old')
        assert_as_at_a_restart
      end

      it 'should find the class of a file that was in another one meanwhile' do
        start_with("$reloader_rates = { low: 'low' }\nPadrino.after_load { ReloaderBilling.label if defined?(ReloaderBilling) }")
        code = File.read("#{@dir}/services/invoice.rb")
        write('services/invoice.rb', "# moved\n")
        write('models/invoice.rb', code)
        assert_equal %w[old], bodies('/order')
        File.delete("#{@dir}/models/invoice.rb")
        write('services/invoice.rb', code)
        assert_as_at_a_restart
      end

      it 'should find the method that a file adds to a class of the project when that file comes back' do
        write('services/tax.rb', code = "class ReloaderOrder; private def tax; 'tax'; end; end\n")
        write('steady/totals.rb', "require '#{@dir}/services/tax'\nmodule ReloaderTotals; def self.tax; ReloaderOrder.new.send(:tax); end; end\n")
        write('app/controllers/tax.rb', "ReloaderShop::App.get(:tax) { require '#{@dir}/steady/totals'; ReloaderTotals.tax }\n")
        start_with("$reloader_rates = { low: 'low' }")
        assert_equal %w[tax], bodies('/tax')
        write('services/tax.rb', "# nothing\n")
        assert_equal %w[old], bodies('/order')
        write('services/tax.rb', code)
        write('lib/report.rb', "require '#{@dir}/steady/totals'\nmodule ReloaderReport; TAX = ReloaderTotals.tax; end\n")
        assert_as_at_a_restart
      ensure
        Object.send(:remove_const, :ReloaderTotals) if Object.const_defined?(:ReloaderTotals)
      end

      it 'should load no file that defined the missing method for another class' do
        $reloader_runs = 0
        write('services/tax.rb', "class ReloaderOrder; def tax; 'tax'; end; end\n")
        write('services/import.rb', "$reloader_runs += 1\nclass ReloaderImport; def tax; 'import'; end; end\n")
        write('steady/totals.rb', "require '#{@dir}/services/tax'\nmodule ReloaderTotals; def self.tax; ReloaderOrder.new.tax; end; end\n")
        write('app/controllers/tax.rb', "ReloaderShop::App.get(:tax) { require '#{@dir}/steady/totals'; ReloaderTotals.tax }\n" \
                                         "ReloaderShop::App.get(:import) { load '#{@dir}/services/import.rb'; ReloaderImport.new.tax }\n")
        start_with("$reloader_rates = { low: 'low' }\nPadrino.after_load { ReloaderTotals.tax if defined?(ReloaderTotals) }")
        assert_equal %w[tax import], bodies('/tax', '/import')
        assert_as_at_a_restart
        assert_equal 1, $reloader_runs
      ensure
        Object.send(:remove_const, :ReloaderTotals) if Object.const_defined?(:ReloaderTotals)
      end

      it 'should show the error of the code, not that of a file that failed before and is repaired' do
        start_with("$reloader_rates = { low: 'low' }")
        code = File.read("#{@dir}/services/invoice.rb")
        write('services/invoice.rb', "raise 'broken'\n")
        visit('/order')
        write('services/invoice.rb', code)
        write('lib/reports.rb', "nil.label\n")
        assert_match(/label/, assert_raises(NoMethodError) { visit('/order') }.message)
        File.delete("#{@dir}/lib/reports.rb")
        assert_as_at_a_restart
      end

      it 'should find the constant that the one that stays inherits' do
        write('steady/report.rb', "class ReloaderReportBase; end\nclass ReloaderReport < ReloaderReportBase; def self.label; Line::LABEL; end; end\n")
        write('services/line.rb', "class ReloaderReportBase; class Line; LABEL = 'line'; end; end\n")
        write('app/controllers/report.rb', "ReloaderShop::App.get(:report) { require '#{@dir}/steady/report'; require '#{@dir}/services/line'; ReloaderReport.label }\n")
        start_with("$reloader_rates = { low: 'low' }\nPadrino.after_load { ReloaderReport.label if defined?(ReloaderReport) }")
        assert_equal %w[line], bodies('/report')
        assert_as_at_a_restart
        assert_equal %w[line], bodies('/report')
      ensure
        %i[ReloaderReport ReloaderReportBase].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
      end

      it 'should show the error of code that raises a NameError itself, or calls a number' do
        start_with("$reloader_rates = { low: 'low' }")
        write('lib/reports.rb', "raise NameError, 'mine'\n")
        assert_match(/\Amine$/, assert_raises(NameError) { visit('/order') }.message) # Ruby 3.1 adds the line of code
        write('lib/reports.rb', "1.label\n")
        assert_match(/label/, assert_raises(NoMethodError) { visit('/order') }.message)
      end

      it 'should run the hooks once for an error of theirs in a project without such files' do
        $reloader_runs = 0
        require write('config/boot.rb', "Padrino.after_load { $reloader_runs += 1; ReloaderOrder.new.label }\n")
        start
        assert_equal %w[old], bodies('/order')
        $reloader_runs = 0
        edit('models/reloader_order.rb', 'def label', 'def lable')
        assert_raises(NameError) { visit('/order') }
        assert_equal 1, $reloader_runs
      end

      it 'should load it once the class it inherits is there, which a controller requires, too' do
        write('services/number.rb', "class ReloaderNumber; end\n")
        write('app/controllers/number.rb', "require '#{@dir}/services/number'\n")
        write('services/invoice.rb', "class ReloaderInvoice < ReloaderNumber; def self.label; 'invoice'; end; end\n")
        write('steady/billing.rb', "require '#{@dir}/services/number'\n#{File.read("#{@dir}/steady/billing.rb")}")
        start_with("$reloader_rates = { low: 'low' }")
        write('lib/early.rb', "require '#{@dir}/steady/billing'\nclass ReloaderEarly; LABEL = ReloaderBilling.label; end\n")
        assert_as_at_a_restart
      ensure
        Object.send(:remove_const, :ReloaderNumber) if Object.const_defined?(:ReloaderNumber)
      end

      it 'should load no controller ahead of its application, also one that another requires' do
        edit('config/apps.rb', "app/app.rb'", "app/app.rb', cascade: [404]")
        write('app/controllers/pages.rb', "require '#{@dir}/app/controllers/parts'\n")
        write('app/controllers/parts.rb', "ReloaderShop::App.get(:parts, with: ReloaderShop::App.cascade.map(&:to_s)) { 'parts' }\n")
        start_with("$reloader_rates = { low: 'low' }")
        write('lib/early.rb', "require '#{@dir}/steady/billing'\nclass ReloaderEarly; LABEL = ReloaderBilling.label; end\n")
        assert_as_at_a_restart { assert_equal %w[parts], bodies('/parts/404') }
      end

      it 'should show the typo of code that got further with it' do
        start_with("$reloader_rates = { low: 'low' }")
        write('lib/reloader_early.rb', "require '#{@dir}/steady/billing'\nclass ReloaderEarly; LABEL = ReloaderBilling.label; typo :id; end\n")
        write('models/zlater.rb', "class ReloaderLater < ReloaderEarly; end\n")
        assert_equal :typo, assert_raises(NoMethodError) { visit('/order') }.name
      end

      it 'should show the error of a file that misses its own class' do
        start_with("$reloader_rates = { low: 'low' }")
        write('lib/reloader_early.rb', "ReloaderEarly.new\n")
        assert_equal :ReloaderEarly, assert_raises(NameError) { visit('/order') }.name
      end

      describe 'and one of those opens a class of models' do
        before do
          write('lib/record.rb', "class ReloaderRecord; end\n")
          write('models/reloader_order.rb', "class ReloaderOrder < ReloaderRecord\n  def label; 'old'; end\nend\n")
          write('services/invoice.rb', "class ReloaderInvoice; def self.label; 'invoice'; end; end\nclass ReloaderOrder; def total; 'total'; end; end\n")
          start_with("$reloader_rates = { low: 'low' }")
        end

        it 'should show a typo of the model' do
          edit('models/reloader_order.rb', '  def', "  typo :id\n  def")
          2.times { assert_equal :typo, assert_raises(NoMethodError) { Timeout.timeout(20) { visit('/order') } }.name }
          edit('models/reloader_order.rb', "  typo :id\n", '')
          assert_as_at_a_restart
          assert_equal 'total', ReloaderOrder.new.total
        end

        it 'should show a typo of a class, not what another file misses for it' do
          write('lib/record.rb', "class ReloaderRecord\n  def self.kinds; end\nend\n")
          write('models/zkinds.rb', "module ReloaderKinds; KINDS = ReloaderRecord.kinds; end\n")
          write('services/invoice.rb', "class ReloaderInvoice; def self.label; 'invoice'; end; end\nclass ReloaderRecord; def total; 'total'; end; end\n")
          assert_equal %w[old invoice], bodies('/order', '/billing')
          edit('lib/record.rb', '  def self', "  typo :id\n  def self")
          assert_equal :typo, assert_raises(NoMethodError) { Timeout.timeout(20) { visit('/order') } }.name
        ensure
          Object.send(:remove_const, :ReloaderKinds) if Object.const_defined?(:ReloaderKinds)
        end
      end

      it 'should leave them until last again after a typo that a hook met' do
        $reloader_low = 'low'
        start_with("$reloader_rates = { low: 'low' }\nPadrino.after_load { ReloaderOrder.new.label; $reloader_rates = { low: $reloader_low } }")
        edit('models/reloader_order.rb', 'def label', 'def lable')
        assert_raises(NoMethodError) { visit('/order') }
        $reloader_low = 'late'
        edit('models/reloader_order.rb', 'def lable', 'def label')
        assert_equal %w[old invoice late], bodies('/order', '/billing', '/rate')
      end

      it 'should not say that a file is broken which loaded later, whatever its folder is called' do
        @paths.unshift("#{@dir}/lib/../steps/*.rb")
        write('lib/reloader_word.rb', '')
        write('steps/a.rb', "ReloaderStep\nclass ReloaderFirst; end\n")
        write('steps/b.rb', "class ReloaderStep; end\n")
        write('models/reloader_order.rb', "ReloaderFirst\nraise 'typo'\n")
        Padrino.logger = Logger.new(log = StringIO.new)
        assert_equal('typo', assert_raises(RuntimeError) { boot }.message)
        refute_includes log.string, "Couldn't load"
      ensure
        Padrino.logger = nil
      end

      it 'should not name the files of a load that failed when the next one does' do
        fails = write('steps/a.rb', "ReloaderStep\n")
        @paths.unshift("#{@dir}/steps/*.rb")
        write('models/reloader_order.rb', "raise 'typo'\n")
        capture_io { assert_raises(RuntimeError) { in_project { Padrino.load! } } }
        File.delete(fails)
        Padrino.logger = Logger.new(log = StringIO.new)
        assert_equal('typo', assert_raises(RuntimeError) { in_project { Padrino.load! } }.message)
        refute_includes log.string, "Couldn't load"
      ensure
        Padrino.logger = nil
      end

      it 'should not say that a file is broken which is repaired' do
        write('lib/early.rb', '')
        start_with("$reloader_rates = { low: 'low' }\nrequire '#{@dir}/lib/early'")
        code = File.read("#{@dir}/services/invoice.rb")
        write('services/invoice.rb', "raise 'broken'\n")
        assert_equal %w[old], bodies('/order')
        Padrino.logger = Logger.new(log = StringIO.new)
        write('services/invoice.rb', code)
        write('lib/early.rb', "raise 'typo'\n")
        assert_equal 'typo', assert_raises(RuntimeError) { visit('/order') }.message
        refute_includes log.string, "Couldn't load"
      ensure
        Padrino.logger = nil
      end

      it 'should not let it open the class of a file that still waits' do
        write('models/reloader_order.rb', "class ReloaderOrder < ReloaderRecord; NAME = ReloaderEarly::LABEL; def label; 'old'; end; end\n")
        write('models/early.rb', "module ReloaderEarly; LABEL = 'early'; end\n")
        write('lib/record.rb', "class ReloaderRecord; end\n")
        write('services/total.rb', "class ReloaderOrder; def total; end; end\n")
        write('steady/billing.rb', "require '#{@dir}/services/total'\n#{File.read("#{@dir}/steady/billing.rb")}")
        start_with("$reloader_rates = { low: 'low' }")
        write('models/early.rb', "require '#{@dir}/steady/billing'\nmodule ReloaderEarly; LABEL = ReloaderBilling.label; end\n")
        assert_as_at_a_restart
        assert_respond_to ReloaderOrder.new, :total
      end

      %w[before_load after_load].each do |hook|
        it "should show its own error when a hook of #{hook} names it while it is broken" do
          start_with("$reloader_rates = { low: 'low' }\nPadrino.#{hook} { ReloaderBilling.label if defined?(ReloaderBilling) }")
          edit('services/invoice.rb', 'class', "raise 'broken'\nclass")
          Padrino.logger = Logger.new(log = StringIO.new)
          2.times { assert_equal 'broken', assert_raises(RuntimeError) { visit('/order') }.message }
          refute_includes log.string, "Couldn't load"
          edit('services/invoice.rb', "raise 'broken'\n", '')
          assert_as_at_a_restart
        ensure
          Padrino.logger = nil
        end
      end

      it 'should run the code once for an error that has nothing to do with it' do
        $reloader_runs = []
        start_with("$reloader_rates = { low: 'low' }\nPadrino.before_load { $reloader_runs << :hook }")
        write('lib/early.rb', "$reloader_runs << :lib\nraise 'broken'\n")
        $reloader_runs.clear
        assert_equal 'broken', assert_raises(RuntimeError) { visit('/order') }.message
        assert_equal %i[hook lib], $reloader_runs
      end

      it 'should show the error of code that names a class without a require in a project without files that stay' do
        write('services/other.rb', "class ReloaderOther; end\n")
        write('app/controllers/other.rb', "require '#{@dir}/services/other'\n")
        start
        assert_equal %w[old], bodies('/order')
        write('lib/early.rb', "ReloaderOther\n")
        assert_equal :ReloaderOther, assert_raises(NameError) { visit('/order') }.name
      end

      describe 'and a class that a controller requires, too' do
        before do
          write('services/number.rb', "class ReloaderNumber; end\n")
          write('app/controllers/number.rb', "require '#{@dir}/services/number'\n")
          write('steady/billing.rb', <<-RUBY)
            require '#{@dir}/services/number'
            require '#{@dir}/services/invoice'
            module ReloaderBilling; def self.label; ReloaderNumber.name && ReloaderInvoice.label; end; end
          RUBY
          start_with("$reloader_rates = { low: 'low' }")
        end

        after { Object.send(:remove_const, :ReloaderNumber) if Object.const_defined?(:ReloaderNumber) }

        it 'should load both for code that names one ahead of the file that stays' do
          write('lib/early.rb', "require '#{@dir}/steady/billing'\nclass ReloaderEarly < ReloaderInvoice; LABEL = ReloaderBilling.label; end\n")
          assert_as_at_a_restart
        end

        it 'should load it for code that inherits from it' do
          write('models/early.rb', "require '#{@dir}/steady/billing'\nclass ReloaderEarly < ReloaderNumber; end\n")
          assert_as_at_a_restart
        end
      end

      it 'should start with the error of a model in a project where config/boot.rb requires a file that stays' do
        write('models/early.rb', "ReloaderNowhere\n")
        error = assert_raises(NameError) { start_with("require '#{@dir}/steady/billing'") }
        assert_equal 'uninitialized constant ReloaderNowhere', error.message.lines.first.chomp
      end

      it 'should show the error of a method that an instance or a class without a name misses, or one that names nothing' do
        write('services/invoice.rb', "class ReloaderInvoice; def self.label; 'invoice'; end; end\nclass ReloaderOrder; def total; 'total'; end; end\n")
        write('models/zearly.rb', '')
        start_with("$reloader_rates = { low: 'low' }")
        write('models/zearly.rb', "ReloaderOrder.new.label\n")
        edit('models/reloader_order.rb', 'def label', "typo :id\ndef label")
        assert_equal :typo, assert_raises(NoMethodError) { visit('/order') }.name
        edit('models/reloader_order.rb', "typo :id\n", '')
        assert_equal %w[old invoice], bodies('/order', '/billing')
        write('models/zearly.rb', "Class.new.new.typo\n")
        assert_equal :typo, assert_raises(NoMethodError) { visit('/order') }.name
        write('models/zearly.rb', "raise NameError, 'its own'\n")
        assert_match(/\Aits own$/, assert_raises(NameError) { visit('/order') }.message)
      end

      it 'should load none of them itself at the start, where it could not tell which run again' do
        write('lib/early.rb', "require '#{@dir}/steady/paid'\nclass ReloaderEarly; LABEL = ReloaderPaid.label; end\n")
        write('models/late.rb', "class ReloaderLate; end\n")
        write('services/part.rb', "class ReloaderPart < ReloaderLate; end\n")
        write('steady/paid.rb', <<-RUBY)
          require '#{@dir}/services/invoice'
          module ReloaderPaid; def self.label; require '#{@dir}/services/part'; ReloaderPart.name && ReloaderInvoice.label; end; end
        RUBY
        assert_equal :ReloaderInvoice, assert_raises(NameError) { start_with("$reloader_rates = { low: 'low' }") }.name
      ensure
        %i[ReloaderPaid ReloaderPart].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
      end

      it 'should still run one again that a hook required ahead of them' do
        write('models/amount.rb', "class ReloaderAmount; end\n")
        write('services/label.rb', "class ReloaderAmount; def self.label; 'label'; end; end\n")
        write('app/controllers/label.rb', "require '#{@dir}/services/label'\n")
        write('steady/billing.rb', <<-RUBY)
          require '#{@dir}/services/invoice'
          module ReloaderBilling; def self.label; require '#{@dir}/services/label'; ReloaderInvoice.label.tap { ReloaderAmount.label }; end; end
        RUBY
        start_with("$reloader_rates = { low: 'low' }\nPadrino.after_load { ReloaderBilling.label if defined?(ReloaderBilling) }")
        %w[old new newer].each_cons(2) do |from, to|
          edit_order(from, to)
          assert_equal [to, 'invoice'], bodies('/order', '/billing')
          edit('services/invoice.rb', "'invoice'", "'invoice' ")
          assert_equal [to, 'invoice'], bodies('/order', '/billing')
        end
      ensure
        Object.send(:remove_const, :ReloaderAmount) if Object.const_defined?(:ReloaderAmount)
      end

      it 'should load it for a file of a folder that config/boot.rb loads itself, which a controller needs' do
        write('extra/early.rb', "class ReloaderEarly; LABEL = 'early'; end\n")
        write('app/controllers/early.rb', "ReloaderShop::App.get(:early) { ReloaderEarly::LABEL }\n")
        require write('config/boot.rb', "Padrino::Reloader.exclude << '#{@dir}/steady'\n$reloader_rates = { low: 'low' }\n")
        boot
        Padrino.require_dependencies("#{@dir}/extra/*.rb")
        in_project { @front = Padrino.application }
        assert_equal %w[early invoice low], bodies('/early', '/billing', '/rate')
        write('app/controllers/early.rb', "label = ReloaderEarly::LABEL\nReloaderShop::App.get(:early) { label }\n")
        write('extra/early.rb', "require '#{@dir}/steady/billing'\nclass ReloaderEarly; LABEL = ReloaderBilling.label; end\n")
        assert_as_at_a_restart { assert_equal %w[invoice], bodies('/early') }
      end

      it 'should show the error of the file whose own constant is missing, not of one with a constant of that name' do
        write('models/early.rb', "class ReloaderEarly\n  KINDS = %w[old]\n  FIRST = KINDS.first\n  class Error < StandardError; end\n  FAILURE = Error.new\nend\n")
        write('models/zlate.rb', "class ReloaderLate < ReloaderEarly\n  KINDS = %w[late]\n  class Error < StandardError; end\nend\n")
        start
        assert_equal %w[old], bodies('/order')
        [['KINDS ', 'SORTS '], ['class Error', 'class Failure']].each do |from, to|
          edit('models/early.rb', from, to)
          error = assert_raises(NameError) { visit('/order') }
          assert_equal ReloaderEarly.name, error.receiver.name if Object.const_defined?(:ReloaderEarly)
          assert_includes %i[KINDS Error], error.name
          edit('models/early.rb', to, from)
          assert_equal %w[old], bodies('/order')
        end
      ensure
        %i[ReloaderEarly ReloaderLate].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
      end

      it 'should show the error of code, not of a file that waited for it and loaded since' do
        write('lib/amount.rb', "class ReloaderAmount; def self.zero; 0; end; end\n")
        write('models/reloader_order.rb', "class ReloaderOrder; ZERO = ReloaderAmount.zero; def label; 'old'; end; end\n")
        write('services/invoice.rb', "class ReloaderInvoice < ReloaderOrder; def self.label; 'invoice'; end; end\n")
        write('app/controllers/invoice.rb', "require '#{@dir}/services/invoice'\n")
        write('steady/billing.rb', <<-RUBY)
          require '#{@dir}/services/rate'
          module ReloaderBilling; def self.label; require '#{@dir}/services/invoice'; ReloaderInvoice.label; end; def self.zero; ReloaderRate.name; end; end
        RUBY
        start_with("$reloader_rates = { low: 'low' }")
        edit('lib/amount.rb', 'class ReloaderAmount;', "require '#{@dir}/steady/billing'\nclass ReloaderAmount; ReloaderBilling.zero;")
        assert_equal %w[old invoice], bodies('/order', '/billing')
        write('app/controllers/invoice.rb', "require '#{@dir}/services/invoice'\nReloaderInvoice.lable\n")
        assert_equal :lable, assert_raises(NoMethodError) { visit('/order') }.name
      ensure
        Object.send(:remove_const, :ReloaderAmount) if Object.const_defined?(:ReloaderAmount)
      end

      ['', "\nPadrino.after_load { ReloaderBilling.total if defined?(ReloaderBilling) }"].each do |hook|
        it "should log the error of one that adds a method, when code that calls it #{hook.empty? ? 'as it loads' : 'in a hook'} shows only that" do
          write('services/invoice.rb', "class ReloaderInvoice; def self.label; 'invoice'; end; end\nclass ReloaderOrder; def self.total; 5; end; end\n")
          write('steady/billing.rb', <<-RUBY)
            require '#{@dir}/services/invoice'
            module ReloaderBilling; def self.label; ReloaderInvoice.label; end; def self.total; ReloaderOrder.total; end; end
          RUBY
          start_with("$reloader_rates = { low: 'low' }#{hook}")
          write('models/zreport.rb', "require '#{@dir}/steady/billing'\nReloaderBilling.total\n") if hook.empty?
          assert_equal %w[old invoice], bodies('/order', '/billing')
          edit('services/invoice.rb', 'class ReloaderInvoice', "typo :id\nclass ReloaderInvoice")
          Padrino.logger = Logger.new(log = StringIO.new)
          assert_equal :total, assert_raises(NoMethodError) { visit('/order') }.name
          assert_equal 1, log.string.scan(%r{Couldn't load .*services/invoice.rb: undefined method .typo}).size
          Padrino.logger = nil
          edit('services/invoice.rb', "typo :id\n", '')
          assert_equal %w[old invoice], bodies('/order', '/billing')
        ensure
          Padrino.logger = nil
        end
      end

      it 'should log that one misses a class which was renamed or whose file is gone' do
        write('models/amount.rb', "class ReloaderAmount; end\n")
        write('services/invoice.rb', "class ReloaderInvoice; AMOUNT = ReloaderAmount; def self.label; 'invoice'; end; end\n")
        start_with("$reloader_rates = { low: 'low' }")
        [-> { edit('models/amount.rb', 'ReloaderAmount', 'ReloaderSum') }, -> { File.delete("#{@dir}/models/amount.rb") }].each do |change|
          write('models/amount.rb', "class ReloaderAmount; end\n")
          assert_equal %w[old invoice], bodies('/order', '/billing')
          change.call
          Padrino.logger = Logger.new(log = StringIO.new)
          assert_equal %w[old], bodies('/order')
          assert_match(%r{Couldn't load .*services/invoice.rb: uninitialized constant ReloaderInvoice::ReloaderAmount}, log.string)
          Padrino.logger = nil
        end
      ensure
        Padrino.logger = nil
        %i[ReloaderAmount ReloaderSum].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
      end

      it 'should show the error behind the one of a file that waits for a class in a module' do
        write('lib/pricing.rb', "module ReloaderMoney; class Price; end; end\n")
        write('models/zearly.rb', "module ReloaderMoney; class Total; PRICE = Price; end; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/pricing.rb', 'class Price;', 'typo; class Price;')
        assert_equal :typo, assert_raises(NameError) { visit('/order') }.name
      ensure
        Object.send(:remove_const, :ReloaderMoney) if Object.const_defined?(:ReloaderMoney)
      end

      it 'should show the error of a class, not of its subclass that has the same name in a module' do
        write('lib/reloader_shipping/reloader_payment.rb', "module ReloaderShipping; class ReloaderPayment < ::ReloaderPayment; end; end\n")
        write('models/reloader_shipping/zlast.rb', "ReloaderPayment.name\n") # which waits last
        %w[ReloaderNowhere typo].each do |mistake|
          write('models/reloader_payment.rb', "class ReloaderPayment; include #{mistake}; end\n")
          assert_equal mistake, assert_raises(NameError) { start }.name.to_s
          in_project { Padrino::Reloader.clear! }
        end
      end

      it 'should show the error of a class in a module, not of one that waits for it, whatever file opens the module first' do
        write('models/reloader_shipping/box.rb', "module ReloaderShipping; class Box < Parcel; end; end\n")
        write('models/reloader_shipping/parcel.rb', "module ReloaderShipping; class Parcel < ReloaderOrder; end; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('models/reloader_shipping/parcel.rb', '< ReloaderOrder', '< ReloaderOdrer')
        assert_equal :ReloaderOdrer, assert_raises(NameError) { visit('/order') }.name
      end

      it 'should show the error of a class in a module, not of the file of the module that lists it, in production too' do
        write('lib/reloader_shipping.rb', "module ReloaderShipping; ALL = [Parcel]; end\n")
        write('lib/reloader_shipping/parcel.rb', "module ReloaderShipping; class Parcel < Nowhere; end; end\n")
        enabled = Padrino::Reloader.instance_variable_get(:@enabled)
        Padrino::Reloader.enabled = false
        assert_equal :Nowhere, assert_raises(NameError) { start }.name
      ensure
        Padrino::Reloader.enabled = enabled
      end

      it 'should show the error of an edited module, not of a class that calls a method which it no longer reaches' do
        write('lib/reloader_shipping.rb', "module ReloaderShipping\n  def slug_from(name); end\nend\n")
        write('models/reloader_box.rb', "class ReloaderBox\n  extend ReloaderShipping\n  slug_from :title\nend\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/reloader_shipping.rb', "Shipping\n", "Shipping\n  typo\n")
        2.times { assert_equal :typo, assert_raises(NameError) { visit('/order') }.name }
        edit('lib/reloader_shipping.rb', "  typo\n", '')
        assert_equal %w[old], bodies('/order')
      end

      it 'should show the error of what uses a method that an edit renamed, not of an edited file that waits for it' do
        write('lib/reloader_parcel.rb', "class ReloaderParcel; def self.size; 1; end; end\n")
        write('models/reloader_box.rb', "class ReloaderBox; SIZE = ReloaderParcel.size; end\n")
        write('models/reloader_small.rb', "class ReloaderSmall < ReloaderBox; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/reloader_parcel.rb', 'size', 'volume')
        edit('models/reloader_small.rb', 'end', 'def self.small?; true; end; end')
        2.times { assert_equal :size, assert_raises(NoMethodError) { visit('/order') }.name }
        edit('models/reloader_box.rb', 'Parcel.size', 'Parcel.volume')
        assert_equal %w[old], bodies('/order')
      end

      it 'should show the error of a class that moved to a file of its own, not of one that waits for it' do
        write('lib/reloader_box.rb', "class ReloaderBox; end\nclass ReloaderParcel; end\n")
        write('models/zlast.rb', "class ReloaderLast < ReloaderParcel; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/reloader_box.rb', "class ReloaderParcel; end\n", '')
        write('models/reloader_parcel.rb', "class ReloaderParcel; typo; end\n")
        edit('models/zlast.rb', 'end', 'def self.last?; true; end; end')
        2.times { assert_equal :typo, assert_raises(NameError) { visit('/order') }.name }
        edit('models/reloader_parcel.rb', 'typo; ', '')
        assert_equal %w[old], bodies('/order')
      end

      it 'should show the error of a method of a class, not of another class with its name in another module' do
        write('lib/reloader_shipping/reloader_parcel.rb', "module ReloaderShipping; class ReloaderParcel < ::ReloaderNowhere; end; end\n")
        write('models/reloader_billing/reloader_parcel.rb', "module ReloaderBilling; class ReloaderParcel; typo :id; end; end\n")
        assert_equal :typo, assert_raises(NameError) { start }.name
      end

      it 'should show the error of an edited class, not of one that waits for it' do
        write('lib/reloader_box.rb', "class ReloaderBox; end\n")
        start_with("$reloader_rates = { low: 'low' }")
        edit('lib/reloader_box.rb', 'end', 'typo; end')
        edit('services/invoice.rb', 'class', "ReloaderBox.name\nclass")
        2.times { assert_equal :typo, assert_raises(NameError) { visit('/order') }.name }
        edit('lib/reloader_box.rb', 'typo; ', '')
        assert_equal %w[old invoice low], bodies('/order', '/billing', '/rate')
      end

      it 'should show the error of a hook, not of an edited file that waits for lib' do
        write('lib/reloader_box.rb', "class ReloaderBox; end\n")
        write('lib/reloader_settings.rb', "module ReloaderSettings; def self.load!; end; end\n")
        write('services/invoice.rb', "class ReloaderInvoice < ReloaderBox; def self.label; 'invoice'; end; end\n")
        start_with("$reloader_rates = { low: 'low' }\nPadrino.before_load { require '#{@dir}/lib/reloader_settings'; ReloaderSettings.load! }")
        edit('lib/reloader_settings.rb', 'load!', 'fetch!')
        edit('services/invoice.rb', "'invoice'", "'invoice'.dup")
        2.times { assert_equal :load!, assert_raises(NoMethodError) { visit('/order') }.name }
        edit('lib/reloader_settings.rb', 'fetch!', 'load!')
        assert_equal %w[old invoice low], bodies('/order', '/billing', '/rate')
      end

      it 'should show the error of a class, not of a file that waits for it and that another one loads with a list' do
        write('lib/reloader_parcels.rb', "Padrino.require_dependencies('#{@dir}/parcels/*.rb')\n")
        write('parcels/reloader_parcel.rb', "class ReloaderParcel; BOX = ReloaderBox; end\n")
        write('models/reloader_box.rb', "class ReloaderBox; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('models/reloader_box.rb', 'end', 'typo; end')
        2.times { assert_equal :typo, assert_raises(NameError) { visit('/order') }.name }
        edit('models/reloader_box.rb', 'typo; ', '')
        assert_equal %w[old], bodies('/order')
      end

      it 'should show the error of what misses a renamed class, not of one in another module with the name' do
        write('models/reloader_box.rb', "class ReloaderBox; PARCEL = ReloaderParcel; end\n")
        write('models/reloader_parcel.rb', "class ReloaderParcel; end\n")
        write('models/reloader_shipping/reloader_parcel.rb', "module ReloaderShipping; class ReloaderParcel; BOX = ReloaderBox; end; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('models/reloader_parcel.rb', 'ReloaderParcel', 'ReloaderSmall')
        2.times { assert_match(/ReloaderBox::ReloaderParcel/, assert_raises(NameError) { visit('/order') }.message) }
        edit('models/reloader_parcel.rb', 'ReloaderSmall', 'ReloaderParcel')
        assert_equal %w[old], bodies('/order')
      end

      it 'should show the error of what misses a renamed class of a module, not of a third one with the name' do
        write('models/reloader_shipping/reloader_parcel.rb', "module ReloaderShipping; class ReloaderParcel; end; end\n")
        write('models/reloader_box.rb', "class ReloaderBox; PARCEL = ReloaderShipping::ReloaderParcel; end\n")
        write('models/reloader_post/reloader_parcel.rb', "module ReloaderPost; class ReloaderParcel < ReloaderBox; end; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('models/reloader_shipping/reloader_parcel.rb', 'ReloaderParcel', 'ReloaderSmall')
        2.times { assert_match(/ReloaderShipping::ReloaderParcel/, assert_raises(NameError) { visit('/order') }.message) }
        edit('models/reloader_shipping/reloader_parcel.rb', 'ReloaderSmall', 'ReloaderParcel')
        assert_equal %w[old], bodies('/order')
      end

      it 'should show the error of a class in a module that code of a module below it names, whatever its file is' do
        write('models/zlast.rb', "module ReloaderShipping; module Rates; class Last; BOX = ReloaderBox; end; end; end\n")
        write('lib/shipping_parts.rb', "module ReloaderShipping; class ReloaderBox; end; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/shipping_parts.rb', 'ReloaderBox; ', 'ReloaderBox; typo; ')
        edit('models/zlast.rb', 'class Last; ', 'class Last; LIMIT = 2; ')
        2.times { assert_equal :typo, assert_raises(NameError) { visit('/order') }.name }
        edit('lib/shipping_parts.rb', 'typo; ', '')
        assert_equal %w[old], bodies('/order')
      end

      it 'should show the error of a class, not of one that has another by its name in a module' do
        write('lib/accounts.rb', "class ReloaderBox; end\nclass ReloaderParcel; LIMIT = 2; end\n")
        write('lib/limited.rb', "module ReloaderShipping; module Limited; LIMIT = ReloaderParcel::LIMIT; def limit; end; end; end\n")
        write('models/reloader_shipping/reloader_parcel.rb', "module ReloaderShipping; class ReloaderParcel; extend Limited; limit; end; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/accounts.rb', 'LIMIT', 'typo; LIMIT')
        2.times { assert_equal :typo, assert_raises(NameError) { visit('/order') }.name }
        edit('lib/accounts.rb', 'typo; ', '')
        assert_equal %w[old], bodies('/order')
      end

      it 'should show the error of a module, not of a class that misses the method it has by then' do
        write('lib/reloader_box.rb', "class ReloaderBox; LIMIT = 2; end\n")
        write('lib/zlimited.rb', "module ReloaderShipping; LIMIT = ReloaderBox::LIMIT; def limit; end; end\n")
        write('models/reloader_parcel.rb', "class ReloaderParcel; extend ReloaderShipping; limit; end\n")
        write('models/reloader_small.rb', "class ReloaderSmall; include ReloaderShipping; new.limit; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/reloader_box.rb', 'LIMIT', 'MAX')
        2.times { assert_match(/ReloaderBox::LIMIT/, assert_raises(NameError) { visit('/order') }.message) }
        edit('lib/reloader_box.rb', 'MAX', 'LIMIT')
        assert_equal %w[old], bodies('/order')
      end

      it 'should show the error of a file that another one requires, not of a third that uses it' do
        write('services/box.rb', "class ReloaderBox; def self.size; 2; end; end\n")
        write('lib/reloader_small.rb', "require '#{@dir}/services/box'\nclass ReloaderSmall; SIZE = ReloaderBox.size; end\n")
        write('models/reloader_parcel.rb', "class ReloaderParcel; SIZE = ReloaderBox.size; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('services/box.rb', 'def', 'typo; def')
        2.times { assert_equal :typo, assert_raises(NameError) { visit('/order') }.name }
        edit('services/box.rb', 'typo; ', '')
        assert_equal %w[old], bodies('/order')
      end

      it 'should show the error of a file that another one requires, not the one that a third raises without it' do
        write('services/box.rb', "class ReloaderBox; ($reloader_boxes ||= {})[:small] = self; end\n")
        write('lib/reloader_small.rb', "$reloader_boxes = nil\nrequire '#{@dir}/services/box'\n")
        write('models/reloader_shipping.rb', "module ReloaderShipping; BOX = $reloader_boxes.to_h.fetch(:small); end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('services/box.rb', 'class', "typo\nclass")
        assert_equal :typo, assert_raises(NameError) { visit('/order') }.name
        edit('services/box.rb', "typo\n", '')
        assert_equal %w[old], bodies('/order')
      ensure
        $reloader_boxes = nil
      end

      it 'should not show the error of an edited file for what stops the process' do
        write('lib/reloader_box.rb', "class ReloaderBox; end\n")
        write('models/reloader_small.rb', "raise Interrupt if $reloader_stop\nclass ReloaderSmall; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/reloader_box.rb', 'end', 'typo; end')
        $reloader_stop = true
        assert_raises(Interrupt) { visit('/order') }
        $reloader_stop = nil
        assert_equal :typo, assert_raises(NameError) { visit('/order') }.name
      ensure
        $reloader_stop = nil
      end

      it 'should show the error of a class, not the one that a file raises without it, and log the others' do
        write('lib/reloader_box.rb', "$reloader_boxes = {}\n")
        write('lib/orders/reloader_small.rb', "class ReloaderSmall; $reloader_boxes[:small] = self; end\n")
        write('models/a_parcel.rb', "class ReloaderParcel < ReloaderSmall; end\n")
        %w[Payment Invoice Amount].each { |name| write("models/a_#{name.downcase}.rb", "class Reloader#{name} < ReloaderSmall; end\n") }
        write('models/orders/reloader_shipping.rb', "module ReloaderShipping; BOX = $reloader_boxes.fetch(:small); end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/orders/reloader_small.rb', '$reloader_boxes', 'typo; $reloader_boxes')
        Padrino.logger = Logger.new(log = StringIO.new)
        assert_equal :typo, assert_raises(NameError) { visit('/order') }.name
        assert_equal 2, log.string.scan("Couldn't load").size
        assert_match(%r{Couldn't load \S+, \S+, \S+/models/a_\w+.rb and 1 more: uninitialized constant ReloaderSmall}, log.string)
        assert_includes log.string, "Couldn't load #{@dir}/models/orders/reloader_shipping.rb: key not found: :small (KeyError)"
        Padrino.logger = nil
        edit('lib/orders/reloader_small.rb', 'typo; ', '')
        assert_equal %w[old], bodies('/order')
      ensure
        Padrino.logger = $reloader_boxes = nil
      end

      it 'should show the error of a class that an object without methods of its own misses one of' do
        write('lib/reloader_box.rb', "class ReloaderBox < BasicObject; def size; end; end\n")
        write('models/reloader_parcel.rb', "class ReloaderParcel; ReloaderBox.new.size; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/reloader_box.rb', 'size', 'width')
        assert_equal :size, assert_raises(NameError) { visit('/order') }.name
      end

      it 'should show the error of a file below the load of the project, not of a controller that names its class' do
        write('parts/box.rb', "class ReloaderBox; SIZE = 2; end\n")
        write('app/controllers/box.rb', "ReloaderShop::App.controllers { size = ReloaderBox::SIZE; get(:box) { size.to_s } }\n")
        write('config/boot.rb', "Padrino.load!\nPadrino.require_dependencies('#{@dir}/parts/*.rb')\n")
        in_project { require "#{@dir}/config/boot"; @front = Padrino.application }
        assert_equal %w[2], bodies('/box')
        edit('parts/box.rb', 'SIZE', 'typo; SIZE')
        Padrino.logger = Logger.new(log = StringIO.new)
        2.times { assert_equal :typo, assert_raises(NameError) { visit('/box') }.name }
        assert_equal 2, log.string.scan(%r{Couldn't load \S+/app/controllers/box.rb: uninitialized constant ReloaderBox}).size
        edit('parts/box.rb', 'typo; ', '')
        assert_equal %w[2], bodies('/box')
      ensure
        Padrino.logger = nil
      end

      it 'should log the error of a class that config/apps.rb names as the server starts' do
        write('lib/reloader_box.rb', "class ReloaderBox; typo; end\n")
        write('config/apps.rb', "ReloaderBox.name\n#{File.read("#{@dir}/config/apps.rb")}")
        Padrino.logger = Logger.new(log = StringIO.new)
        assert_equal :ReloaderBox, assert_raises(NameError) { start }.name
        assert_match(%r{Couldn't load \S+/lib/reloader_box.rb: undefined local variable or method .typo'}, log.string)
      ensure
        Padrino.logger = nil
      end

      it 'should not show what a file missed that has loaded since, for a file of lib that loads others' do
        write('lib/reloader_box.rb', "class ReloaderBox; SMALL = ReloaderSmall; end\n")
        write('lib/a/reloader_small.rb', "class ReloaderSmall; end\n")
        write('lib/a/b/loader.rb', "Padrino.require_dependencies('#{@dir}/plugins/*.rb')\n")
        write('plugins/one.rb', "class ReloaderParcel < ReloaderBox; end\n")
        Padrino.logger = Logger.new(log = StringIO.new)
        start
        assert_equal %w[ReloaderBox], log.string.scan(/ERROR.*uninitialized constant ([\w:]*\w)/).flatten
      ensure
        Padrino.logger = nil
      end

      it 'should log the errors of the other files as the server starts' do
        write('lib/reloader_box.rb', "class ReloaderBox; typo; end\n")
        write('models/reloader_parcel.rb', "class ReloaderParcel < ReloaderBox; end\n")
        Padrino.logger = Logger.new(log = StringIO.new)
        assert_equal :typo, assert_raises(NameError) { start }.name
        assert_equal 1, log.string.scan(%r{Couldn't load \S+/reloader_parcel.rb: uninitialized constant ReloaderBox}).size
        refute_match(/Couldn't load .*typo/, log.string)
      ensure
        Padrino.logger = nil
      end

      it 'should no longer log the error of a file that is gone' do
        write('lib/reloader_box.rb', "class ReloaderBox; end\n")
        write('models/reloader_parcel.rb', "class ReloaderParcel; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('lib/reloader_box.rb', 'end', 'typo; end')
        edit('models/reloader_parcel.rb', 'end', 'other; end')
        assert_raises(NameError) { visit('/order') }
        File.delete("#{@dir}/lib/reloader_box.rb")
        Padrino.logger = Logger.new(log = StringIO.new)
        assert_equal :other, assert_raises(NameError) { visit('/order') }.name
        refute_includes log.string, "Couldn't load"
      ensure
        Padrino.logger = nil
      end

      it 'should log what a file of lib that loads others could not load, once, and only if that stays so' do
        write('lib/a_loader.rb', "Padrino.require_dependencies('#{@dir}/plugins/*.rb')\n")
        write('lib/reloader_box.rb', "class ReloaderBox; end\n")
        write('lib/reloader_small.rb', "class ReloaderSmall; end\n")
        write('plugins/one.rb', "class ReloaderParcel < ReloaderBox; end\n")
        write('plugins/two.rb', "class ReloaderPayment < ReloaderSmall; end\n")
        Padrino.logger = Logger.new(log = StringIO.new)
        start
        assert_equal %w[old], bodies('/order')
        refute_includes log.string, "Couldn't load"
        edit('lib/reloader_box.rb', 'end', 'typo; end')
        assert_equal :typo, assert_raises(NameError) { visit('/order') }.name
        assert_equal 1, log.string.scan(/Couldn't load .*uninitialized constant ReloaderBox/).size
        refute_includes log.string, "Couldn't load #{@dir}/plugins/two.rb"
      ensure
        Padrino.logger = nil
      end

      it 'should show the error of a class of an application, not of another file there that waits for it' do
        write('app/helpers/reloader_box.rb', "class ReloaderBox; typo; end\n")
        write('app/helpers/reloader_small.rb', "class ReloaderSmall < ReloaderBox; end\n")
        write('app/helpers.rb', "ReloaderSmall.name\n")
        assert_equal :typo, assert_raises(NameError) { start }.name
      end

      it 'should show the error of what misses a class of a module, not of one that waits for it' do
        write('models/reloader_box.rb', "class ReloaderBox; end\n")
        write('models/reloader_shipping/reloader_parcel.rb', "module ReloaderShipping; class ReloaderParcel < ReloaderBox; end; end\n")
        write('models/zlast.rb', "class ReloaderLast < ReloaderBox; end\n")
        write('models/zzlast.rb', "class ReloaderVeryLast < ReloaderLast; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit('models/reloader_box.rb', 'ReloaderBox; ', 'ReloaderBox; KIND = ReloaderParcel; ')
        edit('models/zlast.rb', 'end', 'def self.last?; true; end; end')
        2.times { assert_match(/ReloaderBox::ReloaderParcel/, assert_raises(NameError) { visit('/order') }.message) }
        edit('models/reloader_box.rb', '= ReloaderParcel', '= :box')
        assert_equal %w[old], bodies('/order')
      end

      it 'should not show the error of one that loaded after all' do
        write('lib/reloader_box.rb', "class ReloaderBox; LIMIT = 2; end\n")
        start_with(<<-RUBY)
          $reloader_rates = { low: 'low' }
          Padrino.after_load do
            next unless defined?(ReloaderBilling)
            ReloaderBilling.label
            Object.const_set(:ReloaderParcel, 1) unless defined?(ReloaderParcel)
            require '#{@dir}/services/rate'
            ReloaderBox::LIMIT
          end
        RUBY
        assert_equal %w[old invoice low], bodies('/order', '/billing', '/rate')
        edit('services/rate.rb', 'class ReloaderRate;', 'class ReloaderRate; PARCEL = ReloaderParcel;')
        edit('lib/reloader_box.rb', 'LIMIT = 2; ', '')
        assert_equal :LIMIT, assert_raises(NameError) { visit('/order') }.name
        edit('lib/reloader_box.rb', 'class ReloaderBox;', 'class ReloaderBox; LIMIT = 3;')
        assert_equal %w[old invoice low], bodies('/order', '/billing', '/rate')
      end

      it 'should log one that failed once, also when a middleware fails after it' do
        start_with("$reloader_rates = { low: 'low' }")
        edit('services/invoice.rb', 'class', "raise 'broken'\nclass")
        write('app/controllers/fails.rb', "ReloaderShop::App.use(Class.new { def initialize(*); raise 'middleware'; end })\n")
        Padrino.logger = Logger.new(log = StringIO.new)
        assert_equal 'middleware', assert_raises(RuntimeError) { visit('/order') }.message
        assert_equal 1, log.string.scan("Couldn't load").size
      ensure
        Padrino.logger = nil
      end

      it 'should show the error of the class in the same module, not of one outside that has its name' do
        write('models/reloader_payment.rb', "class ReloaderPayment < ReloaderNowhere; end\n")
        write('models/reloader_shipping/reloader_payment.rb', "module ReloaderShipping; class ReloaderPayment < ::ReloaderTypo; end; end\n")
        write('models/reloader_shipping/zlast.rb', "module ReloaderShipping; class Last < ReloaderPayment; end; end\n")
        assert_equal :ReloaderTypo, assert_raises(NameError) { start }.name
      end

      it 'should not log one that loaded since, when a hook fails that requires it' do
        write('lib/early.rb', "class ReloaderEarly; def self.label; 'early'; end; end\n")
        start_with(<<-RUBY)
          $reloader_rates = { low: 'low' }
          Padrino.before_load do
            require '#{@dir}/lib/early'
            require '#{@dir}/services/invoice' if defined?(ReloaderBilling)
            ReloaderEarly.label
          end
        RUBY
        write('services/invoice.rb', "class ReloaderInvoice; LABEL = ReloaderEarly.name; def self.label; 'invoice'; end; end\n")
        write('steady/billing.rb', "module ReloaderBilling; def self.label; require '#{@dir}/services/invoice'; ReloaderInvoice.label; end; end\n")
        assert_equal %w[old invoice], bodies('/order', '/billing')
        Padrino.logger = Logger.new(log = StringIO.new)
        edit('lib/early.rb', 'def self.label', 'def self.lable')
        assert_equal :label, assert_raises(NoMethodError) { visit('/order') }.name
        refute_includes log.string, "Couldn't load"
      ensure
        Padrino.logger = nil
      end

      it 'should show the error of a method with the name of a file that waits for its class' do
        write('models/label.rb', "class ReloaderLabel < ReloaderOrder; end\n")
        write('models/zlast.rb', "class ReloaderLast < ReloaderOrder; end\n")
        start
        assert_equal %w[old], bodies('/order')
        edit_order('def label', 'label; def label')
        assert_equal :label, assert_raises(NameError) { visit('/order') }.name
      ensure
        %i[ReloaderLast ReloaderLabel].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
      end

      it 'should log the error of each, also of one that misses a method of its own class or a class that waits for it' do
        write('services/amount.rb', "class ReloaderAmount; NAMES = %w[amount]; end\n")
        write('services/invoice.rb', "require '#{@dir}/services/amount'\nclass ReloaderInvoice; LABEL = ReloaderAmount::NAMES; def self.label; 'invoice'; end; end\n")
        start_with("$reloader_rates = { low: 'low' }")
        Padrino.logger = Logger.new(log = StringIO.new)
        edit('services/amount.rb', 'NAMES =', 'typo; NAMES =')
        assert_equal %w[old], bodies('/order')
        assert_match(%r{Couldn't load \S*services/amount.rb, \S*services/invoice.rb: undefined local variable or method .typo'}, log.string)
        log.truncate(0)
        edit('services/amount.rb', 'typo; NAMES = %w[amount]', 'NAMES = ReloaderInvoice::LABEL')
        assert_equal %w[old], bodies('/order')
        assert_match(%r{Couldn't load \S*services/amount.rb, \S*services/invoice.rb: uninitialized constant ReloaderAmount::ReloaderInvoice}, log.string)
      ensure
        Padrino.logger = nil
        Object.send(:remove_const, :ReloaderAmount) if Object.const_defined?(:ReloaderAmount)
      end

      it 'should show the error of one of the files that miss a class of each other, not of a third that waits for them' do
        write('lib/reloader_box.rb', "class ReloaderBox; PARTS = ReloaderSmall::PARTS; end\n")
        write('lib/reloader_small.rb', "class ReloaderSmall; PARTS = ReloaderBox::PARTS; end\n")
        write('models/reloader_parcel.rb', "class ReloaderParcel; PARTS = ReloaderBox::PARTS; end\n")
        assert_includes %w[ReloaderBox::ReloaderSmall ReloaderSmall::ReloaderBox], assert_raises(NameError) { start }.message[/Reloader\w+::\w+/]
      end

      it 'should show the error of one of the files that miss a class of each other' do
        write('lib/reloader_customer.rb', "class ReloaderCustomer; STATES = ReloaderPayment::STATES; end\n")
        write('models/reloader_payment.rb', "module ReloaderBilling; end\nclass ReloaderPayment; STATES = ReloaderBilling::ReloaderCustomer; end\n")
        assert_includes %i[ReloaderCustomer ReloaderPayment], assert_raises(NameError) { start }.name
      ensure
        %i[ReloaderCustomer ReloaderPayment].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
      end

      it 'should see each edit of one that a hook comes to require, also once it no longer does' do
        write('services/label.rb', "class ReloaderLabel; def self.label; 'one'; end; end\n")
        write('app/controllers/label.rb', "require '#{@dir}/services/label'\nReloaderShop::App.get(:label) { ReloaderLabel.label }\n")
        $reloader_rates = {}
        require write('config/boot.rb', "Padrino.after_load { require '#{@dir}/services/label' if $reloader_rates[:label] }\n")
        start
        assert_equal %w[one], bodies('/label')
        [%w[one two], %w[two three], %w[three four]].each_with_index do |(from, to), index|
          $reloader_rates[:label] = index < 2
          edit('services/label.rb', from, to)
          assert_equal [to], bodies('/label')
        end
      ensure
        Object.send(:remove_const, :ReloaderLabel) if Object.const_defined?(:ReloaderLabel)
      end

      it 'should show the error behind the one of a file that waits, whatever the names of their files' do
        write('models/pricing.rb', "class ReloaderPrices; RATE = 1; end\n")
        write('models/zearly.rb', "class ReloaderEarly < ReloaderPrices; end\n")
        write('services/invoice.rb', "class ReloaderInvoice < ReloaderPrices; def self.label; 'invoice'; end; end\n")
        start_with("$reloader_rates = { low: 'low' }")
        write('models/zlate.rb', "ReloaderBilling.label\n")
        assert_equal %w[old], bodies('/order')
        ['typo :id', 'ReloaderOrder.new.typo', 'ReloaderPrices.typo'].each do |typo|
          edit('models/pricing.rb', 'RATE = 1', typo)
          assert_equal :typo, assert_raises(NoMethodError) { visit('/order') }.name
          edit('models/pricing.rb', typo, 'RATE = 1')
          assert_equal %w[old invoice], bodies('/order', '/billing')
        end
      ensure
        %i[ReloaderPrices ReloaderEarly].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
      end

      it 'should keep a part that loads with its class, for a file that would find that of the superclass' do
        write('lib/document.rb', "class ReloaderDocument; class Line; def self.label; 'any'; end; end; end\n")
        write('services/invoice.rb', <<-RUBY)
          class ReloaderInvoice < ReloaderDocument
            require '#{@dir}/services/invoice/line'
            def self.label; self::Line.label; end
          end
        RUBY
        write('services/invoice/line.rb', "class ReloaderInvoice::Line; def self.label; 'invoice'; end; end\n")
        start_with("$reloader_rates = { low: 'low' }")
        write('lib/early.rb', "require '#{@dir}/steady/billing'\nclass ReloaderEarly; LABEL = ReloaderBilling.label; end\n")
        assert_as_at_a_restart
        assert_equal 'invoice', ReloaderEarly::LABEL
      end

      it 'should load it last again once nothing fails without it' do
        $reloader_low = 'low'
        start_with('Padrino.after_load { $reloader_rates = { low: $reloader_low } }')
        write('lib/early.rb', "require '#{@dir}/steady/rates'\nReloaderRate::VALUE\n")
        assert_equal %w[old low], bodies('/order', '/rate')
        write('lib/early.rb', '')
        assert_equal %w[old low], bodies('/order', '/rate')
        $reloader_low = 'lower'
        edit_order
        assert_equal %w[new lower], bodies('/order', '/rate')
      end
    end

    describe 'with a file of an excluded folder that a request requires after others' do
      before do
        write('services/document.rb', "class ReloaderDocument; end\n")
        write('services/invoice.rb', "class ReloaderInvoice < ReloaderDocument; def self.label; 'invoice'; end; end\n")
        write('steady/billing.rb', "module ReloaderBilling; def self.label; ReloaderInvoice.label + ReloaderOrder.new.label; end; end\n")
        write('config/boot.rb', "Padrino::Reloader.exclude << '#{@dir}/steady'\n")
        load "#{@dir}/config/boot.rb"
        files = %w[services/document services/invoice steady/billing].map { |file| "require '#{@dir}/#{file}'; " }
        write('app/controllers/billing.rb', "ReloaderShop::App.get(:billing) { #{files.join}ReloaderBilling.label }\n")
        start
        assert_equal %w[invoiceold], bodies('/billing')
      end

      after do
        Padrino::Reloader.exclude.delete("#{@dir}/steady")
        Object.send(:remove_const, :ReloaderBilling)
      end

      it 'should see each edit of a file that one of them comes to require' do
        write('services/number.rb', "module ReloaderNumber; def self.label; '1'; end; end\n")
        edit('services/document.rb', 'class', "require '#{@dir}/services/number'\nclass")
        edit('services/invoice.rb', "'invoice'", 'ReloaderNumber.label')
        assert_equal %w[1old], bodies('/billing')
        edit('services/number.rb', '1', '2')
        assert_equal %w[2old], bodies('/billing')
        edit('services/number.rb', '2', '3')
        assert_equal %w[3old], bodies('/billing')
      end

      it 'should miss what a new file that one of them comes to require defines, until it is repaired' do
        write('steady/later.rb', "require '#{@dir}/services/later'\nmodule ReloaderLater; def self.label; ReloaderLate.label; end; end\n")
        write('services/later.rb', "class ReloaderLate; def self.label; 'late'; end; end\n")
        write('app/controllers/later.rb', "ReloaderShop::App.get(:later) { require '#{@dir}/steady/later'; ReloaderLater.label }\n")
        assert_equal %w[late], bodies('/later')
        write('services/number.rb', "module ReloaderNumber; def self.label; '1'; end; end\noops\n")
        edit('services/later.rb', "class ReloaderLate; def self.label; 'late'", "require '#{@dir}/services/number'\nclass ReloaderLate; def self.label; ReloaderNumber.label")
        2.times { assert_equal :ReloaderLate, assert_raises(NameError) { visit('/later') }.name }
        edit('services/number.rb', "\noops", '')
        assert_equal %w[1], bodies('/later')
        edit('services/number.rb', '1', '2')
        assert_equal %w[2], bodies('/later')
      ensure
        Object.send(:remove_const, :ReloaderLater) if Object.const_defined?(:ReloaderLater)
      end

      it 'should find what the excluded file names while the project loads, too' do
        write('steady/paid.rb', "require '#{@dir}/services/document'\nrequire '#{@dir}/services/invoice'\nmodule ReloaderPaid; def self.label; ReloaderInvoice.label; end; end\n")
        write('app/controllers/early.rb', "require '#{@dir}/steady/paid'\nReloaderShop::App.set :early, ReloaderPaid.label\nReloaderShop::App.get(:early) { settings.early }\n")
        assert_equal %w[invoice old invoiceold], bodies('/early', '/order', '/billing')
        write('lib/early.rb', "require '#{@dir}/steady/paid'\nclass ReloaderEarly; LABEL = ReloaderPaid.label; end\n")
        edit_order
        assert_equal %w[invoice new invoicenew], bodies('/early', '/order', '/billing')
        edit('services/invoice.rb', "'invoice'", "'paid'")
        assert_equal %w[paid new paidnew], bodies('/early', '/order', '/billing')
        assert_equal 'paid', ReloaderEarly::LABEL
      ensure
        Object.send(:remove_const, :ReloaderPaid) if Object.const_defined?(:ReloaderPaid)
      end

      it 'should leave nothing of one that fails while the project loads' do
        write('app/controllers/early.rb', "ReloaderShop::App.set :early, ReloaderInvoice.label\nReloaderShop::App.get(:early) { settings.early }\n")
        edit('services/invoice.rb', "'invoice'; end; end", "'invoice'; end; def self.total; end; end; oops")
        2.times { assert_equal :oops, assert_raises(NameError) { visit('/order') }.name }
        edit('services/invoice.rb', 'def self.total; end; end; oops', 'end')
        assert_equal %w[invoice old invoiceold], bodies('/early', '/order', '/billing')
        refute_respond_to ReloaderInvoice, :total
      end

      it 'should find what the excluded file leaves to autoload' do
        write('steady/later.rb', "module ReloaderLater; autoload :Line, '#{@dir}/services/later'; def self.label; Line.label; end; end\n")
        write('services/later.rb', "module ReloaderLater; class Line; def self.label; 'late'; end; end; end\n")
        write('app/controllers/later.rb', "ReloaderShop::App.get(:later) { require '#{@dir}/steady/later'; ReloaderLater.label }\n")
        assert_equal %w[late], bodies('/later')
        %w[old new newer].each_cons(2) do |from, to|
          edit_order(from, to)
          assert_equal ['late', to], bodies('/later', '/order')
        end
        edit('services/later.rb', 'late', 'later')
        assert_equal %w[later], bodies('/later')
      ensure
        Object.send(:remove_const, :ReloaderLater) if Object.const_defined?(:ReloaderLater)
      end

      it 'should not stop a server with fibers when one needs what another one loads' do
        skip 'needs a fiber scheduler that CRuby runs a Queue through' unless RUBY_ENGINE == 'ruby' && Fiber.respond_to?(:set_scheduler)
        $reloader_waits = nil
        edit('services/document.rb', 'class', "$reloader_waits&.pop\nclass")
        write('app/controllers/names.rb', "ReloaderShop::App.get(:names) { ReloaderDocument.name rescue 'missing' }\n")
        assert_equal %w[invoiceold ReloaderDocument], bodies('/billing', '/names')
        edit_order
        $reloader_waits = Thread::Queue.new
        scheduler = ServingFiberScheduler.new
        answers = []
        server = nil
        finished = a_minute_later do
          server = Thread.new do
            Fiber.set_scheduler(scheduler)
            reload, other = %w[/billing /names].map do |path|
              Fiber.schedule { answers << Rack::MockRequest.new(@front).get(path).body }
            end
            assert reload.alive? # it waits in the middle of that file
            assert_equal %w[missing], answers
            $reloader_waits << 1
            scheduler.run_until { !reload.alive? && !other.alive? }
          ensure
            Fiber.set_scheduler(nil)
          end
          server.join(20)
        end
        assert finished, 'the thread waits for a file that one of its own fibers loads'
        assert_equal %w[missing invoicenew], answers
      ensure
        server&.kill
        $reloader_waits = nil
      end

      it 'should not stop a server with threads when one names what another one loads' do
        $reloader_waits = nil
        edit('services/document.rb', 'class', "$reloader_waits&.pop\nclass")
        assert_equal %w[invoiceold], bodies('/billing')
        edit_order
        $reloader_waits = Thread::Queue.new
        answer = nil
        finished = a_minute_later do
          reload = Thread.new { answer = Rack::MockRequest.new(@front).get('/billing').body }
          Thread.pass until $reloader_waits.num_waiting == 1 || !reload.alive?
          names = Thread.new { ReloaderDocument.name rescue 'missing' }
          names.join(0.2)
          $reloader_waits.close
          [reload, names].all? { |thread| thread.join(10) }
        ensure
          [reload, names].compact.each(&:kill)
        end
        assert finished, 'each thread waits for the other one'
        assert_equal 'invoicenew', answer
      ensure
        $reloader_waits = nil
      end

      it 'should leave what the project itself leaves to autoload to whoever names it, so that two threads never wait for each other' do
        $reloader_waits = nil
        write('lib/late.rb', "autoload :ReloaderLate, '#{@dir}/services/late'\n")
        write('services/late.rb', "$reloader_waits&.pop\nclass ReloaderLate; end\n")
        write('steady/later.rb', "module ReloaderLater; def self.label; ReloaderLate.name; end; end\n")
        write('app/controllers/later.rb', "ReloaderShop::App.get(:later) { require '#{@dir}/steady/later'; ReloaderLater.label }\n")
        assert_equal %w[ReloaderLate], bodies('/later')
        edit_order
        $reloader_waits = Thread::Queue.new
        finished = a_minute_later do
          reload = Thread.new { Rack::MockRequest.new(@front).get('/order').body }
          Thread.pass until $reloader_waits.num_waiting == 1 || !reload.alive?
          names = Thread.new { ReloaderLate.name }
          names.join(0.2)
          $reloader_waits.close
          [reload, names].map { |thread| thread.join(10) && thread.value }
        ensure
          [reload, names].compact.each(&:kill)
        end
        assert_equal %w[new ReloaderLate], finished
      ensure
        $reloader_waits = nil
        Object.send(:remove_const, :ReloaderLater) if Object.const_defined?(:ReloaderLater)
      end

      it 'should load the class ahead of a file that requires it and opens it again' do
        write('services/invoice/total.rb', "require '#{@dir}/services/invoice'\nclass ReloaderInvoice; def self.total; '1'; end; end\n")
        write('app/controllers/total.rb', "ReloaderShop::App.get(:total) { require '#{@dir}/services/invoice/total'; ReloaderInvoice.total }\n")
        write('steady/note.rb', "module ReloaderBilling; end\n")
        edit('services/invoice.rb', 'class', "require '#{@dir}/steady/note'\nrequire '#{@dir}/services/document'\nclass")
        write('models/account.rb', "require '#{@dir}/services/invoice'\nclass ReloaderAccount; end\n")
        start
        assert_equal %w[1 invoiceold], bodies('/total', '/billing')
        %w[old new newer].each_cons(2) do |from, to|
          edit_order(from, to)
          assert_equal ['1', "invoice#{to}"], bodies('/total', '/billing')
        end
      end

      it 'should find a class that moves from one of them to the models' do
        write('models/document.rb', "class ReloaderDocument; TITLE = 'moved '; end\n")
        write('services/document.rb', "class ReloaderPaper < ReloaderOrder; end\n")
        edit('services/invoice.rb', "'invoice'", 'TITLE')
        assert_equal ['old', 'moved old'], bodies('/order', '/billing')
        edit_order
        assert_equal ['new', 'moved new'], bodies('/order', '/billing')
      end

      it 'should miss the class of a broken one that only the excluded file requires, and log its error, until it is repaired' do
        write('services/amount.rb', "class ReloaderAmount; def self.label; '1'; end; end\n")
        write('steady/amounts.rb', "require '#{@dir}/services/amount'\nmodule ReloaderAmounts; def self.label; ReloaderAmount.label; end; end\n")
        write('app/controllers/amount.rb', "ReloaderShop::App.get(:amount) { require '#{@dir}/steady/amounts'; ReloaderAmounts.label }\n")
        assert_equal %w[1], bodies('/amount')
        edit('services/amount.rb', "'1'", "'1")
        logger = Padrino.logger
        Padrino.logger = Logger.new(log = StringIO.new)
        2.times { assert_equal :ReloaderAmount, assert_raises(NameError) { visit('/amount') }.name }
        assert_match(%r{Couldn't load .*/services/amount\.rb: .*\(SyntaxError\)}m, log.string)
        assert_equal %w[old], bodies('/order')
        write('services/amount.rb', "class ReloaderAmount; def self.label; '1'; end; def self.total; end; end\noops\n")
        2.times { assert_equal :ReloaderAmount, assert_raises(NameError) { visit('/amount') }.name }
        write('services/amount.rb', "class ReloaderAmount; def self.label; '2'; end; end\n")
        assert_equal %w[2], bodies('/amount')
        refute_respond_to ReloaderAmount, :total
      ensure
        Padrino.logger = logger if logger
        Object.send(:remove_const, :ReloaderAmounts) if Object.const_defined?(:ReloaderAmounts)
      end

      it 'should see the repair of one that another one requires at once' do
        write('services/amount.rb', "class ReloaderAmount; def self.label; '1'; end; end\n")
        write('services/total.rb', "require '#{@dir}/services/amount'\nclass ReloaderTotal; LABEL = ReloaderAmount.label; end\n")
        write('steady/amounts.rb', "require '#{@dir}/services/total'\nmodule ReloaderAmounts; def self.label; ReloaderTotal::LABEL; end; end\n")
        write('app/controllers/amount.rb', "ReloaderShop::App.get(:amount) { require '#{@dir}/steady/amounts'; ReloaderAmounts.label }\n")
        assert_equal %w[1], bodies('/amount')
        ['oops', 'oops('].each do |fault|
          edit('services/amount.rb', 'class', "#{fault}\nclass")
          assert_equal %w[old], bodies('/order')
          edit('services/amount.rb', "#{fault}\n", '')
          assert_equal %w[1], bodies('/amount')
        end
      ensure
        Object.send(:remove_const, :ReloaderAmounts) if Object.const_defined?(:ReloaderAmounts)
      end

      it 'should have the part that one requires inside its class, which only loads with that one, when a file of lib needs both' do
        write('services/total.rb', "class ReloaderTotal; require '#{@dir}/services/total/sum'; def self.label; Sum.name; end; end\n")
        write('services/total/sum.rb', "class ReloaderTotal::Sum; end\n")
        write('steady/totals.rb', "require '#{@dir}/services/total'\nmodule ReloaderTotals; def self.label; ReloaderTotal.label; end; end\n")
        write('app/controllers/total.rb', "ReloaderShop::App.get(:total) { require '#{@dir}/steady/totals'; ReloaderTotals.label }\n")
        assert_equal %w[ReloaderTotal::Sum], bodies('/total')
        write('lib/early.rb', "require '#{@dir}/steady/totals'\nclass ReloaderEarly; LABEL = ReloaderTotals.label; end\n")
        %w[old new newer].each_cons(2) do |from, to|
          edit_order(from, to)
          assert_equal [to, 'ReloaderTotal::Sum'], bodies('/order', '/total')
        end
      ensure
        Object.send(:remove_const, :ReloaderTotals) if Object.const_defined?(:ReloaderTotals)
      end

      it 'should answer the other pages while one is broken whose part loads without it' do
        write('services/total/sum.rb', "class ReloaderTotal; class Sum; end; end\n")
        write('steady/totals.rb', "require '#{@dir}/services/total'\nmodule ReloaderTotals; def self.label; ReloaderTotal.label; end; end\n")
        write('app/controllers/total.rb', "ReloaderShop::App.get(:total) { require '#{@dir}/steady/totals'; ReloaderTotals.label }\n")
        { 'require' => "class ReloaderTotal < ReloaderOrder; require '#{@dir}/services/total/sum'; def self.label; Sum.name; end; end\n",
          'def' => "class ReloaderTotal; LIST = [].freeze; def self.label; Sum.name; end; end\nrequire '#{@dir}/services/total/sum'\n" }.each do |line, total|
          write('services/total.rb', total)
          assert_equal %w[ReloaderTotal::Sum], bodies('/total')
          edit('services/total.rb', line, "oops; #{line}")
          assert_equal %w[old], bodies('/order')
          edit('services/total.rb', 'oops; ', '')
          assert_equal %w[ReloaderTotal::Sum], bodies('/total')
        end
      ensure
        Object.send(:remove_const, :ReloaderTotals) if Object.const_defined?(:ReloaderTotals)
      end

      it 'should see the repair of one that the project leaves to autoload at once, and answer the other pages until then' do
        skip 'JRuby 9.4 finds the half-loaded class the second time' if RUBY_ENGINE == 'jruby' && JRUBY_VERSION.start_with?('9.')

        write('services/total.rb', "class ReloaderTotal < ReloaderBase; end\n")
        write('steady/totals.rb', "require '#{@dir}/services/total'\nmodule ReloaderTotals; def self.label; ReloaderTotal.label; end; end\n")
        write('app/controllers/total.rb', "ReloaderShop::App.get(:total) { require '#{@dir}/steady/totals'; ReloaderTotals.label }\n")
        write('lib/early.rb', "require '#{@dir}/steady/billing'\nclass ReloaderEarly; LABEL = defined?(ReloaderBase) ? ReloaderInvoice.label : ''; end\n")
        write('lib/base.rb', "autoload :ReloaderBase, '#{@dir}/services/base'\n")
        write('services/base.rb', "class ReloaderBase; def self.label; 'base'; end; end\n")
        start
        assert_equal %w[base], bodies('/total')
        edit('services/base.rb', "'base'; end", "'base'; end; raise 'broken'")
        2.times do
          assert_equal %w[old], bodies('/order')
          assert_raises(NameError) { visit('/total') }
        end
        assert_equal %w[old], bodies('/order')
        edit('services/base.rb', "; raise 'broken'", '')
        assert_equal %w[base], bodies('/total')
      ensure
        Object.send(:remove_const, :ReloaderTotals) if Object.const_defined?(:ReloaderTotals)
      end

      it 'should answer the other pages while one of them is broken, also when a file of lib needs another one' do
        write('services/extra.rb', "class ReloaderExtra; end\n")
        write('app/controllers/extra.rb', "ReloaderShop::App.get(:extra) { require '#{@dir}/services/extra'; ReloaderExtra.name }\n")
        write('lib/early.rb', "require '#{@dir}/steady/billing'\nclass ReloaderEarly; LABEL = defined?(ReloaderOrder) ? ReloaderInvoice.label : ''; end\n")
        write('models/early.rb', "class ReloaderEarly; MODEL = ReloaderInvoice.label; end\n")
        assert_equal %w[ReloaderExtra invoiceold], bodies('/extra', '/billing')
        edit_order
        assert_equal %w[new invoicenew], bodies('/order', '/billing')
        write('services/extra.rb', "class ReloaderExtra; end\noops(\n")
        2.times do
          assert_equal %w[new invoicenew], bodies('/order', '/billing')
          assert_raises(SyntaxError) { visit('/extra') }
        end
        write('services/extra.rb', "class ReloaderExtra; end\n")
        assert_equal %w[ReloaderExtra new], bodies('/extra', '/order')
      end

      it 'should not find the application ahead of its turn when that requires an excluded file' do
        write('steady/extra.rb', "ReloaderRuns << :extra\n")
        edit('app/app.rb', 'module', "require '#{@dir}/steady/extra'\nmodule")
        write('lib/reloader_probe.rb', "module ReloaderProbe; SEEN = defined?(ReloaderShop).inspect; end\n")
        write('services/broken.rb', "oops\n")
        write('app/controllers/probe.rb', <<-RUBY)
          ReloaderShop::App.get(:probe) { ReloaderProbe::SEEN }
          ReloaderShop::App.get(:broken) { Padrino.require_dependencies('#{@dir}/services/broken.rb') }
        RUBY
        start
        assert_raises(NameError) { visit('/broken') }
        %w[old one two].each_cons(2) do |from, to|
          edit_order(from, to)
          assert_equal ['nil', "invoice#{to}"], bodies('/probe', '/billing')
        end
      end

      it 'should see the repair of a file that a part comes to require, though no page fails meanwhile' do
        write('services/note.rb', "class ReloaderInvoice; def self.label; 'noted'; end; end\n")
        edit('app/controllers/billing.rb', 'ReloaderBilling.label', "require '#{@dir}/services/note'; ReloaderBilling.label")
        assert_equal %w[notedold], bodies('/billing')
        write('services/number.rb', "ReloaderInvoice::NUMBER = 1\nraise 'broken'\n")
        edit('app/controllers/billing.rb', "require '#{@dir}/services/note'; ", '')
        assert_equal %w[notedold], bodies('/billing')
        edit('services/note.rb', 'class', "require '#{@dir}/services/number'\nclass")
        2.times { assert_equal %w[invoiceold], bodies('/billing') }
        edit('services/number.rb', "raise 'broken'\n", '')
        assert_equal %w[notedold], bodies('/billing')
      end

      it 'should forget a broken file that none requires any more' do
        write('services/number.rb', "raise 'broken'\n")
        edit('services/invoice.rb', 'class', "require '#{@dir}/services/number'\nclass")
        Padrino.logger = Logger.new(log = StringIO.new)
        assert_equal %w[old], bodies('/order')
        assert_includes log.string, "Couldn't load #{@dir}/services/number.rb, #{@dir}/services/invoice.rb: broken (RuntimeError)"
        edit('services/invoice.rb', "require '#{@dir}/services/number'\n", '')
        log.truncate(0)
        assert_equal %w[invoiceold], bodies('/billing')
        refute_includes log.string, "Couldn't load"
      ensure
        Padrino.logger = nil
      end

      describe 'where one adds a method to a model' do
        before do
          write('services/total.rb', "class ReloaderOrder; def self.total; 'total'; end; end\n")
          write('steady/totals.rb', "require '#{@dir}/services/total'\nmodule ReloaderTotals; def self.label; ReloaderOrder.total; end; end\n")
          write('app/controllers/total.rb', "ReloaderShop::App.get(:total) { require '#{@dir}/steady/totals'; ReloaderTotals.label }\n")
          assert_equal %w[total], bodies('/total')
        end

        after do
          Object.send(:remove_const, :ReloaderTotals) if Object.const_defined?(:ReloaderTotals)
        end

        { 'lib' => 'lib/early.rb', 'a model' => 'models/early.rb', 'a controller' => 'app/controllers/early.rb', 'config/apps.rb' => 'config/apps.rb' }.each do |name, early|
          it "should have it when #{name} comes to call it" do
            before = File.exist?("#{@dir}/#{early}") ? File.read("#{@dir}/#{early}") : ''
            write(early, "require '#{@dir}/steady/totals'\nclass ReloaderEarly; LABEL = ReloaderOrder.total; end\n#{before}")
            %w[old new newer].each_cons(2) do |from, to|
              edit_order(from, to)
              assert_equal [to, 'total', "invoice#{to}"], bodies('/order', '/total', '/billing')
              assert_equal 'total', ReloaderEarly::LABEL
            end
          end
        end

        it 'should load the model first, which waits for another one of them' do
          write('models/reloader_order.rb', "class ReloaderOrder < ReloaderInvoice; def label; 'old'; end; end\n")
          %w[old new newer].each_cons(2) do |from, to|
            assert_equal [from, 'total', "invoice#{from}"], bodies('/order', '/total', '/billing')
            write('models/total.rb', "require '#{@dir}/steady/totals'\nclass ReloaderEarly; LABEL = ReloaderOrder.total; end\n")
            edit_order(from, to)
          end
          assert_equal %w[newer total], bodies('/order', '/total')
        end

        it 'should load the model first when a hook of the boot names another one of them' do
          Padrino.before_load { ReloaderBilling.name && ReloaderInvoice.label if defined?(ReloaderBilling) }
          %w[old new newer].each_cons(2) do |from, to|
            edit_order(from, to)
            assert_equal [to, 'total', "invoice#{to}"], bodies('/order', '/total', '/billing')
          end
        end
      end

      { 'a thread' => -> { Thread.new { ReloaderBilling.label }.value }, 'a fiber' => -> { Enumerator.new { |list| list << ReloaderBilling.label }.next } }.each do |name, code|
        it "should have them when a hook names one in #{name} of its own" do
          Padrino.after_load { code.call if defined?(ReloaderBilling) }
          %w[old new newer].each_cons(2) do |from, to|
            edit_order(from, to)
            assert_equal [to, "invoice#{to}"], bodies('/order', '/billing')
          end
        end
      end

      it 'should show the error of a file of lib, also when a request was the first to require it' do
        write('app/controllers/later.rb', "ReloaderShop::App.get(:later) { $reloader_edit.call; require '#{@dir}/steady/later'; ReloaderLater.label }\n")
        $reloader_edit = lambda do
          write('steady/later.rb', "require '#{@dir}/lib/late'\nmodule ReloaderLater; def self.label; ReloaderLate.label; end; end\n")
          write('lib/late.rb', "class ReloaderLate; def self.label; 'late'; end; end\n")
        end
        assert_equal %w[late], bodies('/later')
        $reloader_edit = -> {}
        assert_equal %w[late old], bodies('/later', '/order')
        edit('lib/late.rb', 'class', "raise 'broken'\nclass")
        assert_equal 'broken', assert_raises(RuntimeError) { visit('/order') }.message
      ensure
        Object.send(:remove_const, :ReloaderLater) if Object.const_defined?(:ReloaderLater)
      end

      it 'should not give one to a file of lib that goes on without it as at a restart' do
        write('lib/early.rb', <<-RUBY)
          class ReloaderEarly
            LABEL = (ReloaderInvoice.label rescue 'none')
            SCOPED = (Object.const_get("\#{name}::ReloaderInvoice") rescue 'none')
          end
        RUBY
        assert_equal %w[old invoiceold], bodies('/order', '/billing')
        assert_equal %w[none none], [ReloaderEarly::LABEL, ReloaderEarly::SCOPED]
      end

      it 'should load one again in its place once it is repaired' do
        write('steady/late.rb', "require '#{@dir}/services/late'\nmodule ReloaderSteady; def self.label; ReloaderLate.label; end; end\n")
        write('services/late.rb', "class ReloaderLate < Struct.new(:id); def self.label; 'late'; end; end\n")
        write('lib/early.rb', "require '#{@dir}/steady/late'\nclass ReloaderLate; def self.early; end; end\n")
        write('app/controllers/late.rb', "ReloaderShop::App.get(:late) { ReloaderSteady.label }\n")
        assert_equal %w[late old], bodies('/late', '/order')
        edit('services/late.rb', 'class', "raise 'broken'\nclass")
        assert_equal %w[old], bodies('/order')
        edit('services/late.rb', "raise 'broken'\n", '')
        assert_equal %w[late old], bodies('/late', '/order')
        write('services/late/part.rb', "class ReloaderLate; class Part; def self.label; 'part'; end; end; end\n")
        edit('services/late.rb', "def self.label; 'late'", "require '#{@dir}/services/late/part'; def self.label; Part.label")
        assert_equal %w[part old], bodies('/late', '/order')
        edit('services/late.rb', 'class', "raise 'broken'\nclass")
        assert_equal %w[old], bodies('/order')
        edit('services/late.rb', "raise 'broken'\n", '')
        assert_equal %w[part old], bodies('/late', '/order')
      ensure
        Object.send(:remove_const, :ReloaderSteady) if Object.const_defined?(:ReloaderSteady)
      end

      it 'should load one again in its place though its part came without it while it was broken' do
        write('steady/late.rb', "require '#{@dir}/services/late'\nmodule ReloaderSteady; def self.label; ReloaderLate.label; end; end\n")
        write('services/late/part.rb', "class ReloaderLate; class Part; def self.label; 'part'; end; end; end\n")
        write('services/late.rb', "class ReloaderLate < Struct.new(:id); require '#{@dir}/services/late/part'; def self.label; Part.label; end; end\n")
        write('lib/early.rb', "require '#{@dir}/steady/late'\nclass ReloaderLate; def self.early; end; end\n")
        write('app/controllers/late.rb', "ReloaderShop::App.get(:late) { ReloaderSteady.label }\n")
        assert_equal %w[part old], bodies('/late', '/order')
        edit('services/late/part.rb', "'part'", "'piece'")
        assert_equal %w[piece old], bodies('/late', '/order')
        2.times do
          edit('services/late.rb', 'class', '(class')
          assert_equal %w[old], bodies('/order')
          edit('services/late.rb', '(class', 'class')
          assert_equal %w[piece old], bodies('/late', '/order')
        end
      ensure
        Object.send(:remove_const, :ReloaderSteady) if Object.const_defined?(:ReloaderSteady)
      end

      it 'should load one whose part had come before it failed' do
        write('steady/note.rb', "module ReloaderSteady; end\n")
        write('services/late/part.rb', "class ReloaderLate; class Part; def self.label; 'part'; end; end; end\n")
        write('services/late.rb', "class ReloaderLate < Struct.new(:id); require '#{@dir}/services/late/part'; SIZE = ReloaderSize::OLD; def self.label; Part.label; end; end\n")
        write('app/controllers/late.rb', "ReloaderShop::App.get(:late) { require '#{@dir}/steady/note'; require '#{@dir}/services/late'; ReloaderLate.label }\n")
        assert_equal :ReloaderSize, assert_raises(NameError) { visit('/late') }.name
        write('lib/size.rb', "module ReloaderSize; OLD = 1; end\n")
        assert_equal %w[part old], bodies('/late', '/order')
        write('lib/size.rb', "module ReloaderSize; OLD = 2; end\n")
        assert_equal %w[part old], bodies('/late', '/order')
      ensure
        Object.send(:remove_const, :ReloaderSteady) if Object.const_defined?(:ReloaderSteady)
      end

      it 'should stop for an interrupt while one of them loads' do
        write('steady/late.rb', "require '#{@dir}/services/late'\nmodule ReloaderSteady; def self.label; ReloaderLate.label; end; end\n")
        write('services/late.rb', "class ReloaderLate; def self.label; 'late'; end; end\n")
        write('lib/early.rb', "require '#{@dir}/steady/late'\n")
        write('app/controllers/late.rb', "ReloaderShop::App.get(:late) { ReloaderSteady.label }\n")
        assert_equal %w[late], bodies('/late')
        $reloader_stop = [Interrupt]
        edit('services/late.rb', 'class', "raise $reloader_stop.pop if $reloader_stop&.any?\nclass")
        assert_raises(Interrupt) { visit('/order') }
        assert_equal %w[late old], bodies('/late', '/order')
      ensure
        $reloader_stop = nil
        Object.send(:remove_const, :ReloaderSteady) if Object.const_defined?(:ReloaderSteady)
      end

      it 'should find one that a singleton class names, and show the line that names one that is nowhere' do
        write('services/invoice.rb', "class ReloaderInvoice; class Line; def self.label; 'line'; end; end; def self.label; Line.label; end; end\n")
        assert_equal %w[lineold], bodies('/billing')
        write('lib/early.rb', "class ReloaderInvoice; class << self; def early; Line.label; end; end; EARLY = early; end\n")
        assert_equal %w[old lineold], bodies('/order', '/billing')
        assert_equal 'line', ReloaderInvoice::EARLY
        assert_equal ::Module, ::Module.instance_method(:const_missing).owner
        write('lib/early.rb', "\nReloaderNowhere\n")
        error = assert_raises(NameError) { visit('/order') }
        assert_equal :ReloaderNowhere, error.name
        assert_match(%r{\A#{@dir}/lib/early.rb:2:}, error.backtrace.grep_v(%r{\Aorg/jruby}).first)
      end

      %w[app/controllers/early.rb lib/early.rb].each do |early|
        it "should answer the other pages when one breaks that #{early} no longer needs" do
          write('services/late.rb', "class ReloaderLate; def self.label; 'late'; end; end\n")
          write('steady/late.rb', "require '#{@dir}/services/late'\nmodule ReloaderSteady; def self.label; ReloaderLate.label; end; end\n")
          write('app/controllers/late.rb', "ReloaderShop::App.get(:late) { ReloaderSteady.label }\n")
          assert_equal %w[old], bodies('/order')
          write(early, "require '#{@dir}/steady/late'\nReloaderSteady.label\n")
          assert_equal %w[late old], bodies('/late', '/order')
          edit(early, "\nReloaderSteady.label", '')
          assert_equal %w[late old], bodies('/late', '/order')
          ["raise 'broken'", 'typo'].each do |broken|
            edit('services/late.rb', "'late'; end; end", "'late'; end; end; #{broken}")
            assert_equal %w[old invoiceold], bodies('/order', '/billing')
            assert_equal :ReloaderLate, assert_raises(NameError) { visit('/late') }.name
            edit('services/late.rb', "; #{broken}", '')
            assert_equal %w[late old], bodies('/late', '/order')
          end
          write(early, "require '#{@dir}/steady/late'\nReloaderSteady.label\n")
          assert_equal %w[late old], bodies('/late', '/order')
          edit('services/late.rb', "'late'; end; end", "'late'; end; end; raise 'broken'")
          assert_equal 'broken', assert_raises(RuntimeError) { visit('/order') }.message
          edit(early, "\nReloaderSteady.label", '')
          assert_equal %w[old invoiceold], bodies('/order', '/billing')
        ensure
          Object.send(:remove_const, :ReloaderSteady) if Object.const_defined?(:ReloaderSteady)
        end
      end

      it 'should not load the project again for a page that is not there while one of them is broken' do
        write('services/invoice.rb', "class ReloaderInvoice; end\noops\n")
        assert_equal %w[old], bodies('/order')
        loads = Padrino::Reloader.loads
        2.times do
          assert_equal 404, visit('/nothing').status
          assert_equal %w[old], bodies('/order')
        end
        assert_equal loads, Padrino::Reloader.loads
      end

      it 'should leave nothing to autoload when the reloader starts over' do
        edit_order
        assert_equal %w[new], bodies('/order')
        in_project { Padrino.clear! }
        refute Object.const_defined?(:ReloaderInvoice)
        refute Object.const_defined?(:ReloaderDocument)
      end

      it 'should leave a file to the request that needs another one of that first' do
        File.rename("#{@dir}/services/document.rb", "#{@dir}/services/paper.rb")
        edit('app/controllers/billing.rb', 'services/document', 'services/paper')
        assert_equal %w[old invoiceold], bodies('/order', '/billing')
        edit_order
        assert_equal %w[new invoicenew], bodies('/order', '/billing')
      end

      describe 'where one requires a part inside its class' do
        before do
          write('services/invoice.rb', <<-RUBY)
            class ReloaderInvoice < ReloaderDocument
              require '#{@dir}/services/invoice/line'
              def self.label
                line + NOTE
              end
            end
          RUBY
          write('services/invoice/line.rb', "class ReloaderInvoice\n  NOTE = 'line'\n  def self.line; 'invoice '; end\nend\n")
          start
          assert_equal ['invoice lineold'], bodies('/billing')
        end

        it 'should load that one first' do
          %w[old new newer].each_cons(2) do |from, to|
            edit_order(from, to)
            assert_equal [to, "invoice line#{to}"], bodies('/order', '/billing')
          end
          edit('services/invoice/line.rb', "'line'", "'row'")
          assert_equal ['invoice rownewer'], bodies('/billing')
        end

        it 'should find the whole class while the project loads, whichever file opens it first' do
          write('services/invoice.rb', "require '#{@dir}/services/invoice/line'\nclass ReloaderInvoice; def self.label; line + NOTE; end; end\n")
          write('app/controllers/early.rb', "ReloaderShop::App.get(:early) { settings.early }\n")
          start
          assert_equal ['invoice lineold'], bodies('/billing')
          edit('app/controllers/early.rb', 'ReloaderShop', "ReloaderShop::App.set :early, ReloaderBilling.label\nReloaderShop")
          assert_equal ['invoice lineold', 'invoice lineold'], bodies('/early', '/billing')
          edit_order
          assert_equal ['invoice linenew', 'invoice linenew'], bodies('/early', '/billing')
          start
          edit_order('new', 'newer')
          assert_equal ['invoice linenewer', 'invoice linenewer'], bodies('/early', '/billing')
        end

        it 'should have both again after each edit when a file of lib needs them' do
          write('lib/early.rb', "require '#{@dir}/steady/billing'\nclass ReloaderEarly; LABEL = ReloaderInvoice.label; end\n")
          %w[old new newer].each_cons(2) do |from, to|
            edit_order(from, to)
            assert_equal [to, "invoice line#{to}"], bodies('/order', '/billing')
          end
        end

        it 'should have both again when it is deleted and comes back' do
          File.rename("#{@dir}/services/invoice.rb", "#{@dir}/invoice.txt")
          edit_order
          assert_raises(LoadError, NoMethodError) { visit('/billing') }
          File.rename("#{@dir}/invoice.txt", "#{@dir}/services/invoice.rb")
          assert_equal ['invoice linenew'], bodies('/billing')
        end

        it 'should run both again when it waited for another file' do
          write('services/customer.rb', "class ReloaderCustomer; TITLE = ' for you '; end\n")
          edit('services/invoice.rb', 'def self', "TITLE = ReloaderCustomer::TITLE\ndef self")
          edit('services/invoice.rb', '+ NOTE', '+ NOTE + TITLE')
          edit('app/controllers/billing.rb', "require '#{@dir}/services/document'", "require '#{@dir}/services/customer'; require '#{@dir}/services/document'")
          assert_equal ['invoice line for you old'], bodies('/billing')
          edit_order
          assert_equal ['new', 'invoice line for you new'], bodies('/order', '/billing')
        end

        it 'should leave nothing of them when the part fails, also when they did not have it before' do
          skip "JRuby can't declare an autoload again once its file failed" if RUBY_ENGINE == 'jruby'
          write('app/controllers/invoice.rb', <<-RUBY)
            autoload :ReloaderInvoice, '#{@dir}/services/invoice'
            autoload :ReloaderTax, '#{@dir}/services/tax'
            ReloaderShop::App.get(:invoice) { ReloaderInvoice.name }
            ReloaderShop::App.get(:tax) { ReloaderTax.name }
          RUBY
          assert_equal %w[ReloaderInvoice], bodies('/invoice')
          write('services/tax.rb', "class ReloaderTax < ReloaderDocument\n  RATE = oops\nend\n")
          edit('services/invoice.rb', 'require', "require '#{@dir}/services/tax'\nrequire")
          %w[/tax /invoice /tax].each { |path| assert_raises(NameError, path) { visit(path) } }
          assert_equal %w[old], bodies('/order')
          edit('services/tax.rb', 'oops', '1')
          assert_equal ['ReloaderTax', 'ReloaderInvoice', 'invoice lineold'], bodies('/tax', '/invoice', '/billing')
        end
      end

      it 'should load one that opens the class of another after that' do
        write('services/patch.rb', "class ReloaderInvoice; def self.label; 'patched'; end; end\n")
        edit('app/controllers/billing.rb', "require '#{@dir}/steady/billing'", "require '#{@dir}/services/patch'; require '#{@dir}/steady/again'")
        write('steady/again.rb', "require '#{@dir}/steady/billing'\n")
        start
        assert_equal %w[patchedold], bodies('/billing')
        edit_order
        assert_equal %w[new patchednew], bodies('/order', '/billing')
      end

      it 'should show the error of such a file to that request only, until it is repaired' do
        edit('services/invoice.rb', 'def self', 'oops; def self')
        assert_equal %w[old], bodies('/order')
        2.times { assert_equal :oops, assert_raises(NameError) { visit('/billing') }.name }
        edit_order
        assert_equal %w[new], bodies('/order')
        edit('services/invoice.rb', "oops; def self.label; 'invoice'", "def self.label; 'paid'")
        assert_equal %w[new paidnew], bodies('/order', '/billing')
      end

      it 'should load a file again that an earlier request required ahead of it' do
        write('steady/late.rb', "require '#{@dir}/services/bill'\nmodule ReloaderLate; def self.label; ReloaderBill.label; end; end\n")
        write('services/bill.rb', "class ReloaderBill; def self.label; 'bill'; end; end\n")
        write('app/controllers/late.rb', <<-RUBY)
          ReloaderShop::App.get(:bill) { require '#{@dir}/services/bill'; ReloaderBill.label }
          ReloaderShop::App.get(:late) { require '#{@dir}/steady/late'; ReloaderLate.label }
          ReloaderShop::App.get(:folder) { Padrino.require_dependencies('#{@dir}/services/bill.rb'); ReloaderBill.label }
        RUBY
        start
        assert_equal %w[bill bill], bodies('/bill', '/late')
        edit_order
        assert_equal %w[bill new], bodies('/late', '/order')
        edit('services/bill.rb', "'bill'", "'paid'")
        assert_equal %w[paid], bodies('/late')
        edit('services/bill.rb', 'def self', 'def (; def self')
        2.times { assert_raises(SyntaxError) { visit('/folder') } }
        edit('services/bill.rb', 'def (; def self', 'def self')
        assert_equal %w[paid], bodies('/late')
      ensure
        Object.send(:remove_const, :ReloaderLate)
      end

      it 'should leave them to another request that loads their folder, too' do
        write('app/controllers/all.rb', "ReloaderShop::App.get(:all) { Padrino.require_dependencies('#{@dir}/services/*.rb'); ReloaderInvoice.label }\n")
        assert_equal %w[invoiceold], bodies('/billing')
        File.rename("#{@dir}/services/document.rb", "#{@dir}/services/paper.rb")
        assert_equal %w[old invoice], bodies('/order', '/all')
        edit_order
        assert_equal %w[invoice new], bodies('/all', '/order')
      end
    end

    it 'should load what a file of an excluded folder required during a request again once it is repaired' do
      write('services/invoice.rb', "class ReloaderInvoice; def self.label; 'invoice'; end; end\n")
      write('steady/billing.rb', "require '#{@dir}/services/invoice'\nmodule ReloaderBilling; def self.label; ReloaderInvoice.label; end; end\n")
      write('config/boot.rb', "Padrino::Reloader.exclude << '#{@dir}/steady'\n")
      load "#{@dir}/config/boot.rb"
      write('app/controllers/billing.rb', "ReloaderShop::App.get(:billing) { require '#{@dir}/steady/billing'; ReloaderBilling.label }\n")
      start
      assert_equal %w[invoice], bodies('/billing')
      edit('services/invoice.rb', 'def self', 'oops; def self')
      assert_equal %w[old], bodies('/order')
      assert_raises(NameError) { visit('/billing') }
      edit('services/invoice.rb', "oops; def self.label; 'invoice'", "def self.label; 'paid'")
      assert_equal %w[paid], bodies('/billing')
    ensure
      Padrino::Reloader.exclude.delete("#{@dir}/steady")
      Object.send(:remove_const, :ReloaderBilling) if Object.const_defined?(:ReloaderBilling)
    end

    it 'should not load what a request required ahead of a file of config by itself' do
      write('services/invoice.rb', "class ReloaderInvoice; def self.label; 'invoice'; end; end\n")
      write('config/settings.rb', "RELOADER_SETTINGS = 'set' unless defined?(RELOADER_SETTINGS)\n")
      write('app/controllers/billing.rb', "ReloaderShop::App.get(:billing) { require '#{@dir}/services/invoice'; require '#{@dir}/config/settings'; ReloaderInvoice.label }\n")
      start
      assert_equal %w[invoice], bodies('/billing')
      edit_order
      assert_equal %w[new], bodies('/order')
      refute Object.const_defined?(:ReloaderInvoice)
      assert_equal %w[invoice], bodies('/billing')
    ensure
      Object.send(:remove_const, :RELOADER_SETTINGS) if Object.const_defined?(:RELOADER_SETTINGS)
    end

    describe 'with a folder that a request loads with require_dependencies' do
      before do
        write('services/bill.rb', "class ReloaderBill < ReloaderDocument; def self.label; \"bill \#{NAME}\"; end; end\n")
        write('services/document.rb', "class ReloaderDocument; sleep 0.2; NAME = 'one'; end\n")
        write('app/controllers/bill.rb', "ReloaderShop::App.get(:bill) { Padrino.require_dependencies('#{@dir}/services/*.rb'); ReloaderBill.label }\n")
        start
      end

      it 'should reload after requests that loaded it together' do
        in_project { Array.new(3) { Thread.new { Rack::MockRequest.new(@front).get('/bill') }.tap { sleep 0.05 } }.each(&:join) }
        edit_order
        assert_equal ['new', 'bill one'], bodies('/order', '/bill')
        edit('services/document.rb', 'one', 'two')
        assert_equal ['new', 'bill two'], bodies('/order', '/bill')
      end

      it 'should leave the classes of a file that failed to another request that loads it now' do
        write('services/document.rb', "class ReloaderDocument; NAME = 'one'; end\n")
        write('services/bill.rb', <<-BILL)
          require '#{@dir}/services/document'
          sleep 0.2
          raise NameError, 'waits' if ($reloader_tries += 1) == 1
          class ReloaderBill < ReloaderDocument; def self.label; NAME; end; end
          sleep 0.2
        BILL
        $reloader_tries = 0
        in_project do
          requests = Array.new(2) { Thread.new { Rack::MockRequest.new(@front).get('/bill').body }.tap { sleep 0.05 } }
          # The first one cleans up once the second one has the class.
          Padrino::Reloader.const_get(:RECORDS).synchronize { 200.times { Object.const_defined?(:ReloaderBill) ? break : sleep(0.01) } }
          assert_equal(%w[one one], requests.map(&:value))
        end
        assert_equal ['one'], bodies('/bill')
      ensure
        $reloader_tries = nil
      end

      it 'should reload all of it after an edit that a request came too early for' do
        assert_equal ['bill one'], bodies('/bill')
        edit('services/document.rb', 'one', 'two')
        @minutes -= 1 # the last look at the files was less than a second ago
        visit('/bill')
        assert_equal ['bill two'], bodies('/bill')
      end

      it 'should start a file over that needs another one of it' do
        kinds = "class ReloaderBill; include Comparable; Kind = Struct.new(:name); private_constant :Kind; end\n"
        write('services/bill.rb', "#{kinds}class ReloaderBill; RUNS = [*(RUNS if const_defined?(:RUNS)), 1]; NAME = ReloaderDocument::NAME; def self.label; RUNS.size.to_s; end; end\n")
        assert_equal %w[1], bodies('/bill')
        write('services/bill.rb', "class ReloaderBillKind < Struct.new(:name); end\nObject.private_constant :ReloaderBillKind\nclass ReloaderBill < ReloaderDocument; def self.label; NAME; end; end\n")
        assert_equal %w[one], bodies('/bill')
      end
    end

    describe 'with a file that a request loads itself' do
      before do
        write('services/bill.rb', "class ReloaderBill; def self.label; 'one'; end; end\n")
        write('app/controllers/bill.rb', "ReloaderShop::App.get(:bill) { require '#{@dir}/services/bill'; $reloader_meanwhile&.call; ReloaderBill.label }\n")
        start
      end

      after { $reloader_meanwhile = nil }

      it 'should answer when the file goes meanwhile, and find it once it is back' do
        source = File.read("#{@dir}/services/bill.rb")
        $reloader_meanwhile = -> { File.delete("#{@dir}/services/bill.rb") }
        assert_equal %w[one], bodies('/bill')
        $reloader_meanwhile = nil
        write('services/bill.rb', source.sub('one', 'two'))
        assert_equal %w[two], bodies('/bill')
        edit_order
        assert_equal %w[two new], bodies('/bill', '/order')
      end

      it 'should see an edit of the file that comes meanwhile' do
        edited = nil
        $reloader_meanwhile = lambda do
          edit('services/bill.rb', 'one', 'two')
          File.utime(edited = Time.now + 1, edited, "#{@dir}/services/bill.rb")
        end
        assert_equal %w[one], bodies('/bill')
        $reloader_meanwhile = nil
        assert_equal %w[two], bodies('/bill')
        loads = Padrino::Reloader.loads
        assert_equal %w[two two], bodies('/bill', '/bill')
        assert_equal loads, Padrino::Reloader.loads
      end

      it 'should see an edit of the file that comes before another request ends' do
        $reloader_meanwhile = lambda do
          edit('services/bill.rb', 'one', 'two')
          File.utime(now = Time.now, now, "#{@dir}/services/bill.rb")
          sleep 0.02
          Thread.new { Rack::MockRequest.new(@front).get('/order') }.join
        end
        in_project { assert_equal 'one', Rack::MockRequest.new(@front).get('/bill').body }
        $reloader_meanwhile = nil
        assert_equal %w[two], bodies('/bill')
      end

      it 'should reload once for an edit' do
        bodies('/bill')
        edit('services/bill.rb', 'one', 'two')
        File.utime(edited = Time.now + (@minutes * 60) + 30, edited, "#{@dir}/services/bill.rb")
        assert_equal %w[two], bodies('/bill')
        loads = Padrino::Reloader.loads
        assert_equal %w[two], bodies('/bill')
        assert_equal loads, Padrino::Reloader.loads
      end

      it 'should answer while a thread still loads what the project leaves to autoload' do
        $reloader_started, $reloader_waits = Array.new(2) { Queue.new }
        write('lib/report.rb', "autoload :ReloaderReport, '#{@dir}/reports/report'\n")
        write('reports/report.rb', "$reloader_started << 1\n$reloader_waits.pop\nPadrino.require_dependencies('#{@dir}/reports/part.rb')\nclass ReloaderReport; end\n")
        write('reports/part.rb', "class ReloaderPart; end\n")
        start
        report = Thread.new { require "#{@dir}/reports/report" }
        $reloader_started.pop
        first = nil
        finished = a_minute_later { (first = Thread.new { Rack::MockRequest.new(@front).get('/order').body }).join(20) }
        assert finished, 'the first request waits for the file that the thread loads'
        assert_equal 'old', first.value
        $reloader_waits << 1
        assert report.join(20)
        %i[ReloaderReport ReloaderPart].each { |name| assert Object.const_defined?(name), name }
      ensure
        [report, first].compact.each(&:kill)
        $reloader_started = $reloader_waits = nil
      end

      it 'should reload a file that a request had required when another one reloads the code' do
        write('services/bill.rb', "class ReloaderBill < ReloaderOrder; def self.label; new.label; end; end\n")
        $reloader_meanwhile = lambda do
          edit_order
          Padrino.reload!
        end
        assert_raises(NameError) { visit('/bill') }
        $reloader_meanwhile = nil
        assert_equal %w[new], bodies('/bill')
      end

      describe 'while another one reloads the code' do
        before do
          @max_wait = Padrino::Reloader.max_wait
          Padrino::Reloader.max_wait = 0
        end

        after { Padrino::Reloader.max_wait = @max_wait }

        # Runs the code of a request between the after_load hooks of a reload.
        def meanwhile(&block)
          started, reloads, required, reloaded = Array.new(4) { Queue.new }
          write('app/controllers/waits.rb', "ReloaderShop::App.get(:waits) { $reloader_meanwhile.call }\n")
          bodies('/order')
          $reloader_meanwhile = lambda do
            started << 1
            reloads.pop
            block.call
            required << 1
            reloaded.pop
          end
          in_project do
            request = Thread.new { Rack::MockRequest.new(@front).get('/waits') }
            started.pop
            Padrino.after_load { [reloads << 1, required.pop] if request.alive? }
            edit_order
            Padrino.reload!
            reloaded << 1
            request.join
          end
          $reloader_meanwhile = nil
        end

        it 'should reload it on each edit' do
          meanwhile { require "#{@dir}/services/bill" }
          edit('services/bill.rb', 'one', 'two')
          assert_equal %w[two], bodies('/bill')
        end

        it 'should reload it for a file of an excluded folder too' do
          Padrino::Reloader.exclude << "#{@dir}/steady"
          write('steady/report.rb', "module ReloaderReport; def self.label; ReloaderBill.label; end; end\n")
          write('app/controllers/report.rb', "ReloaderShop::App.get(:report) { require '#{@dir}/steady/report'; ReloaderReport.label }\n")
          meanwhile { %w[services/bill steady/report].each { |file| require "#{@dir}/#{file}" } }
          edit('services/bill.rb', 'one', 'two')
          assert_equal %w[two], bodies('/report')
        ensure
          Padrino::Reloader.exclude.delete("#{@dir}/steady")
          Object.send(:remove_const, :ReloaderReport)
        end
      end

      it 'should reload a file again whose time is ahead of the clock, but only once' do
        ahead = Time.now + (86_400 * 365)
        File.utime(ahead, ahead, "#{@dir}/services/bill.rb")
        bodies('/bill', '/bill')
        loads = Padrino::Reloader.loads
        assert_equal %w[one one], bodies('/bill', '/bill')
        assert_equal loads, Padrino::Reloader.loads
      end

      it 'should reload a file that a request requires after the reload of another one' do
        write('app/controllers/long.rb', "ReloaderShop::App.get(:long) { $reloader_meanwhile.call; Padrino.reload!; require '#{@dir}/services/bill'; ReloaderBill.label }\n")
        start
        assert_equal %w[one], bodies('/bill')
        $reloader_meanwhile = -> { edit_order }
        assert_equal %w[one], bodies('/long')
        $reloader_meanwhile = nil
        edit('services/bill.rb', 'one', 'two')
        assert_equal %w[two new], bodies('/bill', '/order')
      end

      it 'should see an edit of a file that a streamed answer required after the request' do
        write('services/document.rb', "class ReloaderDocument; def self.label; 'one'; end; end\n")
        write('app/controllers/late.rb', "ReloaderShop::App.get(:late) { stream { |out| require '#{@dir}/services/document'; out << ReloaderDocument.label } }\n")
        start
        assert_equal %w[one], bodies('/late')
        edit('services/document.rb', 'one', 'two')
        File.utime(edited = Time.now + (@minutes * 60) + 30, edited, "#{@dir}/services/document.rb")
        bodies('/order')
        assert_equal %w[two], bodies('/late')
      end

      it 'should see each edit of a file that a streamed answer requires' do
        write('services/document.rb', "class ReloaderDocument; def self.label; 'v0'; end; end\n")
        write('app/controllers/late.rb', "ReloaderShop::App.get(:late) { stream { |out| require '#{@dir}/services/document'; out << ReloaderDocument.label } }\n")
        start
        assert_equal %w[v0], bodies('/late')
        labels = Array.new(4) do |n|
          edit('services/document.rb', "v#{n}", "v#{n + 1}")
          tick = Padrino::Reloader.instance_variable_get(:@recorded_at) - 0.01 # the file system can lag the clock
          File.utime(tick, tick, "#{@dir}/services/document.rb")
          visit('/late').body
        end
        assert_equal %w[v1 v2 v3 v4], labels
      end

      it 'should reload a file that a thread requires after the request that left it' do
        write('app/controllers/late.rb', "ReloaderShop::App.get(:late) { ReloaderOrder.new.label }\n")
        bodies('/late')
        Thread.new { require "#{@dir}/services/bill" }.join
        bodies('/late')
        edit('services/bill.rb', 'one', 'two')
        assert_equal %w[two], bodies('/bill')
      end
    end

    describe 'when the code sends the application a request as it loads' do
      before do
        Padrino::Reloader.exclude << "#{@dir}/config"
        write('services/bill.rb', "class ReloaderBill; def self.label; 'one'; end; end\n")
        write('app/controllers/bill.rb', "ReloaderShop::App.get(:bill) { require '#{@dir}/services/bill'; ReloaderBill.label }\n")
        write('app/controllers/started.rb', "ReloaderShop::App.get(:started) { [ReloaderStart, ReloaderLater].map(&:label).join(' ') }\n")
        write('config/later.rb', "ReloaderRuns << :later\nclass ReloaderLater; def self.label; 'later'; end; end\n")
        write('config/start.rb', <<-RUBY)
          class ReloaderStart; def self.label; 'start'; end; end
          Padrino.load! || Padrino.require_dependencies(Padrino.dependency_paths)
          $reloader_meanwhile.call
          require '#{@dir}/config/later'
        RUBY
        $reloader_meanwhile = -> { @answer = Rack::MockRequest.new(ReloaderShop::App).get('/bill').body }
      end

      after do
        Padrino::Reloader.exclude.delete("#{@dir}/config")
        $reloader_meanwhile = nil
        %i[ReloaderStart ReloaderLater ReloaderMark].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
      end

      def start(file = 'config/start')
        in_project do
          require "#{@dir}/#{file}"
          @front = Padrino.application
        end
      end

      it 'should keep what config/boot.rb defines around it, and reload what the request required' do
        start
        assert_equal 'one', @answer
        assert_equal ['start later', 'one'], bodies('/started', '/bill')
        edit_order
        assert_equal ['start later', 'new'], bodies('/started', '/order')
        edit('services/bill.rb', 'one', 'two')
        assert_equal ['two', 'start later'], bodies('/bill', '/started')
        assert_equal [:later], ReloaderRuns
      end

      { 'itself' => :call.to_proc, 'in a thread' => ->(visit) { Thread.new(&visit).join } }.each do |how, by|
        it "should load what a file of an excluded folder required for it again, when it sends that #{how}" do
          Padrino::Reloader.exclude << "#{@dir}/steady"
          write('steady/billing.rb', "require '#{@dir}/services/bill'\nmodule ReloaderBilling; def self.label; ReloaderBill.label; end; end\n")
          write('app/controllers/billing.rb', "ReloaderShop::App.get(:billing) { require '#{@dir}/steady/billing'; ReloaderBilling.label }\n")
          $reloader_meanwhile = -> { by.call(-> { @answer = Rack::MockRequest.new(ReloaderShop::App).get('/billing').body }) }
          start
          assert_equal 'one', @answer
          edit_order
          assert_equal %w[one new], bodies('/billing', '/order')
          edit('services/bill.rb', 'one', 'two')
          assert_equal %w[two], bodies('/billing')
          edit_order('new', 'newer')
          assert_equal %w[two newer], bodies('/billing', '/order')
        ensure
          Padrino::Reloader.exclude.delete("#{@dir}/steady")
          Object.send(:remove_const, :ReloaderBilling)
        end
      end

      it 'should see an edit of what the request required ahead of the first visit' do
        start
        edit('services/bill.rb', 'one', 'two')
        File.utime(Time.now, Time.now, "#{@dir}/services/bill.rb")
        assert_equal ['two', 'start later', 'two'], bodies('/bill', '/started', '/bill')
        assert_equal [:later], ReloaderRuns
      end

      %w[config/start start].each do |file|
        it "should keep what #{file}.rb defines when a thread sends it meanwhile" do
          answer = $reloader_meanwhile
          $reloader_meanwhile = -> { Thread.new(&answer).join }
          File.rename("#{@dir}/config/start.rb", "#{@dir}/#{file}.rb")
          start(file)
          assert_equal 'one', @answer
          assert_equal ['start later', 'one'], bodies('/started', '/bill')
          %w[old new newer].each_cons(2) do |from, to|
            edit_order(from, to)
            assert_equal ['start later', to, 'one'], bodies('/started', '/order', '/bill')
          end
          edit('services/bill.rb', 'one', 'two')
          assert_equal ['two', 'start later'], bodies('/bill', '/started')
          assert_equal [:later], ReloaderRuns
        end

        it "should keep what #{file}.rb defines when a thread's request ends after it" do
          write('app/controllers/slow.rb', "ReloaderShop::App.get(:slow) { $reloader_begun << 1; $reloader_ended.pop; require '#{@dir}/services/bill'; ReloaderBill.label }\n")
          $reloader_begun = Queue.new
          $reloader_ended = Queue.new
          request = nil
          $reloader_meanwhile = lambda do
            request = Thread.new { Rack::MockRequest.new(ReloaderShop::App).get('/slow').body }
            $reloader_begun.pop
          end
          File.rename("#{@dir}/config/start.rb", "#{@dir}/#{file}.rb")
          start(file)
          assert_equal('one', in_project { $reloader_ended << 1; request.value })
          assert_equal ['start later'], bodies('/started')
          edit_order
          assert_equal ['start later', 'new'], bodies('/started', '/order')
          edit('services/bill.rb', 'one', 'two')
          assert_equal ['two', 'start later'], bodies('/bill', '/started')
          assert_equal [:later], ReloaderRuns
        ensure
          $reloader_begun = $reloader_ended = nil
        end
      end

      [true, false].each do |first|
        it "should load again what the server requires while a thread's request runs, when the first visit comes #{first ? 'before' : 'after'} its end" do
          write('app/controllers/slow.rb', "ReloaderShop::App.get(:slow) { $reloader_begun << 1; $reloader_ended.pop; 'slow' }\n")
          write('app/controllers/note.rb', "ReloaderShop::App.get(:note) { ReloaderNote.label }\n")
          write('services/note.rb', "class ReloaderNote; def self.label; 'one'; end; end\n")
          File.write("#{@dir}/config/start.rb", "\nrequire '#{@dir}/services/note'\n", mode: 'a')
          $reloader_begun = Queue.new
          $reloader_ended = Queue.new
          request = nil
          $reloader_meanwhile = lambda do
            request = Thread.new { Rack::MockRequest.new(ReloaderShop::App).get('/slow').body }
            $reloader_begun.pop
          end
          start
          assert_equal %w[one], bodies('/note') if first
          assert_equal('slow', in_project { $reloader_ended << 1; request.value })
          assert_equal %w[one], bodies('/note')
          edit_order
          assert_equal %w[one new], bodies('/note', '/order')
          edit('services/note.rb', 'one', 'two')
          assert_equal ['two', 'start later'], bodies('/note', '/started')
        ensure
          $reloader_begun = $reloader_ended = nil
          Object.send(:remove_const, :ReloaderNote) if Object.const_defined?(:ReloaderNote)
        end
      end

      it 'should reload what the request of a thread required, when that one ends after the first visit' do
        write('app/controllers/slow.rb', "ReloaderShop::App.get(:slow) { require '#{@dir}/services/bill'; $reloader_begun << 1; $reloader_ended.pop; ReloaderBill.label }\n")
        $reloader_begun = Queue.new
        $reloader_ended = Queue.new
        request = nil
        $reloader_meanwhile = lambda do
          request = Thread.new { Rack::MockRequest.new(ReloaderShop::App).get('/slow').body }
          $reloader_begun.pop
        end
        start
        assert_equal ['start later'], bodies('/started')
        assert_equal('one', in_project { $reloader_ended << 1; request.value })
        assert_equal %w[one], bodies('/bill')
        edit('services/bill.rb', 'one', 'two')
        assert_equal ['two', 'start later'], bodies('/bill', '/started')
        assert_equal [:later], ReloaderRuns
      ensure
        $reloader_begun = $reloader_ended = nil
      end

      [true, false].each do |thread|
        it "should keep what config.ru requires below one that #{thread ? 'a thread' : 'it'} sends" do
          answer = $reloader_meanwhile
          $reloader_meanwhile = -> {}
          write('config/stack.rb', "class ReloaderMark; def self.label; 'stack'; end; end\n")
          write('app/controllers/mark.rb', "ReloaderShop::App.get(:mark) { ReloaderMark.label }\n")
          write('config.ru', "require '#{@dir}/config/start'\n$reloader_meanwhile.call\nrequire '#{@dir}/config/stack'\nrun Padrino.application\n")
          write('config/start.rb', "#{File.read("#{@dir}/config/start.rb")}$reloader_meanwhile = $reloader_later\n")
          $reloader_later = thread ? -> { Thread.new(&answer).join } : answer
          in_project { @front, = Rack::Builder.parse_file("#{@dir}/config.ru") }
          assert_equal 'one', @answer
          assert_equal ['stack', 'start later'], bodies('/mark', '/started')
          edit_order
          assert_equal ['stack', 'start later', 'new'], bodies('/mark', '/started', '/order')
        ensure
          $reloader_later = nil
        end
      end

      it 'should reload a file of config that the request of config/boot.rb required' do
        write('config/bill.rb', "class ReloaderBill; def self.label; 'one'; end; end\n")
        write('app/controllers/bill.rb', "ReloaderShop::App.get(:bill) { require '#{@dir}/config/bill'; ReloaderBill.label }\n")
        start
        assert_equal ['one'], bodies('/bill')
        edit('config/bill.rb', 'one', 'two')
        assert_equal ['two', 'start later'], bodies('/bill', '/started')
      end

      it 'should keep what a new initializer requires around it' do
        write('config/mark.rb', "ReloaderRuns << :mark\nclass ReloaderMark; def self.label; 'mark'; end; end\n")
        write('app/controllers/mark.rb', "ReloaderShop::App.get(:mark) { ReloaderMark.label }\n")
        @paths.unshift("#{@dir}/config/initializers/*.rb")
        start
        bodies('/order')
        write('config/initializers/late.rb', "require '#{@dir}/config/mark'\nPadrino.after_load { $reloader_meanwhile.call }\n")
        %w[old new newer].each_cons(2) do |from, to|
          edit_order(from, to)
          assert_equal [to, 'one', 'mark'], bodies('/order', '/bill', '/mark')
        end
        edit('services/bill.rb', 'one', 'two')
        assert_equal ['two', 'start later'], bodies('/bill', '/started')
        assert_equal %i[later mark], ReloaderRuns
      end

      it 'should take the requests beside a script that loads the project and is a server for those of visitors' do
        write('config/bill.rb', "class ReloaderBill; def self.label; 'one'; end; end\n")
        write('app/controllers/bill.rb', "ReloaderShop::App.get(:bill) { require '#{@dir}/config/bill'; ReloaderBill.label }\n")
        write('server.rb', "$reloader_meanwhile.call\n")
        boot
        in_project { @front = Padrino.application }
        program = $PROGRAM_NAME
        $PROGRAM_NAME = "#{@dir}/server.rb"
        visits = -> { bodies('/bill').tap { edit('config/bill.rb', 'one', 'two') } + bodies('/bill') }
        $reloader_meanwhile = -> { @answer = Thread.new(&visits).value }
        Padrino.stub(:called_from, $PROGRAM_NAME) { require "#{@dir}/server" }
        assert_equal %w[one two], @answer
      ensure
        $PROGRAM_NAME = program
      end

      it 'should take the requests of a script that is a server itself for those of visitors' do
        write('server.rb', "$reloader_meanwhile.call\n")
        boot
        in_project { @front = Padrino.application }
        program = $PROGRAM_NAME
        $PROGRAM_NAME = "#{@dir}/server.rb"
        $reloader_meanwhile = -> { @answer = bodies('/bill').tap { edit('services/bill.rb', 'one', 'two') } + bodies('/bill') }
        require "#{@dir}/server"
        assert_equal %w[one two], @answer
      ensure
        $PROGRAM_NAME = program
      end
    end

    it 'should reload what a request requires ahead of a file that it loads with force' do
      write('services/bill.rb', "class ReloaderBill < ReloaderDocument; end\n")
      write('services/document.rb', "class ReloaderDocument; def self.label; 'one'; end; end\n")
      loading = "require '#{@dir}/services/document'; Padrino.require_dependencies('#{@dir}/services/bill.rb', force: true)"
      write('app/controllers/bill.rb', "ReloaderShop::App.get(:bill) { #{loading}; ReloaderBill.label }\n")
      start
      assert_equal %w[one one], bodies('/bill', '/bill')
      edit_order
      assert_equal %w[one one], bodies('/bill', '/bill')
      edit('services/document.rb', 'one', 'two')
      assert_equal %w[two two], bodies('/bill', '/bill')
      edit('services/document.rb', 'two', 'three')
      assert_equal %w[three], bodies('/bill')
      edit('services/document.rb', 'three', 'four')
      assert_equal %w[four], bodies('/bill')
    end

    it 'should run a file again that a request loads with force' do
      write('services/bill.rb', "class ReloaderBill; @id = object_id; def self.id; @id.to_s; end; end\n")
      write('app/controllers/bill.rb', "ReloaderShop::App.get(:bill) { Padrino.require_dependencies('#{@dir}/services/bill.rb', force: true); ReloaderBill.id }\n")
      start
      refute_equal(*bodies('/bill', '/bill'))
    end

    it 'should start over at once after an error that stopped a file halfway, but not for one that stays' do
      write('services/bill.rb', "class ReloaderBill; end\nraise 'halfway'\n")
      write('steady/bill.rb', "raise 'halfway'\n")
      write('config/boot.rb', "Padrino::Reloader.exclude << '#{@dir}/steady'\n")
      load "#{@dir}/config/boot.rb"
      write('app/controllers/bill.rb', "ReloaderShop::App.get('/bill/:folder') { require \"#{@dir}/\#{params[:folder]}/bill\" }\nReloaderShop::App.get(:loads) { Padrino::Reloader.loads.to_s }\n")
      start
      before = bodies('/loads')
      assert_raises(RuntimeError) { visit('/bill/steady') }
      assert_equal before, bodies('/loads')
      assert_raises(RuntimeError) { visit('/bill/services') }
      @minutes -= 1
      refute_equal before, bodies('/loads')
    ensure
      Padrino::Reloader.exclude.delete("#{@dir}/steady")
    end

    it 'should load what a request loads with require_dependencies again with the next one that does' do
      write('services/document.rb', "class ReloaderDocument; end\n")
      write('services/invoice.rb', "class ReloaderInvoice < ReloaderDocument; def self.label; 'invoice'; end; end\n")
      loading = "require '#{@dir}/services/document'; Padrino.require_dependencies('#{@dir}/services/invoice.rb')"
      write('app/controllers/invoice.rb', "ReloaderShop::App.get(:invoice) { #{loading}; ReloaderInvoice.label }\n")
      start
      assert_equal %w[invoice], bodies('/invoice')
      edit_order
      assert_equal %w[new], bodies('/order')
      refute Object.const_defined?(:ReloaderInvoice)
      assert_equal %w[invoice], bodies('/invoice')
      edit('services/invoice.rb', "'invoice'", "'paid'")
      assert_equal %w[paid new], bodies('/invoice', '/order')
      edit('services/invoice.rb', 'def self', 'oops; def self')
      assert_equal %w[new], bodies('/order')
      assert_equal :oops, assert_raises(NameError) { visit('/invoice') }.name
    end

    it 'should not reload after such an error when reloading is switched off' do
      enabled = Padrino::Reloader.instance_variable_get(:@enabled)
      Padrino::Reloader.enabled = false
      write('services/bill.rb', "raise 'halfway'\n")
      write('app/controllers/bill.rb', "ReloaderRuns << 1\nReloaderShop::App.get(:bill) { require '#{@dir}/services/bill' }\n")
      start
      2.times { assert_raises(RuntimeError) { visit('/bill') } }
      assert_equal [1], ReloaderRuns
    ensure
      Padrino::Reloader.enabled = enabled
    end

    it 'should start over with a file that a Rack application requires and that raised an error halfway' do
      write('services/rate.rb', "class ReloaderRate < Struct.new(:amount)\n  oops\n  def self.label; 'rate'; end\nend\n")
      write('lib/rate_page.rb', "class ReloaderPage; def self.call(_env); require '#{@dir}/services/rate'; [200, {}, [ReloaderRate.label]]; end; end\n")
      write('config/apps.rb', "Padrino.mount('ReloaderPage').to('/page')\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      assert_raises(NameError) { visit('/page') }
      edit('services/rate.rb', "  oops\n", '')
      assert_equal %w[rate old], bodies('/page', '/order')
    end

    it 'should mount an application of lib by its name when its file waits for a model, and show the error in its own' do
      write('lib/reloader_gem.rb', "class ReloaderGem < Padrino::Application\n  set :reload, true\n  set :order, ReloaderOrder\n  get(:label) { settings.order.new.label }\nend\n")
      write('config/apps.rb', "Padrino.mount('ReloaderGem').to('/gem')\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      assert_equal %w[old old], bodies('/order', '/gem/label')
      edit_order
      assert_equal %w[new new], bodies('/order', '/gem/label')
      edit('app/app.rb', 'class App < Padrino::Application', "class App < Padrino::Application\n    oops")
      2.times { assert_equal :oops, assert_raises(NameError) { visit('/order') }.name }
    end

    it 'should load a class from the file that it moves to, out of one that a request requires' do
      write('services/rate.rb', "class ReloaderLine; def self.name; 'line'; end; end\nclass ReloaderRate; LINES = [ReloaderLine].freeze; end\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require '#{@dir}/services/rate'; ReloaderRate::LINES.map(&:name).join }\n")
      start
      %w[models/reloader_line.rb app/helpers/reloader_line.rb].each do |file|
        assert_equal %w[line], bodies('/rate')
        source = File.read("#{@dir}/services/rate.rb")
        write('services/rate.rb', source.lines.last)
        write(file, "class ReloaderLine; def self.name; 'moved'; end; end\n")
        assert_equal %w[old moved], bodies('/order', '/rate')
        edit('services/rate.rb', '.freeze', '.freeze; oops')
        assert_equal %w[old], bodies('/order')
        File.delete("#{@dir}/#{file}")
        write('services/rate.rb', source)
      end
    end

    it 'should find a class again whose file moves to lib while it is broken' do
      write('services/rate.rb', "class ReloaderRate; def self.of; 'rate'; end; end\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require '#{@dir}/services/rate' if params[:old]; ReloaderRate.of }\n")
      start
      assert_equal %w[rate], bodies('/rate?old=1')
      edit('services/rate.rb', 'end; end', 'end')
      assert_equal %w[old], bodies('/order')
      File.delete("#{@dir}/services/rate.rb")
      write('lib/reloader_rate.rb', "class ReloaderRate; def self.of; 'moved'; end; end\n")
      assert_equal %w[moved old], bodies('/rate', '/order')
    end

    it 'should define a class again from the other file that a request requires for it by now' do
      write('services/rate.rb', "class ReloaderRate < Struct.new(:amount); end\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require Dir['#{@dir}/services/*rate.rb'].first; ReloaderRate.members.join }\n")
      start
      assert_equal %w[amount], bodies('/rate')
      File.delete("#{@dir}/services/rate.rb")
      write('services/new_rate.rb', "class ReloaderRate < Struct.new(:price); end\n")
      assert_equal %w[price], bodies('/rate')
    end

    it 'should define a class again with its part, once the file that a request requires is repaired' do
      write('services/rate.rb', "class ReloaderRate < ReloaderOrder\n  require_relative 'rate/word'\nend\n")
      write('services/rate/word.rb', "class ReloaderRate; def self.word; new.label; end; end\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require '#{@dir}/services/rate'; ReloaderRate.word }\n")
      start
      assert_equal %w[old], bodies('/rate')
      [%w[/order old new], %w[/rate new last]].each do |path, from, to|
        edit('services/rate.rb', "word'\n", "word'\n  oops\n")
        path == '/rate' ? assert_raises(NameError) { visit(path) } : visit(path)
        edit_order(from, to)
        assert_equal [to], bodies('/order')
        edit('services/rate.rb', "  oops\n", '')
        assert_equal [to], bodies('/rate')
      end
    end

    it 'should run a file once that a line loads with load, after each edit' do
      write('lib/reloader_marks.rb', "ReloaderMarks = []\n")
      write('services/rate.rb', "ReloaderMarks << 1\nclass ReloaderRate < Struct.new(:x); def self.of; ReloaderOrder.new.label; end; end\n")
      write('app/controllers/rate.rb', <<-RUBY)
        class ReloaderShop::App
          def self.rate; @rate ||= load('#{@dir}/services/rate.rb'); ReloaderRate; end
          get(:rate) { self.class.rate.of + ReloaderMarks.size.to_s }
        end
      RUBY
      start
      assert_equal %w[old1 old1], bodies('/rate', '/rate')
      edit_order
      assert_equal %w[new1 new1], bodies('/rate', '/rate')
      edit_order('new', 'last')
      assert_equal %w[last1], bodies('/rate')
    end

    it 'should load what a request had required for the next one that needs it, whichever that is' do
      mount_with_texts('Gem', reload: false)
      write('services/rate.rb', "class ReloaderRate < Struct.new(:amount); require_relative 'rate_tax'; end\n")
      write('services/rate_tax.rb', "class ReloaderRate; def self.tax; ReloaderOrder.new.label; end; end\n")
      write('Gem/part.rb', "require_relative '../services/rate'\nmodule ReloaderPart; def self.tax; ReloaderRate.tax; end; end\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require '#{@dir}/services/rate'; ReloaderRate.tax }\n")
      write('Gem/controllers/rate.rb', "ReloaderGem.get(:rate) { require_relative '../part'; ReloaderPart.tax }\n")
      start
      assert_equal %w[old old], bodies('/rate', '/Gem/rate')
      edit_order
      assert_equal %w[new new], bodies('/Gem/rate', '/rate')
      write('services/rate.rb', "class ReloaderRate < ReloaderOrder; require_relative 'rate_tax'; end\n")
      assert_equal %w[new new], bodies('/Gem/rate', '/rate')
      edit_order('new', 'last')
      assert_equal %w[last last], bodies('/Gem/rate', '/rate')
    end

    it 'should show the error of a file that a request requires to that request only' do
      write('services/rate.rb', "class ReloaderRate; def self.of; 'rate'; end; end\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require '#{@dir}/services/rate'; ReloaderRate.of }\n")
      start
      assert_equal %w[rate], bodies('/rate')
      edit('services/rate.rb', "'rate'; end", "'late'; end; reloader_missing")
      assert_equal %w[old], bodies('/order')
      assert_raises(NameError) { visit('/rate') }
      edit('services/rate.rb', '; reloader_missing', '')
      assert_equal %w[late old], bodies('/rate', '/order')
    end

    it 'should find what a line of config has autoload find, once a request runs that line' do
      write('services/rate.rb', "class ReloaderRate; def self.of; ReloaderOrder.new.label; end; end\n")
      write('config/rate.rb', "autoload :ReloaderRate, '#{@dir}/services/rate'\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require '#{@dir}/config/rate'; ReloaderRate.of }\n")
      start
      assert_equal %w[old], bodies('/rate')
      edit_order
      assert_equal %w[new], bodies('/rate')
      edit_order('new', 'last')
      assert_equal %w[last], bodies('/rate')
    end

    it 'should run files again that a request loaded by autoload, or that a file no longer requires' do
      write('services/pay.rb', "class ReloaderPay\n  autoload :Bank, '#{@dir}/services/bank.rb'\n  def self.go; 'pay'; end\nend\n")
      write('services/bank.rb', "class ReloaderPay::Bank\n  def self.go; 'old'; end\nend\n")
      write('app/controllers/pay.rb', "ReloaderShop::App.get(:pay) { ReloaderPay.go + ReloaderPay::Bank.go }\n")
      Object.autoload(:ReloaderPay, "#{@dir}/services/pay.rb")
      start
      assert_equal %w[payold], bodies('/pay')
      edit_order
      assert_equal %w[payold new], bodies('/pay', '/order')
      edit('services/bank.rb', 'old', 'new')
      assert_equal %w[paynew], bodies('/pay')
    end

    it 'should load the file of every application before it sets any of them up' do
      write('app/app.rb', "module ReloaderShop; end\nclass ReloaderShop::App < Padrino::Application\n  set :reload, true\nend\n")
      write('desk/app.rb', "class ReloaderDesk < Padrino::Application\n  set :reload, true\nend\n")
      write('app/controllers/both.rb', "ReloaderShop::App.get(:both) { 'shop' }\nReloaderDesk.get(:both) { 'desk' }\n")
      File.delete("#{@dir}/config/apps.rb")
      boot
      in_project do
        Padrino.mount('ReloaderShop::App', app_file: "#{@dir}/app/app.rb").to('/shop')
        Padrino.mount('ReloaderDesk', app_file: "#{@dir}/desk/app.rb").to('/desk')
        @front = Padrino.application
      end
      edit_order
      assert_equal %w[shop desk new], bodies('/shop/both', '/desk/both', '/shop/order')
    end

    it 'should load an application again with reload! that config/boot.rb required and nothing mounts' do
      write('solo/app.rb', "class ReloaderSolo < Padrino::Application\n  set :reload, true\n  get(:solo) { 'old' }\nend\n")
      require "#{@dir}/solo/app.rb"
      Padrino::Reloader.lock!
      ReloaderSolo.set :app_file, "#{@dir}/solo/app.rb"
      start
      solo = ReloaderSolo
      File.write("#{@dir}/solo/app.rb", File.read("#{@dir}/solo/app.rb").sub('old', 'new'))
      in_project { solo.reload! }
      assert_equal 'new', visit('/solo', ReloaderSolo).body
      assert_equal 'new', visit('/solo', solo).body
    end

    # Writes an application that is loaded before config/apps.rb names it, by the block.
    def write_widget(source = "module ReloaderWidget; NAME = 'widget'; end\nrequire_relative 'widget/app'\n")
      write('vendor/widget.rb', source)
      write('vendor/widget/app.rb', "module ReloaderWidget\n  class App < Padrino::Application\n    set :reload, true\n" \
                                    "    get('/') { \"\#{word} \#{ReloaderOrder.new.label}\" }\n    helpers { def word; 'one'; end }\n  end\nend\n")
      apps = File.read("#{@dir}/config/apps.rb")
      write('config/apps.rb', "Padrino.mount('ReloaderWidget::App').to('/widget')\n#{apps}")
    end

    { 'config/boot.rb' => ->(file) { require(file) && Padrino::Reloader.lock! },
      'an initializer' => ->(file) { @paths.unshift(write('config/initializers/widget.rb', "require '#{file}'\n")) } }.each do |name, load|
      it "should load an application again that #{name} loaded and config/apps.rb only names" do
        write_widget
        instance_exec("#{@dir}/vendor/widget.rb", &load)
        start
        loads = Padrino::Reloader.loads
        assert_equal ['one old', 'old'], bodies('/widget/', '/order')
        assert_equal loads, Padrino::Reloader.loads
        edit_order
        assert_equal ['one new', 'new'], bodies('/widget/', '/order')
        edit('vendor/widget/app.rb', "'one'", "'two'")
        assert_equal ['two new', 'new'], bodies('/widget/', '/order')
        edit_order('new', 'last')
        assert_equal ['two last', 'last'], bodies('/widget/', '/order')
        edit('config/apps.rb', '/widget', '/gadget')
        assert_equal ['two last', 'last'], bodies('/gadget/', '/order')
      end
    end

    %w[Padrino::Application Sinatra::Base].each do |parent|
      { 'config/boot.rb' => ->(file) { require(file) && Padrino::Reloader.lock! },
        'config/boot.rb with require_dependencies' => ->(file) { Padrino.require_dependencies(file) || Padrino::Reloader.lock! },
        'an initializer' => ->(file) { initializer("require '#{file}'\n") },
        'a before_load block' => ->(file) { Padrino.before_load { require(file) } } }.each do |name, load|
        it "should load a part of a #{parent} again that #{name} loaded ahead of it" do
          write('web/helpers/reloader_money.rb', "module ReloaderMoney\n  def money; 'one'; end\nend\n")
          write('web/app.rb', "class ReloaderWeb < #{parent}\n  set :reload, true\n  helpers ReloaderMoney\n" \
                              "  get('/') { \"\#{money} \#{ReloaderOrder.new.label}\" }\nend\n")
          write('config/apps.rb', "Padrino.mount('ReloaderWeb', app_file: '#{@dir}/web/app.rb').to('/web')\n#{File.read("#{@dir}/config/apps.rb")}")
          instance_exec("#{@dir}/web/helpers/reloader_money.rb", &load)
          start
          assert_equal ['one old', 'old'], bodies('/web/', '/order')
          edit_order
          assert_equal ['one new', 'new'], bodies('/web/', '/order')
          edit('web/helpers/reloader_money.rb', "'one'", "'two'")
          assert_equal ['two new', 'new'], bodies('/web/', '/order')
          break_and_repair('web/app.rb', 2)
          edit_order('new', 'last')
          assert_equal ['two last', 'last'], bodies('/web/', '/order')
        end
      end
    end

    it 'should not load a part that an application requires once the application is no longer mounted' do
      write('app/helpers/part.rb', "ReloaderRuns << :part\nReloaderShop::App.helpers { def part; end }\n")
      write('app/app.rb', "#{File.read("#{@dir}/app/app.rb")}require_relative 'helpers/part'\n")
      other = "Padrino.mount('ReloaderOther', app_obj: ->(_) { [200, {}, ['other']] }).to('/other')\n"
      write('config/apps.rb', other + File.read("#{@dir}/config/apps.rb"))
      start
      assert_equal %w[old other], bodies('/order', '/other')
      write('config/apps.rb', other)
      assert_equal %w[other], bodies('/other')
      assert_equal [:part], ReloaderRuns
    end

    it 'should run a before_load block ahead of the code that uses what it loads and sets' do
      write('lib/reloader_word.rb', "module ReloaderWord\n  class << self; attr_accessor :word; end\nend\n")
      write('app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n    set :reload, true\n" \
                          "    set :word, ReloaderWord.word.upcase\n    get(:word) { settings.word + ReloaderWord.word }\n  end\nend\n")
      Padrino.before_load do
        require "#{@dir}/lib/reloader_word.rb"
        ReloaderWord.word = 'eur'
      end
      start
      assert_equal %w[EUReur old], bodies('/word', '/order')
      edit_order
      assert_equal %w[EUReur new], bodies('/word', '/order')
      break_and_repair('app/app.rb', 2)
      assert_equal %w[EUReur], bodies('/word')
    end

    it 'should run a file again that a before_load block loads, after an error in what it calls' do
      write('lib/reloader_word.rb', "module ReloaderWord\n  def self.load!; @word = 'one'; end\n  def self.word; @word; end\nend\n")
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { ReloaderWord.word }\n")
      show_exceptions
      Padrino.before_load { require("#{@dir}/lib/reloader_word.rb") && ReloaderWord.load! }
      start
      assert_equal %w[one], bodies('/word')
      edit('lib/reloader_word.rb', "'one'", 'ReloaderTypo')
      assert_includes heading(visit('/word')), 'ReloaderTypo'
      edit('lib/reloader_word.rb', 'ReloaderTypo', "'two'")
      assert_equal %w[two], bodies('/word')

      edit('models/reloader_order.rb', 'def label', 'raise IOError; def label')
      assert_includes heading(visit('/word')), 'IOError'
      edit('models/reloader_order.rb', 'raise IOError; ', '')
      edit('lib/reloader_word.rb', "'two'", "'three'")
      assert_equal %w[three], bodies('/word')

      write('lib/reloader_word/part.rb', "module ReloaderWord\n  def self.part; ReloaderTypo; end\nend\n")
      edit('lib/reloader_word.rb', "@word = 'three'", "require('#{@dir}/lib/reloader_word/part.rb') && @word = part")
      assert_includes heading(visit('/word')), 'ReloaderTypo'
      edit('lib/reloader_word/part.rb', 'ReloaderTypo', "'part'")
      assert_equal %w[part], bodies('/word')
    end

    it 'should start a module anew whose file failed, also a new file' do
      registry = "module ReloaderList\n  def self.all; @all ||= []; end\nend\n"
      write('lib/reloader_list.rb', registry)
      %w[a b].each { |name| write("models/reloader_#{name}.rb", "class Reloader#{name.upcase}\n  ReloaderList.all << '#{name}'\nend\n") }
      write('app/controllers/list.rb', "ReloaderShop::App.get(:list) { ReloaderList.all.sort.join }\n")
      start
      assert_equal %w[ab], bodies('/list')
      2.times do
        capture_io do
          write('lib/reloader_list.rb', "#{registry}ReloaderList.typo\n")
          assert_raises(NoMethodError) { visit('/list') }
        end
        write('lib/reloader_list.rb', registry)
        assert_equal %w[ab], bodies('/list')
        File.delete("#{@dir}/lib/reloader_list.rb")
        capture_io { assert_raises(NameError) { visit('/list') } }
      end
    end

    it "should show the error of an application's file, not that config/apps.rb can't find it" do
      show_exceptions
      write_widget
      require "#{@dir}/vendor/widget.rb"
      Padrino::Reloader.lock!
      start
      edit('vendor/widget/app.rb', "    get('/')", "    ReloaderTypo\n    get('/')")
      assert_includes heading(visit('/order')), 'ReloaderTypo'
      edit('vendor/widget/app.rb', "    ReloaderTypo\n", '')
      assert_equal ['one old', 'old'], bodies('/widget/', '/order')
      edit('config/apps.rb', 'ReloaderWidget::App', 'ReloaderGone::App')
      assert_includes heading(visit('/order')), 'Unable to locate app for &#39;ReloaderGone::App'
    end

    it 'should run a file ahead of its parts, which open its class again without the superclass' do
      write('lib/reloader_base.rb', "class ReloaderBase; end\n")
      write('lib/reloader_whole.rb',
            "require_relative 'reloader_base'\nclass ReloaderWhole < ReloaderBase\n  SIZE = 1\n  require_relative 'reloader_whole/part'\nend\nrequire_relative 'reloader_whole/end'\n")
      write('lib/reloader_whole/part.rb', "class ReloaderWhole\n  PART = SIZE + 1\n  require_relative 'part/more'\nend\n")
      write('lib/reloader_whole/part/more.rb', "class ReloaderWhole\n  MORE = PART + 1\nend\n")
      write('lib/reloader_whole/end.rb', "class ReloaderWhole\n  LAST = 'end'\nend\n")
      start
      2.times do |index|
        edit('lib/reloader_whole/part.rb', "SIZE + #{index + 1}", "SIZE + #{index + 2}")
        edit_order
        assert_equal %w[new], bodies('/order')
        assert_equal [index + 3, index + 4, 'end', ReloaderBase], [ReloaderWhole::PART, ReloaderWhole::MORE, ReloaderWhole::LAST, ReloaderWhole.superclass]
        edit_order('new', 'old')
      end
    end

    it 'should load the files in the order of the boot, also after a reload that failed' do
      write('models/concerns/reloader_priced.rb', "module ReloaderPriced; end\n")
      write('models/reloader_order.rb', "ReloaderRuns << :order\nclass ReloaderOrder\n  include ReloaderPriced\n  def label; 'old'; end\nend\n")
      write('lib/reloader_all.rb', "ReloaderRuns << :all\nReloaderAll = ReloaderOrder\n")
      start
      boot = ReloaderRuns.dup
      assert_equal %i[all order all order all], boot # each waits for another
      ReloaderRuns.clear
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal boot, ReloaderRuns
      edit_order('new', "new'; def")
      capture_io { assert_raises(SyntaxError) { visit('/order') } }
      ReloaderRuns.clear
      edit_order("new'; def", 'new')
      assert_equal %w[new], bodies('/order')
      assert_equal boot, ReloaderRuns
    end

    it 'should load a file where a start does when it comes back, or when no other requires it any longer' do
      # An application loads mailers, controllers/ and then controllers.rb. Ruby 2.7 doesn't sort a folder's files.
      write('app/mailers/a.rb', "require_relative '../controllers'\n")
      write('app/controllers/order.rb', "ReloaderShop::App.get('/page') { 'page' }\n")
      any = File.read(write('app/controllers.rb', "ReloaderShop::App.get('/:any') { 'any' }\n"))
      start
      assert_equal %w[any any], bodies('/page', '/new')
      write('app/mailers/a.rb', '')
      assert_equal %w[page any], bodies('/page', '/new')
      File.delete("#{@dir}/app/controllers.rb")
      write('app/controllers/new.rb', "ReloaderShop::App.get('/new') { 'new' }\n")
      assert_equal %w[page new], bodies('/page', '/new')
      write('app/controllers.rb', any)
      assert_equal %w[page new any], bodies('/page', '/new', '/other')
    end

    # As Sidekiq's page is mounted: a class of a gem that is no Sinatra application, without a file.
    it 'should leave the applications of gems alone' do
      Object.const_set(:ReloaderGem, Module.new)
      page = ReloaderGem.const_set(:Web, Class.new { def self.call(_env); [200, {}, [name]]; end })
      page.define_singleton_method(:reload?) { false }
      ReloaderGem.const_set(:Plain, Class.new { def self.call(_env); [200, {}, ['plain']]; end })
      ReloaderGem.const_set(:Desk, Class.new(Sinatra::Base) { get('/') { 'desk' } })
      ReloaderGem.const_set(:Lambda, ->(_env) { [200, {}, ['lambda']] })
      write('config/apps.rb', <<-RUBY)
        Padrino.mount(ReloaderGem::Web).to('/web')
        Padrino.mount(ReloaderGem::Plain).to('/plain')
        Padrino.mount('ReloaderGem', app_obj: ReloaderGem::Desk, app_file: '/gems/desk.rb').to('/desk')
        Padrino.mount('lambda', app_obj: ReloaderGem::Lambda, app_file: '/gems/lambda.rb').to('/lambda')
        #{File.read("#{@dir}/config/apps.rb")}
      RUBY
      start
      paths = %w[/order /web /plain /desk/ /lambda]
      assert_equal %w[old ReloaderGem::Web plain desk lambda], bodies(*paths)
      capture_io { edit_order('def label', 'raise IOError; def label') && assert_raises(IOError) { visit('/order') } }
      assert_equal %w[ReloaderGem::Web plain desk lambda], bodies(*paths.drop(1))
      edit_order('raise IOError; ', '')
      edit_order
      assert_equal %w[new ReloaderGem::Web plain desk lambda], bodies(*paths)
      edit('config/apps.rb', '/plain', '/simple')
      assert_equal %w[plain new], bodies('/simple', '/order')
      refute changed?
      File.delete("#{@dir}/app/controllers/order.rb")
      assert_equal 404, visit('/order').status
    end

    it 'should answer with the new classes wherever config.ru holds the application' do
      boot
      tail = ->(_env) { [200, {}, ['tail']] }
      shop = ReloaderShop::App
      stacks = {
        instance: shop.new,
        middleware: Rack::Builder.app { [use(shop), run(tail)] },
        frozen: in_project { Rack::Builder.app { [freeze_app, run(Padrino.application)] } }
      }
      answers = -> { stacks.values.map { |app| visit('/order', app).body } }
      assert_equal %w[old old old], answers.call
      edit_order
      assert_equal %w[new new new], answers.call
      edit('app/controllers/order.rb', '.label }', '.label * 2 }')
      assert_equal %w[newnew newnew newnew], answers.call
      assert_equal 'tail', visit('/none', stacks[:middleware]).body
      edit_order('new', 'newer')
      assert_equal 'newernewer', visit('/order', stacks[:instance]).body
      edit_order('newer', "newer'; raise IOError; '")
      edit('config/apps.rb', 'Padrino.mount', 'ReloaderNone; Padrino.mount')
      capture_io { stacks.each_value { |app| assert_raises(NameError) { visit('/order', app) } } }
      assert_respond_to stacks[:instance], :helpers
    end

    it 'should set an application up once when its first requests arrive together' do
      write('app/controllers/order.rb', "sleep 0.05\nReloaderRuns << :order\nReloaderShop::App.get(:order) { ReloaderOrder.new.label }\n")
      boot
      in_project do
        app = ReloaderShop::App
        threads = Array.new(5) { Thread.new { Rack::MockRequest.new(app).get('/order').body } }
        assert_equal ['old'] * 5, threads.map(&:value)
      end
      assert_equal %i[order], ReloaderRuns
    end

    it 'should build the middleware once when several requests arrive together after an edit' do
      write('lib/reloader_slow.rb', "ReloaderSlow = Struct.new(:app) do\n  def initialize(*) super; sleep 0.05; ReloaderRuns << :built; end\n  def call(env) app.call(env); end\nend\n")
      write('config/apps.rb', "#{File.read("#{@dir}/config/apps.rb")}Padrino.use ReloaderSlow\n")
      start
      edit_order
      ReloaderRuns.clear
      swap(Time, :now, Time.now + 60) do
        in_project do
          threads = Array.new(5) { Thread.new { Rack::MockRequest.new(@front).get('/order').body } }
          assert_equal ['new'] * 5, threads.map(&:value)
        end
      end
      assert_equal %i[built], ReloaderRuns
    end

    it 'should find an application again that is mounted after the boot, by a file without its extension' do
      write('api/api.rb', "class ReloaderApi < Sinatra::Base\n  get('/order') { \"api \#{ReloaderOrder.new.label}\" }\nend\n")
      write('lib/reloader_page.rb', "class ReloaderPage\n  def self.call(_env) [200, {}, ['page old']]; end\nend\n")
      edit('config/apps.rb', "to('/')", "to('/shop')")
      boot
      in_project do
        Padrino.mount('ReloaderApi', app_file: "#{@dir}/api/api").to('/api')
        Padrino.mount(ReloaderPage).to('/page')
        @front = Padrino.application
      end
      edit_order
      edit('lib/reloader_page.rb', 'old', 'new')
      assert_equal ['api new', 'page new'], bodies('/api/order', '/page')
      assert_empty ReloaderPage.dependencies, 'the disk is searched for the files of a class without one'
      File.delete("#{@dir}/api/api.rb")
      capture_io { assert_raises(Padrino::Mounter::MounterException) { visit('/api/order') } }
    end

    it 'should not answer later requests with the error of one that was interrupted as it waited' do
      start
      Padrino.stub(:reload!, -> { raise IOError, 'interrupted' }) do
        assert_raises(IOError) { visit('/order') }
      end
      assert_equal %w[old], bodies('/order')
    end

    it 'should run config/apps.rb once at the boot, in development too' do
      write('config/apps.rb', "ReloaderRuns << :apps\nReloaderAll\n")
      write('lib/reloader_all.rb', "class ReloaderAll\n  LABEL = ReloaderOrder.new.label\nend\n")
      [true, false].each do |enabled|
        Padrino::Reloader.enabled = enabled
        ReloaderRuns.clear
        capture_io { assert_raises(NameError) { boot } }
        assert_equal %i[apps], ReloaderRuns
        in_project { Padrino::Reloader.clear! }
      end
    ensure
      Padrino::Reloader.enabled = true
    end

    it 'should load an application whose base has to wait for a model, at the boot and when it is new' do
      base = "class ReloaderBase < Padrino::Application\n  set :label, ReloaderOrder.new.label\nend\n"
      write('lib/reloader_base.rb', base)
      app = File.read("#{@dir}/app/app.rb")
      write('app/app.rb', app.sub('Padrino::Application', 'ReloaderBase'))
      start
      assert_equal 'old', ReloaderShop::App.label
      File.delete("#{@dir}/lib/reloader_base.rb")
      write('app/app.rb', app)
      assert_equal %w[old], bodies('/order')
      write('lib/reloader_base.rb', base)
      write('app/app.rb', app.sub('Padrino::Application', 'ReloaderBase'))
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal 'new', ReloaderShop::App.label
    end

    it 'should keep an application that has no name of its own' do
      File.write("#{@dir}/config/boot.rb", '')
      app = Class.new(Padrino::Application) { get('/label') { ReloaderOrder.new.label } }
      edit('config/apps.rb', "to('/')", "to('/shop')")
      start
      in_project { Padrino.mount('ReloaderNameless', app_obj: app, app_file: "#{@dir}/config/boot.rb").to('/nameless') && @front = Padrino.application }
      edit_order
      assert_equal %w[new], bodies('/nameless/label')
      assert_same app, @apps.last.app_obj
    end

    it 'should keep what is mounted after the boot behind the applications of config/apps.rb' do
      write('other/app.rb', "class ReloaderOther < Padrino::Application\n  get(:order) { 'other' }\n  get(:other) { 'other' }\nend\n")
      boot
      in_project { Padrino.mount('ReloaderOther', app_file: "#{@dir}/other/app.rb").to('/') && @front = Padrino.application }
      edit_order
      assert_equal 'new', visit('/order').body
      edit('config/apps.rb', 'Padrino', 'raise IOError; Padrino')
      capture_io { assert_raises(IOError) { visit('/order') } }
      edit('config/apps.rb', 'raise IOError; ', '')
      assert_equal 'new', visit('/order').body
    end

    it 'should show the error of a broken file in every application until it is fixed, looking once per request' do
      write('admin/app.rb', "class ReloaderAdmin < Padrino::Application\n  set :reload, true\n  get('/order') { ReloaderOrder.new.label }\nend\n")
      write('config/apps.rb', "Padrino.mount('ReloaderAdmin', app_file: '#{@dir}/admin/app.rb').to('/admin')\n#{File.read("#{@dir}/config/apps.rb")}")
      show_exceptions
      start
      { 'models/reloader_order.rb' => 'def label', 'app/app.rb' => 'set :reload', 'config/apps.rb' => 'Padrino.mount' }.each do |file, code|
        edit(file, code, "raise(IOError, 'broken'); #{code}")
        %w[/admin/order /order].each do |path|
          looks = 0
          reload = Padrino.method(:reload!)
          response = Padrino.stub(:reload!, -> { (looks += 1) && reload.call }) { capture_io { @response = visit(path) } && @response }
          assert_equal [500, 1], [response.status, looks]
          assert_includes heading(response), 'IOError'
          in_project { assert_includes heading(Rack::MockRequest.new(@front).get(path)), 'IOError' }
        end
        edit(file, "raise(IOError, 'broken'); ", '')
        assert_equal %w[old old], bodies('/order', '/admin/order'), "after #{file}"
      end
    end

    it 'should finish a reload whose new file failed once that is deleted' do
      show_exceptions
      start
      edit('config/apps.rb', "to('/')", "to('/shop')")
      write('app/controllers/zero.rb', "class ReloaderZero <\n")
      capture_io { assert_includes heading(visit('/order')), 'SyntaxError' }
      File.delete("#{@dir}/app/controllers/zero.rb")
      assert_equal %w[old], bodies('/shop/order')
    end

    it 'should reload once when an after_load block requests the application, also after an error' do
      show_exceptions
      start
      Padrino.after_load { ReloaderRuns << Rack::MockRequest.new(@front).get('/order').body }
      edit('models/reloader_order.rb', 'def label', 'raise IOError; def label')
      capture_io { assert_equal 500, visit('/order').status }
      edit('models/reloader_order.rb', "raise IOError; def label; 'old'", "def label; 'new'")
      assert_equal 'new', visit('/order').body
      assert_equal %w[new], ReloaderRuns
    end

    # A class outside the folders that Padrino.load! loads, which the application shows at /rate.
    def write_service
      write('services/reloader_rate.rb', "class ReloaderRate\n  WORD = 'rate'\n  def self.of; WORD + ReloaderOrder.new.label; end\nend\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate, map: \"/\#{ReloaderRate::WORD.strip}\") { ReloaderRate.of }\n")
      write('lib/reloader_word.rb', '')
    end

    # Breaks the file, asks for a page as often as it's edited again, and repairs it.
    def break_and_repair(file, tries)
      source = File.read("#{@dir}/#{file}")
      tries.times do |number|
        write(file, "#{source}\nraise IOError, '#{number}'\n")
        capture_io { assert_raises(IOError) { visit('/order') } }
      end
      write(file, source)
    end

    # The lines that the script prints in a process of its own, since Active Record changes to_json for the
    # other tests.
    def run_apart(script, env = {})
      env = { 'RACK_ENV' => 'development', 'PADRINO_ROOT' => @dir, 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__), **env }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-I', File.expand_path('../lib', __dir__), '-e', script, chdir: @dir)
      assert_predicate status, :success?, err
      out.lines(chomp: true)
    end

    def initializer(source)
      write('config/initializers/reloader_first.rb', source)
      @paths.unshift("#{@dir}/config/initializers/*.rb")
    end

    # Middleware that marks each answer, and a page that shows the marks.
    def write_marks
      write('app/controllers/marks.rb', "ReloaderShop::App.get(:marks) { [*env['marks'], settings.respond_to?(:extra) ? 1 : 0].join(' ') }\n")
      Object.const_set(:ReloaderMarks, Struct.new(:app, :mark) do
        def call(env)
          app.call(env.merge('marks' => [*env['marks'], mark]))
        end
      end)
    end

    marks = "Padrino.use(ReloaderMarks, 'kept')\nPadrino.configure_apps { set :extra, true }\n"
    # With the file and what it has besides the line that requires the other.
    { 'a file of lib' => ['lib/reloader_a.rb', ''],
      'a file of lib that waits' => ['lib/reloader_a.rb', "class ReloaderChild < ReloaderParent; end\n"],
      'a part of one' => ['parts/reloader_part.rb', ''],
      'an application' => ['app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n    set :reload, true\n  end\nend\n"],
      'config/apps.rb' => ['config/apps.rb', nil],
      'an initializer' => ['config/initializers/reloader_first.rb', ''] }.each do |name, (requirer, source)|
      { 'a file of config' => 'config/reloader_extra', 'a gem' => '../%s-gem/reloader_extra' }.each do |other, path|
        it "should keep what #{other} adds when #{name} requires it" do
          file = write("#{format(path, File.basename(@dir))}.rb", marks)
          write_marks
          write('lib/reloader_parent.rb', "class ReloaderParent; end\n")
          write('lib/reloader_with_part.rb', "require '#{@dir}/parts/reloader_part'\n") if name == 'a part of one'
          write(requirer, "require '#{File.expand_path(file)}'\n#{source || File.read("#{@dir}/config/apps.rb")}")
          @paths.unshift("#{@dir}/config/initializers/*.rb")
          start
          assert_equal 'kept 1', visit('/marks').body
          edit_order
          assert_equal ['kept 1', 'new'], bodies('/marks', '/order')
          break_and_repair('models/reloader_order.rb', 2)
          assert_equal ['kept 1', 'new'], bodies('/marks', '/order')
        ensure
          FileUtils.rm_rf("#{@dir}-gem")
        end
      end
    end

    it 'should keep what a gem adds that a hook requires' do
      file = write('config/reloader_extra.rb', "Padrino.use(ReloaderMarks, 'kept')\n")
      write_marks
      Padrino.before_load { require file }
      start
      edit_order
      assert_equal ['kept 0', 'new'], bodies('/marks', '/order')
    end

    it 'should keep the applications that a file of config mounts for config/apps.rb' do
      write('admin/app.rb', "class ReloaderAdmin < Padrino::Application\n  set :reload, true\n  get('/') { ReloaderOrder.new.label }\nend\n")
      write('config/reloader_mounts.rb', "Padrino.mount('ReloaderAdmin', app_file: '#{@dir}/admin/app.rb').to('/admin')\n")
      write('config/apps.rb', "require_relative 'reloader_mounts'\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      edit_order
      assert_equal %w[new new], bodies('/admin/', '/order')
      edit_order('new', 'last')
      assert_equal %w[last last], bodies('/admin/', '/order')
    end

    it 'should bring back what a file of config adds between the entries of the file that requires it' do
      write_marks
      write('config/reloader_extra.rb', "Padrino.use(ReloaderMarks, 'b')\n")
      write('lib/reloader_a.rb', "Padrino.use(ReloaderMarks, 'a')\nrequire '#{@dir}/config/reloader_extra'\nPadrino.use(ReloaderMarks, 'c')\n")
      write('models/reloader_z.rb', "Padrino.use(ReloaderMarks, 'z')\n")
      start
      assert_equal 'a b c z 0', visit('/marks').body
      2.times do |number|
        edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label")
        assert_equal 'a b c z 0', visit('/marks').body
      end
      File.rename("#{@dir}/lib/reloader_a.rb", "#{@dir}/lib/reloader_b.rb")
      assert_equal 'a c b z 0', visit('/marks').body # a restart gives a b c z: the renamed file is a new one
    end

    it 'should keep the order in which an initializer and what it requires add to Padrino' do
      write_marks
      extra = write('config/reloader_extra.rb', "Padrino.use(ReloaderMarks, 'b')\n")
      from_lib = write('lib/reloader_z.rb', "Padrino.use(ReloaderMarks, 'd')\n")
      add = "Padrino.use(ReloaderMarks, '%s')\n"
      initializer("#{add % 'a'}require '#{extra}'\n#{add % 'c'}require '#{from_lib}'\n#{add % 'e'}")
      write('lib/reloader_a.rb', add % 'f')
      start
      assert_equal 'a b c d e f 0', visit('/marks').body
      2.times do |number|
        edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label")
        assert_equal 'a b c d e f 0', visit('/marks').body
      end
      edit('lib/reloader_z.rb', "'d')", "'d')\nraise 'reloader'")
      assert_raises(RuntimeError) { visit('/marks') }
      edit('lib/reloader_z.rb', "\nraise 'reloader'", '')
      assert_equal 'a b c d e f 0', visit('/marks').body
    end

    it 'should call the hooks of an initializer behind those of the file of lib that it requires' do
      write('app/controllers/hooks.rb', "ReloaderShop::App.get(:hooks) { ReloaderSettings.price }\n")
      settings = write('lib/reloader_settings.rb', "module ReloaderSettings\n  class << self; attr_accessor :rate, :price; end\nend\nPadrino.after_load { ReloaderSettings.rate = 2 }\n")
      initializer("require '#{settings}'\nPadrino.after_load { ReloaderSettings.price = (ReloaderSettings.rate * 5).to_s }\n")
      start
      assert_equal '10', visit('/hooks').body
      edit_order
      assert_equal '10', visit('/hooks').body
    end

    it 'should keep the settings of a file of config when another file comes to require it' do
      write('config/reloader_extra.rb', "Padrino.configure_apps { set :extra, true }\n")
      write('app/controllers/extra.rb', "ReloaderShop::App.get(:extra) { settings.respond_to?(:extra).to_s }\n")
      line = "require '#{@dir}/config/reloader_extra'\n"
      write('lib/reloader_b.rb', line)
      write('lib/reloader_a.rb', "# first\n")
      start
      assert_equal 'true', visit('/extra').body
      edit('lib/reloader_a.rb', "# first\n", line)
      assert_equal 'true', visit('/extra').body
      File.rename("#{@dir}/lib/reloader_b.rb", "#{@dir}/lib/reloader_c.rb")
      assert_equal 'true', visit('/extra').body
      File.delete("#{@dir}/lib/reloader_a.rb")
      edit_order
      assert_equal 'true', visit('/extra').body
    end

    it 'should put what a file of config adds ahead of the others back there' do
      write_marks
      extra = write('config/reloader_extra.rb', "Padrino.middleware.unshift([ReloaderMarks, ['a'], nil])\nPadrino.middleware.insert(1, [ReloaderMarks, ['b'], nil])\n" \
                                                "Padrino.middleware.push([ReloaderMarks, ['d'], nil], [ReloaderMarks, ['e'], nil])\n")
      write('lib/reloader_a.rb', "Padrino.use(ReloaderMarks, 'c')\nrequire '#{extra}'\nPadrino.middleware.concat([[ReloaderMarks, ['f'], nil]])\n")
      start
      assert_equal 'a b c d e f 0', visit('/marks').body
      2.times do |number|
        edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label")
        assert_equal 'a b c d e f 0', visit('/marks').body
      end
    end

    it 'should not bring back what was removed from the lists' do
      write_marks
      extra = write('config/reloader_extra.rb', "Padrino.use(ReloaderMarks, 'a')\nPadrino.use(ReloaderMarks, 'b')\n")
      write('lib/reloader_a.rb', "require '#{extra}'\n")
      start
      in_project { Padrino.middleware.delete_if { |_, (mark)| mark == 'a' } }
      edit_order
      assert_equal 'b 0', visit('/marks').body
    end

    it 'should add once what a file of lib adds that an initializer requires' do
      write_marks
      file = write('lib/reloader_a.rb', "Padrino.use(ReloaderMarks, 'one')\n")
      initializer("require '#{file}'\n")
      start
      edit_order
      assert_equal 'one 0', visit('/marks').body
      edit('lib/reloader_a.rb', 'one', 'two')
      assert_equal 'two 0', visit('/marks').body
    end

    it 'should add once what a file adds that another one loads with load' do
      write_marks
      write('config/reloader_extra.rb', "Padrino.use(ReloaderMarks, 'one')\n")
      write('lib/reloader_a.rb', "load '#{@dir}/config/reloader_extra.rb'\n")
      start
      edit_order
      assert_equal 'one 0', visit('/marks').body
    end

    it 'should keep in production what a file adds when the controller that requires it has to wait' do
      Padrino::Reloader.enabled = false
      write('app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n  end\nend\n")
      write_marks
      file = write('config/reloader_extra.rb', "Padrino.use(ReloaderMarks, 'kept')\n")
      write('app/controllers/a.rb', "require '#{file}'\nclass ReloaderChild < ReloaderParent; end\n")
      write('app/controllers/b.rb', "class ReloaderParent; end\n")
      boot
      assert_equal 'kept 0', visit('/marks', in_project { Padrino.application }).body
    ensure
      Padrino::Reloader.enabled = true
    end

    { 'a file of lib' => ->(line) { write('lib/reloader_a.rb', line) },
      'config/apps.rb' => ->(line) { write('config/apps.rb', line + File.read("#{@dir}/config/apps.rb")) },
      'an after_load block' => ->(_) { Padrino.after_load { Padrino.dependency_paths << "#{@dir}/services/*.rb" } },
      'prerequisites of an application' => ->(line) { edit('app/app.rb', 'set :reload, true', "set :reload, true\n#{line.sub('Padrino.dependency_paths', 'prerequisites')}") } }.each do |name, add|
      it "should load the folder that #{name} adds to the paths, once" do
        write_service
        instance_exec("Padrino.dependency_paths << '#{@dir}/services/*.rb'\n", &add)
        write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { defined?(ReloaderRate) ? ReloaderRate.of : 'none' }\n")
        start
        assert_equal 'rateold', visit('/rate').body
        loads = Padrino::Reloader.loads
        assert_equal %w[rateold rateold], bodies('/rate', '/rate')
        assert_equal loads, Padrino::Reloader.loads
        edit('services/reloader_rate.rb', "'rate'", "'price'")
        edit_order
        assert_equal 'pricenew', visit('/rate').body
      end
    end

    it 'should load a part with its model, which waits for another, though a hook loads the folder of the part' do
      write('models/reloader_invoice.rb', "class ReloaderInvoice < ReloaderRecord\n  require '#{@dir}/services/reloader_invoice_pdf'\nend\n")
      write('models/reloader_record.rb', "class ReloaderRecord; end\n")
      write('services/reloader_invoice_pdf.rb', "class ReloaderInvoice\n  def pdf; 'pdf'; end\nend\n")
      Padrino.after_load { Padrino.require_dependencies("#{@dir}/services/*.rb") }
      start
      edit_order
      assert_equal 'new', visit('/order').body
      assert_equal 'pdf', ReloaderInvoice.new.pdf
    end

    { 'config/boot.rb loads after Padrino.load!' => ->(files) { [boot, in_project { Padrino.require_dependencies(files) }, start] },
      'an initializer loads' => ->(files) { initializer("Padrino.require_dependencies('#{files}')\n") && start },
      'an autoload finds' => ->(files) { Object.autoload(:ReloaderRate, files.sub('*', 'reloader_rate')) || start } }.each do |place, load|
      it "should bring back a file that #{place}, however often a reload fails" do
        skip "JRuby can't declare an autoload again once its file failed" if RUBY_ENGINE == 'jruby' && place == 'an autoload finds'

        write_service
        instance_exec("#{@dir}/services/*.rb", &load)
        assert_equal %w[rateold], bodies('/rate')
        %w[lib/reloader_word.rb models/reloader_order.rb app/app.rb app/controllers/order.rb services/reloader_rate.rb].each_with_index do |file, index|
          break_and_repair(file, (index % 3) + 1)
          assert_equal %w[rateold], bodies('/rate'), "after #{file}"
        end
        edit('services/reloader_rate.rb', "'rate'", "'new '")
        assert_equal ['new old'], bodies('/new')
      end

      it "should load a file that #{place} once it's back, as after a switch of branches" do
        write_service
        service, controller = %w[services/reloader_rate.rb app/controllers/rate.rb].map { |file| [file, File.read("#{@dir}/#{file}")] }
        instance_exec("#{@dir}/services/*.rb", &load)
        2.times do
          assert_equal %w[rateold], bodies('/rate')
          [service, controller].each { |file, _| File.delete("#{@dir}/#{file}") }
          assert_equal %w[old], bodies('/order')
          edit('models/reloader_order.rb', "'old'", "'old' ")
          assert_equal %w[old], bodies('/order')
          refute changed?
          capture_io { write('lib/reloader_word.rb', "raise IOError\n") && assert_raises(IOError) { visit('/order') } }
          [service, controller].each { |file, source| write(file, source) }
          capture_io { assert_raises(IOError) { visit('/order') } } # while another file is broken
          write('lib/reloader_word.rb', '')
        end
        assert_equal %w[rateold], bodies('/rate')
        refute changed?
      end
    end

    it 'should give the files that come back their old place' do
      a, b, c = %w[a b c].map do |name|
        write("lib/reloader_word_#{name}.rb", "module ReloaderWords; end\ndef ReloaderWords.last; '#{name}'; end\n") if name < 'c'
        write("app/controllers/#{name}.rb", "ReloaderShop::App.get('/#{name < 'c' ? 'page' : ':any'}') { '#{name}' + ReloaderWords.last }\n")
      end
      start
      first = bodies('/page', '/other') # ab and cb where Dir.glob sorts the files of a folder, on Ruby 3.0+
      word = "#{@dir}/lib/reloader_word_a.rb"
      sources = [a, b, word].to_h { |file| [file, File.read(file)] }
      sources.each_key { |file| File.delete(file) }
      assert_equal %w[cb], bodies('/page')
      File.utime(@clock += 1, @clock, c)
      assert_equal %w[cb], bodies('/page')
      sources.each { |file, source| write(file.delete_prefix("#{@dir}/"), source) }
      2.times do
        assert_equal first, bodies('/page', '/other')
        File.utime(@clock += 1, @clock, c)
      end
    end

    it 'should not load a file again that no other requires any longer' do
      %w[one two].each { |name| write("services/#{name}.rb", "class ReloaderRate\n  def word; '#{name}'; end\nend\n") }
      write('services/guard.rb', "ReloaderShop::App.before { halt 'closed' }\n")
      write('lib/reloader_word.rb', "require_relative '../services/one'\n")
      write('app/controllers/rate.rb', "require '#{@dir}/services/guard'\nReloaderShop::App.get(:rate) { ReloaderRate.new.word }\n")
      start
      assert_equal %w[closed], bodies('/rate')
      edit('app/controllers/rate.rb', "require '#{@dir}/services/guard'\n", '')
      assert_equal %w[one], bodies('/rate')
      edit('lib/reloader_word.rb', 'one', 'two')
      2.times do
        assert_equal %w[two], bodies('/rate')
        edit('models/reloader_order.rb', "'old'", "'old' ")
      end
      write('services/one.rb', "raise IOError\n")
      assert_equal %w[two old], bodies('/rate', '/order')
      File.delete("#{@dir}/lib/reloader_word.rb")
      capture_io { assert_raises(NameError) { visit('/rate') } }
    end

    { 'config/boot.rb loads after Padrino.load!' => ->(files) { [boot, in_project { Padrino.require_dependencies(files) }] },
      'an initializer loads' => ->(files) { initializer("Padrino.require_dependencies('#{files}')\n") } }.each do |place, load|
      it "should load a file of a folder that #{place}, also once no other of the folder requires it" do
        write('services/base.rb', "class ReloaderBase\n  def self.word; 'base'; end\nend\n")
        write('services/abc.rb', "require_relative 'base'\n")
        write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderBase.word }\n")
        instance_exec("#{@dir}/services/*.rb", &load)
        start
        assert_equal %w[base], bodies('/rate')
        write('services/abc.rb', '')
        assert_equal %w[base], bodies('/rate')
        File.delete("#{@dir}/services/abc.rb")
        assert_equal %w[base], bodies('/rate')
      end
    end

    it 'should load the controllers in their order when one comes back after a failed reload' do
      # An application loads controllers.rb behind the folder, on Ruby 2.7 too, whose Dir.glob doesn't sort.
      write('app/controllers/a.rb', "ReloaderShop::App.get('/page') { 'a' }\n")
      source = File.read(write('app/controllers.rb', "ReloaderShop::App.get('/:any') { 'b' }\n"))
      start
      assert_equal %w[a b], bodies('/page', '/other')
      File.delete("#{@dir}/app/controllers.rb")
      capture_io { write('lib/reloader_word.rb', "raise IOError\n") && assert_raises(IOError) { visit('/page') } }
      write('app/controllers.rb', source)
      write('lib/reloader_word.rb', '')
      assert_equal %w[a b], bodies('/page', '/other')
    end

    it 'should load the extension of a model behind the model where a file of config loads it' do
      @paths << "#{@dir}/config/extensions.rb"
      write('config/extensions.rb', "Padrino.require_dependencies('#{@dir}/extensions/*.rb')\n")
      write('models/reloader_order.rb', "class ReloaderOrder < Struct.new(:id)\n  def label; 'model'; end\nend\n")
      write('extensions/order.rb', "class ReloaderOrder\n  def label; 'old'; end\nend\n")
      start
      assert_equal %w[old], bodies('/order')
      write('app/controllers/new.rb', "ReloaderShop::App.get('/new') { 'new' }\n")
      assert_equal %w[new old], bodies('/new', '/order')
      edit('extensions/order.rb', 'old', 'edited')
      assert_equal %w[edited], bodies('/order')
      edit('models/reloader_order.rb', 'model', 'changed')
      assert_equal %w[edited], bodies('/order')
    end

    it 'should not load a file again that no other requires, also if that one loads a gem of the project later' do
      %w[one two].each { |name| write("services/#{name}.rb", "class ReloaderRate\n  def word; '#{name}'; end\nend\n") }
      write('vendor/bundle/gems/pay/pay.rb', "module ReloaderPay; end\n")
      write('lib/reloader_word.rb', "require_relative '../services/one'\nrequire '#{@dir}/vendor/bundle/gems/pay/pay'\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate.new.word }\n")
      Gem.stub(:path, ["#{@dir}/vendor/bundle"]) do
        Padrino::Reloader.exclude << "#{@dir}/vendor/bundle"
        start
        assert_equal %w[one], bodies('/rate')
        edit('lib/reloader_word.rb', 'one', 'two')
        assert_equal %w[two], bodies('/rate')
      end
    ensure
      Padrino::Reloader.exclude.delete("#{@dir}/vendor/bundle")
    end

    it 'should find a class that moves into lib from a file that lib loaded by autoload' do
      mount_with_texts('Gem', reload: false)
      write_service
      write('lib/reloader_word.rb', "autoload :ReloaderRate, '#{@dir}/services/reloader_rate'\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate.of }\n")
      start
      assert_equal %w[rateold], bodies('/rate')
      write('lib/reloader_word.rb', '')
      File.delete("#{@dir}/services/reloader_rate.rb")
      write('lib/reloader_rate.rb', "class ReloaderRate\n  def self.of; 'moved'; end\nend\n")
      2.times do
        assert_equal %w[moved], bodies('/rate')
        edit('lib/reloader_rate.rb', "'moved'", "'moved' ")
      end
    end

    it 'should find a class that moved into lib while the code was broken, from a file that autoload found' do
      write_service
      write('lib/reloader_word.rb', "autoload :ReloaderRate, '#{@dir}/services/reloader_rate'\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate.of }\n")
      mount_with_texts('Gem', reload: false)
      start
      assert_equal %w[rateold], bodies('/rate')
      write('lib/zeta.rb', "ReloaderMistyped\n")
      assert_raises(NameError) { visit('/rate') }
      write('lib/zeta.rb', '')
      write('lib/reloader_word.rb', '')
      FileUtils.mv("#{@dir}/services/reloader_rate.rb", "#{@dir}/lib/reloader_rate.rb")
      assert_equal 'rateold', visit('/rate').body
    end

    it 'should define a class again that failed halfway as a request required it' do
      write('services/invoice.rb', "class ReloaderInvoice < ReloaderOrder\n  include ReloaderTaxed\nend\n")
      write('app/controllers/invoice.rb', "ReloaderShop::App.get(:invoice) { require '#{@dir}/services/invoice'; ReloaderInvoice.new.label }\n")
      start
      assert_raises(NameError) { visit('/invoice') }
      write('lib/reloader_taxed.rb', "module ReloaderTaxed; end\n")
      answers = bodies('/invoice')
      edit_order
      assert_equal %w[old new], answers + bodies('/invoice')
    end

    it 'should leave the warnings on when two threads turn them off together' do
      verbose, $VERBOSE = $VERBOSE, true
      turns = Array.new(2) { Queue.new }
      threads = turns.map { |turn| Thread.new { Padrino::Reloader.send(:with_silence) { turn.pop } }.tap { |thread| Thread.pass until thread.stop? } }
      threads.zip(turns).each { |thread, turn| turn.push(true) && thread.join }
      assert $VERBOSE
    ensure
      $VERBOSE = verbose
    end

    it 'should leave the warnings on when the first requests come together' do
      start
      scans = Queue.new
      verbose, $VERBOSE = $VERBOSE, true
      Padrino::Reloader.define_singleton_method(:all_constants) do |*arguments, **options|
        if arguments.empty? && options.empty? # it calls itself for what's inside a module
          scans << true
          sleep 0.1 * scans.size
        end
        super(*arguments, **options)
      end
      in_project { Array.new(3) { Thread.new { Rack::MockRequest.new(@front).get('/order') }.tap { sleep 0.02 } }.each(&:join) }
      assert_equal [1, true], [scans.size, $VERBOSE]
    ensure
      Padrino::Reloader.singleton_class.send(:remove_method, :all_constants)
      $VERBOSE = verbose
    end

    it 'should keep an autoload that boot.rb has as well as a file that a request requires' do
      write('services/reloader_rate.rb', "class ReloaderRate; OF = 'rate'; end\n")
      line = "Object.autoload(:ReloaderRate, '#{@dir}/services/reloader_rate')\n"
      write('config/boot.rb', line)
      write('services/pay.rb', line)
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:pay) { require '#{@dir}/services/pay'; 'pay' }\nReloaderShop::App.get(:rate) { ReloaderRate::OF }\n")
      require "#{@dir}/config/boot.rb"
      start
      assert_equal %w[pay], bodies('/pay')
      edit_order
      assert_equal %w[rate], bodies('/rate')
    end

    it 'should forget an autoload that a file of lib no longer has' do
      write_service
      write('lib/reloader_word.rb', "autoload :ReloaderRate, '#{@dir}/services/reloader_rate'\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate.of }\n")
      start
      assert_equal %w[rateold], bodies('/rate')
      write('lib/reloader_word.rb', '')
      visit('/order')
      refute Object.const_defined?(:ReloaderRate, false)
    end

    it 'should find a class that moves into lib after an edit of something else' do
      mount_with_texts('Gem', reload: false)
      write_service
      write('lib/reloader_word.rb', "autoload :ReloaderRate, '#{@dir}/services/reloader_rate'\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate.of }\n")
      start
      edit_order
      assert_equal %w[ratenew], bodies('/rate')
      write('lib/reloader_word.rb', '')
      File.delete("#{@dir}/services/reloader_rate.rb")
      write('lib/reloader_rate.rb', "class ReloaderRate\n  def self.of; 'moved'; end\nend\n")
      assert_equal %w[moved], bodies('/rate')
    end

    it 'should keep an autoload that config adds to a module of lib, used or not' do
      write('services/reloader_rate.rb', "module ReloaderWords\n  class Rate; def self.of; ReloaderOrder.new.label; end; end\nend\n")
      write('lib/reloader_word.rb', "module ReloaderWords; end\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderWords::Rate.of }\n")
      start
      require write('config/reloader_extra.rb', "module ReloaderWords; autoload :Rate, '#{@dir}/services/reloader_rate'; end\n")
      edit_order
      assert_equal 'new', visit('/order').body
      assert_equal 'new', visit('/rate').body
      edit('models/reloader_order.rb', 'new', 'newer')
      assert_equal %w[newer], bodies('/rate')
    end

    it "should keep an autoload that boot.rb adds to a gem's module, for a model that names it as it loads" do
      Rack.autoload(:ReloaderRate, "#{@dir}/services/reloader_rate")
      write('services/reloader_rate.rb', "module Rack\n  class ReloaderRate; def self.of; 'rate'; end; end\nend\n")
      write('models/reloader_order.rb', "class ReloaderOrder\n  RATE = Rack::ReloaderRate\n  def label; RATE.of; end\nend\n")
      start
      assert_equal %w[rate], bodies('/order')
      write('lib/reloader_word.rb', "# edited\n")
      assert_equal %w[rate], bodies('/order')
    ensure
      Rack.send(:remove_const, :ReloaderRate) if Rack.const_defined?(:ReloaderRate, false)
    end

    it 'should leave a file that an autoload finds until it is needed again' do
      write_service
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate.of }\n")
      Object.autoload(:ReloaderRate, "#{@dir}/services/reloader_rate.rb")
      start
      assert_equal %w[rateold], bodies('/rate')
      write('services/reloader_rate.rb', "raise IOError\n")
      File.delete("#{@dir}/app/controllers/rate.rb")
      assert_equal %w[old], bodies('/order')
      write('services/reloader_rate.rb', "class ReloaderRate\n  def self.of; 'back'; end\nend\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate.of }\n")
      assert_equal %w[back], bodies('/rate')
    end

    { 'config/boot.rb' => ->(source) { require(write('config/boot.rb', source)) }, 'an initializer' => ->(source) { initializer(source) } }.each do |place, set|
      it "should keep an autoload of #{place} that a file of lib used as it loaded" do
        write_service
        write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate.of }\n")
        Padrino::Reloader.exclude << "#{@dir}/config/initializers"
        instance_exec("Object.autoload(:ReloaderRate, '#{@dir}/services/reloader_rate')\n", &set)
        write('lib/reloader_word.rb', "ReloaderRate.name\n")
        start
        assert_equal %w[rateold], bodies('/rate')
        write('lib/reloader_word.rb', "# doesn't need it now\n")
        assert_equal %w[rateold], bodies('/rate')
      ensure
        Padrino::Reloader.exclude.delete("#{@dir}/config/initializers")
      end
    end

    it 'should bring back a file that an initializer loads, also once no other requires it' do
      write_service
      initializer("require '#{@dir}/services/reloader_rate'\n")
      write('lib/reloader_word.rb', "require '#{@dir}/services/reloader_rate'\n")
      start
      edit_order
      assert_equal %w[ratenew], bodies('/rate')
      write('lib/reloader_word.rb', "# doesn't need it now\n")
      2.times do
        assert_equal %w[ratenew], bodies('/rate')
        edit('models/reloader_order.rb', "'new'", "'new' ")
      end
    end

    it 'should bring back a file that one which stays required' do
      write('config/rates.rb', "require_relative '../services/reloader_rate'\n")
      write_service
      write('lib/reloader_word.rb', "require_relative '../config/rates'\n")
      Padrino::Reloader.exclude << "#{@dir}/config"
      start
      assert_equal %w[rateold], bodies('/rate')
      edit_order
      assert_equal %w[ratenew], bodies('/rate')
      edit('services/reloader_rate.rb', "'rate'", "'rate' ' '")
      assert_equal ['rate new'], bodies('/rate')
    ensure
      Padrino::Reloader.exclude.delete("#{@dir}/config")
    end

    it 'should keep a gem of the project as a whole that boot.rb loaded, with what it autoloads later' do
      write('engines/shop/shop.rb', "module ReloaderEngine\n  autoload :Line, '#{@dir}/engines/shop/line.rb'\n  def self.line; @line ||= Line; end\nend\n")
      write('engines/shop/line.rb', "class ReloaderEngine::Line; end\n")
      write('app/controllers/line.rb', "ReloaderShop::App.get(:line) { ReloaderEngine.line.equal?(ReloaderEngine::Line).to_s }\n")
      specs = { 'root' => @dir, 'shop' => "#{@dir}/engines/shop", 'other' => '/gems/other' }
      Gem.stub(:loaded_specs, specs.transform_values { |folder| Struct.new(:full_gem_path).new(folder) }) do
        require "#{@dir}/engines/shop/shop.rb"
        Padrino::Reloader.lock!
        start
        assert_equal %w[true], bodies('/line')
        edit_order
        assert_equal %w[true new], bodies('/line', '/order')
      end
    end

    it 'should leave a gem of the project as it is when a file that a page needs with it fails' do
      write('engines/shop/shop.rb', '')
      write('engines/shop/state.rb', "require '#{@dir}/services/bill'\nmodule ReloaderState; def self.check(ready); ready || raise('not ready'); end; end\n")
      write('engines/shop/table.rb', "module ReloaderTable; end\n")
      write('services/bill.rb', "class ReloaderBill; def self.label; 'bill'; end; end\n")
      write('app/controllers/bill.rb', "ReloaderShop::App.get(:bill) { require '#{@dir}/engines/shop/state'; ReloaderState.check(true); ReloaderBill.label }\n")
      specs = { 'root' => @dir, 'shop' => "#{@dir}/engines/shop" }
      Gem.stub(:loaded_specs, specs.transform_values { |folder| Struct.new(:full_gem_path).new(folder) }) do
        require "#{@dir}/engines/shop/shop.rb"
        Padrino::Reloader.lock!
        start
        assert_equal %w[bill], bodies('/bill')
        state = ReloaderState
        Padrino.logger = Logger.new(log = StringIO.new)
        edit('services/bill.rb', 'class', "require '#{@dir}/engines/shop/table'\nReloaderState.check(false)\nclass")
        assert_equal %w[old], bodies('/order')
        assert_same state, ReloaderState
        table = ReloaderTable
        assert_equal ["#{@dir}/services/bill.rb"], log.string.scan(/Couldn't load (.*?):/).flatten
        edit('services/bill.rb', 'check(false)', 'check(true)')
        assert_equal %w[bill], bodies('/bill')
        assert_same table, ReloaderTable
      end
    ensure
      Padrino.logger = nil
      %i[ReloaderState ReloaderTable].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
    end

    { 'an initializer loaded' => ->(files) { initializer("Padrino.require_dependencies('#{files}')\n") },
      'an autoload finds' => ->(files) { Object.autoload(:ReloaderRate, files.sub('*', 'reloader_rate')) } }.each do |place, load|
      it "should load a file of lib again whose class body uses one that #{place}" do
        write_service
        write('lib/reloader_word.rb', "class ReloaderWord\n  WORD = ReloaderRate::WORD\nend\n")
        write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderWord::WORD }\n")
        instance_exec("#{@dir}/services/*.rb", &load)
        start
        break_and_repair('models/reloader_order.rb', 2)
        assert_equal %w[rate], bodies('/rate')
        edit('services/reloader_rate.rb', "'rate'", "'new'")
        assert_equal %w[new], bodies('/rate')
      end
    end

    it 'should find a class that a request loaded by autoload once a file names it as it loads' do
      write('config/boot.rb', "module ReloaderPay; end\nReloaderPay.autoload(:Card, '#{@dir}/services/card')\n")
      write('services/card.rb', "class ReloaderPay::Card\n  def label; 'card'; end\nend\n")
      write('app/controllers/pay.rb', "ReloaderShop::App.get(:pay) { ReloaderPay::Card.new.label }\n")
      require "#{@dir}/config/boot.rb"
      Padrino::Reloader.lock!
      start
      assert_equal %w[card old], bodies('/pay', '/order')
      write('models/reloader_order.rb', "class ReloaderOrder < ReloaderPay::Card\nend\n")
      assert_equal %w[card card], bodies('/pay', '/order')
      edit('services/card.rb', "'card'", "'paid'")
      assert_equal %w[paid paid], bodies('/pay', '/order')
      return if RUBY_ENGINE == 'jruby' # it can't declare an autoload again once its file failed

      break_and_repair('services/card.rb', 2)
      assert_equal %w[paid paid], bodies('/pay', '/order')
    end

    it 'should load a file again that a request loaded and that needs a controller' do
      write('app/controllers/rate.rb', "RELOADER_LIMIT = 'old'\nReloaderShop::App.get(:rate) { ReloaderRate::LIMIT }\n")
      write('services/reloader_rate.rb', "class ReloaderRate\n  LIMIT = RELOADER_LIMIT\nend\n")
      Object.autoload(:ReloaderRate, "#{@dir}/services/reloader_rate.rb")
      start
      assert_equal %w[old], bodies('/rate')
      edit('app/controllers/rate.rb', "'old'", "'new'")
      assert_equal %w[new], bodies('/rate')
      break_and_repair('models/reloader_order.rb', 2)
      assert_equal %w[new], bodies('/rate')
    ensure
      Object.send(:remove_const, :RELOADER_LIMIT) if defined?(RELOADER_LIMIT)
    end

    it 'should give an after_load block the new class of an application that is mounted before the boot' do
      File.delete("#{@dir}/config/apps.rb")
      in_project { Padrino.mount('ReloaderShop::App', app_file: "#{@dir}/app/app.rb").to('/') }
      Padrino.after_load { Padrino.mounted_apps.first.app_obj.get(:hook) { ReloaderOrder.new.label } }
      start
      edit_order
      assert_equal %w[new new], bodies('/order', '/hook')
    end

    it 'should reload once when a block asks for a reload itself' do
      start
      %i[before_load after_load].each do |hook|
        Padrino.public_send(hook) do
          ReloaderRuns << hook
          Padrino.reload!
          ReloaderShop::App.reload!
        end
      end
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal %i[before_load after_load], ReloaderRuns
    end

    it 'should not add up what a before_load block of an initializer does, also when that is edited' do
      initializer("Padrino.before_load { Padrino.configure_apps {} }\n")
      start
      sizes = @lists.map(&:size)
      3.times do
        write('lib/reloader_word.rb', '')
        write('config/initializers/reloader_first.rb', "# edited\n")
        visit('/order')
        assert_equal sizes, @lists.map(&:size)
      end
    end

    # What a hook adds, and a page that shows it.
    { 'Padrino.use(ReloaderMark)' => '/order', 'Padrino.configure_apps { set :mark, settings.respond_to?(:mark) ? 2 : 1 }' => '/mark',
      "Padrino.mount('ReloaderDesk', app_file: \"\#{Padrino.root}/desk/app.rb\").to('/desk')" => '/desk/word' }.each do |code, path|
      %i[before_load after_load].each do |hook|
        it "should not add up what #{hook} blocks do with #{code[/\w+\.\w+/]}" do
          write('lib/reloader_mark.rb', <<-RUBY)
            class ReloaderMark
              def initialize(app); @app = app; end
              def call(env)
                status, _, body = @app.call(env)
                [status, {}, [body.each.to_a.join + '+old']]
              end
            end
          RUBY
          write('desk/app.rb', "class ReloaderDesk < Padrino::Application\n  get(:word) { \"desk \#{Padrino.mounted_apps.size}\" }\nend\n")
          write('app/controllers/mark.rb', "ReloaderShop::App.get(:mark) { settings.respond_to?(:mark) ? settings.mark.to_s : 'none' }\n")
          # At the boot a before_load block has no class of lib yet.
          code = code.sub('ReloaderMark', 'Class.new { define_method(:initialize) { |app| @app = app }; define_method(:call) { |env| @app.call(env).first(2) << ["marked"] } }') if hook == :before_load
          Padrino.public_send(hook) { eval(code) } # rubocop:disable Security/Eval
          start
          before = [bodies(path), @lists.map(&:size), @apps.size]
          3.times do |number|
            break_and_repair('models/reloader_order.rb', number)
            write('lib/reloader_word.rb', '')
            assert_equal before, [bodies(path), @lists.map(&:size), @apps.size]
          end
          edit('lib/reloader_mark.rb', '+old', '+new')
          assert_equal %w[old+new], bodies('/order') if code == 'Padrino.use(ReloaderMark)'
        end
      end
    end

    it 'should run the blocks of before_load and after_load added after the boot too, without keeping what they add' do
      start
      Padrino.before_load { ReloaderRuns << ReloaderOrder.new.label && Padrino.configure_apps {} }
      Padrino.after_load { ReloaderRuns << ReloaderOrder.new.label && Padrino.configure_apps {} }
      sizes = @lists.map(&:size)
      edit_order
      visit('/order')
      assert_equal %w[old new], ReloaderRuns
      break_and_repair('models/reloader_order.rb', 2)
      assert_equal %w[new], bodies('/order')
      assert_equal sizes, @lists.map(&:size)
    end

    it 'should run once a block of after_load that comes later, when a folder added to the paths loads' do
      hook = write('config/reloader_hook.rb', "Padrino.after_load { ReloaderRuns << ReloaderOrder.new.label }\n")
      write('app/controllers/home.rb', "require '#{hook}'\nReloaderShop::App.get(:home) { 'home' }\n")
      write('late/reloader_late.rb', "class ReloaderLate; end\n")
      job = write('jobs/reloader_job.rb', "class ReloaderJob; end\n")
      initializer("Padrino.require_dependencies('#{@dir}/jobs/*.rb')\nPadrino.dependency_paths << '#{@dir}/late/*.rb'\n")
      start
      visit('/home')
      File.delete(job)
      %w[old new newer newest].each_cons(2) do |from, to|
        ReloaderRuns.clear
        edit_order("'#{from}'", "'#{to}'")
        assert_equal ['home', [to]], [visit('/home').body, ReloaderRuns]
      end
    end

    it 'should add as often as at the start what a file adds that waits for another one' do
      write_marks
      write('lib/reloader_a.rb', "Padrino.use(ReloaderMarks, 'a')\nPadrino.after_load { ReloaderRuns << :a }\nReloaderB\n")
      write('lib/later/reloader_b.rb', "Padrino.use(ReloaderMarks, 'b')\nclass ReloaderB; end\n")
      start
      assert_equal ['a b a 0', %i[a a]], [visit('/marks').body, ReloaderRuns]
      %w[old new newer].each_cons(2) do |from, to|
        ReloaderRuns.clear
        edit_order("'#{from}'", "'#{to}'")
        assert_equal ['a b a 0', %i[a a]], [visit('/marks').body, ReloaderRuns]
      end
    end

    it 'should keep the settings of an application that a file mounts ahead of naming a class of a later one' do
      write('api/app.rb', "class ReloaderApi < Padrino::Application\n  set :reload, true\n  get('/') { settings.names }\nend\n")
      write('lib/reloader_a.rb', "Padrino.configure_apps { set :names, 'a' }\nPadrino.mount('ReloaderApi', app_file: '#{@dir}/api/app.rb').to('/api')\nReloaderB\n")
      write('lib/later/reloader_b.rb', "class ReloaderB; end\n")
      start
      assert_equal 'a', visit('/api/').body
      edit_order
      assert_equal 'a', visit('/api/').body
      edit('api/app.rb', "get('/')", "get('/x') { 'x' }\n  get('/')")
      assert_equal 'a', visit('/api/').body
    end

    it 'should not load an application once the file of lib that mounted it no longer does' do
      write('api/app.rb', "ReloaderRuns << :api\nPadrino.configure_apps { set :names, 'api' }\nclass ReloaderApi < Padrino::Application\n  set :reload, true\nend\n")
      write('app/controllers/names.rb', "ReloaderShop::App.get(:names) { settings.respond_to?(:names).to_s }\n")
      write('lib/reloader_a.rb', "Padrino.mount('ReloaderApi', app_file: '#{@dir}/api/app.rb').to('/api')\n")
      start
      edit_order
      assert_equal ['true', %i[api api]], [visit('/names').body, ReloaderRuns]
      write('lib/reloader_a.rb', "# nothing\n")
      2.times do |number|
        edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label")
        assert_equal ['false', %i[api api]], [visit('/names').body, ReloaderRuns]
      end
    end

    it 'should load an application ahead of the file of lib that only names it, as an initializer did' do
      write('sub/main.rb', "class ReloaderApi < Padrino::Application\n  set :reload, true\n  get('/') { 'one' }\nend\n")
      write('lib/reloader_a.rb', "Padrino.mount('ReloaderApi').to('/api')\n")
      initializer("require '#{@dir}/sub/main'\n")
      start
      assert_equal 'one', visit('/api/').body
      edit_order
      assert_equal 'one', visit('/api/').body
      edit('sub/main.rb', 'one', 'two')
      assert_equal 'two', visit('/api/').body
    end

    it 'should not load an application ahead of the file of lib that requires and mounts it' do
      write('api/app.rb', "class ReloaderApi < Padrino::Application\n  set :reload, true\n  get('/') { settings.names }\nend\n")
      code = "Padrino.configure_apps { set :names, 'a' }\nrequire '#{@dir}/api/app'\nPadrino.mount(ReloaderApi).to('/api')\n"
      write('lib/reloader_a.rb', code)
      write('lib/later/reloader_b.rb', "class ReloaderB; end\n")
      start
      answers = [visit('/api/').body]
      write('lib/reloader_a.rb', "#{code}ReloaderB\n") # which waits, and runs twice
      2.times do |number|
        answers << visit('/api/').body
        edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label")
      end
      assert_equal %w[a a a], answers
    end

    it 'should load a file of lib that loads its own folder' do
      write('lib/reloader_a.rb', "Padrino.require_dependencies('#{@dir}/lib/**/*.rb')\nReloaderRuns << ReloaderB.name\n")
      write('lib/later/reloader_b.rb', "class ReloaderB; end\n")
      start
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal %w[ReloaderB] * 2, ReloaderRuns
    end

    it 'should load files that another thread or fiber requires' do
      %w[a b].each { |name| write("services/#{name}.rb", "Padrino.configure_apps { ReloaderRuns << :#{name} }\n") }
      initializer("Thread.new { require '#{@dir}/services/a' }.join\nFiber.new { require '#{@dir}/services/b' }.resume\n")
      deep = ->(calls) { calls.zero? ? boot : deep.call(calls - 1) } # as under a server
      deep.call(200)
      assert_equal %i[a b], ReloaderRuns.sort
    end

    [true, false].each do |reloads|
      it "should keep what a file adds in its first try only#{' in production' unless reloads}" do
        Padrino::Reloader.enabled = reloads
        write_marks
        write('lib/reloader_a.rb', "unless defined?(RELOADER_ADDED)\n  RELOADER_ADDED = true\n  Padrino.use(ReloaderMarks, 'a')\nend\nReloaderB\n")
        write('lib/later/reloader_b.rb', "class ReloaderB; end\n")
        start
        assert_equal 'a 0', visit('/marks').body
        edit_order if reloads
        assert_equal 'a 0', visit('/marks').body
      ensure
        Padrino::Reloader.enabled = true
        Object.send(:remove_const, :RELOADER_ADDED) if defined?(RELOADER_ADDED)
      end

      it "should keep the application that a file mounts ahead of naming a class of a later one#{' in production' unless reloads}" do
        Padrino::Reloader.enabled = reloads
        write('app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n  end\nend\n") unless reloads
        write('api/app.rb', "class ReloaderApi < Padrino::Application\n  get('/') { 'api' }\nend\n")
        write('lib/reloader_a.rb', "Padrino.mount('ReloaderApi', app_file: '#{@dir}/api/app.rb').to('/api')\nPadrino.after_load { ReloaderB }\nReloaderB\n")
        write('lib/later/reloader_b.rb', "class ReloaderB; end\n")
        start
        2.times do |number|
          assert_equal %w[api /api /], [visit('/api/').body, *@apps.map(&:uri_root)]
          edit('lib/later/reloader_b.rb', 'end', "def try#{number}; end; end") if reloads
        end
      ensure
        Padrino::Reloader.enabled = true
      end

      it "should load a part of a class again with the class, whatever else it requires#{' in production' unless reloads}" do
        Padrino::Reloader.enabled = reloads
        write('app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n  end\nend\n") unless reloads
        write('config/reloader_rates.rb', "ReloaderRuns << :rates\n")
        write('lib/reloader_a.rb', "class ReloaderA\n  require_relative 'reloader_a/tax'\n  require_relative '../config/reloader_rates'\n  include ReloaderB\nend\n")
        write('lib/reloader_a/tax.rb', "class ReloaderA\n  class Tax; end\nend\n")
        write('lib/reloader_a/last/reloader_b.rb', "module ReloaderB; end\n")
        write('app/controllers/tax.rb', "ReloaderShop::App.get(:tax) { ReloaderA::Tax.name }\n")
        start
        assert_equal ['ReloaderA::Tax', [:rates]], [visit('/tax').body, ReloaderRuns]
      ensure
        Padrino::Reloader.enabled = true
      end
    end

    it 'should show the text of the application that sets up last, also when an earlier one has the same file' do
      shared = write('shared_texts/en.yml', "en:\n  reloader_word: shared\n")
      write('api/app.rb', "class ReloaderApi < Padrino::Application\n  set :locale_path, ['#{shared}', '#{write('api/en.yml', "en:\n  reloader_word: api\n")}']\nend\n")
      write('config/apps.rb', "Padrino.mount('ReloaderApi', app_file: '#{@dir}/api/app.rb').to('/api')\n#{File.read("#{@dir}/config/apps.rb")}")
      edit('app/app.rb', 'class App < Padrino::Application', "class App < Padrino::Application\n  set :locale_path, ['#{shared}']")
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { I18n.t(:reloader_word) }\n")
      start
      2.times do |number|
        assert_equal 'shared', visit('/word').body
        edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label")
      end
    end

    it 'should keep the order of the texts, with those of an application that does not reload and of a hook' do
      word = ->(name) { "en:\n  reloader_word: #{name}\n  reloader_#{name}: #{name}\n" }
      write('app/locale/en.yml', "#{word.call('app')}  reloader_hook_word: app\n")
      hook = write('texts/en.yml', "en:\n  reloader_hook_word: hook\n")
      write('api/app.rb', "class ReloaderApi < Padrino::Application\n  set :reload, false\n  set :locale_path, ['#{write('api/en.yml', word.call('api'))}']\nend\n")
      write('config/apps.rb', "#{File.read("#{@dir}/config/apps.rb")}Padrino.mount('ReloaderApi', app_file: '#{@dir}/api/app.rb').to('/api')\n")
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { [I18n.t(:reloader_word), I18n.t(:reloader_app), I18n.t(:reloader_hook_word)].join(' ') }\n")
      Padrino.after_load { I18n.load_path << hook }
      start
      3.times do |number|
        assert_equal ['api app app', 1], [visit('/word').body, I18n.load_path.flatten.count(hook)]
        edit(*(number == 1 ? ['app/locale/en.yml', "en:\n", "en:\n  x: 1\n"] : ['models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label"]))
      end
    end

    it 'should keep the last place of a file of texts that the project lists twice' do
      word = ->(name) { "en:\n  reloader_word: #{name}\n" }
      ours, other = %w[ours other].map { |name| write("texts/#{name}.yml", word.call(name)) }
      I18n.load_path += [ours, other]
      write('app/locale/en.yml', "en: {}\n")
      edit('app/app.rb', "true\n", "true\n    I18n.load_path += ['#{ours}']\n")
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { I18n.t(:reloader_word) }\n")
      start
      counts = Array.new(3) do |number|
        assert_equal 'ours', visit('/word').body
        edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label")
        I18n.load_path.flatten.count(ours)
      end
      assert_operator counts.last, :<=, 2, 'the list grows with each reload'
    end

    it 'should put the texts of a new file and of applications mounted in another order where a start does' do
      word = ->(name) { "en:\n  reloader_word: #{name}\n" }
      mounts = %w[Api Two].map do |name|
        write("#{name}/locale/en.yml", word.call(name))
        file = write("#{name}/app.rb", "class Reloader#{name} < Padrino::Application\n  set :reload, true\n  set :locale_path, proc { Dir[\"#{@dir}/#{name}/locale/*.yml\"].sort }\nend\n")
        "Padrino.mount('Reloader#{name}', app_file: '#{file}').to('/#{name}')\n"
      end
      write('config/apps.rb', "#{mounts.join}#{File.read("#{@dir}/config/apps.rb")}")
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { [I18n.t(:reloader_word), I18n.t(:reloader_last)].join(' ') }\n")
      start
      I18n.load_path << write('texts/last.yml', "en:\n  reloader_last: last\n")
      answers = [visit('/word').body]
      { 'Api/locale/zz.yml' => word.call('new'), 'Two/locale/zz.yml' => "#{word.call('newer')}  reloader_last: newer\n" }.each do |file, text|
        write(file, text)
        answers << visit('/word').body
        edit('models/reloader_order.rb', 'def label', "def try#{answers.size}; end\n  def label")
        answers << visit('/word').body
      end
      File.delete("#{@dir}/Two/locale/zz.yml")
      answers << visit('/word').body
      edit('config/apps.rb', mounts.join, mounts.reverse.join)
      assert_equal ['Two last', 'Two last', 'Two last', 'newer last', 'newer last', 'Two last', 'new last'], [*answers, visit('/word').body]
    end

    it 'should keep the own texts of a project when an application adds those of a gem again, as padrino-admin does' do
      gem = write('gem/en.yml', "en:\n  reloader_word: gem\n  reloader_late: gem\n")
      write('app/locale/en.yml', "en:\n  reloader_word: own\n")
      edit('app/app.rb', "set :reload, true\n", "set :reload, true\n    I18n.load_path += ['#{gem}']\n")
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { [I18n.t(:reloader_word), I18n.t(:reloader_late)].join(' ') }\n")
      start
      I18n.load_path << write('texts/late.yml', "en:\n  reloader_late: late\n")
      answers = [visit('/word').body]
      %w[one two].each do |name|
        edit('app/app.rb', "set :reload, true\n", "set :reload, true\n    set :#{name}, 1\n")
        answers << visit('/word').body
      end
      edit('app/locale/en.yml', 'own', 'new')
      assert_equal ['own late', 'own late', 'own late', 'new late'], [*answers, visit('/word').body]
    end

    it 'should drop the texts of an application that is no longer mounted' do
      word = ->(name) { "en:\n  reloader_word: #{name}\n" }
      write('app/locale/en.yml', word['app'])
      write('two/locale/en.yml', word['two'])
      file = write('two/app.rb', "class ReloaderTwo < Padrino::Application\n  set :reload, true\nend\n")
      write('config/apps.rb', File.read("#{@dir}/config/apps.rb") + "\nPadrino.mount('ReloaderTwo', app_file: '#{file}').to('/two')\n")
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { I18n.t(:reloader_word) }\n")
      start
      answers = [visit('/word').body]
      edit('config/apps.rb', "\nPadrino.mount('ReloaderTwo'", "\n# ('ReloaderTwo'")
      assert_equal %w[two app], [*answers, visit('/word').body]
    end

    it 'should load an application that an initializer requires ahead of lib' do
      file = write('api/app.rb', "class ReloaderApi < Padrino::Application\n  set :reload, true\n  set :early, !defined?(ReloaderLate)\n" \
        "  get('/') { [settings.early, settings.sessions].join(' ') }\nend\n")
      write('lib/reloader_late.rb', "class ReloaderLate; end\nPadrino.configure_apps { enable :sessions }\n")
      initializer("require '#{file}'\n")
      write('config/apps.rb', File.read("#{@dir}/config/apps.rb").sub("to('/')", "to('/shop')") + "\nPadrino.mount('ReloaderApi', app_file: '#{file}').to('/api')\n")
      start
      assert_equal ['true false'], bodies('/api/')
      edit_order
      assert_equal ['true false'], bodies('/api/')
    end

    # Mounts applications ahead of the project's, by name; each has the texts of its folder.
    def mount_with_texts(*names, reload: true)
      mounts = names.map do |name|
        file = write("#{name}/app.rb", "class Reloader#{name} < Padrino::Application\n  set :reload, #{reload}\n  set :locale_path, proc { Dir[\"#{@dir}/#{name}/locale/*.yml\"].sort }\nend\n")
        "Padrino.mount('Reloader#{name}', app_file: '#{file}').to('/#{name}')\n"
      end
      write('config/apps.rb', "#{mounts.join}#{File.read("#{@dir}/config/apps.rb")}")
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { I18n.t(:reloader_word, default: 'none') }\n")
      mounts
    end

    def word(name)
      "en:\n  reloader_word: #{name}\n"
    end

    it 'should put the texts of a new file of an application behind those that an after_load hook adds' do
      mount_with_texts('Api', 'Two')
      write('Api/locale/en.yml', word('api'))
      hook = write('texts/hook.yml', word('hook'))
      Padrino.after_load { I18n.load_path += [hook] }
      start
      answers = [visit('/word').body]
      %w[Two Api].each do |name|
        write("#{name}/locale/zz.yml", "en:\n  reloader_other: other\n")
        answers << visit('/word').body
      end
      edit_order
      assert_equal %w[api api api api], [*answers, visit('/word').body]
    end

    it 'should leave the texts of an application that does not reload in their place' do
      mounts = mount_with_texts('Api') + mount_with_texts('Gem', reload: false)
      write('config/apps.rb', File.read("#{@dir}/config/apps.rb").delete_prefix(mounts.last).sub(mounts.first) { mounts.join })
      write('Gem/locale/en.yml', word('gem'))
      edit('Gem/app.rb', '/Gem/locale/*.yml', '/{Gem,shared}/locale/*.yml')
      edit('Api/app.rb', '/Api/locale/*.yml', '/{Api,shared}/locale/*.yml')
      write('shared/locale/en.yml', "en:\n  reloader_shared: shared\n")
      write('app/controllers/shared.rb', "ReloaderShop::App.get(:shared) { I18n.t(:reloader_shared, default: 'none') }\n")
      start
      I18n.load_path << write('texts/late.yml', word('late'))
      answers = [visit('/word').body]
      write('Api/locale/en.yml', word('api'))
      answers << visit('/word').body
      edit('config/apps.rb', mounts.first, '')
      assert_equal %w[late late late shared], [*answers, *bodies('/word', '/shared')]
    end

    it 'should do without a file of texts that boot.rb added while it is away' do
      mount_with_texts
      files = %w[one two three].map { |name| write("texts/#{name}.yml", word(name)) }
      I18n.load_path += files.first(2)
      start
      I18n.load_path << files.last
      answers = [visit('/word').body]
      File.rename(files.last, "#{files.last}.away")
      File.rename(files.first, "#{files.first}.away")
      2.times do |number|
        edit('models/reloader_order.rb', 'def label', "def away#{number}; end\n  def label")
        answers << visit('/word').body
      end
      File.rename("#{files.first}.away", files.first)
      edit('models/reloader_order.rb', 'def label', "def first_back; end\n  def label")
      answers << visit('/word').body
      File.rename("#{files.last}.away", files.last)
      edit('models/reloader_order.rb', 'def label', "def last_back; end\n  def label")
      assert_equal %w[three two two two three], [*answers, visit('/word').body]
    end

    it 'should put a file of texts back in its place that was away while only a text changed' do
      mount_with_texts('Api')
      write('Api/locale/en.yml', word('api'))
      start
      last = write('texts/last.yml', word('last'))
      I18n.load_path << last
      Padrino::Reloader.special_files << last
      answers = [visit('/word').body]
      File.rename(last, "#{last}.away")
      edit('Api/locale/en.yml', 'api', 'edited')
      answers << visit('/word').body
      File.rename("#{last}.away", last)
      edit('Api/locale/en.yml', 'edited', 'again')
      assert_equal %w[last edited last], [*answers, visit('/word').body]
    end

    it 'should put the first file of texts of an application where a start does' do
      mount_with_texts('Api', 'Two')
      hook = write('texts/hook.yml', word('hook'))
      Padrino.after_load { I18n.load_path += [hook] }
      start
      I18n.load_path << write('texts/late.yml', "en:\n  reloader_late: late\n")
      write('app/controllers/late.rb', "ReloaderShop::App.get(:late) { I18n.t(:reloader_late) }\n")
      answers = [visit('/word').body]
      write('Two/locale/en.yml', "#{word('two')}  reloader_late: early\n")
      answers << visit('/word').body
      write('Api/locale/en.yml', word('api'))
      assert_equal %w[hook two two late], [*answers, *bodies('/word', '/late')]
    end

    it 'should drop the texts of an application that is no longer mounted, also after a reload that failed' do
      mounts = mount_with_texts('Api', 'Two')
      %w[Api Two].each { |name| write("#{name}/locale/en.yml", word(name)) }
      start
      answers = [visit('/word').body]
      edit('config/apps.rb', mounts.last, "raise 'stop'\n")
      capture_io { assert_raises(RuntimeError) { visit('/order') } }
      edit('config/apps.rb', "#{mounts.first}raise 'stop'\n", '')
      assert_equal %w[Two none], [*answers, visit('/word').body]
    end

    it 'should put a new file of a folder that a hook adds ahead of an application that does not reload' do
      mount_with_texts('Gem', reload: false)
      write('Gem/locale/en.yml', word('gem'))
      Padrino.after_load { I18n.load_path += Dir["#{@dir}/texts/*.yml"].sort }
      start
      answers = [visit('/word').body]
      write('texts/new.yml', word('new'))
      edit('models/reloader_order.rb', 'def label', "def other; end\n  def label")
      assert_equal %w[gem gem], [*answers, visit('/word').body]
    end

    it 'should have the texts that a start has while the code loads' do
      mount_with_texts('Api')
      write('Api/locale/en.yml', word('api'))
      I18n.load_path << write('texts/en.yml', "en:\n  reloader_note: one\n")
      write('lib/notes.rb', "ReloaderNotes = [:reloader_word, :reloader_note].map { |text| I18n.t(text, default: 'none') }\n")
      write('Api/controllers/notes.rb', "ReloaderApi.get(:notes) { [*ReloaderNotes, I18n.t(:reloader_word)].join(' ') }\n")
      start
      answers = bodies('/Api/notes')
      write('texts/en.yml', "en:\n  reloader_note: two\n")
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal ['none one api', 'none two api'], answers + bodies('/Api/notes')
    end

    it 'should keep the texts of an application that still answers when a reload fails' do
      mount_with_texts('Gem', reload: false)
      write('Gem/locale/en.yml', word('gem'))
      start
      source = File.read("#{@dir}/models/reloader_order.rb")
      write('models/reloader_order.rb', "#{source}end\n")
      2.times do
        capture_io { assert_raises(SyntaxError) { reload } }
        assert_equal 'gem', I18n.t(:reloader_word)
      end
      write('models/reloader_order.rb', source)
      assert_equal 'gem', visit('/word').body
    end

    it 'should put what a hook adds while only a text changed ahead of the texts of an application' do
      mount_with_texts('Api')
      write('Api/locale/en.yml', word('api'))
      Padrino.after_load { I18n.load_path += Dir["#{@dir}/texts/*.yml"].sort }
      start
      answers = [visit('/word').body]
      write('texts/new.yml', word('new'))
      edit('Api/locale/en.yml', 'api', 'edited')
      assert_equal %w[api edited], [*answers, visit('/word').body]
    end

    it 'should give the place of an application that is no longer mounted to the one that replaces it' do
      mounts = mount_with_texts('Api', 'Two')
      write('Two/locale/en.yml', word('two'))
      %w[Api Two].each { |name| write("#{name}/controllers/word.rb", "Reloader#{name}.get(:word) { I18n.t(:reloader_word) }\n") }
      write('config/apps.rb', mounts.first)
      start
      I18n.load_path << write('texts/late.yml', word('late'))
      answers = bodies('/Api/word')
      write('config/apps.rb', mounts.last)
      assert_equal %w[late late], answers + bodies('/Two/word')
    end

    it 'should follow the files of a list with no other texts' do
      mount_with_texts('Api')
      file = write('Api/locale/a.yml', word('one'))
      I18n.load_path = []
      start
      answers = [visit('/word').body]
      File.delete(file)
      write('Api/locale/b.yml', word('two'))
      assert_equal %w[one two], [*answers, visit('/word').body]
      assert_equal ["#{@dir}/Api/locale/b.yml"], I18n.load_path.grep(/Api/)
    end

    it 'should keep the texts of an application that does not reload when a reload failed ahead of its mount' do
      mounts = mount_with_texts('Api')
      mount_with_texts('Gem', reload: false)
      %w[Api Gem].each { |name| edit("#{name}/app.rb", "#{name}/locale/*.yml", 'shared/*.yml') }
      write('shared/en.yml', word('shared'))
      start
      answers = [visit('/word').body]
      edit('config/apps.rb', "Padrino.mount('ReloaderGem'", "raise 'stop'\nPadrino.mount('ReloaderGem'")
      source = File.read("#{@dir}/config/apps.rb")
      first, rest = source.split("raise 'stop'\n")
      write('config/apps.rb', "#{mounts.first}raise 'stop'\n#{first.sub(mounts.first, '')}#{rest.sub(mounts.first, '')}")
      capture_io { assert_raises(RuntimeError) { visit('/order') } }
      write('config/apps.rb', "#{first}#{rest}".sub(mounts.first, ''))
      assert_equal %w[shared shared], [*answers, visit('/word').body]
    end

    it 'should load the files of an application again that inherits from a mounted one which does not reload' do
      mount_with_texts('Gem', reload: false)
      write('Gem/controllers/list.rb', "ReloaderGem.get(:list) { 'list' }\n")
      file = write('api/app.rb', "class ReloaderApi < ReloaderGem\n  set :reload, true\nend\n")
      write('api/controllers/orders.rb', "ReloaderApi.get(:orders) { ReloaderOrder.new.label }\n")
      write('models/reloader_order.rb', "class ReloaderOrder\n  def label\n    'one'\n  end\nend\n")
      edit('config/apps.rb', "to('/Gem')\n", "to('/Gem')\nPadrino.mount('ReloaderApi', app_file: '#{file}').to('/api')\n")
      start
      answers = bodies('/api/orders')
      %w[two three].inject('one') do |last, label|
        edit('models/reloader_order.rb', last, label)
        answers << visit('/api/orders').body
        label
      end
      assert_equal %w[one two three], answers
      assert_equal "#{@dir}/api", ReloaderApi.root
    end

    it 'should keep the app_root of an application that does not reload, which a subclass does not inherit' do
      mount_with_texts('Gem', reload: false)
      write('alt/views/page.erb', 'page')
      write('alt/controllers/page.rb', "ReloaderGem.get(:page) { File.read(\"\#{settings.views}/page.erb\") }\n")
      write('api/app.rb', "class ReloaderApi < ReloaderGem\n  set :reload, true\nend\n")
      write('api/controllers/orders.rb', "ReloaderApi.get(:orders) { 'orders' }\n")
      edit('config/apps.rb', "app.rb').to('/Gem')\n", "app.rb', app_root: '#{@dir}/alt').to('/Gem')\nPadrino.mount('ReloaderApi', app_file: '#{@dir}/api/app.rb').to('/api')\n")
      start
      expected = %w[page orders]
      assert_equal expected, bodies('/Gem/page', '/api/orders')
      source = File.read("#{@dir}/models/reloader_order.rb")
      2.times do |number|
        write('models/reloader_order.rb', "#{source}end\n")
        capture_io { assert_raises(SyntaxError) { reload } }
        assert_equal "#{@dir}/alt", ReloaderGem.root
        write('models/reloader_order.rb', "#{source}# #{number}\n")
        assert_equal expected, bodies('/Gem/page', '/api/orders')
      end
    end

    it 'should read the texts of the code in the language of the start, not of the last visitor' do
      mount_with_texts('Gem')
      write('Gem/locale/xx.yml', "xx:\n  reloader_word: gem\n")
      write('Gem/controllers/word.rb', "ReloaderGem.before { I18n.locale = params[:lang] }\nReloaderGem.get(:word) { [ReloaderSeen, I18n.t(:reloader_word)].join(' ') }\n")
      write('lib/zeta.rb', "ReloaderSeen = I18n.with_locale(:en) { I18n.t(:reloader_word, default: 'none') } + I18n.t(:reloader_word, default: 'none')\n")
      start
      language = I18n.locale
      answers = [visit('/Gem/word?lang=xx').body]
      edit('models/reloader_order.rb', 'old', 'new')
      answers << visit('/Gem/word?lang=xx').body
      write('Gem/locale/xx.yml', "xx:\n  reloader_word: gem two\n")
      assert_equal ['nonenone gem', 'nonenone gem', 'nonenone gem two'], [*answers, visit('/Gem/word?lang=xx').body]
      edit('models/reloader_order.rb', 'new', 'newer')
      reload
      assert_equal :xx, I18n.locale
    ensure
      I18n.locale = language || :en
    end

    it 'should load the code in the language that an initializer sets, on each reload' do
      language = I18n.locale
      initializer("I18n.locale = :de\n")
      write('lib/zeta.rb', "ReloaderSeen = I18n.locale\nI18n.locale = :fr\n")
      start
      seen = [ReloaderSeen]
      %w[old one two].each_cons(2) do |from, to|
        edit('models/reloader_order.rb', from, to)
        reload
        seen << ReloaderSeen
      end
      assert_equal %i[de de de], seen
    ensure
      I18n.locale = language || :en
    end

    it 'should leave an application that does not reload alone once it is not mounted' do
      gem = mount_with_texts('Gem', reload: false).first
      write('Gem/controllers/part.rb', "ReloaderGem.get(:part) { 'part' }\n")
      start
      edit('config/apps.rb', gem, '')
      visit('/order')
      labels = %w[old one two].each_cons(2).map do |from, to|
        edit('models/reloader_order.rb', from, to)
        visit('/order').body
      end
      assert_equal(%w[one two], labels.map { |body| body[/one|two/] })
      write('config/apps.rb', gem + File.read("#{@dir}/config/apps.rb"))
      assert_equal 'part', visit('/Gem/part').body
    end

    it 'should run the code again for an edited text, which it can have read' do
      mount_with_texts('Gem')
      write('Gem/locale/en.yml', word('old'))
      write('app/controllers/words.rb', "ReloaderShop::App::WORD = I18n.t(:reloader_word)\nReloaderShop::App.get(:words) { [ReloaderShop::App::WORD, I18n.t(:reloader_word)].join(' ') }\n")
      start
      answers = [visit('/words').body]
      edit('Gem/locale/en.yml', 'old', 'new')
      assert_equal ['old old', 'new new'], [*answers, visit('/words').body]
    end

    it 'should give the texts to a hook that asks the application for them, after an edit of a text too' do
      mount_with_texts('Gem')
      write('Gem/locale/en.yml', word('old'))
      write('Gem/controllers/word.rb', "ReloaderGem.get(:word) { I18n.t(:reloader_word) }\n")
      asked = []
      Padrino.after_load { asked << Rack::MockRequest.new(Padrino.application).get('/Gem/word').body }
      start
      Padrino.after_load { asked << I18n.t(:reloader_word) }
      edit('Gem/locale/en.yml', 'old', 'new')
      visit('/Gem/word')
      assert_equal %w[old new new], asked
    end

    it "should leave the language that the code sets, but for a visitor's own" do
      language = I18n.locale
      initializer("I18n.locale = :de\n")
      write('lib/zeta.rb', "I18n.locale = :de\n")
      start
      languages = [%w[:de :es], %w[:es :de]].map do |from, to|
        edit('lib/zeta.rb', from, to)
        visit('/order')
        I18n.locale
      end
      I18n.locale = :fr
      in_project { ReloaderShop::App.new }
      edit('lib/zeta.rb', ':de', ':es')
      visit('/order')
      assert_equal %i[es de fr], [*languages, I18n.locale]
    ensure
      I18n.locale = language || :en
    end

    it 'should follow the language that lib sets once a controller that failed is repaired' do
      language = I18n.locale
      write('lib/zeta.rb', "I18n.locale = :de\n")
      write('app/controllers/zeta.rb', "ReloaderZeta = 1\n")
      start
      edit('lib/zeta.rb', ':de', ':es')
      edit('app/controllers/zeta.rb', '= 1', '= missing')
      assert_raises(NameError) { visit('/order') }
      edit('app/controllers/zeta.rb', '= missing', '= 2')
      visit('/order')
      assert_equal :es, I18n.locale
    ensure
      I18n.locale = language || :en
    end

    it 'should follow the language that lib sets before an application has answered' do
      language = I18n.locale
      write('lib/zeta.rb', "I18n.locale = :de\n")
      boot
      edit('lib/zeta.rb', ':de', ':es')
      reload
      assert_equal :es, I18n.locale
    ensure
      I18n.locale = language || :en
    end

    it 'should keep the language that is set below Padrino.load!' do
      language = I18n.locale
      boot
      I18n.locale = :de
      in_project { @front = Padrino.application }
      edit_order
      visit('/order')
      assert_equal :de, I18n.locale
    ensure
      I18n.locale = language || :en
    end

    it 'should follow the language that a controller sets as it loads' do
      language = I18n.locale
      write('app/controllers/zeta.rb', "I18n.locale = :de\n")
      start
      edit('app/controllers/zeta.rb', ':de', ':es')
      visit('/order')
      assert_equal :es, I18n.locale
    ensure
      I18n.locale = language || :en
    end

    it 'should let a thread follow the default language still, also after an edit that fails' do
      config = I18n.config
      default = I18n.default_locale
      I18n.config = I18n::Config.new
      write('lib/zeta.rb', "I18n.default_locale = :de\n")
      start
      write('lib/zeta.rb', "I18n.default_locale = :es\n")
      visit('/order')
      I18n.default_locale = :de
      assert_equal :de, I18n.locale
      write('lib/zeta.rb', "I18n.default_locale = :de\n")
      visit('/order')
      write('lib/zeta.rb', "I18n.default_locale = :es\nReloaderMistyped\n")
      assert_raises(NameError) { visit('/order') }
      I18n.default_locale = :fr
      assert_equal :fr, I18n.locale
    ensure
      I18n.default_locale = default
      I18n.config = config
    end

    it 'should ignore a hook that asks for a reload when only a text changed' do
      mount_with_texts('Gem')
      write('Gem/locale/en.yml', word('gem'))
      Padrino.after_load { Padrino.reload! }
      start
      assert_equal 'gem', visit('/word').body
      write('Gem/locale/en.yml', word('gem two'))
      assert_equal 'gem two', visit('/word').body
    end

    it 'should leave an application that does not reload alone while the code loads' do
      mount_with_texts('Gem', reload: false)
      write('Gem/locale/en.yml', word('gem'))
      write('alt/keep.rb', '')
      edit('config/apps.rb', "app.rb').to('/Gem')", "app.rb', app_root: '#{@dir}/alt').to('/Gem')")
      edit('Gem/app.rb', 'class ReloaderGem', "require_relative 'part'\nclass ReloaderGem")
      write('Gem/part.rb', "ReloaderGemPart = 'part'\n")
      write('alt/controllers/part.rb', "ReloaderGem.get(:part) { ReloaderGemPart }\n")
      write('lib/zeta.rb', "ReloaderSeen = defined?(ReloaderGem) && [ReloaderGem.root, I18n.t(:reloader_word)]\n")
      start
      reload
      2.times do |number|
        write('models/reloader_order.rb', "#{File.read("#{@dir}/models/reloader_order.rb")}# #{number}\n")
        assert_equal 'part', visit('/Gem/part').body
        assert_equal ["#{@dir}/alt", 'gem'], ReloaderSeen
      end
    end

    {
      'a mount loads' => '', 'config/apps.rb requires' => "require_relative '../Gem/app'\n",
      'config/apps.rb loads' => "Padrino.require_dependencies(Padrino.root('Gem/app.rb'))\n"
    }.each do |which, ahead|
      it "should keep what the file of an application that does not reload brought in, which #{which}" do
        mount_with_texts('Gem', reload: false)
        write('config/apps.rb', ahead + File.read("#{@dir}/config/apps.rb"))
        write('services/pay.rb', "require_relative 'rate'\nclass ReloaderPay; def self.go; ReloaderRate.go; end; end\n")
        write('services/rate.rb', "class ReloaderRate; def self.go; 'old'; end; end\n")
        write('services/late.rb', "ReloaderLate = 'late'\n")
        edit('Gem/app.rb', 'class ReloaderGem', "require_relative '../services/pay'\nautoload :ReloaderLate, '#{@dir}/services/late.rb'\nclass ReloaderGem")
        write('Gem/controllers/pay.rb', "ReloaderGem.get(:pay) { [ReloaderPay.go, ReloaderLate].join(' ') }\n")
        start
        answers = bodies('/Gem/pay')
        [%w[models/reloader_order.rb old one], %w[services/rate.rb old new], %w[models/reloader_order.rb one two]].each do |change|
          edit(*change)
          answers << visit('/Gem/pay').body
        end
        assert_equal ['old late', 'old late', 'new late', 'new late'], answers
      end
    end

    it 'should run again what the file of an application that does not reload loads from other folders' do
      mount_with_texts('Gem', reload: false)
      write('config/apps.rb', "require_relative '../Gem/app'\n#{File.read("#{@dir}/config/apps.rb")}")
      edit('Gem/app.rb', 'class ReloaderGem', "Padrino.require_dependencies('#{@dir}/services/*.rb')\nclass ReloaderGem")
      write('services/line.rb', "class ReloaderOrder; class Line < ReloaderOrder; end; end\n")
      write('models/reloader_order.rb', "class ReloaderOrder; def label; 'old'; end; end\n")
      write('app/controllers/line.rb', "ReloaderShop::App.get(:line) { ReloaderOrder::Line.new.label }\n")
      write('Gem/controllers/line.rb', "ReloaderGem.get(:line) { ReloaderOrder::Line.new.label }\n")
      start
      answers = bodies('/line', '/Gem/line')
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal %w[old old new new], answers + bodies('/line', '/Gem/line')
    end

    it 'should load an application that is mounted by name, which one that does not reload requires' do
      gem = mount_with_texts('Gem', reload: false).first
      write('engines/two.rb', "class ReloaderTwo < Padrino::Application\n  set :reload, true\n  get('/') { 'two' }\nend\n")
      edit('Gem/app.rb', 'class ReloaderGem', "require_relative '../engines/two'\nclass ReloaderGem")
      write('config/apps.rb', "require_relative '../Gem/app'\nPadrino.mount('ReloaderTwo').to('/two')\n#{gem}")
      start
      answers = bodies('/two/')
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal %w[two two], answers + bodies('/two/')
    end

    it 'should run each file once when an application that does not reload had loaded a model ahead of the files that need it' do
      mount_with_texts('Gem', reload: false)
      write('models/rate.rb', "ReloaderRuns << :rate\nclass ReloaderRate; TAX = 2; end\n")
      edit('Gem/app.rb', 'class ReloaderGem', "Padrino.require_dependencies('#{@dir}/models/rate.rb')\nclass ReloaderGem")
      write('lib/total.rb', "require '#{@dir}/Gem/app.rb'\nReloaderRuns << :total\nclass ReloaderTotal; SUM = ReloaderRate::TAX; end\n")
      start
      assert_equal %i[rate total], ReloaderRuns
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal %i[rate total], ReloaderRuns.drop(2)
    end

    it 'should give a class a superclass on a later edit, whose part an application that does not reload brought in too' do
      mount_with_texts('Gem', reload: false)
      write('services/rate.rb', "class ReloaderRate; require_relative 'rate_tax'; end\n")
      write('services/rate_tax.rb', "class ReloaderRate; def self.tax; ReloaderOrder.new.label; end; end\n")
      edit('Gem/app.rb', 'class ReloaderGem', "require_relative '../services/rate'\nclass ReloaderGem")
      write('Gem/controllers/rate.rb', "ReloaderGem.get(:rate) { ReloaderRate.tax }\n")
      start
      edit_order
      assert_equal %w[new], bodies('/Gem/rate')
      edit('services/rate.rb', 'ReloaderRate;', 'ReloaderRate < ReloaderOrder;')
      assert_equal %w[new new], bodies('/order', '/Gem/rate')
      edit_order('new', 'last')
      assert_equal %w[last last], bodies('/order', '/Gem/rate')
    end

    it 'should show the error of a file to the request that needs it, which a file of config brought in' do
      write('services/rate.rb', "class ReloaderRate; def self.tax; ReloaderOrder.new.label; end; end\n")
      write('config/rate.rb', "require_relative '../services/rate'\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { require '#{@dir}/config/rate'; ReloaderRate.tax }\n")
      start
      assert_equal %w[old], bodies('/rate')
      edit('services/rate.rb', 'end; end', 'end; oops; end')
      assert_equal %w[old], bodies('/order')
      assert_raises(NameError) { visit('/rate') }
      return if RUBY_ENGINE == 'jruby' # it can't declare an autoload again once its file failed

      edit('services/rate.rb', 'oops; ', '')
      edit_order
      assert_equal %w[new new], bodies('/order', '/rate')
    end

    it 'should not load a controller of an application that is gone when one that stays has required a file for a request' do
      mounts = mount_with_texts('Gem', 'Two')
      edit('Gem/app.rb', 'set :reload, true', "set :reload, false\n  get('/part') { require_relative 'part'\n 'part' }")
      write('Gem/part.rb', '')
      write('Two/controllers/two.rb', "ReloaderTwo.get('/two') { 'two' }\n")
      start
      assert_equal %w[part two], [visit('/Gem/part').body, visit('/Two/two').body]
      write('config/apps.rb', mounts.first)
      visit('/order')
      refute Object.const_defined?(:ReloaderTwo)
    end

    it 'should not load an application that is no longer mounted next to one that does not reload' do
      mounts = mount_with_texts('Gem', 'Two')
      edit('Gem/app.rb', 'set :reload, true', 'set :reload, false')
      ahead = "require_relative '../Gem/app'\nPadrino.mounted_apps.map(&:app_obj)\n"
      write('config/apps.rb', [ahead, *mounts, 'Padrino.mounted_apps.map(&:app_obj)'].join)
      start
      visit('/order')
      assert Object.const_defined?(:ReloaderTwo)
      write('config/apps.rb', [ahead, mounts.first].join)
      2.times do |number|
        visit('/order')
        refute Object.const_defined?(:ReloaderTwo)
        write('lib/zeta.rb', "# #{number}\n")
      end
    end

    it 'should show the error of a file that only an application which does not reload requires, until it is fixed' do
      mount_with_texts('Gem', reload: false)
      write('services/rate.rb', "class ReloaderRate; OF = 'old'; end\n")
      edit('Gem/app.rb', 'class ReloaderGem', "require_relative '../services/rate'\nclass ReloaderGem")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate::OF }\n")
      start
      visit('/rate')
      edit('services/rate.rb', "'old'", 'ReloaderMistyped')
      assert_match(/ReloaderMistyped/, assert_raises(NameError) { visit('/rate') }.message)
      edit('services/rate.rb', 'ReloaderMistyped', "'new'")
      assert_equal %w[new], bodies('/rate')
    end

    it 'should run again what a part of an application that does not reload requires for a file of lib' do
      mount_with_texts('Gem', reload: false)
      write('services/rate.rb', "class ReloaderRate; OF = 'rate'; end\n")
      write('Gem/money.rb', "require_relative '../services/rate'\nmodule ReloaderMoney; end\n")
      write('lib/alpha.rb', "require_relative '../Gem/money'\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate::OF }\n")
      start
      visit('/rate')
      edit_order
      assert_equal %w[rate], bodies('/rate')
    end

    it 'should leave out what a file of lib no longer requires next to an application at the root that does not reload' do
      File.write("#{@dir}/config/apps.rb", "Padrino.mount('ReloaderRoot', app_file: '#{@dir}/root.rb').to('/root')\n", mode: 'a')
      write('root.rb', "class ReloaderRoot < Padrino::Application\n  set :reload, false\nend\n")
      write('app/parts/rate.rb', "class ReloaderRate; end\n")
      write('lib/alpha.rb', "require_relative '../app/parts/rate'\n")
      start
      visit('/order')
      write('lib/alpha.rb', '')
      visit('/order')
      refute Object.const_defined?(:ReloaderRate, false)
    end

    it 'should run again what a file requires next to an application that does not reload' do
      mount_with_texts('Gem', reload: false)
      write('services/line.rb', "class ReloaderOrder; class Line < ReloaderOrder; end; end\n")
      write('lib/alpha.rb', "require_relative '../services/line'\nrequire_relative '../Gem/app'\n")
      write('lib/beta.rb', "ReloaderBeta = ReloaderOrder::Line.new.label\n")
      write('models/reloader_order.rb', "class ReloaderOrder; def label; 'old'; end; end\n")
      write('app/controllers/line.rb', "ReloaderShop::App.get(:line) { ReloaderBeta }\n")
      start
      answers = bodies('/line')
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal %w[old new], answers + bodies('/line')
    end

    it 'should load a class with a part that opens it again, which only an application that does not reload requires' do
      mount_with_texts('Gem', reload: false)
      write('services/rate.rb', "class ReloaderRate < Struct.new(:amount)\n  require_relative 'rate/word'\nend\n")
      write('services/rate/word.rb', "class ReloaderRate\n  def self.word; 'old'; end\nend\n")
      edit('Gem/app.rb', 'class ReloaderGem', "require_relative '../services/rate'\nclass ReloaderGem")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderRate.word }\n")
      start
      assert_equal %w[old], bodies('/rate')
      edit('services/rate/word.rb', 'old', 'new')
      2.times do
        assert_equal %w[new], bodies('/rate')
        edit('services/rate.rb', 'end', "end\n")
      end
    end

    it 'should find a class again that a controller of an application which does not reload loads with autoload' do
      mount_with_texts('Gem', reload: false)
      write('services/lazy.rb', "class ReloaderLazy < ReloaderOrder; end\n")
      write('Gem/controllers/lazy.rb', "autoload :ReloaderLazy, '#{@dir}/services/lazy'\nReloaderGem.get('/lazy') { ReloaderLazy.new.label }\n")
      start
      assert_equal %w[old], bodies('/Gem/lazy')
      edit_order
      assert_equal %w[new], bodies('/Gem/lazy')
    end

    it 'should load what a file of an application which does not reload requires as a request loads it' do
      mount_with_texts('Gem', reload: false)
      write('services/rate.rb', "class ReloaderRate; OF = 'old'; end\n")
      write('Gem/part.rb', "require_relative '../services/rate'\nclass ReloaderPart; def self.rate; ReloaderRate::OF; end; end\n")
      write('Gem/controllers/rate.rb', "ReloaderGem.get(:rate) { require_relative '../part'; ReloaderPart.rate }\n")
      start
      answers = bodies('/Gem/rate')
      edit_order
      answers += bodies('/Gem/rate')
      edit('services/rate.rb', 'old', 'new')
      assert_equal %w[old old new], answers + bodies('/Gem/rate')
    end

    it 'should load what a model needs that only an application which does not reload requires' do
      mount_with_texts('Gem', reload: false)
      write('services/rate.rb', "class ReloaderRate; OF = 'old'; end\n")
      edit('Gem/app.rb', 'class ReloaderGem', "require_relative '../services/rate'\nclass ReloaderGem")
      write('lib/alpha.rb', "require_relative '../Gem/app'\n")
      write('models/beta.rb', "ReloaderRuns << (defined?(ReloaderRate) ? :beta : :missing)\nReloaderBeta = ReloaderRate::OF\n")
      write('app/controllers/rate.rb', "ReloaderShop::App.get(:rate) { ReloaderBeta }\n")
      start
      answers = bodies('/rate')
      edit('services/rate.rb', 'old', 'new')
      answers += bodies('/rate')
      edit('services/rate.rb', 'new', 'newer')
      assert_equal %w[old new newer], answers + bodies('/rate')
      assert_equal [:beta] * 3, ReloaderRuns
    end

    it 'should run the project again when config/apps.rb holds an application that does not reload' do
      write('config/apps.rb', <<-RUBY + File.read("#{@dir}/config/apps.rb"))
        ReloaderRuns << :apps
        class ReloaderInline < Padrino::Application
          set :reload, false
          get(:inline) { 'inline' }
        end
        Padrino.mount('ReloaderInline', app_file: __FILE__).to('/in')
        require_relative '../services/word'
      RUBY
      write('services/word.rb', "ReloaderRuns << :word\nReloaderWord = Struct.new(:text)\n")
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { ReloaderWord.new(ReloaderOrder.new.label).text }\n")
      start
      answers = bodies('/in/inline', '/word')
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal %w[inline old inline new], answers + bodies('/in/inline', '/word')
      assert_equal %i[apps word apps word], ReloaderRuns
    end

    it 'should load an application first that one which does not reload inherits from' do
      gem = mount_with_texts('Gem', reload: false).first
      edit('Gem/app.rb', 'class ReloaderGem < Padrino::Application', "require_relative '../base/app'\nclass ReloaderGem < ReloaderBase")
      write('base/app.rb', "class ReloaderBase < Padrino::Application\n  set :reload, true\n  WORD = ReloaderOrder.new.label\n  get(:word) { ReloaderBase::WORD }\nend\n")
      write('two/app.rb', "class ReloaderTwo < ReloaderBase\n  set :reload, true\n  get(:order) { ReloaderOrder.new.label }\nend\n")
      mounts = %w[Two Base].map { |name| "Padrino.mount('Reloader#{name}', app_file: '#{@dir}/#{name.downcase}/app.rb').to('/#{name}')\n" }
      write('config/apps.rb', [gem, *mounts].join)
      write('models/reloader_order.rb', "class ReloaderOrder; def label; 'old'; end; end\n")
      start
      answers = bodies('/Two/order', '/Base/word')
      edit('models/reloader_order.rb', 'old', 'new')
      answers += bodies('/Two/order', '/Base/word')
      write('config/apps.rb', [gem, mounts.first].join)
      answers << visit('/Two/order').body
      edit('base/app.rb', 'set :reload, true', "set :reload, true\n  set :edited, true")
      assert_equal %w[old old new new new new], [*answers, visit('/Two/order').body]
    end

    it 'should reload the models and applications that the file of one which does not reload required' do
      mount_with_texts('Gem', 'Two')
      edit('Gem/app.rb', 'set :reload, true', 'set :reload, false')
      write('models/reloader_order.rb', "class ReloaderOrder; def label; 'old'; end; end\n")
      write('models/sub.rb', "require_relative 'reloader_order'\nclass ReloaderSub < ReloaderOrder; end\n")
      write('Two/part.rb', "class ReloaderPart < ReloaderSub; end\n")
      edit('Two/app.rb', 'class ReloaderTwo', "require_relative 'part'\nclass ReloaderTwo")
      write('Two/controllers/words.rb', "ReloaderTwo.get(:words) { [ReloaderSub, ReloaderPart].map { |part| part.new.label }.join }\n")
      edit('Gem/app.rb', 'class ReloaderGem', "require_relative '../models/sub'\nrequire_relative '../Two/app'\nclass ReloaderGem")
      start
      answers = bodies('/Two/words')
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal %w[oldold newnew], [*answers, visit('/Two/words').body]
    end

    it 'should reload the models that an application which does not reload required ahead of the others' do
      mount_with_texts('Gem', reload: false)
      write('models/reloader_order.rb', "class ReloaderOrder; def label; 'old'; end; end\n")
      write('models/sub.rb', "require_relative 'reloader_order'\nclass ReloaderSub < ReloaderOrder; end\n")
      write('app/controllers/sub.rb', "ReloaderShop::App.get(:sub) { ReloaderSub.new.label }\n")
      edit('Gem/app.rb', 'class ReloaderGem', "require_relative '../models/sub'\nclass ReloaderGem")
      write('lib/early.rb', "require_relative '../Gem/app'\n")
      start
      answers = bodies('/sub')
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal %w[old new], [*answers, visit('/sub').body]
    end

    it 'should reload an application that config/apps.rb requires ahead of one which does not reload' do
      mount_with_texts('Gem', reload: false)
      write('services/word.rb', "class ReloaderWord < ReloaderOrder; end\n")
      write('two/app.rb', "require_relative '../services/word'\nclass ReloaderTwo < Padrino::Application\n  set :reload, true\n  get(:word) { ReloaderWord.new.label }\nend\n")
      write('models/reloader_order.rb', "class ReloaderOrder; def label; 'old'; end; end\n")
      ahead = "require_relative '../two/app'\nrequire_relative '../Gem/app'\nPadrino.mount('ReloaderTwo', app_file: '#{@dir}/two/app.rb').to('/two')\n"
      write('config/apps.rb', ahead + File.read("#{@dir}/config/apps.rb"))
      start
      answers = bodies('/two/word')
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal %w[old new], [*answers, visit('/two/word').body]
    end

    it 'should forget the files of an application that does not reload with the others' do
      mount_with_texts('Gem', reload: false)
      part = write('Gem/controllers/part.rb', "ReloaderGem.get(:part) { 'part' }\n")
      start
      edit('models/reloader_order.rb', 'old', 'new')
      visit('/order')
      assert_includes $LOADED_FEATURES, part
      in_project { Padrino.clear! }
      refute_includes $LOADED_FEATURES, part
    end

    it 'should give a class the root of the start while it is defined, and what it inherits afterwards' do
      gem = mount_with_texts('Gem', reload: false).first
      three = write('three/app.rb', <<-RUBY)
        class ReloaderOwn < ReloaderGem; set :root, '/own'; end
        class ReloaderSub < ReloaderOwn; SEEN = root; end
        class ReloaderLoose < ReloaderGem; end
        class ReloaderThree < Padrino::Application
          set :reload, true
          get(:roots) { [ReloaderSub::SEEN, ReloaderLoose.root].join(' ') }
        end
      RUBY
      edit('config/apps.rb', gem, "#{gem.sub("app.rb'", "app.rb', app_root: '#{@dir}/alt'")}Padrino.mount('ReloaderThree', app_file: '#{three}').to('/three')\n")
      start
      answers = [visit('/three/roots').body]
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal ["/own #{@dir}/alt"] * 2, [*answers, visit('/three/roots').body]
    end

    it 'should give a class that inherits from ones that do not reload the root it has at the start' do
      gem = mount_with_texts('Gem', reload: false).first
      write('two/app.rb', "class ReloaderTwo < ReloaderGem\nend\n")
      write('three/app.rb', "class ReloaderThree < ReloaderTwo\n  set :reload, true\nend\n")
      write('three/controllers/part.rb', "class ReloaderPart < ReloaderGem; end\nReloaderThree.get(:roots) { [ReloaderThree, ReloaderPart].map(&:root).join(' ') }\n")
      mounts = %w[Two Three].map { |name| "Padrino.mount('Reloader#{name}', app_file: '#{@dir}/#{name.downcase}/app.rb').to('/#{name}')\n" }
      edit('config/apps.rb', gem, [gem, *mounts].join)
      start
      answers = [visit('/Three/roots').body]
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal ["#{@dir}/three #{@dir}/Gem"] * 2, [*answers, visit('/Three/roots').body]
    end

    it 'should leave an application that does not reload as it is when it changes along with a model that fails' do
      mount_with_texts('Gem', reload: false)
      write('Gem/controllers/list.rb', "ReloaderGem.get(:list) { 'list' }\n")
      start
      answers = bodies('/Gem/list')
      edit('Gem/app.rb', 'set :reload, false', "set :reload, false\n  set :other, 1")
      source = File.read("#{@dir}/models/reloader_order.rb")
      write('models/reloader_order.rb', "#{source}end\n")
      capture_io { assert_raises(SyntaxError) { visit('/order') } }
      write('models/reloader_order.rb', source)
      assert_equal %w[list list], answers + bodies('/Gem/list')
    end

    it 'should read a changed file of texts again that no application has, also when none reloads' do
      file = write('texts/own.yml', word('one'))
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { I18n.t(:reloader_word) }\n")
      edit('app/app.rb', 'set :reload, true', 'set :reload, false')
      I18n.load_path << file
      start
      Padrino::Reloader.special_files << file
      answers = [visit('/word').body]
      reload
      edit('texts/own.yml', 'one', 'two')
      reload
      assert_equal %w[one two], [*answers, visit('/word').body]
    end

    it 'should take special files as paths of any kind, and load nothing twice for them' do
      special_files = Padrino::Reloader.special_files
      Dir.chdir(@dir) do
        write('texts/a.yml', '')
        Padrino::Reloader.special_files = ['texts/a.yml', Pathname.new(write('texts/b.yml', ''))]
        write('lib/zeta.rb', "ReloaderRuns << 1\n")
        start
        3.times { visit('/order') }
        assert_equal [1], ReloaderRuns
        edit('texts/b.yml', '', 'edited')
        visit('/order')
        assert_equal [1, 1], ReloaderRuns
      end
    ensure
      Padrino::Reloader.special_files = special_files
    end

    it 'should load an application again that a file of config requires, which lib does' do
      file = write('api/app.rb', "class ReloaderApi < Padrino::Application\n  set :reload, true\n  get('/') { 'one' }\nend\n")
      write('config/reloader_init.rb', "require '#{file}'\n")
      write('lib/reloader_a.rb', "require '#{@dir}/config/reloader_init'\n")
      write('config/apps.rb', "Padrino.mount('ReloaderApi').to('/api')\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      answers = bodies('/api/')
      edit('models/reloader_order.rb', 'old', 'new')
      answers += bodies('/api/')
      edit('api/app.rb', 'one', 'two')
      assert_equal %w[one one two], answers + bodies('/api/')
    end

    it 'should load the applications that boot.rb loaded in that order, whatever that of the mounts' do
      base = write('engines/base.rb', "class ReloaderZbase < Padrino::Application\n  set :reload, true\n  get('/') { self.class.name }\nend\n")
      child = write('engines/child.rb', "class ReloaderChild < ReloaderZbase\n  set :reload, true\n  get('/one') { 'one' }\nend\n")
      in_project { [base, child].each { |file| require file } }
      Padrino.before_load { Padrino.mount('ReloaderChild').to('/child') && Padrino.mount('ReloaderZbase').to('/base') }
      edit('config/apps.rb', "to('/')", "to('/shop')")
      start
      answers = bodies('/child/one', '/base/')
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal %w[one ReloaderZbase] * 2, answers + bodies('/child/one', '/base/')
    end

    it 'should put the texts of a file that lib or a controller starts to add where a start does' do
      word = ->(name) { "en:\n  reloader_word: #{name}\n  reloader_#{name}: #{name}\n" }
      files = %w[init lib ours].to_h { |name| [name, write("texts/#{name}.yml", word.call(name))] }
      write('app/locale/en.yml', word.call('app'))
      I18n.load_path << files['init']
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { I18n.t(:reloader_word) + I18n.t(:reloader_ours, default: '') }\n")
      start
      answers = [visit('/word').body]
      write('lib/reloader_a.rb', "I18n.load_path += ['#{files['lib']}', '#{files['init']}', '#{files['lib']}']\n")
      answers << visit('/word').body
      edit('app/controllers/word.rb', 'ReloaderShop', "I18n.load_path << '#{files['ours']}'\nReloaderShop")
      assert_equal %w[app app appours], [*answers, visit('/word').body]
      assert_equal([*files.values, "#{@dir}/app/locale/en.yml"], I18n.load_path.flatten.last(4))
    end

    it 'should load an application again that boot.rb loaded for a hook that mounts it by name' do
      Padrino.configure_apps { set :word, 'boot' }
      %i[before_load after_load].each_with_index do |hook, number|
        name = "ReloaderSub#{number}"
        file = write("sub#{number}/app.rb", "class #{name} < Padrino::Application\n  set :reload, true\n  get('/') { \"one \#{settings.word}\" }\nend\n")
        in_project { require file }
        Padrino.public_send(hook) { Padrino.mount(name).to("/sub#{number}") }
      end
      edit('config/apps.rb', "to('/')", "to('/shop')")
      start
      assert_equal ['one boot', 'one boot'], bodies('/sub0/', '/sub1/')
      edit('models/reloader_order.rb', 'old', 'new')
      assert_equal ['one boot', 'one boot'], bodies('/sub0/', '/sub1/')
      edit('sub1/app.rb', 'one', 'two')
      assert_equal ['one boot', 'two boot'], bodies('/sub0/', '/sub1/')
    end

    it 'should add no more than at the start what a file adds that another one requires in a folder that is a symlink' do
      common = "#{@dir}-common"
      write_marks
      write("../#{File.basename(common)}/reloader_a.rb", "require_relative 'reloader_b'\n")
      write("../#{File.basename(common)}/reloader_b.rb", "Padrino.use(ReloaderMarks, 'b')\n")
      @paths.unshift("#{@dir}/linked/**/*.rb")
      File.symlink(common, "#{@dir}/linked")
      start
      before = visit('/marks').body # Ruby 2.7 loads a file by each of its names
      assert_includes before, 'b'
      2.times do |number|
        edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label")
        assert_equal before, visit('/marks').body
      end
    ensure
      FileUtils.rm_rf(common)
    end

    it 'should replace a class that a file requires beside it in a project whose root is a symlink' do
      real = @dir
      excluded = "#{File.realpath(real)}/plugins" # as __dir__ gives it
      @dir = "#{Dir.mktmpdir}/current"
      File.symlink(real, @dir)
      write('plugins/reloader_plugin.rb', "module ReloaderPlugin; end\n")
      edit('app/app.rb', "true\n", "true\n    require_relative '../reports/reloader_report'\n    get(:same) { (ReloaderReport::MODEL == ReloaderOrder).to_s }\n" \
        "    get(:plugin) { $reloader_plugin ||= require_relative('../plugins/reloader_plugin'); ReloaderPlugin.name }\n")
      @apps.each { |app| app.instance_variable_set(:@app_file, "#{@dir}/app/app.rb") }
      write('reports/reloader_report.rb', "module ReloaderReport; MODEL = ReloaderOrder; end\n")
      write('config/reloader_extra.rb', "ReloaderRuns << :extra\n")
      write('config/apps.rb', "require_relative 'reloader_extra'\nPadrino.mount('ReloaderShop::App', app_file: '#{@dir}/app/app.rb').to('/')\n")
      @paths.replace(%w[lib models].map { |folder| "#{@dir}/#{folder}/**/*.rb" } + ["#{@dir}/config/apps.rb"])
      Padrino::Reloader.exclude << "#{@dir}/config" << excluded
      start
      assert_equal %w[true old ReloaderPlugin], bodies('/same', '/order', '/plugin')
      edit_order
      assert_equal %w[true new ReloaderPlugin], bodies('/same', '/order', '/plugin')
      assert_equal [:extra], ReloaderRuns, 'a file of config stays'
    ensure
      $reloader_plugin = nil
      Padrino::Reloader.exclude.subtract(["#{@dir}/config", excluded])
      FileUtils.rm_rf(File.dirname(@dir)) if real
      in_project { Padrino.clear! }
      $LOADED_FEATURES.delete_if { |file| file.start_with?(@dir) }
      @dir = real
    end

    it 'should replace a class that another file requires in a folder that is a symlink' do
      common = "#{@dir}-common"
      write("../#{File.basename(common)}/reloader_a.rb", "require_relative 'reloader_b'\n")
      write("../#{File.basename(common)}/reloader_b.rb", "class ReloaderB < ReloaderOrder; end\n")
      write('app/controllers/b.rb', "ReloaderShop::App.get(:b) { ReloaderB.new.label }\n")
      @paths.push("#{@dir}/linked/**/*.rb")
      File.symlink(common, "#{@dir}/linked")
      start
      assert_equal %w[old], bodies('/b')
      edit_order
      assert_equal %w[new], bodies('/b')
      write("../#{File.basename(common)}/reloader_b.rb", "class ReloaderB < ReloaderOrder; def label; 'own'; end; end\n")
      assert_equal %w[own], bodies('/b')
    ensure
      FileUtils.rm_rf(common)
    end

    it 'should boot in production with a file that defines a private class and waits for another file' do
      Padrino::Reloader.enabled = false
      write('app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n  end\nend\n")
      write('app/controllers/a.rb', "module ReloaderShop\n  class Row < Struct.new(:id); end\n  private_constant :Row\n  LATER\n  App.get(:row) { Row.new('row').id }\nend\n")
      write('app/controllers/b.rb', "ReloaderShop::LATER = 1\n")
      start
      assert_equal %w[row old], bodies('/row', '/order')
    ensure
      Padrino::Reloader.enabled = true
    end

    it 'should keep ahead of an application what a file of config requires for one that waits for another one' do
      write('lib/reloader_a.rb', "require '#{write('config/reloader_extra.rb', "require '#{@dir}/parts/names'\n")}'\nReloaderB\n")
      write('lib/reloader_b.rb', "class ReloaderB; end\n")
      write('parts/names.rb', "Padrino.configure_apps { set :names, 'part' }\n")
      write('app/controllers/names.rb', "ReloaderShop::App.get(:names) { settings.names }\n")
      start
      assert_equal 'part', visit('/names').body
      2.times do |number|
        edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label")
        assert_equal ['part', 1], [visit('/names').body, in_project { Padrino.global_configurations.size }]
      end
    end

    it 'should load first what an initializer loads through a file that stays' do
      initializer("require '#{write('parts/extra.rb', "require '#{@dir}/lib/reloader_b'\n")}'\n")
      write('lib/reloader_a.rb', "ReloaderB\nPadrino.configure_apps { set :names, ReloaderB::NAMES }\n")
      write('lib/reloader_b.rb', "class ReloaderB; NAMES = 'b'; end\nPadrino.after_load { ReloaderRuns << :hook }\nReloaderRuns << :b\n")
      write('app/controllers/names.rb', "ReloaderRuns << :app\nReloaderShop::App.get(:names) { settings.names }\n")
      start
      2.times do |number|
        ReloaderRuns.clear
        edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label")
        assert_equal ['b', %i[b hook app]], [visit('/names').body, ReloaderRuns]
      end
    end

    [true, false].each do |reloads|
      it "should give an application the settings of a file that waits for another one, #{reloads ? 'and again after an edit' : 'in production'}" do
        Padrino::Reloader.enabled = reloads
        add = "Padrino.configure_apps { set :names, (respond_to?(:names) ? names : []) + [:%s] }\n"
        write('app/app.rb', "module ReloaderShop\n  class App < Padrino::Application\n  end\nend\n")
        write('app/controllers/names.rb', "ReloaderShop::App.get(:names) { settings.names.join(' ') }\n")
        write('lib/reloader_a.rb', "#{add % 'a'}ReloaderB\n")
        write('lib/later/reloader_b.rb', "#{add % 'b'}class ReloaderB; end\n")
        start
        (reloads ? 3 : 1).times do |number|
          edit('models/reloader_order.rb', 'def label', "def try#{number}; end\n  def label") if number.positive?
          assert_equal ['a b', 3], [visit('/names').body, in_project { Padrino.global_configurations.size }]
        end
      ensure
        Padrino::Reloader.enabled = true
      end
    end

    it 'should put a new line of a file that an initializer requires ahead of what follows in the initializer' do
      write_marks
      file = write('lib/reloader_a.rb', "Padrino.use(ReloaderMarks, 'a')\n")
      initializer("require '#{file}'\nPadrino.use(ReloaderMarks, 'c')\n")
      start
      edit('lib/reloader_a.rb', "'a')", "'a')\nPadrino.use(ReloaderMarks, 'b')")
      assert_equal 'a b c 0', visit('/marks').body
    end

    it 'should keep the order of what files add that require each other for an initializer' do
      write_marks
      inner = write('lib/reloader_b.rb', "Padrino.use(ReloaderMarks, 'b')\n")
      outer = write('lib/reloader_a.rb', "Padrino.use(ReloaderMarks, 'a')\nrequire '#{inner}'\nPadrino.use(ReloaderMarks, 'c')\n")
      initializer("require '#{outer}'\nPadrino.use(ReloaderMarks, 'd')\n")
      start
      %w[old new].each_cons(2) { |from, to| edit_order("'#{from}'", "'#{to}'") }
      assert_equal 'a b c d 0', visit('/marks').body
    end

    it 'should keep an entry that a file of config inserts behind others that go' do
      write_marks
      extra = write('config/reloader_extra.rb', "Padrino.middleware.insert(2, [ReloaderMarks, ['c'], nil])\n")
      write('lib/reloader_a.rb', "Padrino.use(ReloaderMarks, 'a')\nPadrino.use(ReloaderMarks, 'b')\n")
      write('lib/later/reloader_b.rb', "require '#{extra}'\n")
      start
      File.delete("#{@dir}/lib/reloader_a.rb")
      assert_equal 'c 0', visit('/marks').body
    end

    it 'should not keep the code of earlier loads, nor notes of them' do
      write_marks
      write('models/reloader_kept.rb', "class ReloaderKept; end\n")
      hook = write('config/reloader_hook.rb', "Padrino.after_load { Padrino.use(ReloaderMarks, 'late') }\n")
      write('app/controllers/home.rb', "require '#{hook}'\nReloaderShop::App.get(:home) { 'home' }\n")
      start
      visit('/home')
      reloads = lambda do |count|
        count.times { |number| [edit('models/reloader_kept.rb', '; end', "; end # #{number}"), visit('/home')] }
        in_project { Padrino::Reloader.journal.steps.size }
      end
      assert_equal(*[2, 8].map(&reloads))
      next if RUBY_ENGINE == 'jruby' # its garbage collection leaves some classes for later
      GC.start
      assert_operator ObjectSpace.each_object(Class).count { |kept| kept.name == 'ReloaderKept' }, :<, 5
    end

    it 'should go on at once with a reload that was interrupted' do
      Object.const_set(:ReloaderStop, Class.new(Exception)) # rubocop:disable Lint/InheritException
      start
      visit('/order')
      write('lib/reloader_word.rb', "raise ReloaderStop if (ReloaderRuns << 1).size == 1\n")
      edit_order
      assert_raises(ReloaderStop) { visit('/order') }
      @minutes -= 1 # the same time
      assert_equal 'new', visit('/order').body
    end

    # Timeout throws before Ruby 3.3.
    { 'a throw' => ['throw :reloader_stop', ->(request) { catch(:reloader_stop) { request.call } }],
      'the end of its thread' => ['Thread.current.kill', ->(request) { Thread.new(&request).join }] }.each do |name, (stop, run)|
      it "should finish a reload that #{name} ended" do
        write('models/reloader_macro.rb', "class ReloaderStatus\n  extend ReloaderMacro\n  macro :status\n  #{stop} if (ReloaderRuns << 1).size == 2\nend\n")
        start
        edit_order
        run.call(-> { visit('/order') })
        assert_equal [1, 1], ReloaderRuns
        assert_equal %w[new], bodies('/order')
        edit_order('new', 'newer')
        assert_equal %w[newer], bodies('/order')
        assert_equal 4, ReloaderRuns.size
        refute changed?
      end
    end

    it 'should have the next request finish a reload of a thread that ended, however soon it comes' do
      write('models/reloader_macro.rb', "class ReloaderStatus\n  extend ReloaderMacro\n  macro :status\n  Thread.current.kill if (ReloaderRuns << 1).size == 2\nend\n")
      start
      assert_equal %w[old], bodies('/order')
      edit_order
      Thread.new { in_project { Padrino.reload! } }.join
      @minutes -= 1 # the same time
      assert_equal %w[new], bodies('/order')
    end

    it 'should not load the code again for an error in a template' do
      page = write('app/views/order.erb', "<%= raise 'the page' %>")
      write('lib/reloader_word.rb', "ReloaderRuns << 1\n")
      edit('app/app.rb', "true\n", "true\n    get(:page) { ERB.new(File.read('#{page}')).tap { |erb| erb.filename = '#{page}' }.result }\n")
      start
      3.times { assert_equal('the page', assert_raises(RuntimeError) { visit('/page') }.message) }
      assert_equal [1], ReloaderRuns
    end

    it 'should have the settings and helpers of the class as edited in what new gives' do
      start
      front = ReloaderShop::App.new
      edit('app/app.rb', "true\n", "true\n    set :title, 'Shop'\n    helpers { def word; 'word'; end }\n")
      assert_equal 'old', visit('/order', front).body
      assert_equal 'Shop', front.settings.title
      assert_equal 'word', front.helpers.word
    end

    it 'should run every file anew after a reload that was interrupted while it unloaded them' do
      Object.const_set(:ReloaderStop, Class.new(Exception)) # rubocop:disable Lint/InheritException
      write('models/reloader_macro.rb', "class ReloaderStatus\n  extend ReloaderMacro\n  macro :status\nend\n")
      start
      edit_order
      Padrino::Reloader.stub(:modules_in_use, ->(*) { raise ReloaderStop }) { assert_raises(ReloaderStop) { visit('/order') } }
      assert_equal %w[new], bodies('/order')
      refute changed?
    end

    it 'should run every file anew after a reload that was interrupted before it could tidy up' do
      start
      edit_order
      Padrino::Reloader.instance_variable_set(:@loading, true)
      Padrino::Reloader.send(:loading_files) << "#{@dir}/models/reloader_order.rb"
      assert_equal %w[new], bodies('/order')
    end

    it 'should replace a class that a file defines in a string' do
      write('lib/reloader_errors.rb', "class ReloaderFault < StandardError; end\n%w[Gone Shut].each { |name| eval \"class Reloader\#{name} < ReloaderFault; end\" }\n")
      start
      [%w[old new], %w[new old]].each do |from, to|
        edit_order(from, to)
        assert_equal [to], bodies('/order')
        assert_same ReloaderFault, ReloaderGone.superclass
        assert_same ReloaderFault, ReloaderShut.superclass
      end
    end

    it 'should start with a locale file that is missing' do
      edit('app/app.rb', 'class App < Padrino::Application', "class App < Padrino::Application\n  set :locale_path, [['none.yml']]")
      start
      assert_equal %w[old], bodies('/order')
    end

    it 'should drop what was removed from a class that a file defines in a string' do
      skip 'Ruby says which file evaluated the string from 3.3 on' if RUBY_VERSION < '3.3'
      write('lib/reloader_errors.rb', "eval 'class ReloaderGone < StandardError; def old; end; end'\n")
      start
      assert_operator ReloaderGone, :method_defined?, :old
      edit('lib/reloader_errors.rb', 'def old; end; ', '')
      visit('/order')
      refute_operator ReloaderGone, :method_defined?, :old
    end

    it 'should take Pathnames in exclude and locale_path' do
      Padrino::Reloader.exclude << (support = Pathname.new(@dir).join('support'))
      write('app/locale/en.yml', "en:\n  reloader_word: old\n")
      write('app/controllers/words.rb', "ReloaderShop::App.get(:words) { I18n.t(:reloader_word, default: 'none') }\n")
      edit('app/app.rb', 'class App < Padrino::Application', "class App < Padrino::Application\n  set :locale_path, Pathname.new(__dir__).glob('locale/*.yml')")
      start
      assert_equal %w[old], bodies('/words')
      edit('app/locale/en.yml', 'old', 'new')
      assert_equal %w[new], bodies('/words')
    ensure
      Padrino::Reloader.exclude.delete(support)
    end

    it 'should read a locale file again that was away while an edit failed' do
      write('app/locale/en.yml', "en:\n  reloader_word: old\n")
      write('app/controllers/words.rb', "ReloaderShop::App.get(:words) { I18n.t(:reloader_word, default: 'none') }\n")
      start
      assert_equal %w[old], bodies('/words')
      File.delete("#{@dir}/app/locale/en.yml")
      edit_order
      assert_equal %w[none], bodies('/words')
      edit_order('def label', 'raise IOError; def label')
      capture_io { assert_raises(IOError) { visit('/words') } }
      write('app/locale/en.yml', "en:\n  reloader_word: back\n")
      edit_order('raise IOError; ', '')
      assert_equal %w[back new], bodies('/words', '/order')
    end

    it 'should add once what a file of a folder that an initializer loads adds, after any edit' do
      initializer("Padrino.require_dependencies('#{@dir}/config/extra/*.rb')\n")
      write('config/extra/a.rb', "Padrino.configure_apps { ReloaderRuns << 1 }\nPadrino.after_load { ReloaderRuns << 2 }\n")
      start
      assert_equal [1, 2], ReloaderRuns
      2.times do
        ReloaderRuns.clear
        edit('models/reloader_order.rb', "'old'", "'old' ")
        assert_equal %w[old], bodies('/order')
        assert_equal [1, 2], ReloaderRuns
      end
    end

    it 'should keep what a file adds to the class of the one that requires it, which has to wait' do
      write('models/reloader_order.rb', "class ReloaderOrder\n  require_relative 'reloader_order/totals'\n  include ReloaderPriced\n  def label; total; end\nend\n")
      write('models/reloader_order/totals.rb', "class ReloaderOrder\n  def total; 'old'; end\nend\n")
      write('models/reloader_order/priced.rb', "module ReloaderPriced; end\n")
      start
      assert_equal %w[old], bodies('/order')
      edit('models/reloader_order/totals.rb', 'old', 'new')
      assert_equal %w[new], bodies('/order')
    end

    it 'should keep what a file adds that one requires which has to wait' do
      write('lib/reloader_a.rb', "require_relative 'reloader_b'\nReloaderWord\n")
      write('lib/reloader_b.rb', "Padrino.configure_apps { ReloaderRuns << 1 }\nPadrino.after_load { ReloaderRuns << 2 }\n")
      write('lib/reloader_word.rb', "ReloaderWord = 1\n")
      start
      runs = ReloaderRuns.dup
      assert_equal [1, 2], runs.uniq
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal runs * 2, ReloaderRuns
    end

    it 'should reload with MyApp.reload! once the requests in progress are done, and show its error' do
      write('app/controllers/slow.rb', "ReloaderShop::App.get(:slow) { ReloaderRuns << :in; sleep 0.2; ReloaderOrder.new.label }\n")
      start
      in_project do
        slow = Thread.new { Rack::MockRequest.new(@front).get('/slow').body }
        Thread.pass until ReloaderRuns.any? || !slow.alive?
        order = ReloaderOrder
        ReloaderShop::App.reload!
        assert_equal 'old', slow.value
        refute_same order, ReloaderOrder
      end
      failing = true
      Padrino.after_load { raise IOError, 'the hook' if failing }
      2.times { assert_raises(IOError) { in_project { ReloaderShop::App.reload! } } }
      assert_raises(IOError) { visit('/order') }
      failing = false
      assert_equal %w[old], bodies('/order')
    end

    it 'should show the error of an edit when middleware of Padrino.use needs a class that is gone' do
      swap(Padrino, :env, :development) do
        show_exceptions
        write('lib/reloader_gate.rb', "ReloaderGate = Struct.new(:app) do\n  def call(env) env['order'] = ReloaderOrder.new; app.call(env); end\nend\n")
        write('config/apps.rb', "#{File.read("#{@dir}/config/apps.rb")}Padrino.use ReloaderGate\n")
        start
        write('lib/reloader_word.rb', "raise IOError, 'the edit'\n")
        assert_includes heading(visit('/order')), 'the edit'
        # Nor when it needs one once the application answered.
        write('lib/reloader_word.rb', '')
        edit('lib/reloader_gate.rb', "env['order'] = ReloaderOrder.new; app.call(env)", 'answer = app.call(env); ReloaderOrder; answer')
        assert_equal %w[old], bodies('/order')
        write('lib/reloader_word.rb', "raise IOError, 'another edit'\n")
        assert_includes heading(visit('/order')), 'another edit'
        write('lib/reloader_word.rb', '')
        assert_equal %w[old], bodies('/order')
      end
    end

    # An application of a gem doesn't show the error itself.
    it 'should not answer from behind middleware of Padrino.use that needs a class which is gone' do
      show_exceptions
      write('api/api.rb', "class ReloaderApi < Padrino::Application\n  set :reload, false\n  post('/') { ReloaderRuns << 'purged'; 'api' }\nend\n")
      write('models/reloader_account.rb', "class ReloaderAccount; end\n")
      write('lib/reloader_gate.rb', "ReloaderGate = Struct.new(:app) do\n  def call(env)\n    ReloaderAccount if env['QUERY_STRING'] == ''\n" \
                                    "    app.call(env.merge('gate' => 1)).tap { ReloaderAccount }\n  end\nend\n")
      write('config/apps.rb', "Padrino.use ReloaderGate\nPadrino.mount('ReloaderApi', app_file: '#{@dir}/api/api.rb').to('/api')\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      swap(Padrino, :env, :development) do
        post = ->(path) { a_minute_later { Rack::MockRequest.new(@front).post(path) } }
        assert_equal 200, post.call('/api/').status
        assert_equal ['purged'], ReloaderRuns
        write('models/reloader_account.rb', "class ReloaderAccount; raise IOError, 'the edit'; end\n")
        answer = post.call('/api/')
        assert_equal 500, answer.status
        assert_includes heading(answer), 'the edit'
        assert_equal ['purged'], ReloaderRuns
        assert_equal 500, post.call('/api/?once').status
        assert_equal %w[purged purged], ReloaderRuns, 'once for a request'
      end
    end

    it 'should not go around middleware of Padrino.use that refuses a request while the code is broken' do
      write('api/api.rb', "class ReloaderApi < Padrino::Application\n  set :reload, false\n  get('/') { 'api' }\nend\n")
      write('lib/reloader_gate.rb', "ReloaderGate = Struct.new(:app) do\n  def call(env) env['QUERY_STRING'] == 'in' ? app.call(env) : raise(IOError, 'refused'); end\nend\n")
      write('config/apps.rb', "Padrino.use ReloaderGate\nPadrino.mount('ReloaderApi', app_file: '#{@dir}/api/api.rb').to('/api')\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      2.times do
        assert_equal 'api', visit('/api/?in').body
        assert_equal('refused', assert_raises(IOError) { visit('/api/') }.message)
        write('lib/reloader_word.rb', "raise ArgumentError\n")
        capture_io { assert_raises(ArgumentError) { visit('/order?in') } }
      end
    end

    { 'endless recursion' => ['def self.again; again; end; again', SystemStackError], "a call of 'abort'" => ["$stderr = StringIO.new; abort 'no KEY'", SystemExit],
      'a SecurityError' => ["raise SecurityError, 'no'", SecurityError] }.each do |name, (code, error)|
      it "should show #{name} in an edited file" do
        show_exceptions
        write('lib/reloader_word.rb', "class ReloaderWord; end\n")
        start
        stderr = $stderr
        write('lib/reloader_word.rb', "class ReloaderWord; #{code}; end\n")
        # In a thread, as JRuby 9 miscounts the calls of the one that recursed, and can fail as it exits. JRuby 10 has another name for it.
        2.times { assert_match(/#{error}|StackOverflowError/, heading(Thread.new { visit('/order') }.value)) }
        $stderr = stderr
        write('lib/reloader_word.rb', "class ReloaderWord; end\n")
        assert_equal %w[old], bodies('/order')
      ensure
        $stderr = stderr if stderr
      end
    end

    it 'should show the error of middleware that an edit has raise as it is built' do
      show_exceptions
      write('lib/reloader_gate.rb', "ReloaderGate = Struct.new(:app) do\n  def call(env) app.call(env); end\nend\n")
      write('lib/reloader_door.rb', "ReloaderDoor = Struct.new(:app) do\n  def call(env) app.call(env); end\nend\n")
      write('config/apps.rb', "Padrino.use ReloaderGate\n#{File.read("#{@dir}/config/apps.rb")}")
      edit('app/app.rb', "true\n", "true\n    use ReloaderDoor\n")
      start
      %w[door gate].each do |name|
        assert_equal %w[old], bodies('/order')
        edit("lib/reloader_#{name}.rb", 'def call', "def initialize(app) raise IOError, 'the #{name}'; end\n  def call")
        2.times { assert_includes heading(visit('/order')), "the #{name}" }
        edit("lib/reloader_#{name}.rb", "raise IOError, 'the #{name}'", 'super')
      end
      assert_equal %w[old], bodies('/order')
      edit('lib/reloader_gate.rb', 'super', "super; raise IOError, 'not yet' if ReloaderRuns.empty?")
      assert_includes heading(visit('/order')), 'not yet'
      ReloaderRuns << 1
      assert_equal %w[old], bodies('/order'), 'without another edit'
    end

    it 'should answer when the folder of an application that is no longer mounted comes back' do
      write('side/app.rb', "class ReloaderSide < Padrino::Application\n  set :reload, true\nend\n")
      write('side/controllers/side.rb', "ReloaderSide.get('/') { 'side' }\n")
      apps = File.read("#{@dir}/config/apps.rb")
      write('config/apps.rb', "#{apps}Padrino.mount('ReloaderSide', app_file: '#{@dir}/side/app.rb').to('/side')\n")
      start
      assert_equal %w[old], bodies('/order')
      FileUtils.mv("#{@dir}/side", "#{@dir}/away")
      write('config/apps.rb', apps)
      assert_equal %w[old], bodies('/order')
      FileUtils.mv("#{@dir}/away", "#{@dir}/side")
      assert_equal %w[old], bodies('/order')
      edit_order
      assert_equal %w[new], bodies('/order')
      write('config/apps.rb', "Padrino.mount('ReloaderSide', app_file: '#{@dir}/side/app.rb').to('/side')\n#{apps}")
      assert_equal %w[side new], bodies('/side/', '/order')
    end

    it 'should give middleware of Padrino.use the error of an edit, and only once' do
      page = Class.new do
        define_method(:initialize) { |app| @app = app }
        define_method(:call) do |env|
          @app.call(env)
        rescue IOError, ZeroDivisionError => e
          ReloaderRuns << e.message
          raise if env['PATH_INFO'] == '/again'
          [500, {}, ["page: #{e.message}"]]
        end
      end
      Padrino.use page
      write('config/apps.rb', "Padrino.configure_apps { set :show_exceptions, false; set :raise_errors, true }\n#{File.read("#{@dir}/config/apps.rb")}")
      start
      write('lib/reloader_word.rb', "raise IOError, 'the edit'\n")
      assert_equal ['page: the edit'], bodies('/order')
      assert_raises(IOError) { visit('/again') }
      assert_equal ['the edit'] * 2, ReloaderRuns
    end

    it 'should look for new columns in a database that does not answer once, not for each model' do
      skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'
      require 'sequel'
      Object.const_set(:ReloaderDB, Sequel.sqlite)
      ReloaderDB.create_table(:notes) { primary_key :id }
      3.times { |number| write("models/reloader_note#{number}.rb", "class ReloaderNote#{number} < Sequel::Model(ReloaderDB[:notes])\nend\n") }
      start
      ReloaderDB.define_singleton_method(:synchronize) do |*|
        ReloaderRuns << 1
        raise Sequel::PoolTimeout
      end
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_equal [1], ReloaderRuns
    end

    it 'should run an edited dataset method of a plugin that all models of Sequel have' do
      skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'
      write('lib/ranked.rb', "module Ranked\n  module InstanceMethods; def rank; 'old'; end; end\n" \
                             "  module DatasetMethods; def ranked; order(:id); end; end\nend\nSequel::Model.plugin Ranked\n")
      write('models/account.rb', "class Account < Sequel::Model(:accounts); end\n")
      File.delete("#{@dir}/config/apps.rb")
      assert_equal %w[1old 2new], run_apart(<<~'RUBY').last(2)
        require 'sequel'
        require 'padrino-core'
        Padrino::Logger::Config[:development][:stream] = :null
        DB = Sequel.sqlite
        DB.create_table(:accounts) { primary_key :id }
        2.times { DB[:accounts].insert }
        Padrino.load!
        show = -> { Account.dataset.ranked.first.then { |account| puts "#{account.id}#{account.rank}" } }
        show.call
        File.write('lib/ranked.rb', File.read('lib/ranked.rb').sub('order(:id)', 'reverse(:id)').sub('old', 'new'))
        File.utime(Time.now + 9, Time.now + 9, 'lib/ranked.rb')
        Padrino.reload!
        show.call
      RUBY
    end

    it 'should not add to the dataset of a Sequel model at each edit' do
      skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'
      require 'sequel'
      Object.const_set(:ReloaderDB, Sequel.sqlite)
      ReloaderDB.create_table(:notes) { primary_key :id }
      write('models/reloader_note.rb', "class ReloaderNote < Sequel::Model(ReloaderDB[:notes])\nend\n")
      start
      depths = Array.new(3) do |number|
        write('lib/reloader_word.rb', "# #{number}\n")
        visit('/order')
        ReloaderNote.superclass.dataset.class.ancestors.size
      end
      assert_equal 1, depths.uniq.size
    end

    it 'should notice a file that an older one replaces' do
      start
      edit_order
      assert_equal %w[new], bodies('/order')
      edit('models/reloader_order.rb', 'new', 'old')
      File.utime(@clock - 3600, @clock - 3600, "#{@dir}/models/reloader_order.rb")
      assert_equal %w[old], bodies('/order')
    end

    it 'should warn about the sessions of an application once' do
      edit('app/app.rb', 'set :reload, true', "set :reload, true\n    enable :sessions\n    set :session_secret, 'a' * 64")
      _, warnings = capture_io do
        start
        3.times do
          write('lib/reloader_word.rb', '')
          visit('/order')
        end
      end
      assert_equal 1, warnings.scan('CSRF protection will be on').size
    end

    it 'should not read the texts again when none changed' do
      write('app/locale/en.yml', "en:\n  reloader_word: old\n")
      write('app/controllers/word.rb', "ReloaderShop::App.get(:word) { I18n.t(:reloader_word) }\n")
      Padrino.after_load { ReloaderRuns << 1 }
      start
      assert_equal %w[old], bodies('/word')
      refute changed?
      assert_equal [1], ReloaderRuns
    end

    { 'active_record' => ['ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: "test.db")',
                          "class ReloaderNote < ActiveRecord::Base\n  self.table_name = 'notes'\nend\n"],
      'sequel' => ['DB = Sequel.sqlite("test.db")', "class ReloaderNote < Sequel::Model(DB[:notes])\nend\n"] }.each do |orm, (connect, model)|
      it "should find a column of #{orm} that a migration added while the server runs" do
        skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'
        write('models/reloader_note.rb', model)
        write('lib/reloader_word.rb', '')
        script = <<-RUBY
          require 'sqlite3'
          require '#{orm}'
          require 'padrino-core'
          Padrino.logger = Logger.new(nil)
          database = SQLite3::Database.new('test.db')
          database.execute('CREATE TABLE notes (id INTEGER PRIMARY KEY, name VARCHAR)')
          database.execute("INSERT INTO notes (name) VALUES ('a')")
          #{connect}
          text = -> { p [ReloaderNote.first, ReloaderNote.new].map { |note| note.respond_to?(:text) } }
          reload = lambda do |code|
            File.write('lib/reloader_word.rb', code)
            Padrino.reload!
          rescue IOError
            puts 'failed'
          end
          Padrino.load!
          text.call
          reload.call('raise IOError')
          database.execute('ALTER TABLE notes ADD COLUMN text VARCHAR')
          reload.call('# repaired')
          text.call
        RUBY
        assert_equal ['[false, false]', 'failed', '[true, true]'], run_apart(script).last(3) # the Gemfile can print, too
      end
    end

    it 'should wait only once for the connections of a busy pool' do
      skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'
      3.times { |i| write("models/reloader_note#{i}.rb", "class ReloaderNote#{i} < ActiveRecord::Base\nend\n") }
      out = run_apart(<<-RUBY)
        require 'active_record'
        require 'padrino-core'
        Padrino.logger = Logger.new(nil)
        ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: 'test.db')
        ActiveRecord::Base.define_singleton_method(:reset_column_information) do # as 7.1 does when others hold all
          puts 'waits'
          raise ActiveRecord::ConnectionTimeoutError
        end
        Padrino.load!
        File.write('models/reloader_note1.rb', '# edited', mode: 'a')
        Padrino.reload!
      RUBY
      assert_equal 1, out.count('waits')
    end

    it 'should give back the connections that a reload takes, but not the one that the thread had' do
      skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'
      write('models/reloader_note.rb', "class ReloaderNote < ActiveRecord::Base\n  connection.table_exists?('notes')\nend\n")
      out = run_apart(<<-RUBY)
        require 'active_record'
        require 'padrino-core'
        Padrino.logger = Logger.new(nil)
        ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: 'test.db')
        Padrino.load!
        reload = lambda do |code|
          File.write('models/reloader_note.rb', code, mode: 'a')
          Padrino.reload! rescue puts 'failed'
          puts ActiveRecord::Base.connection_pool.active_connection? ? 'held' : 'free'
        end
        reload.call('# edited')
        Thread.new { reload.call('# again') }.join
        Thread.new { reload.call("\nraise IOError") }.join
      RUBY
      assert_equal %w[held free failed free], out.last(4)
    end

    it 'should leave the prepared statements of a connection that another thread holds' do
      skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'
      write('models/reloader_note.rb', "class ReloaderNote < ActiveRecord::Base\nend\n")
      script = <<-RUBY
        require 'active_record'
        require 'padrino-core'
        Padrino.logger = Logger.new(nil)
        ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: 'test.db')
        Padrino.load!
        connections = { 'own' => nil, 'held' => nil, 'idle' => nil }
        checks = Queue.new
        connections['own'] = ActiveRecord::Base.connection
        holder = Thread.new { connections['held'] = ActiveRecord::Base.connection; checks << 1; sleep }
        checks.pop
        Thread.new { connections['idle'] = ActiveRecord::Base.connection; ActiveRecord::Base.connection_pool.release_connection }.join
        connections.each do |name, connection|
          connection.define_singleton_method(:requires_reloading?) { ENV['SQLITE'] == name } # as for other databases
          connection.define_singleton_method(:clear_cache!) { |**| puts name }
        end
        File.write('models/reloader_note.rb', '# edited', mode: 'a')
        Padrino.reload!
        holder.kill
      RUBY
      assert_equal %w[idle own], run_apart(script).last(2).sort
      assert_equal %w[held idle own], run_apart(script, 'SQLITE' => 'held').last(3).sort
    end

    it 'should run the file of an excluded class again only when it is edited' do
      write('support/reloader_spot.rb', "class ReloaderSpot < Struct.new(:x)\nend\n")
      write('lib/reloader_spots.rb', "require_relative '../support/reloader_spot'\n")
      Padrino::Reloader.exclude_constants << 'ReloaderSpot'
      start
      spot = ReloaderSpot
      edit_order
      assert_equal %w[new], bodies('/order')
      edit('support/reloader_spot.rb', 'ReloaderSpot < Struct.new(:x)', "ReloaderSpot\n  def edited; end")
      assert_equal %w[new], bodies('/order')
      refute changed?
      assert_same spot, ReloaderSpot
      assert ReloaderSpot.method_defined?(:edited)
    ensure
      Padrino::Reloader.exclude_constants.delete('ReloaderSpot')
    end

    it 'should reload an application in the main script, whose constants Ruby reports under the name it ran as' do
      script = $PROGRAM_NAME
      source = "class ReloaderSolo < Padrino::Application\n  set :reload, true\n  before { @runs = @runs.to_i + 1 }\n  get('/runs') { \"old \#{@runs}\" }\nend\n"
      write('script.rb', source)
      Dir.chdir(@dir) do
        $PROGRAM_NAME = 'script.rb'
        eval(source, TOPLEVEL_BINDING, 'script.rb') # rubocop:disable Security/Eval
        in_project { Padrino.mount('ReloaderSolo', app_file: "#{@dir}/script.rb").to('/') && @front = Padrino.application }
        edit('script.rb', 'old', 'new')
        assert_equal ['new 1'], bodies('/runs')
        refute changed?
      end
    ensure
      $PROGRAM_NAME = script
    end

    it 'should keep PADRINO_ constants, which some applications set in their own file' do
      write('app/app.rb', "PADRINO_RELOADER_ROOT = '#{@dir}' unless defined?(PADRINO_RELOADER_ROOT)\n#{File.read("#{@dir}/app/app.rb")}")
      start
      root = PADRINO_RELOADER_ROOT
      edit_order
      assert_equal %w[new], bodies('/order')
      assert_same root, PADRINO_RELOADER_ROOT
    ensure
      Object.send(:remove_const, :PADRINO_RELOADER_ROOT) if Object.const_defined?(:PADRINO_RELOADER_ROOT)
    end
  end
end
