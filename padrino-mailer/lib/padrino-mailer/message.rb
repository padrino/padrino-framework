require 'mail'
require 'padrino-mailer/mime'

module Padrino
  module Mailer
    ##
    # What {Message} and {Part} add to the mail gem's own message and part: rendering, view
    # helpers, parts given as text or blocks, and content types given by name.
    #
    module MessageMethods
      include Sinatra::Templates
      include Padrino::Rendering if defined?(Padrino::Rendering)
      include Padrino::Helpers::RenderHelpers if defined? Padrino::Helpers::RenderHelpers
      include Padrino::Helpers if defined?(Padrino::Helpers)
      attr_reader :template_cache
      attr_accessor :mailer_name, :message_name

      # The templates that messages share. Messages are often delivered from several threads, and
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

      # The template cache of a message whose app doesn't reload templates. Templates given by name
      # (a file or a named template) are compiled once and shared by every message; templates given
      # as a string stay with the message, so they don't pile up.
      class SharedTemplateCache < Sinatra::TemplateCache # @private
        TEMPLATES = LockedTemplateCache.new
        private_constant :TEMPLATES

        def fetch(engine, data, *rest, &block)
          data.is_a?(Symbol) ? TEMPLATES.fetch(engine, data, *rest, &block) : super
        end
      end

      def initialize(*args, &block)
        # Check if we have an app passed into initialize
        app = args.shift if args[0].respond_to?(:views) && args[0].respond_to?(:reload_templates?)
        @_views = app ? File.join(app.views, 'mailers') : File.expand_path('./mailers')
        self.reload_templates = app ? app.reload_templates? : true
        Message.initialize_template_settings!

        # Not super: Sinatra::Templates comes before the mail gem's class, and its initialize takes no arguments.
        ::Mail::Message.instance_method(:initialize).bind_call(self, *args, &block)
      end

      ##
      # Setup like in Sinatra/Padrino apps content_type and template lookup.
      #
      # @example
      #   # This add an email plain part if a template called bar.plain.* is found
      #   # and a HTML part if a template called bar.html.* is found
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
      #  text_part "Some text"
      #  text_part { render('multipart/basic.plain') }
      #
      def text_part(value = nil, &block)
        add_resolved_part(variable: :text_part,
                          value: value,
                          content_type: 'text/plain',
                          &block)
      end

      ##
      # Helper to add a HTML part to a multipart/alternative email. If this and
      # text_part are both defined in a message, then it will be a multipart/alternative
      # message and set itself that way.
      #
      # @example
      #  html_part "Some <b>Html</b> text"
      #  html_part { render('multipart/basic.html') }
      #
      def html_part(value = nil, &block)
        add_resolved_part(variable: :html_part,
                          value: value,
                          content_type: 'text/html',
                          &block)
      end

      def add_resolved_part(attributes = {}, &block)
        variable, value, content_type = attributes.values_at(:variable, :value, :content_type)
        if block_given? || value
          instance_variable_set "@#{variable}", self.part(content_type: content_type,
                                                          body: value,
                                                          part_block: block)
          add_multipart_alternate_header if self.send(variable)
        else
          instance_variable_get("@#{variable}") || find_first_mime_type(content_type)
        end
      end

      ##
      # Allows you to add a part in block form to an existing mail message object.
      #
      # @example
      #  email do
      #    part content_type: 'multipart/alternative', content_disposition: 'inline' do |p|
      #      p.part content_type: 'text/plain', body: "test text\nline #2"
      #      p.part content_type: 'text/html', body: "<b>test</b> HTML<br/>\nline #2"
      #    end
      #  end
      #
      def part(params = {}, &block)
        part_block = params.delete(:part_block)
        params = params.merge(content_type: Mime.content_type(params[:content_type])) if params[:content_type]
        new_part = Part.new(params)
        new_part.views(@_views)
        new_part.locals(@_locals)
        new_part.reload_templates = reload_templates?
        new_part.instance_eval(&part_block) if part_block
        yield new_part if block_given?
        add_part(new_part)
        new_part
      end

      # Mail copies the type to the part it makes of the body when a file joins it, and +content_type+ returns a name here.
      def convert_to_multipart
        type = default(:content_type)
        super
        body.parts.last.content_type = type if type
      end

      ##
      # Sinatra and Padrino compatibility.
      #
      def settings
        Message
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
        @template_cache = value ? Sinatra::TemplateCache.new : SharedTemplateCache.new
      end

      ##
      # Sets the local variables available within the message template.
      #
      def locals(value)
        @_locals = value
      end

      ##
      # Sets the content type from a name (:html or 'html') or a MIME type ('text/html').
      # If the value is empty return a symbol that represent the content type so:
      #
      #   "text/plain" => :plain
      #
      # See Padrino::Mailer::Mime for more usage informations.
      #
      def content_type(value = nil)
        self.content_type = value if value
        # What super does in the mail gem; Padrino::Rendering, which comes before it, has a content_type of its own.
        Mime.mime_type(default(:content_type))
      end

      def content_type=(value)
        super(Mime.content_type(value))
      end

      private

      ##
      # Defines the render for the mailer utilizing the padrino 'rendering' module
      #
      def render(engine = nil, data = nil, options = {}, locals = {}, &block)
        # Padrino::Rendering keeps the paths of the templates it finds in the settings, which every message shares.
        settings.reload_templates = reload_templates?
        @template_cache.clear if reload_templates?

        # render(nil, 'template', ...) as RenderHelpers#partial calls it: shift the arguments
        # the way Padrino::Rendering#render does, before defaulting to the message name.
        engine, data, options, locals = data, options, locals, {} if engine.nil? && data && !data.is_a?(Hash)
        engine ||= message_name

        if mailer_name && !engine.to_s.index('/')
          @_views = File.join(@_views, mailer_name.to_s) unless @_mailer_views
          @_mailer_views = true
          engine = engine.to_s.sub(%r{^#{mailer_name}/}, '')
        end

        # Pass the views path per render: class-level settings are shared by every message.
        # When +data+ is a Hash, Padrino::Rendering#render shifts (data, options) to (options, locals).
        if data.is_a?(Hash)
          options = @_locals || {} if !data[:locals] && options.empty?
          data = { views: @_views }.merge(data)
        else
          locals = @_locals || {} if !options[:locals] && locals.empty?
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
              add_multipart_alternate_header if html_part || p.content_type == :html
            end
          end

          self.body = own_text(super(engine, data, options, locals, &block)) if provides.empty?
        ensure
          @_rendering = false
          @_plain_text = nil
        end
      end

      # Padrino::Rendering gives every template to this one, with the file it found. ERB in a file named .plain,
      # and in what that renders, isn't escaped for HTML, unless the message or part is something else than plain text.
      def render_like_sinatra(engine, data, options = {}, *locals, &block)
        formats = data.is_a?(Symbol) ? File.basename(data.to_s).split('.').drop(1) : []
        inside = @_plain_text
        plain = inside.nil? ? formats.include?('plain') && !other_content_type? : inside
        @_plain_text = plain && engine.to_s == 'erb' && (formats & %w[html htm]).empty?
        options = options.merge(plain_text: true) if @_plain_text
        super
      ensure
        @_plain_text = inside unless inside.nil?
      end

      # Plain text isn't HTML that a template of the HTML part can take as it is.
      def own_text(output)
        @_plain_text ? output.to_str : output
      end

      # A body given to a multipart message becomes its text part.
      def other_content_type?
        has_content_type? && !mime_type.to_s.match?(%r{\A(text/plain\z|multipart/)})
      end

      def partial(template, options = {}, &block)
        raise "gem 'padrino-helpers' is required to render partials" unless defined?(super)
        return super if @_rendering

        begin
          @_rendering = true
          self.body = own_text(super)
        ensure
          @_rendering = false
          @_plain_text = nil
        end
      end
    end

    ##
    # The message that +email+ and a mailer build: the mail gem's, with what mailers use to write it.
    #
    class Message < ::Mail::Message
      include MessageMethods
      extend Padrino::Rendering::ClassMethods if defined?(Padrino::Rendering)

      # The settings of the templates of messages and their parts, as an app has them for its own.
      class << self
        attr_writer :logging, :reload_templates

        ##
        # Sinatra almost compatibility.
        #
        def set(name, value)
          singleton_class.class_eval do
            define_method(name) { value } unless method_defined?(name)
          end
        end

        ##
        # Returns the templates for this message.
        #
        def templates
          @templates ||= {}
        end

        ##
        # Returns true if the templates will be reloaded; false otherwise.
        #
        def reload_templates?
          @reload_templates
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
          @logging
        end

        ##
        # Register all special template configurations Padrino has to our fake settings object.
        #
        # Each is defined once and reads the current configuration, so an engine
        # registered later is picked up by the next message.
        #
        def initialize_template_settings! # @private
          return unless defined?(Padrino::Rendering)

          Padrino::Rendering.engine_configurations.each_key do |name|
            next if singleton_class.method_defined?(name, false)

            define_singleton_method(name) { Padrino::Rendering.engine_configurations[name] }
          end
        end
      end

      ##
      # Modify the default attributes for this message (if not explicitly specified).
      #
      def defaults=(attributes)
        @_defaults = attributes
        return unless @_defaults.is_a?(Hash)

        @_defaults.compact.each_pair do |name, value|
          if calls_method?(name.to_sym)
            # Mail empties the hash it's given for a file, and a default is for every message.
            method(name).call(value.is_a?(Hash) ? value.dup : value)
          elsif respond_to?("#{name}=")
            public_send("#{name}=", value)
          else
            default(name.to_sym, value)
          end
        end
      end

      ##
      # Sets up the message, each step winning over the ones before it: the defaults, the block, then
      # the attributes given in a call. A default body or text or HTML part comes last, for a message that has none
      # by then, and so do other parts and files. An app that keeps its mail, as in tests, keeps it whatever the
      # mailer or the message says.
      #
      def compose(defaults, attributes = {}, block_arguments = [self], mailer_settings = nil, &block) # @private
        app_delivery_method = delivery_method
        mailer_settings = mailer_settings.first if mailer_settings.is_a?(Hash)
        @_own_delivery_method = mailer_settings ? delivery_method(*mailer_settings) : app_delivery_method
        defaults, attributes = [defaults, attributes].map { |values| values.to_h.transform_keys(&:to_sym) }
        # What a render in the block needs is set before it too.
        settings = in_setting_order(defaults.reject { |name,| attributes.key?(name) }.merge(attributes.slice(:content_type, :locals, :provides, :views)))
        # Mail picks the transfer encoding itself, and reads a body that is set after one as already encoded.
        settings.reject! { |name,| setting_kind(name) == :encoding }
        self.defaults = settings.select { |name,| %i[type setting].include?(setting_kind(name)) }
        instance_exec(*block_arguments, &block) if block
        in_setting_order(attributes).each { |name, value| method(name).call(value) unless name == :content_type && multipart? }
        # An empty one would drop the files.
        add_default_body(settings.select { |name, value| setting_kind(name) == :body && ![nil, ''].include?(value) }) if self.body.empty? && parts.all?(&:attachment?)
        add_default_parts(settings.select { |name, value| %i[part file].include?(setting_kind(name)) && !value.nil? })
        @delivery_method = app_delivery_method if keeps_mail?(app_delivery_method) && !keeps_mail?(delivery_method)
      end

      ##
      # Shortcut for delivery_method. Naming the method of the app or the mailer keeps its settings.
      #
      def via(method = nil, settings = {})
        return delivery_method if method.nil?

        # A class of the app's own for :smtp counts as :smtp, by its name.
        own = @_own_delivery_method || delivery_method
        current = own.class
        same = current == ::Mail::Configuration.instance.lookup_delivery_method(method) || (method.to_s == 'smtp' && current.to_s =~ /smtp/i)
        settings.any? || !same ? delivery_method(method, settings) : @delivery_method = own
      end

      private

      # A template is rendered for the type, and Mail makes a part of the body as it is when a part or a file joins it.
      # It reads a body that is set after its transfer encoding as already encoded.
      def in_setting_order(settings)
        order = %i[type setting body part file encoding]
        settings.sort_by.with_index { |(name, _), index| [order.index(setting_kind(name)), index] }.to_h
      end

      # No constants for these names: templates see those of their message ahead of an app's own.
      def setting_kind(name)
        case name
        when :content_type then :type
        when :body, :partial, :render then :body
        when :text_part, :html_part, :add_part, :part then :part
        when :add_file then :file
        when /\Acontent.transfer.encoding\z/i then :encoding
        else :setting
        end
      end

      # Tells what a default sets by calling a method. Any other is an attribute of the message (charset) or a header.
      def calls_method?(name)
        %i[type body part file].include?(setting_kind(name)) || %i[delivery_method headers locals provides via views].include?(name)
      end

      def add_default_body(defaults)
        # A template that the message provides in several types makes its own parts.
        return self.defaults = defaults if parts.empty? || (provides.any? && defaults.key?(:render))

        # Mail leaves the type of the message as it was when a file joins an empty one.
        type = default(:content_type) unless multipart?
        self.content_type = nil if type
        add_boundary
        return if defaults.empty?

        part(content_type: type || 'text/plain') do |body|
          body.mailer_name = mailer_name
          body.message_name = message_name
          defaults.each { |name, value| body.send(name, value) }
        end
      end

      def add_default_parts(defaults)
        own_type = mime_type || 'text/plain' unless multipart? || body.empty?
        defaults.delete(:text_part) if own_type == 'text/plain' || text_part
        defaults.delete(:html_part) if own_type == 'text/html' || html_part
        # Mail would send it as plain text.
        convert_to_multipart if own_type && (defaults.keys - [:add_file]).any?
        self.defaults = defaults
      end

      def keeps_mail?(method)
        %w[Mail::TestMailer Mail::FileDelivery Mail::LoggerDelivery].include?(method.class.name)
      end

      if Padrino.respond_to?(:logger)
        def do_delivery
          logger.debug "Sending email to: #{destinations.join(' ')}"
          encoded.each_line { |line| logger << "  #{line.strip}" } if logger.debug?
          super
        end
      end
    end

    ##
    # The parts a {Message} adds with +part+, +text_part+, +html_part+ and +provides+. The ones the mail gem makes
    # from a body or a file are its own.
    #
    class Part < ::Mail::Part
      include MessageMethods

      # Helpers and templates ask the class for settings: a part has those of messages.
      class << self
        def respond_to_missing?(name, all = false)
          Message.respond_to?(name) || super
        end

        def method_missing(name, *args, &block)
          Message.respond_to?(name) ? Message.public_send(name, *args, &block) : super
        end
      end
    end
  end
end
