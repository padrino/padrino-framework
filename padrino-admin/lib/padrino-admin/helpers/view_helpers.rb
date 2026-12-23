module Padrino
  module Admin
    module Helpers
      module ViewHelpers
        # Maximum character length for a record label used in flash messages,
        # page titles, headings, confirmation dialogs, and ARIA labels.
        RECORD_LABEL_LIMIT = 60

        ##
        # Icon's Bootstrap helper.
        #
        # @param [Symbol] icon
        #  The specified icon type.
        #
        # @param [Symbol] tag
        #   The HTML tag.
        #
        # @return [String] HTML tag with prepend icon
        #
        # @example
        #   tag_icon(:edit, :list)
        #
        def tag_icon(icon, tag = nil)
          content = content_tag(:i, '', class: "fa fa-#{icon}")
          content << " #{tag}"
        end

        ##
        # Translates a given word for padrino admin.
        #
        # @param [String] word
        #  The specified word to admin translate.
        # @param [String] default
        #   The default fallback if no word is available for the locale.
        #
        # @return [String] The translated word for the current locale.
        #
        # @example
        #   # => t('padrino.admin.profile', default: 'Profile')
        #   pat(:profile)
        #
        #   # => t('padrino.admin.profile', default: 'My Profile')
        #   pat(:profile, "My Profile")
        #
        def padrino_admin_translate(word, *args)
          options = args.last.is_a?(Hash) ? args.pop : {}
          options[:default] ||= Padrino::Inflections.humanize(word)
          t("padrino.admin.#{word}", options)
        end
        alias pat padrino_admin_translate

        ##
        # Translates attribute name for the given model.
        #
        # @param [Symbol] model
        #  The model name for the translation.
        # @param [Symbol] attribute
        #  The attribute name in the model to translate.
        #
        # @return [String] The translated attribute name for the current locale.
        #
        # @example
        #   # => t('models.account.attributes.email', default: 'Email')
        #   mat(:account, :email)
        #
        def model_attribute_translate(model, attribute)
          t("models.#{model}.attributes.#{attribute}", default: Padrino::Inflections.humanize(attribute))
        end
        alias t_attr model_attribute_translate
        alias mat t_attr

        ##
        # Translates model name.
        #
        # @param [Symbol] attribute
        #  The attribute name in the model to translate.
        #
        # @return [String] The translated model name for the current locale.
        #
        # @example
        #   # => t('models.account.name', default: 'Account')
        #   mt(:account)
        #
        def model_translate(model)
          t("models.#{model}.name", default: Padrino::Inflections.humanize(model))
        end
        alias mt model_translate

        ##
        # Returns +value+ on one line of at most +limit+ characters. Bytes that aren't valid
        # text are replaced, so the page can show any stored value. In a string of raw bytes
        # (ASCII-8BIT), every byte outside ASCII shows as "?".
        #
        # @param [Object] value
        # @param [Integer] limit
        # @return [String]
        #
        def admin_short_text(value, limit: RECORD_LABEL_LIMIT)
          text = admin_safe_text(value).gsub(/[[:space:]]+/, ' ').strip
          return text if text.length <= limit

          # Without the last cluster, which the cut may have split.
          ellipsis = value.to_s.encoding == Encoding::BINARY ? '...' : "\u2026"
          "#{text[0, limit - ellipsis.length + 1].grapheme_clusters[0...-1].join}#{ellipsis}"
        end

        ##
        # Returns +value+ as text any page can show, with a mark for each byte that isn't text.
        #
        # @param [Object] value
        # @return [String]
        #
        def admin_safe_text(value)
          raw = value.to_s
          # A string of raw bytes gives ASCII text: any other would clash with those bytes in a form field.
          mark = raw.encoding == Encoding::BINARY ? '?' : "\uFFFD"
          raw.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: mark).scrub
        end

        ##
        # Returns a short label for +record+: its +attribute+, or its id without one.
        #
        # @param [Object] record
        # @param [Symbol, String, nil] attribute
        # @param [Integer] limit
        # @return [String]
        #
        def admin_record_label(record, attribute = nil, limit: RECORD_LABEL_LIMIT)
          text = admin_short_text(record.public_send(attribute), limit: limit) if attribute && record.respond_to?(attribute)
          return text unless text.to_s.empty?

          key = record.id
          # The id of a Sequel model is nil when its key has another name.
          key = record.pk if key.nil? && record.respond_to?(:pk_hash) && record.primary_key
          admin_short_text(key, limit: limit)
        end

        ##
        # Returns the error messages of +record+ that its form can't show beside a field.
        #
        # @param [Object] record
        # @param [Symbol] model
        #   The model name for the translation of the attributes.
        # @param [Array<Symbol>] fields
        #   The attributes the form has fields for.
        # @return [Array<String>]
        #
        def admin_other_errors(record, model, fields)
          errors = record.errors
          names = errors.respond_to?(:attribute_names) ? errors.attribute_names : errors.keys
          (names - fields).flat_map do |name|
            label = Array(name).map { |attribute| mat(model, attribute) }.join(', ') unless name == :base
            Array(errors[name]).map { |message| [label, admin_short_text(message, limit: Float::INFINITY)].compact.join(' ') }
          end
        end
      end
    end
  end
end
