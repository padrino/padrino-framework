require_relative 'helper'
require 'json'
require 'open3'
require 'tmpdir'

describe 'Mongoid rake tasks' do
  def run_mongoid_task(fake_mongoid, models, task_name)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'mongoid.rb'), fake_mongoid)
      models.each do |path, body|
        FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
        File.write(File.join(dir, path), body)
      end
      tasks = File.expand_path('../lib/padrino-gen/padrino-tasks/mongoid.rb', __dir__)
      script = <<~RUBY
        require 'padrino-core/cli/rake'
        PadrinoTasks.use(:mongoid)
        task(:environment) { #{models.keys.inspect}.each { |file| require File.expand_path(file) } }
        load #{tasks.inspect}
        Rake::Task[#{task_name.inspect}].invoke
      RUBY
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      Open3.capture3(env, RbConfig.ruby, '-I', dir, '-e', script, chdir: dir)
    end
  end

  # Runs mi:create_indexes in a separate process against a stand-in for the
  # mongoid gem, from a project root holding the given model files.
  def run_create_indexes(fake_mongoid, models)
    run_mongoid_task(fake_mongoid, models, 'mi:create_indexes')
  end

  def model(name)
    <<~RUBY
      class #{name}
        include Mongoid::Document
        def self.embedded; false; end
        def self.create_indexes; puts 'GLOBBED #{name}'; end
      end
    RUBY
  end

  it 'should delegate to Mongoid::Tasks::Database when Mongoid provides it' do
    fake_mongoid = <<~RUBY
      module Mongoid
        VERSION = '9.1.1'
        module Document; end
        module Tasks
          module Database
            def self.create_indexes
              puts 'DELEGATED'
            end
          end
        end
      end
    RUBY
    out, err, status = run_create_indexes(fake_mongoid, 'app/models/account.rb' => model('Account'))
    assert status.success?, err
    assert_equal ['DELEGATED'], out.lines.map(&:strip).grep(/\A(DELEGATED|GLOBBED)\b/)
  end

  it 'should index the models found in app/models and models without Mongoid::Tasks::Database' do
    fake_mongoid = <<~RUBY
      module Mongoid
        VERSION = '3.1.7'
        module Document; end
      end
      # Stand-ins for the ActiveSupport inflections Mongoid loads.
      class String
        def classify; capitalize; end
        def constantize; Object.const_get(self); end
      end
    RUBY
    models = { 'app/models/account.rb' => model('Account'), 'models/user.rb' => model('User') }
    out, err, status = run_create_indexes(fake_mongoid, models)
    assert status.success?, err
    assert_equal ['GLOBBED User', 'GLOBBED Account'], out.lines.map(&:strip).grep(/\A(DELEGATED|GLOBBED)\b/)
  end

  def fake_mongoid9
    <<~'RUBY'
      require 'json'

      class String
        def classify; capitalize; end
        def constantize; Object.const_get(self); end
      end

      module BSON
        class ObjectId
          attr_reader :str

          def self.from_string(str)
            new(str)
          end

          def initialize(str)
            @str = str
          end

          def to_json(*args)
            "OID(#{@str})".to_json(*args)
          end
        end
      end

      module FakeMongo
        class Cursor
          def initialize(docs)
            @docs = docs
          end

          def sort(spec)
            raise "unexpected sort #{spec.inspect}" unless spec == { _id: 1 }
            self
          end

          def each(&block)
            @docs.each(&block)
          end
        end

        class Collection
          attr_reader :name, :client, :database

          def initialize(client, name, docs = [])
            @client = client
            @database = Struct.new(:name).new('demo_test')
            @name = name
            @docs = docs
          end

          def drop
            @client.log << ['drop', @name]
          end

          def find
            Cursor.new(@docs)
          end

          def insert_one(doc)
            @client.log << ['insert_one', @name, doc]
          end
        end

        class AdminClient
          def initialize(log)
            @log = log
          end

          def command(cmd)
            @log << ['command', cmd]
          end
        end

        class Client
          attr_reader :log

          def initialize
            @log = []
            @collections = {
              'posts' => Collection.new(self, 'posts', [
                { '_id' => '507f1f77bcf86cd799439011', 'title' => 'hello', 'refs' => ['507f1f77bcf86cd799439012'], 'nested' => { 'author_id' => '507f1f77bcf86cd799439013' } }
              ]),
              'system.indexes' => Collection.new(self, 'system.indexes')
            }
          end

          def collections
            @collections.values
          end

          def [](name)
            @collections[name] ||= Collection.new(self, name)
          end

          def use(db)
            raise "expected :admin, got #{db.inspect}" unless db == :admin
            AdminClient.new(@log)
          end
        end
      end

      module Mongoid
        VERSION = '9.1.1'
        module Document
          def self.included(base)
            base.define_singleton_method(:embedded) { false }
            base.define_singleton_method(:collection) { Struct.new(:name).new('posts') }
          end
        end

        def self.default_client
          @default_client ||= FakeMongo::Client.new
        end
      end

      at_exit { puts "LOG #{JSON.generate(Mongoid.default_client.log)}" if $!.nil? }
    RUBY
  end

  def fake_mongoid4
    <<~'RUBY'
      require 'json'

      class String
        def classify; capitalize; end
        def constantize; Object.const_get(self); end
      end

      # Mongoid 4 runs on Moped 2, which uses bson 3 (top-level BSON, no Moped::BSON).
      module Moped; end

      module BSON
        class ObjectId
          def self.from_string(str)
            "BSON_OID(#{str})"
          end
        end
      end

      module FakeMoped
        class Cursor
          def initialize(docs); @docs = docs; end
          def sort(_spec); self; end
          def each(&block); @docs.each(&block); end
        end

        class AdminSession
          def initialize(log); @log = log; end
          def command(cmd); @log << ['command', cmd]; end
        end

        class Session
          attr_reader :log

          def initialize
            @log = []
            @collections = {
              'posts' => Collection.new(self, 'posts', [{ '_id' => '507f1f77bcf86cd799439011', 'title' => 'hi' }]),
              'system.indexes' => Collection.new(self, 'system.indexes')
            }
          end

          def collections; @collections.values; end
          def [](name); @collections[name] ||= Collection.new(self, name); end

          def with(database:)
            raise "expected :admin" unless database == :admin
            yield AdminSession.new(@log)
          end
        end

        class Collection
          attr_reader :name, :database

          def initialize(session, name, docs = [])
            @session = session
            @database = Struct.new(:name, :session).new('demo_test', session)
            @name = name
            @docs = docs
          end

          def drop; @session.log << ['drop', @name]; end
          def find; Cursor.new(@docs); end
          def insert(documents, _flags = nil); @session.log << ['insert', @name, documents]; end
        end
      end

      module Mongoid
        VERSION = '4.0.2'
        module Document
          def self.included(base)
            base.define_singleton_method(:embedded) { false }
            base.define_singleton_method(:collection) { Struct.new(:name).new('posts') }
          end
        end

        def self.default_session
          @default_session ||= FakeMoped::Session.new
        end
      end

      at_exit { puts "LOG #{JSON.generate(Mongoid.default_session.log)}" if $!.nil? }
    RUBY
  end

  def post_model
    "class Post\n  include Mongoid::Document\nend\n"
  end

  it 'should drop non-system collections with Mongoid.default_client on Mongoid 5-9' do
    out, err, status = run_mongoid_task(fake_mongoid9, { 'models/post.rb' => post_model }, 'mi:drop')
    assert status.success?, err
    log = JSON.parse(out[/^LOG (.*)$/, 1])
    assert_equal [%w[drop posts]], log
  end

  it 'should convert string ObjectIds and rename collections via Mongo::Client on Mongoid 5-9' do
    out, err, status = run_mongoid_task(fake_mongoid9, { 'models/post.rb' => post_model }, 'mi:objectid_convert')
    assert status.success?, err
    log = JSON.parse(out[/^LOG (.*)$/, 1])
    assert_equal [
      %w[drop posts_new],
      ['insert_one', 'posts_new', {
        '_id' => 'OID(507f1f77bcf86cd799439011)',
        'title' => 'hello',
        'refs' => ['OID(507f1f77bcf86cd799439012)'],
        'nested' => { 'author_id' => 'OID(507f1f77bcf86cd799439013)' }
      }],
      %w[drop posts_old],
      ['command', { 'renameCollection' => 'demo_test.posts', 'to' => 'demo_test.posts_old', 'dropTarget' => true }],
      ['command', { 'renameCollection' => 'demo_test.posts_new', 'to' => 'demo_test.posts', 'dropTarget' => true }]
    ], log
  end

  it 'should drop _old collections via Mongoid.default_client on Mongoid 5-9' do
    out, err, status = run_mongoid_task(fake_mongoid9, { 'models/post.rb' => post_model }, 'mi:cleanup_old_collections')
    assert status.success?, err
    log = JSON.parse(out[/^LOG (.*)$/, 1])
    assert_equal [%w[drop posts_old]], log
  end

  it 'should keep working with Mongoid.default_session on Mongoid 3/4' do
    out, err, status = run_mongoid_task(fake_mongoid4, { 'models/post.rb' => post_model }, 'mi:drop')
    assert status.success?, err
    assert_equal [%w[drop posts]], JSON.parse(out[/^LOG (.*)$/, 1])

    out, err, status = run_mongoid_task(fake_mongoid4, { 'models/post.rb' => post_model }, 'mi:objectid_convert')
    assert status.success?, err
    log = JSON.parse(out[/^LOG (.*)$/, 1])
    assert_equal ['insert', 'posts_new', { '_id' => 'BSON_OID(507f1f77bcf86cd799439011)', 'title' => 'hi' }], log[1]
    assert_equal ['command', { 'renameCollection' => 'demo_test.posts_new', 'to' => 'demo_test.posts', 'dropTarget' => true }], log[4]

    out, err, status = run_mongoid_task(fake_mongoid4, { 'models/post.rb' => post_model }, 'mi:cleanup_old_collections')
    assert status.success?, err
    assert_equal [%w[drop posts_old]], JSON.parse(out[/^LOG (.*)$/, 1])
  end

  it 'should write a locale file for a model with no fields of its own' do
    fake_mongoid = <<~RUBY
      module Mongoid
        VERSION = '9.1.1'
        module Document; end
      end
      module I18n
        def self.locale; :en; end
      end
      module Padrino
        def self.root; Dir.pwd; end
      end
      at_exit { puts File.read('app/locale/models/tag/en.yml') if $!.nil? }
      # Stand-ins for the ActiveSupport inflections Mongoid loads.
      class String
        def camelize; capitalize; end
        def constantize; Object.const_get(self); end
        def humanize; capitalize; end
      end
    RUBY
    tag = <<~RUBY
      class Tag
        include Mongoid::Document
        def self.fields; { '_id' => Struct.new(:name).new('_id') }; end
        def self.model_name; Struct.new(:human).new('Tag'); end
      end
    RUBY
    out, err, status = run_mongoid_task(fake_mongoid, { 'app/models/tag.rb' => tag }, 'mi:translate')
    assert status.success?, err
    assert_includes out, "en:\n  models:\n    tag:\n      name: Tag\n      attributes:\n"
  end
end
