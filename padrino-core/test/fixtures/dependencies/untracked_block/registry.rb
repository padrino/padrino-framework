module UntrackedBlockPresenters
  class Base
  end
end
UNTRACKED_BLOCK_PRESENTER = ->(name) { UntrackedBlockPresenters.const_get(name) }
