require_relative '../helper'

# Which columns the pages of a new admin get, and how. What the pages do with them is in ../new_admin/.
describe 'PageModel' do
  after do
    %i[PagedThing PagedAuthor PagedCountry].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name, false) }
    Object.send(:remove_const, :Mongoid) if @document
  end

  # The page of a model that has only these columns, by name and type.
  def page(columns, orm = :activerecord, **options)
    columns = columns.map { |name, type| Padrino::Admin::Generators::Orm::Column.new(name, type) }
    Padrino::Admin::Generators::PageModel.new('not_loaded_thing', orm, columns, **options)
  end

  # Mongoid isn't in the bundle: the classes get the few methods that the generator calls.
  def mongoid_model(name, fields, relations = {})
    unless @document
      skip 'mongoid is loaded' if Object.const_defined?(:Mongoid, false)
      @document = Module.new
      Object.const_set(:Mongoid, Module.new).const_set(:Document, @document)
    end
    Object.const_set(name, Class.new).tap do |klass|
      klass.include(@document)
      klass.define_singleton_method(:fields) { fields.to_h { |field, type| [field.to_s, Struct.new(:name, :type).new(field.to_s, type)] } }
      klass.define_singleton_method(:relations) { relations }
      klass.define_singleton_method(:readonly_attributes) { ['sealed'] }
      fields.each_key { |field| [field, :"#{field}="].each { |name| klass.define_method(name) { |*| nil } } } # attr_accessor refuses 'first name'
    end
  end

  def names(columns)
    columns.map { |shown| (shown.is_a?(Hash) ? shown[:name] : shown.name).to_s }
  end

  it 'should start the list with the name of a record, then five columns in the order of the model and its first date' do
    things = page({ id: :integer, stock: :integer, title: :string, body: :text, photo: :binary, details: :json, api_token: :string, price: :decimal,
                    on_sale: :boolean, sold_on: :date, size: :string, weight: :float, maker: :string, back_on: :date, created_at: :datetime, updated_at: :datetime })
    assert_equal %w[title stock price on_sale size weight sold_on], names(things.list_columns)
    assert_equal names(things.list_columns), things.sortable_columns
    assert_equal %w[stock title body details price on_sale sold_on size weight maker back_on], names(things.record_columns), 'the page of a record shows them all'
  end

  it 'should end the list with the time a record was made when it has no date, and fill a short one' do
    listed = ->(columns) { names(page(columns).list_columns) }
    times = { created_at: :datetime, updated_at: :datetime }
    assert_equal %w[title created_at updated_at], listed.call(id: :integer, title: :string, body: :text, **times)
    assert_equal %w[title stock price created_at], listed.call(id: :integer, title: :string, stock: :integer, price: :decimal, **times)
    assert_equal %w[title a b c d e f], listed.call(id: :integer, title: :string, **%i[a b c d e f g].to_h { |name| [name, :integer] }, updated_at: :datetime)
    assert_equal %w[title made_on sold_on], listed.call(title: :string, made_on: :date, sold_on: :date, **times)
    assert_equal %w[id stock price created_at], listed.call(id: :integer, stock: :integer, price: :decimal, **times)
  end

  it 'should name records by the first column of text, else by a value to read' do
    named = ->(columns, orm = :activerecord) { names([page(columns, orm).list_columns.first]).first }
    assert_equal 'name', named.call(id: :integer, data: :binary, name: :string)
    assert_equal 'name', named.call({ id: :integer, data: :blob, name: :string }, :sequel)
    assert_equal 'id', named.call(count: :integer, id: :integer)
    assert_equal 'count', named.call(photo: :binary, active: :boolean, price: :decimal, count: :integer)
    assert_equal 'active', named.call(photo: :binary, active: :boolean)
    assert_equal 'body', named.call(code: :uuid, body: :text)
  end

  it "should not name records by another one's key, also of a link that it can't describe" do
    things = { owner_code: :string, region_code: :string, item_type: :string, body: :text }
    broken = Object.new
    def broken.foreign_key; raise ArgumentError; end
    links = [broken, stub(foreign_key: %w[owner_code region_code], polymorphic?: false), stub(foreign_key: 'item_id', inverse_type: 'item_type', polymorphic?: true)]
    links.each { |link| link.stubs(:class).returns(stub(name: 'Mongoid::Association::Referenced::BelongsTo')) }
    mongoid_model(:PagedThing, things, links.each_with_index.to_h { |link, index| [index.to_s, link] })
    assert_equal 'body', Padrino::Admin::Generators::PageModel.new('paged_thing', :mongoid).display_column.name
  end

  it 'should say one more thing about a record beside its name: its first amount or date' do
    detail = ->(columns) { page({ id: :integer, title: :string }.merge(columns)).detail_column&.name }
    assert_equal :price, detail.call(year: :integer, size: :string, price: :decimal, sold_on: :date)
    assert_equal :sold_on, detail.call(sold_on: :date, price: :decimal)
    assert_nil detail.call(size: :string, created_at: :datetime)
  end

  it 'should show no column that looks like a secret' do
    secret = %i[password crypted_password password_digest password_hash salt password_salt reset_token token otp_secret api_key remember_digest apiToken
                passwd db_passphrase pin otp otp_code apikey apiKeys access_tokens signing_key encryption_key webhook_key ssh_key master_key token_hash
                secret_hash recovery_codes backup_codes passcode pin_code pwd private_key_pem verification_code totp_seed jwt jwt_token credentials smtp_credentials password_hint old_password_x]
    plain = %i[tokenizer secretary_name keyword digest api_keys_note]
    columns = [*secret, *plain].to_h { |name| [name, :string] }.merge(private_key: :text, weekly_digest: :boolean, token_count: :integer)
    %i[activerecord sequel mongoid].each do |orm|
      things = page({ id: :integer }.merge(columns), orm)
      kept = plain.map(&:to_s)
      assert_equal kept + %w[weekly_digest token_count], names(things.record_columns)
      assert_equal kept + %w[weekly_digest token_count], names(things.list_columns)
      assert_equal kept, things.searchable_columns
      assert_equal kept + %w[weekly_digest token_count], things.sortable_columns
      assert_equal secret.map(&:to_s) + %w[private_key], names(things.secret_columns)
      assert_equal(kept + %w[weekly_digest token_count], things.form_columns.map { |field| field[:name].to_s })
    end
    assert_equal %w[id], names(page({ api_token: :string, id: :integer }).list_columns)
    others = %i[shipping spin opinion pinned pin_note tokenizers passwdless otpions country_code zip_code sort_key primary_key hash_tag content_hash
                monkey weekly_digest tokens_used ssh_key_name passwordless_login].to_h { |name| [name, :string] }
    assert_empty page(others).secret_columns
  end

  it 'should take a whole number for a secret, but not a count, a check box, an amount or a date' do
    numbers = page({ pin: :integer, otp_code: :integer, verification_code: :bigint, tokens: :integer, pins: :integer, zip_code: :integer, secret: :boolean,
                     salt: :decimal, reset_token: :date })
    assert_equal %w[pin otp_code verification_code], names(numbers.secret_columns)
    assert_equal %w[tokens pins zip_code secret salt reset_token], names(numbers.form_columns)
  end

  it 'should have the fields for a new password, in place of the first of the usual columns with its digest' do
    %i[crypted_password password_digest encrypted_password password_hash].each_cons(2) do |digest, other|
      [{ digest => :string }, { other => :string }, { other => :string, digest => :string }].each do |columns|
        accounts = page({ id: :integer, email: :string }.merge(columns), admin_model: 'not_loaded_thing')
        assert_equal %w[email password password_confirmation], names(accounts.form_columns)
      end
    end
  end

  it 'should search only text, and sort only by what a database can put in order' do
    listed = Struct.new(:name, :type, :array)
    columns = { id: :uuid, title: :string, body: :text, rank: :integer, price: :decimal, at: :datetime, ref: :uuid, meta: :json, doc: :xml, place: :point,
                raw: nil, photo: :binary, crypted_password: :string }.map { |name, type| listed.new(name, type) }
    columns.insert(3, listed.new(:tags, :string, true))
    %i[activerecord sequel].each do |orm|
      things = Padrino::Admin::Generators::PageModel.new('not_loaded_thing', orm, columns)
      assert_equal %w[title body], things.searchable_columns
      assert_equal %w[title rank price ref at], things.sortable_columns
    end
  end

  it 'should go by what the database holds, not by the name or the reader of a column' do
    model = Object.const_set(:PagedThing, Class.new(Sequel::Model(Sequel.mock[:things])))
    schema = { id: %w[integer integer], title: %w[string text], essay: [nil, 'longtext'], tags: [nil, 'text[]'], words: %w[string text[]],
               format: %w[enum text_format], pair: %w[composite text_pair], token: %w[string text],
               opens: [nil, 'time(3)'] }
    model.instance_variable_set(:@db_schema, schema.transform_values { |type, db_type| { type: type&.to_sym, db_type: db_type } })
    model.instance_variable_set(:@column_encryption_metadata, { token: true })
    things = Padrino::Admin::Generators::PageModel.new('paged_thing', :sequel)
    assert_equal %w[title essay], things.searchable_columns
    assert_equal %w[title format opens], things.sortable_columns
    assert_equal :time_field, things.field_type(things.columns.last.type)
  end

  it 'should list the short texts of a PostgreSQL table for Sequel, also beside a type that it does not know' do
    model = Object.const_set(:PagedThing, Class.new(Sequel::Model(Sequel.mock(host: :postgres)[:things])))
    texts = %i[name city phone].to_h { |name| [name, %w[string text]] }
    [{}, { ref: [nil, 'uuid'] }].each do |other|
      schema = { code: [nil, 'uuid'] }.merge(texts, other)
      model.instance_variable_set(:@db_schema, schema.transform_values { |type, db_type| { type: type&.to_sym, db_type: db_type } })
      things = Padrino::Admin::Generators::PageModel.new('paged_thing', :sequel)
      assert_equal 'name', things.display_column.name.to_s
      assert_equal %w[name city phone], names(things.list_columns) & %w[name city phone]
    end
    model.instance_variable_set(:@db_schema, { name: { type: :string, db_type: 'varchar(20)' }, notes: { type: :string, db_type: 'text' } })
    assert_equal %w[name], names(Padrino::Admin::Generators::PageModel.new('paged_thing', :sequel).list_columns)
  end

  # Active Record isn't loaded here.
  it 'should go by what Active Record makes of a column' do
    list = Struct.new(:type, :delimiter).new(:text, ',')
    columns = { id: :integer, title: :string, tags: :text, email: :string }.map { |name, type| Struct.new(:name, :type).new(name.to_s, type) }
    model = Object.const_set(:PagedThing, Class.new)
    model.stubs(columns: columns, encrypted_attributes: Set[:email])
    model.define_singleton_method(:type_for_attribute) { |name| name == 'tags' ? list : Struct.new(:type).new(:string) }
    things = Padrino::Admin::Generators::PageModel.new('paged_thing', :activerecord)
    assert_equal %w[title], things.searchable_columns
    assert_equal %w[title], things.sortable_columns
  end

  it 'should not name records by their class, nor show how often they were saved' do
    things = Sequel.mock(columns: %i[id kind plate saves])[:things]
    model = Object.const_set(:PagedThing, Class.new(Sequel::Model(things)) { plugin :single_table_inheritance, :kind; plugin :optimistic_locking, lock_column: :saves })
    types = { id: %w[integer integer], kind: %w[string text], plate: %w[string text], saves: %w[integer integer] }
    model.instance_variable_set(:@db_schema, types.transform_values { |type, db_type| { type: type.to_sym, db_type: db_type } })
    things = Padrino::Admin::Generators::PageModel.new('paged_thing', :sequel)
    assert_equal 'plate', things.display_column.name.to_s
    assert_equal [%w[plate], %w[kind plate]], [names(things.list_columns), names(things.record_columns)]
    assert_nil things.detail_column
  end

  it 'should have no field for a text column that the model serializes' do
    model = Object.const_set(:PagedThing, Class.new(Sequel::Model(Sequel.mock(columns: %i[id title settings])[:things])) { plugin :serialization, :json, :settings })
    types = { id: %w[integer integer], title: %w[string varchar(50)], settings: %w[string varchar(100)] }
    model.instance_variable_set(:@db_schema, types.transform_values { |type, db_type| { type: type.to_sym, db_type: db_type } })
    assert_equal %w[title], names(Padrino::Admin::Generators::PageModel.new('paged_thing', :sequel).form_columns)
  end

  it 'should treat a column as an enum only when its names can be read, not when every record has a method of that name' do
    model = Object.const_set(:PagedThing, Class.new(Sequel::Model(Sequel.mock(columns: %i[id title mood display])[:things])) do
      plugin :enum
      enum :mood, good: 'g', bad: 'b'
      enum :display, wide: 'w', narrow: 'n'
    end)
    types = { id: %w[integer integer], title: %w[string varchar(50)], mood: %w[string varchar(9)], display: %w[string varchar(9)] }
    model.instance_variable_set(:@db_schema, types.transform_values { |type, db_type| { type: type.to_sym, db_type: db_type } })
    page = Padrino::Admin::Generators::PageModel.new('paged_thing', :sequel)
    assert_equal [%w[title display], %w[mood], %w[mood]], [page.searchable_columns, page.filterable_columns, page.change_columns.map(&:to_s)]
  end

  it "should leave what a text field can't hold out of the form and the list" do
    listed = Struct.new(:name, :type, :array)
    { activerecord: [[:binary], [:json], [:string, true]], sequel: [[:blob], [:jsonb]], mongoid: [[Hash], [Array]] }.each do |orm, types|
      types.each do |type, array|
        things = Padrino::Admin::Generators::PageModel.new('not_loaded_thing', orm, [listed.new(:id, :integer), listed.new(:data, type, array), listed.new(:title, :string)])
        assert_equal [%w[title], %w[title]], [names(things.form_columns), names(things.list_columns)], type.inspect
        assert_equal %i[binary blob].include?(type) ? %w[title] : %w[data title], names(things.record_columns), type.inspect
      end
    end
  end

  it 'should ask for an email keyboard only on the page of the model that signs in' do
    emails = ->(options) { page({ email: :string, contact_email: :string, email_count: :integer }, **options).column_fields.select { |field| field[:inputmode] == 'email' } }
    assert_equal %w[email], names(emails.call({ admin_model: 'not_loaded_thing' }))
    assert_empty emails.call({ admin_model: 'account' })
  end

  it 'should have a menu for a link of a Mongoid model only when it holds the key of one record' do
    object_id_type = Class.new { def self.to_s; 'BSON::ObjectId'; end }
    link = Struct.new(:klass, :foreign_key, :polymorphic, :primary_key) do
      def class; Struct.new(:name).new('Mongoid::Association::Referenced::BelongsTo'); end
      def polymorphic?; !!polymorphic; end
      def inverse_type; 'subject_type'; end
    end
    author = mongoid_model(:PagedAuthor, _id: object_id_type)
    country = mongoid_model(:PagedCountry, _id: String)
    fields = { _id: object_id_type, title: String, price: BigDecimal, made_at: Time, author_id: Object, country_id: Object, author_slug: String, subject_id: Object }
    mongoid_model(:PagedThing, fields, 'author' => link.new(author, 'author_id', false, '_id'), 'country' => link.new(country, 'country_id', false, '_id'),
                                       'writer' => link.new(author, 'author_slug', false, 'slug'), 'subject' => link.new(nil, 'subject_id', true, '_id'))
    things = Padrino::Admin::Generators::PageModel.new('paged_thing', :mongoid)
    assert_equal({ 'title' => :text_field, 'price' => :number_field, 'made_at' => :text_field, 'author_id' => :select, 'country_id' => :text_field,
                   'author_slug' => :text_field, 'subject_id' => :text_field }, things.column_fields.to_h { |field| [field[:name], field[:field_type]] })
    assert_equal %w[author_id country_id], things.filterable_columns
  end

  it 'should read a key by its column when its name is no method for that' do
    read = [:id, :code, :hash, :'customer id'].map do |key|
      Object.send(:remove_const, :PagedThing) if Object.const_defined?(:PagedThing, false)
      Object.const_set(:PagedThing, Class.new(Sequel::Model(Sequel.mock(columns: [key, :title])[:things])) { set_primary_key key })
      Padrino::Admin::Generators::PageModel.new('paged_thing', :sequel).key_of('@record')
    end
    assert_equal ['@record.id', '@record.code', '@record[:hash]', '@record[:"customer id"]'], read
  end

  it 'should write a page for columns whose names need quotes' do
    mongoid_model(:PagedThing, _id: String, 'first name': String, '2nd-price': BigDecimal)
    root = Dir.mktmpdir
    capture_io do
      generate(:project, 'paged', "--root=#{root}", '-d=mongoid', '-e=erb')
      generate(:admin_app, "--root=#{root}/paged")
      generate(:admin_page, 'paged_thing', "--root=#{root}/paged")
    end
    controller, *views = %w[controllers/paged_things.rb views/paged_things/index.erb views/paged_things/_form.erb views/paged_things/show.erb].map { |file| File.read("#{root}/paged/admin/#{file}") }
    assert_includes controller, %(title: :"first name", detail: :"2nd-price")
    [controller, *views].each do |code|
      refute_match(/:first name|:2nd/, code)
      assert_match(/:"first name"/, code)
    end
  ensure
    FileUtils.rm_rf(root) if root
  end

  it 'should write the page of a Mongoid model' do
    mongoid_model(:PagedThing, _id: String, title: String, sent_at: Time, price: BigDecimal, weight: Class.new { def self.to_s; 'BSON::Decimal128'; end }, stock: Integer, salt: String,
                               urgent: 'Mongoid::Boolean', sealed: 'Mongoid::Boolean', created_at: Time)
    root = Dir.mktmpdir
    capture_io do
      generate(:project, 'paged', "--root=#{root}", '-d=mongoid', '-e=erb')
      generate(:admin_app, "--root=#{root}/paged")
      generate(:admin_page, 'paged_thing', "--root=#{root}/paged")
    end
    controller = File.read("#{root}/paged/admin/controllers/paged_things.rb")
    assert_includes controller, 'admin_list(PagedThing.all, sort: ["title", "price", "weight", "stock", "urgent", "sealed", "sent_at"], search: ["title"], filter: ["urgent", "sealed"])'
    assert_includes controller, "admin_page 'PagedThing', title: :title, detail: :price, change: [:urgent]"
    assert_includes controller, 'post :change_many do'
    assert_empty Padrino::Admin::Generators::PageModel.new('paged_thing', :mongoid, admin_model: 'paged_thing').change_columns, 'the accounts'
    assert_file_exists "#{root}/paged/admin/views/paged_things/show.erb"
    capture_io { generate(:admin_page, 'paged_thing', "--root=#{root}/paged", '-d') }
    assert_no_file_exists "#{root}/paged/admin/views/paged_things/show.erb"
  ensure
    FileUtils.rm_rf(root) if root
  end
end
