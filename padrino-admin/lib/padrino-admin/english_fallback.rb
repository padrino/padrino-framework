require 'delegate'
require 'i18n'

module Padrino
  module Admin
    ##
    # Middleware that shows the English text for what isn't translated to the current language, such as
    # Active Record's validation messages without the rails-i18n gem. It holds for the requests of the app
    # that uses it, and for a thread that one starts: the rest of the project keeps its I18n settings.
    #
    # @example
    #   use Padrino::Admin::EnglishFallback
    #
    class EnglishFallback
      def initialize(app)
        @app = app
      end

      def call(env)
        config = I18n.config
        # I18n keeps one config for each thread.
        I18n.config = Config.new(config)
        @app.call(env)
      ensure
        I18n.config = config
      end

      # @api private
      class Config < SimpleDelegator
        def backend
          @backend ||= Backend.new(super)
        end

        # I18n copies a frozen config before it changes it.
        def frozen?
          __getobj__.frozen?
        end
      end

      # @api private
      class Backend < SimpleDelegator
        def translate(locale, key, options = {})
          # A default can be another key, which comes back here: that one must not end the search in English.
          return super if Thread.current[:padrino_admin_translating] || options[:fallback] == false

          begin
            Thread.current[:padrino_admin_translating] = true
            keys = [options[:default]].flatten(1).take_while { |default| default.is_a?(Symbol) }
            [locale, (:en if I18n.locale_available?(:en))].compact.each do |language|
              catch(:exception) do
                text = super(language, key, options.merge(default: keys))
                return text unless text.nil?
              end
            end
          ensure
            Thread.current[:padrino_admin_translating] = nil
          end
          super
        end
      end
    end
  end
end
