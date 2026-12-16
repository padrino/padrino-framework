module RetryingSupport
  CardBase = Struct.new(:card)
  class CardPresenter < CardBase
    include RetryingSupportText
  end
end
