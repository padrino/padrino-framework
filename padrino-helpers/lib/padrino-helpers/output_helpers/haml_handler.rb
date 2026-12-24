module Padrino
  module Helpers
    module OutputHelpers
      ##
      # Handler for Haml 6+ and Hamlit templates.
      #
      class HamlitHandler < AbstractHandler
        ##
        # Returns true if the block is for Hamlit.
        #
        def engine_matches?(block)
          block.binding.local_variable_defined?(:__in_hamlit_template)
        end
      end
      OutputHelpers.register(:haml, HamlitHandler)
    end
  end
end
