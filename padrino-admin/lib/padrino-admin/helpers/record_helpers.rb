module Padrino
  module Admin
    module Helpers
      ##
      # Helpers of a new admin that find a record by its key and say what it is called.
      #
      module RecordHelpers
        # The attributes that can name a record whose page doesn't say which one does, the best ones first.
        # @api private
        NAMES = %i[name title label full_name username email slug code].freeze

        ##
        # Finds the record of +model+ with the given key, or nil. A text that can't be a key finds nothing.
        #
        # @param [Class] model
        # @param [String] key
        # @return [Object, nil]
        #
        def admin_find(model, key)
          admin_find_all(model, key).first
        end

        ##
        # Finds the records of +model+ with the given keys. A text that can't be a key finds nothing.
        #
        # @param [Class] model
        # @param [Array<String>, String, nil] keys
        # @return [Array<Object>]
        #
        def admin_find_all(model, keys)
          info = admin_info(model)
          keys = [keys].flatten.grep(String).map { |key| info.cast(info.key, key) }.compact.uniq
          keys.empty? ? [] : Records.of(model).where(info.key => keys).to_a
        end

        ##
        # Returns a short label for +record+: its +attribute+, or "#" with its key when that is blank or the key itself.
        #
        # @param [Object] record
        # @param [Symbol, String, nil] attribute
        # @param [Integer] limit
        # @return [String]
        #
        def admin_record_label(record, attribute = nil, limit: ViewHelpers::LABEL_LIMIT)
          named = attribute && !%w[id _id].include?(attribute.to_s) && record.respond_to?(attribute)
          text = admin_short_text(admin_info(record.class).value(record, attribute), limit: limit) if named
          text.to_s.empty? ? "##{admin_short_text(admin_record_key(record), limit: limit)}" : text
        end

        ##
        # Whether +record+ is the account of the person who is signed in, also when its class only inherits from that of the
        # accounts, or the other way round.
        #
        # @param [Object] record
        # @return [Boolean]
        #
        def admin_own_account?(record)
          account = current_account
          !account.nil? && !(record.class <=> account.class).nil? && admin_record_key(record) == admin_record_key(account)
        end

        ##
        # Returns the name of the person who is signed in, if the account has one, and the email.
        #
        # @return [Array<String>]
        #
        def admin_account_lines
          names = %i[name surname].select { |name| current_account.respond_to?(name) }.map { |name| admin_try_text(current_account, name) }
          [names.reject(&:empty?).join(' '), admin_record_label(current_account, :email)].reject(&:empty?)
        end

        private

        # What +model+ says about itself, kept for the request.
        def admin_info(model)
          (@_admin_info ||= {})[model] ||= ModelInfo.new(model)
        end

        # The value of a column. Ruby can't count with a BSON::Decimal128, so it is a BigDecimal here, or the text MongoDB has
        # for one that would take a line of digits.
        def admin_read(record, column)
          value = admin_info(record.class).value(record, column)
          return value unless value.respond_to?(:to_big_decimal)

          number = value.to_big_decimal
          number.exponent.abs <= 34 ? number : value.to_s
        end

        # Whether +column+ is the role of the person's own account, which nobody can change: the last one with a role could
        # lock everybody out.
        def admin_own_role?(record, column)
          column.to_s == 'role' && admin_own_account?(record)
        end

        # Whether the account may see what the records of +model+ are called: it may open their list, or no page has them.
        def admin_names_open?(model)
          (@_admin_names_open ||= {}).fetch(model) { @_admin_names_open[model] = !admin_linked_page(model) || !admin_link_path(model, :index).nil? }
        end

        # Whether a form can't set +column+ of a record that was saved: the key, and what the model keeps as it was made.
        def admin_fixed?(record, column)
          !Records.new?(record) && admin_info(record.class).fixed?(column)
        end

        # What {Pages#admin_page} declares in the controller that answers, or nil when that isn't for the records of +model+.
        def admin_answering_page(model)
          page = settings.admin_pages[request.controller]
          page if settings.admin_pages_for(model).include?(page)
        end

        # The page that says how the records of +model+ are shown: the one that answers, else the one that links go to.
        def admin_page_of(model)
          admin_answering_page(model) || admin_linked_page(model)
        end

        # The page that a link to the records of +model+ goes to: the nearest one that the account may open, first the one that
        # answers. It is the first one when there is none to open, and nil without any.
        def admin_linked_page(model)
          answers = request.controller
          (@_admin_linked_pages ||= {}).fetch([answers, model]) do |key|
            pages = settings.admin_pages_for(model)
            own = pages.select { |page| page[:model] == model.name && page.equal?(settings.admin_pages[answers]) }
            @_admin_linked_pages[key] = (own | pages).find { |page| admin_page_path(page, :index) } || pages.first
          end
        end

        def admin_record_key(record)
          info = admin_info(record.class)
          info.key.is_a?(Array) ? info.key.map { |name| info.value(record, name) } : info.key && info.value(record, info.key)
        end

        # A record's kind and its label, such as "Order #10338".
        def admin_record_title(record)
          "#{admin_model_name(record.class)} #{admin_record_label(record, admin_page_of(record.class)&.fetch(:title))}"
        end

        # What other pages call a record that is linked: its name and surname, else what names it on its own page, else
        # the first usual attribute that has a value. It is "#" with the key for an account that may open neither the list of
        # such records nor this one, and on a page without a +title+.
        def admin_linked_label(record)
          number = admin_record_label(record)
          return number unless admin_names_open?(record.class) || admin_link_path(record.class, :show, id: admin_record_key(record))

          page = admin_linked_page(record.class)
          return number if page && page[:title].nil?

          full = record.respond_to?(:name) && record.respond_to?(:surname) ? "#{admin_try_text(record, :name)} #{admin_try_text(record, :surname)}" : ''
          return admin_short_text(full) unless full.strip.empty?

          [page&.fetch(:title), *NAMES].compact.each do |attribute|
            text = record.respond_to?(attribute) ? admin_try_text(record, attribute) : ''
            return text unless text.empty?
          end

          text = admin_try_text(record, :to_s)
          text.empty? || text.start_with?('#<') ? number : text
        end

        # One record that can't give its name must not take the whole page down.
        def admin_try_text(record, attribute)
          admin_short_text(admin_info(record.class).value(record, attribute))
        rescue StandardError
          ''
        end
      end
    end
  end
end
