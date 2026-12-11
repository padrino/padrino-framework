require_relative 'helper'
require 'open3'

describe 'Rendering Extensions' do
  describe 'for haml' do
    it 'should render haml_tag correctly' do
      skip unless Padrino::Helpers::OutputHelpers.handlers[:haml].to_s == 'Padrino::Helpers::OutputHelpers::HamlHandler'

      mock_app do
        get('/') { render :haml, '-haml_tag :div' }
      end

      get '/'
      assert_match '<div></div>', last_response.body
    end

    it 'should not require Haml 5 files when Haml 6 or later is loaded' do
      skip 'requires Haml 6+' unless defined?(Haml::VERSION) && Gem::Version.new(Haml::VERSION) >= Gem::Version.new('6')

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

    it 'should load Haml 5 xss helpers when Haml 5 is loaded' do
      skip 'requires Haml 5' unless defined?(Haml::VERSION) && Gem::Version.new(Haml::VERSION) < Gem::Version.new('6')

      assert_includes Haml::Helpers.included_modules, Haml::Helpers::XssMods
      assert_includes Haml::Helpers.included_modules, Haml::Helpers::ActionViewExtensions
      assert Haml::Util.rails_xss_safe?
    end
  end
end
