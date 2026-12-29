module Padrino
  class Mounter
    module ApplicationExtension
      ##
      # Shows the error of a reload that failed, as every Padrino application does with Reloader::Rack, but not
      # in one that never reloads, such as Sidekiq::Web. It goes ahead of a +call+ of the application's own.
      #
      module ReloadError
        def call(env)
          @shows_reload_error && Reloader.failed? ? Reloader.show_error(env) : super
        end
      end

      def self.extended(app)
        app.singleton_class.prepend(ReloadError)
      end

      attr_accessor :uri_root, :mounter_options, :cascade
      attr_writer :public_folder, :shows_reload_error

      def dependencies
        return [] unless app_file
        Dir.glob("#{root}/**/*.rb").delete_if { |path| path == app_file }
      end

      def prerequisites
        @__prerequisites ||= []
      end

      def app_file
        @__app_file ||= trace_method(:app_file) { mounter_options[:app_file] }
      end

      def root
        @__root ||= trace_method(:root) { File.expand_path("#{app_file}/../") }
      end

      def public_folder
        @public_folder ||= trace_method(:public_folder) { '' }
      end

      def app_name
        @__app_name ||= mounter_options[:app_name] || Inflections.underscore(self.to_s).to_sym
      end

      def setup_application!
        @configured ||= trace_method(:setup_application!) do
          $LOAD_PATH.concat(prerequisites)
          require_dependencies if root.start_with?(Padrino.root)
          true
        end
      end

      private

      def require_dependencies
        Padrino.require_dependencies(dependencies, track: Reloader.track?(self), app: true)
      end

      def trace_method(method_name)
        value = baseclass.send(method_name) if baseclass != self && baseclass.respond_to?(method_name)
        value || yield
      end

      def baseclass
        @__baseclass ||= respond_to?(:superclass) ? superclass : self
      end
    end
  end
end
