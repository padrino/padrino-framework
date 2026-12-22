require_relative 'helper'

describe 'ViewHelpers' do
  let(:view) { Object.new.extend(Padrino::Helpers::TranslationHelpers, Padrino::Admin::Helpers::ViewHelpers) }

  describe 'for #admin_record_label method' do
    def label(title, **options)
      view.admin_record_label(Struct.new(:id, :title).new(7, title), :title, **options)
    end

    it 'should use the value on one line, and the id without one' do
      assert_equal 'Hello wide world', label("  Hello \n wide\tworld ")
      assert_equal '42', label(42)
      [nil, '', " \n", "\u00a0\u3000"].each { |blank| assert_equal '7', label(blank) }
      assert_equal '7', view.admin_record_label(Struct.new(:id).new(7))
      assert_equal '7', view.admin_record_label(Struct.new(:id).new(7), :title)
    end

    it 'should shorten a long value between whole characters' do
      assert_equal 'a' * 60, label('a' * 60)
      assert_equal "#{'a' * 59}\u2026", label('a' * 61)
      assert_equal "ab\u2026", label("abe\u0301de", limit: 4)
      assert_equal "aaa\u2026", view.admin_short_text('a' * 5, limit: 4)
      assert_equal "a\u2026", label("a\u{1F468}\u200D\u{1F469}\u200D\u{1F467}bcd", limit: 4)
    end

    it 'should give a label that joins other text for invalid, binary and other encodings' do
      values = ["caf\xE9", "caf\xE9".b, "caf\xE9 #{'x' * 80}".dup.force_encoding('ISO-8859-1'), "caf\u00e9 #{'x' * 80}".encode('UTF-16LE'),
                "\xFF\xD8\xFF\xE0\x00".b * 40]
      values.each do |value|
        encoding = value.encoding
        text = label(value.freeze)
        assert_predicate "\u00dcber #{text}", :valid_encoding?
        assert_operator text.length, :<=, 60
        assert_equal encoding, value.encoding
      end
      assert_equal "caf\uFFFD", label("caf\xE9")
      assert_equal 'caf??', label("caf\u00e9".b)
      assert_equal "caf#{'?' * 54}...", label("caf\u00e9#{"\u00e9" * 80}".b)
    end
  end

  describe 'for #admin_other_errors method' do
    it 'should give the errors of attributes without a field' do
      sequel = { title: ['is short'], base: ['Closed'], %i[title author] => ['is already taken'] }
      active = Class.new(SimpleDelegator) { def attribute_names; keys; end }.new({ title: ['is short'], photo: ["can't be blank", 'is small'] })
      errors = ->(all) { view.admin_other_errors(Struct.new(:errors).new(all), :post, %i[title]) }
      assert_equal ['Closed', 'Title, Author is already taken'], errors.call(sequel)
      assert_equal ["Photo can't be blank", 'Photo is small'], errors.call(active)
      assert_empty errors.call({})
      view.stubs(:mat).returns("\u00c9tat")
      assert_equal ["\u00c9tat caf? #{'x' * 300}"], errors.call({ state: ["caf\xE9 #{'x' * 300}".b] })
    end
  end
end
