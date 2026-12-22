class UntrackedColors::Form < Struct.new(:name)
  alias label name
  include UntrackedColorsConcern
end
