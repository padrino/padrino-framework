require_relative 'helper'
require 'open3'
require 'tmpdir'

describe 'ActiveRecord tasks' do
  def setup
    skip 'activerecord is only bundled on MRI' if RUBY_ENGINE == 'jruby'
    @root = Dir.mktmpdir
    FileUtils.mkdir_p(File.join(@root, 'config'))
    FileUtils.mkdir_p(File.join(@root, 'db', 'migrate'))
    File.write(File.join(@root, 'Rakefile'), <<~RUBY)
      require 'padrino-core/cli/rake'
      PadrinoTasks.use(:activerecord)
      PadrinoTasks.init
    RUBY
    File.write(File.join(@root, 'config', 'boot.rb'), <<~RUBY)
      require 'padrino-core'
      require 'active_record'
      ActiveRecord::Base.configurations = { development: { adapter: 'sqlite3', database: Padrino.root('db', 'development.db') } }
      ActiveRecord::Base.establish_connection(:development)
    RUBY
    File.write(File.join(@root, 'db', 'migrate', '001_create_widgets.rb'), <<~RUBY)
      class CreateWidgets < ActiveRecord::Migration[ActiveRecord::Migration.current_version]
        def change
          create_table(:widgets) { |t| t.string :name }
        end
      end
    RUBY
  end

  def teardown
    FileUtils.rm_rf(@root) if @root
  end

  def run_rake(*args)
    libs = %w[padrino-core padrino-gen].flat_map { |name| ['-I', File.expand_path("../../#{name}/lib", __dir__)] }
    env = { 'RACK_ENV' => 'development', 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
    Open3.capture3(env, RbConfig.ruby, *libs, '-e', 'require "rake"; Rake.application.run(ARGV)', *args, chdir: @root)
  end

  def rake(*args)
    out, err, status = run_rake(*args)
    assert status.success?, "rake #{args.join(' ')} failed:\n#{out}\n#{err}"
    [out, err]
  end

  def schema
    File.read(File.join(@root, 'db', 'schema.rb'))
  end

  def database
    File.join(@root, 'db', 'development.db')
  end

  def use_database(path)
    boot = File.join(@root, 'config', 'boot.rb')
    File.write(boot, File.read(boot).sub("Padrino.root('db', 'development.db')", path.inspect))
  end

  it 'should create the database with ar:create, and report it as existing the second time' do
    rake 'ar:create'
    assert File.exist?(database), 'ar:create did not create the database'
    _, err = rake 'ar:create'
    assert_includes err, "#{database} already exists"
  end

  it 'should create and migrate the database in one run, twice' do
    2.times { rake 'ar:create', 'ar:migrate' }
    assert_match(/create_table "widgets"/, schema)
  end

  describe 'when a task connects to other databases' do
    # Runs each task and says which database Active Record has after it, for an application that connects to +own+.
    def databases_after(tasks, own, extra = '')
      File.write(File.join(@root, 'config', 'boot.rb'), <<~RUBY)
        require 'padrino-core'
        require 'active_record'
        file = proc { |name| { adapter: 'sqlite3', database: Padrino.root('db', "\#{name}.db") } }
        ActiveRecord::Base.configurations = {
          development: { first: file['first'], second: file['second'] }, test: file['test'],
          production: { adapter: 'mysql2', host: 'db.example.com', database: 'live' }
        }
        #{"ActiveRecord::Base.establish_connection(#{own})" if own}
        #{extra}
      RUBY
      File.write(File.join(@root, 'Rakefile'), <<~RUBY)
        require 'padrino-core/cli/rake'
        PadrinoTasks.use(:activerecord)
        PadrinoTasks.init
        task walk: :skeleton do
          #{tasks.inspect}.each do |name|
            begin
              Rake::Task[name].invoke
            rescue StandardError => e
              puts "FAILED \#{name}: \#{e.message}"
            end
            puts "AFTER \#{name}: \#{File.basename(connection_in_use&.database || 'none')}"
          end
        end
      RUBY
      rake('walk').first.scan(/^(?:AFTER|FAILED) .*/)
    end

    it 'should give back the connection of the application' do
      tasks = %w[ar:create:all ar:create ar:drop ar:drop:all]
      { ':development' => 'first.db', ':second' => 'second.db', "file['own']" => 'own.db', nil => 'none' }.each do |own, database|
        assert_equal tasks.map { |task| "AFTER #{task}: #{database}" }, databases_after(tasks, own), own
      end
    end

    it 'should give it back when the task fails' do
      File.write(File.join(@root, 'blocker'), '')
      after = databases_after(%w[ar:create:all ar:create], ':second', <<~RUBY)
        ActiveRecord::Base.configurations = {
          development: { second: file['second'], broken: { adapter: 'sqlite3', database: Padrino.root('blocker', 'broken.db') } }
        }
        ActiveRecord::Base.establish_connection(:second)
      RUBY
      assert_equal 4, after.size, after.inspect
      assert_equal ['AFTER ar:create:all: second.db', 'AFTER ar:create: second.db'], after.grep(/AFTER/)
    end

    it 'should migrate a new database where the dropped one was open' do
      File.write(File.join(@root, 'Rakefile'), "task(open: :skeleton) { ActiveRecord::Base.connection.execute('SELECT 1') }\n", mode: 'a')
      rake 'ar:migrate'
      rake 'open', 'ar:drop', 'ar:migrate'
      # SQLite can still have the last writes in a file of their own.
      written = [database, "#{database}-wal"].select { |file| File.exist?(file) }.map { |file| File.binread(file) }.join
      assert written.include?('CREATE TABLE "widgets"'), 'the new database has no table'
    end
  end

  it 'should exit with an error when ar:create cannot create the database' do
    blocker = File.join(@root, 'blocker')
    File.write(blocker, '')
    use_database(File.join(blocker, 'development.db'))
    boot = File.join(@root, 'config', 'boot.rb')
    File.write(boot, File.read(boot).sub("adapter: 'sqlite3',", "adapter: 'sqlite3', password: 's3cret-pw',"))
    _, err, status = run_rake 'ar:create'
    refute status.success?, "ar:create succeeded:\n#{err}"
    assert_includes err, "Couldn't create database #{File.join(blocker, 'development.db')}"
    refute_includes err, 's3cret-pw'
  end

  it 'should drop a database that does not exist without an error' do
    rake 'ar:create'
    rake 'ar:drop'
    refute File.exist?(database)
    _, err = rake 'ar:drop'
    refute_includes err, "Couldn't drop"
  end

  it 'should exit with an error when ar:drop cannot drop the database' do
    FileUtils.mkdir_p(database)
    _, err, status = run_rake 'ar:drop'
    refute status.success?, "ar:drop succeeded:\n#{err}"
    assert_includes err, "Couldn't drop #{database}"
  end

  # A boot for a server adapter whose connections are faked: connecting to a database named in
  # +missing+ raises NoDatabaseError, and +probe_error+ is what verifying the app's connection raises.
  def fake_server_boot(adapter, missing:, probe_error: nil, create_error: nil, options: {})
    File.write(File.join(@root, 'config', 'boot.rb'), <<~RUBY)
      require 'padrino-core'
      require 'active_record'
      ActiveRecord::Base.configurations = { development: { adapter: #{adapter.inspect}, database: 'app_db' }.merge(#{options.inspect}) }
      $calls = []
      fake = Object.new
      fake.define_singleton_method(:verify!) do
        raise #{probe_error || 'ActiveRecord::NoDatabaseError'}, 'probe' if #{missing} || #{!probe_error.nil?}
      end
      fake.define_singleton_method(:drop_database) { |name| $calls << [:drop, name] }
      fake.define_singleton_method(:charset) { 'fake_charset' }
      fake.define_singleton_method(:encoding) { 'fake_charset' }
      fake.define_singleton_method(:collation) { 'fake_collation' }
      fake.define_singleton_method(:dump_schema_information) { '' }
      ActiveRecord::Tasks::DatabaseTasks.define_singleton_method(:structure_dump) do |config, file|
        $calls << [:structure_dump, config['adapter']]
        File.write(file, '')
      end
      fake.define_singleton_method(:create_database) do |name, *|
        #{create_error ? "raise #{create_error}, 'create'" : '$calls << [:create, name]'}
      end
      ActiveRecord::Base.define_singleton_method(:establish_connection) do |config = nil|
        db = config.is_a?(Hash) ? config[:database] : 'app_db'
        raise ActiveRecord::NoDatabaseError, 'missing' if #{missing} && db == 'app_db' && $verifying.nil? && !$calls.include?([:drop, db])
        $calls << [:connect, db]
      end
      ActiveRecord::Base.define_singleton_method(:connection) { fake }
      at_exit { $stdout.puts "CALLS \#{$calls.inspect}" }
    RUBY
  end

  it 'should drop a missing mysql database without connecting to it' do
    fake_server_boot('mysql2', missing: true)
    out, err = rake 'ar:drop'
    refute_includes err, "Couldn't drop"
    assert_includes out, '[:connect, nil], [:drop, "app_db"]'
  end

  it 'should drop and create a trilogy database over a connection to no database' do
    fake_server_boot('trilogy', missing: true)
    out, err = rake 'ar:drop'
    refute_includes err, "Couldn't drop"
    assert_includes out, '[:connect, nil], [:drop, "app_db"]'

    # The fake's database stays missing after the create, so the task's reconnect fails; the create is what counts.
    out, = run_rake 'ar:create'
    assert_includes out, '[:connect, nil], [:create, "app_db"]'
  end

  it 'should give back the connection of the application after connecting to a server' do
    { 'mysql2' => nil, 'postgresql' => 'postgres' }.each do |adapter, server_database|
      fake_server_boot(adapter, missing: false)
      File.write(File.join(@root, 'config', 'boot.rb'), <<~RUBY, mode: 'a')
        %i[connection_config connection_db_config].each do |name|
          ActiveRecord::Base.define_singleton_method(name) { { database: 'own_db' } }
        end
      RUBY
      %w[ar:drop ar:drop:all].each do |task|
        assert_includes rake(task).first, "[:connect, #{server_database.inspect}], [:drop, \"app_db\"], [:connect, \"own_db\"]]"
      end
      assert_includes rake('ar:charset').first, '[:connect, "app_db"], [:connect, "own_db"]]'
      assert_includes rake('ar:collation').first, '[:connect, "own_db"]]'
      File.write(File.join(@root, 'config', 'boot.rb'), <<~RUBY, mode: 'a')
        fake.define_singleton_method(:drop_database) { |_| raise ActiveRecord::StatementInvalid, 'in use' }
      RUBY
      out, _, status = run_rake 'ar:drop'
      refute status.success?
      assert_includes out, "[:connect, #{server_database.inspect}], [:connect, \"own_db\"]]"
    end
  end

  it 'should read the charset and collation of a trilogy database' do
    fake_server_boot('trilogy', missing: false)
    assert_includes rake('ar:charset').first, 'fake_charset'
    assert_includes rake('ar:collation').first, 'fake_collation'
  end

  it 'should dump the structure of a trilogy database' do
    fake_server_boot('trilogy', missing: false)
    assert_includes rake('ar:structure:dump').first, '[:structure_dump, "trilogy"]'
  end

  # A stand-in mysqldump that records its arguments and leaves the file the task renames.
  def recording_mysqldump
    bin = File.join(@root, 'bin')
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, 'mysqldump'), %(#!/bin/sh\necho "$@" > #{@root}/dump_arguments\n))
    File.chmod(0o755, File.join(bin, 'mysqldump'))
    original = ENV['PATH']
    ENV['PATH'] = "#{bin}#{File::PATH_SEPARATOR}#{original}"
    yield
    File.read(File.join(@root, 'dump_arguments'))
  ensure
    ENV['PATH'] = original
  end

  it 'should dump a trilogy database through the socket when both a host and a socket are set, as the app connects' do
    fake_server_boot('trilogy', missing: false, options: { host: 'db', socket: '/run/mysqld.sock' })
    arguments = recording_mysqldump { rake 'ar:dump' }
    assert_includes arguments, '--socket=/run/mysqld.sock'
    refute_includes arguments, '--host'
  end

  it 'should report why the connection failed when the database turns out to exist' do
    fake_server_boot('postgresql', missing: false, probe_error: 'ActiveRecord::ConnectionNotEstablished',
                                   create_error: 'ActiveRecord::DatabaseAlreadyExists')
    _, err, status = run_rake 'ar:create'
    refute status.success?
    assert_match(/rake aborted!\nActiveRecord::ConnectionNotEstablished: probe/, err)
  end

  it 'should dump the schema after ar:migrate' do
    rake 'ar:migrate'
    assert_match(/create_table "widgets"/, schema)
  end

  it 'should migrate a new project on a server database, which has no db directory yet' do
    FileUtils.rm_rf(File.join(@root, 'db'))
    File.write(File.join(@root, 'config', 'boot.rb'), File.read(File.join(@root, 'config', 'boot.rb')).sub("Padrino.root('db', 'development.db')", "Padrino.root('development.db')"))
    rake('ar:migrate')
    assert_includes schema, 'ActiveRecord::Schema'
  end

  it 'should dump the schema after ar:migrate:down and ar:migrate:up' do
    rake 'ar:migrate'
    rake 'ar:migrate:down', 'MIGRATION_VERSION=1'
    refute_match(/create_table "widgets"/, schema)
    rake 'ar:migrate:up', 'MIGRATION_VERSION=1'
    assert_match(/create_table "widgets"/, schema)
  end

  it 'should refuse VERSION=008 in ar:migrate and parse zero-padded MIGRATION_VERSION in base 10' do
    File.write(File.join(@root, 'db', 'migrate', '008_create_gadgets.rb'), <<~RUBY)
      class CreateGadgets < ActiveRecord::Migration[ActiveRecord::Migration.current_version]
        def change
          create_table(:gadgets) { |t| t.string :name }
        end
      end
    RUBY
    File.write(File.join(@root, 'db', 'migrate', '010_create_sprockets.rb'), <<~RUBY)
      class CreateSprockets < ActiveRecord::Migration[ActiveRecord::Migration.current_version]
        def change
          create_table(:sprockets) { |t| t.string :name }
        end
      end
    RUBY

    err = rake_failing('ar:migrate', 'VERSION=008')
    assert_includes err, 'Use MIGRATION_VERSION=008 instead.'
    refute File.exist?(File.join(@root, 'db', 'schema.rb'))

    rake 'ar:migrate', 'MIGRATION_VERSION=008'
    assert_match(/create_table "gadgets"/, schema)
    refute_match(/create_table "sprockets"/, schema)

    rake 'ar:migrate', 'MIGRATION_VERSION=010'
    assert_match(/create_table "sprockets"/, schema)
  end

  it 'should refuse VERSION before dropping the database in ar:migrate:reset' do
    rake 'ar:migrate'
    assert_match(/create_table "widgets"/, schema)

    err = rake_failing('ar:migrate:reset', 'VERSION=2')
    assert_includes err, 'Use MIGRATION_VERSION=2 instead.'

    out, _, status = run_rake 'ar:version'
    assert status.success?
    assert_includes out, 'Current version: 1'
  end

  it 'should drop, create and migrate the database in ar:migrate:reset, then run the steps a project adds' do
    File.write(File.join(@root, 'Rakefile'), <<~RUBY, mode: 'a')
      task count: :skeleton do
        puts "widgets: \#{ActiveRecord::Base.connection.select_value('SELECT COUNT(*) FROM widgets')}"
      end
      task insert: :skeleton do
        ActiveRecord::Base.connection.execute("INSERT INTO widgets (name) VALUES ('one')")
      end
      task 'ar:migrate:reset' => :insert
    RUBY
    rake 'ar:migrate'
    2.times { rake 'insert' }

    rake 'ar:migrate:reset'

    out, = rake 'count'
    assert_includes out, 'widgets: 1'
  end

  it 'should dump the schema after ar:rollback' do
    rake 'ar:migrate'
    rake 'ar:rollback'
    refute_match(/create_table "widgets"/, schema)
  end

  it 'should append the migrated versions to the structure dump' do
    rake 'ar:migrate'
    rake 'ar:structure:dump'
    structure = File.read(File.join(@root, 'db', 'development_structure.sql'))
    assert_match(/INSERT INTO "schema_migrations" \(version\) VALUES\s*\('1'\)/, structure)
  end

  it 'should dump the structure when there is no db directory yet' do
    skip_without_sqlite_cli
    File.write(File.join(@root, 'config', 'boot.rb'), File.read(File.join(@root, 'config', 'boot.rb')).sub("Padrino.root('db', 'development.db')", "Padrino.root('development.db')"))
    rake 'ar:migrate'
    FileUtils.rm_rf(File.join(@root, 'db'))
    rake 'ar:structure:dump'
    assert_file_exists File.join(@root, 'db', 'development_structure.sql')
  end

  def rake_failing(*args)
    libs = %w[padrino-core padrino-gen].flat_map { |name| ['-I', File.expand_path("../../#{name}/lib", __dir__)] }
    env = { 'RACK_ENV' => 'development', 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
    out, err, status = Open3.capture3(env, RbConfig.ruby, *libs, '-e', 'require "rake"; Rake.application.run(ARGV)', *args, chdir: @root)
    refute status.success?, "rake #{args.join(' ')} unexpectedly succeeded:\n#{out}"
    err
  end

  def skip_without_sqlite_cli
    skip 'sqlite3 CLI not on PATH' unless system('sqlite3 -version', out: File::NULL, err: File::NULL)
  end

  it 'should dump the data to tmp/<env>_dump.sql through db:dump' do
    skip_without_sqlite_cli
    rake 'ar:migrate'
    rake 'db:dump'
    dump = File.read(File.join(@root, 'tmp', 'development_dump.sql'))
    assert_match(/CREATE TABLE.*"widgets"/, dump)
    assert_match(/INSERT INTO "?schema_migrations"? VALUES\('1'\)/, dump)
  end

  it 'should pass the TLS settings of the config to the dump tool' do
    File.write(File.join(@root, 'config', 'boot.rb'), <<~RUBY)
      require 'padrino-core'
      require 'active_record'
      ActiveRecord::Base.configurations = { development: {
        adapter: 'postgresql', database: 'app', username: 'bob', sslmode: 'verify-full', sslrootcert: '/ca.pem'
      } }
    RUBY
    bin = File.join(@root, 'bin')
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, 'pg_dump'), <<~SH)
      #!/bin/sh
      for arg; do case "$arg" in --file=*) file="${arg#--file=}";; esac; done
      echo "$PGSSLMODE $PGSSLROOTCERT $*" > "$file"
    SH
    File.chmod(0o755, File.join(bin, 'pg_dump'))
    saved_path = ENV['PATH']
    ENV['PATH'] = "#{bin}#{File::PATH_SEPARATOR}#{saved_path}"
    rake 'ar:dump'
    assert_match(%r{\Averify-full /ca\.pem .*--username=bob app$}, File.read(File.join(@root, 'tmp', 'development_dump.sql')))
  ensure
    ENV['PATH'] = saved_path if saved_path
  end

  describe 'with two databases in one environment' do
    def setup
      super
      skip_without_sqlite_cli
      File.write(File.join(@root, 'config', 'boot.rb'), <<~RUBY)
        require 'padrino-core'
        require 'active_record'
        ActiveRecord::Base.configurations = { development: {
          primary: { adapter: 'sqlite3', database: Padrino.root('db', 'primary.db') },
          animals: { adapter: 'sqlite3', database: Padrino.root('db', 'animals.db') }
        } }
        ActiveRecord::Base.establish_connection(:development)
      RUBY
      %w[primary animals].each do |name|
        system('sqlite3', File.join(@root, 'db', "#{name}.db"), "CREATE TABLE #{name}_marker(id INTEGER);")
      end
    end

    it 'writes one file per database, named after the config' do
      rake 'ar:dump'
      assert_match(/primary_marker/, File.read(File.join(@root, 'tmp', 'development_primary_dump.sql')))
      assert_match(/animals_marker/, File.read(File.join(@root, 'tmp', 'development_animals_dump.sql')))
    end

    it 'refuses FILE= because the target is ambiguous' do
      err = rake_failing 'ar:dump', 'FILE=one.sql'
      assert_match(/FILE= is ambiguous/, err)
      refute File.exist?(File.join(@root, 'one.sql'))
    end
  end
end
