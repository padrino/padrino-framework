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
          admin_model_text(model, "attributes.#{column}", column)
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
          columns.map { |column| admin_model_text(model, "attributes.#{column}", column, sentence: true) }.join(', ')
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
          t("models.#{model}.name", default: Padrino::Inflections.humanize(model))
        end
        alias mt model_translate

        ##
        # Returns the name of a model as the pages of a new admin show it: its translation, else its own name in words.
        #
        # @param [Symbol, Class] model
        # @return [String]
        #
        # @example
        #   admin_model_name(:order_line) # => "Order line"
        #
        def admin_model_name(model)
          key = admin_model_key(model)
          admin_model_text(key, %w[name.one name.other name], key)
        end

        ##
        # Returns the name of a model for the middle of a sentence. A translation stays as it is written.
        #
        # @param [Symbol, Class] model
        # @param [Integer] count
        #   For how many records: one, or any other number for several.
        # @return [String]
        #
        # @example
        #   pat(:add_model, model: admin_model_word(:order_line))         # => "New order line"
        #   pat(:show_all, models: admin_model_word(:order_line, 2))      # => "Show all order lines"
        #
        def admin_model_word(model, count = 1)
          key = admin_model_key(model)
          return admin_model_text(key, %w[name.one name.other name], key, sentence: true) if count == 1

          admin_model_text(key, 'name.other', Padrino::Inflections.pluralize(key.to_s), sentence: true)
        end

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
          admin_model_text(Padrino::Inflections.singularize(controller.to_s), 'name.other', controller)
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

        # What the pages of a new admin call a model or a column of it: the text of +keys+ in the locale files, else +name+ in
        # words. In each language the project's text comes first and then the admin's own, which only the account that signs
        # in has. No other page or helper sees those.
        def admin_model_text(model, keys, name, sentence: false)
          signs_in = model.to_s == 'account' && settings.respond_to?(:admin_model) && admin_model_key(settings.admin_model) == :account
          places = admin_languages.product(["models.#{model}", *('padrino.admin_account' if signs_in)], Array(keys))
          text = places.lazy.filter_map do |language, owner, key|
            found = I18n.t("#{owner}.#{key}", locale: language, default: nil, fallback: false)
            next unless found.is_a?(String)

            sentence && owner.start_with?('padrino') ? admin_noun(found) : found
          end.first
          return text if text

          words = Padrino::Inflections.humanize(name)
          (sentence ? admin_noun(words) : words).gsub(CAPITALS, &:upcase)
        end

        # The current language, those the project falls back to, and English.
        def admin_languages
          others = I18n.respond_to?(:fallbacks) ? I18n.fallbacks[I18n.locale] : []
          [I18n.locale, *others, :en].uniq.select { |language| I18n.locale_available?(language) }
        end

        # A noun in the middle of a sentence. Of the admin's languages, only German writes it with a capital.
        def admin_noun(word)
          I18n.locale.to_s.start_with?('de') ? word.sub(/\A[[:lower:]]/, &:upcase) : word.downcase
        end
      end
    end
  end
end
