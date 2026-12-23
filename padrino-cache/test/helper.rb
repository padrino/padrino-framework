ENV['RACK_ENV'] = 'test'
PADRINO_ROOT = __dir__ unless defined?(PADRINO_ROOT)

require 'minitest/autorun'
begin
  require 'minitest/mock'
rescue LoadError
  # minitest/mock is built-in for older minitest versions
end
require 'minitest/pride'
require 'rack/test'
require 'padrino-cache'

require 'ext/rack-test-methods'

class Minitest::Spec
  include Rack::Test::Methods

  # Sets up a Sinatra::Base subclass defined with the block
  # given. Used in setup or individual spec methods to establish
  # the application.
  def mock_app(base = Padrino::Application, &block)
    @app = Sinatra.new(base, &block)
  end

  def app
    Rack::Lint.new(->(env) { @app.call(env) })
  end
end
