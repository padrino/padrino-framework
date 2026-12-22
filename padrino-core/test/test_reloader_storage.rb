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

  describe 're-entrant safe_load and rollback' do
    before { @verbose = $VERBOSE }

    after do
      # safe_load turns warnings off while it loads, and two threads at once can leave them off.
      $VERBOSE = @verbose
      Padrino.clear!
      Padrino::Reloader.clear!
      %i[ReentrantPartialClass ReentrantMountApp ReentrantOkClass DeletedMidLoadClass].each do |const|
        Object.send(:remove_const, const) if Object.const_defined?(const, false)
      end
    end

    it 'should surface the original MounterException when a single-file script mounts itself before defining the app' do
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'app.rb')
        File.write(file, <<~RUBY)
          class ReentrantPartialClass; end
          Padrino.mount('ReentrantMountApp', app_file: __FILE__).to('/')
          class ReentrantMountApp < Padrino::Application; end
        RUBY

        Padrino.stub(:root, proc { |*args| File.expand_path(File.join(dir, *args)) }) do
          error = assert_raises(Padrino::Mounter::MounterException) do
            Padrino::Reloader.safe_load(file)
          end
          assert_match(/Unable to locate app for 'ReentrantMountApp'/, error.message)
        end
        refute Object.const_defined?(:ReentrantPartialClass, false)
      end
    end

    it 'should surface the original error and roll back partial constants after a re-entrant safe_load' do
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'reentrant_fail.rb')
        File.write(file, <<~RUBY)
          class ReentrantPartialClass; end
          Padrino::Reloader.safe_load(__FILE__, force: true)
          raise 'original load failure'
        RUBY

        Padrino.stub(:root, proc { |*args| File.expand_path(File.join(dir, *args)) }) do
          error = assert_raises(RuntimeError) do
            Padrino::Reloader.safe_load(file)
          end
          assert_equal 'original load failure', error.message
        end
        refute Object.const_defined?(:ReentrantPartialClass, false)
      end
    end

    it 'should commit cleanly after a re-entrant safe_load that succeeds' do
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'reentrant_ok.rb')
        File.write(file, <<~RUBY)
          class ReentrantOkClass; end
          Padrino::Reloader.safe_load(__FILE__, force: true)
        RUBY

        Padrino.stub(:root, proc { |*args| File.expand_path(File.join(dir, *args)) }) do
          Padrino::Reloader.safe_load(file)
        end
        assert Object.const_defined?(:ReentrantOkClass, false)
      end
    end

    it 'should surface Errno::ENOENT if the file disappears right after require succeeds' do
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'deleted_mid_load.rb')
        File.write(file, <<~RUBY)
          class DeletedMidLoadClass; end
          File.delete(__FILE__)
        RUBY

        Padrino.stub(:root, proc { |*args| File.expand_path(File.join(dir, *args)) }) do
          assert_raises(Errno::ENOENT) do
            Padrino::Reloader.safe_load(file)
          end
        end
      end
    end

    it 'should load a file again after a failure that could not be logged or that left it with a throw' do
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'reentrant_retry.rb')
        Padrino.stub(:root, proc { |*args| File.expand_path(File.join(dir, *args)) }) do
          File.write(file, <<~RUBY)
            error = StandardError.new
            def error.message; raise ArgumentError, 'broken message'; end
            raise error
          RUBY
          assert_raises(ArgumentError) { Padrino::Reloader.safe_load(file, force: true) }

          File.write(file, 'throw :leave_file')
          catch(:leave_file) { Padrino::Reloader.safe_load(file, force: true) }

          File.write(file, 'class ReentrantOkClass; end')
          Padrino::Reloader.safe_load(file, force: true)
        end
        assert Object.const_defined?(:ReentrantOkClass, false)
      end
    end

    it 'should wait for a file that another thread is loading' do
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'reentrant_threads.rb')
        File.write(file, <<~RUBY)
          class ReentrantOkClass
            Thread.current[:halfway] << true
            Thread.current[:resume].pop
            def self.complete?; true; end
          end
        RUBY

        Padrino.stub(:root, proc { |*args| File.expand_path(File.join(dir, *args)) }) do
          halfway = Queue.new
          resume = Queue.new
          first = Thread.new do
            Thread.current[:halfway] = halfway
            Thread.current[:resume] = resume
            Padrino::Reloader.safe_load(file)
          end
          halfway.pop
          second = Thread.new do
            Padrino::Reloader.safe_load(file)
            ReentrantOkClass.respond_to?(:complete?)
          end
          sleep 0.01 while second.alive? && second.status != 'sleep'
          resume << true
          assert first.join(10), 'the first thread did not finish'
          assert second.value
        end
      end
    end

    it 'should ignore rollback when prepare was not called for that file' do
      assert_nil Padrino::Reloader::Storage.rollback('never_prepared_file.rb')
    end
  end
end
