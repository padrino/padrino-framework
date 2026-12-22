class UntrackedNamespaceUser
  class Form < Struct.new(:name)
    include UntrackedNamespaceConcern
  end
end
