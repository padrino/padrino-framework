module Padrino
  module Helpers
    ##
    # Helpers related to rendering within templates (i.e partials).
    #
    module RenderHelpers
      ##
      # Render a partials with collections support.
      #
      # @param [String] template
      #   Relative path to partial template.
      # @param [Hash] options
      #   Options hash for rendering options.
      # @option options [Object] :object
      #   Object rendered in partial.
      # @option options [Array<Object>] :collection
      #   Partial is rendered for each object in this collection.
      # @option options [Hash] :locals ({})
      #   Local variables accessible in the partial.
      # @option options [Symbol] :engine
      #   Explicit rendering engine to use for this partial.
      #
      # @return [String] The html generated from this partial.
      #
      # @example
      #   partial 'photo/item', object: @photo
      #   partial 'photo/item', collection: @photos
      #   partial 'photo/item', locals: { foo: :bar }
      #   partial 'photo/item', engine: :erb
      #
      # @note If using this from Sinatra, pass explicit +:engine+ option
      #
      def partial(template, options = {}, &block)
        options = { layout: false }.update(options)
        explicit_engine = options.delete(:engine)

        path, _, name = template.to_s.rpartition(File::SEPARATOR)
        template_path = path.empty? ? :"_#{name}" : :"#{path}#{File::SEPARATOR}_#{name}"
        item_name = name.partition('.').first.to_sym

        items, counter =
          if options[:collection].respond_to?(:inject)
            [options.delete(:collection), 0]
          else
            [[options.delete(:object)], nil]
          end

        locals = (options.delete(:locals) || {}).dup
        # Look the template up once for the whole collection, on the first item (an empty collection
        # looks nothing up), with the content type and locale in effect then; when render is
        # Padrino::Rendering's own: a render that wraps it (a mailer's, which sets its views) gets
        # the name. With raise_exceptions: false and nothing found, each item looks it up as before.
        # (Kernel#method itself: an app may have a helper named method. A render reached only
        # through method_missing has no Method, so it isn't Padrino's own.)
        render_method =
          begin
            ::Kernel.instance_method(:method).bind_call(self, :render) unless explicit_engine
          rescue NameError
            nil
          end
        resolve = defined?(Padrino::Rendering::InstanceMethods) && render_method&.owner == Padrino::Rendering::InstanceMethods
        items.each_with_object(SafeBuffer.new) do |item, html|
          if resolve
            resolve = false
            resolved_path, resolved_engine = resolve_template(template_path, options)
            template_path, explicit_engine = resolved_path, resolved_engine if resolved_path
          end
          locals[item_name] = item if counter || item
          locals["#{item_name}_counter".to_sym] = counter += 1 if counter
          content =
            if block_given?
              concat_content(render(explicit_engine, template_path, options.dup, locals) { capture_html(&block) })
            else
              render(explicit_engine, template_path, options.dup, locals) # Sinatra's render takes options out
            end
          html.safe_concat content if content
        end
      end
      alias render_partial partial

      def self.included(base)
        return if base.instance_methods.include?(:render) || base.private_instance_methods.include?(:render)

        base.class_eval do
          raise "gem 'tilt' is required" unless defined?(::Tilt)

          def render(engine, file = nil, options = {}, locals = nil, &block)
            options = options.reject { |key, _| key == :layout }
            engine, file = file, engine if file.nil?
            template_engine = engine ? ::Tilt[engine] : ::Tilt.default_mapping[file]
            raise "Engine #{engine.inspect} is not registered with Tilt" unless template_engine
            unless File.file?(file.to_s)
              engine_extensions = ::Tilt.default_mapping.extensions_for(template_engine)
              file = Dir.glob("#{file}.{#{engine_extensions.join(',')}}").first || raise("Template '#{file}' not found")
            end
            template = template_engine.new(file.to_s, options)
            template.render(options[:scope] || self, locals, &block)
          end
        end
      end
    end
  end
end
