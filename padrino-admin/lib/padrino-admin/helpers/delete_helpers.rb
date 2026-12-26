module Padrino
  module Admin
    module Helpers
      ##
      # Asks before deleting records of a new admin, names those that point at them, and deletes them.
      #
      module DeleteHelpers
        # How many records the page names before it only counts the others.
        # @api private
        NAMED_RECORDS = 10

        ##
        # What is about to be deleted: the +records+ and their +ids+, as text. They leave out the person's own account,
        # and +own_account+ says that it was among them. +title+ is the question for the page. +names+ are those of the
        # first records, and +more+ says how many others there are. +links+ has the name of each association with records
        # that point at them, with their number.
        #
        Deletion = Struct.new(:records, :ids, :own_account, :title, :names, :more, :links, keyword_init: true)

        ##
        # Describes the records with the given keys for the page that asks before deleting them.
        #
        # @param [Class] model
        # @param [Array<String>, String, nil] keys
        # @return [Deletion]
        #
        def admin_deletion(model, keys)
          own, records = admin_find_all(model, keys).partition { |record| admin_own_account?(record) }
          names = records.first(NAMED_RECORDS).map { |record| admin_record_label(record, admin_page_of(model)&.fetch(:title)) }
          title = if records.one? then pat(:delete_title, model: names.first)
                  else pat(:delete_many_title, count: records.size, models: admin_model_word(model, 2))
                  end
          Deletion.new(records: records, ids: records.map { |record| admin_record_key(record).to_s }, own_account: own.any?, title: title,
                       names: names, more: records.size - names.size, links: admin_links(records))
        end

        ##
        # Deletes +records+, one or several: all of them or, when the database or the model refuses one, none (on
        # Mongoid, those before it are gone). The person's own account isn't deleted, also not along with another record
        # (Mongoid can't undo that). Returns whether they were deleted; if not, {#admin_destroy_error} says why.
        #
        # @param [Object, Array<Object>] records
        # @return [Boolean]
        #
        def admin_destroy(records)
          records = [records].flatten
          @_admin_destroy_error = (pat(:own_account) if records.any? { |record| admin_own_account?(record) })
          return false if @_admin_destroy_error

          model = records.first.class
          deleted = []
          signed_in = admin_account_stored?
          # The accounts can be in another database.
          done = Records.all_or_none(current_account.class) do
            Records.all_or_none(model) do
              next unless records.all? { |record| Records.destroy(record) && deleted << record }

              # What goes with a record can take the account along. ceiling: Mongoid can't undo that.
              @_admin_destroy_error = pat(:own_account) if signed_in && Records.all_or_none?(model) && !admin_account_stored?
              @_admin_destroy_error.nil?
            end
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

        def admin_account_stored?
          model = current_account.class
          !admin_info(model).orm.nil? && !admin_find(model, admin_record_key(current_account).to_s).nil?
        end

        # One count for each association. What the account may not open is there without its name and number.
        def admin_links(records)
          counts = Hash.new { |all, name| all[name] = [] }
          # A class that inherits from the page's model can have associations of its own.
          records.group_by(&:class).each do |model, some|
            admin_info(model).dependents.each do |dependents|
              count = dependents.count(some)
              name = admin_names_open?(dependents.model) ? admin_column_name(admin_model_key(model), dependents.name) : pat(:other_records)
              counts[name] << count if count.first.positive?
            rescue StandardError # a table that is missing
              next
            end
          end
          hidden = counts.delete(pat(:other_records)) && pat(:other_records)
          [*counts.map { |name, found| "#{name}: #{admin_count(Records.total(found))}" }, *hidden]
        end

        # Why the model didn't delete +record+, or nothing when it doesn't say.
        def admin_destroy_reason(record)
          errors = record.errors
          # The words of an association that restricts are Active Record's or Mongoid's, and often only in English.
          kinds = errors.respond_to?(:details) ? errors.details.values.flatten.map { |detail| detail[:error] } : []
          return pat(:record_in_use) if kinds.any? { |kind| kind.is_a?(Symbol) && kind.to_s.start_with?('restrict_dependent_destroy', 'destroy_restrict') }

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
