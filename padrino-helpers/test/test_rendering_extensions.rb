require_relative 'helper'
require 'open3'

describe 'Rendering Extensions' do
  describe 'for haml' do
    it 'should register HamlitHandler and not define the removed Haml 5 HamlHandler' do
      assert_equal Padrino::Helpers::OutputHelpers::HamlitHandler, Padrino::Helpers::OutputHelpers.handlers[:haml]
      refute Padrino::Helpers::OutputHelpers.const_defined?(:HamlHandler, false)
    end

    it 'should not require Haml 5 files when Haml 6 or later is loaded' do
      helpers_lib = File.expand_path('../lib', __dir__)
      support_lib = File.expand_path('../../padrino-support/lib', __dir__)
      script = <<~'RUBY'
        require 'haml'
        module BlockHaml5Requires
          def require(path)
            if path == 'haml/helpers/xss_mods' || path == 'haml/helpers/action_view_extensions'
              raise "unexpected require of Haml 5 file: #{path}"
            end
            super
          end
        end
        Kernel.prepend(BlockHaml5Requires)
        require 'padrino-helpers'
        print 'ok'
      RUBY
      out, err, status = Open3.capture3(RbConfig.ruby, '-I', helpers_lib, '-I', support_lib, '-e', script)
      assert status.success?, "expected exit 0, got #{status.exitstatus}:\n#{err}"
      assert_equal 'ok', out.lines.last
    end
  end
end
