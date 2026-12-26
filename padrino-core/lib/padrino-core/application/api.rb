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
  # block takes still shows its backtrace. Streams, files and what a middleware answers,
  # such as the CSRF protection, stay as they are. A 401 names the Bearer scheme in
  # +WWW-Authenticate+ unless it names another.
  #
  module Api
    # application/json and the types built on it, such as application/vnd.api+json.
    MEDIA_TYPE = %r{\Aapplication/(?:[^\s;,]+\+)?json\z}i.freeze

    class << self
      def registered(app)
        app.helpers Helpers
        # So that error blocks also answer in development, where the page with the backtrace comes first.
        app.set :show_exceptions, :after_handler if app.show_exceptions == true
      end

      # @api private
      def json_type?(content_type)
        MEDIA_TYPE.match?(content_type.to_s[/\A[^\s;,]+/].to_s)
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

          fields = json.strip.empty? ? {} : JSON.parse(json)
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
      #   json note, include: :comments # with a Sequel or Active Record model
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

      # @private
      def call!(env)
        answer = super
        return answer if @forwarded || response.status < 400 || !response.body.is_a?(Array)

        response['www-authenticate'] ||= 'Bearer' if response.status == 401
        text = response.body.map(&:b).join.force_encoding(Encoding::UTF_8).scrub
        response.body = [json_document?(text) ? text : { error: error_text(text) }.to_json]
        response['content-type'] = 'application/json' unless Api.json_type?(response['content-type'])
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

      def json_document?(text)
        return false unless Api.json_type?(response['content-type']) || text.match?(/\A\s*[{\[]/)

        JSON.parse(text)
        true
      rescue JSON::ParserError
        false
      end

      def error_text(text)
        return Rack::Utils::HTTP_STATUS_CODES.fetch(response.status, 'Error') if text.empty? || text.match?(/\A\s*<[!a-z]/i)

        # Sinatra escapes the message of its own errors for HTML.
        message = env['sinatra.error']&.message.to_s
        text == Rack::Utils.escape_html(message) ? message : text
      end
    end
  end
end
