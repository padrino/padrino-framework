module UntrackedDotted
  Base = Struct.new(:x)
  class Point < Base
    include UntrackedDottedFormat
  end
end
