# The config/database.rb of the project that the specs in the folder above run in.
require 'sequel'

DB = Sequel::Model.db = Sequel.sqlite
Sequel::Model.raise_on_save_failure = false
DB.create_table(:accounts) { primary_key :id; %i[name surname email crypted_password role].each { |name| String name }; Integer :firm_id }
DB.create_table(:rights) { primary_key :id; String :method; String :values; TrueClass :update; String :token_hash }
DB.create_table(:holdings) { primary_key :id; String :title }
%i[memos leases badges].each { |name| DB.create_table(name) { primary_key :id; String :title; foreign_key :holding_id, (:holdings if name == :badges), on_delete: (:cascade if name == :badges) } }
DB.create_table(:firms) { primary_key :id; String :title; Integer :holding_id }
DB.create_table(:countries) { String :code, primary_key: true; String :name }
DB.create_table :buyers do
  primary_key :id
  String :name; String :surname; TrueClass :vip; String :api_token
  String :country_code; Integer :manager_id
  DateTime :created_at; DateTime :updated_at
end
DB.create_table(:teams) { primary_key :id; String :title }
DB.create_table :sales do
  primary_key :id
  String :number; Integer :buyer_id; Integer :status; String :stage, null: false
  BigDecimal :total, size: [10, 2]; DateTime :placed_at; Integer :team_id; TrueClass :urgent; Date :ships_on; Time :opens_at, only_time: true
  String :spare; String :remarks, text: true; String :secret_token
end
%i[letters visits claims].each { |name| DB.create_table(name) { primary_key :id; Integer :buyer_id; String :title; String :type if name == :letters } }
{ dues: :no_action, marks: :cascade, pins: :set_null }.each do |name, rule|
  DB.create_table(name) { primary_key :id; foreign_key :buyer_id, :buyers, on_delete: rule; foreign_key :payer_id, :buyers, on_delete: :cascade }
end
DB.create_table :parcels do
  primary_key :id
  String :title; Integer :units; BigDecimal :price, size: [6, 2]; Float :weight
  Date :sent_on; DateTime :sent_at; Time :opens_at, only_time: true; Integer :boxes; String :code, size: 10; column :ref, 'uuid'
  foreign_key :parent_id, :parcels, on_delete: :cascade
end
DB.create_table(:templates) { primary_key :id; String :name }
DB.create_table :pages do
  primary_key :id
  String :title, null: false; String :slug, unique: true; String :body, text: true; Integer :state; Integer :rank
  Integer :author_id; Integer :team_id; Integer :template_id; String :country_code; String :author_name; Integer :ghost_id
  DateTime :published_at; DateTime :created_at
end
DB.create_table(:comments) { primary_key :id; foreign_key :page_id, :pages }
Shop::NAMES.each { |name| DB.create_table(name.pluralize.to_sym) { primary_key :id; String :title } }
DB.create_table(:titles) { primary_key :id; String :name, null: false }
DB.create_table(:texts) { primary_key :id; String :author_code; String :mood; String :title; TrueClass :answer }
DB.create_table(:metrics) { primary_key :id; Integer :count; TrueClass :active }
DB.create_table(:notes) { primary_key :id; String :title }
DB.create_table(:diaries) { primary_key :id; String :title; Date :created_at }
DB.create_table(:drafts) { primary_key :id; String :title; String :created_at }
DB.create_table(:items) { String :code, primary_key: true; String :title }
DB.create_table(:products) { primary_key :product_id; String :title }
DB.create_table(:years) { Integer :year, primary_key: true; String :title }
DB.create_table(:details) { foreign_key :product_id, :products, primary_key: true; String :title }
DB.create_table(:bookings) do
  primary_key :id; Integer :units, null: false; BigDecimal :price, size: [6, 2], null: false; Date :starts_on, null: false; foreign_key :team_id, :teams, null: false
  Integer :level, null: false, default: 3; TrueClass :active, null: false; Integer :filled, null: false; TrueClass :open, default: true; TrueClass :listed, null: false, default: true
  Integer :phase, null: false, default: 0; String :nick, unique: true; foreign_key :country_code, :countries, type: String
end
DB.create_table(:logs) { Integer :id; String :title }
DB.create_table(:events) { Integer :id; Integer :year; String :title; primary_key %i[id year] }
DB.create_table(:jobs) do
  primary_key :id; String :title; Date :made_on; String :note, text: true; TrueClass :rush; Integer :state; TrueClass :signed; String :size
  Integer :buyer_id; Integer :lock_version, default: 0
end
