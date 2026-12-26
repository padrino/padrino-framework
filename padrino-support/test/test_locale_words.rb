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
        refute_match(/[\u0080-\u009F]|Ã[\u00A0-\u00BF]/, value, "#{name}.#{key}: mojibake in #{value.inspect}")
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

      # A short name has letters of the full one, in their order: 'mrt' for 'maart', not 'Fev' for 'Février'.
      # The Chinese months are numbers.
      %w[day month].each do |unit|
        data['date']["#{unit}_names"].zip(data['date']["abbr_#{unit}_names"]).each do |full, short|
          next if short.nil? || short.to_s.match?(/\d/)

          assert_match(/#{short.downcase.chars.map { |char| Regexp.escape(char) }.join('.*')}/, full.downcase)
        end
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
end
