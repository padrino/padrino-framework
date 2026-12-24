module Padrino
  module Admin
    module Helpers
      ##
      # Asks before deleting records of a new admin, says what happens to those that point at them, and deletes them.
      #
      module DeleteHelpers
        # How many records the page names before it only counts the others.
        # @api private
        NAMED_RECORDS = 10

        ##
        # What is about to be deleted: the +records+ and their +ids+, as text. They leave out the person's own account
        # and what it would be deleted with, and +own_account+ says that there were such. +title+ is the question for the
        # page. +names+ are those of the first records, and +more+ says how many others there are. +effects+ says what
        # happens to the records that point at them: the names of their associations, each with a count, by :blocks,
        # :deletes, :unlinks and :keeps.
        #
        Deletion = Struct.new(:records, :ids, :own_account, :title, :names, :more, :effects, keyword_init: true) do
          # Whether it is certain that nothing would be deleted: what is deleted too can be what blocks, and Mongoid
          # can delete some of several records.
          def refused?
            effects[:blocks].any? && effects[:deletes].empty? && (records.one? || Records.all_or_none?(records.first.class))
          end
        end

        ##
        # Describes the records with the given keys for the page that asks before deleting them.
        #
        # @param [Class] model
        # @param [Array<String>, String, nil] keys
        # @return [Deletion]
        #
        def admin_deletion(model, keys)
          own, records = admin_find_all(model, keys).partition { |record| admin_deletes_own_account?(record) }
          names = records.first(NAMED_RECORDS).map { |record| admin_record_label(record, admin_page_of(model)&.fetch(:title)) }
          title = if records.one? then pat(:delete_title, model: names.first)
                  else pat(:delete_many_title, count: records.size, models: admin_model_word(model, 2))
                  end
          Deletion.new(records: records, ids: records.map { |record| admin_record_key(record).to_s }, own_account: own.any?, title: title,
                       names: names, more: records.size - names.size, effects: admin_delete_effects(model, records))
        end

        ##
        # Deletes +records+, one or several: all of them or, when the database or the model refuses one, none (on
        # Mongoid, those before it are gone). The person's own account is never deleted, also not along with another
        # record. Returns whether they were deleted; if not, {#admin_destroy_error} says why.
        #
        # @param [Object, Array<Object>] records
        # @return [Boolean]
        #
        def admin_destroy(records)
          records = [records].flatten
          @_admin_destroy_error = (pat(:own_account) if records.any? { |record| admin_deletes_own_account?(record) })
          return false if @_admin_destroy_error

          model = records.first.class
          deleted = []
          signed_in = admin_account_stored?
          done = Records.all_or_none(model) do
            next unless records.all? { |record| Records.destroy(record) && deleted << record }

            # What goes with a record can take the account along. ceiling: Mongoid can't undo that.
            @_admin_destroy_error = pat(:own_account) if signed_in && Records.all_or_none?(model) && !admin_account_stored?
            @_admin_destroy_error.nil?
          end
          return true if done
          return false if @_admin_destroy_error

          admin_destroy_refuse(records, deleted, admin_destroy_reason(records[deleted.size]))
        rescue StandardError => e
          raise unless Records.in_use?(e)

          admin_destroy_refuse(records, deleted, pat(:record_in_use))
        end

        ##
        # Returns the message for records that {#admin_destroy} didn't delete.
        #
        # @return [String]
        #
        def admin_destroy_error
          @_admin_destroy_error
        end

        ##
        # Returns the message for records that were deleted.
        #
        # @param [Object, Array<Object>] records
        # @return [String]
        #
        def admin_deleted(records)
          records = [records].flatten
          return pat(:deleted, record: admin_record_title(records.first)) if records.one?

          pat(:deleted_many, count: number_with_delimiter(records.size), models: admin_model_word(records.first.class, 2))
        end

        private

        # Whether +record+ is the person's own account, or one that the account is deleted with.
        def admin_deletes_own_account?(record)
          account = current_account
          admin_own_account?(record) || admin_info(record.class).dependents.any? do |dependents|
            next unless dependents.effect == :deletes && dependents.model <=> account.class

            { dependents.column => record.public_send(dependents.owner_key) }.merge(dependents.type || {}).all? do |column, value|
              !value.nil? && account.respond_to?(column) && account.public_send(column) == value
            end
          end
        end

        def admin_account_stored?
          model = current_account.class
          !admin_info(model).orm.nil? && !admin_find(model, admin_record_key(current_account).to_s).nil?
        end

        # One count for each association. What the account may not open is there without its name and number.
        def admin_delete_effects(model, records)
          effects = { blocks: [], deletes: [], unlinks: [], keeps: [] }
          return effects if records.empty?

          # A class that inherits from the page's model can have associations of its own.
          model = records.first.class if records.map(&:class).uniq.one?
          admin_info(model).dependents.each do |dependents|
            count = admin_dependents_count(dependents, records)
            next unless count

            hidden = !admin_names_open?(dependents.model)
            effects[dependents.effect] << (hidden ? pat(:other_records) : "#{admin_column_name(admin_model_key(model), dependents.name)}: #{count}")
          end
          effects.transform_values(&:uniq)
        end

        # How many records point at +records+, or nil without any.
        def admin_dependents_count(dependents, records)
          keys = records.map { |record| record.public_send(dependents.owner_key) }.compact
          count = Records.of(dependents.model).where({ dependents.column => keys }.merge(dependents.type || {})).count
          admin_count(count) if count.first.positive?
        # A table that is missing.
        rescue StandardError
          nil
        end

        # Why the model didn't delete +record+, or nothing when it doesn't say.
        def admin_destroy_reason(record)
          errors = record.errors
          # The words of an association that restricts are Active Record's, and often only in English.
          kinds = errors.respond_to?(:details) ? errors.details.values.flatten.map { |detail| detail[:error] } : []
          return pat(:record_in_use) if kinds.any? { |kind| kind.is_a?(Symbol) && kind.to_s.include?('restrict') }

          admin_other_errors(record, admin_model_key(record.class), []).join(' ')
        end

        # The record after the +deleted+ ones is the one that refused. A database can also refuse at the end.
        def admin_destroy_refuse(records, deleted, reason)
          refused = records[deleted.size]
          deleted = [] if Records.all_or_none?(records.first.class)
          outcome = deleted.any? ? admin_deleted(deleted) : pat(:nothing_deleted)
          texts = [(outcome if records.size > 1), (pat(:not_deleted, record: admin_record_title(refused)) if refused), reason]
          @_admin_destroy_error = texts.reject { |text| text.to_s.empty? }.join(' ')
          false
        end
      end
    end
  end
end
