module UntrackedGravatar
  # Methods of the same names as Object's, with other arguments
  def self.hash(email); email.length; end
  def self.eql?(left, right); left == right; end
  def self.equal?(left, right); left == right; end
end
