require 'digest'
require_relative '../auth'

module Padrino
  module Admin
    module Helpers
      ##
      # Common helpers used for authorization within an application, the ones of Padrino::Auth
      # plus the project modules of the admin.
      #
      module AuthenticationHelpers
        include Padrino::Auth::Helpers

        ##
        # Returns project modules for the current account.
        #
        def project_modules
          access_control.project_modules(current_account)
        end

        ##
        # Also keeps a digest of the account's password in the session, of the column that the setting +admin_password_column+
        # names: once the password is another one, a browser that doesn't have the new digest is signed out.
        #
        # @raise [Padrino::Admin::AccessControlError]
        #   when the account has no such column
        #
        def set_current_account(account = nil)
          super
          mark = admin_password_mark(account)
          if session[admin_password_key] != mark
            mark ? session[admin_password_key] = mark : session.delete(admin_password_key)
            request.session_options[:renew] = true
          end
          account
        end

        private

        def login_from_session
          account = super
          return account if account.nil? || session[admin_password_key] == admin_password_mark(account)

          session.delete(settings.session_id)
          nil
        end

        def admin_password_key
          "#{settings.session_id}_password"
        end

        # A digest of the digest in the database, so that the cookie doesn't have that one.
        def admin_password_mark(account)
          column = settings.admin_password_column if settings.respond_to?(:admin_password_column)
          return if column.nil? || account.nil?
          raise Padrino::Admin::AccessControlError, "The setting admin_password_column is #{column}, which #{account.class} doesn't have" unless account.respond_to?(column)

          Digest::SHA256.hexdigest(account.public_send(column).to_s)[0, 32]
        end

        # Defined as a method rather than an alias, so an app that reopens this module to override
        # +admin_model_obj+ is not bypassed.
        def account_model_obj
          admin_model_obj
        end

        def admin_model_obj
          @_admin_model_obj ||= Padrino::Inflections.constantize(settings.admin_model)
        rescue NameError => e
          raise unless Padrino::Auth.missing_constant?(e, settings.admin_model)

          raise Padrino::Admin::AccessControlError, "You must define an #{settings.admin_model} Model"
        end
      end
    end
  end
end
