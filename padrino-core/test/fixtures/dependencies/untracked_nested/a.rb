module UntrackedNested
  class Form < Struct.new(:name)
    include UntrackedNestedConcern
  end
end
