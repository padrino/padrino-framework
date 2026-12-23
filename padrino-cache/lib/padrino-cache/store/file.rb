require 'digest'
require 'fileutils'
require 'stringio'

module Padrino
  module Cache
    module Store
      ##
      # Filesystem-backed cache store.
      #
      # Each entry is written atomically inside +dir+ under the SHA-256 hex digest
      # of its key, avoiding path traversal and filename length limits. The file holds the marshaled
      # key and time limit, followed by the marshaled value.
      #
      class File < Base
        ENTRY_FILENAME = /\A[0-9a-f]{64}\z/.freeze
        LOCK_FILENAME = '.lock'.freeze
        private_constant :ENTRY_FILENAME, :LOCK_FILENAME

        attr_reader :dir

        def initialize(options = {})
          super
          dir = options[:dir]
          raise ArgumentError, 'Option :dir is required' if dir.nil? || dir.to_s.empty?

          @dir = dir.to_s
          FileUtils.mkpath(@dir)
          raise ArgumentError, "#{@dir} is not a directory" unless ::File.directory?(@dir)
        end

        # Empties the folder in place and keeps the lock file.
        def clear(_options = {})
          (::Dir.children(@dir) - [LOCK_FILENAME]).each do |entry|
            FileUtils.rm_r(::File.join(@dir, entry))
          rescue Errno::ENOENT
            nil
          end
          self
        end

        def delete(key, options = {})
          check_options(options)
          blob, = fetch_entry_unlocked(key, {})
          # Of several callers, the one that removes the file gets the value.
          blob && unlink_quietly(store_path(key)) && load_value(blob, options)
        end

        def each_key
          return enum_for(:each_key) unless block_given?

          synchronize do
            return self unless ::File.directory?(@dir)

            ::Dir.children(@dir).each do |entry|
              next unless ENTRY_FILENAME.match?(entry)

              path = ::File.join(@dir, entry)
              next if ::File.directory?(path)

              header, = read_file(path)
              yield header[0] unless header.nil? || expired?(header[1])
            end
            self
          end
        end

        private

        # Only what reads an entry before writing it waits: a count or a create, also one in another process. Every other
        # write replaces a file whole, and the last one wins.
        def synchronize_update(&block)
          synchronize do
            FileUtils.mkpath(@dir)
            ::File.open(::File.join(@dir, LOCK_FILENAME), ::File::RDWR | ::File::CREAT) do |lock|
              lock.flock(::File::LOCK_EX)
              block.call
            end
          end
        end

        def write_entry_unlocked(key, blob, expires_at)
          write_atomic(store_path(key), Marshal.dump([key, expires_at]) + blob)
        end

        def fetch_entry_unlocked(key, options, **)
          header, blob = read_file(store_path(key))
          return nil unless header

          expires_at = header[1]
          return nil if expired?(expires_at) # The next write replaces the file; removing it could remove that write.

          action, new_expires = resolve_updated_expires(options)
          if action == :update
            expires_at = new_expires
            write_entry_unlocked(key, blob, expires_at)
          end
          [blob, expires_at]
        end

        # A string is known by its bytes: a server hands over a path or header as binary, code writes it as UTF-8.
        def store_path(key)
          name = key.is_a?(String) ? "s#{key.b}" : "o#{Marshal.dump(key)}"
          ::File.join(@dir, Digest::SHA256.hexdigest(name))
        end

        # Returns the key and time limit, and the marshaled value. A file cut short, by a crash or a full disk, is no
        # entry: the next write replaces it.
        def read_file(path)
          io = StringIO.new(::File.binread(path))
          [load_value(io), io.read]
        rescue Errno::ENOENT, EOFError, ArgumentError, TypeError
          nil
        end

        def create_entry_unlocked(key, blob, expires_at)
          write_atomic(store_path(key), Marshal.dump([key, expires_at]) + blob) { |temp_file, path| ::File.link(temp_file, path) }
        rescue Errno::EEXIST
          super
        end

        def write_atomic(path, blob)
          FileUtils.mkpath(@dir)
          temp_file = ::File.join(@dir, ".tmp-#{Process.pid}-#{Thread.current.object_id}-#{rand(0x1_0000_0000).to_s(16)}")
          ::File.binwrite(temp_file, blob)
          if block_given?
            yield temp_file, path
          else
            ::File.rename(temp_file, path)
            renamed = true
          end
          true
        rescue Errno::ENOENT
          nil # Something cleared the folder meanwhile, as if right after this write.
        ensure
          unlink_quietly(temp_file) if temp_file && !renamed
        end

        def unlink_quietly(path)
          ::File.unlink(path)
        rescue Errno::ENOENT
          nil
        end
      end
    end
  end
end
