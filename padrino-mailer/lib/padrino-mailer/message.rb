require 'mail'
require 'padrino-mailer/mime'

module Padrino
  module Mailer
    ##
    # Shared rendering, helper, MIME, and multipart extensions included into
    # {Padrino::Mailer::Message} and {Padrino::Mailer::Part} without reopening
    # +Mail::Message+ or +Mail::Part+.
    #
    module MessageExtensions
      # Sinatra::Templates and Padrino's rendering, included in between, define these two for an app.
      MAIL_INITIALIZE = ::Mail::Message.instance_method(:initialize)
      private_constant :MAIL_INITIALIZE

      MAIL_CONTENT_TYPE = ::Mail::Message.instance_method(:content_type)
      private_constant :MAIL_CONTENT_TYPE

      TEMPLATE_SETTINGS_LOCK = Mutex.new
      private_constant :TEMPLATE_SETTINGS_LOCK

      def self.apply_to(klass)
        klass.include Sinatra::Templates if defined?(Sinatra::Templates)
        klass.include Padrino::Rendering if defined?(Padrino::Rendering)
        klass.include Padrino::Helpers::RenderHelpers if defined?(Padrino::Helpers::RenderHelpers)
        klass.include Padrino::Helpers if defined?(Padrino::Helpers)
        klass.include self
        klass.extend ClassMethods
      end

      ##
      # Class-level settings interface expected by Sinatra::Templates and
      # Padrino::Rendering.
      #
      module ClassMethods
        ##
        # Sinatra almost compatibility.
        #
        def set(name, value)
          singleton_class.class_eval do
            define_method(name) { value } unless method_defined?(name)
          end
        end

        ##
        # Returns the templates for this message class.
        #
        def templates
          @_templates ||= {}
        end

        ##
        # Sets the default template view path for this message class.
        #
        def views=(value)
          @_views = value
        end

        ##
        # Returns the default template view path for this message class.
        #
        def views
          @_views
        end

        ##
        # Modify whether templates should be reloaded (for development).
        #
        def reload_templates=(value)
          @_reload_templates = value
        end

        ##
        # Returns true if the templates will be reloaded; false otherwise.
        #
        def reload_templates?
          @_reload_templates
        end

        ##
        # Return the path of this file, only for compatibility with Sinatra rendering methods.
        #
        def caller_locations
          [[__dir__, 1]]
        end

        ##
        # Return the default encoding.
        #
        def default_encoding
          'utf-8'
        end

        ##
        # Emails have no session to check a token against, so forms in mailer
        # templates are built without a CSRF token.
        #
        def protect_from_csrf
          false
        end

        ##
        # The form builder form_for and fields_for use in mailer templates.
        #
        def default_builder
          'StandardFormBuilder'
        end

        ##
        # Check if we can log.
        #
        def logging?
          @_logging
        end

        def logging=(value)
          @_logging = value
        end
      end

      def self.included(base)
        base.attr_reader :template_cache
        base.attr_accessor :mailer_name, :message_name
      end

      def initialize(*args, &block)
        if args[0].respond_to?(:views) && args[0].respond_to?(:reload_templates?)
          app         = args.shift
          @_views     = File.join(app.views, 'mailers')
          reload_flag = app.reload_templates?
        else
          @_views     = File.expand_path('./mailers')
          reload_flag = true
        end
        self.class.instance_variable_set(:@_reload_templates, reload_flag)
        self.reload_templates = reload_flag

        initialize_template_settings!

        MAIL_INITIALIZE.bind(self).call(*args, &block)
      end

      ##
      # Setup like in Sinatra/Padrino apps content_type and template lookup.
      #
      # @example
      #   # This adds an email plain part if a template called bar.plain.* is found
      #   # and an HTML part if a template called bar.html.* is found
      #   email do
      #     from     'from@email.com'
      #     to       'to@email.com'
      #     subject  'Welcome here'
      #     provides :plain, :html
      #     render   "foo/bar"
      #   end
      #
      def provides(*formats)
        if formats.empty?
          @_provides ||= []
        else
          @_provides = formats.flatten.compact
        end
      end

      ##
      # Helper to add a text part to a multipart/alternative email. If this and
      # html_part are both defined in a message, then it will be a multipart/alternative
      # message and set itself that way.
      #
      # @example
      #   text_part "Some text"
      #   text_part { render('multipart/basic.text') }
      #
      def text_part(value = nil, &block)
        add_resolved_part(variable: :text_part,
                          value: value,
                          content_type: 'text/plain',
                          &block)
      end

      ##
      # Helper to add an HTML part to a multipart/alternative email. If this and
      # text_part are both defined in a message, then it will be a multipart/alternative
      # message and set itself that way.
      #
      # @example
      #   html_part "Some <b>Html</b> text"
      #   html_part { render('multipart/basic.html') }
      #
      def html_part(value = nil, &block)
        add_resolved_part(variable: :html_part,
                          value: value,
                          content_type: 'text/html',
                          &block)
      end

      def text_part=(msg)
        msg = Padrino::Mailer::Part.new(body: msg) if msg && !msg.is_a?(::Mail::Message)
        super(msg)
      end

      def html_part=(msg)
        msg = Padrino::Mailer::Part.new(body: msg) if msg && !msg.is_a?(::Mail::Message)
        super(msg)
      end

      def add_resolved_part(attributes = {}, &block)
        variable, value, content_type = attributes.values_at(:variable, :value, :content_type)
        if block_given? || value
          instance_variable_set "@#{variable}", part(content_type: content_type,
                                                     body: value,
                                                     part_block: block)
          add_multipart_alternate_header if send(variable)
        else
          instance_variable_get("@#{variable}") || find_first_mime_type(content_type)
        end
      end

      ##
      # Allows you to add a part in block form to an existing mail message object.
      #
      def part(params = {}, &block)
        params = params.dup
        part_block = params.delete(:part_block)
        new_part = Padrino::Mailer::Part.new(params)
        new_part.instance_variable_set(:@_views, @_views)
        new_part.instance_variable_set(:@_mailer_views, false)
        new_part.class.instance_variable_set(:@_reload_templates, reload_templates?)
        new_part.reload_templates = reload_templates?
        new_part.instance_eval(&part_block) if part_block
        yield new_part if block_given?
        add_part(new_part)
        new_part
      end

      def do_delivery
        if Padrino.respond_to?(:logger) && (log = Padrino.logger)
          log.debug "Sending email to: #{destinations.join(' ')}"
          encoded.each_line { |line| log << "  #{line.strip}" } if log.debug? && log.respond_to?(:<<)
        end
        super
      end

      ##
      # Sinatra and Padrino compatibility.
      #
      def settings
        is_a?(Padrino::Mailer::Message) ? self.class : Padrino::Mailer::Message
      end

      ##
      # Sets the message defined template path to the given view path.
      #
      def views(value)
        @_views = value
        @_mailer_views = false
      end

      ##
      # Returns true if this message reads its templates again on every render, as its app's
      # reload_templates setting said when the message was built.
      #
      def reload_templates?
        @_reload_templates
      end

      ##
      # Sets whether this message reads its templates again on every render. A message that does
      # keeps every template to itself; one that doesn't shares the templates it renders by name.
      #
      def reload_templates=(value)
        @_reload_templates = value
        @template_cache = if value
                            Sinatra::TemplateCache.new
                          else
                            Padrino::Mailer::Message::SharedTemplateCache.new(Padrino::Mailer::Message)
                          end
      end

      ##
      # Sets the local variables available within the message template.
      #
      def locals(value)
        @_locals = value
      end

      ##
      # Modify the default attributes for this message (if not explicitly specified).
      #
      def defaults=(attributes)
        @_defaults = attributes
        @_defaults.each_pair { |k, v| default(k.to_sym, v) } if @_defaults.is_a?(Hash)
      end

      ##
      # Shortcut for delivery_method with smarter SMTP overwrites.
      #
      def via(method = nil, settings = {})
        if method.nil?
          delivery_method
        elsif method.to_sym != :smtp
          delivery_method(method, settings)
        elsif method.to_sym == :smtp && (settings.any? || delivery_method.class.to_s !~ /smtp/i)
          delivery_method(method, settings)
        end
      end

      ##
      # Sets or returns the content type as a Symbol (e.g. "text/plain" => :plain).
      #
      # See Padrino::Mailer::Mime for more usage information.
      #
      def content_type(value = nil)
        if value.is_a?(Symbol)
          pair = Padrino::Mailer::Mime::MIME_TYPES.find { |_k, v| v == value }
          value = pair[0] if pair
        end
        mime = MAIL_CONTENT_TYPE.bind(self).call(value)
        Padrino::Mailer::Mime.mime_type(mime)
      end

      private

      ##
      # Defines the render for the mailer utilizing the padrino 'rendering' module.
      #
      def render(engine = nil, data = nil, options = {}, locals = {}, &block)
        locals = @_locals || {} if !options[:locals] && locals.empty?
        @template_cache.clear if reload_templates?

        # render(nil, 'template', ...) as RenderHelpers#partial calls it: shift the arguments
        # the way Padrino::Rendering#render does, before defaulting to the message name.
        engine, data, options = data, options, locals if engine.nil? && data && !data.is_a?(Hash)
        engine ||= message_name

        if mailer_name && !engine.to_s.index('/')
          @_views = File.join(@_views, mailer_name.to_s) unless @_mailer_views
          @_mailer_views = true
          engine = engine.to_s.sub(%r{^#{mailer_name}/}, '')
        end

        # Pass the views path per render: class-level settings are shared by every message.
        if data.is_a?(Hash)
          data = { views: @_views }.merge(data)
        else
          options = { views: @_views }.merge(options)
        end

        # A render nested in a template (a partial) returns its output; only the outermost one sets the body.
        return super(engine, data, options, locals, &block) if @_rendering

        begin
          @_rendering = true
          provides.each do |format|
            part do |p|
              p.content_type(format)
              p.send(:render, engine, data, options, locals, &block)
              add_multipart_alternate_header if html_part || provides.include?(:html)
            end
          end

          self.body = super(engine, data, options, locals, &block) if provides.empty?
        ensure
          @_rendering = false
        end
      end

      def partial(template, options = {}, &block)
        raise "gem 'padrino-helpers' is required to render partials" unless defined?(super)
        return super if @_rendering

        begin
          @_rendering = true
          output = super
        ensure
          @_rendering = false
        end
        self.body = output
      end

      ##
      # Register all special template configurations Padrino has on Padrino::Mailer::Message.
      #
      # Each is defined once and reads the current configuration, so an engine registered
      # later is picked up by the next message.
      #
      def initialize_template_settings!
        return unless defined?(Padrino::Rendering)

        TEMPLATE_SETTINGS_LOCK.synchronize do
          Padrino::Rendering.engine_configurations.each_key do |name|
            next if Padrino::Mailer::Message.singleton_class.method_defined?(name, false)

            Padrino::Mailer::Message.define_singleton_method(name) { Padrino::Rendering.engine_configurations[name] }
          end
        end
      end
    end

    ##
    # Subclass of +Mail::Message+ carrying Padrino's template rendering,
    # multipart helpers, and delivery extensions without reopening +Mail::Message+.
    #
    class Message < ::Mail::Message
      # The template cache of a message whose app doesn't reload templates. Templates given by name
      # (a file or a named template) are compiled once for the class and shared by its messages;
      # templates given as a string stay with the message, so they don't pile up.
      class SharedTemplateCache < Sinatra::TemplateCache # @private
        def initialize(owner)
          super()
          @owner = owner
        end

        def fetch(engine, data, *rest, &block)
          return super unless data.is_a?(Symbol)

          @shared ||= @owner.shared_template_cache
          @shared.fetch(engine, data, *rest, &block)
        end

        # Message#to_yaml dumps every instance variable; keep the class's templates and lock out of it.
        def encode_with(coder); end
      end

      # The cache a class's messages share. Messages are often delivered from several threads, and
      # on JRuby writing to a Hash from two threads at once can raise, so it takes a lock. It compiles
      # outside the lock, so two threads may compile one template; the first one stored is kept.
      class LockedTemplateCache # @private
        def initialize
          @cache = {}
          @lock = Mutex.new
        end

        def fetch(*key)
          @lock.synchronize { return @cache[key] if @cache.key?(key) }
          template = yield
          @lock.synchronize { @cache.fetch(key) { @cache[key] = template } }
        end
      end

      SHARED_TEMPLATE_CACHE_LOCK = Mutex.new # @private

      def self.shared_template_cache # @private
        SHARED_TEMPLATE_CACHE_LOCK.synchronize { @_shared_template_cache ||= LockedTemplateCache.new }
      end

      MessageExtensions.apply_to(self)
    end

    ##
    # Subclass of +Mail::Part+ carrying Padrino's rendering and MIME helpers
    # for multipart messages built by {Padrino::Mailer::Message}.
    #
    class Part < ::Mail::Part
      MessageExtensions.apply_to(self)
    end
  end
end
