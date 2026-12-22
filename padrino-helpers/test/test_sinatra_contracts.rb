require_relative 'helper'
require 'sinatra/base'

describe 'Sinatra and Tilt private contracts in padrino-helpers' do
  describe 'OutputHelpers::SinatraCurrentEngine#render' do
    it 'intercepts Sinatra::Templates#render to track current_engine for capture_html without Padrino::Rendering' do
      app_class = Class.new(Sinatra::Base) do
        set :environment, :test
        helpers Padrino::Helpers::OutputHelpers

        helpers do
          def wrap_block(&block)
            content = capture_html(&block)
            concat_content("<div class=\"wrap\">#{content}</div>")
          end
        end

        get('/capture') do
          rendered = erb('<% wrap_block do %>inside<% end %>')
          "#{rendered}|after=#{current_engine.inspect}"
        end
      end

      @app = app_class
      get '/capture'
      assert_equal 200, status
      assert_equal '<div class="wrap">inside</div>|after=nil', body
    end
  end

  describe 'Padrino::Rendering::InstanceMethods#render_like_sinatra' do
    it 'calls Sinatra::Templates#compile_template with 4 args and suppresses @default_layout for nested renders' do
      assert Sinatra::Templates.private_method_defined?(:compile_template)
      assert_equal %i[req req req req],
                   Sinatra::Templates.instance_method(:compile_template).parameters.map(&:first)

      app_class = Class.new(Sinatra::Base) do
        set :environment, :test
        register Padrino::Helpers

        layout { '<outer><%= yield %></outer>' }
        template(:inner_partial) { '<span>inner</span>' }

        get('/nested') do
          @default_layout = :layout
          render(:erb, '<%= render(:erb, :inner_partial) %>')
        end
      end

      @app = app_class
      get '/nested'
      assert_equal 200, status
      assert_equal '<outer><span>inner</span></outer>', body
    end
  end
end
