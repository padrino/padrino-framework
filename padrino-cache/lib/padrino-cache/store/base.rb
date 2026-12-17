require 'monitor'

module Padrino
  module Cache
    module Store
      ##
      # Base class for Padrino's built-in cache stores (:Memory, :LRUHash, :File).
      #
      # Provides expiration handling, optional re-entrant thread locking,
      # and the standard key/value store interface without requiring Moneta.
      #
      class Base
        def initialize(options = {})
          @expires_enabled, @default_expires = parse_store_expires(options[:expires])
          @monitor = options[:threadsafe] ? Monitor.new : nil
        end

        def [](key)
          load(key)
        end

        def []=(key, value)
          store(key, value)
        end

        def key?(key, options = {})
          synchronize { !fetch_entry_unlocked(key, options).nil? }
        end

        def load(key, options = {})
          synchronize { load_unlocked(key, options) }
        end

        def store(key, value, options = {})
          synchronize { store_unlocked(key, value, options) }
        end

        def create(key, value, options = {})
          synchronize do
            return false if fetch_entry_unlocked(key, {})

            store_unlocked(key, value, options)
            true
          end
        end

        def fetch(key, default = nil, options = nil)
          if block_given?
            raise ArgumentError, 'Only one argument accepted if block is given' if options

            result = load(key, default || {})
            result.nil? ? yield(key) : result
          else
            result = load(key, options || {})
            result.nil? ? default : result
          end
        end

        def increment(key, amount = 1, options = {})
          synchronize do
            current = load_unlocked(key, {})
            new_value = current.nil? ? amount : Integer(current) + amount
            store_unlocked(key, new_value, options)
            new_value
          end
        end

        def decrement(key, amount = 1, options = {})
          increment(key, -amount, options)
        end

        def close
          nil
        end

        private

        def load_unlocked(key, options)
          entry = fetch_entry_unlocked(key, options)
          entry ? entry[0] : nil
        end

        def synchronize(&block)
          if @monitor
            @monitor.synchronize(&block)
          else
            yield
          end
        end

        def parse_store_expires(expires)
          case expires
          when true
            [true, nil]
          when false, nil
            [false, nil]
          when Numeric
            value = expires.to_r
            raise ArgumentError, ":expires must be a positive value, got #{value}" if value.negative?

            [true, value.zero? ? nil : value]
          else
            raise ArgumentError, ":expires must be Numeric or boolean, got #{expires.inspect}"
          end
        end

        def resolve_expires_at(options, default = @default_expires)
          return nil unless @expires_enabled

          case value = options[:expires]
          when 0, false
            nil
          when nil
            default ? Time.now + default : nil
          when Numeric
            ttl = value.to_r
            raise ArgumentError, ":expires must be a positive value, got #{ttl}" if ttl.negative?

            ttl.zero? ? nil : Time.now + ttl
          else
            raise ArgumentError, ":expires must be Numeric or false, got #{value.inspect}"
          end
        end

        def resolve_updated_expires(options)
          return [:unchanged, nil] unless @expires_enabled && options.key?(:expires) && !options[:expires].nil?

          [:update, resolve_expires_at(options, nil)]
        end

        def expired?(expires_at)
          !expires_at.nil? && Time.now > expires_at
        end

        def dump_key(key)
          normalized = key.is_a?(String) && key.ascii_only? ? key.encode(Encoding::UTF_8) : key
          normalized = String.new(normalized) if normalized.is_a?(String) && !normalized.instance_of?(String)
          Marshal.dump(normalized)
        end

        def hash_key(key)
          key.instance_of?(String) ? -key : key
        end

        def dump_entry(value, expires_at)
          Marshal.dump([value, expires_at])
        end

        def load_entry(blob)
          Marshal.load(blob) # rubocop:disable Security/MarshalLoad
        end
      end
    end
  end
end
