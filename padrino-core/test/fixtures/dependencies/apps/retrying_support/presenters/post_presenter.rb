module RetryingSupport
  PostBase = Struct.new(:post)
  class PostPresenter < PostBase
    include RetryingSupportText
  end
end
