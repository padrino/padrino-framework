module Padrino
  module Reloader
    ##
    # Looks for a constant that Ruby doesn't find in the files that requests had required ahead of a reload (see
    # Reloader#require_again). A reload that has any adds this to every module.
    #
    # @private
    module ConstMissing
      def const_missing(name)
        Reloader.require_again(self, name) { |constant| return constant }
        begin
          super
        rescue NameError => e
          own = e.backtrace.index { |line| line.start_with?(__FILE__) } # JRuby has one of its own ahead of it
          e.set_backtrace(e.backtrace.drop(own + 1)) if own # it starts with the line that names the constant
          raise
        end
      end
    end
  end
end
