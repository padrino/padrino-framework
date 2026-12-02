require_relative 'helper'
require 'open3'
require 'tmpdir'

describe 'Padrino::FileSet' do
  it 'should glob files in sorted order and yield them to a block' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'b.txt'), 'b')
      File.write(File.join(dir, 'a.txt'), 'a')
      anchor = File.join(dir, 'anchor.rb')

      yielded = []
      files = Padrino::FileSet.glob('*.txt', anchor) { |file| yielded << file }

      expected = [File.join(dir, 'a.txt'), File.join(dir, 'b.txt')]
      assert_equal expected, files
      assert_equal expected, yielded
    end
  end

  it 'should glob files without a base file_path' do
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'only.txt')
      File.write(file, 'x')
      assert_equal [file], Padrino::FileSet.glob(File.join(dir, '*.txt'))
    end
  end

  it 'should require matched files with glob_require' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'one.rb'), '$fileset_test_loaded << :one')
      File.write(File.join(dir, 'two.rb'), '$fileset_test_loaded << :two')
      anchor = File.join(dir, 'anchor.rb')

      $fileset_test_loaded = []
      begin
        files = Padrino::FileSet.glob_require('*.rb', anchor)
        assert_equal [File.join(dir, 'one.rb'), File.join(dir, 'two.rb')], files
        assert_equal %i[one two], $fileset_test_loaded
      ensure
        $fileset_test_loaded = nil
      end
    end
  end
end

describe 'FileSet' do
  def deprecation
    'The top-level FileSet constant is deprecated'
  end

  # Runs script in a new process (the deprecation warns once per process) and returns the last
  # line it prints (the Gemfile may print first) and its stderr.
  def run_script(script)
    Dir.mktmpdir do |dir|
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: dir)
      assert status.success?, err
      [out.lines.last, err]
    end
  end

  it 'should warn once, naming Padrino::FileSet and the line, when top-level FileSet is used' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-support'
      a = FileSet.glob('*.rb', __FILE__)
      b = ::FileSet.glob('*.rb', __FILE__)
      print a == b && FileSet.equal?(Padrino::FileSet)
    RUBY
    assert_equal 'true', out
    assert_equal 1, err.scan(deprecation).size, err
    assert_includes err, 'Padrino 1.0'
    assert_includes err, 'Use Padrino::FileSet instead (first used at -e:2)'
  end

  it 'should warn while warnings are off, as they are while the reloader loads app files' do
    _out, err = run_script(<<~'RUBY')
      require 'padrino-support'
      $VERBOSE = nil
      FileSet.glob('*.rb', __FILE__)
    RUBY
    assert_includes err, deprecation
  end

  it 'should not warn when loading Padrino gems or using Padrino::FileSet' do
    out, err = run_script(<<~'RUBY')
      require 'padrino'
      require 'padrino-gen'
      Padrino::FileSet.glob('*.rb', __FILE__)
      print [defined?(FileSet), Object.autoload?(:FileSet) ? 'not loaded' : 'loaded'].join(':')
    RUBY
    refute_includes err, deprecation
    assert_equal 'constant:not loaded', out
  end

  it 'should warn once when padrino-support/file_set is required directly' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-support/file_set'
      print FileSet.equal?(Padrino::FileSet)
    RUBY
    assert_equal 'true', out
    assert_equal 1, err.scan(deprecation).size, err
    assert_includes err, 'Use Padrino::FileSet instead (first used at -e:2)'
  end

  it 'should name the reference, not a require wrapper, and warn once if loaded again' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-support'
      module Wrapper
        def load_dependency(file)
          yield
        end

        def require(file)
          load_dependency(file) { super }
        end
      end
      Object.include(Wrapper)
      FileSet.glob('*.rb', __FILE__)
      load Object.const_source_location(:FileSet).first if Object.respond_to?(:const_source_location)
      print 'done'
    RUBY
    assert_equal 'done', out
    assert_equal 1, err.scan(deprecation).size, err
    assert_includes err, '(first used at -e:12)'
  end

  it 'should name a reference at the top of a required file or in a method named like require' do
    [['FILES = FileSet.glob("*.rb", __FILE__)', 'thing.rb:1'],
     ["def require_files\n  FileSet.glob('*.rb', __FILE__)\nend\nrequire_files", 'thing.rb:2']].each do |code, location|
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, 'thing.rb'), code)
        _out, err = run_script(<<~RUBY)
          require 'padrino-support'
          require #{File.join(dir, 'thing').inspect}
        RUBY
        assert_includes err, "(first used at #{File.join(dir, location)})", err
      end
    end
  end

  it 'should stay defined when the warning raises, as with warnings turned into errors' do
    out, _err = run_script(<<~'RUBY')
      require 'padrino-support'
      def Warning.warn(message, *)
        raise message
      end
      begin
        FileSet
      rescue RuntimeError
        nil
      end
      print FileSet.equal?(Padrino::FileSet)
    RUBY
    assert_equal 'true', out
  end

  it 'should not overwrite a top-level FileSet already defined before padrino-support loads' do
    out, err = run_script(<<~'RUBY')
      module FileSet; end
      custom = FileSet
      require 'padrino-support'
      print FileSet.equal?(custom) && !FileSet.equal?(Padrino::FileSet)
    RUBY
    assert_equal 'true', out
    refute_includes err, deprecation
  end
end
