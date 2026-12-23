require 'digest'
require 'fileutils'

module Padrino
  module Cache
    module Store
      ##
      # Filesystem-backed cache store.
      #
      # Each entry is written atomically inside +dir+ under the SHA-256 hex digest
      # of the marshaled key, avoiding path traversal and filename length limits.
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

        def delete(key, _options = {})
          synchronize do
            path = store_path(key)
            blob = read_file(path)
            unlink_quietly(path)
            return nil unless blob

            _, value, expires_at = load_file_entry(blob)
            expired?(expires_at) ? nil : value
          end
        end

        def create(key, value, options = {})
          synchronize do
            return false if fetch_entry_unlocked(key, {})

            path = store_path(key)
            expires_at = resolve_expires_at(options)
            blob = dump_file_entry(key, value, expires_at)
            FileUtils.mkpath(@dir)
            ::File.open(path, ::File::WRONLY | ::File::CREAT | ::File::EXCL) do |f|
              f.binmode
              f.write(blob)
            end
            true
          rescue Errno::EEXIST
            false
          rescue StandardError
            unlink_quietly(path) if path
            raise
          end
        end

        # Several processes and threads can count on one key, so the read and the write happen under a file lock.
        def increment(key, amount = 1, options = {})
          FileUtils.mkpath(@dir)
          ::File.open(::File.join(@dir, LOCK_FILENAME), ::File::RDWR | ::File::CREAT) do |lock|
            lock.flock(::File::LOCK_EX)
            super
          end
        end

        def clear(_options = {})
          synchronize do
            return self unless ::File.directory?(@dir)

            temp_dir = "#{@dir}-#{Process.pid}-#{Thread.current.object_id}-#{rand(0x1_0000_0000).to_s(16)}"
            begin
              ::File.rename(@dir, temp_dir)
              FileUtils.mkpath(@dir)
            rescue Errno::ENOENT
              return self
            rescue Errno::EACCES, Errno::EXDEV, Errno::EBUSY
              temp_dir = nil
              ::Dir.children(@dir).each { |entry| FileUtils.rm_rf(::File.join(@dir, entry)) }
            ensure
              FileUtils.rm_rf(temp_dir) if temp_dir && ::File.exist?(temp_dir)
            end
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
              if expired?(expires_at)
                unlink_quietly(path)
                next
              end
              yield stored_key
            end
            self
          end
        end

        private

        def store_unlocked(key, value, options)
          path = store_path(key)
          expires_at = resolve_expires_at(options)
          write_atomic(path, dump_file_entry(key, value, expires_at))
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

        def store_path(key)
          ::File.join(@dir, Digest::SHA256.hexdigest(dump_key(key)))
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
