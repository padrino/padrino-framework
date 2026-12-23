module Padrino
  ##
  # Holds setup-oriented methods for Padrino::Application.
  #
  module ApplicationSetup
    def self.registered(app)
      app.extend(ClassMethods)
    end

    module ClassMethods
      ##
      # Defines default settings for Padrino application.
      #
      def default_configuration!
        set :app_file, File.expand_path(caller_files.first || $PROGRAM_NAME)
        set :app_name, Inflections.underscore(settings).to_sym

        set :environment, Padrino.env
        set :reload, proc { development? }
        set :logging, proc { development? }

        set :method_override, true
        set :default_builder, 'StandardFormBuilder'

        default_paths
        default_security
        global_configuration
        setup_prerequisites
      end

      ##
      # Setup the application by registering initializers, load paths and logger.
      # Invoked automatically when an application is first instantiated.
      #
      # @return [TrueClass]
      #
      def setup_application!
        return if @_configured
        require_dependencies
        default_routes
        default_errors
        setup_locale
        precompile_routes!
        @_configured = true
      end

      def precompile_routes?
        settings.respond_to?(:precompile_routes) && settings.precompile_routes?
      end

      def precompile_routes!
        compiled_router.prepare!
        compiled_router.engine.compile!
      end

      private

      def default_paths
        set :locale_path,   proc { Dir.glob File.join(root, 'locale/**/*.{rb,yml}') }
        set :views,         proc { File.join(root, 'views') }

        set :uri_root,      '/'
        set :public_folder, proc {
          app_public = Padrino.root('public', uri_root)
          File.exist?(app_public) ? app_public : Padrino.root('public')
        }
        set :base_url, 'http://localhost'
      end

      def default_security
        # Rack::Protection::PathTraversal turns %2F into / before routing, so a param that carries an encoded
        # slash (/files/a%2Fb) no longer matches its route. Static files don't need it: static_file? serves only
        # files inside public_folder (or the shared public/ for a sub-path mount). Route params keep any ../
        # segments, so an app that builds a file path from params should check it.
        set :protection, except: :path_traversal
        set :sessions, false
        set :protect_from_csrf, false
        @_default_protect_from_csrf = method(:protect_from_csrf)
        set :report_csrf_failure, false
        set :allow_disabled_csrf, false
      end

      ##
      # Applies global padrino configuration blocks to current application.
      #
      def global_configuration
        Padrino.global_configurations.each do |configuration|
          class_eval(&configuration)
        end
      end

      def setup_prerequisites
        prerequisites.concat(default_prerequisites).uniq!
        skeleton_models = Thread.current.thread_variable_get(:padrino_skeleton_models)
        return Padrino.require_dependencies(prerequisites) unless skeleton_models

        setup_skeleton_prerequisites(skeleton_models)
      end

      def setup_skeleton_prerequisites(skeleton_models)
        model_paths, other_paths = prerequisites.partition { |path| app_model_prerequisite?(path) }
        return Padrino.require_dependencies(prerequisites) if model_paths.empty?

        first_error = nil
        begin
          without_error_logs { Padrino.require_dependencies(prerequisites, log: false) }
          return
        rescue NameError
          raise
        rescue StandardError => e
          first_error = e
        end

        unless Padrino::Reloader.enabled?
          model_paths.flat_map { |glob| Dir.glob(glob) }.each do |file|
            expanded = File.expand_path(file)
            real = File.realpath(file) rescue nil
            next if $LOADED_FEATURES.include?(expanded) || (real && $LOADED_FEATURES.include?(real))
            Padrino::Reloader.send(:remove_classes_defined_in, expanded)
          end
        end

        begin
          Padrino.require_dependencies(other_paths, log: false)
        rescue StandardError, ScriptError
          Padrino.logger.exception(first_error, :short) if Padrino.logger.respond_to?(:exception)
          raise first_error
        end
        skeleton_models.concat(model_paths)
      rescue StandardError, ScriptError => e
        Padrino.logger.exception(e, :short) if !e.equal?(first_error) && Padrino.logger.respond_to?(:exception)
        raise
      end

      def app_model_prerequisite?(path)
        prefix = settings.root.end_with?('/') ? settings.root : "#{settings.root}/"
        rel = path.to_s.delete_prefix(prefix)
        rel == 'models.rb' || rel.start_with?('models/') || rel.include?('/models/') || rel.end_with?('/models.rb')
      end

      def without_error_logs
        logger = Padrino.logger
        if logger && !logger.frozen? && logger.respond_to?(:level) && logger.respond_to?(:level=)
          previous = logger.level
          changed = true
          logger.level = Padrino::Logger::Levels[:fatal]
        end
        yield
      ensure
        logger.level = previous if changed
      end

      ##
      # Returns globs of default paths of application prerequisites.
      #
      def default_prerequisites
        [
          '/models.rb',
          '/models/**/*.rb',
          '/lib.rb',
          '/lib/**/*.rb'
        ].map { |glob| File.join(settings.root, glob) }
      end

      # Overrides the default middleware for Sinatra based on Padrino conventions.
      # Also initializes the application after setting up the middleware.
      def setup_default_middleware(builder)
        setup_sessions builder
        builder.use Sinatra::ExtendedRack           if defined?(EventMachine)
        builder.use Padrino::ShowExceptions         if show_exceptions?
        builder.use Padrino::Logger::Rack, uri_root if Padrino.logger && logging?
        builder.use Padrino::Reloader::Rack         if reload?
        builder.use Rack::MethodOverride            if method_override?
        builder.use Rack::Head
        # Only once per reset!, which clears both the filters and @extensions.
        register Padrino::Flash unless @extensions.include?(Padrino::Flash)
        setup_protection builder
        setup_host_authorization builder if host_authorization_set?
        setup_csrf_protection builder
        setup_application!
      end

      ##
      # Sinatra 4.1+ checks the Host header against its host_authorization
      # setting. Its default permits only local hosts in development, so
      # Padrino applies the setting only when it is set to a Hash on the app,
      # a Padrino application it inherits from or in Padrino.configure_apps,
      # and apps that don't set it keep answering any host.
      #
      def host_authorization_set?
        respond_to?(:setup_host_authorization, true) &&
          method(:host_authorization).owner != Sinatra::Base.singleton_class &&
          host_authorization.is_a?(Hash)
      end

      ##
      # We need to add almost __sinatra__ images.
      #
      def default_routes
        configure :development do
          get '*__sinatra__/:image.png' do
            halt 404 unless %w[404 500].include?(params[:image])
            content_type :png
            send_file("#{__dir__}/../images/#{params[:image]}.png")
          end
        end
      end

      ##
      # This log errors for production environments.
      #
      def default_errors
        configure :production do
          return if errors.key?(::Exception)

          error ::Exception do
            logger.exception env['sinatra.error']
            halt(500, { 'content-type' => 'text/html' }, ['<h1>Internal Server Error</h1>'])
          end
        end
      end

      def setup_locale
        return unless defined? I18n

        Reloader.special_files += locale_path
        I18n.load_path << locale_path
        I18n.reload!
      end

      # allow custome session management
      def setup_sessions(builder)
        if sessions.is_a?(Hash) && sessions[:use]
          builder.use sessions[:use], sessions[:config] || {}
        else
          super
        end
      end

      # sets up csrf protection for the app
      def setup_csrf_protection(builder)
        check_csrf_protection_dependency
        check_csrf_protection_default
        return unless protect_from_csrf?

        options = options_for_csrf_protection_setup
        options.merge!(protect_from_csrf) if protect_from_csrf.is_a?(Hash)
        builder.use(options[:except] ? Padrino::AuthenticityToken : Rack::Protection::AuthenticityToken, options)
      end

      # returns the options used in the builder for csrf protection setup
      def options_for_csrf_protection_setup
        options = { logger: logger }
        if report_csrf_failure? || allow_disabled_csrf?
          options.merge!(
            reaction: :report,
            report_key: 'protection.csrf.failed'
          )
        end
        options
      end

      # warn if the protect_from_csrf is active but sessions are not
      def check_csrf_protection_dependency
        return unless protect_from_csrf? && !sessions? && !defined?(Padrino::IGNORE_CSRF_SETUP_WARNING)

        warn(<<~ERROR)
          `protect_from_csrf` is activated, but `sessions` seem to be off. To enable csrf
          protection, use:

              enable :sessions

          or deactivate protect_from_csrf:

              disable :protect_from_csrf

          If you use a different session store, ignore this warning using:

              # in boot.rb:
              Padrino::IGNORE_CSRF_SETUP_WARNING = true
        ERROR
      end

      # warn once if sessions are on but the app never set protect_from_csrf: setting
      # it, even to false, replaces the method default_security defined
      def check_csrf_protection_default
        return if @_csrf_default_warned || method(:protect_from_csrf) != @_default_protect_from_csrf || !sessions? || protect_from_csrf?

        @_csrf_default_warned = true
        warn(<<~WARNING)
          WARNING! #{self} has `sessions` on but `protect_from_csrf` off. From Padrino 1.0,
          CSRF protection will be on whenever sessions are. To turn it on now, use:

              enable :protect_from_csrf

          and send the token with every POST, PUT, PATCH and DELETE request (Padrino's form
          helpers add it to forms; the `csrf_token` helper returns it for other requests). To
          keep it off and silence this warning, use:

              disable :protect_from_csrf

          (in the app, or in `Padrino.configure_apps` to keep it off for every app).
        WARNING
      end
    end
  end
end
