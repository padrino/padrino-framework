module Padrino
  module Mailer
    ##
    # Handles MIME type declarations for mail delivery.
    #
    module Mime
      ##
      # Returns Symbol with mime type if found, otherwise use +fallback+.
      # +mime+ should be the content type like "text/plain"
      # +fallback+ may be any symbol.
      #
      # Also see the documentation for {MIME_TYPES}.
      #
      # @param [String] mime
      #   The mime alias to fetch (i.e 'text/plain').
      # @param [Symbol] fallback
      #   The fallback mime to use if +mime+ doesn't exist.
      #
      # @example
      #   Padrino::Mailer::Mime.mime_type('text/plain')
      #   # => :plain
      #   Padrino::Mailer::Mime.mime_type('text/html')
      #   # => :html
      #
      # This is a shortcut for:
      #
      #   Padrino::Mailer::Mime::MIME_TYPES.fetch('text/plain', :plain)
      #
      def self.mime_type(mime, fallback = :plain)
        MIME_TYPES.fetch(mime.to_s.split(';').first.to_s.downcase, fallback)
      end

      ##
      # Returns +value+ with a name from {MIME_TYPES} replaced by its MIME type.
      # Any other value comes back as it is.
      #
      # @param [Symbol, String, Object] value
      #   The content type, with or without parameters.
      #
      # @example
      #   Padrino::Mailer::Mime.content_type(:html)
      #   # => 'text/html'
      #   Padrino::Mailer::Mime.content_type('html; charset=iso-8859-1')
      #   # => 'text/html; charset=iso-8859-1'
      #   Padrino::Mailer::Mime.content_type('application/pdf')
      #   # => 'application/pdf'
      #
      def self.content_type(value)
        return value unless value.is_a?(Symbol) || value.is_a?(String)

        value.to_s.sub(%r{\A[^\s;/]+(?=\s*(;|\z))}) { |name| MIME_TYPES.key(name.to_sym) || MIME_TYPES.key(name.downcase.to_sym) || name }
      end

      ##
      # List of common mime-types, selected from various sources
      # according to their usefulness for an email scope.
      #
      # You can add your own mime types like:
      #
      #   Padrino::Mailer::Mime::MIME_TYPES.merge!("text/xml" => :xml)
      #
      MIME_TYPES = {
        'text/html' => :html,
        'text/plain' => :plain,
        'text/xml' => :xml
      }
    end
  end
end
