class Account < Sequel::Model

  plugin :validation_helpers

  attr_accessor :password, :password_confirmation

  def validate
    validates_presence     :email
    validates_presence     :role
    validates_presence     :password if password_required
    validates_presence     :password_confirmation if password_required
    validates_min_length   8, :password unless password.blank?
    # bcrypt uses only the first 72 bytes of a password.
    errors.add(:password, 'is too long (maximum is 72 bytes)') if !password.blank? && password.bytesize > 72
    errors.add(:password_confirmation, 'must confirm password') if !password.blank? && password != password_confirmation
    validates_length_range 3..100, :email unless email.blank?
    validates_unique       :email, where: ->(ds, obj, _) { ds.where(Sequel.function(:lower, :email) => Sequel.function(:lower, obj.email)) } unless email.blank?
    validates_format       /\A([^@\s]+)@((?:[-a-z0-9]+\.)+[a-z]{2,})\z/i, :email unless email.blank?
    validates_format       /\A[A-Za-z][\w-]*\z/, :role unless role.blank?
  end

  # Callbacks
  def before_save
    encrypt_password
  end

  ##
  # This method is for authentication purpose.
  #
  def self.authenticate(email, password)
    account = filter(Sequel.function(:lower, :email) => Sequel.function(:lower, email)).first
    return account if account&.has_password?(password)

    # Compare a password hash even when no account matches. The fixed hash uses bcrypt's default
    # cost (12 since bcrypt 3.1.13), so this does a wrong password's work for accounts hashed at
    # that cost; accounts hashed at another cost (older projects used 10) differ until re-hashed.
    @dummy_password_hash ||= ::BCrypt::Password.new('$2a$12$6IIk8le5WZL5p/.VC/4pq.9UTkgGbhp/8s/fHYUiNBQsq6/ChnHV.')
    @dummy_password_hash.is_password?(password) unless account
    nil
  end

  ##
  # Replace ActiveRecord method.
  #
  def self.find_by_id(id)
    self[id] rescue nil
  end

  def has_password?(password)
    ::BCrypt::Password.new(self.crypted_password) == password
  end

  private

  def encrypt_password
    self.crypted_password = ::BCrypt::Password.create(password) if password.present?
  end

  def password_required
    self.crypted_password.blank? || password.present?
  end
end
