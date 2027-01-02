require 'monitor'
require 'padrino-core/application/flash'
require 'padrino-core/application/routing'
require 'padrino-core/application/show_exceptions'
require 'padrino-core/application/authenticity_token'
require 'padrino-core/application/application_setup'
require 'padrino-core/application/params_protection'

module Padrino
  ##
  # Subclasses of this become independent Padrino applications
  # (stemming from Sinatra::Application).
  # These subclassed applications can be easily mounted into other
  # Padrino applications as well.
  #
  class Application < Sinatra::Base
    PROTOTYPE_LOCK = Monitor.new # @private

    register Padrino::ApplicationSetup
    register Padrino::Routing
    register Padrino::ParamsProtection

    ##
    # Returns the logger for this application.
    #
    # @return [Padrino::Logger] Logger associated with this app.
    #
    def logger
      Padrino.logger
    end

    class << self
      ##
      # Returns the logger for this application. Extensions call it on the class
      # they are registered on, so it is public here while still falling through
      # to a logger set on a superclass or registered module, and otherwise to
      # Kernel#logger (Padrino.logger).
      #
      # @return [Padrino::Logger] Logger associated with this app.
      #
      def logger
        defined?(super) ? super : Padrino.logger
      end

      def inherited(base)
        begun_at = Time.now
        super(base)
        Reloader.inherit_root(base)
        base.prerequisites.replace(self.prerequisites.dup)
        base.default_configuration!
        logger.devel :setup, begun_at, base
      end

      def callers_to_ignore
        @callers_to_ignore ||= super + PADRINO_IGNORE_CALLERS
      end

      ##
      # The instance that serves requests, built once even when the first
      # requests arrive at the same time.
      #
      def prototype
        @prototype || PROTOTYPE_LOCK.synchronize { @prototype ||= new }
      end

      ##
      # An instance to serve requests. In development, once the code was loaded again, it hands them to an
      # instance of the class that has the name of this one by then.
      #
      def new(*args, &block)
        return super unless reload?
        first = super
        front = Reloader::Front.new do
          current = Reloader.current(self) unless Reloader.failed? # or this one shows the error
          current.nil? || current.equal?(self) ? first : current.new(*args, &block)
        end
        Reloader::Wrapper.new(front, first.helpers)
      end
      ruby2_keywords :new if respond_to?(:ruby2_keywords, true)

      ##
      # Loads the code of the project again, as Padrino.reload! does when a file changed, and this
      # application, in new classes.
      #
      # An application whose files were loaded without tracking (see require_dependencies)
      # can't run them again, so it logs a warning and stays as it is.
      #
      # @return [Boolean] false if the application was left as it is.
      #
      # @example
      #   MyApp.reload!
      #
      def reload!
        unless Reloader.track?(self) && Reloader.untracked(dependencies).empty?
          logger.warn "Skipping reload of #{settings}: its files were loaded without " \
                      'reloader tracking. To reload it, add set :reload, true to the app or set ' \
                      'Padrino::Reloader.enabled = true before Padrino.load!'
          return false
        end
        Reloader.exclusively(always: true) { Reloader.load_again(app: settings) }
        true
      end

      ##
      # Resets application routes to only routes not defined by the user.
      #
      # @return [TrueClass]
      #
      # @example
      #   MyApp.reset_routes!
      #
      def reset_routes!
        reset_router!
        default_routes
        true
      end

      ##
      # Returns the routes of our app.
      #
      # @example
      #   MyApp.routes
      #
      def routes
        router.routes
      end

      ##
      # Returns an absolute path of view in application views folder.
      #
      # @example
      #   Admin.view_path 'users/index' #=> "/home/user/test/admin/views/users/index"
      #
      def view_path(view)
        File.expand_path(view, views)
      end

      ##
      # Returns an absolute path of application layout.
      #
      # @example
      #   Admin.layout_path :application #=> "/home/user/test/admin/views/layouts/application"
      #
      def layout_path(layout)
        view_path("layouts/#{layout}")
      end

      ##
      # Run the Padrino app as a self-hosted server using the first
      # available handler in Padrino::Server::Handlers.
      #
      # @see Padrino::Server#start
      #
      def run!(options = {})
        return unless Padrino.load!
        Padrino.mount(settings.to_s).to('/')
        Padrino.run!(options)
      end

      ##
      # Returns the files to load as dependencies of your Application: those matching
      # the default globs below, under the application's root. The list is built again
      # on each call, so appending to it has no effect; to load more files, override
      # the method and add them to +super+. Add file paths (expand globs with Dir.glob)
      # under Padrino.root: the reloader watches these files and reloads the application
      # when one changes.
      #
      # @return [Array<String>]
      #   paths of the files to load as dependencies
      #
      # @example
      #   class MyApp < Padrino::Application
      #     def self.dependencies
      #       super + Dir.glob(Padrino.root('uploaders', '**', '*.rb'))
      #     end
      #   end
      #
      def dependencies
        [
          'urls.rb',
          'config/urls.rb',
          'mailers/*.rb',
          'mailers.rb',
          'controllers/**/*.rb',
          'controllers.rb',
          'helpers/**/*.rb',
          'helpers.rb'
        ].flat_map { |file| Dir.glob(File.join(settings.root, file)) }
      end

      ##
      # An array of file to load before your app.rb, basically are files
      # which our app depends on.
      #
      # By default we look for files:
      #
      #   # List of default files that we are looking for:
      #   yourapp/models.rb
      #   yourapp/models/**/*.rb
      #   yourapp/lib.rb
      #   yourapp/lib/**/*.rb
      #
      # @example Adding a custom prerequisite
      #   MyApp.prerequisites << Padrino.root('my_app', 'custom_model.rb')
      #
      def prerequisites
        @_prerequisites ||= []
      end

      def default(option, *args, &block)
        set(option, *args, &block) unless respond_to?(option)
      end

      protected

      ##
      # Requires all files within the application load paths, tracked for reloading
      # only if the application can reload (see Padrino::Reloader.track?).
      #
      def require_dependencies
        Padrino.require_dependencies(dependencies, track: Reloader.track?(self), app: true)
      end
    end
  end
end
