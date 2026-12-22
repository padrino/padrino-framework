module UntrackedReopen
  class Gateway < UntrackedReopenBase
    include Gateway::Signing
  end
end
