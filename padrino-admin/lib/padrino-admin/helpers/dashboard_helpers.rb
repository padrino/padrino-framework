module Padrino
  module Admin
    module Helpers
      ##
      # Helpers for the first page of a new admin.
      #
      module DashboardHelpers
        # With more pages than this, the first page shows fewer records of each, or none without a time to order them by.
        # @api private
        DASHBOARD_PAGES = 12
        # How many records the list of those added last has.
        # @api private
        DASHBOARD_RECORDS = 12

        ##
        # Lists the pages the account may open, those of the menu and then those of other models, and the records that were
        # added to them last. The page of a model takes at most two queries, for its last records by primary key and for a
        # count that stops at {Records::COUNT_CAP}.
        #
        # @return [Hash]
        #   with +:pages+, each with a +:name+ and a +:path+. That of a model also has the +:new_path+ of its form and the
        #   +:word+ for one of its records, and its +:count+ as text, which is a dash in HTML when the database couldn't tell.
        #   When the enum that says where a record stands has few values (see {Pages#admin_page}), it has the +:states+ its
        #   records are in, each with its +:name+, its +:count+ as text and the +:path+ of the list of those. Past
        #   {Records::COUNT_CAP} records it has every state that they can be in, with nil for the count.
        #   +:many+ says whether they are more than {DASHBOARD_PAGES}. +:recent+ has the records added last, of all pages:
        #   each with the name of its +:model+, its own +:name+, a +:path+, its enum as +:detail+ in HTML, and its +:time+.
        #   It is nil when no model has a +created_at+ and keys in that order. Then, unless there are too many of them,
        #   each page has its own +:newest+ records, whose +:detail+ can also be an amount or a date (see
        #   {Pages#admin_page}).
        #
        def admin_dashboard
          # A line of the menu can go anywhere, so what it says of a page takes that the account may open its list.
          lists = settings.admin_pages.values.to_h { |page| [page[:controller].to_s, [admin_page_path(page, :index), page]] }.select { |_, (path, _)| path }
          pages = project_modules.map { |mod| [mod.human_name, url(mod.app_path), lists.delete(mod.name.to_s)&.last] }
          lists.each { |controller, (path, page)| pages << [Padrino::Inflections.humanize(controller), path, page] }

          dated = pages.map(&:last).select { |page| page && admin_dashboard_dated?(page[:model]) }
          many = pages.size > DASHBOARD_PAGES
          pages.map! do |name, path, declaration|
            limit = if dated.include?(declaration) then many ? 2 : 5
                    elsif dated.empty? && !many then 3
                    end
            page = { name: name, path: path }
            declaration ? page.merge(admin_dashboard_model(declaration, limit, dated.any?)) : page
          end
          { pages: pages, many: many, recent: (admin_dashboard_recent(pages) if dated.any?) }
        end

        ##
        # Returns how many records a page of the dashboard has, and the link to its form for a new one.
        #
        # @param [Hash] page
        #   One of the +:pages+ of {#admin_dashboard}.
        # @return [Padrino::SafeBuffer]
        #
        def admin_dashboard_count(page)
          count = content_tag(:span, page[:count], class: 'text-body-secondary')
          return count unless page[:new_path]

          count + link_to(pat(:new), page[:new_path], class: 'ms-auto text-decoration-none', 'aria-label' => pat(:new_title, model: page[:word]))
        end

        ##
        # Returns the links to the records of a page in each state, with their counts, or nil without any.
        #
        # @param [Hash] page
        #   One of the +:pages+ of {#admin_dashboard}.
        # @return [Padrino::SafeBuffer, nil]
        #
        def admin_dashboard_states(page)
          links = (page[:states] || []).map do |state|
            link_to(state[:count] ? content_tag(:b, state[:count]) + " #{state[:name]}" : state[:name], state[:path])
          end
          content_tag(:span, links.join.html_safe, class: 'admin-standing w-100') if links.any?
        end

        ##
        # Whether the admin has no pages yet besides that of the accounts.
        #
        # @return [Boolean]
        #
        def admin_new_project?
          (settings.admin_pages.values.map { |page| page[:model] } - [settings.admin_model.to_s]).empty? && project_modules.size < 2
        end

        private

        def admin_dashboard_dated?(name)
          admin_info(Padrino::Inflections.constantize(name)).dated?
        rescue StandardError # {#admin_dashboard_model} says what is wrong
          false
        end

        def admin_dashboard_model(page, limit, dated)
          model = Padrino::Inflections.constantize(page[:model])
          all = Records.of(model)
          records = all.order_by(nil, :desc).first(limit) if limit
          state = page[:detail]
          names = all.info.state_names(state)
          found = all.count_by(state) if names.any? && records != []
          count = if found then Records.cap(found[:all])
                  else limit && records.size < limit ? [records.size, false] : all.count
                  end
          { new_path: admin_page_path(page, :new), word: admin_model_word(model), count: admin_count(count), states: admin_dashboard_standing(page, model, names, found),
            newest: records&.map { |record| dated ? [page, record, record.created_at] : admin_dashboard_record(page, record) } }
        # A model or a table that is missing, or a database that doesn't answer, is no reason to lose the other pages.
        rescue StandardError => e
          admin_dashboard_warn(page[:model], e)
          { new_path: nil, count: admin_no_value(pat(:not_counted)) }
        end

        def admin_dashboard_standing(page, model, names, found)
          return unless found

          state = page[:detail]
          choices = admin_choices(:enum, names)
          choices << [pat(:not_set), nil] if admin_info(model).nullable?(state)
          choices.reject { |_, value| found[value]&.zero? }.map do |name, value|
            { name: name, count: (number_with_delimiter(found[value]) if found[value]), path: admin_page_path(page, :index, filter: { state => value || List::NOT_SET }) }
          end
        end

        def admin_dashboard_record(page, record, enum_only: false)
          title, detail = page.values_at(:title, :detail)
          detail = nil if detail && enum_only && admin_info(record.class).kind(detail) != :enum
          { name: admin_record_label(record, title), path: admin_page_path(page, :show, id: admin_record_key(record)),
            detail: (admin_value(record, detail) unless detail.nil? || record.public_send(detail).nil?) }
        end

        def admin_dashboard_warn(name, error)
          Padrino.logger&.warn("The first page of the admin can't show #{name}: #{admin_short_text(error.message, limit: 300)}")
          nil
        end

        def admin_dashboard_recent(pages)
          rows = pages.flat_map { |page| (page.delete(:newest) || []).map { |row| [page, *row] } }.select { |row| row.last.respond_to?(:strftime) }
          rows.uniq! { |_, _, record, _| [record.class, admin_record_key(record)] } # of two pages for one model
          rows = rows.sort_by.with_index { |(*, time), index| [-time.to_time.to_f, index] }.lazy.filter_map do |page, declaration, record, time|
            found = admin_dashboard_record(declaration, record, enum_only: true)
            found.merge(model: Padrino::Inflections.humanize(page[:word]), path: found[:path] || page[:path], time: time)
          rescue StandardError => e
            admin_dashboard_warn(declaration[:model], e)
          end
          rows.first(DASHBOARD_RECORDS)
        end
      end
    end
  end
end
