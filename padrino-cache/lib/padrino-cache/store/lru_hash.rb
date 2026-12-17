module Padrino
  module Cache
    module Store
      ##
      # Bounded in-memory LRU cache store.
      #
      class LRUHash < Memory
        DEFAULT_MAX_SIZE = 1_024_000
        DEFAULT_MAX_COUNT = 10_240

        def initialize(options = {})
          super
          @max_size = options.key?(:max_size) ? options[:max_size] : DEFAULT_MAX_SIZE
          @max_count = options.key?(:max_count) ? options[:max_count] : DEFAULT_MAX_COUNT
          @size = 0
        end

        def clear(_options = {})
          synchronize do
            @size = 0
            super
          end
        end

        private

        def write_entry_unlocked(stored_key, blob)
          if @max_size && blob.bytesize > @max_size
            remove_entry_unlocked(stored_key)
            return
          end

          remove_entry_unlocked(stored_key)
          @entries[stored_key] = blob
          @size += blob.bytesize
          evict_unlocked
        end

        def remove_entry_unlocked(stored_key)
          blob = super
          @size -= blob.bytesize if blob
          blob
        end

        def touch_entry_unlocked(stored_key, blob)
          @entries.delete(stored_key)
          @entries[stored_key] = blob
        end

        def evict_unlocked
          while (@max_size && @size > @max_size) || (@max_count && @entries.size > @max_count)
            oldest_key = @entries.each_key.first
            break unless oldest_key

            remove_entry_unlocked(oldest_key)
          end
        end
      end
    end
  end
end
