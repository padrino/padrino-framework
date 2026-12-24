require_relative 'helper'

describe 'Locale Helpers' do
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
        refute_match(/Ã|[\u0080-\u009F]/, value, "#{name}.#{key}: mojibake in #{value.inspect}")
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

  it 'should use expected number separators for tr, es, fr, it, ru, and uk' do
    expected = {
      'tr' => [',', '.', ',', '.'],
      'es' => [',', '.', ',', '.'],
      'fr' => [',', ' ', ',', ' '],
      'it' => [',', '.', ',', '.'],
      'ru' => [',', ' ', ',', ' '],
      'uk' => [',', ' ', ',', ' ']
    }
    expected.each do |locale, (sep, del, csep, cdel)|
      data = YAML.load_file(File.expand_path("../lib/padrino-helpers/locale/#{locale}.yml", __dir__))[locale]['number']
      assert_equal [sep, del], [data['format']['separator'], data['format']['delimiter']], "#{locale} number.format"
      assert_equal [csep, cdel], [data['currency']['format']['separator'], data['currency']['format']['delimiter']], "#{locale} number.currency.format"
    end
  end
end
