# The models of the project that the specs in the folder above run in.
class Country < ActiveRecord::Base
  has_many :buyers, foreign_key: :country_code
end

class Buyer < ActiveRecord::Base
  belongs_to :country, foreign_key: :country_code, optional: true
  belongs_to :manager, class_name: 'Buyer', optional: true
  has_many :reports, class_name: 'Buyer', foreign_key: :manager_id
  has_many :accounts, foreign_key: :firm_id
  has_many :large_sales, -> { where('total > 100') }, class_name: 'Sale'
  has_many :sales
  has_many :teams, through: :sales
  has_many :letters, dependent: :destroy
  has_one :latest_letter, -> { order(id: :desc) }, class_name: 'Letter'
  has_one :first_due, -> { order(:id) }, class_name: 'Due'
  has_many :visits, dependent: :nullify
  has_many :claims, dependent: :restrict_with_error
  has_many :remarks, as: :about
  has_many :dues
  has_many :marks
  has_many :pins
  has_many :gone, class_name: 'NoSuchModel'

  def names=(names)
    self.name, self.surname = names
  end
end

class Right < ActiveRecord::Base; end

class Team < ActiveRecord::Base
  has_many :sales
end

class Sale < ActiveRecord::Base
  enum :status, { pending: 0, paid: 1 }
  enum :stage, { packed: 'packed', in_transit: 'in_transit' }
  self.strict_loading_by_default = true
  belongs_to :buyer, optional: true
  belongs_to :team, optional: true
end

class Letter < ActiveRecord::Base
  has_many :visits, foreign_key: :buyer_id
  before_destroy { throw(:abort, errors.add(:base, 'It is on its way')) if title == 'Sent' }
end

class Reminder < Letter
  has_many :claims, foreign_key: :buyer_id
end

class Visit < ActiveRecord::Base; end
class Claim < ActiveRecord::Base; end
class Due < ActiveRecord::Base; end
class Mark < ActiveRecord::Base; end
class Pin < ActiveRecord::Base; end
class Comment < ActiveRecord::Base; end

class Remark < ActiveRecord::Base
  belongs_to :about, polymorphic: true
end

class Parcel < ActiveRecord::Base
  has_many :siblings, class_name: 'Parcel', foreign_key: :parent_id, primary_key: :parent_id
  has_many :parts, class_name: 'Parcel', foreign_key: :parent_id, dependent: false
  before_validation { self.code = code.strip if code }
  validate do
    raise ArgumentError, 'units' if title == 'Raises' && units.nil?
    errors.add(:base, 'It is too heavy') if weight && weight > 1000
    errors.add(:price, 'is below zero') if price&.negative?
  end
  before_destroy { throw(:abort, errors.add(:base, 'It is on its way')) if title == 'Sent' }
  after_save { self.class.connection.execute("INSERT INTO pages (title, slug) VALUES (#{code})") if title == 'Logged' }

  # As from a concern.
  include(Object.const_set(:Boxed, Module.new { def boxes=(value) super(value == 'a dozen' ? 12 : value); end }))
end

# Its name is a parameter of a list too.
class Page < ActiveRecord::Base
  enum :state, { draft: 0, published: 1 }
  belongs_to :author, class_name: 'Buyer', optional: true
  belongs_to :team, optional: false
  belongs_to :template, optional: true
  belongs_to :country, foreign_key: :country_code, optional: true
  belongs_to :by_name, class_name: 'Buyer', foreign_key: :author_name, primary_key: :name, optional: true
  belongs_to :ghost, class_name: 'NoSuchModel', optional: true
  belongs_to :about, polymorphic: true, optional: true
  before_validation { self.team_id ||= Team.first&.id }
  validates :title, presence: true, if: -> { title != 'NULL' }
  validates :slug, presence: true
  before_save { self.title = nil if title == 'NULL' }
end

# Views and controllers have something of their own under each of these names.
class Template < ActiveRecord::Base; end
class Title < ActiveRecord::Base; end

Shop::NAMES.each { |name| Object.const_set(name.camelize, Class.new(ActiveRecord::Base)) }

class Text < ActiveRecord::Base
  enum :answer, { positive: true, negative: false }
  enum :mood, { warm: 'warm', cold: 'cold' }
  belongs_to :author, class_name: 'NoSuchAuthor', foreign_key: :author_code, optional: true
end

class Metric < ActiveRecord::Base; end
class Diary < ActiveRecord::Base; end
class Draft < ActiveRecord::Base; end

module Blog
  class Note < ActiveRecord::Base
    self.table_name = 'notes'
  end
end

class Item < ActiveRecord::Base
  before_create { self.code ||= title.downcase }
end

class Product < ActiveRecord::Base; end
class Year < ActiveRecord::Base; end

class Detail < ActiveRecord::Base
  belongs_to :product, optional: true
end

# An account goes with its firm, and a firm with its holding.
class Holding < ActiveRecord::Base
  has_many :firms, dependent: :destroy
  has_many :done_memos, -> { where(title: 'done') }, class_name: 'Memo', dependent: :destroy
  has_one :lease, dependent: :destroy
  has_one :badge, dependent: :nullify
end

class Memo < ActiveRecord::Base; end
class Lease < ActiveRecord::Base; end
class Badge < ActiveRecord::Base; end

class Firm < ActiveRecord::Base
  has_many :accounts, dependent: :destroy
end

class Log < ActiveRecord::Base; end
class Event < ActiveRecord::Base; end

class Booking < ActiveRecord::Base
  belongs_to :team, optional: true
  belongs_to :country, foreign_key: :country_code, optional: true
  enum :phase, { asked: 0, agreed: 1 }
  before_save { self.filled ||= 7 }
end

class Job < ActiveRecord::Base
  belongs_to :buyer, optional: true
  enum :state, { queued: 0, running: 1, done: 2 }, prefix: true
  enum :size, %w[xs s m l xl xxl huge].to_h { |name| [name, name] }, suffix: true
  attr_readonly :signed
  validates :title, presence: true
  validate { errors.add(:state, "can't change once it is done") if state_was == 'done' && state_changed? }

  before_update do
    raise 'secret details' if title == 'Raises'
    throw :abort if title == 'Stops'
    Job.where(id: id).update_all('lock_version = lock_version + 1') if title == 'Saved elsewhere'
    Job.where(title: 'Goes').delete_all if title == 'Deletes'
  end
end
