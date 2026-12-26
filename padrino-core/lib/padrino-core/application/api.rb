require 'json'
require 'sinatra/base'

module Padrino
  ##
  # What a JSON API needs from an app: JSON request bodies in +params+, errors as
  # JSON, and the helpers +json+, +bearer_token+ and +bearer_token?+. An app
  # opts in; a plain Sinatra app can too, after
  # <tt>require 'padrino-core/application/api'</tt>.
  #
  # @example
  #   class App < Padrino::Application
  #     register Padrino::Api
  #
  #     before(except: :index) { halt 401 unless bearer_token?(ENV['API_TOKEN']) }
  #
  #     get :index do
  #       json notes: NOTES
  #     end
  #
  #     post :create, params: [:title] do             # {"title":"Milk"}
  #       halt 422, 'title is required' unless params[:title]
  #       ...                                         # {"error":"title is required"}
  #     end
  #   end
  #
  # The 4xx and 5xx answers of the app are JSON: one without a body, or with an HTML
  # page, says what its status means, as in <tt>{"error":"Not Found"}</tt>, one with a
  # text has the text as its error, and one that is already JSON stays as it is. That
  # includes what the app's own +error+ blocks give. In development an exception that no
  # block takes still shows its backtrace. Streams, files, answers with another type, such
  # as application/xml, and what a middleware answers, such as the CSRF protection, stay as
  # they are. A 401 names the Bearer scheme in +WWW-Authenticate+ unless it names another.
  #
  # A Hash that a route returns or halts with is its JSON:
  # <tt>halt 422, error: 'title is required', field: 'title'</tt>. Use +json+ for an
  # Array, and in a route with <tt>cache: true</tt>.
  #
  module Api
    # application/json and the types built on it, such as application/vnd.api+json.
    MEDIA_TYPE = %r{\Aapplication/(?:[^\s;,]+\+)?json\z}i.freeze

    class << self
      def registered(app)
        app.helpers Helpers
        # So that error blocks also answer in development, where the page with the backtrace comes first.
        return unless app.development? && app.show_exceptions == true

        app.set :show_exceptions, proc { development? && !Api.catch_all?(self) && :after_handler }
      end

      # @api private
      def json_type?(content_type)
        MEDIA_TYPE.match?(content_type.to_s[/\A[^\s;,]+/].to_s)
      end

      # Tells if the app has a block for every exception, as in <tt>error { ... }</tt>. Sinatra has its own.
      #
      # @api private
      def catch_all?(app)
        app.ancestors.take_while { |parent| parent != Sinatra::Base }.any? { |parent| parent.respond_to?(:errors) && parent.errors.key?(Exception) }
      end

      # The body of a 4xx or 5xx answer as JSON.
      #
      # @api private
      def error_document(response, exception)
        text = response.body.map(&:b).join.force_encoding(Encoding::UTF_8).scrub
        return text if json?(text, response['content-type'])

        if text.empty? || text.match?(/\A\s*<(!doctype|!--|\?xml|(html|head|body|h1)\b)/i)
          text = Rack::Utils::HTTP_STATUS_CODES.fetch(response.status, 'Error')
        elsif exception && text == Rack::Utils.escape_html(exception.message)
          text = exception.message # Sinatra escapes the message of its own errors for HTML.
        end
        { error: text }.to_json
      end

      private

      def json?(text, content_type)
        return false unless json_type?(content_type) || text.match?(/\A\s*[{\[]/)

        JSON.parse(text)
        true
      rescue JSON::ParserError
        false
      end
    end

    ##
    # Reads the form fields of a request from its JSON body, for +params+.
    #
    module JsonBody
      ##
      # The fields of a JSON object; any other JSON value is the field +_json+.
      # The body can still be read afterwards.
      #
      def POST # rubocop:disable Naming/MethodName
        @json_fields ||= begin
          body.rewind if body.respond_to?(:rewind)
          text = body ? body.read.to_s : ''
          set_header(Rack::RACK_INPUT, StringIO.new(text))
          json = text.dup.force_encoding(Encoding::UTF_8)
          raise JSON::ParserError, 'invalid UTF-8' unless json.valid_encoding?

          fields = json.match?(/\A\s*\z/) ? {} : JSON.parse(json)
          fields.is_a?(Hash) ? fields : { '_json' => fields }
        end
      rescue JSON::ParserError
        raise Sinatra::BadRequest, 'The request body is not valid JSON'
      end
    end

    module Helpers
      ##
      # Answers with an object as JSON. Options go to its +to_json+.
      #
      # @example
      #   json note
      #   json note, include: :comments # an Active Record model, or a Sequel one with its json_serializer plugin
      #   halt 422, json(errors: note.errors)
      #
      def json(object, *options)
        content_type :json unless Api.json_type?(response['content-type'])
        object.to_json(*options)
      end

      ##
      # The token of an <tt>Authorization: Bearer</tt> header, or nil.
      #
      # @example
      #   @user = User.first(api_token: bearer_token) if bearer_token
      #
      def bearer_token
        token = env['HTTP_AUTHORIZATION'].to_s[/\ABearer +([!-~]+) *\z/i, 1]
        token&.encode(Encoding::UTF_8)
      end

      ##
      # Tells if the request carries this token, compared in constant time.
      # An +expected+ token that is missing, empty or no string never matches.
      #
      # @example
      #   before { halt 401 unless bearer_token?(ENV['API_TOKEN']) }
      #
      def bearer_token?(expected)
        token = bearer_token
        !token.nil? && expected.is_a?(String) && Rack::Utils.secure_compare(token, expected)
      end

      # A Hash that a route returns or halts with is its JSON.
      #
      # @private
      def body(value = nil, &block)
        return super unless value.is_a?(Hash)

        content_type :json unless Api.json_type?(response['content-type'])
        super(value.to_json)
      end

      # @private
      def call!(env)
        answer = super
        return answer if @forwarded || response.status < 400 || !response.body.is_a?(Array)

        type = response['content-type']
        other = type && !Api.json_type?(type) && !type.match?(%r{\Atext/(html|plain)\b}i)
        return answer if other && !response.body.all?(&:empty?)

        response['www-authenticate'] ||= 'Bearer' if response.status == 401
        response.body = [Api.error_document(response, env['sinatra.error'])]
        response['content-type'] = 'application/json' unless Api.json_type?(type)
        response.delete_header('content-length')
        response.finish
      end

      private

      def dispatch!
        @request.extend(JsonBody) if Api.json_type?(@request.content_type)
        super
      end

      # As a middleware, the app leaves the answers of the app behind it alone.
      def forward
        @forwarded = true
        super
      end
    end
  end
end
