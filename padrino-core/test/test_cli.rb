require_relative 'helper'
require 'open3'
require 'tmpdir'

describe 'Padrino::Cli' do
  # Runs the script in a temp project whose app is mounted at /runner and keeps its route in
  # app/controllers, so the route exists only after the app is set up with its mount settings.
  def run_in_project(script)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'config'))
      FileUtils.mkdir_p(File.join(dir, 'app', 'controllers'))
      File.write(File.join(dir, 'app', 'app.rb'), "class RunnerDemo < Padrino::Application; end\n")
      File.write(File.join(dir, 'app', 'controllers', 'hello.rb'), "RunnerDemo.controllers { get(:hello) { 'ok' } }\n")
      File.write(File.join(dir, 'config', 'boot.rb'), <<~RUBY)
        PADRINO_ROOT = #{dir.inspect} unless defined?(PADRINO_ROOT)
        require 'padrino-core'
        require_relative '../app/app'
        Padrino.mount('RunnerDemo', app_file: File.expand_path('../app/app.rb', __dir__)).to('/runner')
        Padrino.load!
      RUBY
      lib = File.expand_path('../lib', __dir__)
      env = { 'RACK_ENV' => 'test', 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      Open3.capture3(env, RbConfig.ruby, '-I', lib, '-e', script, chdir: dir)
    end
  end

  it 'should set up the mounted apps before padrino run runs the code' do
    out, err, status = run_in_project(<<~RUBY)
      require 'padrino-core/cli/base'
      Padrino::Cli::Base.start(['run', 'puts "URL \#{RunnerDemo.url(:hello)}"'])
    RUBY
    assert status.success?, err
    assert_includes out.lines.map(&:strip), 'URL /runner/hello'
  end

  it 'should set up the mounted apps with their mount path in padrino console' do
    out, err, status = run_in_project(<<~RUBY)
      require File.expand_path('config/boot.rb')
      require 'padrino-core/cli/console'
      puts "URL \#{RunnerDemo.url(:hello)}"
    RUBY
    assert status.success?, err
    assert_includes out.lines.map(&:strip), 'URL /runner/hello'
  end

  it 'should say how to add irb when padrino console cannot load it' do
    _, err, status = run_in_project(<<~RUBY)
      # Ruby 4.0 without irb in the bundle
      module Kernel
        alias_method :require_before_test, :require
        def require(name)
          if name == 'irb'
            error = LoadError.new('cannot load such file -- irb')
            error.define_singleton_method(:path) { 'irb' }
            raise error
          end

          require_before_test(name)
        end
      end
      require 'padrino-core/cli/base'
      Padrino::Cli::Base.start(['console'])
    RUBY
    assert_equal 1, status.exitstatus
    assert_includes err, "add gem 'irb' to your Gemfile"
  end

  it 'should not hide a LoadError from inside irb in padrino console' do
    _, err, status = run_in_project(<<~RUBY)
      module Kernel
        alias_method :require_before_test, :require
        def require(name)
          require_before_test(name == 'irb' ? 'padrino_missing_irb_dependency' : name)
        end
      end
      require 'padrino-core/cli/base'
      Padrino::Cli::Base.start(['console'])
    RUBY
    refute status.success?
    assert_includes err, 'padrino_missing_irb_dependency'
    refute_includes err, "add gem 'irb'"
  end

  it 'should say how to add padrino-gen when padrino g cannot load it' do
    _, err, status = run_in_project(<<~RUBY)
      # A bundle without padrino-gen
      module Kernel
        alias_method :require_before_test, :require
        def require(name)
          if name == 'padrino-gen/command'
            error = LoadError.new('cannot load such file -- padrino-gen/command')
            error.define_singleton_method(:path) { 'padrino-gen/command' }
            raise error
          end

          require_before_test(name)
        end
      end
      require 'padrino-core/cli/base'
      Padrino::Cli::Base.start(['g', 'controller', 'demo'])
    RUBY
    assert_equal 1, status.exitstatus
    assert_includes err, "Add gem 'padrino-gen' to your Gemfile"
  end

  it 'should say how to add padrino-gen when the LoadError has no path' do
    _, err, status = run_in_project(<<~RUBY)
      module Kernel
        alias_method :require_before_test, :require
        def require(name)
          if name == 'padrino-gen/command'
            error = LoadError.new('cannot load such file -- padrino-gen/command')
            error.define_singleton_method(:path) { nil }
            raise error
          end

          require_before_test(name)
        end
      end
      require 'padrino-core/cli/base'
      Padrino::Cli::Base.start(['g', 'controller', 'demo'])
    RUBY
    assert_equal 1, status.exitstatus
    assert_includes err, "Add gem 'padrino-gen' to your Gemfile"
  end

  it 'should not hide a LoadError from inside padrino-gen in padrino g' do
    _, err, status = run_in_project(<<~RUBY)
      module Kernel
        alias_method :require_before_test, :require
        def require(name)
          require_before_test(name == 'padrino-gen/command' ? 'padrino_missing_gen_dependency' : name)
        end
      end
      require 'padrino-core/cli/base'
      Padrino::Cli::Base.start(['g', 'controller', 'demo'])
    RUBY
    refute status.success?
    assert_includes err, 'padrino_missing_gen_dependency'
    refute_includes err, "Add gem 'padrino-gen'"
  end

  [%w[start -a mongrel], %w[start -a SpiderGazelle], %w[start -a trinidad --server_options]].each do |args|
    it "should stop before loading the app for padrino #{args.join(' ')}" do
      out, err, status = run_in_project(<<~RUBY)
        at_exit { puts 'BOOTED' if defined?(RunnerDemo) }
        require 'padrino-core/cli/base'
        Padrino::Cli::Base.start(#{args.inspect})
      RUBY
      assert_equal 1, status.exitstatus
      refute_includes out, 'BOOTED'
      assert_match(/^The #{args[2]} server was removed from Padrino; use one of .*\bwebrick\b/, err)
      refute_match(/\.rb:\d+:in /, err)
    end
  end

  it 'should stop before loading the app for a removed server given with --options' do
    out, err, status = run_in_project(<<~RUBY)
      at_exit { puts 'BOOTED' if defined?(RunnerDemo) }
      require 'padrino-core/cli/base'
      Padrino::Cli::Base.start(%w[start -a puma -O Threads=0:2 server=mongrel])
    RUBY
    assert_equal 1, status.exitstatus
    refute_includes out, 'BOOTED'
    assert_match(/^The mongrel server was removed from Padrino; use one of .*\bwebrick\b/, err)
    refute_match(/\.rb:\d+:in /, err)
  end

  [%w[start -a mongrel -O server=puma], %w[start -O server=mongrel server=puma]].each do |args|
    it "should start the server --options picks for padrino #{args.join(' ')}" do
      out, err, status = run_in_project(<<~RUBY)
        require 'padrino-core/cli/base'
        require 'padrino-core/cli/adapter'
        Padrino::Cli::Adapter.define_singleton_method(:start) { |options| puts "START \#{options[:options].inspect}" }
        Padrino::Cli::Base.start(#{args.inspect})
      RUBY
      assert status.success?, err
      assert_includes out, 'START'
    end
  end

  it 'should take the last server= in --options, as the server does' do
    _, err, status = run_in_project(<<~RUBY)
      require 'padrino-core/cli/base'
      Padrino::Cli::Base.start(%w[start -O server=puma server=mongrel])
    RUBY
    assert_equal 1, status.exitstatus
    assert_match(/^The mongrel server was removed from Padrino/, err)
  end

  it 'should load the models in the rake environment task after a skeleton task' do
    out, err, status = run_in_project(<<~RUBY)
      require 'rake'
      FileUtils.mkdir_p('models')
      File.write('models/widget.rb', "class Widget; end\\n")
      load 'padrino-core/cli/rake_tasks.rb'
      Rake::Task[:skeleton].invoke
      puts "SKELETON \#{defined?(Widget).inspect}"
      Rake::Task[:environment].invoke
      puts "ENVIRONMENT \#{defined?(Widget).inspect}"
    RUBY
    assert status.success?, err
    assert_includes out.lines.map(&:strip), 'SKELETON nil'
    assert_includes out.lines.map(&:strip), 'ENVIRONMENT "constant"'
  end

  [true, false].each do |reloader_enabled|
    mode = reloader_enabled ? 'reloader on' : 'reloader off'

    it "should defer failing app models in skeleton and load them cleanly in environment (#{mode})" do
      out, err, status = run_in_project(<<~RUBY)
        require 'rake'
        require 'stringio'
        FileUtils.mkdir_p('app/models/nested')
        FileUtils.mkdir_p('app/lib')
        File.write('app/lib/helper_lib.rb', "class AppHelperLib; end\\n")
        File.write('app/models/post.rb', <<~MODEL)
          class FakeOrm
            def self.inherited(sub)
              raise 'no such table: posts' unless $tables_ready
              sub.instance_variable_set(:@table_attached, true)
            end
          end
          class Post < FakeOrm
            def self.attached?; @table_attached; end
            def greeting; 'hi'; end
          end
        MODEL
        File.write('app/models/nested/article.rb', <<~MODEL)
          module Nested
            class Article < FakeOrm
              def self.attached?; @table_attached; end
            end
          end
        MODEL
        require 'padrino-core'
        log_io = StringIO.new
        Padrino::Logger::Config[:test] = { log_level: :debug, stream: log_io }
        Padrino::Reloader.enabled = #{reloader_enabled}
        load 'padrino-core/cli/rake_tasks.rb'
        $tables_ready = false
        Rake::Task[:skeleton].invoke
        puts "SKEL \#{[defined?(Post), defined?(Nested::Article), defined?(AppHelperLib)].inspect}"
        puts "ERRORS \#{log_io.string.include?('ERROR')}"
        $tables_ready = true
        Rake::Task[:environment].invoke
        puts "ENV \#{[defined?(Post), Post.attached?, Post.new.greeting, defined?(Nested::Article), Nested::Article.attached?].inspect}"
      RUBY
      assert status.success?, err
      lines = out.lines.map(&:strip)
      assert_includes lines, 'SKEL [nil, nil, "constant"]'
      assert_includes lines, 'ERRORS false'
      assert_includes lines, 'ENV ["constant", true, "hi", "constant", true]'
    end
  end

  it 'should keep app models loaded in skeleton when tables exist and app/lib or app.rb depends on them' do
    out, err, status = run_in_project(<<~RUBY)
      require 'rake'
      FileUtils.mkdir_p('app/models')
      FileUtils.mkdir_p('app/lib')
      File.write('app/models/post.rb', "class Post; end\\n")
      File.write('app/lib/teaser.rb', "class Teaser < Post; end\\n")
      File.write('app/app.rb', "class RunnerDemo < Padrino::Application; MODEL_REF = Post; end\\n")
      load 'padrino-core/cli/rake_tasks.rb'
      Rake::Task[:skeleton].invoke
      puts "OK \#{[defined?(Post), defined?(Teaser), RunnerDemo::MODEL_REF == Post].inspect}"
    RUBY
    assert status.success?, err
    assert_includes out.lines.map(&:strip), 'OK ["constant", "constant", true]'
  end

  it 'should raise the model error when app/lib depends on a model that failed on a fresh database' do
    out, err, status = run_in_project(<<~RUBY)
      require 'rake'
      FileUtils.mkdir_p('app/models')
      FileUtils.mkdir_p('app/lib')
      File.write('app/models/post.rb', "class Post; raise 'no such table: posts'; end\\n")
      File.write('app/lib/teaser.rb', "class Teaser < Post; end\\n")
      load 'padrino-core/cli/rake_tasks.rb'
      begin
        Rake::Task[:skeleton].invoke
      rescue StandardError => e
        puts "RAISED \#{e.class}: \#{e.message}"
      end
    RUBY
    assert status.success?, err
    assert_includes out.lines.map(&:strip), 'RAISED RuntimeError: no such table: posts'
  end

  it 'should not hide a SyntaxError or NameError in an app model during skeleton' do
    out, err, status = run_in_project(<<~RUBY)
      require 'rake'
      FileUtils.mkdir_p('app/models')
      File.write('app/models/broken_syntax.rb', "class Broken < (\\n")
      load 'padrino-core/cli/rake_tasks.rb'
      begin
        Rake::Task[:skeleton].invoke
      rescue SyntaxError => e
        puts "SYNTAX \#{e.class}"
      end
    RUBY
    assert status.success?, err
    assert_includes out.lines.map(&:strip), 'SYNTAX SyntaxError'

    out2, err2, status2 = run_in_project(<<~RUBY)
      require 'rake'
      FileUtils.mkdir_p('app/models')
      File.write('app/models/wrong_const.rb', "class WrongModel < MissingParentConst; end\\n")
      load 'padrino-core/cli/rake_tasks.rb'
      begin
        Rake::Task[:skeleton].invoke
      rescue NameError => e
        puts "NAME \#{e.class}: \#{e.name}"
      end
    RUBY
    assert status2.success?, err2
    assert_includes out2.lines.map(&:strip), 'NAME NameError: MissingParentConst'
  end

  it 'should still load mounted app models for rake routes, console and boot' do
    out, err, status = run_in_project(<<~RUBY)
      require 'padrino-core/cli/rake'
      PadrinoTasks.init
      FileUtils.mkdir_p('app/models')
      File.write('app/models/post.rb', "class Post; end\\n")
      Rake::Task[:routes].invoke
      puts "ROUTES \#{defined?(Post).inspect}"
    RUBY
    assert status.success?, err
    assert_includes out.lines.map(&:strip), 'ROUTES "constant"'

    console_out, console_err, console_status = run_in_project(<<~RUBY)
      FileUtils.mkdir_p('app/models')
      File.write('app/models/post.rb', "class Post; end\\n")
      require File.expand_path('config/boot.rb')
      require 'padrino-core/cli/console'
      puts "CONSOLE \#{defined?(Post).inspect}"
    RUBY
    assert console_status.success?, console_err
    assert_includes console_out.lines.map(&:strip), 'CONSOLE "constant"'

    boot_out, boot_err, boot_status = run_in_project(<<~RUBY)
      FileUtils.mkdir_p('app/models')
      File.write('app/models/post.rb', "class Post; end\\n")
      require File.expand_path('config/boot.rb')
      Padrino.application
      puts "BOOT \#{defined?(Post).inspect}"
    RUBY
    assert boot_status.success?, boot_err
    assert_includes boot_out.lines.map(&:strip), 'BOOT "constant"'
  end

  it 'should set up the mounted apps with their mount path in the rake environment task' do
    out, err, status = run_in_project(<<~RUBY)
      require 'rake'
      load 'padrino-core/cli/rake_tasks.rb'
      Rake::Task[:environment].invoke
      puts "URL \#{RunnerDemo.url(:hello)}"
    RUBY
    assert status.success?, err
    assert_includes out.lines.map(&:strip), 'URL /runner/hello'
  end

  it 'should refuse a migration version given in VERSION and read MIGRATION_VERSION in base 10' do
    out, err, status = run_in_project(<<~RUBY)
      require 'rake'
      load 'padrino-core/cli/rake_tasks.rb'
      ENV.delete('MIGRATION_VERSION')
      %w[3 05 08 008 010 0123 +3 1_000 20261221010203].concat([' 5 ']).each do |val|
        ENV['VERSION'] = val
        begin
          env_migration_version
          puts "ALLOWED \#{val}"
        rescue RuntimeError => e
          puts "RAISED \#{val}: \#{e.message}"
        end
      end
      %w[0x10 1.2.3 abc].concat(['']).each do |val|
        ENV['VERSION'] = val
        puts "IGNORED VERSION \#{val.inspect}=\#{env_migration_version.inspect}"
      end
      ENV['VERSION'] = '3'
      %w[4 010 08 0123 20261221010203 1_000].concat([' 010 ']).each do |val|
        ENV['MIGRATION_VERSION'] = val
        puts "MV \#{val.inspect}=\#{env_migration_version.inspect}"
      end
      %w[0x10 abc].concat(['']).each do |val|
        ENV['MIGRATION_VERSION'] = val
        puts "MV_INVALID \#{val.inspect}=\#{env_migration_version.inspect}"
      end
    RUBY
    assert status.success?, err
    lines = out.lines.map(&:strip)
    %w[3 05 08 008 010 0123 +3 1_000 20261221010203].concat([' 5 ']).each do |val|
      assert_includes lines, "RAISED #{val}: Padrino no longer reads the migration version from VERSION since 1.0. Use MIGRATION_VERSION=#{val} instead."
    end
    assert_includes lines, 'IGNORED VERSION "0x10"=nil'
    assert_includes lines, 'IGNORED VERSION "1.2.3"=nil'
    assert_includes lines, 'IGNORED VERSION "abc"=nil'
    assert_includes lines, 'IGNORED VERSION ""=nil'
    assert_includes lines, 'MV "4"=4'
    assert_includes lines, 'MV "010"=10'
    assert_includes lines, 'MV "08"=8'
    assert_includes lines, 'MV "0123"=123'
    assert_includes lines, 'MV "20261221010203"=20261221010203'
    assert_includes lines, 'MV "1_000"=1000'
    assert_includes lines, 'MV " 010 "=10'
    assert_includes lines, 'MV_INVALID "0x10"=nil'
    assert_includes lines, 'MV_INVALID "abc"=nil'
    assert_includes lines, 'MV_INVALID ""=nil'
    assert_includes err, 'Environment variable MIGRATION_VERSION=0x10 should be non-existant or Integer'
    assert_includes err, 'Environment variable MIGRATION_VERSION=abc should be non-existant or Integer'
    assert_includes err, 'Environment variable MIGRATION_VERSION= should be non-existant or Integer'
  end
end
