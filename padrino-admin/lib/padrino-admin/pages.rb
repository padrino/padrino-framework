module Padrino
  module Admin
    ##
    # What the pages of a new admin need: their helpers, and {#admin_page}, with which a page says which model it shows, so
    # that other pages can link to its records. Several pages can have the same model, each for other accounts or with
    # other fields.
    #
    # In an app with +report_csrf_failure+, a form whose token is old or missing gets a 403 on every route, also on one
    # added ahead of that setting, except one with <tt>csrf_protection: false</tt>.
    #
    # @example
    #   register Padrino::Admin::Pages
    #
    module Pages
      # Registers {AccessControl} too, as some of these helpers replace those of it.
      # @api private
      def self.registered(app)
        app.register Padrino::Admin::AccessControl
        app.helpers(*%i[Text Account Record Value Link List Filter Field Save Delete Change Dashboard Theme].map { |name| Helpers.const_get("#{name}Helpers") })
        # SKIPPED has it run again for each route the request is tried on, as the access rules do.
        app.before do
          halt 403 if admin_form_expired?
          Padrino::Filter::SKIPPED
        end
      end

      ##
      # Declares, inside a controller, that it holds the pages of +model+. What is declared holds for this controller, and
      # for the records of a model that inherits from +model+ when it is this controller that shows or saves them.
      #
      # @param [String] model
      #   The name of the model.
      # @param [Symbol, nil] title
      #   The column that names a record. Without one, this page and the links to it have the key instead.
      # @param [Symbol, nil] detail
      #   The column that the first page shows beside the names of the newest records. An enum with few values also has
      #   its counts there and above the list.
      # @param [Array<Symbol, String>] change
      #   The enum and yes/no columns that a list can set for the selected records.
      # @param [Array<Symbol, Hash>] fields
      #   The attributes that a form of this controller can set (see {Helpers::SaveHelpers#admin_save}): no others, also
      #   when another page of the model has more, and none without +fields+. An attribute that takes a list, a hash or a
      #   file goes last, as a key: <tt>fields: [:name, :sku, { tags: [], photo: {} }]</tt>.
      #
      # @example
      #   Admin.controllers :orders do
      #     admin_page 'Order', title: :number, detail: :status, change: %i[status gift], fields: %i[number status gift]
      #   end
      #
      def admin_page(model, title: nil, detail: nil, change: [], fields: [])
        (@admin_pages ||= {})[@_controller.join('/')] = { controller: @_controller.join('_').to_sym, model: model, title: title, detail: detail, change: change, fields: fields }
      end

      # The pages declared, by the name that the request has for their controller, those of the app it inherits from too.
      # @api private
      def admin_pages
        @admin_pages ||= {}
        superclass.is_a?(Pages) ? superclass.admin_pages.merge(@admin_pages) : @admin_pages
      end

      # The pages of +model+, then those of the models it inherits from, the nearest first.
      # @api private
      def admin_pages_for(model)
        pages = admin_pages.values.group_by { |page| page[:model] }
        model.ancestors.grep(Class).flat_map { |ancestor| pages.fetch(ancestor.name, []) }
      end
    end
  end
end
