module Padrino
  module Reloader
    ##
    # Finds the class of a file that a reload loads last, for code that names it before that (see
    # Reloader#require_borrowed). Every module has this method only while a reload runs, and only the code that this one
    # runs uses it: a request beside it, in a fiber of the same thread even, would wait for the file that it loads.
    #
    # @private
    module ConstMissing
      RELOADING = :padrino_reloader_finds_constants # a variable of the fiber
      private_constant :RELOADING

      def self.while_reloading
        Thread.current[RELOADING] = true
        ::Module.prepend(self)
        define_method(:const_missing) do |name|
          Reloader.require_borrowed(self, name) { |constant| return constant } if Thread.current[RELOADING]
          begin
            super(name)
          rescue NameError => e
            own = e.backtrace.index { |line| line.start_with?(__FILE__) } # JRuby has one of its own ahead of it
            e.set_backtrace(e.backtrace.drop(own + 1)) if own # it starts with the line that names the constant
            raise
          end
        end
        yield
      ensure
        remove_method(:const_missing)
        Thread.current[RELOADING] = nil
      end
    end
  end
end
