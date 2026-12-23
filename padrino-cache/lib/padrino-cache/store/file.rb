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

        def key?(key, options = {})
          !read_entry(key, options).nil?
        end

        def load(key, options = {})
          blob, = read_entry(key, options)
          blob && load_value(blob, options)
        end

        def delete(key, options = {})
          check_options(options)
          blob, = synchronize_write do
            entry = fetch_entry_unlocked(key, {})
            FileUtils.rm_f(store_path(key))
            entry
          end
          blob && load_value(blob, options)
        end

        # Empties the folder in place and keeps the lock file, so writers waiting for it keep waiting for the same one.
        def clear(_options = {})
          synchronize_write do
            (::Dir.children(@dir) - [LOCK_FILENAME]).each { |entry| FileUtils.rm_r(::File.join(@dir, entry)) }
            self
          end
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

        # Whatever changes the folder runs in here, one change at a time across threads and processes. Reads don't
        # wait: a file is only ever replaced whole. The thread lock comes first, as in each_key, whose block may write.
        # A signal handler can write in the middle of a write; waiting for its own thread, it would never return.
        def synchronize_write
          return yield if @writer == Thread.current

          synchronize do
            lock = open_lock
            begin
              lock.flock(::File::LOCK_EX)
              # Something may have deleted the lock file, or the whole folder, meanwhile; the next writer makes a new one.
              until in_place?(lock)
                lock.close
                lock = open_lock
                lock.flock(::File::LOCK_EX)
              end
              @writer = Thread.current
              yield
            ensure
              @writer = nil if @writer == Thread.current
              lock.flock(::File::LOCK_UN) # A process forked meanwhile holds the same lock; closing wouldn't release it.
              lock.close
            end
          end
        end

        # A read that must also remove or renew the entry reads it again under the lock.
        def read_entry(key, options)
          check_options(options)
          synchronize do
            header, blob = read_file(store_path(key))
            next unless header

            expires_at = header[1]
            next [blob, expires_at] unless expired?(expires_at) || resolve_updated_expires(options).first == :update

            synchronize_write { fetch_entry_unlocked(key, options) }
          end
        end

        def open_lock
          FileUtils.mkpath(@dir)
          path = ::File.join(@dir, LOCK_FILENAME)
          ::File.open(path, ::File::RDWR | ::File::CREAT)
        rescue Errno::EACCES
          # Another user made the file, a cron job's say; reading it is enough to lock it.
          ::File.open(path)
        end

        # File.identical? compares only the paths on JRuby.
        def in_place?(lock)
          held = lock.stat
          current = ::File.stat(lock.path)
          [held.dev, held.ino] == [current.dev, current.ino]
        rescue Errno::ENOENT
          false
        end

        def write_entry_unlocked(key, blob, expires_at)
          write_atomic(store_path(key), Marshal.dump([key, expires_at]) + blob)
        end

        def fetch_entry_unlocked(key, options)
          path = store_path(key)
          header, blob = read_file(path)
          return nil unless header

          expires_at = header[1]
          if expired?(expires_at)
            unlink_quietly(path)
            return nil
          end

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

        def write_atomic(path, blob)
          FileUtils.mkpath(@dir)
          temp_file = ::File.join(@dir, ".tmp-#{Process.pid}-#{Thread.current.object_id}-#{rand(0x1_0000_0000).to_s(16)}")
          ::File.binwrite(temp_file, blob)
          ::File.rename(temp_file, path)
          renamed = true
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
