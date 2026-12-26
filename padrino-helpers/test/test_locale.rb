require_relative 'helper'

describe 'Locale Helpers' do
  include Padrino::Helpers::FormatHelpers

  same_as_english = {
    'de' => ['1 Minute'],
    'fr' => ['1 minute', '%{count} minutes']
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

  english = YAML.load_file(File.expand_path('../lib/padrino-helpers/locale/en.yml', __dir__))['en']
  english_prose = flatten_strings.call('datetime' => english['datetime'], 'models' => english['models'])

  Dir[File.expand_path('../lib/padrino-helpers/locale/*.yml', __dir__)].each do |file|
    base_original = YAML.load_file(file)
    name = File.basename(file, '.yml')

    it "should should have correct locale for #{name}" do
      base = base_original[name]['number']['format']
      refute_nil base['separator']
      refute_nil base['delimiter']
      refute_nil base['precision']

      base = base_original[name]['number']['currency']['format']
      refute_nil base['format']
      refute_nil base['unit']
      refute_nil base['separator']
      refute_nil base['delimiter']
      refute_nil base['precision']
    end

    it "should not have mojibake or English leftovers in #{name} helpers locale" do
      all_strings = flatten_strings.call(base_original[name])
      all_strings.each do |key, value|
        refute_match(/[\u0080-\u009F]|Ã[\u00A0-\u00BF]/, value, "#{name}.#{key}: mojibake in #{value.inspect}")
      end

      File.foreach(file, encoding: 'UTF-8').with_index(1) do |line, lineno|
        refute_match(/\\x[0-9A-Fa-f]{2}/, line, "#{name}:#{lineno}: raw \\x byte escape")
      end

      next if name == 'en'

      prose = flatten_strings.call('datetime' => base_original[name]['datetime'], 'models' => base_original[name]['models'])
      prose.each do |key, value|
        en_value = english_prose[key]
        if en_value && !same_as_english.fetch(name, []).include?(value)
          refute_equal en_value.downcase, value.downcase, "#{name}.#{key} left in English: #{value.inspect}"
        end
        refute_match(/\b(almost|years)\b/i, value, "#{name}.#{key} contains English word: #{value.inspect}")
      end
    end
  end

  # These languages have one form for 2 to 4 and another for 5 and more, but I18n only tells one from other.
  it 'should have words that fit every count in Russian, Ukrainian and Polish' do
    { ru: ['%d мин.', '%d дн.', 'чуть менее %d лет', 'из-за %d ошибок'],
      uk: ['%d хв.', '%d дн.', 'майже %d р.', 'через помилки (%d)'],
      pl: ['%d min', '%d dni', 'nieco poniżej %d lat', 'z powodu %d błędów'] }.each do |locale, texts|
      [3, 5].each do |count|
        distances = [count * 60, count * 86_400, ((count * 365) - 30) * 86_400].map do |seconds|
          distance_of_time_in_words(Time.at(0), Time.at(seconds), false, locale: locale)
        end
        distances << I18n.t('models.errors.template.header', model: 'x', count: count, locale: locale)[/(?:из-за|через|z powodu).*/]
        assert_equal(texts.map { |text| format(text, count) }, distances)
      end
    end
  end
end
