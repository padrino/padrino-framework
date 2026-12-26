require_relative 'helper'

describe 'Filters' do
  same_as_english = {
    'es' => ['Error', 'Error 403', 'Error 404', 'Error 500'],
    'it' => %w[Email Password]
  }.freeze

  flatten_strings = lambda do |node, prefix = '', out = {}|
    case node
    when Hash
      node.each { |key, value| flatten_strings.call(value, prefix.empty? ? key.to_s : "#{prefix}.#{key}", out) }
    when Array
      node.each_with_index { |value, idx| flatten_strings.call(value, "#{prefix}[#{idx}]", out) }
    when String
      out[prefix] = node
    end
    out
  end

  english = YAML.load_file(File.expand_path('../lib/padrino-admin/locale/admin/en.yml', __dir__))['en']['padrino']['admin']
  english_strings = flatten_strings.call(english)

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

    it "should not have mojibake or English leftovers in #{name} admin locale" do
      strings = flatten_strings.call(YAML.load_file(file)[name]['padrino']['admin'])
      strings.each do |key, value|
        refute_match(/[\u0080-\u009F]|Ã[\u00A0-\u00BF]/, value, "#{name}.#{key}: mojibake in #{value.inspect}")
        next if name == 'en'

        en_value = english_strings[key]
        next unless en_value
        next if same_as_english.fetch(name, []).include?(value)

        refute_equal en_value.downcase, value.downcase, "#{name}.#{key} left in English: #{value.inspect}"
      end

      File.foreach(file, encoding: 'UTF-8').with_index(1) do |line, lineno|
        refute_match(/\\x[0-9A-Fa-f]{2}/, line, "#{name}:#{lineno}: raw \\x byte escape")
      end
    end
  end

  Dir[File.expand_path('../lib/padrino-admin/locale/orm/*.yml', __dir__)].each do |file|
    name = File.basename(file, '.yml')
    it "should not have mojibake in #{name} orm locale" do
      data = YAML.respond_to?(:unsafe_load_file) ? YAML.unsafe_load_file(file) : YAML.load_file(file)
      flatten_strings.call(data).each do |key, value|
        refute_match(/[\u0080-\u009F]|Ã[\u00A0-\u00BF]/, value, "orm/#{name}.#{key}: mojibake in #{value.inspect}")
      end

      File.foreach(file, encoding: 'UTF-8').with_index(1) do |line, lineno|
        refute_match(/\\x[0-9A-Fa-f]{2}/, line, "orm/#{name}:#{lineno}: raw \\x byte escape")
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
