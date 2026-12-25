require_relative 'helper'

describe 'EnglishFallback' do
  before do
    @config = I18n.config
    @backend = I18n.backend
    @available = I18n.available_locales
    I18n.available_locales = %i[en de fr]
    I18n.backend = I18n::Backend::Simple.new
    I18n.backend.store_translations(:en, blank: "can't be blank", only: 'English', length: 'at least %{count}', months: %w[Jan])
    I18n.backend.store_translations(:de, only: 'Deutsch', general: 'zu kurz')
  end

  after do
    I18n.config = @config
    I18n.backend = @backend
    I18n.available_locales = @available
    I18n.locale = :en
  end

  def in_admin(&block)
    Padrino::Admin::EnglishFallback.new(->(_env) { block.call }).call({})
  end

  it 'uses English for a missing text, after every key in the current language' do
    texts = -> { [I18n.t(:only), I18n.t(:blank), I18n.t(:length, count: 3), I18n.t(:length, count: 3, default: [:general, 'Text']), I18n.t(:nothing, default: 'Text'), I18n.t(:nothing)] }
    I18n.locale = :de
    before = texts.call
    assert_equal ['Deutsch', "can't be blank", 'at least 3', 'zu kurz', 'Text', 'Translation missing: de.nothing'], in_admin(&texts)
    assert_equal before, texts.call
    assert_match(/missing/, before[1])
    assert_raises(I18n::MissingTranslationData) { in_admin { I18n.t(:nothing, raise: true) } }
  end

  it 'leaves out English for a text that must be in one language' do
    texts = -> { %i[blank only].map { |key| I18n.t(key, locale: :de, default: nil, fallback: false) } }
    assert_equal [nil, 'Deutsch'], in_admin(&texts)
  end

  it 'follows a language set during the request, and keeps to its thread' do
    ready = Queue.new
    go_on = Queue.new
    admin = Thread.new do
      in_admin do
        I18n.locale = :de
        ready << true
        go_on.pop
        [I18n.t(:only), I18n.t(:blank), I18n.with_locale(:fr) { I18n.t(:only) }]
      end
    end
    ready.pop
    assert_match(/missing/, I18n.t(:blank, locale: :de))
    go_on << true
    assert_equal ['Deutsch', "can't be blank", 'English'], admin.value
  end

  it 'puts the settings back after an error, and leaves out English where the project does' do
    assert_raises(RuntimeError) { in_admin { raise 'broken' } }
    assert_same @config, I18n.config
    I18n.available_locales = %i[de]
    I18n.enforce_available_locales = false
    I18n.locale = :de
    assert_match(/missing/, in_admin { I18n.t(:blank) })
  ensure
    I18n.enforce_available_locales = true
  end
end
