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
      # key, time limit and size of the value, followed by the marshaled value.
      #
      # Processes that count or create in the same folder wait for each other, so no count is lost and
      # one caller creates a key. Nothing else waits: a key that is deleted while another process counts
      # it can come back with its old total.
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
        rescue Errno::ENOENT
          self
        end

        def delete(key, options = {})
          check_options(options)
          # Of several callers, the one that renames the file gets the value: on macOS several can remove it.
          claimed = temp_path
          ::File.rename(store_path(key), claimed)
          header, blob = read_file(claimed)
          load_value(blob, options) if header && !expired?(header[1])
        rescue Errno::ENOENT
          nil
        ensure
          unlink_quietly(claimed) if claimed
        end

        def each_key
          return enum_for(:each_key) unless block_given?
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

        private

        # Only what reads an entry before writing it waits: a count or a create, also one in another process. Every other
        # write replaces a file whole, and the last one wins.
        def synchronize_update(&block)
          synchronize do
            FileUtils.mkpath(@dir)
            open_lock_file do |lock|
              lock.flock(::File::LOCK_EX)
              block.call
            ensure
              lock.flock(::File::LOCK_UN) # Closing isn't enough: a process forked meanwhile has the file open too.
            end
          end
        end

        def open_lock_file(&block)
          path = ::File.join(@dir, LOCK_FILENAME)
          lock = begin
            ::File.open(path, ::File::RDWR | ::File::CREAT)
          rescue Errno::EACCES
            ::File.open(path) # Another user's: reading is enough to lock it.
          end
          lock.chmod(0o644) if lock.stat.owned? && !lock.stat.world_readable? # Made under a strict umask, for one.
          lock.then(&block)
        ensure
          lock&.close
        end

        def write_entry_unlocked(key, blob, expires_at)
          write_atomic(key, blob, expires_at) { |temp_file, path| ::File.rename(temp_file, path) }
        end

        # A link, unlike a rename, doesn't replace a file that another write has put there meanwhile.
        def create_entry_unlocked(key, blob, expires_at)
          write_atomic(key, blob, expires_at) { |temp_file, path| ::File.link(temp_file, path) }
          true
        rescue SystemCallError, NotImplementedError
          super # The entry exists, perhaps expired, or the file system has no links.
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

        # Returns the key, time limit and size of the value, and the marshaled value. A file cut short, by a crash say, is
        # no entry: the next write replaces it.
        def read_file(path)
          io = StringIO.new(::File.binread(path))
          header = load_value(io)
          blob = io.read
          [header, blob] if header.is_a?(Array) && blob.bytesize == header[2]
        rescue Errno::ENOENT, EOFError, ArgumentError, TypeError
          nil
        end

        def write_atomic(key, blob, expires_at)
          FileUtils.mkpath(@dir)
          temp_file = temp_path
          ::File.binwrite(temp_file, Marshal.dump([key, expires_at, blob.bytesize]) + blob)
          yield temp_file, store_path(key)
        rescue Errno::ENOENT
          nil # Something cleared the folder meanwhile, as if right after this write.
        ensure
          unlink_quietly(temp_file) if temp_file
        end

        def temp_path
          ::File.join(@dir, ".tmp-#{Process.pid}-#{Thread.current.object_id}-#{rand(0x1_0000_0000).to_s(16)}")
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
