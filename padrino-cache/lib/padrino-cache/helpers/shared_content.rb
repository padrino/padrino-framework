module Padrino
  module Cache
    module Helpers
      ##
      # Keeps what works for one visitor only out of the cache.
      #
      # @api private
      module SharedContent
        private

        ##
        # Whether +content+ can be kept for every visitor: not when it holds the CSRF token of this visitor's
        # session, which works for nobody else. The log then says so once: for a page per route, for a block
        # per line that writes it, not per key (a key can hold any value).
        #
        def cacheable_for_everyone?(content, name, block = nil)
          session = env['rack.session'] if defined?(env) && env.is_a?(Hash)
          # A session nobody read hasn't given its token to the page, and reading it here would send its cookie.
          return true if session.nil? || (session.respond_to?(:loaded?) && !session.loaded?)

          # Without the = signs at the end, which are written as %3D in a URL.
          token = session[:csrf].to_s.b.delete_suffix('=').delete_suffix('=')
          return true unless content.is_a?(String) && !token.empty? && content.b.include?(token)

          place = block&.source_location
          if Page.claim_duplicate_warning(place || name)
            message = "Padrino::Cache doesn't store #{name}#{" (#{place.join(':')})" if place}: it holds a visitor's " \
                      'CSRF token (from a form or csrf_meta_tags), which works for that visitor only. ' \
                      'Cache only the parts without it.'
            defined?(logger) && logger.respond_to?(:warn) ? logger.warn(message) : warn(message)
          end
          false
        end
      end
    end
  end
end
