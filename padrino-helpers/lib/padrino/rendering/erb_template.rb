require 'erb'

module Padrino
  module Rendering
    class SafeERB < ::ERB
      class Compiler < ::ERB::Compiler
        def add_insert_cmd(out, content)
          out.push('@__in_ruby_literal = true')
          super
          out.push('@__in_ruby_literal = false')
        end
      end

      def make_compiler(trim_mode)
        Compiler.new(trim_mode)
      end

      def set_eoutvar(compiler, eoutvar = '_erbout')
        compiler.put_cmd = "#{eoutvar}.safe_concat"
        compiler.insert_cmd = "#{eoutvar}.concat"
        compiler.pre_cmd = ["#{eoutvar} = ::Padrino::SafeBuffer.new"]
        compiler.post_cmd = ["#{eoutvar}.force_encoding(__ENCODING__)"]
      end
    end

    # SafeERB with plain_text: true, as SafeErubi has it.
    class PlainTextERB < SafeERB
      def set_eoutvar(compiler, eoutvar = '_erbout')
        super
        compiler.insert_cmd = compiler.put_cmd
      end
    end

    ##
    # Without the :safe_buffer option, which Padrino's configuration below sets, it's Tilt's own
    # ERB template: Tilt uses this class for every ERB template in the process.
    #
    class ERBTemplate < Tilt::ERBTemplate
      def prepare
        super
        return unless options[:safe_buffer]
        options[:trim] = '<>' if options[:trim] != false && (options[:trim].nil? || options[:trim] == true)

        @engine = (options[:plain_text] ? PlainTextERB : SafeERB).new(data, trim_mode: options[:trim] || nil, eoutvar: @outvar)
      end

      def precompiled_preamble(locals)
        original = super
        return original unless options[:safe_buffer]
        "__in_erb_template = true\n#{original}"
      end
    end
  end
end

Tilt.prefer(Padrino::Rendering::ERBTemplate, :erb)

Padrino::Rendering.engine_configurations[:erb] = {
  safe_buffer: true,
  outvar: '@_out_buf'
}
