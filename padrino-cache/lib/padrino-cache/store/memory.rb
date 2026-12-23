module Padrino
  module Cache
    module Store
      ##
      # In-memory hash-backed cache store.
      #
      class Memory < Base
        def initialize(options = {})
          super
          @entries = {}
        end

        def delete(key, _options = {})
          synchronize do
            blob = remove_entry_unlocked(hash_key(key))
            return nil unless blob

            value, expires_at = load_entry(blob)
            expired?(expires_at) ? nil : value
          end
        end

        def clear(_options = {})
          synchronize do
            @entries.clear
            self
          end
        end

        def each_key
          return enum_for(:each_key) unless block_given?

          synchronize do
            @entries.dup.each_key do |stored_key|
              blob = @entries[stored_key]
              next unless blob

              _, expires_at = load_entry(blob)
              if expired?(expires_at)
                remove_entry_unlocked(stored_key)
                next
              end
              yield original_key(stored_key)
            end
            self
          end
        end

        private

        def load_unlocked(key, options)
          entry = fetch_entry_unlocked(key, options, touch: true)
          entry ? entry[0] : nil
        end

        def store_unlocked(key, value, expires_at)
          write_entry_unlocked(hash_key(key), dump_entry(value, expires_at))
          value
        end

        def fetch_entry_unlocked(key, options, touch: false)
          stored_key = hash_key(key)
          blob = @entries[stored_key]
          return nil unless blob

          value, expires_at = load_entry(blob)
          if expired?(expires_at)
            remove_entry_unlocked(stored_key)
            return nil
          end

          action, new_expires = resolve_updated_expires(options)
          if action == :update
            expires_at = new_expires
            write_entry_unlocked(stored_key, dump_entry(value, expires_at))
          elsif touch
            touch_entry_unlocked(stored_key, blob)
          end
          [value, expires_at]
        end

        # Any other object is known by its marshaled form, so equal copies match and a later change to it doesn't matter.
        def hash_key(key)
          case key
          when String then -String.new(key)
          when Symbol, Integer then key
          else [Marshal.dump(key)]
          end
        end

        def original_key(stored_key)
          stored_key.is_a?(Array) ? load_entry(stored_key.first) : stored_key
        end

        def write_entry_unlocked(stored_key, blob)
          @entries[stored_key] = blob
        end

        def remove_entry_unlocked(stored_key)
          @entries.delete(stored_key)
        end

        def touch_entry_unlocked(_stored_key, _blob); end
      end
    end
  end
end
