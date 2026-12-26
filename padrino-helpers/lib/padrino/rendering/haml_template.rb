if defined?(Haml::VERSION) && Gem::Version.new(Haml::VERSION) < Gem::Version.new('6')
  raise "Padrino needs Haml 6 or later, and Haml #{Haml::VERSION} is loaded. Upgrade Haml, or remove it from your Gemfile if the app does not use it."
end

module Padrino
  module Rendering
    class HamlOutputBuffer < Temple::Generators::StringBuffer
      define_options buffer_class: '::Padrino::SafeBuffer'

      def call(exp)
        [preamble, compile(exp), postamble].flatten.compact.join('; '.freeze)
      end

      def create_buffer
        "__in_hamlit_template = true; #{buffer} = #{options[:buffer_class]}.new"
      end

      def concat(str)
        "#{buffer}.safe_concat((#{str}))"
      end
    end

    class HamlTemplate < Tilt::HamlTemplate
      include SafeTemplate
    end
  end
end

Tilt.prefer(Padrino::Rendering::HamlTemplate, :haml)

Padrino::Rendering.engine_configurations[:haml] = {
  generator: Padrino::Rendering::HamlOutputBuffer,
  buffer: '@_out_buf',
  use_html_safe: true,
  disable_capture: true
}
