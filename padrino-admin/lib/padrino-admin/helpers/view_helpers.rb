module Padrino
  module Admin
    module Helpers
      module ViewHelpers
        # How many characters the name of a record has at most, in a title, a message or a menu.
        # @api private
        LABEL_LIMIT = 60

        # Words in the names of columns that are written in capitals.
        # @api private
        CAPITALS = /\b(?:api|css|html|id|ip|isbn|pdf|sku|url|uuid|vat|vip)\b/i.freeze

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
        # The name of a model can be a symbol, for +model:+ and +models:+. It is shown in its translation, else as the
        # language writes it in a sentence.
        #
        # @param [String] word
        #  The specified word to admin translate.
        # @param [String] default
        #   The default fallback if no word is available for the locale.
        #
        # @return [String] The translated word for the current locale.
        #
        # @example
        #   # => t('padrino.admin.add_model', model: 'order line'), and in German 'Order line'
        #   pat(:add_model, model: :order_line)
        #
        #   # => t('padrino.admin.profile', default: 'Profile')
        #   pat(:profile)
        #
        #   # => t('padrino.admin.profile', default: 'My Profile')
        #   pat(:profile, "My Profile")
        #
        def padrino_admin_translate(word, *args)
          options = args.last.is_a?(Hash) ? args.pop : {}
          options[:default] ||= Padrino::Inflections.humanize(word)
          model, models = options.values_at(:model, :models)
          options[:model] = admin_singular(model) || admin_noun(admin_account_word(model, 'name.one') || model.to_s.tr('_', ' ')) if model.is_a?(Symbol)
          options[:models] = admin_plural(models) || admin_noun(admin_account_word(models, 'name.other') || models.to_s.tr('_', ' ')) if models.is_a?(Symbol)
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
        # Returns the name of a column as the pages of a new admin show it: its translation, else its own name in words.
        #
        # @param [Symbol] model
        #   The model name for the translation.
        # @param [Symbol, String] column
        # @return [String]
        #
        # @example
        #   admin_column_name(:product, :sku) # => "SKU"
        #
        def admin_column_name(model, column)
          t("models.#{model}.attributes.#{column}", default: admin_column_default(model, column))
        end

        ##
        # Returns the names of columns for the middle of a sentence. A translation stays as it is written.
        #
        # @param [Symbol] model
        #   The model name for the translation.
        # @param [Array<Symbol, String>] columns
        # @return [String]
        #
        # @example
        #   admin_column_words(:product, %i[name sku]) # => "name, SKU"
        #
        def admin_column_words(model, columns)
          columns.map do |column|
            t("models.#{model}.attributes.#{column}", default: admin_noun(admin_column_default(model, column)).gsub(CAPITALS, &:upcase))
          end.join(', ')
        end

        ##
        # Returns an icon of images/icons.svg by the name it has there, in the colour of the text around it.
        #
        # @param [Symbol, String] name
        # @return [Padrino::SafeBuffer]
        #
        def admin_icon(name)
          content_tag(:svg, tag(:use, href: "#{image_path('icons.svg')}##{name}"), class: 'admin-icon', 'aria-hidden' => 'true')
        end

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
          admin_singular(model) || admin_account_word(model, 'name.one') || Padrino::Inflections.humanize(model)
        end
        alias mt model_translate

        ##
        # Returns the name of a page of a new admin, by its controller: the translation of its model for several records, else
        # the controller's own name in words.
        #
        # @param [Symbol, String] controller
        # @return [String]
        #
        # @example with this in locale/de.yml: { de: { models: { order: { name: { one: Bestellung, other: Bestellungen } } } } }
        #   admin_page_name(:orders) # => "Bestellungen"
        #
        def admin_page_name(controller)
          admin_plural(controller) || admin_account_word(controller, 'name.other') || Padrino::Inflections.humanize(controller)
        end

        ##
        # Returns +value+ on one line of at most +limit+ characters. Bytes that aren't valid
        # text are replaced, so the page can show any stored value. In a string of raw bytes
        # (ASCII-8BIT), every byte outside ASCII shows as "?".
        #
        # @param [Object] value
        # @param [Integer] limit
        # @return [String]
        #
        def admin_short_text(value, limit: LABEL_LIMIT)
          raw = value.to_s
          # The start of a long text is enough: cleaning a megabyte takes most of a second.
          start = raw[0, [limit * 8, raw.bytesize].min]
          text = admin_safe_text(start).gsub(/[[:space:]]+/, ' ').strip
          return text if text.length <= limit && start.bytesize == raw.bytesize

          ellipsis = raw.encoding == Encoding::BINARY ? '...' : "\u2026"
          room = limit - ellipsis.length
          # Without the last cluster, which the cut may have split.
          text = text[0, room + 1].grapheme_clusters[0...-1].join if text.length > room
          "#{text}#{ellipsis}"
        end

        ##
        # Returns +value+ as text any page can show, with a mark for each byte that isn't text and for each null character.
        #
        # @param [Object] value
        # @return [String]
        #
        def admin_safe_text(value)
          raw = value.to_s
          # A string of raw bytes gives ASCII text: any other would clash with those bytes in a form field.
          mark = raw.encoding == Encoding::BINARY ? '?' : "\uFFFD"
          raw.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: mark).scrub.tr("\0", mark)
        end

        ##
        # Returns how many records there are, such as "1,250" or, where counting stopped, "10,000+".
        #
        # @param [Array(Integer, Boolean)] count
        #   The number, and whether there are more, as {List#count_all} gives them.
        # @return [String]
        #
        def admin_count(count)
          number, more = count
          "#{number_with_delimiter(number)}#{'+' if more}"
        end

        ##
        # Returns the title of the page for the browser's tab, which says so when a form came back with errors.
        #
        # @param [String] admin
        #   The name of the admin.
        # @return [String]
        #
        def admin_title(admin)
          title = [@page_title, admin].reject { |part| part.to_s.empty? }.join(" \u00B7 ")
          @_admin_refused || !flash[:error].to_s.empty? ? "#{pat('custom_errors.title')}: #{title}" : title
        end

        ##
        # Returns a message of the flash, with the name of its record as a link when it has one, as those of
        # {SaveHelpers#admin_saved} do. Several messages are each on a line of their own.
        #
        # @param [String, Hash, Array] message
        # @return [Padrino::SafeBuffer]
        #
        def admin_flash(message)
          return message.map { |one| content_tag(:div, admin_flash(one)) }.join.html_safe if message.is_a?(Array)
          return h(message) unless message.is_a?(Hash)

          before, after = message['text'].split('%{record}', 2)
          record = message['path'] ? link_to(message['record'], message['path'], class: 'alert-link', dir: 'auto') : h(message['record'])
          h(before) + record + h(after)
        end

        private

        # The name of +model+ in the keys of its translations, such as :order_line.
        def admin_model_key(model)
          Padrino::Inflections.underscore(Padrino::Inflections.demodulize(model.to_s)).to_sym
        end

        # The name of +model+ for {#padrino_admin_translate}, for one record or for several.
        def admin_model_word(model, count = 1)
          word = admin_model_key(model)
          count == 1 ? word : Padrino::Inflections.pluralize(word.to_s).to_sym
        end

        # The translated name of a model, or nil. It is one text, or one for each number, as in { one: 'Order', other: 'Orders' }.
        def admin_singular(model)
          name = I18n.t("models.#{model}.name", default: nil)
          name.is_a?(Hash) ? name[:one] || name[:other] : name
        end

        # The same for several records, by a name such as :orders. One text is no name for several.
        def admin_plural(models)
          name = I18n.t("models.#{Padrino::Inflections.singularize(models.to_s)}.name", default: nil)
          name[:other] if name.is_a?(Hash)
        end

        # The admin's own word in the current language for the model that signs in, when that is Account, or for a field of
        # it. No other page of the project sees these, as they aren't in +models.account+.
        def admin_account_word(model, key)
          return unless %w[account accounts].include?(model.to_s) && settings.respond_to?(:admin_model) && admin_model_key(settings.admin_model) == :account

          I18n.t("padrino.admin.account.#{key}", default: nil)
        end

        def admin_column_default(model, column)
          admin_account_word(model, "attributes.#{column}") || Padrino::Inflections.humanize(column).gsub(CAPITALS, &:upcase)
        end

        # A noun in the middle of a sentence. Of the admin's languages, only German writes it with a capital.
        def admin_noun(word)
          I18n.locale.to_s.start_with?('de') ? word.sub(/\A[[:lower:]]/, &:upcase) : word.downcase
        end
      end
    end
  end
end
