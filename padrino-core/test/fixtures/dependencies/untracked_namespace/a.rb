class UntrackedForms::Form < Struct.new(:name)
  include UntrackedFormsConcern
end
