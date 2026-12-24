require_relative 'helper'
require 'tmpdir'

require_relative 'fixtures/apps/simple'

describe 'SimpleReloader' do
  describe 'for simple reset functionality' do
    it 'should reset routes' do
      mock_app do
        (1..10).each do |i|
          get("/#{i}") { "Foo #{i}" }
        end
      end

      (1..10).each do |i|
        get "/#{i}"
        assert_equal "Foo #{i}", body
      end

      @app.reset_routes!
      (1..10).each do |i|
        get "/#{i}"
        assert_equal 404, status
      end
    end

    it 'should keep sinatra routes on development' do
      mock_app do
        set :environment, :development
        get('/') { 'ok' }
      end

      assert_equal :development, @app.environment
      get '/'
      assert_equal 200, status
      get '/__sinatra__/404.png'
      assert_equal 200, status
      assert_match(%r{image/png}, response['Content-Type'])
      @app.reset_routes!
      get '/'
      assert_equal 404, status
      get '/__sinatra__/404.png'
      assert_equal 200, status
      assert_match(%r{image/png}, response['Content-Type'])
    end

    it 'should only serve its own images from the development sinatra route' do
      Dir.mktmpdir do |dir|
        File.binwrite("#{dir}/outside.png", 'not a padrino image')
        images = File.expand_path('../lib/padrino-core/images', __dir__)
        relative = Pathname.new("#{dir}/outside").relative_path_from(Pathname.new(images)).to_s
        mock_app do
          set :environment, :development
          get('/') { 'ok' }
        end
        get "/__sinatra__/#{relative.gsub('/', '%2F')}.png"
        refute_equal 'not a padrino image', body
        assert_equal 404, status
        get '/__sinatra__/0404.png'
        assert_equal 404, status
        get '/__sinatra__/500.png'
        assert_equal 200, status
      end
    end
  end

  describe 'for simple reload functionality' do
    before do
      Padrino.clear!
      Padrino.mount('simple_demo').to('/')
      Padrino.reload!
    end

    it 'should correctly instantiate SimpleDemo fixture' do
      assert_equal ['simple_demo'], Padrino.mounted_apps.map(&:name)
      assert SimpleDemo.reload?
      assert_match %r{fixtures/apps/simple.rb}, SimpleDemo.app_file
    end

    it 'should correctly reload SimpleDemo fixture' do
      @app = SimpleDemo
      get '/'
      assert ok?
      new_phrase = "The magick number is: #{rand(2**255)}!"
      buffer     = File.read(SimpleDemo.app_file)
      new_buffer = buffer.sub(/The magick number is: \d+!/, new_phrase)

      begin
        File.open(SimpleDemo.app_file, 'w') { |f| f.write(new_buffer) }
        Time.stub(:now, Time.now + 2) { get '/' }
        assert_equal new_phrase, body
      ensure
        File.open(SimpleDemo.app_file, 'w') { |f| f.write(buffer) }
        Padrino.reload!
      end
    end

    it 'should correctly reset SimpleDemo fixture' do
      @app = SimpleDemo
      get '/'
      @app.reload!
      get '/rand'
      assert ok?
      last_body = body
      assert_equal 1, @app.filters[:before].size
      assert_equal 0, @app.errors.reject { |key, _| [404, Sinatra::NotFound].include? key }.size
      assert_equal 2, @app.filters[:after].size # app + content-type + padrino-flash
      assert_equal 0, @app.middleware.size
      assert_equal 4, @app.routes.size # GET+HEAD of "/" + GET+HEAD of "/rand" = 4
      assert_equal 4, @app.extensions.size # [Padrino::ApplicationSetup, Padrino::ParamsProtection, Padrino::Routing, Padrino::Flash]
      assert_equal 0, @app.templates.size

      @app.reload!
      get '/rand'
      refute_equal last_body, body
      assert_equal 1, @app.filters[:before].size
      assert_equal 0, @app.errors.reject { |key, _| [404, Sinatra::NotFound].include? key }.size
      assert_equal 2, @app.filters[:after].size
      assert_equal 0, @app.middleware.size
      assert_equal 4, @app.routes.size # GET+HEAD of "/" = 2
      assert_equal 4, @app.extensions.size # [Padrino::ApplicationSetup, Padrino::ParamsProtection, Padrino::Routing, Padrino::Flash]
      assert_equal 0, @app.templates.size
    end
  end

  describe 'for excluded constants' do
    before do
      Object.const_set(:ExcludedPrefix, Class.new)
      ExcludedPrefix.const_set(:Inner, Class.new)
      Object.const_set(:ExcludedPrefixed, Class.new)
      Padrino::Reloader.exclude_constants << 'ExcludedPrefix'
    end

    after do
      Padrino::Reloader.exclude_constants.delete('ExcludedPrefix')
      Object.send(:remove_const, :ExcludedPrefix)
      Object.send(:remove_const, :ExcludedPrefixed) if Object.const_defined?(:ExcludedPrefixed, false)
    end

    it 'should exclude the constant and its namespace but not names sharing its prefix' do
      assert Padrino::Reloader.send(:constant_excluded?, ExcludedPrefix)
      assert Padrino::Reloader.send(:constant_excluded?, ExcludedPrefix::Inner)
      refute Padrino::Reloader.send(:constant_excluded?, ExcludedPrefixed)
    end

    it 'should accept symbols and classes as excluded constants' do
      Padrino::Reloader.exclude_constants.delete('ExcludedPrefix')
      [:ExcludedPrefix, ExcludedPrefix].each do |excluded|
        Padrino::Reloader.exclude_constants << excluded
        assert Padrino::Reloader.send(:constant_excluded?, ExcludedPrefix)
        assert Padrino::Reloader.send(:constant_excluded?, ExcludedPrefix::Inner)
        refute Padrino::Reloader.send(:constant_excluded?, ExcludedPrefixed)
        Padrino::Reloader.exclude_constants.delete(excluded)
      end
    end

    it 'should go by the constant a class is named after when the class overrides name' do
      ExcludedPrefix::Inner.define_singleton_method(:name) { 'Elsewhere' }
      ExcludedPrefixed.define_singleton_method(:name) { 'ExcludedPrefix::Inner' }
      assert Padrino::Reloader.send(:constant_excluded?, ExcludedPrefix::Inner)
      Padrino::Reloader.remove_constant(ExcludedPrefixed)
      refute Object.const_defined?(:ExcludedPrefixed, false)
    end
  end

  describe 'for removing constants' do
    it 'should remove a namespaced constant without String inflections' do
      module ::ReloaderNamespace
        class Inner; end
      end

      without_string_inflections { Padrino::Reloader.remove_constant(ReloaderNamespace::Inner) }
      refute ReloaderNamespace.const_defined?(:Inner, false)
    ensure
      Object.send(:remove_const, :ReloaderNamespace)
    end

    # Requires two classes from <tmp>/<folder>/located.rb and lets Reloader remove them, with the project at
    # <tmp>/app and <tmp>/<excluded_path> excluded. Returns the names of the ones it kept.
    def kept_constants_from(folder, excluded_path = nil)
      names = %i[ReloaderLocatedClass ReloaderLocatedError]
      tmp = Dir.mktmpdir
      excluded = File.join(tmp, excluded_path) if excluded_path
      Padrino::Reloader.exclude << excluded if excluded
      file = File.join(tmp, folder, 'located.rb')
      FileUtils.mkdir_p(File.dirname(file))
      File.write(file, <<-DOC)
        class ReloaderLocatedClass
          def self.value; end
        end

        class ReloaderLocatedError < StandardError
        end
      DOC
      require file
      Padrino.stub(:root, File.join(tmp, 'app')) do
        names.each { |name| Padrino::Reloader.remove_constant(Object.const_get(name)) }
      end
      names.select { |name| Object.const_defined?(name, false) }
    ensure
      Padrino::Reloader.exclude.delete(excluded)
      $LOADED_FEATURES.delete(file)
      names.each { |name| Object.send(:remove_const, name) if Object.const_defined?(name, false) }
      FileUtils.rm_rf(tmp)
    end

    it 'should keep constants defined in an excluded folder' do
      assert_equal %i[ReloaderLocatedClass ReloaderLocatedError], kept_constants_from('app/config', 'app/config')
    end

    it 'should keep constants defined in an excluded file' do
      assert_equal %i[ReloaderLocatedClass ReloaderLocatedError], kept_constants_from('app/lib', 'app/lib/located.rb')
    end

    it 'should remove constants defined in a folder whose name only starts with an excluded one' do
      assert_empty kept_constants_from('app/configuration', 'app/config')
    end

    it 'should keep constants defined in a folder next to the project that shares its name as a prefix' do
      assert_equal %i[ReloaderLocatedClass ReloaderLocatedError], kept_constants_from('app-other')
    end

    it 'should remove constants defined in the project folder' do
      assert_empty kept_constants_from('app')
    end

    it 'should not track files in a folder next to the project that shares its name as a prefix' do
      Padrino.stub(:root, '/srv/app') do
        assert Padrino::Reloader.send(:feature_excluded?, '/srv/app-gems/lib/located.rb')
        refute Padrino::Reloader.send(:feature_excluded?, '/srv/app/lib/located.rb')
      end
    end

    it 'should remove a class that overrides to_s by the constant it is named after' do
      module ::ReloaderNamespace
        class Disguised
          def self.to_s
            'SomethingElse'
          end
        end
      end

      Padrino::Reloader.remove_constant(ReloaderNamespace::Disguised)
      refute ReloaderNamespace.const_defined?(:Disguised, false)
    ensure
      Object.send(:remove_const, :ReloaderNamespace)
    end
  end

  describe 'for classes with methods not written in Ruby' do
    before do
      @dir = Dir.mktmpdir('native', Padrino.root)
      @constants = []
    end

    after do
      Padrino::Reloader.send(:unload, Dir.glob("#{@dir}/**/*.rb"))
      @constants.each { |name| Object.send(:remove_const, name) if Object.const_defined?(name, false) }
      FileUtils.rm_rf(@dir)
    end

    def write(path, source)
      file = "#{@dir}/#{path}"
      FileUtils.mkdir_p(File.dirname(file))
      File.write(file, source)
      file
    end

    it 'should unload the Struct, Data and aliasing classes of a project file it reloads' do
      @constants.concat(%i[ReloaderPoint ReloaderShape ReloaderLabeled])
      file = write('models/native.rb', <<-RUBY)
        ReloaderPoint = Struct.new(:x, :y) do
          def sum
            x + y
          end
        end
        ReloaderShape = Data.define(:width) if #{RUBY_VERSION >= '3.2'}
        class ReloaderLabeled
          alias label inspect
          def removed; end
        end
      RUBY
      Padrino::Reloader.safe_load(file)
      assert_equal 3, ReloaderPoint.new(1, 2).sum

      File.write(file, "class ReloaderLabeled\n  alias label inspect\nend\n")
      Padrino::Reloader.safe_load(file, force: true)
      refute Object.const_defined?(:ReloaderPoint, false), 'ReloaderPoint was not removed'
      refute Object.const_defined?(:ReloaderShape, false), 'ReloaderShape was not removed'
      refute ReloaderLabeled.method_defined?(:removed), 'ReloaderLabeled was not reloaded'
    end

    it 'should unload a project class whose methods all come from a gem, as a model with only macros' do
      @constants.concat(%i[ReloaderMacros ReloaderMacroModel])
      Dir.mktmpdir do |gem_dir|
        File.write("#{gem_dir}/macros.rb", <<-RUBY)
          module ReloaderMacros
            def states(*names)
              names.each do |name|
                raise ArgumentError, "\#{name} is already defined" if method_defined?(name)
                define_method(name) { name }
              end
            end
          end
        RUBY
        load "#{gem_dir}/macros.rb"
      end
      file = write('models/macro.rb', "class ReloaderMacroModel\n  extend ReloaderMacros\n  states :paid\nend\n")
      Padrino::Reloader.safe_load(file)

      File.write(file, "class ReloaderMacroModel\n  extend ReloaderMacros\n  states :paid, :sent\nend\n")
      Padrino::Reloader.safe_load(file, force: true)
      assert_equal %i[paid sent], ReloaderMacroModel.instance_methods(false).sort
    end

    it 'should keep the Struct and aliasing classes of an excluded folder that a reloaded project file requires' do
      @constants.concat(%i[ReloaderSettings ReloaderSettingsLabel])
      excluded = write('excluded/settings.rb', <<-RUBY)
        ReloaderSettings = Struct.new(:name)
        class ReloaderSettingsLabel
          alias label inspect
        end
      RUBY
      Padrino::Reloader.exclude << File.dirname(excluded)
      file = write('models/uses_settings.rb', "require #{excluded.inspect}\n")
      Padrino::Reloader.safe_load(file)
      settings = ReloaderSettings
      label = ReloaderSettingsLabel

      Padrino::Reloader.safe_load(file, force: true)
      assert_same settings, Object.const_get(:ReloaderSettings, false)
      assert_same label, Object.const_get(:ReloaderSettingsLabel, false)
    ensure
      Padrino::Reloader.exclude.delete(File.dirname(excluded)) if excluded
    end

    it 'should keep native classes that are defined outside the project, or by a C extension, and reopened in it' do
      @constants.concat(%i[ReloaderGemStruct ReloaderExtStruct])
      require 'strscan'
      Dir.mktmpdir do |gem_dir|
        File.write("#{gem_dir}/gem_struct.rb", "ReloaderGemStruct = Struct.new(:x)\n")
        require "#{gem_dir}/gem_struct.rb"
        $LOADED_FEATURES.delete("#{gem_dir}/gem_struct.rb")
      end
      # A C extension installed in the project (in vendor/bundle, say) defines its classes at line 0 of the library.
      TOPLEVEL_BINDING.eval('ReloaderExtStruct = Struct.new(:x)', "#{@dir}/vendor/ext.so", 0)
      load write('models/reopen.rb', <<-RUBY)
        class ReloaderGemStruct
          def double
            x * 2
          end
        end
        class StringScanner
          def reloader_reopened; end
        end
      RUBY

      [ReloaderGemStruct, ReloaderExtStruct, StringScanner].each do |klass|
        Padrino::Reloader.remove_constant(klass)
        assert_same klass, Object.const_get(klass.name, false), "#{klass} was removed"
      end
    ensure
      StringScanner.send(:remove_method, :reloader_reopened) if StringScanner.method_defined?(:reloader_reopened, false)
    end

    it 'should reset a project concern with methods not written in Ruby, and only that one' do
      @constants.concat(%i[ReloaderNativeConcern ReloaderGemConcern])
      source = "module %s\n  define_method(:label, Kernel.instance_method(:inspect))\nend\n"
      load write('models/concern.rb', format(source, 'ReloaderNativeConcern'))
      Dir.mktmpdir do |gem_dir|
        File.write("#{gem_dir}/concern.rb", format(source, 'ReloaderGemConcern'))
        load "#{gem_dir}/concern.rb"
      end

      [ReloaderNativeConcern, ReloaderGemConcern].each do |concern|
        concern.instance_variable_set(:@_included_block, proc {})
        Padrino::Reloader.reset_concern(concern)
      end
      refute ReloaderNativeConcern.instance_variable_defined?(:@_included_block), 'ReloaderNativeConcern was not reset'
      assert ReloaderGemConcern.instance_variable_defined?(:@_included_block), 'ReloaderGemConcern was reset'
    end

    it 'should name a file that is loaded again while it is loading' do
      file = write('loads_its_folder/first.rb', "Padrino.require_dependencies(\"\#{__dir__}/*.rb\")\n")
      error = assert_raises(NameError) { Padrino::Reloader.safe_load(file) }
      assert_includes error.message, "#{file} was loaded again while it was still loading"
      File.write(file, '')
      Padrino::Reloader.safe_load(file)
      assert_includes $LOADED_FEATURES, file
    end

    if RUBY_ENGINE == 'jruby'
      it 'should keep Java classes' do
        java_class = Java::JavaUtil::ArrayList
        Padrino::Reloader.remove_constant(java_class)
        assert_same java_class, Java::JavaUtil::ArrayList
      end
    end
  end

  describe 'for classes reopened in a project file' do
    before do
      @dir = Dir.mktmpdir('reopened', Padrino.root)
      @gem_dir = Dir.mktmpdir('reopened-gem')
      Padrino::Reloader.exclude << "#{@dir}/config"
    end

    after do
      Padrino::Reloader.exclude.delete("#{@dir}/config")
      Padrino::Reloader.send(:unload, Dir.glob("#{@dir}/**/*.rb"))
      $LOADED_FEATURES.delete_if { |file| file.start_with?(@gem_dir, "#{@dir}/config") }
      %i[ReloaderRemote ReloaderLocal].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name, false) }
      FileUtils.rm_rf([@dir, @gem_dir])
    end

    def write(file, source)
      FileUtils.mkdir_p(File.dirname(file))
      File.write(file, source)
      file
    end

    # Writes a helper in the project that requires <dir>/remote.rb, which names ReloaderRemote, and reopens the class.
    def write_remote_helper(dir, extra = 'extra')
      remote = write("#{dir}/remote.rb", "class ReloaderRemote\n  def self.url\n    'url'\n  end\nend\n")
      write("#{@dir}/helpers/remote_helper.rb", <<-RUBY)
        require #{remote.inspect}
        class ReloaderRemote
          def self.extra
            #{extra.inspect}
          end
          class Error < StandardError; end
        end
      RUBY
    end

    it 'should keep a class named in an excluded file that a project file reopens' do
      helper = write_remote_helper("#{@dir}/config")
      Padrino::Reloader.safe_load(helper)
      remote = ReloaderRemote

      write_remote_helper("#{@dir}/config", 'edited')
      Padrino::Reloader.safe_load(helper, force: true)
      assert_equal 'url', ReloaderRemote.url
      assert_same remote, ReloaderRemote, 'ReloaderRemote was removed'
      assert_equal 'edited', ReloaderRemote.extra
    end

    it 'should keep a class named outside the project that a project file reopens' do
      helper = write_remote_helper(@gem_dir)
      Padrino::Reloader.safe_load(helper)
      remote = ReloaderRemote

      write_remote_helper(@gem_dir, 'edited')
      Padrino::Reloader.safe_load(helper, force: true)
      assert_equal 'url', ReloaderRemote.url
      assert_same remote, ReloaderRemote, 'ReloaderRemote was removed'
      assert_equal 'edited', ReloaderRemote.extra
    end

    it 'should remove the classes a project file defines inside a kept class' do
      helper = write_remote_helper("#{@dir}/config")
      Padrino::Reloader.safe_load(helper)
      remote = ReloaderRemote
      error = ReloaderRemote::Error

      Padrino::Reloader.safe_load(helper, force: true)
      assert_same remote, ReloaderRemote, 'ReloaderRemote was removed'
      refute_same error, ReloaderRemote::Error, 'ReloaderRemote::Error was not reloaded'
      assert_operator ReloaderRemote::Error, :<, StandardError
    end

    it 'should remove a class named in a project file that an excluded file adds methods to' do
      added = write("#{@dir}/config/local_ext.rb", "class ReloaderLocal\n  def self.added; end\nend\n")
      file = write("#{@dir}/models/local.rb", "class ReloaderLocal\n  def self.own; end\nend\nrequire #{added.inspect}\n")
      Padrino::Reloader.safe_load(file)
      local = ReloaderLocal

      Padrino::Reloader.safe_load(file, force: true)
      refute_same local, ReloaderLocal, 'ReloaderLocal was not reloaded'
    end
  end
end
