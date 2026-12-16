UNTRACKED_REQUIRED_RUNS << :presenter
module UntrackedRequired
  Base = Struct.new(:x)
  class Presenter < Base
  end
end
