require_relative 'helper'

describe 'Filters' do
  english = YAML.load_file(File.expand_path('../lib/padrino-admin/locale/admin/en.yml', __dir__))['en']['padrino']['admin']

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

    it "should fill in every #{name} admin message with the values the English one takes" do
      base = YAML.load_file(file)[name]['padrino']['admin']
      english.each do |key, text|
        next unless text.is_a?(String) && base[key]

        values = text.scan(/%\{(\w+)\}/).flatten.to_h { |value| [value.to_sym, "<#{value}>"] }
        message = I18n.interpolate(base[key], values)
        values.each_value { |value| assert_includes message, value, key }
        refute_match(/[%{}]/, message, key)
      end
    end
  end

  it 'should write a month in Chinese once' do
    date = Date.new(2026, 3, 4)
    assert_equal "2026\u5E743\u670804\u65E5", I18n.localize(date, format: :long, locale: :zh_cn)
    assert_equal "3\u670804\u65E5", I18n.localize(date, format: :short, locale: :zh_cn)
    assert_equal "3\u670804\u65E5 05:06", I18n.localize(Time.utc(2026, 3, 4, 5, 6), format: :short, locale: :zh_cn)
  end
end
