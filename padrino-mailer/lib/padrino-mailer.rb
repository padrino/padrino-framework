require 'tilt'

module Padrino
  ##
  # This component uses the +mail+ library to create a powerful but simple
  # mailer within Padrino (and Sinatra).
  # There is full support for using plain or html content-types as well as for file attachments.
  #
  # Using the mailer in Padrino has two forms. The 'quick' method requires only use
  # of the +email+ method directly in the controller:
  #
  #  # app/controllers/session.rb
  #  post :create do
  #    email do
  #      from "tony@reyes.com"
  #      to "john@smith.com"
  #      subject "Welcome!"
  #      body render('email/registered')
  #    end
  #  end
  #
  module Mailer
    class << self
      ##
      # Registers the Padrino::Mailer helpers with the application.
      #
      # @param [Sinatra::Application] app The application that needs mailers.
      #
      # @example
      #   require 'padrino-mailer'
      #   class Demo < Padrino::Application
      #     register Padrino::Mailer::Helpers
      #   end
      #
      def registered(app)
        require 'padrino-mailer/base'
        require 'padrino-mailer/helpers'
        require 'padrino-mailer/mime'
        load_rendering
        # This lazily loads the mail gem, due to its long require time.
        app.set :_padrino_mailer, proc {
          require 'padrino-mailer/ext'
          app._padrino_mailer = Mail
        }
        app.helpers Padrino::Mailer::Helpers
        app.send(:extend, Padrino::Mailer::Helpers::ClassMethods) unless app.respond_to?(:mailer)
      end
      alias included registered

      # Loads the helpers that render an email's template, here rather than with the first email
      # because they set I18n and the template engines up. Without the gem, an email has a body.
      def load_rendering
        require 'padrino-helpers' unless defined?(Padrino::Rendering)
      rescue LoadError => e
        raise unless e.path == 'padrino-helpers'
      end
      private :load_rendering

      # Tags messages Padrino builds so 0.19 warns only on direct Mail::Message extension use.
      def build_message(mailer_module, app)
        message = mailer_module::Message.allocate
        message.instance_variable_set(:@_padrino_mailer_owned, true)
        message.send(:initialize, app)
        message
      end
      private :build_message
    end
  end
end
