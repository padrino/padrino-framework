require 'mail'
require 'padrino-support/utils'

module Mail # @private
  class Message # @private
    include Sinatra::Templates
    include Padrino::Rendering if defined?(Padrino::Rendering)
    include Padrino::Helpers::RenderHelpers if defined? Padrino::Helpers::RenderHelpers
    include Padrino::Helpers if defined?(Padrino::Helpers)
    attr_reader :template_cache
    attr_accessor :mailer_name, :message_name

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

    def self.warn_mail_message_deprecation # @private
      # Padrino::Utils.warn_deprecated warns once; this skips the stack walk after the first time.
      return if @_deprecation_warned

      @_deprecation_warned = true
      location = Kernel.caller_locations(2).find do |loc|
        path = loc.path
        path && !path.start_with?(__dir__) && !path.include?('/sinatra/base.rb') && !path.match?(%r{/padrino-(helpers|core)(-[^/]+)?/lib/})
      end
      Padrino::Utils.warn_deprecated(
        "Using Padrino's extensions on Mail::Message",
        "Use Padrino's mailer or email helpers instead",
        location
      )
    end
    private_class_method :warn_mail_message_deprecation

    def initialize_with_app(*args, &block)
      # Check if we have an app passed into initialize
      if args[0].respond_to?(:views) && args[0].respond_to?(:reload_templates?)
        warn_mail_message_deprecation
        app                       = args.shift
        @_views                   = File.join(app.views, 'mailers')
        reload_flag               = app.reload_templates?
      else
        @_views                   = File.expand_path('./mailers')
        reload_flag               = true
      end
      self.class.instance_variable_set(:@_reload_templates, reload_flag)
      self.reload_templates = reload_flag

      initialize_template_settings!

      initialize_without_app(*args, &block)
    end
    alias initialize_without_app initialize
    alias initialize initialize_with_app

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
      warn_mail_message_deprecation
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
    #  text_part { render('multipart/basic.text') }
    #
    def text_part(value = nil, &block)
      warn_mail_message_deprecation unless value.nil?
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
      warn_mail_message_deprecation unless value.nil?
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
    #  mail = Mail.new do
    #    part content_type: 'multipart/alternative', content_disposition: 'inline' do |p|
    #      p.part content_type: 'text/plain', body: "test text\nline #2"
    #      p.part content_type: 'text/html', body: "<b>test</b> HTML<br/>\nline #2"
    #    end
    #  end
    #
    def part(params = {}, &block)
      part_block = params.delete(:part_block)
      params = params.merge(content_type: Padrino::Mailer::Mime.content_type(params[:content_type])) if params[:content_type]
      new_part =
        if @_padrino_mailer_owned
          part = Mail::Part.allocate
          part.instance_variable_set(:@_padrino_mailer_owned, true)
          part.send(:initialize, params)
          part
        else
          Mail::Part.new(params)
        end
      new_part.instance_variable_set(:@_views, @_views)
      new_part.instance_variable_set(:@_mailer_views, false)
      new_part.instance_variable_set(:@_locals, @_locals)
      new_part.class.instance_variable_set(:@_reload_templates, reload_templates?)
      new_part.reload_templates = reload_templates?
      new_part.instance_eval(&part_block) if part_block
      yield new_part if block_given?
      add_part(new_part)
      new_part
    end

    def do_delivery_with_logging
      logger.debug "Sending email to: #{destinations.join(' ')}"
      encoded.each_line { |line| logger << "  #{line.strip}" } if logger.debug?
      do_delivery_without_logging
    end

    if Padrino.respond_to?(:logger)
      alias do_delivery_without_logging do_delivery
      alias do_delivery do_delivery_with_logging
    end

    ##
    # Sinatra and Padrino compatibility.
    #
    def settings
      warn_mail_message_deprecation
      self.class
    end

    ##
    # Sinatra almost compatibility.
    #
    # Not warned: padrino-helpers' rendering calls it on every message to set up a template engine.
    def self.set(name, value)
      singleton_class.class_eval do
        define_method(name) { value } unless method_defined?(name)
      end
    end

    ##
    # Sets the message defined template path to the given view path.
    #
    def views(value)
      warn_mail_message_deprecation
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
      @template_cache = value ? Sinatra::TemplateCache.new : SharedTemplateCache.new(self.class)
    end

    ##
    # Sets the local variables available within the message template.
    #
    def locals(value)
      warn_mail_message_deprecation
      @_locals = value
    end

    ##
    # Returns the templates for this message.
    #
    def self.templates
      @_templates ||= {}
    end

    ##
    # Sets the message defined template path to the given view path.
    #
    def self.views=(value)
      warn_mail_message_deprecation
      @_views = value
    end

    ##
    # Returns the template view path defined for this message.
    #
    def self.views
      @_views
    end

    ##
    # Modify whether templates should be reloaded (for development).
    #
    def self.reload_templates=(value)
      warn_mail_message_deprecation
      @_reload_templates = value
    end

    ##
    # Returns true if the templates will be reloaded; false otherwise.
    #
    def self.reload_templates?
      @_reload_templates
    end

    ##
    # Return the path of this file, only for compatibility with Sinatra rendering methods.
    #
    def self.caller_locations
      [[__dir__, 1]]
    end

    ##
    # Return the default encoding.
    #
    def self.default_encoding
      'utf-8'
    end

    ##
    # Modify the default attributes for this message (if not explicitly specified).
    #
    def defaults=(attributes)
      warn_mail_message_deprecation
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

    # A template is rendered for the type, and Mail makes a part of the body as it is when a part or a file joins it.
    # It reads a body that is set after its transfer encoding as already encoded.
    def in_setting_order(settings) # @private
      order = %i[type setting body part file encoding]
      settings.sort_by.with_index { |(name, _), index| [order.index(setting_kind(name)), index] }.to_h
    end
    private :in_setting_order

    # No constants for these names: templates see those of their message ahead of an app's own.
    def setting_kind(name) # @private
      case name
      when :content_type then :type
      when :body, :partial, :render then :body
      when :text_part, :html_part, :add_part, :part then :part
      when :add_file then :file
      when /\Acontent.transfer.encoding\z/i then :encoding
      else :setting
      end
    end
    private :setting_kind

    # Tells what a default sets by calling a method. Any other is an attribute of the message (charset) or a header.
    def calls_method?(name) # @private
      %i[type body part file].include?(setting_kind(name)) || %i[delivery_method headers locals provides via views].include?(name)
    end
    private :calls_method?

    def add_default_body(defaults) # @private
      # A template that the message provides in several types makes its own parts.
      return self.defaults = defaults if parts.empty? || (provides.any? && defaults.key?(:render))

      # Mail leaves the type of the message as it was when a file joins an empty one.
      type = content_type_without_symbol unless multipart?
      self.content_type = nil if type
      add_boundary
      return if defaults.empty?

      part(content_type: type || 'text/plain') do |body|
        body.mailer_name = mailer_name
        body.message_name = message_name
        defaults.each { |name, value| body.send(name, value) }
      end
    end
    private :add_default_body

    def add_default_parts(defaults) # @private
      own_type = mime_type || 'text/plain' unless multipart? || body.empty?
      defaults.delete(:text_part) if own_type == 'text/plain' || text_part
      defaults.delete(:html_part) if own_type == 'text/html' || html_part
      # Mail would send it as plain text.
      convert_to_multipart if own_type && (defaults.keys - [:add_file]).any?
      self.defaults = defaults
    end
    private :add_default_parts

    def keeps_mail?(method) # @private
      %w[Mail::TestMailer Mail::FileDelivery Mail::LoggerDelivery].include?(method.class.name)
    end
    private :keeps_mail?

    ##
    # Emails have no session to check a token against, so forms in mailer
    # templates are built without a CSRF token.
    #
    def self.protect_from_csrf
      false
    end

    ##
    # The form builder form_for and fields_for use in mailer templates.
    #
    def self.default_builder
      'StandardFormBuilder'
    end

    ##
    # Check if we can log.
    #
    def self.logging?
      @_logging
    end

    def self.logging=(value)
      @_logging = value
    end

    ##
    # Shortcut for delivery_method. Naming the method of the app or the mailer keeps its settings.
    #
    def via(method = nil, settings = {})
      warn_mail_message_deprecation
      return delivery_method if method.nil?

      # A class of the app's own for :smtp counts as :smtp, by its name.
      own = @_own_delivery_method || delivery_method
      current = own.class
      same = current == Mail::Configuration.instance.lookup_delivery_method(method) || (method.to_s == 'smtp' && current.to_s =~ /smtp/i)
      settings.any? || !same ? delivery_method(method, settings) : @delivery_method = own
    end

    ##
    # The content type as a symbol, or sets it. A name from {Padrino::Mailer::Mime::MIME_TYPES}
    # stands for its type:
    #
    #   content_type :html # the same as content_type 'text/html'
    #   content_type       # => :html
    #
    def content_type_with_symbol(value = nil)
      warn_mail_message_deprecation if value.is_a?(Symbol)
      self.content_type = value if value
      Padrino::Mailer::Mime.mime_type(content_type_without_symbol)
    end
    alias content_type_without_symbol content_type
    alias content_type content_type_with_symbol

    # Mail also gives what the reader returned to the part it makes of the body when a file is added.
    def content_type_with_symbol=(value)
      self.content_type_without_symbol = Padrino::Mailer::Mime.content_type(value)
    end
    alias content_type_without_symbol= content_type=
    alias content_type= content_type_with_symbol=

    private

    def warn_mail_message_deprecation
      return if @_padrino_mailer_owned

      Mail::Message.send(:warn_mail_message_deprecation)
    end

    ##
    # Defines the render for the mailer utilizing the padrino 'rendering' module
    #
    def render(engine = nil, data = nil, options = {}, locals = {}, &block)
      warn_mail_message_deprecation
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

        self.body = super(engine, data, options, locals, &block) if provides.empty?
      ensure
        @_rendering = false
      end
    end

    alias original_partial partial if instance_methods.include?(:partial)
    def partial(template, options = {}, &block)
      warn_mail_message_deprecation
      raise "gem 'padrino-helpers' is required to render partials" unless respond_to?(:original_partial)
      return original_partial(template, options, &block) if @_rendering

      begin
        @_rendering = true
        output = original_partial(template, options, &block)
      ensure
        @_rendering = false
      end
      self.body = output
    end

    ##
    # Register all special template configurations Padrino has to our fake settings object.
    #
    # The settings object is the message class, so the engine settings go on Mail::Message
    # itself (Mail::Part inherits them). Each is defined once and reads the current
    # configuration, so an engine registered later is picked up by the next message.
    #
    def initialize_template_settings!
      return unless defined?(Padrino::Rendering)

      Padrino::Rendering.engine_configurations.each_key do |name|
        next if Message.singleton_class.method_defined?(name, false)

        Message.define_singleton_method(name) { Padrino::Rendering.engine_configurations[name] }
      end
    end
  end
end
