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

  it 'should keep an app\'s own admin messages when the app registers padrino-admin again, as a reload does' do
    load_path = I18n.load_path.dup
    app = Class.new(Padrino::Application) { register Padrino::Admin }
    I18n.load_path << 'app/locale/en.yml'
    files = I18n.load_path.dup
    2.times { app.register Padrino::Admin }
    assert_equal files, I18n.load_path
  ensure
    I18n.load_path = load_path
  end
end
