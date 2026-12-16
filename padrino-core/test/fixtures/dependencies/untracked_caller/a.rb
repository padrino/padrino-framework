module UntrackedCallerForms
  Base = Struct.new(:record)
  class Form < Base
    include UntrackedCallerFormat
  end
end
