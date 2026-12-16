module RetryingPresenters
  Base = Struct.new(:record)
  class Post < Base
    include RetryingFormatting
  end
end
