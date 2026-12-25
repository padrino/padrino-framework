# coding:utf-8
require_relative 'helper'
require 'logger'
require 'open3'
require 'tempfile'

describe 'PadrinoLogger' do
  before do
    @save_config = Padrino::Logger::Config[:test].dup
    Padrino::Logger::Config[:test][:stream] = :null
    Padrino::Logger.setup!
  end

  after do
    Padrino::Logger::Config[:test] = @save_config
    Padrino::Logger.setup!
  end

  def setup_logger(options = {})
    @log    = StringIO.new(String.new(encoding: 'UTF-8'))
    @logger = Padrino::Logger.new(options.merge(stream: @log))
  end

  describe 'for logger functionality' do
    describe 'check stream config' do
      it 'should use stdout if stream is nil' do
        Padrino::Logger::Config[:test][:stream] = nil
        Padrino::Logger.setup!
        assert_equal $stdout, Padrino.logger.log
      end

      it 'should use StringIO as default for test' do
        assert_instance_of StringIO, Padrino.logger.log
      end

      it 'should use a custom stream' do
        my_stream = StringIO.new
        Padrino::Logger::Config[:test][:stream] = my_stream
        Padrino::Logger.setup!
        assert_equal my_stream, Padrino.logger.log
      end

      it 'should use a custom file path' do
        tempfile = Tempfile.new('app.txt')
        path = tempfile.path
        tempfile.unlink
        Padrino::Logger::Config[:test][:stream] = :to_file
        Padrino::Logger::Config[:test][:log_path] = path
        Padrino::Logger.setup!
        assert_file_exists path
        File.unlink(path)
      end

      it 'should use a custom log directory' do
        tmpdir = Dir.mktmpdir
        Padrino::Logger::Config[:test][:stream] = :to_file
        Padrino::Logger::Config[:test][:log_path] = tmpdir
        Padrino::Logger.setup!
        log_path = File.join(tmpdir, 'test.log')
        assert_file_exists log_path
        File.unlink(log_path)
        Dir.rmdir(tmpdir)
      end
    end

    it 'should log something' do
      setup_logger(log_level: :error)
      @logger.error 'You log this error?'
      assert_match(/You log this error?/, @log.string)
      @logger.debug "You don't log this error!"
      refute_match(/You don't log this error!/, @log.string)
      @logger << 'Yep this can be logged'
      assert_match(/Yep this can be logged/, @log.string)
    end

    it 'should not mutate the message passed to #<<' do
      setup_logger(log_level: :error)
      message = +'not mutated'
      @logger << message
      assert_equal 'not mutated', message
      assert_match(/not mutated\n/, @log.string)
    end

    it 'should not mutate or choke on a frozen message that already ends in a newline' do
      setup_logger(log_level: :error, sanitize_encoding: 'windows-1251')
      message = "ends in newline\n".b.freeze
      unfrozen = "unfrozen\n".b
      @logger << message
      @logger << unfrozen
      @logger << 'still logging'
      assert_equal Encoding::BINARY, unfrozen.encoding
      assert_match(/ends in newline\n/, @log.string)
      assert_match(/still logging\n/, @log.string)
    end

    it 'should respond to #write for Rack::CommonLogger' do
      setup_logger(log_level: :error)
      @logger.error 'Error message'
      assert_match(/Error message/, @log.string)
      @logger << 'logged anyways'
      assert_match(/logged anyways/, @log.string)
      @logger.write 'log via alias'
      assert_match(/log via alias/, @log.string)
    end

    it 'should give threads that log for the first time the same mutex' do
      logger_class = Class.new(Padrino::Logger)
      release = Queue.new
      new_mutex = Mutex.method(:new)
      # Holds every thread that builds a Mutex until both threads have started, so that
      # each one would build its own if the mutex were built on first use.
      held_new = lambda do |*_args|
        release.pop
        new_mutex.call
      end
      mutexes = Mutex.stub(:new, held_new) do
        threads = Array.new(2) { Thread.new { logger_class.mutex } }
        Thread.pass until threads.all?(&:stop?)
        threads.size.times { release << true }
        threads.map(&:value)
      end
      assert_same mutexes[0], mutexes[1]
      assert_instance_of Thread::Mutex, mutexes[0]
    end

    it 'should give a logger subclass its own mutex when its parent overrides inherited' do
      parent = Class.new(Padrino::Logger) { def self.inherited(_subclass); end }
      child = Class.new(parent)
      assert_instance_of Thread::Mutex, child.mutex
      refute_same parent.mutex, child.mutex
      stream = StringIO.new
      child.new(log_level: :debug, stream: stream, colorize_logging: false) << 'logged'
      assert_match(/logged/, stream.string)
    end

    it 'should not warn when a logger class builds its mutex' do
      verbose = $VERBOSE
      $VERBOSE = true
      _, err = capture_io { Class.new(Padrino::Logger).mutex }
      assert_empty err
    ensure
      $VERBOSE = verbose
    end

    it 'should not warn about an empty datetime format' do
      setup_logger(log_level: :error, colorize_logging: false, format_datetime: '')
      verbose = $VERBOSE
      begin
        $VERBOSE = true
        _, err = capture_io { @logger.error 'no timestamp' }
      ensure
        $VERBOSE = verbose
      end
      assert_equal "  ERROR -  no timestamp\n", @log.string
      assert_empty err
    end

    it 'should not blow up on mixed or broken encodings' do
      setup_logger(log_level: :error, auto_flush: false)
      binary_data = "\xD0".b
      utf8_data = 'фыв'
      @logger.error binary_data
      @logger.error utf8_data
      @logger.flush
      assert_includes @log.string, utf8_data
      assert_includes @log.string.force_encoding('BINARY'), binary_data
    end

    it 'should sanitize mixed or broken encodings if said so' do
      encoding = 'windows-1251'
      setup_logger(log_level: :error, auto_flush: false, sanitize_encoding: encoding)
      @log.string.encode! encoding
      binary_data = "\xD0".b
      utf8_data = 'фыв'
      @logger.error binary_data
      @logger.error utf8_data
      @logger.flush
      assert_match(/\.*фыв/m, @log.string.encode('UTF-8'))
    end

    it 'should log an application' do
      mock_app do
        enable :logging
        get('/') { 'Foo' }
      end
      get '/'
      assert_equal 'Foo', body
      assert_match(/GET/, Padrino.logger.log.string)
    end

    it 'should log an application\'s status code' do
      mock_app do
        enable :logging
        get('/') { 'Foo' }
      end
      get '/'
      assert_match(/\e\[1;9m200\e\[0m OK/, Padrino.logger.log.string)
    end

    describe 'static asset logging' do
      it 'should not log static assets by default' do
        mock_app do
          enable :logging
          get('/images/something.png') { env['sinatra.static_file'] = '/public/images/something.png'; 'Foo' }
        end
        get '/images/something.png'
        assert_equal 'Foo', body
        assert_match '', Padrino.logger.log.string
      end

      it 'should allow turning on static assets logging' do
        Padrino.logger.instance_eval { @log_static = true }
        mock_app do
          enable :logging
          get('/images/something.png') { env['sinatra.static_file'] = '/public/images/something.png'; 'Foo' }
        end
        get '/images/something.png'
        assert_equal 'Foo', body
        assert_match(/GET/, Padrino.logger.log.string)
        Padrino.logger.instance_eval { @log_static = false }
      end
    end

    describe 'health-check requests logging' do
      def access_to_mock_app
        mock_app do
          enable :logging
          get('/') { 'Foo' }
        end
        get '/'
      end

      it 'should output under debug level' do
        Padrino.logger.instance_eval { @level = Padrino::Logger::Levels[:debug] }
        access_to_mock_app
        assert_match(/\e\[0;36m  DEBUG\e\[0m/, Padrino.logger.log.string)

        Padrino.logger.instance_eval { @level = Padrino::Logger::Levels[:devel] }
        access_to_mock_app
        assert_match(/\e\[0;36m  DEBUG\e\[0m/, Padrino.logger.log.string)
      end

      it 'should not output over debug level' do
        Padrino.logger.instance_eval { @level = Padrino::Logger::Levels[:info] }
        access_to_mock_app
        assert_equal '', Padrino.logger.log.string

        Padrino.logger.instance_eval { @level = Padrino::Logger::Levels[:error] }
        access_to_mock_app
        assert_equal '', Padrino.logger.log.string
      end
    end
  end
end

describe 'Padrino::Logger used as a Ruby Logger' do
  def logger_for(level = :debug, options = {})
    @log = StringIO.new
    logger_class = options.delete(:class) || Padrino::Logger
    logger_class.new({ log_level: level, stream: @log, colorize_logging: false, format_datetime: '' }.merge(options))
  end

  it 'should log the result of a block, after the progname if there is one' do
    logger = logger_for
    logger.warn { 'from a block' }
    logger.error('gem') { 'with a progname' }
    logger.debug(nil) { 'with a nil progname' }
    logger.unknown { 'any level' }
    assert_equal "   WARN -  from a block\n  ERROR -  gem: with a progname\n  DEBUG -  with a nil progname\nUNKNOWN -  any level\n", @log.string
  end

  it 'should not call the block of a message it does not log' do
    logger = logger_for(:warn)
    %i[info debug devel].each { |level| logger.public_send(level) { flunk "called for #{level}" } }
    logger.add(::Logger::INFO) { flunk 'called by add' }
    assert_empty @log.string
  end

  it 'should format what #add and #log are given and check its level' do
    logger = logger_for(:warn)
    logger.add(::Logger::DEBUG, 'too low')
    logger.add(::Logger::WARN, 'message')
    logger.log(::Logger::ERROR) { 'block' }
    logger.add(::Logger::FATAL, nil, 'progname only')
    logger.add(::Logger::WARN, 'message', 'progname')
    logger.add(nil, 'no severity')
    logger.add(:error, 'by name')
    logger.add('INFO', 'too low by name')
    assert_equal ['   WARN -  message', '  ERROR -  block', '  FATAL -  progname only', '   WARN -  progname: message',
                  'UNKNOWN -  no severity', '  ERROR -  by name'], @log.string.lines.map(&:chomp)
  end

  it 'should return its stream from #log without arguments' do
    logger = logger_for
    assert_same @log, logger.log
  end

  it 'should check the level in #push and #bench' do
    logger = logger_for(:warn)
    logger.push('too low', :info)
    logger.bench('GET', Time.now, '/too-low')
    logger.info(:get, Time.now, '/too-low')
    logger.push('pushed', :warn)
    logger.error(:get, Time.now, '/error')
    assert_match(%r{\A   WARN -  pushed\n  ERROR -  GET \(\d\.\d{4}s\) /error\n\z}, @log.string)
  end

  it 'should log what is pushed with a level of any other name' do
    Padrino::Logger::Levels[:audit] = 4
    logger = logger_for(:fatal)
    logger.push('own level', :audit)
    logger.push('not a level', :notice)
    logger.push('no level')
    logger.push('a string', 'fatal')
    logger.push('too low', 'warn')
    logger.colorize!
    logger.push('in color', :notice)
    assert_equal "  AUDIT -  own level\n NOTICE -  not a level\nUNKNOWN -  no level\n  FATAL -  a string\n" \
                 "\e[0;37m NOTICE\e[0m - \e[0;33m\e[0m in color\n", @log.string
  ensure
    Padrino::Logger::Levels.delete(:audit)
  end

  it 'should return true whether it logs the message or not' do
    logger = logger_for(:warn)
    results = [logger.warn('a'), logger.info('b'), logger.devel('c'), logger.add(::Logger::WARN, 'd'), logger.add(::Logger::INFO, 'e')]
    assert_equal [true], results.uniq
  end

  it 'should take a level as a symbol, a string or a number' do
    logger = logger_for
    { info: 1, 'warn' => 2, 'ERROR' => 3, ::Logger::DEBUG => 0, devel: -1, unknown: 5 }.each do |level, number|
      logger.level = level
      assert_equal number, logger.level
      assert_equal number, logger_for(level).level
    end
    assert_equal 0, logger_for(nil).level
  end

  it 'should refuse a level it does not know and keep the one it has' do
    logger = logger_for(:info)
    assert_raises(ArgumentError) { logger.level = :verbose }
    assert_raises(ArgumentError) { logger.level = nil }
    assert_equal 1, logger.level
    assert_raises(ArgumentError) { logger_for(:verbose) }
  end

  it 'should hand a formatter the message as it was given' do
    logger = logger_for
    calls = []
    logger.formatter = lambda do |severity, time, progname, message|
      calls << [severity, time.class, progname, message]
      "formatted\n"
    end
    logger.info(user: 1)
    logger.warn('gem') { :block }
    logger.add(::Logger::ERROR, %w[a b])
    logger.devel 'below the level'
    logger.level = :devel
    logger.devel 'padrino'
    assert_equal [['INFO', Time, nil, { user: 1 }], ['WARN', Time, 'gem', :block], ['ERROR', Time, nil, %w[a b]],
                  ['DEVEL', Time, nil, 'padrino']], calls
    assert_equal "formatted\n" * 4, @log.string
    logger.formatter = nil
    logger.info 'as before'
    assert_match(/^   INFO -  as before\n\z/, @log.string)
  end

  it 'should write what a formatter returns as a string, and nothing for nil or an empty one' do
    logger = logger_for
    logger.formatter = proc { |_, _, _, message| message }
    logger.info 'one'
    logger.info nil
    logger.info ''
    logger.info :two
    assert_equal "one\ntwo\n", @log.string
  end

  it 'should give the message to an add of its own that takes two arguments, with a formatter' do
    logger = logger_for(:debug, class: Class.new(Padrino::Logger) { def add(level, message = nil); super(level, "own #{message}"); end })
    logger.formatter = proc { |_, _, _, message| message }
    logger.info 'one'
    logger.info { 'two' }
    assert_equal "own one\nown two\n", @log.string
  end

  # As ActiveSupport::TaggedLogging does.
  it 'should not call the flush a module adds after every line, only the one of its class' do
    logger = logger_for(:debug, class: Class.new(Padrino::Logger) { def flush; super; @log.write('|'); end })
    logger.extend(Module.new { def flush; raise 'called'; end })
    logger.info 'one'
    assert_equal "   INFO -  one\n|", @log.string
  end

  it 'should not call a level= of its own before it is complete' do
    logger = logger_for(:debug, class: Class.new(Padrino::Logger) { def level=(value); super; info "level #{value}"; end })
    logger.level = :info
    assert_equal "   INFO -  level info\n", @log.string
  end

  it 'should have another level for a block, in its thread only' do
    logger = logger_for(:warn)
    result = logger.with_level(:debug) do
      logger.debug 'one'
      logger.with_level(::Logger::ERROR) { logger.warn 'inner' }
      Thread.new { logger.info 'other thread' }.join
      logger.info 'two'
      :result
    end
    logger.info 'after'
    assert_raises(ArgumentError) { logger.with_level(:verbose) { flunk } }
    assert_raises(RuntimeError) { logger.with_level(:debug) { raise 'stop' } }
    logger.info 'after an error'
    assert_equal :result, result
    assert_equal "  DEBUG -  one\n   INFO -  two\n", @log.string
  end

  it 'should use its progname and datetime_format' do
    logger = logger_for
    logger.progname = 'worker'
    logger.datetime_format = 'at'
    logger.info 'message'
    assert_equal 'at', logger.datetime_format
    logger.datetime_format = nil
    logger.info 'no time'
    assert_equal "   INFO - at worker: message\n   INFO -  worker: no time\n", @log.string
  end

  it 'should add the source location to a message from a block' do
    logger = logger_for(:debug, source_location: true)
    Padrino.stub(:root, ->(*args) { File.join(File.expand_path('.'), *args) }) { logger.info('gem') { 'located' } }
    assert_match(%r{INFO -  \[test/test_logger\.rb:\d+\] gem: located\n}, @log.string)
  end

  it 'should log a message with broken characters' do
    logger = logger_for
    logger.info "caf\u00E9 \xFF"
    logger.add(::Logger::INFO, "\xFF")
    assert_equal "   INFO -  caf\u00E9 \uFFFD\n   INFO -  \uFFFD\n", @log.string
  end

  it 'should put the items of an array together' do
    logger_for.info(['one ', ['two']])
    assert_equal "   INFO -  one two\n", @log.string
  end

  it 'should let a copy have its own settings' do
    logger = logger_for
    copy = logger.dup
    copy.level = :error
    copy.progname = 'copy'
    copy.define_singleton_method(:format) { |message, level| "#{level} #{message}" }
    copy.warn 'too low'
    copy.error { 'copied' }
    logger.debug 'original'
    assert_equal "error copy: copied\n  DEBUG -  original\n", @log.string
  end

  it 'should log from a subclass that sets itself up' do
    logger_class = Class.new(Padrino::Logger) do
      def initialize(options) # rubocop:disable Lint/MissingSuper
        @log = options[:stream]
        @level = 0
        @buffer = []
        @format_message = '%s%s%s'
        @format_datetime = ''
      end

      def flush
        @buffer.each { |line| @log.write(line) }
        @buffer.clear
      end
    end
    logger = logger_for(:debug, class: logger_class)
    logger.info { 'logged' }
    logger.flush
    assert_equal "   INFOlogged\n", @log.string
  end

  it 'should give an overridden #add the level number and the message, and format what it passes on' do
    logger_class = Class.new(Padrino::Logger) do
      def add(level, message = nil)
        super(level, message.sub('secret', "*** at #{level}"))
      end
    end
    logger = logger_for(:debug, class: logger_class)
    logger.info 'secret'
    logger.warn('gem') { 'secret' }
    assert_equal "   INFO -  *** at 1\n   WARN -  gem: *** at 2\n", @log.string
  end
end

describe 'PADRINO_LOG_LEVEL' do
  # The variable is read when Padrino loads, so each case needs a process.
  def configured(value, environment)
    script = <<~'RUBY'
      require 'padrino-core'
      Padrino::Logger::Config[:production][:stream] = $stderr
      Padrino::Logger::Config[:staging] = { log_level: :error, stream: $stderr }
      Padrino::Logger::Config[:fatal] = { log_level: :info, stream: $stderr }
      Padrino.logger.fatal 'on stderr'
      puts [Padrino.logger.level, Padrino::Logger::Config[:production][:log_level]].join(' ')
    RUBY
    env = { 'RACK_ENV' => environment, 'PADRINO_LOG_LEVEL' => value, 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-I', File.expand_path('../lib', __dir__), '-e', script)
    assert status.success?, err
    [out.lines.last.chomp, err.include?('on stderr'), err[/No logging configuration.*/]]
  end

  it 'should set the level and keep the other settings of the environment' do
    assert_equal ['1 warn', true, nil], configured('info', 'production')
    assert_equal ['-1 warn', false, nil], configured('DEVEL', 'test')
  end

  it 'should use the settings of the environment it names, even one named like a level' do
    assert_equal ['3 warn', true, nil], configured('staging', 'test')
    assert_equal ['0 warn', false, nil], configured('test', 'production')
    assert_equal ['1 warn', true, nil], configured('fatal', 'test')
  end

  it 'should warn about a name that is neither' do
    assert_equal ['2 warn', true, 'No logging configuration for :verbose found, falling back to :production'], configured('verbose', 'test')
  end
end

describe 'alternate logger' do
  class FancyLogger
    attr_accessor :level, :log

    def initialize(buf)
      self.log = buf
      self.level = 0
    end

    def add(level, text)
      self.log << text
    end
  end

  before do
    @save_logger = Padrino.logger
    @log = StringIO.new
    new_logger = FancyLogger.new(@log)
    new_logger.extend(Padrino::Logger::Extensions)
    capture_io { Padrino.logger = new_logger }
  end

  after do
    Padrino.logger = @save_logger
  end

  it 'should annotate the logger to support additional Padrino fancyness' do
    Padrino.logger.debug('Debug message')
    assert_match(/Debug message/, @log.string)
    Padrino.logger.exception(Exception.new('scary message'))
    assert_match(/Exception - scary message/, @log.string)
  end

  it 'should give #add a level and a text, whatever a library passes' do
    Padrino.logger.stub(:add, ->(*args) { @log << args.inspect }) do
      Padrino.logger.warn { 'block' }
      Padrino.logger.warn('gem') { 'block' }
      Padrino.logger.debug(nil) { 'block' }
      Padrino.logger.unknown 1
    end
    assert_equal '[2, "block"][2, "gem: block"][0, "block"][5, "1"]', @log.string
  end

  it 'should colorize log output after colorize! is called' do
    Padrino.logger.colorize!

    mock_app do
      enable :logging
      get('/') { 'Foo' }
    end
    get '/'

    assert_match(/\e\[1;9m200\e\[0m OK/, @log.string)
  end
end

describe 'binary logger' do
  before do
    @save_logger = Padrino.logger
    @log = StringIO.new
    new_logger = Logger.new(@log)
    new_logger.formatter = proc { |_, _, _, message| message.size.to_s }
    capture_io { Padrino.logger = new_logger }
  end

  after do
    Padrino.logger = @save_logger
  end

  it 'should not convert parameters to strings before formatting' do
    logger.info({ a: 2 })
    assert_equal '1', @log.string
  end
end

describe 'stdlib logger without Padrino::Logger::Extensions' do
  before do
    @save_logger = Padrino.logger
    @log = StringIO.new
    new_logger = Logger.new(@log)
    new_logger.formatter = proc { |_, _, _, message| "#{message}\n" }
    capture_io { Padrino.logger = new_logger }
  end

  after do
    Padrino.logger = @save_logger
  end

  it 'should accept devel messages without logging them' do
    Padrino.logger.devel('Devel message')
    Padrino.logger.devel(:setup, Time.now, 'Devel bench')
    assert_equal '', @log.string
    refute_predicate Padrino.logger, :devel?
  end

  it 'should log an exception' do
    Padrino.logger.exception(Exception.new('scary message'))
    assert_match(/Exception - scary message/, @log.string)
  end

  it 'should log a benchmarked action' do
    Padrino.logger.bench('GET', Time.now, '/blog')
    assert_match(%r{GET \(\d+\.\d+s\) /blog}, @log.string)
  end

  it 'should log requests' do
    mock_app do
      enable :logging
      get('/') { 'Foo' }
    end
    get '/'

    assert_equal 200, status
    assert_match(%r{GET \(\d+\.\d+s\) / - 200 OK}, @log.string)
  end

  it 'should warn about a frozen logger instead of raising' do
    frozen = Logger.new(@log).freeze
    _, err = capture_io { Padrino.logger = frozen }
    assert_match(/frozen and lacks .*devel/, err)
    assert_same frozen, Padrino.logger
  end

  it 'should keep the methods a logger already defines' do
    custom = Class.new(Logger) { define_method(:exception) { |*| add(Logger::ERROR, 'custom exception') } }.new(@log)
    custom.formatter = proc { |_, _, _, message| message }
    capture_io { Padrino.logger = custom }
    Padrino.logger.exception(Exception.new('scary message'))
    assert_equal 'custom exception', @log.string
  end

  it 'should use Padrino formatting when the logger is extended after being assigned' do
    Padrino.logger.extend(Padrino::Logger::Extensions)
    Padrino.logger.colorize!
    Padrino.logger.bench('GET', Time.now, '/blog')
    assert_match(/\e\[0;33m +GET\e\[0m/, @log.string)
  end

  it 'should add a public fallback when the logger only has a private one' do
    custom = Class.new(Logger) do
      def bench(*)
        raise 'private bench called'
      end
      private :bench
    end.new(@log)
    custom.formatter = proc { |_, _, _, message| "#{message}\n" }
    capture_io { Padrino.logger = custom }
    Padrino.logger.bench('GET', Time.now, '/blog')
    assert_match(%r{GET \(\d+\.\d+s\) /blog}, @log.string)
  end

  it 'should not warn when the logger is reset to the default' do
    _, err = capture_io { Padrino.logger = nil }
    assert_empty err
  end
end

describe 'alternate logger: stdlib logger' do
  before do
    @log = StringIO.new
    @save_logger = Padrino.logger
    new_logger = Logger.new(@log)
    new_logger.extend(Padrino::Logger::Extensions)
    capture_io { Padrino.logger = new_logger }
  end

  after do
    Padrino.logger = @save_logger
  end

  it 'should annotate the logger to support additional Padrino fancyness' do
    Padrino.logger.debug('Debug message')
    assert_match(/Debug message/, @log.string)
  end

  it 'should colorize log output after colorize! is called' do
    Padrino.logger.colorize!

    mock_app do
      enable :logging
      get('/') { 'Foo' }
    end
    get '/'

    assert_match(/\e\[1;9m200\e\[0m OK/, @log.string)
  end
end

describe 'Ruby logger with Padrino::Logger::Extensions' do
  it 'should get the message as text and log blocks' do
    log = StringIO.new
    logger = Logger.new(log, formatter: proc { |severity, _, _, message| "#{severity} #{message.inspect}\n" })
    logger.extend(Padrino::Logger::Extensions)
    logger.error RuntimeError.new('scary message')
    logger.info ['a', :b]
    logger.info nil
    logger.warn('gem') { 'block' }
    logger.level = :info
    logger.debug { flunk 'called below the level' }
    assert_equal %(ERROR "scary message"\nINFO "ab"\nINFO ""\nWARN "gem: block"\n), log.string
  end
end

describe 'options :colorize_logging' do
  def access_to_mock_app
    mock_app do
      enable :logging
      get('/') { 'Foo' }
    end
    get '/'
  end

  before do
    @save_config = Padrino::Logger::Config[:test].dup
  end

  after do
    Padrino::Logger::Config[:test] = @save_config
    Padrino::Logger.setup!
  end

  describe 'default' do
    before do
      Padrino::Logger::Config[:test][:colorize_logging] = true
      Padrino::Logger.setup!
    end

    it 'should use colorize logging' do
      Padrino::Logger.setup!

      access_to_mock_app
      assert_match(/\e\[1;9m200\e\[0m OK/, Padrino.logger.log.string)
    end
  end

  describe 'set value is false' do
    before do
      Padrino::Logger::Config[:test][:colorize_logging] = false
      Padrino::Logger.setup!
    end

    it 'should not use colorize logging' do
      access_to_mock_app
      assert_match(/200 OK/, Padrino.logger.log.string)
    end
  end

  it 'should colorize each level, a request and an exception' do
    # A new process, so nothing another test loaded can provide the colors.
    script = <<~'RUBY'
      require 'padrino-core'
      log = StringIO.new
      Padrino.logger = Padrino::Logger.new(log_level: :devel, stream: log, colorize_logging: true)
      %i[fatal error warn info debug devel].each { |level| Padrino.logger.public_send(level, level) }
      Padrino.logger.bench 'GET', Time.now, '/bench'
      Padrino.logger.exception RuntimeError.new('boom')
      app = Sinatra.new(Padrino::Application) { get('/') { 'Foo' } }
      Rack::MockRequest.new(Padrino::Logger::Rack.new(app, '/')).get('/')
      print log.string.include?("\e[1;31m  FATAL\e[0m") && log.string.include?("\e[1;9m200\e[0m OK")
    RUBY
    env = { 'RACK_ENV' => 'test', 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-I', File.expand_path('../lib', __dir__), '-e', script)
    assert status.success?, err
    assert_equal 'true', out.lines.last
  end
end

describe 'options :source_location' do
  before do
    Padrino::Logger::Config[:test][:source_location] = true
    Padrino::Logger.setup!
  end

  def stub_root(base_path = File.expand_path('.'), &block)
    callable = proc { |*args| File.join(base_path, *args) }
    Padrino.stub(:root, callable, &block)
  end

  it 'should output source_location if :source_location is set to true' do
    stub_root { Padrino.logger.debug('hello world') }
    assert_match(%r{\[test/test_logger\.rb:\d+\] hello world}, Padrino.logger.log.string)
  end

  it 'should output source_location from Ruby 3.4 style backtraces' do
    stub_message = "test/test_logger.rb:269:in 'Kernel#test'"
    Padrino::Logger.logger.stub(:caller, [stub_message]) { stub_root { Padrino.logger.debug('hello new format') } }
    assert_match(%r{\[test/test_logger\.rb:269\] hello new format}, Padrino.logger.log.string)
  end

  it 'should log without source_location from code that has no file' do
    ['(irb):1:in `<main>\'', "(eval at #{__FILE__}:1):1:in 'block'", "-e:1:in '<main>'"].each do |stub_message|
      Padrino::Logger.logger.stub(:caller, [stub_message]) { stub_root { Padrino.logger.debug('hello console') } }
    end
    assert_equal 3, Padrino.logger.log.string.scan('hello console').size
    refute_match(/\] hello console/, Padrino.logger.log.string)
  end

  it 'should output source_location if file path is relative' do
    stub_message = "test/test_logger.rb:269:in `test'"
    Padrino::Logger.logger.stub(:caller, [stub_message]) { stub_root { Padrino.logger.debug('hello relative path') } }
    assert_match(%r{\[test/test_logger\.rb:269\] hello relative path}, Padrino.logger.log.string)
  end

  it 'should not output source_location if :source_location is set to false' do
    Padrino::Logger::Config[:test][:source_location] = false
    Padrino::Logger.setup!
    Padrino::Logger.logger.stub(:caller, ['(irb):1:in `<main>\'']) { stub_root { Padrino.logger.debug('hello irb') } }
    assert_match(/hello irb/, Padrino.logger.log.string)
    stub_root { Padrino.logger.debug('hello world') }
    assert_match(/hello world/, Padrino.logger.log.string)
    refute_match(/\[.+?\] hello world/, Padrino.logger.log.string)
  end

  it 'should not output source_location unless file path is not started with Padrino.root' do
    stub_root('/unknown/path/') { Padrino.logger.debug('hello boy') }
    assert_match(/hello boy/, Padrino.logger.log.string)
    refute_match(/\[.+?\] hello boy/, Padrino.logger.log.string)
  end

  it 'should not output source_location if source file path is started with Padrino.root + vendor' do
    base_path = File.expand_path("#{__dir__}/fixtures/")
    stub_message = "#{File.expand_path("#{__dir__}/fixtures/vendor/logger.rb")}:291:in `test'"
    Padrino::Logger.logger.stub(:caller, [stub_message]) { stub_root(base_path) { Padrino.logger.debug('hello vendor') } }
    assert_match(/hello vendor/, Padrino.logger.log.string)
    refute_match(/\[.+?\] hello vendor/, Padrino.logger.log.string)
  end
end

describe 'Kernel#logger visibility' do
  it 'should keep bare logger working without a receiver' do
    holder = Class.new { def fetch; logger; end }.new
    assert_same Padrino.logger, logger
    assert_same Padrino.logger, holder.fetch
    assert_equal 'method', defined?(logger)
  end

  it 'should be private on objects without their own logger method' do
    obj = Object.new
    refute_respond_to obj, :logger
    assert_includes obj.private_methods, :logger
    assert_raises(NoMethodError) { obj.logger }
  end

  it 'should be public on an app class, as extensions call it when they are registered' do
    registered_with = nil
    extension = Module.new do
      define_singleton_method(:registered) { |app| registered_with = app.logger }
    end
    mock_app { register extension }

    assert_same Padrino.logger, registered_with
    assert_same Padrino.logger, @app.logger
    assert_same Padrino.logger, @app.new!.settings.logger
  end

  it 'should pick up a logger set on Sinatra::Base, a parent app, or a module registered on Padrino::Application' do
    custom = Padrino::Logger.new(stream: StringIO.new)

    begin
      Sinatra::Base.set :logger, custom
      app = Class.new(Padrino::Application)
      assert_same custom, app.logger
      assert_same custom, app.new!.settings.logger
      assert_same Padrino.logger, app.new!.logger
    ensure
      %i[logger logger= logger?].each do |method_name|
        Sinatra::Base.singleton_class.send(:remove_method, method_name) if Sinatra::Base.singleton_class.method_defined?(method_name, false)
      end
    end

    parent = Class.new(Padrino::Application) { set :logger, custom }
    child = Class.new(parent)
    assert_same custom, child.logger
    assert_same custom, child.new!.settings.logger
    assert_same Padrino.logger, child.new!.logger

    mod = Module.new { define_method(:logger) { custom } }
    begin
      Padrino::Application.register mod
      app = Class.new(Padrino::Application)
      assert_same custom, app.logger
      assert_same custom, app.new!.settings.logger
      assert_same Padrino.logger, app.new!.logger
    ensure
      # The module stays in the ancestors, so take its method away.
      mod.send(:remove_method, :logger)
      Padrino::Application.instance_variable_get(:@extensions).delete(mod)
    end
  end

  it 'should let obj.logger reach method_missing on objects that define it' do
    cfg = Padrino::Configuration::Config.new
    refute_respond_to cfg, :logger
    assert_nil cfg.logger
    cfg.logger = :custom
    assert_equal :custom, cfg.logger
    assert_respond_to cfg, :logger

    proxy = Class.new do
      def method_missing(name, *)
        name == :logger ? :from_method_missing : super
      end

      def respond_to_missing?(name, include_private = false)
        name == :logger || super
      end
    end.new
    assert_equal :from_method_missing, proxy.logger
  end

  it 'should keep Padrino.logger, Padrino::Logger.logger, and Padrino::Application#logger public' do
    assert_respond_to Padrino, :logger
    assert_same Padrino.logger, Padrino::Logger.logger
    mock_app
    instance = @app.new!
    assert_respond_to instance, :logger
    assert_same Padrino.logger, instance.logger
  end
end
