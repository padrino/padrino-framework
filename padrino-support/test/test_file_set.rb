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
  # Runs script in a new process and returns the last line it prints (the Gemfile may print first) and its stderr.
  def run_script(script)
    Dir.mktmpdir do |dir|
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: dir)
      assert status.success?, err
      [out.lines.last, err]
    end
  end

  it 'should not define or autoload top-level FileSet' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-support'
      raised = begin
        ::FileSet
        false
      rescue NameError
        true
      end
      print [Object.const_defined?(:FileSet, false), Object.autoload?(:FileSet), raised].inspect
    RUBY
    assert_equal [false, nil, true].inspect, out
    refute_includes err, 'FileSet'
  end

  it 'should load all Padrino gems without top-level FileSet' do
    out, err = run_script(<<~'RUBY')
      require 'padrino'
      require 'padrino-gen'
      Padrino::FileSet.glob('*.rb', __FILE__)
      print [Object.const_defined?(:FileSet, false), Object.autoload?(:FileSet)].inspect
    RUBY
    assert_equal [false, nil].inspect, out
    refute_includes err, 'FileSet'
  end

  it 'should not overwrite a top-level FileSet already defined before padrino-support loads' do
    out, err = run_script(<<~'RUBY')
      module FileSet; end
      custom = FileSet
      require 'padrino-support'
      print FileSet.equal?(custom) && !FileSet.equal?(Padrino::FileSet)
    RUBY
    assert_equal 'true', out
    refute_includes err, 'FileSet'
  end
end
