require 'padrino-support'
require 'padrino-core/path_router' unless defined?(PathRouter)
require 'padrino-core/ext/sinatra'
require 'padrino-core/filter'

module Padrino
  ##
  # Padrino provides advanced routing definition support to make routes and
  # url generation much easier. This routing system supports named route
  # aliases and easy access to url paths. The benefits of this is that instead
  # of having to hard-code route urls into every area of your application, now
  # we can just define the urls in a single spot and then attach an alias
  # which can be used to refer to the url throughout the application.
  #
  module Routing
    # Defines common content-type alias mappings.
    CONTENT_TYPE_ALIASES = { htm: :html } unless defined?(CONTENT_TYPE_ALIASES)
    # Defines the available route priorities supporting route deferrals.
    ROUTE_PRIORITY = { high: 0, normal: 1, low: 2 } unless defined?(ROUTE_PRIORITY)
    # What without_extra_slashes gives for a path that doesn't end in a slash.
    NO_EXTRA_SLASHES = [].freeze unless defined?(NO_EXTRA_SLASHES)
    # Guards lazy creation of each application's per-app router Mutex.
    ROUTER_LOCK_MUTEX = Mutex.new unless defined?(ROUTER_LOCK_MUTEX) # @private

    # Raised when a route was invalid or cannot be processed.
    class UnrecognizedException < RuntimeError; end

    # Raised when block arity was nonzero and was not same with
    # captured parameter length.
    class BlockArityError < ArgumentError
      def initialize(path, block_arity, required_arity)
        super "route block arity does not match path '#{path}' (#{block_arity} for #{required_arity})"
      end
    end

    class Parent < String
      attr_reader :map, :optional, :options

      alias optional? optional

      def initialize(value, options = {})
        super(value.to_s)
        options   = options.dup
        @map      = options.delete(:map)
        @optional = options.delete(:optional)
        @options  = options
      end
    end

    class << self
      ##
      # Main class that register this extension.
      #
      def registered(app)
        app.send(:include, InstanceMethods)
        app.extend(ClassMethods)
      end
      alias included registered

      ##
      # Gives the filter back, unless it's one that Sinatra made before +app+ registered this. Sinatra keeps
      # those in a form of its own, and matches their paths by other rules than Padrino's routes: a filter for
      # '/admin' wouldn't run for '/admin/', which the route serves.
      #
      # @api private
      def runnable_filter(filter, app)
        return filter unless filter.is_a?(Array)

        raise TypeError, "Padrino::Routing can't run a before or after filter that #{app} already had. Register " \
                         'it first: above the filters, in the parent class if they are there, and above other ' \
                         'extensions, since some of them add filters'
      end

      ##
      # Decodes the %XX escapes in a request path, %2F included; a '+' stays a
      # plus, as it does for the router and Sinatra. Returns a new UTF-8 string
      # and leaves +path+ untouched.
      #
      # Invalid UTF-8 (such as '/%ff') is kept byte for byte, so the result's
      # +valid_encoding?+ is false: replacing it would name a different file.
      # The router matches no route for such a path; callers that compare the
      # result with Regexps scrub it first.
      #
      # @example
      #   Padrino::Routing.decode_path('/caf%C3%A9/a+b') # => "/café/a+b"
      #
      # @api private
      def decode_path(path)
        Rack::Utils.unescape_path(path.b).force_encoding(Encoding::UTF_8)
      end

      ##
      # Decodes a request path into the form routes are matched against: like
      # decode_path, but an encoded slash stays '%2F' (from '%2F' or '%2f'), so
      # it can't split a path segment. Invalid UTF-8 and malformed escapes are
      # kept as they are; the router matches no route for such a path.
      #
      # @example
      #   Padrino::Routing.decode_route_path('/%70osts%2F1') # => "/posts%2F1"
      #
      # @api private
      def decode_route_path(path)
        decode_route_path_with_slashes(path).first
      end

      ##
      # decode_route_path, and the character offsets in its result of each '%2F' that stands for an
      # encoded slash in +path+ (nil when there is none), as opposed to a '%2F' that decoding '%252F'
      # gives, so the router turns only those back into '/' in the values it captures.
      #
      # @api private
      def decode_route_path_with_slashes(path)
        segments = path.b.split(/%2F/i, -1).map { |segment| decode_path(segment) }
        slash_offsets = nil
        if segments.size > 1
          slash_offsets = []
          offset = 0
          segments[0...-1].each do |segment|
            offset += segment.length
            slash_offsets << offset
            offset += 3
          end
        end
        [segments.join('%2F').force_encoding(Encoding::UTF_8), slash_offsets]
      end

      ##
      # The forms a request path is compared in, router form first: as the
      # router matches it (decode_route_path), fully decoded (decode_path), and
      # the router form decoded again. Route params are decoded once; the last
      # form keeps checks covering a path whose double-decoded form they refuse. Invalid UTF-8 is scrubbed so Regexps can match it;
      # duplicates are dropped. +route_path+ is decode_route_path(path), for a
      # caller that has it already.
      #
      # @example
      #   Padrino::Routing.path_forms('/files%252Freport') # => ["/files%2Freport", "/files/report"]
      #
      # @api private
      def path_forms(path, route_path = decode_route_path(path))
        return [route_path.scrub] unless path.include?('%')

        [route_path, decode_path(path), decode_path(route_path)].map(&:scrub).uniq
      end

      ##
      # Whether +pattern+ (a Regexp, String or anything with ===) matches +path+, a
      # decoded form of a request path. A Regexp fixed to an encoding the path can't be
      # read in (/n with non-ASCII bytes) doesn't match it, as in Sinatra.
      #
      # @api private
      def path_match?(pattern, path)
        pattern === path
      rescue Encoding::CompatibilityError
        false
      end

      ##
      # Whether +pattern+ matches a request value. Servers give headers as binary strings, which a
      # Regexp with non-ASCII characters can't be compared with, so their bytes are read in the
      # encoding of the Regexp; those that aren't valid in it are replaced, as in a path.
      #
      # @api private
      def header_match?(pattern, value)
        return pattern === value unless pattern.is_a?(Regexp) && pattern.fixed_encoding? && value.is_a?(String)

        pattern.match?(value.dup.force_encoding(pattern.encoding).scrub)
      end

      ##
      # Whether a provides condition for +types+ accepts +format+, a Symbol
      # decoded from the router form. :any accepts only the name of a
      # file extension with a registered MIME type, which the route answers with.
      #
      # @example
      #   Padrino::Routing.provided_format?(%i[html json], :json) # => true
      #   Padrino::Routing.provided_format?([:any], :nosuchext)  # => false
      #   Padrino::Routing.provided_format?([:any], :'text/plain') # => false
      #
      # @api private
      def provided_format?(types, format)
        types.include?(format) || (types.include?(:any) && !::Rack::Mime.mime_type(".#{format}", nil).nil?)
      end

      ##
      # Whether an app with +settings+ answers a format its provides
      # conditions don't accept with 406 itself (treat_format_as_accept),
      # instead of handing the request on.
      #
      # @api private
      def treat_format_as_accept?(settings)
        settings.respond_to?(:treat_format_as_accept) && settings.treat_format_as_accept ? true : false
      end

      ##
      # A path with trailing slashes also counts with none and with one, as the
      # router serves '/posts/' from a '/posts' route. A path that doesn't end
      # in a slash gives [], and a path of slashes only gives ['', '/'].
      #
      # @example
      #   Padrino::Routing.without_extra_slashes('/posts//') # => ["/posts", "/posts/"]
      #
      # @api private
      def without_extra_slashes(path)
        return NO_EXTRA_SLASHES unless path.end_with?('/')

        index = path.rindex(%r{[^/]})
        stripped = index ? path[0..index] : ''
        [stripped, "#{stripped}/"]
      end

      ##
      # Yields the forms the router may serve a request path as, without
      # knowing the route: each of +forms+ (path_forms) and, for each form
      # found, the form without its trailing slashes and with one
      # (without_extra_slashes), and the form up to the last dot of its last
      # segment, as a route can capture what follows as a format. Walking
      # those in turn gives the form up to each such dot. Each form is yielded
      # once, as it is found, so a caller can stop early. Returns an
      # Enumerator without a block.
      #
      # @example
      #   Padrino::Routing.served_forms(['/feed.json//']).to_a # => ["/feed.json//", "/feed.json", "/feed.json/", "/feed"]
      #
      # @api private
      def served_forms(forms)
        return enum_for(__method__, forms) unless block_given?

        seen = {}
        queue = forms.dup
        while (form = queue.shift)
          next if seen.key?(form)

          seen[form] = true
          yield form
          queue.concat(without_extra_slashes(form).reject(&:empty?))
          slash = form.rindex('/').to_i
          last = form.rindex('.')
          queue << form[0, last] if last && last > slash
        end
      end
    end

    # Class methods responsible for enhanced routing for controllers.
    module ClassMethods
      ##
      # Method to organize our routes in a better way.
      #
      # @param [Array] args
      #   Controller arguments.
      #
      # @yield []
      #   The given block will be used to define the routes within the
      #   Controller.
      #
      # @example
      #   controller :admin do
      #     get :index do; ...; end
      #     get :show, with: :id  do; ...; end
      #   end
      #
      #   url(:admin_index) # => "/admin"
      #   url(:admin_show, id: 1) # "/admin/show/1"
      #
      # @example Using named routes follow the sinatra way:
      #   controller '/admin' do
      #     get '/index' do; ...; end
      #     get '/show/:id' do; ...; end
      #   end
      #
      # @example Supply +:provides+ to all controller routes:
      #   controller provides: [:html, :xml, :json] do
      #     get :index do; "respond to html, xml and json"; end
      #     post :index do; "respond to html, xml and json"; end
      #     get :foo do; "respond to html, xml and json"; end
      #   end
      #
      # @example Specify parent resources in padrino with the +:parent+ option on the controller:
      #   controllers :product, :parent => :user do
      #     get :index do
      #       # url is generated as "/user/#{params[:user_id]}/product"
      #       # url_for(:product, :index, user_id: 5) => "/user/5/product"
      #     end
      #     get :show, with: :id do
      #       # url is generated as "/user/#{params[:user_id]}/product/show/#{params[:id]}"
      #       # url_for(:product, :show, user_id: 5, id: 10) => "/user/5/product/show/10"
      #     end
      #   end
      #
      # @example Specify conditions to run for all routes:
      #   controller conditions: { protect: true } do
      #     def self.protect(protected)
      #       condition do
      #         halt 403, 'No secrets for you!' unless params[:key] == 's3cr3t'
      #       end if protected
      #     end
      #
      #     # This route will only return "secret stuff" if the user goes to
      #     # `/private?key=s3cr3t`.
      #     get("/private") { 'secret stuff' }
      #
      #     # And this one, too!
      #     get("/also-private") { 'secret stuff' }
      #
      #     # But you can override the conditions for each route as needed.
      #     # This route will be publicly accessible without providing the
      #     # secret key.
      #     get :index, protect: false do
      #       'Welcome!'
      #     end
      #
      #     # A controller block nested in this one inherits these conditions; its own
      #     # `conditions:`, and each route's options, win over them key by key.
      #   end
      #
      # @example Supply default values:
      #   controller lang: :de do
      #     get :index, map: '/:lang' do
      #       params[:lang] == :de
      #     end
      #   end
      #
      # In a controller, before and after filters are scoped and don't
      #   affect other controllers or the main app.
      # In a controller, layouts are scoped and don't affect other
      #   controllers or the main app.
      #
      # @example
      #   controller :posts do
      #     layout :post
      #     before { foo }
      #     after  { bar }
      #   end
      #
      def controller(*args, &block)
        if block_given?
          with_new_options(*args) { instance_eval(&block) }
        elsif extensions.any?
          include(*args)
        end
      end
      alias controllers controller

      ##
      # Add a before filter hook.
      #
      # @see #construct_filter
      #
      def before(*args, &block)
        add_filter :before, &(args.empty? ? block : construct_filter(*args, &block))
      end

      ##
      # Add an after filter hook.
      #
      # @see #construct_filter
      #
      def after(*args, &block)
        add_filter :after, &(args.empty? ? block : construct_filter(*args, &block))
      end

      ##
      # Adds a filter hook to a request.
      #
      def add_filter(type, &block)
        filters[type] << block
      end

      ##
      # Creates a filter to process before/after the matching route.
      #
      # @param [Array] args
      #
      # @example We are be able to filter with String path
      #   before('/') { 'only to :index' }
      #   get(:index} { 'foo' } # => filter match only before this.
      #   get(:main) { 'bar' }
      #
      # @example is the same of
      #   before(:index) { 'only to :index' }
      #   get(:index} { 'foo' } # => filter match only before this.
      #   get(:main) { 'bar' }
      #
      # @example it works only for the given controller
      #   controller :foo do
      #     before(:index) { 'only to for :foo_index' }
      #     get(:index} { 'foo' } # => filter match only before this.
      #     get(:main) { 'bar' }
      #   end
      #
      #   controller :bar do
      #     before(:index) { 'only to for :bar_index' }
      #     get(:index} { 'foo' } # => filter match only before this.
      #     get(:main) { 'bar' }
      #   end
      #
      # @example if filters based on a symbol or regexp
      #   before :index, /main/ do; ... end
      #   # => match only path that are  +/+ or contains +main+
      #
      # @example filtering everything except an occurrence
      #   before except: :index do; ...; end
      #
      # @example you can also filter using a request param
      #   before agent: /IE/ do; ...; end
      #   # => match +HTTP_USER_AGENT+ containing +IE+
      #
      # @see http://padrinorb.com/guides/controllers/route-filters/
      #
      def construct_filter(*args, &block)
        options = args.last.is_a?(Hash) ? args.pop.dup : {}
        if (except = options.delete(:except))
          raise 'You cannot use :except with other options specified' unless args.empty? && options.empty?
          except = Array(except).dup
          options = except.last.is_a?(Hash) ? except.pop : {}
        end
        Filter.new(!except, @_controller, options, Array(except || args), &block)
      end

      ##
      # Provides many parents with shallowing.
      #
      # @param [Symbol] name
      #   The parent name.
      #
      # @param [Hash] options
      #   Additional options.
      #
      # @example
      #   controllers :product do
      #     parent :shop, optional: true, map: "/my/stand"
      #     parent :category, optional: true
      #     get :show, with: :id do
      #       # generated urls:
      #       #   "/product/show/#{params[:id]}"
      #       #   "/my/stand/#{params[:shop_id]}/product/show/#{params[:id]}"
      #       #   "/my/stand/#{params[:shop_id]}/category/#{params[:category_id]}/product/show/#{params[:id]}"
      #       # url_for(:product, :show, id: 10) => "/product/show/10"
      #       # url_for(:product, :show, shop_id: 5, id: 10) => "/my/stand/5/product/show/10"
      #       # url_for(:product, :show, shop_id: 5, category_id: 1, id: 10) => "/my/stand/5/category/1/product/show/10"
      #     end
      #   end
      #
      def parent(name = nil, options = {})
        return super() unless name
        defaults = { optional: false, map: name.to_s }
        options = defaults.merge(options)
        @_parent = Array(@_parent) + [Parent.new(name, options)]
      end

      ##
      # Using PathRouter, for features and configurations.
      #
      # @example
      #   router.add('/greedy/:greed')
      #   router.recognize('/simple')
      #
      def router
        @router ||= PathRouter.new
        block_given? ? yield(@router) : @router
      end
      alias urls router

      def compiled_router
        return @router if defined?(@router) && @router && !(defined?(@deferred_routes) && @deferred_routes)

        router_lock.synchronize do
          if defined?(@deferred_routes) && (pending = @deferred_routes)
            pending.each do |routes|
              routes.each do |(route, dest)|
                route.to(&dest)
                route.before_filters.flatten!(1)
                route.after_filters.flatten!(1)
              end
            end
            @deferred_routes = nil
          end
          router
        end
      end

      def deferred_routes
        @deferred_routes ||= ROUTE_PRIORITY.map { [] }
      end

      def reset_router!
        router_lock.synchronize do
          @deferred_routes = nil
          # Keep only the provides formats of conditions no route has taken yet (provides_format).
          @_provided_formats&.keep_if { |cond, _| @conditions.any? { |pending| pending.equal?(cond) } }
          router.reset!
        end
      end

      ##
      # Recognize a given path.
      #
      # @param [String] path
      #   The path to recognize, percent-encoded or not, without a query string.
      #
      # @return [Array(Symbol, Hash), nil]
      #   Returns controller and query params, or nil when no route matches the path.
      #
      # @example Giving a controller like:
      #   controller :foo do
      #     get :bar, map: 'foo-bar-:id'; ...; end
      #   end
      #
      # @example You should be able to reverse:
      #   MyApp.url(:foo_bar, id: :mine)
      #   # => /foo-bar-mine
      #
      # @example Into this:
      #   MyApp.recognize_path('foo-bar-mine')
      #   # => [:foo_bar, { id: :mine }]
      #
      def recognize_path(path)
        @router.recognize_path(path)
      end

      ##
      # Instance method for url generation.
      #
      # @option options [String] :fragment
      #   An addition to url to identify a portion of requested resource (i.e #something).
      # @option options [String] :anchor
      #   Synonym for fragment.
      #
      # @example
      #   url(:show, id: 1)
      #   url(:show, name: 'test', id: 24)
      #   url(:show, 1)
      #   url(:controller_name, :show, id: 21)
      #   url(:controller_show, id: 29)
      #   url(:index, fragment: 'comments')
      #
      def url(*args)
        params = args.last.is_a?(Hash) ? args.pop.dup : {}
        fragment = params.delete(:fragment) || params.delete(:anchor)
        path = make_path_with_params(args, value_to_param(params))
        rebase_url(fragment ? "#{path}##{fragment}" : path)
      end
      alias url_for url

      ##
      # Returns absolute url. By default adds 'http://localhost' before generated url.
      # To change that `set :base_url, 'http://example.com'` in your app.
      #
      def absolute_url(*args)
        base_url + url(*args)
      end

      def get(path, *args, &block)
        conditions = @conditions.dup
        get_route = route('GET', path, *args, &block)

        @conditions = conditions
        head_route = route('HEAD', path, *args, &block)
        head_route.get_route = get_route
        head_route
      end

      def put(path, *args, &block) route 'PUT', path, *args, &block end
      def post(path, *args, &block) route 'POST', path, *args, &block end
      def delete(path, *args, &block) route 'DELETE', path, *args, &block end
      def head(path, *args, &block) route 'HEAD', path, *args, &block end
      def options(path, *args, &block) route 'OPTIONS', path, *args, &block end
      def patch(path, *args, &block) route 'PATCH', path, *args, &block end
      def link(path, *args, &block) route 'LINK', path, *args, &block end
      def unlink(path, *args, &block) route 'UNLINK', path, *args, &block end

      def rebase_url(url)
        if url.start_with?('/')
          new_url = +''
          new_url << conformed_uri(:@_conformed_base_uri, ENV['RACK_BASE_URI']) if ENV['RACK_BASE_URI']
          new_url << conformed_uri(:@_conformed_uri_root, uri_root) if defined?(uri_root)
          new_url << url
        else
          url.empty? ? '/' : url
        end
      end

      ##
      # The project's shared public/ for an app mounted under a sub-path whose
      # public folder is the default public/<uri_root>. Static files and asset
      # stamps fall back to it for files public/<uri_root> doesn't have. Nil for
      # standalone Sinatra apps that only register Padrino::Routing.
      #
      # @api private
      def shared_public_folder
        return unless respond_to?(:uri_root) && Padrino.respond_to?(:root)
        return if uri_root.nil? || uri_root == '/' || !public_folder

        Padrino.root('public') if File.expand_path(public_folder) == Padrino.root('public', uri_root)
      end

      ##
      # Processes the existing path and prepends the 'parent' parameters onto the route
      # Used for calculating path in route method.
      #
      def process_path_for_parent_params(path, parent_params)
        parent_prefix = parent_params.flatten.compact.uniq.map do |param|
          map  = (param.respond_to?(:map) && param.map ? param.map : param.to_s)
          part = "#{map}/:#{Inflections.singularize(param)}_id/"
          part = "(#{part})?" if param.respond_to?(:optional) && param.optional?
          part
        end

        [parent_prefix, path].flatten.join('')
      end

      private

      def router_lock
        (@_router_lock if defined?(@_router_lock)) || ROUTER_LOCK_MUTEX.synchronize { @_router_lock ||= Mutex.new }
      end

      # temporary variables named @_parent, @_provides, @_use_format, @_cache, @_expires, @_map, @_conditions, @_accepts, @_params
      CONTROLLER_OPTIONS = %i[parent provides use_format cache expires map conditions accepts params].freeze

      # Saves controller options, yields the block, restores controller options.
      def with_new_options(*args)
        original = {}
        options = args.last.is_a?(Hash) ? args.pop.dup : {}
        options[:conditions] = @_conditions.merge(options[:conditions] || {}) if @_conditions
        # params: nil allows no params, as it does on a route; an absent option inherits any enclosing controller's params:.
        if options.key?(:params)
          options[:params] = [] if options[:params].nil?
        elsif defined?(@_params) && !@_params.nil?
          options[:params] = @_params
        end

        CONTROLLER_OPTIONS.each { |key| replace_instance_variable(original, "@_#{key}", options.delete(key)) }
        replace_instance_variable(original, :@_controller, args)
        replace_instance_variable(original, :@_defaults, options)
        replace_instance_variable(original, :@filters, before: @filters[:before].dup, after: @filters[:after].dup)
        replace_instance_variable(original, :@layout, @layout)

        yield
      ensure
        original.each do |key, value|
          instance_variable_set(key, value)
        end
      end

      # Sets instance variable by name and saves the original value in the given hash
      def replace_instance_variable(original, name, value)
        original[name] = instance_variable_get(name)
        instance_variable_set(name, value)
      end

      # Searches compiled router for a path responding to args and makes a path with params.
      def make_path_with_params(args, params)
        names, params_array = args.partition { |arg| arg.is_a?(Symbol) }
        name = names[0, 2].join(' ').to_sym
        compiled_router.path(name, *(params_array << params))
      rescue PathRouter::InvalidRouteException
        raise Padrino::Routing::UnrecognizedException, "Route mapping for url(#{name.inspect}) could not be found"
      end

      # Parse params from the url method
      def value_to_param(object)
        case object
        when Array
          object.map { |item| value_to_param(item) }.compact
        when Hash
          object.each_with_object({}) do |(key, value), all|
            next all if value.nil?
            all[key] = value_to_param(value)
          end
        when NilClass
          nil
        else
          object.respond_to?(:to_param) ? object.to_param : object
        end
      end

      # Add prefix slash if its not present and remove trailing slashes.
      def conform_uri(uri_string)
        uri_string.gsub(%r{^(?!/)(.*)}, '/\1').gsub(%r{/+$}, '')
      end

      # conform_uri, remembered in +ivar+ for the last value it was given (the base URI and
      # uri_root rarely change). The memo is a frozen [value, result] pair, replaced whole.
      def conformed_uri(ivar, uri_string)
        memo = instance_variable_get(ivar)
        return memo[1] if memo && memo[0] == uri_string

        memo = [uri_string.dup.freeze, conform_uri(uri_string).freeze].freeze
        instance_variable_set(ivar, memo)
        memo[1]
      end

      ##
      # Rewrite default routes.
      #
      # @example
      #   get :index                                       # => "/"
      #   get :index, '/'                                  # => "/"
      #   get :index, map: '/'                             # => "/"
      #   get :show, '/show-me'                            # => "/show-me"
      #   get :show,  map: '/show-me'                      # => "/show-me"
      #   get '/foo/bar'                                   # => "/show"
      #   get :index, parent: :user                        # => "/user/:user_id/index"
      #   get :show, with: :id, parent: :user              # => "/user/:user_id/show/:id"
      #   get :show, with: :id                             # => "/show/:id"
      #   get [:show, :id]                                 # => "/show/:id"
      #   get :show, with: [:id, :name]                    # => "/show/:id/:name"
      #   get [:show, :id, :name]                          # => "/show/:id/:name"
      #   get :list, provides: :js                         # => "/list.{:format,js)"
      #   get :list, provides: :any                        # => "/list(.:format)"
      #   get :list, provides: [:js, :json]                # => "/list.{!format,js|json}"
      #   get :list, provides: [:html, :js, :json]         # => "/list(.{!format,js|json})"
      #   get :list, priority: :low                        # Defers route to be last
      #   get :index, host: 'admin.example.com'            # Only for that host (a String, Regexp or Array)
      #   get /pattern/, name: :foo, generate_with: '/foo' # Generates :foo as /foo
      def route(verb, path, *args, &block)
        options =
          case args.size
          when 2
            args.last.merge(map: args.first)
          when 1
            map = args.shift if args.first.is_a?(String)
            if args.first.is_a?(Hash)
              map ? args.first.merge(map: map) : args.first
            else
              { map: map || args.first }
            end
          when 0
            {}
          else raise
          end

        route_options = options.dup
        route_options[:provides] = @_provides if @_provides
        route_options[:accepts]  = @_accepts if @_accepts
        route_options[:params] = @_params unless @_params.nil? || route_options.include?(:params)

        # Add Sinatra condition to check rack-protection failure.
        if respond_to?(:protect_from_csrf) && protect_from_csrf && (report_csrf_failure || allow_disabled_csrf)
          route_options[:csrf_protection] = route_options.fetch(:csrf_protection, true)
        end

        path, *route_options[:with] = path if path.is_a?(Array)
        action = path
        path, name, route_parents, options, route_options = *parse_route(path, route_options, verb)
        options = @_conditions.merge(options) if @_conditions

        method_name = "#{verb} #{path}"
        unbound_method = generate_method(method_name.to_sym, &block)

        block_arity = block.arity
        block = if block_arity.zero?
                  proc { |request, _| unbound_method.bind(request).call }
                else
                  proc { |request, block_params| unbound_method.bind(request).call(*block_params) }
                end

        invoke_hook(:route_added, verb, path, block)

        path[0, 0] = '/' if path == '(.:format)?'
        route = router.add(verb, path, route_options)
        route.source_location = unbound_method.source_location
        route.name = name if name
        route.action = action
        priority_name = options.delete(:priority) || :normal
        priority = ROUTE_PRIORITY[priority_name] or raise("Priority #{priority_name} not recognized, try #{ROUTE_PRIORITY.keys.join(', ')}")
        route.cache = options.key?(:cache) ? options.delete(:cache) : @_cache
        route.cache_expires = options.key?(:expires) ? options.delete(:expires) : @_expires
        route.parent = route_parents&.count == 1 ? route_parents.first : route_parents
        route.host = options.delete(:host) if options.key?(:host)
        route.user_agent = options.delete(:agent) if options.key?(:agent)

        if options.key?(:default_values)
          defaults = options.delete(:default_values)
          # route.options[:default_values] = defaults if defaults
          route.default_values = defaults if defaults
        end

        options.delete_if do |option, captures|
          if route.significant_variable_names.include?(option.to_s)
            route.capture[option] = Array(captures).first
            true
          end
        end

        # Add Sinatra conditions. The params condition filters in place, so it goes last: a condition
        # failing after it would pass the next route params narrowed by a list it never accepted.
        options[:params] = options.delete(:params) if options.key?(:params)
        condition_options = nil
        options.each do |option, args|
          option = :provides_format if option == :provides
          if route.respond_to?(option)
            route.send(option, *args)
          else
            (condition_options ||= []) << [option, args]
            send(option, *args)
          end
        end
        route.condition_options = condition_options if condition_options

        conditions, @conditions = @conditions, []
        route.custom_conditions.concat(conditions)
        route.provided_formats = conditions.filter_map { |cond| @_provided_formats[cond] } if @_provided_formats

        invoke_hook(:padrino_route_added, route, verb, path, args, options, block)

        block_parameter_length = route.block_parameter_length
        if block_arity.positive? && block_parameter_length != block_arity
          raise BlockArityError.new(route.path, block_arity, block_parameter_length)
        end

        # Add Application defaults.
        route.before_filters << @filters[:before]
        route.after_filters << @filters[:after]
        if @_controller
          route.use_layout = @layout
          route.controller = Array(@_controller).join('/')
        end

        deferred_routes[priority] << [route, block]

        route
      end

      ##
      # Returns the final parsed route details (modified to reflect all
      # Padrino options) given the raw route. Raw route passed in could be
      # a named alias or a string and is parsed to reflect provides formats,
      # controllers, parents, 'with' parameters, and other options.
      #
      def parse_route(path, options, verb)
        path = path.dup if path.is_a?(String)
        route_options = {}

        if options[:params] == true
          options.delete(:params)
        elsif options.include?(:params)
          options[:params] ||= []
        end

        # We need check if path is a symbol, if that it's a named route.
        map = options.delete(:map)

        # path i.e :index or :show
        if path.is_a?(Symbol)
          name = path
          path = map&.dup || (path == :index ? '/' : path.to_s.dup)
        end

        # Build our controller
        controller = Array(@_controller).map(&:to_s)

        path = path.dup if path.is_a?(String)

        case path
        when String # path i.e "/index" or "/show"
          # Now we need to parse our 'with' params
          if (with_params = options.delete(:with))
            path = process_path_for_with_params(path, with_params)
          end

          # Now we need to parse our provides
          options.delete(:provides) if options[:provides].nil?

          options.delete(:accepts) if options[:accepts].nil?

          if @_use_format || options[:provides]
            process_path_for_provides(path)
            # options[:add_match_with] ||= {}
            # options[:add_match_with][:format] = /[^\.]+/
          end

          absolute_map = map && map[0] == '/'

          # Now we need to add our controller path only if not mapped directly
          if controller.any? && !map && !absolute_map
            controller_path = controller.join('/')
            path.gsub!(%r{^\(/\)|/\?}, '')
            path = File.join(controller_path, path) unless @_map
          end

          # Now we need to parse our 'parent' params and parent scope.
          if !absolute_map && (parent_params = options.delete(:parent) || @_parent)
            parent_params = (Array(@_parent) + Array(parent_params)).uniq
            path = process_path_for_parent_params(path, parent_params)
          end

          # Add any controller level map to the front of the path.
          path = "#{@_map}/#{path}".squeeze('/') unless absolute_map || !@_map

          # Small reformats
          path.gsub!(%r{/\?$}, '(/)')                   # Remove index path
          path.gsub!(%r{//$}, '/')                      # Remove index path
          path[0, 0] = '/' if path !~ %r{^\(?/}         # Paths must start with a /
          path.sub!(%r{/(\))?$}, '\\1') if path != '/'  # Remove latest trailing delimiter
          path.gsub!(%r{/(\(\.|$)}, '\\1')              # Remove trailing slashes
          path.squeeze!('/')
        when Regexp
          route_options[:path_for_generation] = options.delete(:generate_with) if options.key?(:generate_with)
        end

        name = options.delete(:route_name) if name.nil? && options.key?(:route_name)
        name = options.delete(:name) if name.nil? && options.key?(:name)
        if name
          controller_name = controller.join('_')
          name = "#{controller_name} #{name}".to_sym unless controller_name.empty?
        end

        options[:default_values] = @_defaults unless options.key?(:default_values)

        [path, name, parent_params, options, route_options]
      end

      ##
      # Processes the existing path and appends the 'with' parameters onto the route
      # Used for calculating path in route method.
      #
      def process_path_for_with_params(path, with_params)
        File.join(path, Array(with_params).map do |step|
          step.is_a?(String) ? step : step.inspect
        end.join('/'))
      end

      ##
      # Processes the existing path and appends the 'format' suffix onto the route.
      # Used for calculating path in route method.
      #
      def process_path_for_provides(path)
        path << '(.:format)?' unless path[-11, 11] == '(.:format)?'
      end

      ##
      # Allows routing by MIME-types specified in the URL or ACCEPT header.
      #
      # By default, if a non-provided mime-type is specified in a URL, the
      # route will not match an thus return a 404.
      #
      # Setting the :treat_format_as_accept option to true allows treating
      # missing mime types specified in the URL as if they were specified
      # in the ACCEPT header and thus return 406.
      #
      # If no type is specified, the first in the provides-list will be
      # returned.
      #
      # @example
      #   get "/a", provides: [:html, :js]
      #   # => GET /a      => :html
      #   # => GET /a.js   => :js
      #   # => GET /a.xml  => 404
      #
      #   get "/b", provides: [:html]
      #   # => GET /b; ACCEPT: html => html
      #   # => GET /b; ACCEPT: js   => 406
      #
      #   enable :treat_format_as_accept
      #   get "/c", provides: [:html, :js]
      #   # => GET /c.xml => 406
      #
      def provides(*types)
        @_use_format = true
        provides_format(*types)
      end

      # Each route records the formats of its provides conditions (PathRouter::Route#provided_formats).
      def provides_format(*types)
        mime_types = types.map { |type| mime_type(CONTENT_TYPE_ALIASES[type] || type) }
        condition do
          return provides_format?(types, params[:format].to_s.scrub.to_sym) if params[:format]

          accepts = request.accept.map(&:to_str)
          # Per rfc2616-sec14:
          # Assume */* if no ACCEPT header is given.
          catch_all = accepts.delete('*/*')

          return provides_any?(accepts) if types.include?(:any)

          accepts = accepts.empty? ? mime_types.slice(0, 1) : (accepts & mime_types)

          type = accepts.first && (mime_symbol(accepts.first) || accepts.first)
          type ||= catch_all && types.first

          accept_format = CONTENT_TYPE_ALIASES[type] || type
          if types.include?(accept_format)
            content_type(accept_format || :html)
          else
            catch_all ? true : halt(406)
          end
        end
        (@_provided_formats ||= {}.compare_by_identity)[@conditions.last] = types
        @conditions
      end

      ##
      # Allows routing by Media type.
      #
      # @example
      #   get "/a", accepts: [:html, :js]
      #   # => GET /a CONTENT_TYPE text/html => :html
      #   # => GET /a CONTENT_TYPE text/javascript => :js
      #   # => GET /a CONTENT_TYPE application/xml => 406
      #
      def accepts(*types)
        mime_types = types.map { |type| mime_type(CONTENT_TYPE_ALIASES[type] || type) }
        condition do
          halt 406 unless mime_types.include?(request.media_type)
          content_type(mime_symbol(request.media_type) || request.media_type)
        end
      end

      ##
      # Implements checking for rack-protection failure flag when
      # `report_csrf_failure` is enabled.
      #
      # @example
      #   post("/", csrf_protection: false)
      #
      def csrf_protection(enabled)
        return unless enabled
        condition do
          if request.env['protection.csrf.failed']
            message = settings.protect_from_csrf.is_a?(Hash) && settings.protect_from_csrf[:message] || 'Forbidden'
            halt(403, message)
          end
        end
      end
    end

    ##
    # Instance methods related to recognizing and processing routes and serving static files.
    #
    module InstanceMethods
      ##
      # Instance method for URL generation.
      #
      # @example
      #   url(:show, id: 1)
      #   url(:show, name: :test)
      #   url(:show, 1)
      #   url("/foo", false, false)
      #
      # @see Padrino::Routing::ClassMethods#url
      #
      def url(*args)
        if args.first.is_a?(String)
          url_path = settings.rebase_url(args.shift)
          if args.empty?
            url_path
          else
            # Delegate sinatra-style urls to Sinatra. Ex: url("/foo", false, false)
            # https://sinatra.run/intro#Generating%20URLs
            super url_path, *args
          end
        else
          # Delegate to Padrino named route URL generation.
          settings.url(*args)
        end
      end
      alias url_for url

      ##
      # Returns absolute url. Calls Sinatra::Helpers#uri to generate protocol version, hostname and port.
      #
      # @example
      #   absolute_url(:show, id: 1)  # => http://example.com/show?id=1
      #   absolute_url(:show, 24)     # => https://example.com/admin/show/24
      #   absolute_url('/foo/bar')    # => https://example.com/admin/foo/bar
      #   absolute_url('baz')         # => https://example.com/admin/foo/baz
      #
      def absolute_url(*args)
        url_path = args.shift
        if url_path.is_a?(String) && !url_path.start_with?('/')
          url_path = request.env['PATH_INFO'].rpartition('/').first << '/' << url_path
        end
        uri url(url_path, *args), true, false
      end

      def recognize_path(path)
        settings.recognize_path(path)
      end

      ##
      # Returns the current path within a route from specified +path_params+.
      #
      def current_path(*path_params)
        if path_params.last.is_a?(Hash)
          path_params[-1] = params.merge(path_params[-1])
        else
          path_params << params
        end

        path_params[-1] = Utils.symbolize_keys(path_params[-1])
        @route.path(*path_params)
      end

      ##
      # Returns the current route
      #
      # @example
      #   -if route.controller == :press
      #     %li=show_article
      #
      def route
        @route
      end

      ##
      # This is mostly just a helper so request.path_info isn't changed when
      # serving files from the public directory. An app mounted under a sub-path
      # falls back to the shared public/ for files missing from public/<uri_root>.
      #
      def static_file?(path_info)
        return unless (public_dir = settings.public_folder)
        file = Routing.decode_path(path_info)
        [File.expand_path(public_dir), settings.shared_public_folder].compact.each do |dir|
          path = "#{dir}#{file}"
          next unless Rack::Utils.valid_path?(path)
          path = File.expand_path(path)
          return path if path.start_with?("#{dir}/") && File.file?(path)
        end
        nil
      end

      #
      # Method for deliver static files.
      #
      def static!(options = {})
        if (path = static_file?(request.path_info))
          env['sinatra.static_file'] = path
          cache_control(*settings.static_cache_control) if settings.static_cache_control?
          headers(settings.static_headers) if settings.respond_to?(:static_headers?) && settings.static_headers?
          send_file(path, options)
        end
      end

      ##
      # Return the request format, this is useful when we need to respond to
      # a given Content-Type.
      #
      # @param [Symbol, nil] type
      #
      # @param [Hash] params
      #
      # @example
      #   get :index, :provides => :any do
      #     case content_type
      #       when :js    then ...
      #       when :json  then ...
      #       when :html  then ...
      #     end
      #   end
      #
      def content_type(type = nil, params = {})
        return @_content_type unless type
        super(type, params)
        @_content_type = type
      end

      private

      def provides_any?(formats)
        type = formats.filter_map { |format| mime_symbol(format) || (:html if ::Rack::Mime.match?('text/html', format)) }.first || :html
        content_type(CONTENT_TYPE_ALIASES[type] || type)
      end

      def provides_format?(types, format)
        return content_type(format || :html) if Routing.provided_format?(types, format)

        # Per rfc2616-sec14:
        # Answer with 406 if accept is given but types to not match any provided type.
        halt 406 if Routing.treat_format_as_accept?(settings)
        false
      end

      def mime_symbol(media_type)
        extension = ::Rack::Mime::MIME_TYPES.key(media_type)
        extension&.sub(/\./, '')&.to_sym
      end

      def filter!(type, base = settings)
        filter! type, base.superclass if base.superclass.respond_to?(:filters)
        base.filters[type].each { |block| instance_eval(&Routing.runnable_filter(block, base)) }
      end

      # Runs the app's before filters for the route being tried. Each runs to its end at most once
      # for a level of routes, so one with no match on a route, or that passed on it, gets another
      # chance on the next, and a request that ends up elsewhere doesn't run them again.
      def before_filter!(base = settings)
        before_filter!(base.superclass) if base.superclass.respond_to?(:filters)
        base.filters[:before].each do |block|
          next if @_ran_filters[block]
          next if Filter::SKIPPED.equal?(instance_eval(&Routing.runnable_filter(block, base)))

          @_ran_filters[block] = true
          @_params_after_filters = Sinatra::IndifferentHash[@params]
        end
      end

      # Returns only the route- and controller-level filters on +route_list+, excluding app-level
      # filters of +type+ on +settings+ and every ancestor that defines +filters+ (which
      # +before_filter!+ and +filter!+ already run).
      def route_filters(route_list, type)
        return route_list if route_list.empty?

        result = route_list
        cls = settings
        while cls.respond_to?(:filters)
          own = cls.filters[type]
          result -= own unless own.empty?
          return result if result.empty?

          cls = cls.superclass
        end
        result
      end

      def dispatch!
        @_ran_filters = {}.compare_by_identity
        # force_encoding changes strings in place, and middleware can pass frozen ones or keep the containers.
        @params = copy_params(Sinatra::IndifferentHash[@request.params])
        force_encoding(@params)
        invoke do
          static! if settings.static? && (request.get? || request.head?)
          route!
        end
      rescue ::Exception => e
        catch(:pass) { before_filter! } if e.is_a? ::Sinatra::NotFound
        invoke { handle_exception!(e) }
      ensure
        begin
          filter! :after unless env['sinatra.static_file']
        rescue ::Exception => e
          # The error page is already set, so this error can't replace it; log it instead of losing it.
          if @env['sinatra.error']
            logger.exception(e) if logger.respond_to?(:exception)
          else
            invoke { handle_exception!(e) }
          end
        end
      end

      def route!(base = settings, pass_block = nil, level_params = nil)
        Thread.current['padrino.instance'] = self
        first_time = true
        params_before_level = level_params || Sinatra::IndifferentHash[@params]

        routes = base.compiled_router.call(@request) do |route, params, path_params|
          # ceiling: a route skipped here for its host or agent still counts for the 405 check below;
          # drop those routes from +routes+ before the check to answer 404 instead.
          next if route.host && !host_matches?(route.host)
          next if route.user_agent && !Routing.header_match?(route.user_agent, @request.user_agent)
          # The before filters run again for a parent app's routes, so they start from params as the first level did.
          @params = Sinatra::IndifferentHash[params_before_level] if level_params && first_time
          original_params, parent_layout = Sinatra::IndifferentHash[@params], @layout
          returned_pass_block = invoke_route(route, params, path_params, first_time)
          pass_block = returned_pass_block if returned_pass_block
          first_time = false if first_time
          # The next route starts from what the app's before filters made of params, as in Sinatra.
          @params, @layout = @_params_after_filters || original_params, parent_layout
          clear_content_type unless @pinned_response
        end

        unless routes.empty?
          verb = request.request_method
          candidacies, allows = routes.partition { |route| route.verb == verb }
          if candidacies.empty?
            response['Allow'] = allows.map(&:verb).uniq.join(', ')
            halt 405
          end
        end

        if base.superclass.respond_to?(:router)
          route!(base.superclass, pass_block, params_before_level)
          return
        end

        route_eval(&pass_block) if pass_block
        route_missing
      end

      # Drops the type a route set before it passed. As in Sinatra, one an app's before filter set is
      # kept (@pinned_response), whatever the route made of it.
      def clear_content_type
        response.delete_header('content-type')
        @_content_type = nil
      end

      # Copies the hashes, arrays and frozen strings in the request's params.
      def copy_params(params)
        case params
        when String
          params.frozen? ? params.dup : params
        when Hash
          params.each_with_object(params.dup) { |(key, value), copy| copy[key] = copy_params(value) }
        when Array
          params.map { |value| copy_params(value) }
        else
          params
        end
      end

      def invoke_route(route, params, path_params, first_time)
        @_response_buffer = nil
        @_path_params = path_params
        @route = request.route_obj = route
        captured_params = captures_from_params(params)
        params_before_route = @params.dup
        @_params_after_filters = nil
        route_keys = []

        # A value the path gave wins over the query or body. A query or body value is left as the
        # before filters left it (a changed one isn't reset, a removed one isn't brought back).
        params.each do |key, value|
          next unless path_params.key?(key) || !@request.params.key?(key)
          next if value.nil? && @params.key?(key) # an empty capture doesn't clear what a before filter set

          @params[key] = value
          route_keys << key
        end

        if !captured_params.empty? && route.path.is_a?(Regexp)
          @params[:captures] = captured_params
          route_keys << 'captures'
        end

        @_ran_filters.clear if first_time
        passed = catch(:pass) do
          before_filter!
          :filtered
        end
        @pinned_response ||= !response['content-type'].nil?
        # This route's own values don't carry to the next one. A value a before filter set under a
        # name this route's path left empty is the filter's, so it stays.
        if @_params_after_filters
          route_keys.reject! { |key| params.key?(key) && params[key].nil? && !@_params_after_filters[key].nil? }
          @_params_after_filters.update(params_before_route.slice(*route_keys))
          (route_keys - params_before_route.keys).each { |key| @_params_after_filters.delete(key) }
        end
        return passed unless passed == :filtered

        catch(:pass) do
          route_filters(route.before_filters, :before).each { |block| instance_eval(&block) }
          @layout = route.use_layout if route.use_layout
          route.custom_conditions.each { |block| pass if block.bind(self).call == false }
          env['sinatra.route'] = "#{@request.request_method} #{route.sinatra_pattern}"
          route_response = route.block[self, captured_params]
          status(route_response.first) if route_response.instance_of?(Array) && route_response.first.is_a?(Integer)
          @_response_buffer = route_response.instance_of?(Array) ? route_response.last : route_response
          halt(route_response)
        ensure
          route_filters(route.after_filters, :after).each { |block| instance_eval(&block) }
        end
      end

      # A route's +host:+ is a String (compared ignoring case), a Regexp or an Array of them.
      def host_matches?(hosts, host = @request.host.to_s)
        Array(hosts).any? { |pattern| pattern.is_a?(String) ? pattern.casecmp?(host) : pattern === host }
      end

      def captures_from_params(params)
        # The router sets :captures (a Symbol) only for a Regexp without names. A query value named
        # captures is a String key, which params[:captures] would also read.
        if params.key?(:captures)
          params.delete(:captures)
        else
          # The path can give several values for a name (a splat, or a name used twice). A capture that it
          # left empty is one value for the block, so a list of the query or the body can't fill it with more.
          route.matcher.names.flat_map do |name|
            values = [params[name]].flatten
            values.size == 1 || @_path_params.key?(name) ? values : [nil]
          end
        end
      end
    end
  end
end
