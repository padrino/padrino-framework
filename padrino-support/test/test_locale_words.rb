require_relative 'helper'
require 'yaml'

describe 'Locale Words' do
  english_only_months = %w[january february march may june july october].freeze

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

  english = YAML.load_file(File.expand_path('../lib/padrino-support/locale/en.yml', __dir__))['en']
  english_days = english['date']['day_names'].map(&:downcase)

  Dir[File.expand_path('../lib/padrino-support/locale/*.yml', __dir__)].each do |file|
    name = File.basename(file, '.yml')

    it "should not have mojibake or English leftovers in #{name} support locale" do
      data = YAML.load_file(file)[name]
      flatten_strings.call(data).each do |key, value|
        refute_match(/Ã|[\u0080-\u009F]/, value, "#{name}.#{key}: mojibake in #{value.inspect}")
      end

      File.foreach(file, encoding: 'UTF-8').with_index(1) do |line, lineno|
        refute_match(/\\x[0-9A-Fa-f]{2}/, line, "#{name}:#{lineno}: raw \\x byte escape")
      end

      assert_equal %w[day month year], data['date']['order'].map(&:to_s).sort, "#{name} date.order"

      next if name == 'en'

      data['date']['day_names'].each do |day|
        refute_includes english_days, day.downcase, "#{name} day_names left in English: #{day.inspect}"
      end

      data['date']['month_names'].compact.each do |month|
        refute_includes english_only_months, month.downcase, "#{name} month_names left in English: #{month.inspect}"
      end

      array = data['support']['array']
      if array['two_words_connector']
        refute_equal english['support']['array']['two_words_connector'], array['two_words_connector'], "#{name} two_words_connector"
      end
      if array['last_word_connector']
        refute_equal english['support']['array']['last_word_connector'], array['last_word_connector'], "#{name} last_word_connector"
      end
    end
  end

  it 'should use accurate month and day names in sv, no, nl, hu, lv, pl, ro, and uk' do
    load_locale = lambda do |loc|
      YAML.load_file(File.expand_path("../lib/padrino-support/locale/#{loc}.yml", __dir__))[loc]
    end

    assert_equal 'maj', load_locale.call('sv')['date']['abbr_month_names'][5]
    assert_equal 'mai', load_locale.call('no')['date']['abbr_month_names'][5]
    assert_equal 'mrt', load_locale.call('nl')['date']['abbr_month_names'][3]
    assert_equal 'október', load_locale.call('hu')['date']['month_names'][10]
    assert_equal 7, load_locale.call('lv')['date']['abbr_day_names'].uniq.length
    assert_equal 'pią', load_locale.call('pl')['date']['abbr_day_names'][5]
    assert_equal '%d %B %Y %H:%M', load_locale.call('ro')['time']['formats']['long']
    assert_equal "П'ятниця", load_locale.call('uk')['date']['day_names'][5]
    assert_equal 'Січень', load_locale.call('uk')['date']['month_names'][1]
    assert_equal 'п.п.', load_locale.call('uk')['time']['pm']
  end
end
