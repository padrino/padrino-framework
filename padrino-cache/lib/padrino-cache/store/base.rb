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
      # A subclass keeps an entry as its marshaled value and its time limit, side by side, so only what returns
      # a value loads it: an entry whose class is gone can still be found, renewed, listed and removed.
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
          check_options(options)
          synchronize { !fetch_entry_unlocked(key, options).nil? }
        end

        def load(key, options = {})
          check_options(options)
          entry = synchronize { fetch_entry_unlocked(key, options, touch: true) }
          entry && load_value(entry[0], options)
        end

        def store(key, value, options = {})
          expires_at = resolve_expires_at(options)
          blob = dump_value(value, options)
          synchronize { write_entry_unlocked(key, blob, expires_at) }
          value
        end

        def create(key, value, options = {})
          expires_at = resolve_expires_at(options)
          blob = dump_value(value, options)
          synchronize_update { create_entry_unlocked(key, blob, expires_at) }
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

        # A counter keeps the time limit it was stored with unless +:expires+ is given.
        def increment(key, amount = 1, options = {})
          check_options(options)
          synchronize_update do
            blob, expires_at = fetch_entry_unlocked(key, {})
            current = load_value(blob) if blob
            expires_at = resolve_expires_at(options) if current.nil? || !options[:expires].nil?
            new_value = current.nil? ? amount : Integer(current) + amount
            write_entry_unlocked(key, Marshal.dump(new_value), expires_at)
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

        def create_entry_unlocked(key, blob, expires_at)
          return false if fetch_entry_unlocked(key, {})

          write_entry_unlocked(key, blob, expires_at)
          true
        end

        def synchronize(&block)
          if @monitor
            @monitor.synchronize(&block)
          else
            yield
          end
        end

        def synchronize_update(&block)
          synchronize(&block)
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

            [true, value]
          else
            raise ArgumentError, ":expires must be Numeric or boolean, got #{expires.inspect}"
          end
        end

        def resolve_expires_at(options, default = @default_expires)
          check_options(options)
          return nil unless @expires_enabled

          case value = options[:expires]
          when 0, false
            nil
          when nil
            default ? Time.now.to_r + default : nil
          when Numeric
            ttl = value.to_r
            raise ArgumentError, ":expires must be a positive value, got #{ttl}" if ttl.negative?

            ttl.zero? ? nil : Time.now.to_r + ttl
          else
            raise ArgumentError, ":expires must be Numeric or false, got #{value.inspect}"
          end
        end

        def resolve_updated_expires(options)
          return [:unchanged, nil] unless @expires_enabled && options.key?(:expires) && !options[:expires].nil?

          [:update, resolve_expires_at(options, nil)]
        end

        # Moneta takes a prefix on a single call. Ignored, it would mix up entries that Moneta keeps apart.
        def check_options(options)
          return unless options[:prefix]

          raise ArgumentError, "Padrino's built-in cache stores don't take :prefix on a call. " \
                               'Set a Moneta store instead: https://padrinorb.com/guides/features/padrino-cache/'
        end

        def expired?(expires_at)
          !expires_at.nil? && Time.now.to_r > expires_at
        end

        def dump_value(value, options)
          Marshal.dump(options[:raw] ? value.to_s : value)
        end

        # With +raw: true+, the value is a string, as Moneta needs it for reading a counter.
        def load_value(blob, options = {})
          value = Marshal.load(blob) # rubocop:disable Security/MarshalLoad
          options[:raw] ? value.to_s : value
        end
      end
    end
  end
end
