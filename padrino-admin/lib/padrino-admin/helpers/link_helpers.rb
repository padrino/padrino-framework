module Padrino
  module Admin
    module Helpers
      ##
      # Helpers of a new admin that connect pages: a linked record by its name, and the lists of the records that point
      # at one. They link only to pages that exist and that the account may open.
      #
      module LinkHelpers
        # With more records than this, a table is too large for a menu.
        # @api private
        MENU_LIMIT = 200
        # How many records of each kind the page of a record shows that point at it.
        # @api private
        RELATED_RECORDS = 5
        # How long, in seconds, a table that is too large for a menu goes without being looked at again.
        # @api private
        LARGE_TABLE_RECHECK = 600

        class << self
          # When each model was last seen with too many records for a menu. Replaced whole, never changed.
          # @api private
          attr_accessor :large_tables
        end
        self.large_tables = {}.freeze

        ##
        # Lists what points at +record+: each has_many of its model whose model has a page in this admin
        # that the account may open.
        #
        # @param [Object] record
        # @return [Array<Hash>]
        #   with the +:name+ of the association, the +:count+ of its records as text, the +:path+ of their list and the
        #   +:newest+ of them, each with its +:name+, its +:path+, its enum as +:detail+ in HTML and its +:time+, or nil for
        #   what it doesn't have.
        #
        def admin_link_children(record)
          admin_info(record.class).children.filter_map do |children|
            key = admin_record_key(record)
            path = settings.admin_pages_for(children.model).lazy.select { |page| page[:model] == children.model.name }
                           .filter_map { |page| admin_page_path(page, :index, filter: { children.column => key.to_s }) }.first
            next unless path

            records = Records.of(children.model).where(children.column => key)
            newest = records.order_by(nil, :desc).first(RELATED_RECORDS + 1)
            { name: children.name, count: admin_count(newest.size > RELATED_RECORDS ? records.count : [newest.size, false]), path: path,
              newest: newest.first(RELATED_RECORDS).map { |child| admin_link_child(children.model, child) } }
          end
        end

        ##
        # Returns a link of the menu, marked when it is the page that is open.
        #
        # @param [String] name
        # @param [String] path
        # @param [Boolean] current
        # @return [Padrino::SafeBuffer]
        #
        def admin_menu_link(name, path, current)
          link_to(name, path, class: "nav-link#{' active' if current}", 'aria-current' => ('page' if current))
        end

        # Whether the account may open +path+, one that +url+ gives.
        def admin_link_allowed?(path)
          # Access rules hold paths inside the app, without the path it is mounted at.
          access_control.allowed?(current_account, "/#{path[/\A[^?]*/].delete_prefix(settings.rebase_url('/'))}")
        end

        ##
        # Returns what a page that says something went wrong needs to know about the address that was opened, or nil when
        # it belongs to no model of this admin.
        #
        # @return [Hash, nil]
        #   with the +:name+ of the page, the +:word+ for one of its records and the word for +:several+, and the +:path+
        #   of its list, which is nil when the account may not open it.
        #
        def admin_requested_page
          page = settings.admin_pages[request.controller] || settings.admin_pages[request.path_info.split('/')[1]]
          return unless page

          { name: admin_page_name(page[:controller]), word: admin_model_word(page[:model]), several: admin_model_word(page[:model], 2),
            path: admin_page_path(page, :index) }
        end

        ##
        # Whether the request is a form whose token is old or missing, while the app has +report_csrf_failure+ on. Never
        # for a route with <tt>csrf_protection: false</tt>.
        #
        def admin_form_expired?
          return false unless request.env['protection.csrf.failed']

          option = request.route_obj&.condition_options&.assoc(:csrf_protection)
          option.nil? || option.last ? true : false
        end

        private

        def admin_link_child(model, record)
          state = admin_linked_page(model)[:detail]
          state = nil unless state && admin_info(model).kind(state) == :enum && admin_info(model).value(record, state)
          { name: admin_linked_label(record), path: admin_link_path(model, :show, id: admin_record_key(record)),
            detail: (admin_value(record, state) if state), time: (record.created_at if record.respond_to?(:created_at)) }
        end

        # The name of the record of +target+ with +key+, as a link to its page. It is plain text without a page the
        # account may open, and "#" with the key without a record. On a list, one query for each column loads the
        # records that all its rows link to.
        def admin_link_to_record(record, column, target)
          info = admin_info(record.class)
          key = info.value(record, column)
          unless admin_link_known(target).key?(key.to_s)
            rows = admin_listed&.records&.include?(record) ? admin_listed.records : [record]
            admin_link_records(target, rows.map { |row| info.value(row, column) })
          end
          path = admin_link_path(target, :show, id: key) if admin_link_known(target)[key.to_s]
          name = admin_link_name(target, key)
          path ? link_to(name, path, dir: 'auto') : content_tag(:span, name, dir: 'auto')
        end

        def admin_link_name(target, key)
          record = admin_link_records(target, [key])[key.to_s]
          record ? admin_linked_label(record) : "##{admin_short_text(key)}"
        end

        # The path of a page of +model+, or nil without one that the account may open.
        def admin_link_path(model, action, params = {})
          page = admin_linked_page(model)
          admin_page_path(page, action, params) if page
        end

        # The path of an +action+ of +page+, one of {Pages#admin_pages}, or nil when there is none that the account may open,
        # or none without more than +params+, as below another record.
        def admin_page_path(page, action, params = {})
          path = url(page[:controller], action, params)
          path if admin_link_allowed?(path)
        rescue Padrino::Routing::UnrecognizedException, Mustermann::ExpandError
          nil
        end

        # The records of +target+ by key, as text; one missing key or more takes one query.
        def admin_link_records(target, keys)
          known = admin_link_known(target)
          missing = keys.compact.uniq.reject { |key| known.key?(key.to_s) }
          return known if missing.empty? || @_admin_link_options&.fetch(target, nil) # a menu has them all

          missing.each { |key| known[key.to_s] = nil }
          admin_link_remember(target, Records.of(target).where(admin_info(target).key => missing).to_a)
        # A key that the database can't compare, or a table that is missing.
        rescue StandardError
          known
        end

        # The +[label, key]+ pairs of a menu of every record of +target+, or nil when they are too many for one or the
        # account may not see their names.
        def admin_link_options(target)
          return unless admin_names_open?(target)

          (@_admin_link_options ||= {}).fetch(target) do
            now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            seen = LinkHelpers.large_tables[target.name]
            records = Records.of(target).then_by_key.first(MENU_LIMIT + 1) unless seen && now - seen < LARGE_TABLE_RECHECK
            if records && records.size > MENU_LIMIT
              LinkHelpers.large_tables = LinkHelpers.large_tables.merge(target.name => now).freeze
              records = nil
            end

            admin_link_remember(target, records) if records
            @_admin_link_options[target] = records&.map { |record| [admin_linked_label(record), admin_record_key(record).to_s] }
          end
        end

        def admin_link_known(target)
          (@_admin_link_known ||= {})[target] ||= {}
        end

        def admin_link_remember(target, records)
          records.each_with_object(admin_link_known(target)) { |record, known| known[admin_record_key(record).to_s] = record }
        end
      end
    end
  end
end
