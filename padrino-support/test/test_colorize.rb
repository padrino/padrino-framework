require_relative 'helper'

describe 'Padrino::Colorizer' do
  it 'should colorize text correctly' do
    assert_equal "\e[0;9mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :default)
    assert_equal "\e[0;30mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :black)
    assert_equal "\e[0;31mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :red)
    assert_equal "\e[0;32mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :green)
    assert_equal "\e[0;33mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :yellow)
    assert_equal "\e[0;34mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :blue)
    assert_equal "\e[0;35mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :magenta)
    assert_equal "\e[0;36mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :cyan)
    assert_equal "\e[0;37mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :white)
  end

  it 'should be possible to set the mode' do
    assert_equal "\e[1;34mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :blue, :bold)
    assert_equal "\e[0;34mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :blue, :default)
  end

  it 'should use the default mode for nil or an unknown mode' do
    assert_equal "\e[0;31mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :red, nil)
    assert_equal "\e[0;31mHello world\e[0m", Padrino::Colorizer.colorize('Hello world', :red, :blink)
  end

  it 'should accept a color given as a String' do
    assert_equal "\e[0;31mx\e[0m", Padrino::Colorizer.colorize('x', 'red')
  end

  it 'should raise for an unknown color' do
    assert_raises(KeyError) { Padrino::Colorizer.colorize('Hello world', :purple) }
  end

  it 'should accept a frozen string and keep its encoding' do
    text = 'héllo'.freeze
    result = Padrino::Colorizer.colorize(text, :green)
    assert_equal "\e[0;32mhéllo\e[0m", result
    assert_equal Encoding::UTF_8, result.encoding
    assert_equal 'héllo', text
  end
end

describe 'String#colorize' do
  it 'should not define String#colorize or String::Colorizer' do
    refute_respond_to 'Hi', :colorize
    assert_raises(NoMethodError) { 'Hi'.colorize(:red) }
    refute String.const_defined?(:Colorizer, false)
    assert_raises(NameError) { String::Colorizer }
    assert_raises(LoadError) { require 'padrino-support/core_ext/string/colorize' }
  end
end
