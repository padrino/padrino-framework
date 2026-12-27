require 'digest'
require 'ipaddr'

module Padrino
  module Admin
    module Helpers
      ##
      # Helpers for signing in to a new admin and for the page of the person's own account, on top of
      # {AuthenticationHelpers}.
      #
      module AccountHelpers
        # The columns that usually hold the digest of an account's password.
        # @api private
        PASSWORD_DIGESTS = %w[crypted_password password_digest encrypted_password password_hash].freeze

        ##
        # Also keeps a digest of the account's password in the session: once the password is another one, a browser that
        # doesn't have the new digest is signed out. It is of each of the {PASSWORD_DIGESTS} that the account has, or of the
        # column that the setting +admin_password_column+ names; with that set to nil every browser stays signed in.
        #
        # @raise [Padrino::Admin::AccessControlError]
        #   when the account doesn't have the column of that setting
        #
        def set_current_account(account = nil)
          super
          session.delete(admin_login_key) unless account
          mark = admin_password_mark(account)
          if session[admin_password_key] != mark
            mark ? session[admin_password_key] = mark : session.delete(admin_password_key)
            request.session_options[:renew] = true
          end
          account
        end

        ##
        # Signs +account+ in, and keeps the +login+ that was typed for it until it signs out, for {#admin_own_password?}.
        #
        # @param [Object] account
        # @param [String] login
        #
        def admin_sign_in(account, login)
          set_current_account(account)
          session[admin_login_key] = login
        end

        ##
        # Returns the address that the request came from, for counting attempts. Behind a proxy it is the one that the proxy
        # has in +X-Forwarded-For+. A proxy that adds the visitor's address to what the visitor sent there, instead of
        # replacing it, lets one with a private address name another. +request.ip+ goes by the header +Forwarded+ first, and
        # a proxy that doesn't know that one passes on what the visitor wrote there. An IPv6 address counts as its network
        # (/64), all of which one visitor can have.
        #
        # @return [String, nil]
        #
        def admin_request_address
          ip = Rack::Request.new(env.merge('HTTP_FORWARDED' => nil)).ip
          address = IPAddr.new(ip.to_s).native
          address.ipv6? ? address.mask(64).to_s : address.to_s
        rescue IPAddr::Error
          ip
        end

        ##
        # Whether +password+ is that of the person who is signed in. The model says so as for signing in: with what was typed
        # there, or with the email of the account, which may be another one by now.
        #
        # @param [String] password
        # @return [Boolean]
        #
        def admin_own_password?(password)
          logins = [session[admin_login_key], (current_account.email if current_account.respond_to?(:email))].map(&:to_s).reject(&:empty?).uniq
          logins.any? { |login| admin_own_account?(admin_model_obj.authenticate(login, password)) }
        end

        private

        def login_from_session
          account = super
          return account if account.nil? || session[admin_password_key] == admin_password_mark(account)

          [settings.session_id, admin_login_key, admin_password_key].each { |key| session.delete(key) }
          nil
        end

        def admin_login_key
          "#{settings.session_id}_login"
        end

        def admin_password_key
          "#{settings.session_id}_password"
        end

        # A digest of the digest in the database, so that the cookie doesn't have that one.
        def admin_password_mark(account)
          return if account.nil?

          named = settings.respond_to?(:admin_password_column)
          columns = named ? [settings.admin_password_column].compact : admin_password_digests(account)
          return if columns.empty?

          missing = columns.find { |column| !account.respond_to?(column) }
          raise Padrino::Admin::AccessControlError, "The setting admin_password_column is #{missing}, which #{account.class} doesn't have" if missing

          Digest::SHA256.hexdigest(columns.map { |column| admin_info(account.class).value(account, column) }.join("\n"))[0, 32]
        end

        def admin_password_digests(account)
          found = PASSWORD_DIGESTS.select { |column| account.respond_to?(column) }
          unless found.any? || settings.instance_variable_get(:@_admin_password_warned)
            settings.instance_variable_set(:@_admin_password_warned, true)
            Padrino.logger&.warn("#{account.class} has none of #{PASSWORD_DIGESTS.join(', ')}, so a new password doesn't sign the account out in " \
                                 'other browsers. Name the column that holds it with `set :admin_password_column` in the app.rb of the admin')
          end
          found
        end
      end
    end
  end
end
