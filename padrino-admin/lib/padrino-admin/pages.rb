module Padrino
  module Admin
    ##
    # Lets a page of the admin say which model it shows, so that other pages can link to its records.
    #
    module Pages
      ##
      # Declares, inside a controller, that it holds the pages of +model+.
      #
      # @param [String] model
      #   The name of the model.
      # @param [Symbol, nil] title
      #   The column that names a record, or nil when the model has none.
      # @param [Symbol, nil] detail
      #   The column that the first page shows beside the names of the newest records. An enum with few values also has
      #   its counts there and above the list.
      # @param [Array<Symbol, String>] change
      #   The enum and yes/no columns that a list can set for the selected records.
      #
      # @example
      #   Admin.controllers :orders do
      #     admin_page 'Order', title: :number, detail: :status, change: %i[status gift]
      #   end
      #
      def admin_page(model, title: nil, detail: nil, change: [])
        admin_pages[model] = { controller: @_controller.first, title: title, detail: detail, change: change }
      end

      # The pages declared, by the name of their model.
      # @api private
      def admin_pages
        @admin_pages ||= {}
      end

      # The page of +model+, else that of the model it inherits from, or nil.
      # @api private
      def admin_page_for(model)
        model = model.superclass until model.nil? || admin_pages.key?(model.name)
        admin_pages[model.name] if model
      end
    end
  end
end
