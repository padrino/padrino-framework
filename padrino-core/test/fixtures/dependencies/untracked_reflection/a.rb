class UntrackedPayments::Payment
  # A method of the same name as Object's, with other arguments
  def self.methods(kind); [kind]; end
  include UntrackedPaymentsConcern
end
