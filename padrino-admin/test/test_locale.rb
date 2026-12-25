require_relative 'helper'

describe 'Filters' do
  # Words that these languages share with English.
  same_as_english = {
    'cs' => %w[Menu],
    'da' => %w[System Menu],
    'de' => %w[System Details],
    'es' => ['No', 'Error', 'Error 403', 'Error 404', 'Error 500'],
    'fr' => ['Pagination', 'Page %{page} / %{total}', 'Page %{page}', 'Menu'],
    'it' => %w[Email Password No Menu],
    'nl' => %w[Filters Dashboard Menu Details],
    'no' => %w[System],
    'pl' => %w[Menu],
    'pt_br' => %w[Menu],
    'sv' => %w[System]
  }.freeze

  # The texts by their whole key, such as "custom_errors.404.title".
  flatten = ->(all, path) { all.flat_map { |key, text| text.is_a?(Hash) ? flatten.call(text, [*path, key]) : [[[*path, key].join('.'), text]] } }
  texts = lambda do |file|
    flatten.call(YAML.load_file(file)[File.basename(file, '.yml')]['padrino']['admin'], []).to_h
  end
  # The page of these names the model already, so a language can do without it, and without its gender and case.
  without_model = %w[no_filter_results empty_list delete_many_title no_match empty_list_hint show_all count_of add_first
                     not_saved.zero not_saved.one not_saved.other deleted_many changed_many.one changed_many.other delete_model missing_record]
  english = texts.call(File.expand_path('../lib/padrino-admin/locale/admin/en.yml', __dir__))

  Dir[File.expand_path('../lib/padrino-admin/locale/admin/*.yml', __dir__)].each do |file|
    name = File.basename(file, '.yml')
    it "should have a vaild #{name} locale for admin" do
      base = YAML.load_file(file)
      base = base[name]['padrino']['admin']
      assert base
      assert base['save']
      assert base['cancel']
      assert base['list']
      assert base['edit']
      assert base['new']
      assert base['show']
      assert base['delete']
      assert base['confirm']
      assert base['created_at']
      assert base['all']
      assert base['profile']
      assert base['settings']
      assert base['logout']
    end

    it "should have every admin message in #{name}" do
      assert_empty english.keys - texts.call(file).keys
    end

    it "should fill in every #{name} admin message with the values the English one takes" do
      base = texts.call(file)
      english.each do |key, text|
        next unless text.is_a?(String) && base[key]

        values = text.scan(/%\{(\w+)\}/).flatten.to_h { |value| [value.to_sym, "<#{value}>"] }
        message = I18n.interpolate(base[key], values)
        values = values.reject { |value, _| value.to_s.start_with?('model') } if without_model.include?(key)
        values.each_value { |value| assert_includes message, value, key }
        refute_match(/%\{|[{}]/, message, key)
      end
    end

    it "should not have mojibake or English leftovers in #{name} admin locale" do
      texts.call(file).each do |key, value|
        refute_match(/[\u0080-\u009F]|Ã[\u00A0-\u00BF]/, value, "#{name}.#{key}: mojibake in #{value.inspect}")
        next if name == 'en'

        en_value = english[key]
        next if en_value.nil? || key.end_with?('_format')
        next if same_as_english.fetch(name, []).include?(value)

        refute_equal en_value.downcase, value.downcase, "#{name}.#{key} left in English: #{value.inspect}"
      end

      File.foreach(file, encoding: 'UTF-8').with_index(1) do |line, lineno|
        refute_match(/\\x[0-9A-Fa-f]{2}/, line, "#{name}:#{lineno}: raw \\x byte escape")
      end
    end

    it "should define translated account model labels in #{name} admin locale" do
      data = YAML.load_file(file)[name]
      account = data.dig('models', 'account')
      assert account, "#{name} is missing models.account"
      assert_kind_of Hash, account['name'], "#{name} models.account.name must be a one/other hash"
      %w[one other].each do |form|
        assert_kind_of String, account['name'][form], "#{name} models.account.name.#{form} missing"
        refute_empty account['name'][form]
      end

      attrs = account['attributes']
      assert_kind_of Hash, attrs, "#{name} models.account.attributes missing"
      %w[name surname email password password_confirmation role].each do |field|
        assert_kind_of String, attrs[field], "#{name} models.account.attributes.#{field} missing"
        refute_empty attrs[field]
      end

      login = data.dig('padrino', 'admin', 'login')
      assert_equal login['email'], attrs['email'], "#{name} email label should match login.email"
      assert_equal login['password'], attrs['password'], "#{name} password label should match login.password"

      en_account = YAML.load_file(File.expand_path('../lib/padrino-admin/locale/admin/en.yml', __dir__))['en']['models']['account']
      shared_account = {
        'cs' => %w[Role],
        'it' => %w[Account Email Password],
        'nl' => %w[Account Accounts]
      }.fetch(name, [])
      flatten.call(account, []).each do |key, value|
        refute_match(/[\u0080-\u009F]|Ã[\u00A0-\u00BF]/, value, "#{name}.models.account.#{key}: mojibake in #{value.inspect}")
        next if name == 'en' || shared_account.include?(value)

        en_value = key.split('.').reduce(en_account) { |h, k| h[k] }
        refute_equal en_value.downcase, value.downcase, "#{name}.models.account.#{key} left in English: #{value.inspect}"
      end
    end
  end

  Dir[File.expand_path('../lib/padrino-admin/locale/orm/*.yml', __dir__)].each do |file|
    name = File.basename(file, '.yml')
    it "should not have mojibake in #{name} orm locale" do
      data = YAML.respond_to?(:unsafe_load_file) ? YAML.unsafe_load_file(file) : YAML.load_file(file)
      flatten.call(data, []).each do |key, value|
        refute_match(/[\u0080-\u009F]|Ã[\u00A0-\u00BF]/, value, "orm/#{name}.#{key}: mojibake in #{value.inspect}")
      end

      File.foreach(file, encoding: 'UTF-8').with_index(1) do |line, lineno|
        refute_match(/\\x[0-9A-Fa-f]{2}/, line, "orm/#{name}:#{lineno}: raw \\x byte escape")
      end
    end
  end

  # The hint follows "This page doesn't exist" and "This record doesn't exist", which differ in gender in these languages.
  { 'cs' => /\AMožná byla? /, 'de' => /\b(sie|er) gelöscht/, 'fr' => /\belle\b/i, 'it' => /\APotrebbe essere/, 'lv' => /\b(tā|tas)\b/,
    'nl' => /\bhet verwijderd/, 'pl' => /mogła|mógł/i, 'pt_br' => /\A\S+ ter sido/, 'uk' => /\b(її|його)\b/ }.each do |name, gendered|
    it "should not give what is missing a gender in #{name}" do
      refute_match gendered, texts.call(File.expand_path("../lib/padrino-admin/locale/admin/#{name}.yml", __dir__))['missing_hint']
    end
  end

  it 'should write a month in Chinese once' do
    date = Date.new(2026, 3, 4)
    assert_equal "2026\u5E743\u670804\u65E5", I18n.localize(date, format: :long, locale: :zh_cn)
    assert_equal "3\u670804\u65E5", I18n.localize(date, format: :short, locale: :zh_cn)
    assert_equal "3\u670804\u65E5 05:06", I18n.localize(Time.utc(2026, 3, 4, 5, 6), format: :short, locale: :zh_cn)
  end
end
