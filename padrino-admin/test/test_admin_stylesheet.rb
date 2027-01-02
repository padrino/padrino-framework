require_relative 'helper'

describe 'The style sheet of the new admin' do
  before do
    @folder = File.expand_path('../lib/padrino-admin/generators/templates/v2/assets/stylesheets', __dir__)
    @bootstrap, @application = %w[bootstrap.min application].map { |name| File.read("#{@folder}/#{name}.css", encoding: 'UTF-8') }
  end

  it 'should have both themes in one value for every colour that Bootstrap changes in the dark one' do
    dark = @bootstrap[/\[data-bs-theme=dark\]\{([^}]*)\}/, 1].scan(/(--bs-[\w-]+):/).flatten.uniq
    refute_empty dark
    parts, colors = dark.partition { |name| name.end_with?('-rgb') }
    both = @application.scan(/^ *:root \{([^}]*)\}/).join
    assert_empty(colors.reject { |name| both.include?("#{name}:") })
    # A value of three numbers can't hold two colours, so the dark ones are there for the choice and for the system.
    chosen, system = [/^ +\[data-bs-theme="dark"\] \{([^}]*)\}/, /:root:not\(\[data-bs-theme\]\) \{([^}]*)\}/].map { |rule| @application[rule, 1].scan(/(--[\w-]+): *([^;]+);/).to_h }
    assert_equal chosen, system
    assert_empty parts - chosen.keys
  end

  it "should leave Bootstrap's colours to a browser without light-dark()" do
    others = @application.sub(/^@supports \(color: light-dark\(#000, #fff\)\) \{\n.*?^\}/m, '')
    assert_empty others.scan(/--[\w-]+: *[^;]*(?:light-dark|color-mix)\([^;]*;/), 'a variable with a value it does not know is empty where it is used'
  end

  it 'should have images only from files that come with it, which a policy without data: allows' do
    images = @application.scan(/url\(["']?([^"')]+)/).flatten.uniq
    refute_empty images
    images.each { |image| assert_path_exists File.expand_path(image, @folder) }
  end

  it 'should keep apart the parts of a link or a button that it puts side by side for a finger' do
    rules = @application[/^@media \(pointer: coarse\).*?^\}/m].scan(/\{[^{}]*display: (?:inline-)?flex;[^{}]*\}/)
    refute_empty rules
    assert_empty rules.grep_v(/ gap: /), 'the space between two parts is not shown there'
  end

  it 'should give fields a border of at least 3:1 against the card in both themes' do
    luminance = lambda do |color|
      digits = color.length == 3 ? color.gsub(/./) { |digit| digit * 2 } : color
      digits.scan(/../).map { |part| part.hex / 255.0 }.zip([0.2126, 0.7152, 0.0722]).sum do |part, weight|
        weight * (part <= 0.03928 ? part / 12.92 : ((part + 0.055) / 1.055)**2.4)
      end
    end
    border, card = %w[--admin-field --bs-body-bg].map { |name| @application.match(/#{name}: light-dark\(#(\h+), #(\h+)\)/).captures.map(&luminance) }
    border.zip(card).each { |pair| assert_operator (pair.max + 0.05) / (pair.min + 0.05), :>=, 3 }
  end
end
