module Padrino
  module Admin
    module Helpers
      ##
      # Helpers of a new admin that set one field of the records selected in a list.
      #
      module ChangeHelpers
        # How many records can be changed at once. A list with more on a page has no menu for it.
        # @api private
        CHANGE_LIMIT = 200
        # How many of the refused records the message names.
        # @api private
        NAMED_REFUSALS = 5
        # How long the names can be, and the keys kept: the session may be a cookie, which holds 4 KB.
        # @api private
        FLASH_BYTES = 1000

        ##
        # Returns the fields that the menu "Change selected" of a list has: the enum and yes/no columns that the page of the
        # model names as +change+ (see {Pages#admin_page}) and the account may change. The model of the accounts has none.
        #
        # @param [Padrino::Admin::List] list
        # @return [Array<Hash>]
        #   each with its +:name+, its +:column+, its +:options+ as +[label, value]+ pairs, and whether they are too +:many+
        #   for a button each.
        #
        def admin_change_fields(list)
          model = list.model
          return [] unless list.records.size.between?(1, CHANGE_LIMIT) && admin_link_path(model, :change_many)
          return [] unless list.records.any? { |record| admin_change_allowed?(model, admin_record_key(record)) }

          admin_change_columns(model).map do |column, options|
            { name: admin_column_name(admin_model_key(model), column), column: column, options: options, many: options.size > ModelInfo::FEW_NAMES }
          end
        end

        ##
        # Returns the button that sets +column+ of the selected records to +value+, or without one to what its menu says.
        #
        # @param [Symbol] route
        #   The controller of the list.
        # @param [String] label
        # @param [String] column
        # @param [String, nil] value
        # @param [Hash] options
        #   Attributes for the button.
        # @return [Padrino::SafeBuffer]
        #
        def admin_change_button(route, label, column, value = nil, **options)
          # The rows belong to a form that opens an address, where the token must not be, so only this button has it.
          address = url(route, :change_many, admin_list_params(column: column, value: value).compact)
          content_tag(:button, label, options.merge(form: 'bulk', formmethod: 'post', formaction: address, name: csrf_param, value: csrf_token))
        end

        ##
        # Sets a field of the records selected in a list, one by one: when one is refused the others still change.
        # Only a field and a value that the menu has are taken; for any other nothing changes.
        #
        # @param [Class] model
        # @param [Hash] params
        #   Those of the request: the +ids+, the +column+, and its +value+ or, from a menu, the one in +change+.
        # @return [Hash]
        #   with the messages for +:success+ and +:error+, and the keys of the records left +:unchanged+; nil for what
        #   there isn't.
        #
        def admin_change(model, params)
          column = params[:column]
          value = params[:value] || (params[:change][column] if params[:change].is_a?(Hash) && column.is_a?(String))
          choice = admin_change_columns(model)[column]&.rassoc(value)
          keys = [params[:ids]].flatten.grep(String).map(&:scrub).uniq
          return { error: pat(:nothing_changed) } if choice.nil? || keys.empty? || keys.size > CHANGE_LIMIT

          refused = keys.map { |key| [key, admin_change_one(model, key, column, value)] }.reject { |_, message| message.nil? }
          left = refused.map(&:first)
          { success: (admin_changed(model, keys.size - left.size, column, choice.first) if left.size < keys.size),
            error: (admin_change_refusals(refused.map(&:last)) if left.any?), unchanged: (left if left.sum(&:bytesize) <= FLASH_BYTES) }
        end

        private

        # The columns that can be changed for several records of +model+, each with its options.
        def admin_change_columns(model)
          return {} if model.ancestors.any? { |ancestor| ancestor.name == settings.admin_model.to_s }

          info = admin_info(model)
          columns = Array(settings.admin_page_for(model)&.fetch(:change)).map(&:to_s)
          columns.select { |column| %i[enum boolean].include?(info.kind(column)) && info.writable?(column) }
                 .to_h { |column| [column, admin_choices(info.kind(column), info.enum_values(column).keys)] }
        end

        # Whether the account may open the form of the record with +key+ and send it.
        def admin_change_allowed?(model, key)
          %i[edit update].all? { |action| admin_link_path(model, action, id: key) }
        end

        # Changes the record with +key+. Returns the message when it couldn't, else nil.
        def admin_change_one(model, key, column, value)
          return admin_change_refusal(model, key, pat(:cannot_open_this)) unless admin_change_allowed?(model, key)

          # Found just before it is saved, as saving another one can change it.
          record = admin_find(model, key)
          return admin_change_refusal(model, key, pat(:missing_record, model: admin_model_word(model))) unless record
          return if admin_save(record, column => value)

          reason = admin_other_errors(record, admin_model_key(model), []).join(' ')
          raise 'its model stopped the save without a message' if reason.empty?

          admin_change_refusal(model, key, reason, record)
        rescue StandardError => e # one that can't be saved is no reason to stop
          Padrino.logger&.error("#{model} #{admin_short_text(key)} couldn't be changed: #{e.class}: #{e.message.dup.force_encoding(Encoding::UTF_8).scrub}")
          admin_change_refusal(model, key, pat(:broken), record)
        end

        # The message for the record with +key+: it links to the row of the +record+, if there is one.
        def admin_change_refusal(model, key, reason, record = nil)
          name = record ? admin_record_label(record, admin_name_attribute(model)) : "##{admin_short_text(key)}"
          { 'text' => "#{pat(:not_changed)} #{admin_short_text(reason, limit: 120)}", 'record' => name, 'path' => ("#row-#{Rack::Utils.escape_path(key)}" if record) }
        end

        def admin_changed(model, count, column, label)
          text = pat(:changed_many, count: count, model: admin_model_word(model), models: admin_model_word(model, 2))
          "#{text} #{admin_column_name(admin_model_key(model), column)}: #{label}"
        end

        # The first messages, how many more there are, and what to do about those whose reason is only in the log.
        def admin_change_refusals(messages)
          size = 0
          named = messages.first(NAMED_REFUSALS).take_while.with_index { |message, index| (size += message.values.join.bytesize) <= FLASH_BYTES || index.zero? }
          named << pat(:and_more, count: messages.size - named.size) if named.size < messages.size
          named << pat(:broken_hint) if messages.any? { |message| message['text'].end_with?(pat(:broken)) }
          named
        end
      end
    end
  end
end
