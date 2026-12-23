require 'digest'
require 'fileutils'

module Padrino
  module Cache
    module Store
      ##
      # Filesystem-backed cache store.
      #
      # Each entry is written atomically inside +dir+ under the SHA-256 hex digest
      # of its key, avoiding path traversal and filename length limits.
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
          entry = read_entry(key, options)
          entry && entry[0]
        end

        def store(key, value, options = {})
          file_synchronize { super }
        end

        def delete(key, _options = {})
          file_synchronize do
            entry = fetch_entry_unlocked(key, {})
            FileUtils.rm_f(store_path(key))
            entry && entry[0]
          end
        end

        def create(key, value, options = {})
          file_synchronize { super }
        end

        def increment(key, amount = 1, options = {})
          file_synchronize { super }
        end

        # Empties the folder in place and keeps the lock file, so writers waiting for it keep waiting for the same one.
        def clear(_options = {})
          file_synchronize do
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

              blob = read_file(path)
              next unless blob

              stored_key, _, expires_at = load_file_entry(blob)
              yield stored_key unless expired?(expires_at)
            end
            self
          end
        end

        private

        # Whatever changes the folder runs in here, one change at a time across threads and processes. Reads don't
        # wait: a file is only ever replaced whole. The thread lock comes first, as in each_key, whose block may write.
        def file_synchronize
          synchronize do
            FileUtils.mkpath(@dir)
            lock = open_lock
            begin
              lock.flock(::File::LOCK_EX)
              yield
            ensure
              lock.flock(::File::LOCK_UN) # A process forked meanwhile holds the same lock; closing wouldn't release it.
              lock.close
            end
          end
        end

        # A read that must also remove or renew the entry reads it again under the lock.
        def read_entry(key, options)
          synchronize do
            blob = read_file(store_path(key))
            next unless blob

            _, value, expires_at = load_file_entry(blob)
            next [value, expires_at] unless expired?(expires_at) || resolve_updated_expires(options).first == :update

            file_synchronize { fetch_entry_unlocked(key, options) }
          end
        end

        def open_lock
          path = ::File.join(@dir, LOCK_FILENAME)
          ::File.open(path, ::File::RDWR | ::File::CREAT)
        rescue Errno::EACCES
          # Another user made the file, a cron job's say; reading it is enough to lock it.
          ::File.open(path)
        end

        def store_unlocked(key, value, expires_at)
          write_atomic(store_path(key), dump_file_entry(key, value, expires_at))
          value
        end

        def fetch_entry_unlocked(key, options)
          path = store_path(key)
          blob = read_file(path)
          return nil unless blob

          _, value, expires_at = load_file_entry(blob)
          if expired?(expires_at)
            unlink_quietly(path)
            return nil
          end

          action, new_expires = resolve_updated_expires(options)
          if action == :update
            expires_at = new_expires
            write_atomic(path, dump_file_entry(key, value, expires_at))
          end
          [value, expires_at]
        end

        # A string is known by its bytes: a server hands over a path or header as binary, code writes it as UTF-8.
        def store_path(key)
          name = key.is_a?(String) ? "s#{key.b}" : "o#{Marshal.dump(key)}"
          ::File.join(@dir, Digest::SHA256.hexdigest(name))
        end

        def dump_file_entry(key, value, expires_at)
          Marshal.dump([key, value, expires_at])
        end

        alias load_file_entry load_entry

        def read_file(path)
          ::File.binread(path)
        rescue Errno::ENOENT
          nil
        end

        def write_atomic(path, blob)
          FileUtils.mkpath(@dir)
          temp_file = ::File.join(@dir, ".tmp-#{Process.pid}-#{Thread.current.object_id}-#{rand(0x1_0000_0000).to_s(16)}")
          ::File.binwrite(temp_file, blob)
          ::File.rename(temp_file, path)
        rescue StandardError
          unlink_quietly(temp_file) if temp_file
          raise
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
