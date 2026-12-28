module Padrino
  module Admin
    module Helpers
      ##
      # Helpers of a new admin that show what a column of a record holds, whatever its type.
      #
      module ValueHelpers
        ##
        # The colour of the badge for a value of an enum, by its name; any other value gets a plain one. An app adds its
        # own words, or changes these, in its admin/app.rb:
        #
        # @example
        #   set :admin_badges, 'in_transit' => 'success', 'on_hold' => 'warning'
        #
        BADGES = {
          'success' => %w[active approved completed delivered paid published shipped],
          'warning' => %w[draft pending processing scheduled],
          'danger' => %w[cancelled canceled failed overdue refunded rejected returned],
          'secondary' => %w[archived closed disabled inactive]
        }.flat_map { |color, names| names.map { |name| [name, color] } }.to_h.freeze

        # What the values of an enum get whose colour a later one has: paid is another thing than shipped.
        BADGES_BESIDE = { 'success' => %w[primary secondary], 'warning' => %w[secondary], 'danger' => %w[secondary] }.freeze
        private_constant :BADGES_BESIDE

        ##
        # Returns what +column+ of +record+ holds, as HTML: the name of a linked record with a link to its page, a badge
        # for an enum, Yes or No, a number, a date or time in the format of the language, or text. Nothing shows as a dash.
        #
        # @param [Object] record
        # @param [Symbol, String] column
        #   A column, or any other method of the record without arguments.
        # @param [Boolean] full
        #   Whether to show a text whole, with its lines, and the time of a day, rather than what fits in a list.
        # @param [Integer] limit
        #   How many characters of a text fit in the list.
        # @return [Padrino::SafeBuffer]
        #
        # @example
        #   admin_value(order, :status)
        #   # => <span class="badge text-success-emphasis bg-success-subtle border-success-subtle" dir="auto">Paid</span>
        #
        def admin_value(record, column, full: false, limit: 120)
          info = admin_info(record.class)
          kind = info.kind(column)
          value = kind == :enum ? admin_enum_name(record, column) : admin_read(record, column)
          return admin_no_value if value.nil? || (value.is_a?(String) && admin_short_text(value).empty?)

          case kind
          when :enum then return admin_badge(value, admin_enum_word(record.class, column, value), admin_badge_colors(record.class, column))
          when :link then return admin_link_to_record(record, column, info.link(column))
          when :clock then return admin_time(value, clock: true) if value.respond_to?(:sec)
          end

          case value
          when true, false then h(pat(value ? :value_yes : :value_no))
          when Numeric then h(admin_number(record, column, value))
          when Date, Time then admin_time(value, zone: full)
          else
            return content_tag(:div, admin_safe_text(value), class: 'admin-long', dir: 'auto') if full

            content_tag(:span, admin_short_text(value, limit: limit), dir: 'auto')
          end
        end

        ##
        # Returns what {#admin_value} shows for +column+ of +record+ as a few plain words, for a line of several values. A
        # number has the name of the column before it, and a Yes is that name, as neither says much alone.
        #
        # @param [Object] record
        # @param [Symbol, String] column
        # @return [Padrino::SafeBuffer, nil]
        #   nil for nothing and for a No.
        #
        def admin_value_words(record, column)
          kind = admin_info(record.class).kind(column)
          value = admin_read(record, column)
          name = admin_column_name(admin_model_key(record.class), column) if value == true || (kind.nil? && value.is_a?(Numeric))
          return (content_tag(:bdi, name) if value) if kind == :boolean

          shown = admin_value(record, column, limit: TextHelpers::LABEL_LIMIT)
          return if shown == (@_admin_no_value ||= admin_no_value)

          words = strip_tags(shown).html_safe
          content_tag(:bdi, name ? h("#{name}: ") + words : words)
        end

        ##
        # Returns the badge for +value+, a name such as "in_review", in the colour that {BADGES} or the app's
        # +admin_badges+ give it.
        #
        # @param [String, Symbol] value
        # @param [String] label
        #   What the badge says, if not the value in words.
        # @param [Hash{String => String}] colors
        #   The colour of each value.
        # @return [Padrino::SafeBuffer]
        #
        def admin_badge(value, label = nil, colors = BADGES.merge(admin_own_badges))
          name = admin_short_text(value)
          color = colors[admin_badge_word(name)]
          look = if color == 'secondary' then ' text-body-secondary bg-body-tertiary'
                 elsif color then " text-#{color}-emphasis bg-#{color}-subtle border-#{color}-subtle"
                 end
          content_tag(:span, label || Padrino::Inflections.humanize(name), class: "badge#{look}", dir: 'auto')
        end

        ##
        # Returns a dash for a value that isn't there. A screen reader reads +words+ instead.
        #
        # @param [String] words
        # @return [Padrino::SafeBuffer]
        #
        def admin_no_value(words = pat(:not_set))
          content_tag(:span, "\u2013", class: 'text-body-secondary', 'aria-hidden' => 'true') +
            content_tag(:span, words, class: 'visually-hidden')
        end

        ##
        # Returns a date, or a date and time, in the format of the current language, with the exact one in the tag.
        #
        # @param [Date, Time] value
        # @param [Boolean] clock
        #   Whether the value is a time of day, without a date.
        # @param [Boolean] day
        #   Whether the date is enough.
        # @param [Boolean] zone
        #   Whether the time has its zone behind it, which the tag's title says too.
        # @return [Padrino::SafeBuffer]
        #
        def admin_time(value, clock: false, day: false, zone: true)
          return time_tag(value, value.strftime(value.sec.zero? ? '%H:%M' : '%H:%M:%S'), datetime: value.strftime('%H:%M:%S')) if clock

          timed = value.respond_to?(:hour) && !day
          format = timed ? '%Y-%m-%d %H:%M' : '%Y-%m-%d'
          # A language can come without names for the months, or without this format.
          format = pat(timed ? :time_format : :date_format, default: format) if I18n.exists?(:'date.abbr_month_names')
          words = I18n.localize(value, format: timed && zone ? "#{format} %Z" : format).strip
          time_tag(value, words, title: (admin_exact_time(value) if value.respond_to?(:hour)))
        end

        ##
        # Says how long ago +time+ was, with the exact time in the tag. A time more than a week ago or still to come is
        # shown as it is, and so is a date or a value that isn't a time.
        #
        # @param [Time, Date, nil] time
        # @param [Boolean] day
        #   Whether the date is enough for a time that is shown as it is.
        # @return [Padrino::SafeBuffer]
        #
        def admin_time_ago(time, day: false)
          return h(admin_short_text(time)) unless time.respond_to?(:strftime) && time.respond_to?(:to_time)

          age = Time.now - time.to_time
          return admin_time(time, day: day) if age.negative? || age > 604_800 || !time.respond_to?(:hour)

          words = time_ago_in_words(time)
          # Some Spanish and Czech ones say "ago" already.
          words = pat(:time_ago, time: words) unless words.include?(pat(:time_ago, time: '').strip)
          time_tag(time, words, title: admin_exact_time(time))
        end

        private

        def admin_badge_word(value)
          admin_short_text(value).downcase.gsub(/[^[:alnum:]]+/, '_')
        end

        def admin_own_badges
          settings.respond_to?(:admin_badges) ? settings.admin_badges.to_h { |key, color| [admin_badge_word(key), color.to_s] } : {}
        end

        # The colours of the values of an enum. Of those that {BADGES} gives the same, the last in the order of the enum
        # keeps it, unless the app gave it to another, and the rest get one that no other value has, or none.
        def admin_badge_colors(model, column)
          (@_admin_badge_colors ||= {})[[model, column.to_s]] ||= begin
            own = admin_own_badges
            colors = BADGES.merge(own)
            words = admin_info(model).enum_values(column).keys.map { |name| admin_badge_word(name) }
            taken = own.values_at(*words)
            (words - own.keys).reverse.group_by { |word| BADGES[word] }.each do |color, same|
              same.shift unless taken.include?(color)
              same.each { |word| colors[word] = (BADGES_BESIDE.fetch(color, []) - words.map { |other| colors[other] }).first }
            end
            colors
          end
        end

        # What people read for the value +name+ of an enum: its translation, such as models.order.values.status.paid, else the
        # name in words. A class that inherits from another has the words of that one too.
        def admin_enum_word(model, column, name)
          words = (@_admin_enum_words ||= {}).fetch([model, column.to_s]) do |key|
            found = model.ancestors.grep(Class).map { |owner| I18n.t("models.#{admin_model_key(owner)}.values.#{column}", default: nil) }
            # By text: a value in the database can be bytes that make no symbol.
            @_admin_enum_words[key] = found.grep(Hash).reverse.inject({}, :merge).transform_keys(&:to_s)
          end
          words[name.to_s] || Padrino::Inflections.humanize(admin_short_text(name))
        end

        # The name of the value an enum column of +record+ holds, else that value as text.
        def admin_enum_name(record, column)
          value = record[column.to_sym]
          # Active Record reads a value without a name as nil.
          value = record.read_attribute_before_type_cast(column.to_s) if value.nil? && record.respond_to?(:read_attribute_before_type_cast)
          (admin_info(record.class).enum_values(column).key(value) || value).to_s
        end

        def admin_exact_time(time)
          time.respond_to?(:hour) ? time.strftime('%Y-%m-%d %H:%M:%S %Z') : time.to_s
        end

        # An amount in the format of the language, or a number such as a year or a key as it is.
        def admin_number(record, column, value)
          text = admin_decimals(value, admin_value_scale(record, column, value))
          return text if admin_plain_number?(record.class, column)

          format = I18n.t(:'number.format', default: {})
          number_with_delimiter(text, delimiter: format[:delimiter] || '', separator: format[:separator] || '.')
        end

        def admin_plain_number?(model, column)
          ModelInfo::PLAIN_NUMBER.match?(column.to_s) || column.to_s == admin_info(model).key
        end

        # The fewest decimals to show: those the column keeps, else two for a decimal, which is mostly money, so that a
        # list and the page of a record show the same.
        def admin_value_scale(record, column, value)
          admin_info(record.class).size(column)[1] || (value.is_a?(BigDecimal) ? 2 : 0)
        end

        # +value+ with at least +scale+ decimals, and never fewer than it has.
        def admin_decimals(value, scale)
          text = value.is_a?(BigDecimal) ? value.to_s('F') : value.to_s
          return text unless !value.is_a?(Integer) && text.match?(/\A-?\d+\.\d+\z/)

          whole, decimals = text.split('.')
          decimals = decimals.sub(/0+\z/, '').ljust(scale, '0')
          decimals.empty? ? whole : "#{whole}.#{decimals}"
        end
      end
    end
  end
end
