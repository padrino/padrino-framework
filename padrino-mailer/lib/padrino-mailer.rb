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
    # Loaded with the first message, as the mail gem takes long to load.
    autoload :Message, 'padrino-mailer/message'
    autoload :Part, 'padrino-mailer/message'

    class << self
      ##
      # Registers the Padrino::Mailer helpers with the application.
      #
      # @param [Sinatra::Application] app The application that needs mailers.
      #
      # @example
      #   require 'padrino-mailer'
      #   class Demo < Padrino::Application
      #     register Padrino::Mailer
      #   end
      #
      def registered(app)
        require 'padrino-mailer/base'
        require 'padrino-mailer/helpers'
        require 'padrino-mailer/mime'
        app.helpers Padrino::Mailer::Helpers
        app.send(:extend, Padrino::Mailer::Helpers::ClassMethods) unless app.respond_to?(:mailer)
      end
      alias included registered

      ##
      # Gives the templates and blocks of every email methods of their own, as +helpers+
      # does for the pages of an app.
      #
      # @param [Array<Module>] extensions Modules with the helpers.
      # @yield Defines helpers.
      #
      # Emails already have Padrino's own helpers. Call this where those are loaded, such as in
      # the app class.
      #
      # @example In app/app.rb, with a module of lib/mail_helper.rb
      #   Padrino::Mailer.helpers MailHelper
      #
      # @example With a block
      #   Padrino::Mailer.helpers do
      #     def signature
      #       'The Padrino team'
      #     end
      #   end
      #
      def helpers(*extensions, &block)
        [Message, Part].each do |mail|
          mail.include(*extensions) if extensions.any?
          mail.class_eval(&block) if block
        end
      end

      private

      # Stays out of the app's ancestors, where Message and Part would hide classes of the app with
      # those names. It has no methods to give the app: {registered} adds them.
      def extend_object(_app); end
      def append_features(_app); end
    end
  end
end
