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
          keys = [keys].flatten.grep(String).map { |key| info.cast(info.key, key.scrub) }.compact.uniq
          keys.empty? ? [] : Records.of(model).where(info.key => keys).to_a
        end

        ##
        # Returns a short label for +record+: its +attribute+, or its key without one.
        #
        # @param [Object] record
        # @param [Symbol, String, nil] attribute
        # @param [Integer] limit
        # @return [String]
        #
        def admin_record_label(record, attribute = nil, limit: ViewHelpers::LABEL_LIMIT)
          text = admin_short_text(record.public_send(attribute), limit: limit) if attribute && record.respond_to?(attribute)
          text.to_s.empty? ? admin_short_text(admin_record_key(record), limit: limit) : text
        end

        ##
        # Whether +record+ is the account of the person who is signed in.
        #
        # @param [Object] record
        # @return [Boolean]
        #
        def admin_own_account?(record)
          account = current_account
          !account.nil? && record.instance_of?(account.class) && admin_record_key(record) == admin_record_key(account)
        end

        private

        # What +model+ says about itself, kept for the request.
        def admin_info(model)
          (@_admin_info ||= {})[model] ||= ModelInfo.new(model)
        end

        # The attribute that names the records of +model+ on their own page, or nil.
        def admin_name_attribute(model)
          settings.admin_page_for(model)&.fetch(:title)
        end

        def admin_record_key(record)
          key = admin_info(record.class).key
          key.is_a?(Array) ? key.map { |name| record.public_send(name) } : key && record.public_send(key)
        end

        # A record's kind and its label, such as "Order #10338".
        def admin_record_title(record)
          "#{mt(admin_model_key(record.class))} #{admin_record_label(record, admin_name_attribute(record.class))}"
        end

        # What other pages call a record that is linked: its name and surname, else what names it on its own page, else
        # the first usual attribute that has a value.
        def admin_linked_label(record)
          full = record.respond_to?(:name) && record.respond_to?(:surname) ? "#{admin_try_text(record, :name)} #{admin_try_text(record, :surname)}" : ''
          return admin_short_text(full) unless full.strip.empty?

          [admin_name_attribute(record.class), *NAMES].compact.each do |attribute|
            text = record.respond_to?(attribute) ? admin_try_text(record, attribute) : ''
            return text unless text.empty?
          end

          text = admin_try_text(record, :to_s)
          text.empty? || text.start_with?('#<') ? "##{admin_record_key(record)}" : text
        end

        # One record that can't give its name must not take the whole page down.
        def admin_try_text(record, attribute)
          admin_short_text(record.public_send(attribute))
        rescue StandardError
          ''
        end
      end
    end
  end
end
