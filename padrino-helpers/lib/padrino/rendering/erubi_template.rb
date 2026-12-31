module Padrino
  module Rendering
    module Erubi
      module SafeBufferEnhancer
        def add_expression_result(code)
          @src << " @__in_ruby_literal = true; #{bufvar}.#{@insert || 'concat'}((" << code << ').to_s); @__in_ruby_literal = false;'
        end

        def add_expression_result_escaped(code)
          @src << " #{bufvar}.safe_concat((" << code << ').to_s);'
        end

        def add_text(text)
          @src << " #{bufvar}.safe_concat '" << text.gsub(/['\\]/, '\\\\\&') << "';" unless text.empty?
        end
      end
    end

    class SafeErubi < ::Erubi::Engine
      include Erubi::SafeBufferEnhancer

      # With plain_text: true, <%= %> gives a value as it is, for a template whose output isn't HTML.
      def initialize(input, properties = {})
        @insert = 'safe_concat' if properties[:plain_text]
        super
      end

      private

      # Erubi swaps the two methods when its :escape option is on; here `<%=` always escapes.
      def add_expression(indicator, code)
        indicator == '=' ? add_expression_result(code) : add_expression_result_escaped(code)
      end
    end

    class ErubiTemplate < Tilt::ErubiTemplate
      def precompiled_preamble(*)
        "__in_erb_template = true\n#{super}"
      end
    end
  end
end

Tilt.prefer(Padrino::Rendering::ErubiTemplate, :erb)

Padrino::Rendering.engine_configurations[:erb] = {
  bufval: '::Padrino::SafeBuffer.new',
  bufvar: '@_out_buf',
  engine_class: Padrino::Rendering::SafeErubi
}
