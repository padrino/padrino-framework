require 'fileutils' unless defined?(FileUtils)
require 'padrino-core'
require 'padrino-helpers'
Padrino::FileSet.glob_require('padrino-cache/{helpers}/*.rb', __FILE__)
require_relative 'padrino-cache/store/base'
require_relative 'padrino-cache/store/memory'
require_relative 'padrino-cache/store/lru_hash'
require_relative 'padrino-cache/store/file'

module Padrino
  class << self
    ##
    # Returns the caching engine.
    #
    # @example
    #   # with: Padrino.cache = Padrino::Cache.new(:File, dir: /my/cache/path)
    #   Padrino.cache['val'] = 'test'
    #   Padrino.cache['val'] # => 'test'
    #   Padrino.cache.delete('val')
    #   Padrino.cache.clear
    #
    def cache
      @_cache
    end

    ##
    # Set the caching engine.
    #
    # @param value
    #   Instance of a cache store (built-in or Moneta)
    #
    # @example
    #   Padrino.cache = Padrino::Cache.new(:LRUHash) # default choice
    #   Padrino.cache = Padrino::Cache.new(:File, dir: Padrino.root('tmp', app_name.to_s, 'cache')) # Keeps cached values in file
    #   Padrino.cache = Padrino::Cache.new(:Memcached) # Uses default server at localhost
    #   Padrino.cache = Padrino::Cache.new(:Memcached, server: '127.0.0.1:11211', exception_retry_limit: 1)
    #   Padrino.cache = Padrino::Cache.new(:Memcached, backend: memcached_or_dalli_instance)
    #   Padrino.cache = Padrino::Cache.new(:Redis) # Uses default server at localhost
    #   Padrino.cache = Padrino::Cache.new(:Redis, host: '127.0.0.1', port: 6379, db: 0)
    #   Padrino.cache = Padrino::Cache.new(:Redis, backend: redis_instance)
    #   Padrino.cache = Padrino::Cache.new(:Mongo) # Uses default server at localhost
    #   Padrino.cache = Padrino::Cache.new(:Mongo, backend: mongo_client_instance)
    #
    #   # You can manage your cache from anywhere in your app:
    #
    #   Padrino.cache['val'] = 'test'
    #   Padrino.cache['val'] # => 'test'
    #   Padrino.cache.delete('val')
    #   Padrino.cache.clear
    #
    def cache=(value)
      @_cache = value
    end
  end

  ##
  # This component enables caching of an application's response contents on
  # both page- and fragment-levels. Output cached in this manner is
  # persisted, until it expires or is actively expired, in a configurable store
  # of your choosing. Several common caching stores are supported out of the box.
  #
  module Cache
    class << self
      ##
      # Register these helpers:
      #
      #   Padrino::Cache::Helpers::ObjectCache
      #   Padrino::Cache::Helpers::CacheStore
      #   Padrino::Cache::Helpers::Fragment
      #   Padrino::Cache::Helpers::Page
      #
      # for Padrino::Application.
      #
      # By default we use FileStore as showed below:
      #
      #   set :cache, Padrino::Cache.new(:File, dir: Padrino.root('tmp', app_name.to_s, 'cache'))
      #
      # An app without an app_name, such as a Sinatra::Base subclass, uses its underscored class name
      # (MyApi::V1 caches in tmp/my_api/v1/cache), and a class without a real name when it registers
      # this (Sinatra.new, Class.new(Padrino::Application) with a block even if assigned to a constant
      # afterwards, or a class inside an anonymous module) gets an in-memory LRUHash store of its own
      # in each process.
      #
      # However, you can also change the file store easily in your app.rb:
      #
      #   set :cache, Padrino::Cache.new(:LRUHash) # Keeps cached values in memory
      #   set :cache, Padrino::Cache.new(:Memcached) # Uses default server at localhost
      #   set :cache, Padrino::Cache.new(:Memcached, '127.0.0.1:11211', exception_retry_limit: 1)
      #   set :cache, Padrino::Cache.new(:Memcached, backend: memcached_or_dalli_instance)
      #   set :cache, Padrino::Cache.new(:Redis) # Uses default server at localhost
      #   set :cache, Padrino::Cache.new(:Redis, host: '127.0.0.1', port: 6379, db: 0)
      #   set :cache, Padrino::Cache.new(:Redis, backend: redis_instance)
      #   set :cache, Padrino::Cache.new(:Mongo) # Uses default server at localhost
      #   set :cache, Padrino::Cache.new(:Mongo, backend: mongo_client_instance)
      #   set :cache, Padrino::Cache.new(:File, dir: Padrino.root('tmp', app_name.to_s, 'cache')) # default choice
      #
      # You can manage your cache from anywhere in your app:
      #
      #   MyApp.cache['val'] = 'test'
      #   MyApp.cache['val'] # => 'test'
      #   MyApp.cache.delete('val')
      #   MyApp.cache.clear
      #
      def registered(app)
        app.helpers Padrino::Cache::Helpers::ObjectCache
        app.helpers Padrino::Cache::Helpers::CacheStore
        app.helpers Padrino::Cache::Helpers::Fragment
        app.helpers Padrino::Cache::Helpers::Page
        unless app.respond_to?(:cache)
          cache_name = default_cache_name(app)
          # An anonymous class has no name to keep a directory of its own under, so its store stays in memory.
          store = cache_name ? Padrino::Cache.new(:File, dir: Padrino.root('tmp', cache_name, 'cache')) : Padrino::Cache.new(:LRUHash)
          app.set :cache, store
        end
        app.disable :caching unless app.respond_to?(:caching)
        app.set :cache_namespace, nil unless app.respond_to?(:cache_namespace)
        app.before { page_cache_mount }
        included(app)
      end

      def included(base)
        base.extend Padrino::Cache::Helpers::Page::ClassMethods
        base.extend Padrino::Cache::Helpers::Page::RoutingClassMethods if base.respond_to?(:compiled_router)
      end

      def padrino_route_added(route, verb, path, args, options, block)
        Padrino::Cache::Helpers::Page.padrino_route_added(route, verb, path, args, options, block)
      end

      private

      def default_cache_name(app)
        name = app.app_name.to_s if defined?(app.app_name)
        name = app.name && Inflections.underscore(app.name) if name.nil? || name.empty? || name.start_with?('#<')
        name unless name.nil? || name.start_with?('#<')
      end
    end

    BUILTIN_STORES = {
      File: Store::File,
      LRUHash: Store::LRUHash,
      Memory: Store::Memory
    }.freeze
    private_constant :BUILTIN_STORES

    BUILTIN_STORE_OPTIONS = {
      File: %i[dir expires threadsafe].freeze,
      LRUHash: %i[expires threadsafe max_size max_count].freeze,
      Memory: %i[expires threadsafe].freeze
    }.freeze
    private_constant :BUILTIN_STORE_OPTIONS

    def self.new(name, options = {})
      options = options.dup
      # Activate expiration by default
      options[:expires] = true unless options.include?(:expires)
      # Lock the stores that keep their data in a Hash in this process, which concurrent requests share.
      # ceiling: other adapters Moneta lists as not thread-safe (PStore, YAML, Daybreak, DBM, ...) still
      # need threadsafe: true from the caller; add them here if Padrino starts recommending one.
      options[:threadsafe] = true if %i[LRUHash Memory].include?(name) && !options.include?(:threadsafe)

      store_class = BUILTIN_STORES[name]
      if store_class
        allowed = BUILTIN_STORE_OPTIONS[name]
        extra_options = options.keys.reject { |key| allowed.include?(key) }
        return store_class.new(options) if extra_options.empty?
      end

      require_moneta!(name, extra_options)
      Moneta.new(name, options)
    end

    def self.require_moneta!(name, extra_options = nil)
      require 'moneta'
    rescue ::LoadError => e
      raise unless e.path == 'moneta' || e.message.include?('moneta')

      detail = if extra_options && !extra_options.empty?
                 " with options #{extra_options.map(&:inspect).join(', ')}"
               else
                 ''
               end
      raise ::LoadError,
            "Padrino::Cache.new(#{name.inspect})#{detail} requires the 'moneta' gem. " \
            "Add gem 'moneta' to your Gemfile."
    end
    private_class_method :require_moneta!

    Padrino.cache = Padrino::Cache.new(:LRUHash)
  end
end
