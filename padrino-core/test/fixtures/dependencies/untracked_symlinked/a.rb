module UntrackedSymlinked
  Base = Struct.new(:x)
  class Point < Base
    include UntrackedSymlinkedFormat
  end
end
