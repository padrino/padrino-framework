require_relative 'helper'
require 'date'
require 'i18n'

describe 'date and time formats of the locales' do
  before do
    @backend = I18n.backend
    I18n.backend = I18n::Backend::Simple.new
    I18n.backend.load_translations(Dir["#{__dir__}/../lib/padrino-support/locale/*.yml"])
    # I18n keeps the list of locales when its backend changes.
    I18n.config.clear_available_locales_set
  end

  after do
    I18n.backend = @backend
    I18n.config.clear_available_locales_set
  end

  it 'should show the day in every language' do
    locales = I18n.backend.available_locales
    refute_empty locales
    locales.product(%i[default short long]).each do |locale, format|
      # The same weekday in the same month, so only the day differs.
      dates = [9, 16].map { |day| I18n.backend.localize(locale, Date.new(2026, 3, day), format) }
      times = [9, 16].map { |day| I18n.backend.localize(locale, Time.utc(2026, 3, day), format) }
      refute_equal(*dates, "#{locale} date, #{format}")
      refute_equal(*times, "#{locale} time, #{format}")
    end
  end

  it 'should show the month once in long Chinese dates' do
    assert_equal '2026年3月09日', I18n.backend.localize(:zh_cn, Date.new(2026, 3, 9), :long)
  end
end
