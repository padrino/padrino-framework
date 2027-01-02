# The models of the project that the specs in the folder above run in.
class Country < Sequel::Model
  unrestrict_primary_key
  one_to_many :buyers, key: :country_code
end

class Buyer < Sequel::Model
  plugin :association_dependencies
  many_to_one :country, key: :country_code
  many_to_one :manager, class: :Buyer
  one_to_many :reports, class: :Buyer, key: :manager_id
  one_to_many :accounts, key: :firm_id
  one_to_many :large_sales, class: :Sale, conditions: { spare: 'large' }
  one_to_many :sales
  one_to_many :letters
  one_to_one :latest_letter, class: :Letter, key: :buyer_id, order: Sequel.desc(:id)
  one_to_one :first_due, class: :Due, key: :buyer_id, order: :id
  one_to_many :visits
  one_to_many :claims
  one_to_many :dues
  one_to_many :marks
  one_to_many :pins
  one_to_many :gone, class: :NoSuchModel
  add_association_dependencies letters: :destroy, visits: :nullify, claims: :delete

  def names=(names)
    self.name, self.surname = names
  end
end

class Right < Sequel::Model; end

class Team < Sequel::Model
  one_to_many :sales
end

class Sale < Sequel::Model
  plugin :forbid_lazy_load
  plugin :enum
  enum :status, pending: 0, paid: 1
  enum :stage, packed: 'packed', in_transit: 'in_transit'
  many_to_one :buyer
  many_to_one :team
end

class Letter < Sequel::Model
  plugin :single_table_inheritance, :type
  one_to_many :visits, key: :buyer_id

  def before_destroy
    errors.add(:base, 'It is on its way').then { cancel_action } if title == 'Sent'
    super
  end
end

class Reminder < Letter
  one_to_many :claims, key: :buyer_id
end

class Visit < Sequel::Model; end
class Claim < Sequel::Model; end
class Due < Sequel::Model; end
class Mark < Sequel::Model; end
class Pin < Sequel::Model; end
class Comment < Sequel::Model; end

class Parcel < Sequel::Model
  one_to_many :siblings, class: :Parcel, key: :parent_id, primary_key: :parent_id
  one_to_many :parts, class: :Parcel, key: :parent_id

  def before_validation
    self.code = code.strip if code
    super
  end

  def validate
    super
    raise ArgumentError, 'units' if title == 'Raises' && units.nil?
    errors.add(:base, 'It is too heavy') if weight && weight > 1000
    errors.add(:price, 'is below zero') if price&.negative?
  end

  def after_save
    super
    db.run("INSERT INTO pages (title, slug) VALUES (#{code})") if title == 'Logged'
  end

  def before_destroy
    errors.add(:base, 'It is on its way').then { cancel_action } if title == 'Sent'
    super
  end

  # As from a concern.
  include(Object.const_set(:Boxed, Module.new { def boxes=(value) super(value == 'a dozen' ? 12 : value); end }))
end

# Its name is a parameter of a list too.
class Page < Sequel::Model
  plugin :enum
  plugin :validation_class_methods
  enum :state, draft: 0, published: 1
  many_to_one :author, class: :Buyer
  many_to_one :team
  many_to_one :template
  many_to_one :country, key: :country_code
  many_to_one :by_name, class: :Buyer, key: :author_name, primary_key: :name
  many_to_one :ghost, class: :NoSuchModel
  validates_presence_of :title, message: "can't be blank", if: -> { title != 'NULL' }
  validates_presence_of :slug, message: "can't be blank"

  def before_validation
    self.team_id ||= Team.first&.id
    super
  end

  def before_save
    self.title = nil if title == 'NULL'
    super
  end
end

# Views and controllers have something of their own under each of these names.
class Template < Sequel::Model; end
class Title < Sequel::Model; end

Shop::NAMES.each { |name| Object.const_set(name.camelize, Class.new(Sequel::Model(name.pluralize.to_sym))) }

class Text < Sequel::Model
  plugin :enum
  enum :answer, positive: true, negative: false
  enum :mood, warm: 'warm', cold: 'cold'
  many_to_one :author, class: :NoSuchAuthor, key: :author_code
end

class Metric < Sequel::Model; end
class Diary < Sequel::Model; end
class Draft < Sequel::Model; end

module Blog
  class Note < Sequel::Model(:notes); end
end

class Item < Sequel::Model
  def before_create
    self.code ||= title.downcase
    super
  end
end

class Product < Sequel::Model; end

class Year < Sequel::Model
  unrestrict_primary_key
end

class Detail < Sequel::Model
  unrestrict_primary_key
  many_to_one :product
end

# An account goes with its firm, and a firm with its holding.
class Holding < Sequel::Model
  plugin :association_dependencies
  one_to_many :firms
  one_to_many :done_memos, class: :Memo, conditions: { title: 'done' }
  one_to_one :lease
  one_to_one :badge
  add_association_dependencies firms: :destroy, done_memos: :destroy, lease: :destroy, badge: :nullify
end

class Memo < Sequel::Model; end
class Lease < Sequel::Model; end
class Badge < Sequel::Model; end

class Firm < Sequel::Model
  plugin :association_dependencies
  one_to_many :accounts
  add_association_dependencies accounts: :destroy
end

class Log < Sequel::Model; end
class Event < Sequel::Model; end

class Booking < Sequel::Model
  plugin :enum
  enum :phase, asked: 0, agreed: 1
  many_to_one :team
  many_to_one :country, key: :country_code

  def before_save
    self.filled ||= 7
    super
  end
end

class Job < Sequel::Model
  plugin :enum
  plugin :dirty
  plugin :optimistic_locking
  many_to_one :buyer
  enum :state, { queued: 0, running: 1, done: 2 }, prefix: true
  enum :size, %w[xs s m l xl xxl huge].to_h { |name| [name.to_sym, name] }, suffix: true
  undef_method :signed=

  def validate
    super
    errors.add(:title, "can't be blank") if title.to_s.empty?
    errors.add(:state, "can't change once it is done") if !new? && initial_value(:state) == :done && column_changed?(:state)
  end

  def before_update
    raise 'secret details' if title == 'Raises'

    cancel_action if title == 'Stops'
    this.update(lock_version: Sequel[:lock_version] + 1) if title == 'Saved elsewhere'
    Job.where(title: 'Goes').delete if title == 'Deletes'
    super
  end
end
