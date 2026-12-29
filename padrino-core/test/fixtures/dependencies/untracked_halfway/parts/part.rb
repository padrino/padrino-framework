class UntrackedPart
  def self.kinds
    @kinds ||= []
  end

  kinds << :small
  include UntrackedPartFormat
end
