require 'time' # Time#iso8601 before Ruby 3.4

module Padrino
  module Helpers
    ###
    # Helpers related to formatting or manipulating text within templates.
    #
    module FormatHelpers
      ##
      # Returns escaped text to protect against malicious content.
      #
      # @param [String] text
      #   Unsanitized HTML string that needs to be escaped.
      #
      # @return [String] HTML with escaped characters.
      #
      # @example
      #   escape_html("<b>Hey<b>") => "&lt;b&gt;Hey&lt;b;gt;"
      #   h("Me & Bob") => "Me &amp; Bob"
      #
      def escape_html(text)
        Rack::Utils.escape_html(text).html_safe
      end
      alias h escape_html

      ##
      # Returns escaped text, as {#escape_html} does.
      #
      # @deprecated It escapes all HTML rather than sanitizing it. Use {#escape_html} or {#h} instead.
      #   It will be removed in Padrino 1.0; until then, the first call in a process prints a warning
      #   naming the file and line of the call.
      #
      # @param (see #escape_html)
      # @return (see #escape_html)
      #
      def sanitize_html(text)
        unless Padrino.instance_variable_defined?(:@_sanitize_html_warned)
          # Set before warning, so a Warning.warn that raises (warnings as errors) warns only once.
          # ceiling: two threads making the first call at the same moment may both warn; a Mutex would make it exact.
          Padrino.instance_variable_set(:@_sanitize_html_warned, true)
          location = caller_locations(1, 1).first
          Warning.warn 'WARNING! sanitize_html is deprecated and will be removed in Padrino 1.0. It escapes all HTML rather than sanitizing it. ' \
                       "Use escape_html (or h) instead#{" (first called at #{location.path}:#{location.lineno})" if location}.\n"
        end
        escape_html(text)
      end

      ##
      # Returns escaped text to protect against malicious content.
      #
      # @param [String] text
      #   Unsanitized HTML string that needs to be escaped.
      # @param [String] blank_text
      #   Text to return if escaped text is blank.
      #
      # @return [String] HTML with escaped characters or the value specified if blank.
      #
      # @example
      #   h!("Me & Bob") => "Me &amp; Bob"
      #   h!("", "Whoops") => "Whoops"
      #
      def h!(text, blank_text = '&nbsp;')
        return blank_text.html_safe if text.nil? || text.empty?
        h(text)
      end

      ##
      # Strips all HTML tags from the html.
      #
      # @param [String] html
      #   The HTML for which to strip tags.
      #
      # @return [String] HTML with tags stripped.
      #
      # @example
      #   strip_tags("<b>Hey</b>") => "Hey"
      #
      def strip_tags(html)
        html&.gsub(%r{</?[^>]*>}, '')
      end

      ##
      # Returns text transformed into HTML using simple formatting rules. Two or more consecutive newlines(\n\n) are considered
      # as a paragraph and wrapped in <p> or your own tags. One newline (\n) is considered as a linebreak and a <br /> tag is appended.
      # This method does not remove the newlines from the text.
      #
      # @param [String] text
      #   The simple text to be formatted.
      # @param [Hash] options
      #   Formatting options for the text. Can accept html options for the wrapper tag.
      # @option options [Symbol] :tag (p)
      #   The html tag to use for formatting newlines.
      #
      # @return [String] The text formatted as simple HTML.
      #
      # @example
      #   simple_format("hello\nworld") # => "<p>hello<br/>world</p>"
      #   simple_format("hello\nworld", tag: :div, class: :foo) # => "<div class="foo">hello<br/>world</div>"
      #
      def simple_format(text, options = {})
        t = options.delete(:tag) || :p
        start_tag = tag(t, options, true)
        end_tag = "</#{TagHelpers.html_tag_name(t)}>"
        text = text.html_safe? ? text.dup : escape_html(text.to_s.dup)
        text.gsub!(/\r\n?/, "\n")                            # \r\n and \r -> \n
        text.gsub!(/\n\n+/) { "#{end_tag}\n\n#{start_tag}" } # 2+ newline  -> paragraph
        text.gsub!(/([^\n]\n)(?=[^\n])/, '\1<br />')         # 1 newline   -> br
        text.insert 0, start_tag
        text << end_tag
        text.html_safe
      end

      ##
      # Attempts to pluralize the singular word unless count is 1. If plural is supplied, it will use that when count is > 1,
      # otherwise it will use inflector to determine the plural form.
      #
      # @param [Integer] count
      #   The count which determines pluralization.
      # @param [String] singular
      #   The word to be pluralized if appropriate based on +count+.
      # @param [String] plural
      #   Explicit pluralized word to be used; if not specified uses inflector.
      #
      # @return [String] The properly pluralized word.
      #
      # @example
      #   pluralize(2, 'person') => '2 people'
      #
      def pluralize(count, singular, plural = nil)
        "#{count || 0} " + ([1, '1'].include?(count) ? singular : (plural || Inflections.pluralize(singular)))
      end

      ##
      # Truncates a given text after a given :length if text is longer than :length (defaults to 30).
      # The last characters will be replaced with the :omission (defaults to "…") for a total length not exceeding :length.
      #
      # @param [String] text
      #   The text to be truncated.
      # @param [Hash] options
      #   Formatting options for the truncation.
      # @option options [Integer] :length (30)
      #   The number of characters before truncation occurs.
      # @option options [String] :omission ("...")
      #   The characters that are placed after the truncated text.
      #
      # @return [String] The text truncated after the given number of characters.
      #
      # @example
      #   truncate('Once upon a time in a world far far away', length: 8) => "Once upon..."
      #
      def truncate(text, options = {})
        options = { length: 30, omission: '...' }.update(options)
        return unless text

        len = [options[:length] - options[:omission].length, 0].max
        chars = text
        (chars.length > options[:length] ? chars[0...len] + options[:omission] : text).to_s
      end

      ##
      # Truncates words of a given text after a given :length if number of words in text is more than :length (defaults to 30).
      # The last words will be replaced with the :omission (defaults to "…") for a total number of words not exceeding :length.
      #
      # @param [String] text
      #   The text to be truncated.
      # @param [Hash] options
      #   Formatting options for the truncation.
      # @option options [Integer] :length (30)
      #   The number of words before truncation occurs.
      # @option options [String] :omission ("...")
      #   The characters that are placed after the truncated text.
      #
      # @return [String] The text truncated after the given number of words.
      #
      # @example
      #   truncate_words('Once upon a time in a world far far away', length: 8) => "Once upon a time in a world far..."
      #
      def truncate_words(text, options = {})
        options = { length: 30, omission: '...' }.update(options)
        return unless text

        words = text.split
        words.first([options[:length], 0].max).join(' ') + (words.length > options[:length] ? options[:omission] : '')
      end

      ##
      # Wraps the text into lines no longer than line_width width.
      # This method breaks on the first whitespace character that does not exceed line_width (which is 80 by default).
      #
      # @overload word_wrap(text, options={})
      #   @param [String] text
      #     The text to be wrapped.
      #   @param [Hash] options
      #     Formatting options for the wrapping.
      #   @option options [Integer] :line_width (80)
      #     The line width before a wrap should occur.
      #
      # @return [String] The text with line wraps for lines longer then +line_width+.
      #
      # @example
      #   word_wrap('Once upon a time', line_width: 8) => "Once upon\na time"
      #
      def word_wrap(text, *args)
        options = args.last.is_a?(Hash) ? args.pop : {}
        options[:line_width] = args[0] || 80 unless args.empty?
        options = { line_width: 80 }.update(options)

        text.split("\n").map do |line|
          line.length > options[:line_width] ? line.gsub(/(.{1,#{options[:line_width]}})(\s+|$)/, "\\1\n").strip : line
        end * "\n"
      end

      ##
      # Highlights one or more words everywhere in text by inserting it into a :highlighter string.
      #
      # The highlighter can be customized by passing :+highlighter+ as a single-quoted string
      # with \1 where the phrase is to be inserted.
      #
      # @overload highlight(text, words, options={})
      #   @param [String] text
      #     The text that will be searched.
      #   @param [String] words
      #     The words to be highlighted in the +text+.
      #   @param [Hash] options
      #     Formatting options for the highlight.
      #   @option options [String] :highlighter ('<strong class="highlight">\1</strong>')
      #     The html pattern for wrapping the highlighted words.
      #
      # @return [String] The text with the words specified wrapped with highlighted spans.
      #   Words inside HTML tags (tag names and attributes) are left as they are.
      #
      # @example
      #   highlight('Lorem ipsum dolor sit amet', 'dolor')
      #   # => Lorem ipsum <strong class="highlight">dolor</strong> sit amet
      #
      #   highlight('Lorem ipsum dolor sit amet', 'dolor', highlighter: '<span class="custom">\1</span>')
      #   # => Lorem ipsum <strong class="custom">dolor</strong> sit amet
      #
      def highlight(text, words, *args)
        options = { highlighter: '<strong class="highlight">\1</strong>' }.update(args.last.is_a?(Hash) ? args.pop : {})

        if text.empty? || words.empty?
          text
        else
          pattern = /(#{Array(words).map { |p| Regexp.escape(p) }.join('|')})/i
          text.to_str.gsub(%r{(<[A-Za-z/!?](?:=\s*+"[^"]*+"|=\s*+'[^']*+'|[^<>])*+>?)|(?:[^<]|<(?![A-Za-z/!?]))++}) do |part|
            Regexp.last_match(1) || part.gsub(pattern, options[:highlighter])
          end
        end
      end

      ##
      # Reports the approximate distance in time between two Time or Date objects or integers as seconds.
      # Set +include_seconds+ to true if you want more detailed approximations when distance < 1 min, 29 secs
      # Distances are reported based on the following table:
      #
      #   0 <-> 29 secs                                                           # => less than a minute
      #   30 secs <-> 1 min, 29 secs                                              # => 1 minute
      #   1 min, 30 secs <-> 44 mins, 29 secs                                     # => [2..44] minutes
      #   44 mins, 30 secs <-> 89 mins, 29 secs                                   # => about 1 hour
      #   89 mins, 29 secs <-> 23 hrs, 59 mins, 29 secs                           # => about [2..24] hours
      #   23 hrs, 59 mins, 29 secs <-> 47 hrs, 59 mins, 29 secs                   # => 1 day
      #   47 hrs, 59 mins, 29 secs <-> 29 days, 23 hrs, 59 mins, 29 secs          # => [2..29] days
      #   29 days, 23 hrs, 59 mins, 30 secs <-> 59 days, 23 hrs, 59 mins, 29 secs # => about 1 month
      #   59 days, 23 hrs, 59 mins, 30 secs <-> 1 yr minus 1 sec                  # => [2..12] months
      #   1 yr <-> 1 yr, 3 months                                                 # => about 1 year
      #   1 yr, 3 months <-> 1 yr, 9 months                                       # => over 1 year
      #   1 yr, 9 months <-> 2 yr minus 1 sec                                     # => almost 2 years
      #   2 yrs <-> max time or date                                              # => (same rules as 1 yr)
      #
      # With +include_seconds+ = true and the difference < 1 minute 29 seconds:
      #   0-4   secs      # => less than 5 seconds
      #   5-9   secs      # => less than 10 seconds
      #   10-19 secs      # => less than 20 seconds
      #   20-39 secs      # => half a minute
      #   40-59 secs      # => less than a minute
      #   60-89 secs      # => 1 minute
      #
      # @param [Time] from_time
      #   The time to be compared against +to_time+ in order to approximate the distance.
      # @param [Time] to_time
      #   The time to be compared against +from_time+ in order to approximate the distance.
      # @param [Boolean] include_seconds
      #   Set true for more detailed approximations.
      # @param [Hash] options
      #   Flags for the approximation.
      # @option options [String] :locale
      #   The translation locale to be used for approximating the time.
      #
      # @return [String] The time formatted as a relative string.
      #
      # @example
      #   from_time = Time.now
      #   distance_of_time_in_words(from_time, from_time + 50.minutes)        # => about 1 hour
      #   distance_of_time_in_words(from_time, 50.minutes.from_now)           # => about 1 hour
      #   distance_of_time_in_words(from_time, from_time + 15.seconds)        # => less than a minute
      #   distance_of_time_in_words(from_time, from_time + 15.seconds, true)  # => less than 20 seconds
      #   distance_of_time_in_words(from_time, 3.years.from_now)              # => about 3 years
      #   distance_of_time_in_words(from_time, from_time + 60.hours)          # => about 3 days
      #   distance_of_time_in_words(from_time, from_time + 45.seconds, true)  # => less than a minute
      #   distance_of_time_in_words(from_time, from_time - 45.seconds, true)  # => less than a minute
      #   distance_of_time_in_words(from_time, 76.seconds.from_now)           # => 1 minute
      #   distance_of_time_in_words(from_time, from_time + 1.year + 3.days)   # => about 1 year
      #   distance_of_time_in_words(from_time, from_time + 3.years + 6.months) # => over 3 years
      #   distance_of_time_in_words(from_time, from_time + 4.years + 9.days + 30.minutes + 5.seconds) # => about 4 years
      #   to_time = Time.now + 6.years + 19.days
      #   distance_of_time_in_words(from_time, to_time, true)     # => about 6 years
      #   distance_of_time_in_words(to_time, from_time, true)     # => about 6 years
      #   distance_of_time_in_words(Time.now, Time.now)           # => less than a minute
      #
      def distance_of_time_in_words(from_time, to_time = 0, include_seconds = false, options = {})
        from_time = from_time.to_time if from_time.respond_to?(:to_time)
        to_time = to_time.to_time if to_time.respond_to?(:to_time)
        distance_in_minutes = ((to_time.to_i - from_time.to_i).abs / 60).round
        distance_in_seconds = (to_time.to_i - from_time.to_i).abs.round

        phrase, locals =
          case distance_in_minutes
          when 0..1
            if include_seconds
              case distance_in_seconds
              when 0..4   then [:less_than_x_seconds, { count: 5 }]
              when 5..9   then [:less_than_x_seconds, { count: 10 }]
              when 10..19 then [:less_than_x_seconds, { count: 20 }]
              when 20..39 then [:half_a_minute, {}]
              when 40..59 then [:less_than_x_minutes, { count: 1 }]
              else             [:x_minutes,           { count: 1 }]
              end
            elsif distance_in_minutes.zero?
              [:less_than_x_minutes, { count: 1 }]
            else
              [:x_minutes, { count: distance_in_minutes }]
            end
          when 2..44             then [:x_minutes,      { count: distance_in_minutes }]
          when 45..89            then [:about_x_hours,  { count: 1 }]
          when 90..1439          then [:about_x_hours,  { count: (distance_in_minutes.to_f / 60.0).round }]
          when 1440..2529        then [:x_days,         { count: 1 }]
          when 2530..43_199      then [:x_days,         { count: (distance_in_minutes.to_f / 1440.0).round }]
          when 43_200..86_399    then [:about_x_months, { count: 1 }]
          when 86_400..525_599   then [:x_months,       { count: (distance_in_minutes.to_f / 43_200.0).round }]
          else
            distance_in_years           = distance_in_minutes / 525_600
            minute_offset_for_leap_year = (distance_in_years / 4) * 1440
            remainder                   = ((distance_in_minutes - minute_offset_for_leap_year) % 525_600)
            if remainder < 131_400
              [:about_x_years,  { count: distance_in_years }]
            elsif remainder < 394_200
              [:over_x_years,   { count: distance_in_years }]
            else
              [:almost_x_years, { count: distance_in_years + 1 }]
            end
          end

        I18n.translate phrase, count: locals[:count], locale: options[:locale], scope: :'datetime.distance_in_words'
      end

      ##
      # Like distance_of_time_in_words, but where <tt>to_time</tt> is fixed to <tt>Time.now</tt>.
      #
      # @param [Time] from_time
      #   The time to be compared against now in order to approximate the distance.
      # @param [Boolean] include_seconds
      #   Set true for more detailed approximations.
      #
      # @return [String] The time formatted as a relative string.
      #
      # @example
      #   time_ago_in_words(3.minutes.from_now)  # => 3 minutes
      #   time_ago_in_words(Time.now - 15.hours) # => 15 hours
      #   time_ago_in_words(Time.now)            # => less than a minute
      #
      def time_ago_in_words(from_time, include_seconds = false)
        distance_of_time_in_words(from_time, Time.now, include_seconds)
      end

      ##
      # Creates a +time+ tag whose +datetime+ attribute holds the date or time in ISO 8601 form.
      # A nil date or time, such as the publication date of a draft, writes nothing, whatever the
      # other arguments (the block isn't called).
      #
      # @overload time_tag(date_or_time, content = nil, options = {})
      #   @param [Date, Time, DateTime, nil] date_or_time
      #     The date or time the tag stands for.
      #   @param [String] content
      #     The text inside the tag. Defaults to +date_or_time+ localized with +format+.
      #   @param [Hash] options
      #     The HTML options to include in this tag.
      # @overload time_tag(date_or_time, options = {}, &block)
      #   @param [Date, Time, DateTime, nil] date_or_time
      #     The date or time the tag stands for.
      #   @param [Hash] options
      #     The HTML options to include in this tag.
      #   @param [Proc] block
      #     The block returning the content of the tag.
      #
      # @option options [Symbol, String] :format (:long)
      #   The I18n date or time format, or a strftime string, used for the default content.
      # @option options [String] :datetime
      #   The value of the +datetime+ attribute, in place of +date_or_time+ in ISO 8601 form.
      #
      # @return [String] The HTML time tag, or an empty string for a nil +date_or_time+.
      #
      # @example
      #   time_tag Date.new(2026, 11, 11)
      #   # => <time datetime="2026-11-11">November 11, 2026</time>
      #
      #   time_tag Time.utc(2026, 11, 11, 9, 30), format: :short
      #   # => <time datetime="2026-11-11T09:30:00Z">11 Nov 09:30</time>
      #
      #   time_tag Date.new(2026, 11, 11), 'Release day', class: 'date'
      #   # => <time datetime="2026-11-11" class="date">Release day</time>
      #
      #   time_tag(Date.new(2026, 11, 11), datetime: '2026-11') { 'This month' }
      #   # => <time datetime="2026-11">This month</time>
      #
      #   time_tag nil
      #   # => ""
      #
      def time_tag(date_or_time, content = nil, options = {}, &block)
        return SafeBuffer.new if date_or_time.nil?

        options, content = content, nil if content.is_a?(Hash)
        options = Utils.symbolize_keys(options || {})
        format = options.delete(:format) || :long
        datetime = options.delete(:datetime) || date_or_time.iso8601
        content = I18n.localize(date_or_time, format: format) unless content || block_given?
        content_tag(:time, content, { datetime: datetime }.update(options), &block)
      end

      JS_ESCAPE_MAP = {
        '\\' => '\\\\',
        '</' => '<\/',
        "\r\n" => '\n',
        "\n" => '\n',
        "\r" => '\n',
        '"' => '\\"',
        "'" => "\\'",
        '`' => '\\`',
        '$' => '\\$'
      }.freeze
      JS_ESCAPE_REGEXP = %r{(\\|</|\r\n|[\n\r"'`$])}.freeze

      JS_UTF8_ESCAPE_MAP = {
        "\u2028" => '\u2028',
        "\u2029" => '\u2029'
      }.freeze
      JS_UTF8_ESCAPE_REGEXP = /[\u2028\u2029]/.freeze

      ##
      # Used in xxxx.js.erb files to escape html so that it can be passed to javascript from Padrino.
      #
      # @param [String] html
      #   The HTML content to be escaped into javascript compatible format.
      #
      # @return [String] The html escaped for javascript passing.
      #
      # @example
      #   js_escape_html("<h1>Hey</h1>")
      #
      def js_escape_html(html_content)
        return '' unless html_content

        escaped_content = html_content.gsub(JS_ESCAPE_REGEXP, JS_ESCAPE_MAP)
        escaped_content = escaped_content.gsub(JS_UTF8_ESCAPE_REGEXP, JS_UTF8_ESCAPE_MAP) if escaped_content.encoding == Encoding::UTF_8
        escaped_content = escaped_content.html_safe if html_content.html_safe?
        escaped_content
      end
      alias escape_javascript js_escape_html
    end
  end
end
