module Padrino
  module Admin
    module Helpers
      ##
      # Helpers for the theme of a new admin: light, dark, or the one the device is set to. The choice is kept in a
      # cookie, so the server knows it when it writes a page and the page is right from the start.
      #
      module ThemeHelpers
        # @api private
        THEMES = %w[light dark system].freeze
        # @api private
        THEME_COOKIE = 'admin_theme'.freeze

        ##
        # Returns the theme chosen in this browser: "light", "dark" or, without a choice, "system".
        #
        # @return [String]
        #
        def admin_theme
          chosen = request.cookies[THEME_COOKIE]
          THEMES.include?(chosen) ? chosen : 'system'
        end

        ##
        # Returns the address of this page, for the form that changes the theme to come back to.
        #
        # @return [String]
        #
        def admin_this_page
          path_to_return_to
        end

        ##
        # Keeps +theme+ for a year in this browser, for the pages of this admin only. Anything but the name of a theme
        # changes nothing.
        #
        # @param [String] theme
        #
        def admin_set_theme(theme)
          return unless THEMES.include?(theme)

          # No script reads the cookie: the page it asked for says which theme it has.
          mount = settings.rebase_url('/').chomp('/')
          response.set_cookie(THEME_COOKIE, value: theme, path: mount.empty? ? '/' : mount, max_age: 31_536_000,
                                            same_site: :lax, httponly: true, secure: request.ssl?)
        end
      end
    end
  end
end
