require_relative 'helper'
require 'tmpdir'

describe 'Padrino::Reloader::Storage' do
  describe '#classes' do
    it 'should take an snapshot of the current loaded classes' do
      snapshot = Padrino::Reloader::Storage.send(:object_classes)
      assert_equal snapshot.include?(Padrino::Logger), true
    end

    it 'should return a Set object' do
      snapshot = Padrino::Reloader::Storage.send(:object_classes)
      assert_equal snapshot.is_a?(Set), true
    end

    it 'should be able to process a the class name given a block' do
      klasses = Padrino::Reloader::Storage.send(:object_classes) do |klass|
        next unless klass.respond_to?(:name) # fix JRuby < 1.7.22

        klass if klass.name =~ /^Padrino::/
      end

      assert_equal (klasses.size > 1), true
      klasses.each { |klass| assert_match(/^Padrino::/, klass.to_s) }
    end

    it 'should include classes that a parent hides from its subclasses method' do
      parent = Class.new do
        def self.subclasses
          []
        end
      end
      child = Class.new(parent)

      assert_includes Padrino::Reloader::Storage.send(:object_classes), child
    end

    it 'should walk to every class the heap holds' do
      gc_was_disabled = true
      skip 'this Ruby scans the heap' unless Padrino::Reloader::Storage.const_get(:SUBCLASSES)
      gc_was_disabled = GC.disable
      heap = Set.new(ObjectSpace.each_object(Class).reject(&:singleton_class?))
      # The walk may also reach internal classes the heap scan hides (RubyVM::FrozenCore on Ruby 4.0).
      assert_empty heap - Set.new(Padrino::Reloader::Storage.send(:all_classes))
    ensure
      GC.enable unless gc_was_disabled
    end
  end

  describe '#native_class_method' do
    before do
      @storage = Padrino::Reloader::Storage
      skip 'this Ruby scans the heap' unless @storage.const_get(:SUBCLASSES)
    end

    def assert_native(method)
      assert_equal ::Class, method.owner
      assert_nil method.source_location
    end

    it 'should pass over a subclasses method prepended in front of the native one' do
      klass = Class.new
      prepended = Module.new do
        def subclasses
          super.reject { |klass| klass.name.nil? }
        end
      end
      klass.singleton_class.prepend(prepended)
      assert_native @storage.send(:native_class_method, klass.method(:subclasses).unbind)
    end

    it 'should pass over a subclasses method written in Ruby' do
      klass = Class.new do
        def self.subclasses
          []
        end
      end
      assert_native @storage.send(:native_class_method, klass.method(:subclasses).unbind)
    end

    it 'should return nil when no native method is underneath' do
      ruby_only = Module.new do
        def subclasses
          []
        end
      end
      method = ruby_only.instance_method(:subclasses)
      assert_nil @storage.send(:native_class_method, method)
    end
  end

  describe '#new_classes' do
    before do
      @snapshot = Padrino::Reloader::Storage.send(:object_classes)
    end

    it 'should return list of new classes' do
      class OSTest; end
      module OSTestModule; class B; end; end

      new_classes = Padrino::Reloader::Storage.send(:new_classes, @snapshot)

      assert_includes new_classes, OSTest
      assert_includes new_classes, OSTestModule::B
      refute_includes new_classes, Padrino::Logger
    end

    it 'should return a Set object' do
      new_classes = Padrino::Reloader::Storage.send(:new_classes, @snapshot)
      assert_equal new_classes.is_a?(Set), true
    end
  end

  describe 'tracking a file' do
    before do
      @storage = Padrino::Reloader::Storage
    end

    after do
      @storage.remove('storage_tracked_file.rb')
      Object.send(:remove_const, :StorageTrackedClass) if Object.const_defined?(:StorageTrackedClass, false)
    end

    def track_file
      @storage.prepare('storage_tracked_file.rb')
      Object.const_set(:StorageTrackedClass, Class.new)
      @storage.commit('storage_tracked_file.rb')
      @storage.send(:files)['storage_tracked_file.rb'][:constants]
    end

    it 'should find the classes a file defines without scanning the heap' do
      skip 'this Ruby scans the heap' unless @storage.const_get(:SUBCLASSES)
      scanned = []
      each_object = ObjectSpace.method(:each_object)
      ObjectSpace.stub(:each_object, lambda { |*args, &block|
        scanned.concat(args)
        each_object.call(*args, &block)
      }) do
        assert_includes track_file, StorageTrackedClass
      end
      refute_includes scanned, Class
    end

    it 'should find the classes a file defines by scanning the heap' do
      @storage.stub(:all_classes, -> { @storage.send(:heap_classes) }) do
        assert_includes track_file, StorageTrackedClass
      end
    end
  end

  describe 'a file that loads itself again or is deleted while it loads' do
    after do
      Padrino.clear!
      Padrino::Reloader.clear!
      %i[SelfLoadingPartial SelfLoadingApp SelfLoadingDeleted SelfLoadingBefore SelfLoadingAfter SelfLoadingParent SelfLoadingOther].each do |const|
        Object.send(:remove_const, const) if Object.const_defined?(const, false)
      end
    end

    def load_file(content)
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'app.rb')
        File.write(file, content)
        Padrino.stub(:root, proc { |*args| File.expand_path(File.join(dir, *args)) }) do
          Padrino::Reloader.safe_load(file)
        end
        yield file if block_given?
      end
    end

    it 'should raise the error of an app mounted before its class is defined' do
      error = assert_raises(Padrino::Mounter::MounterException) do
        load_file(<<~RUBY)
          class SelfLoadingPartial; end
          Padrino.mount('SelfLoadingApp', app_file: __FILE__).to('/')
          class SelfLoadingApp < Padrino::Application; end
        RUBY
      end
      assert_match(/Unable to locate app for 'SelfLoadingApp'/, error.message)
      refute Object.const_defined?(:SelfLoadingPartial, false)
    end

    it 'should raise the error the file raised' do
      error = assert_raises(RuntimeError) do
        load_file(<<~RUBY)
          Padrino::Reloader.safe_load(__FILE__, force: true)
          raise 'original load failure'
        RUBY
      end
      assert_equal 'original load failure', error.message
    end

    it 'should load a file that is fine and track all its classes' do
      load_file(<<~RUBY) do |file|
        class SelfLoadingBefore; end
        Padrino::Reloader.safe_load(__FILE__, force: true)
        class SelfLoadingAfter; end
      RUBY
        assert_equal [SelfLoadingBefore, SelfLoadingAfter].to_set,
                     Padrino::Reloader::Storage.send(:files)[file][:constants].select(&:name).to_set
      end
    end

    it 'should load a file again when what it needs is defined after it, and raise when nothing defines it' do
      Dir.mktmpdir do |dir|
        first = File.join(dir, 'a.rb')
        second = File.join(dir, 'b.rb')
        File.write(first, <<~RUBY)
          Padrino.require_dependencies(__FILE__, force: true)
          class SelfLoadingAfter < SelfLoadingParent; end
        RUBY
        File.write(second, 'class SelfLoadingOther; end')
        Padrino.stub(:root, proc { |*args| File.expand_path(File.join(dir, *args)) }) do
          error = assert_raises(NameError) { Padrino.require_dependencies(first, second) }
          assert_match(/SelfLoadingParent/, error.message)

          File.write(second, 'class SelfLoadingParent; end')
          Padrino::Reloader.clear!
          Padrino.require_dependencies(first, second)
        end
        assert_equal SelfLoadingParent, SelfLoadingAfter.superclass
      end
    end

    # Writes the file with a later modification time than before, as an edit would.
    def edit(file, content)
      @clock = (@clock || Time.now) + 2
      File.write(file, content)
      File.utime(@clock, @clock, file)
    end

    it 'should raise the error of an edited file until it is fixed' do
      good = "Padrino.require_dependencies(__FILE__, force: true)\nclass SelfLoadingAfter; end\n"
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'a.rb')
        Padrino.stub(:root, proc { |*args| File.expand_path(File.join(dir, *args)) }) do
          edit(file, good)
          Padrino::Reloader.safe_load(file)
          edit(file, "#{good}raise 'broken edit'\n")
          2.times { assert_equal 'broken edit', assert_raises(RuntimeError) { Padrino::Reloader.safe_load(file) }.message }
          edit(file, good)
          Padrino::Reloader.safe_load(file)
        end
        assert Object.const_defined?(:SelfLoadingAfter, false)
      end
    end

    it 'should keep the classes of two files that load each other through edits of either' do
      Dir.mktmpdir do |dir|
        first = File.join(dir, 'a.rb')
        second = File.join(dir, 'b.rb')
        content = lambda do |own, other, version|
          "Padrino.require_dependencies('#{other}')\nclass #{own}; def self.version; #{version}; end; end\n"
        end
        Padrino.stub(:root, proc { |*args| File.expand_path(File.join(dir, *args)) }) do
          edit(first, content.call('SelfLoadingBefore', second, 0))
          edit(second, content.call('SelfLoadingAfter', first, 0))
          Padrino.require_dependencies(first, second)
          versions = [0, 0]
          [0, 1, 0, 1, 1, 0].each.with_index(1) do |edited, version|
            versions[edited] = version
            edit(first, content.call('SelfLoadingBefore', second, version)) if edited.zero?
            edit(second, content.call('SelfLoadingAfter', first, version)) if edited == 1
            [first, second].each { |file| Padrino::Reloader.safe_load(file) }
            assert_equal versions, [SelfLoadingBefore.version, SelfLoadingAfter.version]
          end
        end
      end
    end

    it 'should raise Errno::ENOENT when the file is deleted while it loads' do
      assert_raises(Errno::ENOENT) do
        load_file(<<~RUBY)
          class SelfLoadingDeleted; end
          File.delete(__FILE__)
        RUBY
      end
    end
  end
end
