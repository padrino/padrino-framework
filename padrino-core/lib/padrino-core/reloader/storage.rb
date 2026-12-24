module Padrino
  module Reloader
    module Storage
      extend self

      def clear!
        files.each_key do |file|
          remove(file)
          Reloader.remove_feature(file)
        end
        @files = {}
      end

      def remove(name)
        file = files[name] || return
        file[:constants].each { |constant| Reloader.remove_constant(constant) }
        file[:features].each { |feature| Reloader.remove_feature(feature) }
        files.delete(name)
      end

      ##
      # Forgets the files as if they had never run, so they all can run again.
      #
      def unload(names)
        names.each do |name|
          remove(name)
          Reloader.remove_feature(name)
        end
        reset_concerns(names)
      end

      ##
      # Tracks a file that ran because another tracked file required it, instead of running it
      # a second time on top of itself. Returns nil if it has to be loaded.
      #
      def adopt(name)
        return if files.key?(name) || !$LOADED_FEATURES.include?(name)
        return unless files.any? { |_, file| file[:features].include?(name) }
        track(name, constants: Set.new, features: Set.new)
      end

      ##
      # Returns the features the file required when it last ran.
      #
      def features(name)
        files.key?(name) ? files[name][:features].to_a : []
      end

      def tracked_files
        files.keys
      end

      ##
      # Loads many files with one look at the classes before them and one after, instead of two
      # for each file, which would take most of the time. The new classes are recorded with the
      # file that names them.
      #
      def batch
        @batch = @seen = all_classes
        yield
      ensure
        new_classes(@batch).each do |klass|
          file = files[Reloader.send(:constant_location, klass)&.first]
          file[:constants] << klass if file
        end
        @batch = @seen = nil
      end

      def deleted_files
        files.keys.reject { |name| File.file?(name) }
      end

      def prepare(name)
        file = remove(name)
        old_features = $LOADED_FEATURES.dup
        loaded = old_features.include?(name)
        reset_concerns([name]) if file || loaded
        @old_entries ||= {}
        @old_entries[name] = { constants: @batch || all_classes, features: old_features }
        features = file && file[:features] || []
        features.each { |feature| Reloader.safe_load(feature, force: true) }
        @old_entries[name][:nested] = []
        Reloader.remove_feature(name) if loaded
      end

      ##
      # Records the classes the file defined and the features it required, but not those of
      # the files tracked while it ran, such as an application's models: they reload on their own.
      #
      def commit(name)
        old = @old_entries.delete(name)
        track(
          name,
          constants: @batch ? Set.new : new_classes(old[:constants]) - old[:nested].flat_map { |file| files[file][:constants].to_a },
          features: Set.new($LOADED_FEATURES - old[:features] - old[:nested] - [name])
        )
      end

      def rollback(name)
        old = @old_entries.delete(name)
        return rollback_in_batch([name, *($LOADED_FEATURES - old[:features] - files.keys)]) if @batch

        new_classes(old[:constants]).each do |klass|
          loaded_in_name = files.each do |file, data|
            next if file == name
            break if data[:constants].include?(klass)
          end

          Reloader.remove_constant(klass) if loaded_in_name
        end
      end

      private

      ##
      # Removes the classes named by a file that failed and by those it required, looking only
      # at the classes new since the last rollback, so that they all can run again.
      #
      def rollback_in_batch(names)
        seen = @seen
        @seen = all_classes
        (@seen - seen).each do |klass|
          Reloader.remove_constant(klass) if names.include?(Reloader.send(:constant_location, klass)&.first)
        end
        names.each { |name| Reloader.remove_feature(name) }
      end

      def files
        @files ||= {}
      end

      def track(name, entry)
        (@old_entries || {}).each_value { |running| running[:nested] << name if running[:nested] }
        files[name] = entry
      end

      ##
      # Resets the ActiveSupport::Concern modules first defined in the files. Unlike classes
      # they are kept on reload, so that classes including them keep working and namespaces
      # keep their constants, but their state is reset so the files can define them again.
      #
      def reset_concerns(names)
        return unless defined?(::ActiveSupport::Concern)

        ObjectSpace.each_object(::Module) do |mod|
          # Module#=== doesn't call mod, which can be a DeprecatedConstantProxy that warns on any call.
          next unless ::ActiveSupport::Concern === mod && (name = Reloader.send(:constant_name, mod))
          next unless names.include?(Object.const_source_location(name)&.first)
          Reloader.reset_concern(mod) if Object.const_get(name).equal?(mod)
        rescue NameError
          next
        end
      end

      ##
      # Returns the classes in the object space (without singleton classes when it walks the class tree).
      #
      def object_classes(&block)
        klasses = all_classes
        klasses = klasses.filter_map(&block) if block
        Set.new(klasses)
      end

      ##
      # Follows a method past the versions that a library prepended or wrote in Ruby, to the
      # one Class defines natively, or nil when there is none.
      #
      def native_class_method(method)
        method = method.super_method while method && (method.owner != ::Class || method.source_location)
        method
      end

      # Ruby's own Class#subclasses (Ruby 3.1+), so a version that ActiveSupport prepends to hide
      # reloaded classes is bypassed. CRuby only: other engines keep the heap scan until their
      # subclass lists are known to be complete.
      SUBCLASSES = if RUBY_ENGINE == 'ruby' && ::Class.method_defined?(:subclasses)
                     native_class_method(::Class.instance_method(:subclasses))
                   end
      private_constant :SUBCLASSES

      ##
      # Returns the named modules in the heap that aren't classes.
      #
      def heap_modules
        ObjectSpace.each_object(::Module).select { |mod| !(::Class === mod) && Reloader.send(:constant_name, mod) }
      end

      ##
      # Scans the heap for classes, where the class tree walk isn't used.
      #
      def heap_classes
        ObjectSpace.each_object(::Class).to_a
      end

      if SUBCLASSES
        ##
        # Walks the class tree down from BasicObject, which is several times faster than
        # scanning the heap. It leaves out singleton classes, which have no constant to remove.
        #
        def all_classes
          classes = [::BasicObject]
          index = 0
          while (klass = classes[index])
            classes.concat(SUBCLASSES.bind_call(klass))
            index += 1
          end
          classes
        end
      else
        alias all_classes heap_classes
      end

      ##
      # Returns a list of object space classes that are not included in "snapshot".
      #
      def new_classes(snapshot)
        classes = all_classes
        # The snapshot keeps its classes alive, so the same count means no class is new.
        return Set.new if classes.size == snapshot.size
        Set.new(classes - snapshot.to_a)
      end
    end
  end
end
