module SinatraRetryingForms
  Base = Struct.new(:record)
  class Form < Base
    include SinatraRetryingFormat
  end
end
