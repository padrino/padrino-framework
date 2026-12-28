# The config/database.rb of the project that the specs in the folder above run in.
require 'active_record'

ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
ActiveRecord::Schema.verbose = false
ActiveRecord::Schema.define do
  create_table(:accounts) { |t| %i[name surname email crypted_password role].each { |name| t.string name }; t.integer :firm_id }
  create_table(:rights) { |t| %i[method values token_hash].each { |name| t.string name }; t.boolean :remove }
  create_table(:holdings) { |t| t.string :title }
  %i[memos leases badges].each { |name| create_table(name) { |t| t.string :title; t.integer :holding_id; t.foreign_key :holdings, on_delete: :cascade if name == :badges } }
  create_table(:firms) { |t| t.string :title; t.integer :holding_id }
  create_table(:countries, id: false) { |t| t.string :code, primary_key: true; t.string :name }
  create_table :buyers do |t|
    t.string :name; t.string :surname; t.boolean :vip; t.string :api_token
    t.string :country_code; t.integer :manager_id
    t.timestamps null: true
  end
  create_table(:teams) { |t| t.string :title }
  create_table :sales do |t|
    t.string :number; t.integer :buyer_id; t.integer :status; t.string :stage, null: false
    t.decimal :total, precision: 10, scale: 2; t.datetime :placed_at; t.integer :team_id; t.boolean :urgent; t.date :ships_on; t.time :opens_at
    t.string :spare; t.text :remarks; t.string :secret_token
  end
  %i[letters visits claims].each { |name| create_table(name) { |t| t.integer :buyer_id; t.string :title; t.string :type if name == :letters } }
  create_table(:remarks) { |t| t.string :about_type; t.integer :about_id }
  { dues: nil, marks: :cascade, pins: :nullify }.each do |name, rule|
    create_table(name) { |t| t.integer :buyer_id; t.foreign_key :buyers, on_delete: rule; t.integer :payer_id; t.foreign_key :buyers, column: :payer_id, on_delete: :cascade }
  end
  create_table :parcels do |t|
    t.string :title; t.integer :units, limit: 2; t.decimal :price, precision: 6, scale: 2; t.float :weight
    t.date :sent_on; t.datetime :sent_at; t.time :opens_at; t.integer :boxes; t.string :code, limit: 10; t.column :ref, 'uuid'
    t.integer :parent_id; t.foreign_key :parcels, column: :parent_id, on_delete: :cascade
  end
  create_table(:templates) { |t| t.string :name }
  create_table :pages do |t|
    t.string :title, null: false; t.string :slug, index: { unique: true }; t.text :body; t.integer :state; t.integer :rank
    t.integer :author_id; t.integer :team_id; t.integer :template_id; t.string :country_code; t.string :author_name; t.integer :ghost_id
    t.string :about_type; t.integer :about_id; t.datetime :published_at; t.datetime :created_at
  end
  create_table(:comments) { |t| t.references :page, foreign_key: true }
  Shop::NAMES.each { |name| create_table(name.pluralize) { |t| t.string :title } }
  create_table(:titles) { |t| t.string :name, null: false }
  create_table(:texts) { |t| t.string :author_code; t.string :mood; t.string :title; t.boolean :answer }
  create_table(:metrics) { |t| t.integer :count; t.boolean :active }
  create_table(:notes) { |t| t.string :title }
  create_table(:diaries) { |t| t.string :title; t.date :created_at }
  create_table(:drafts) { |t| t.string :title; t.string :created_at }
  create_table(:items, id: false) { |t| t.string :code, primary_key: true; t.string :title }
  create_table(:products, primary_key: :product_id) { |t| t.string :title }
  create_table(:years, id: false) { |t| t.integer :year, primary_key: true; t.string :title }
  create_table(:details, id: false) { |t| t.integer :product_id, primary_key: true; t.string :title }
  create_table :jobs do |t|
    t.string :title; t.date :made_on; t.text :note; t.boolean :rush; t.integer :state; t.boolean :signed; t.string :size
    t.integer :buyer_id; t.integer :lock_version, default: 0
  end
  create_table :bookings do |t|
    t.integer :units, null: false; t.decimal :price, precision: 6, scale: 2, null: false; t.date :starts_on, null: false; t.references :team, null: false
    t.integer :level, null: false, default: 3; t.boolean :active, null: false; t.integer :filled, null: false; t.boolean :open, default: true; t.boolean :listed, null: false, default: true
    t.integer :phase, null: false, default: 0; t.string :nick, index: { unique: true }; t.string :country_code; t.foreign_key :countries, column: :country_code, primary_key: :code
  end
  create_table(:logs, id: false) { |t| t.integer :id; t.string :title }
  create_table(:events, primary_key: %i[id year]) { |t| t.integer :id; t.integer :year; t.string :title }
end
