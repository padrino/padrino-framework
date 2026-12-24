require_relative 'helper'
require_relative 'fixtures/markup_app/app'
require 'bigdecimal'

describe 'TagHelpers' do
  def app
    MarkupDemo
  end

  describe 'for #tag method' do
    it 'should support tags with no content no attributes' do
      assert_html_has_tag(tag(:br), :br)
    end

    it 'should support tags with no content with attributes' do
      actual_html = tag(:br, style: 'clear:both', class: 'yellow')
      assert_html_has_tag(actual_html, :br, class: 'yellow', style: 'clear:both')
    end

    it 'should support selected attribute by using "selected" if true' do
      actual_html = tag(:option, selected: true)
      # fix nokogiri 1.6.8 on jRuby
      actual_html = content_tag(:select, actual_html)
      assert_html_has_tag(actual_html, 'option', selected: 'selected')
    end

    it 'should support data attributes' do
      actual_html = tag(:a, data: { remote: true, method: 'post' })
      assert_html_has_tag(actual_html, :a, 'data-remote' => 'true', 'data-method' => 'post')
    end

    it 'should support nested attributes' do
      actual_html = tag(:div, data: { dojo: { type: 'dijit.form.TextBox', props: 'readOnly: true' } })
      assert_html_has_tag(actual_html, :div, 'data-dojo-type' => 'dijit.form.TextBox', 'data-dojo-props' => 'readOnly: true')
    end

    it 'should support open tags' do
      actual_html = tag(:p, { class: 'demo' }, true)
      assert_equal '<p class="demo">', actual_html
    end

    it 'should escape html' do
      actual_html = tag(:br, class: 'Example <foo> & "bar"')
      assert_equal '<br class="Example &lt;foo&gt; &amp; &quot;bar&quot;" />', actual_html
    end

    it 'should allow array as attributes' do
      actual_html = tag(:p, class: %i[foo bar])
      assert_html_has_tag(actual_html, 'p.foo.bar')
    end

    it 'should allow array as nested attributes' do
      actual_html = tag(:p, data: { foo: %i[bar baz] })
      assert_html_has_tag(actual_html, 'p', 'data-foo': 'bar baz')
    end

    it 'should build the exact attribute string' do
      assert_equal '<div class="x" />', tag(:div, data: {}, class: 'x')
      assert_equal '<br />', tag(:br, id: nil, hidden: false)
      assert_equal '<input checked="checked" name="a" />', tag(:input, checked: true, 'name' => 'a')
      assert_equal '<a href="/x" data-method="delete" rel="nofollow" data-confirm="Sure?" />',
                   tag(:a, href: '/x', method: :delete, confirm: 'Sure?')
    end

    it 'should not change the options it is given' do
      options = { class: 'btn', method: :delete }
      2.times { assert_equal '<a class="btn" data-method="delete" rel="nofollow" />', tag(:a, options) }
      assert_equal({ class: 'btn', method: :delete }, options)
    end

    it 'should escape the values that need it and leave the others as they are' do
      assert_equal '<input name="user[name]" value="Tom &amp; &lt;Jerry&gt; &quot;TJ&quot;" class="input" />',
                   tag(:input, name: 'user[name]', value: 'Tom & <Jerry> "TJ"', class: 'input')
    end

    it 'should escape a value whose only special character is a quote or an angle bracket' do
      assert_equal '<a title="say &quot;hi&quot;" />', tag(:a, title: 'say "hi"')
      assert_equal '<a title="&lt;b&gt;" />', tag(:a, title: '<b>')
      assert_equal '<a title="a&lt;b" />', tag(:a, title: 'a<b')
      assert_equal '<a title="a&gt;b" />', tag(:a, title: 'a>b')
    end

    it 'should write BigDecimal values in plain decimal notation' do
      {
        '9.99' => '9.99', '-9.99' => '-9.99', '9.50' => '9.5', '10' => '10', '0' => '0',
        '1e20' => '100000000000000000000', '0.0000001' => '0.0000001', '-0.0001' => '-0.0001',
        'NaN' => 'NaN', 'Infinity' => 'Infinity', '-Infinity' => '-Infinity'
      }.each do |given, written|
        assert_equal %(<input value="#{written}" />), tag(:input, value: BigDecimal(given))
      end
      assert_equal '<a data-geo="1.5 -0.25" />', tag(:a, data: { geo: [BigDecimal('1.5'), BigDecimal('-0.25')] })
    end

    it 'should keep the scientific form for a very large or small exponent' do
      assert_equal '<input value="0.1e1000001" />', tag(:input, value: BigDecimal('1e1000000'))
      assert_equal '<input value="0.1e-999999" />', tag(:input, value: BigDecimal('1e-1000000'))
      assert_equal '<input value="0.1e101" />', tag(:input, value: BigDecimal('1e100'))
      assert_equal '<input value="0.1e-101" />', tag(:input, value: BigDecimal('1e-102'))
      assert_equal %(<input value="1#{'0' * 99}" />), tag(:input, value: BigDecimal('1e99'))
      assert_equal %(<input value="0.#{'0' * 100}1" />), tag(:input, value: BigDecimal('1e-101'))
    end

    it 'should write data attributes added to DATA_ATTRIBUTES' do
      Padrino::Helpers::TagHelpers::DATA_ATTRIBUTES.push(:dialog)
      assert_equal '<a data-dialog="true" />', tag(:a, dialog: true)
    ensure
      Padrino::Helpers::TagHelpers::DATA_ATTRIBUTES.delete(:dialog)
    end

    it 'should write Array, Symbol and Integer values' do
      assert_equal '<td class="a &amp; b c" id="cell" colspan="2" />', tag(:td, class: ['a & b', :c], id: :cell, colspan: 2)
    end

    it 'should write the boolean attributes of the HTML standard by name' do
      assert_equal '<details open="open" />', tag(:details, open: true)
      assert_equal '<script async="async" nomodule="nomodule" />', tag(:script, async: true, nomodule: true)
      assert_equal '<video controls="controls" playsinline="playsinline" />', tag(:video, controls: true, playsinline: true)
      assert_equal '<div inert="inert" />', tag(:div, inert: true)
      assert_equal '<input disabled="disabled" />', tag(:input, 'disabled' => true)
      assert_equal '<details />', tag(:details, open: false)
    end

    it 'should keep a String given to a boolean attribute' do
      assert_equal '<div hidden="until-found" />', tag(:div, hidden: 'until-found')
      assert_equal '<div hidden="hidden" />', tag(:div, hidden: true)
      assert_equal '<div />', tag(:div, hidden: false)
      assert_equal '<div hidden="until-found" />', tag(:div, hidden: :'until-found')
      assert_equal '<input disabled="disabled" />', tag(:input, disabled: 1)
    end

    it 'should write popover as empty when true and keep its keyword otherwise' do
      assert_equal '<div popover="" />', tag(:div, popover: true)
      assert_equal '<div popover="manual" />', tag(:div, popover: 'manual')
      assert_equal '<div />', tag(:div, popover: false)
    end

    it 'should write false for aria attributes and the true/false enumerated attributes' do
      assert_equal '<div aria-hidden="false" spellcheck="false" draggable="false" contenteditable="false" />',
                   tag(:div, 'aria-hidden': false, spellcheck: false, draggable: false, contenteditable: false)
      assert_equal '<div aria-expanded="false" aria-current="false" />', tag(:div, 'aria-expanded' => false, 'aria-current': false)
      assert_equal '<div aria-hidden="false" />', tag(:div, aria: { hidden: false })
      assert_equal '<div spellcheck="true" />', tag(:div, spellcheck: true)
      assert_equal '<div />', tag(:div, 'aria-hidden': nil, spellcheck: nil, title: false)
    end

    it 'should drop false for ARIA attributes whose values are not true/false states' do
      assert_equal '<td />', tag(:td, 'aria-label': false, 'aria-describedby': false, 'aria-labelledby' => false)
    end

    it 'should build class from Arrays and Hashes of names' do
      assert_equal '<div class="a b" />', tag(:div, class: ['a', nil, '', 'b'])
      assert_equal '<div class="active" />', tag(:div, class: { active: true, off: false })
      assert_equal '<div class="btn &amp; active" />', tag(:div, class: ['btn &', [{ active: 1, off: nil }], false])
      assert_equal '<div class="x" />', tag(:div, 'class' => { x: true })
      assert_equal '<div id="a" />', tag(:div, class: { off: false }, id: 'a')
      assert_equal '<div />', tag(:div, class: [])
      assert_equal '<p class="on">x</p>', content_tag(:p, 'x', class: { on: true })
    end

    it 'should write data attributes only for the options that ask for them' do
      assert_equal '<a href="/x" class="link" />', tag(:a, href: '/x', class: 'link')
      assert_equal '<a href="/x" data-method="post" rel="nofollow" data-remote="true" data-confirm="Sure &amp; certain?" />',
                   tag(:a, href: '/x', method: :post, remote: true, confirm: 'Sure & certain?')
    end

    it 'should write attribute names with each character a name cannot hold replaced by an underscore' do
      assert_equal '<div ___z="1" />', tag(:div, '"><z' => 1)
      assert_equal '<div a_b="1" c_d="2" />', tag(:div, 'a b' => 1, 'c=d': 2)
      assert_equal '<div a_b_c_d_e_f_g_="h" />', tag(:div, "a\tb\nc'd/e\u0000f<g>" => 'h')
      assert_equal '<input type="text" a_b="1" />', input_tag(:text, 'a b' => 1)
    end

    it 'should write nested attribute names the same way at every depth' do
      assert_equal '<div title-___z="1" />', tag(:div, title: { '"><z' => 1 })
      assert_equal '<div data-a_b="1" />', tag(:div, data: { 'a b' => 1 })
      assert_equal '<div data-x-y_z-q_r="2" />', tag(:div, data: { x: { 'y"z' => { 'q r': 2 } } })
      assert_equal '<div a_b-c="1" />', tag(:div, 'a b' => { c: 1 })
    end

    it 'should replace carriage returns, form feeds, other controls and DEL in attribute names' do
      assert_equal '<div a_b_c_d_e="1" />', tag(:div, "a\rb\fc\x01d\x7Fe" => 1)
    end

    it 'should write a valid attribute name given in another encoding in that encoding' do
      latin = "caf\xE9".dup.force_encoding(Encoding::ISO_8859_1)
      result = tag(:div, latin => 1)
      assert_equal %(<div #{latin}="1" />), result
      assert_equal Encoding::ISO_8859_1, result.encoding
      assert_equal %(<div data-#{latin}="1" />), tag(:div, data: { latin => 1 })
      result = tag(:div, 'données x'.b => 1)
      assert_equal '<div données_x="1" />'.b, result
      assert_equal Encoding::BINARY, result.encoding
    end

    it 'should replace characters a name cannot contain in names given in another ASCII-compatible encoding' do
      name = "a b<\u8868\u30BD".encode(Encoding::Shift_JIS)
      result = tag(:div, name => 1)
      assert_equal %(<div a_b_#{"\u8868\u30BD".encode(Encoding::Shift_JIS)}="1" />), result
      assert_equal Encoding::Shift_JIS, result.encoding
      assert_equal '<div a_b="1" />', tag(:div, 'a b'.b => 1)
      assert_equal '<_!x />', tag('!x'.b)
    end

    it 'should replace bytes that are not valid in a name given in another encoding' do
      result = tag(:div, "a\x81 b".dup.force_encoding(Encoding::Shift_JIS) => 1)
      assert_equal '<div a?_b="1" />', result
      assert_equal '<div caf??="1" />', tag(:div, 'café'.dup.force_encoding(Encoding::US_ASCII) => 1)
    end

    it 'should write a name in UTF-16 or UTF-32 as UTF-8' do
      assert_equal '<div a_b="1" />', tag(:div, 'a b'.encode(Encoding::UTF_16LE) => 1)
      assert_equal "<div data-caf\u00E9=\"1\" />", tag(:div, data: { 'café'.encode(Encoding::UTF_32BE) => 1 })
      assert_equal '<p>c</p>', content_tag('p'.encode(Encoding::UTF_16LE), 'c')
    end

    it 'should write a nested attribute name with bytes that are not valid UTF-8' do
      assert_equal "<div data-a\uFFFDb=\"1\" />", tag(:div, data: { "a\xFFb" => 1 })
    end

    it 'should start a tag name with a letter' do
      assert_equal '<_!-- class="k" />', tag(:'!--', class: 'k')
      assert_equal '<_?x>c</_?x>', content_tag('?x', 'c')
      assert_equal '<_ />', tag('')
      assert_equal '<_1x />', tag(:'1x')
      assert_equal '<my-element />', tag('my-element')
      %w[Ab Zb ab zb].each { |name| assert_equal "<#{name} />", tag(name) }
      ['@b', '[b', '`b', '{b'].each { |name| assert_equal "<_#{name} />", tag(name) }
      assert_equal "<_\u00E9b />", tag("\u00E9b")
    end

    it 'should write a name and a value in the same encoding in that encoding' do
      result = tag(:div, "donn\xC3\xA9es".b => "\xC3\xA9".b)
      assert_equal "<div donn\xC3\xA9es=\"\xC3\xA9\" />".b, result
      assert_equal Encoding::BINARY, result.encoding
      name = "caf\xE9".dup.force_encoding(Encoding::ISO_8859_1)
      value = "\xE9t\xE9".dup.force_encoding(Encoding::ISO_8859_1)
      result = tag(:div, name => value)
      assert_equal %(<div #{name}="#{value}" />), result
      assert_equal Encoding::ISO_8859_1, result.encoding
    end

    it 'should replace bytes that are not valid in an attribute value' do
      assert_equal "<div title=\"a\uFFFDb\" />", tag(:div, title: "a\xFFb")
      result = tag(:div, title: "\x83\x5C\x81".dup.force_encoding(Encoding::Shift_JIS))
      assert_equal %(<div title="#{"\u30BD?".encode(Encoding::Shift_JIS)}" />), result
      assert_equal Encoding::Shift_JIS, result.encoding
    end

    it 'should not use methods of the object that includes the helpers' do
      helper = Class.new do
        include Padrino::Helpers::OutputHelpers
        include Padrino::Helpers::TagHelpers
        include Padrino::Helpers::AssetTagHelpers

        def tag_name(_name)
          'x'
        end

        def tag_attribute_name(_name)
          'y'
        end
      end.new
      assert_equal '<p />', helper.tag(:p)
      assert_equal '<a href="/">Home</a>', helper.link_to('Home', '/')
    end

    it 'should write an empty attribute name as an underscore' do
      assert_equal '<div _="v" />', tag(:div, '' => 'v')
      assert_equal '<div _="v" />', tag(:div, nil => 'v')
      assert_equal '<div _="v">c</div>', content_tag(:div, 'c', '': 'v')
    end

    it 'should write an empty nested attribute name as an underscore' do
      assert_equal '<div data-_="1"></div>', content_tag(:div, '', data: { '' => 1 })
      assert_equal '<div data-_="1" />', tag(:div, data: { nil => 1 })
      assert_equal '<div data-_="1" />', tag(:div, data: { '': 1 })
      assert_equal '<div aria-_="x" />', tag(:div, aria: { '' => 'x' })
      assert_equal '<div hx-_="1" />', tag(:div, hx: { '' => 1 })
      assert_equal '<div data-_-_="1" />', tag(:div, data: { '' => { '' => 1 } })
      assert_equal '<div _-_="1" />', tag(:div, '' => { '' => 1 })
    end

    it 'should replace characters a tag name cannot contain' do
      assert_equal '<p_onclick_x>c</p_onclick_x>', content_tag(:'p onclick=x', 'c')
      assert_equal '<br_x />', tag(:'br/x')
      assert_equal '<my-element data-x="1">c</my-element>', content_tag('my-element', 'c', data: { x: 1 })
    end

    it 'should write an attribute name with bytes that are not valid UTF-8' do
      assert_equal "<div a\uFFFDb=\"1\" />", tag(:div, "a\xFFb" => 1)
    end

    it 'should replace Unicode controls and noncharacters in attribute names' do
      assert_equal '<div a_b_c_d="1" />', tag(:div, "a\u0085b\uFDD0c\u{10FFFF}d" => 1)
    end

    it 'should leave valid attribute names as they are' do
      names = ['class', 'data-foo', 'aria-label', 'xml:lang', '@click', '@click.prevent', ':class', 'x-on:click',
               'x-bind:class', 'hx-on::after-request', 'v-on:click', '#default', ':[key]', '[value]', '(click)',
               '*ngIf', 'données', "\u540D\u524D", "a\u00A0b", 'a&b', '1x']
      names.each do |name|
        assert_equal %(<div #{name}="v" />), tag(:div, name => 'v')
        assert_equal %(<div #{name}="v" />), tag(:div, name.to_sym => 'v')
      end
      assert_equal '<div data-foo-bar="1" aria-label="l" />', tag(:div, data: { foo_bar: 1 }, aria: { label: 'l' })
    end
  end

  describe 'for #content_tag method' do
    it 'should support tags with content as parameter' do
      actual_html = content_tag(:p, 'Demo', class: 'large', id: 'thing')
      assert_html_has_tag(actual_html, 'p.large#thing', content: 'Demo')
    end

    it 'should support tags with content as block' do
      actual_html = content_tag(:p, class: 'large', id: 'star') { 'Demo' }
      assert_html_has_tag(actual_html, 'p.large#star', content: 'Demo')
    end

    it 'should escape non-html-safe content' do
      actual_html = content_tag(:p, class: 'large', id: 'star') { '<>' }
      assert_html_has_tag(actual_html, 'p.large#star')
      assert_match('&lt;&gt;', actual_html)
    end

    it 'should not escape html-safe content' do
      actual_html = content_tag(:p, class: 'large', id: 'star') { '<>' }
      assert_html_has_tag(actual_html, 'p.large#star', content: '<>')
    end

    it 'should write attribute names with each character a name cannot hold replaced by an underscore' do
      assert_equal '<p ___z="1" data-a_b="2">x</p>', content_tag(:p, 'x', '"><z' => 1, data: { 'a b' => 2 })
      assert_equal '<p a_b="1">x</p>', content_tag(:p, 'a"b': 1) { 'x' }
    end

    it 'should write content and attribute values in their encoding' do
      text = "donn\xC3\xA9es".b
      result = content_tag(:div, text, title: text)
      assert_equal %(<div title="#{text}">#{text}</div>), result
      assert_equal Encoding::BINARY, result.encoding
    end

    it 'should convert to a string if the content is not a string' do
      actual_html = content_tag(:p, 97)
      assert_html_has_tag(actual_html, 'p', content: '97')
    end

    it 'should write BigDecimal content in plain decimal notation' do
      assert_equal '<td>9.99</td>', content_tag(:td, BigDecimal('9.99'))
    end

    it 'should write BigDecimal items of a content list in plain decimal notation' do
      assert_equal "<td>9.99\n10\n</td>", content_tag(:td, [BigDecimal('9.99'), BigDecimal('10')])
      assert_equal "<td>10\n</td>", content_tag(:td, [10])
    end

    it 'should write other numbers as they are' do
      assert_equal '<td>10.0</td>', content_tag(:td, 10.0)
      assert_equal '<input value="10.0" size="10" />', tag(:input, value: 10.0, size: 10)
    end

    it 'should support tags with erb' do
      get '/erb/content_tag'
      assert_response_has_tag :p, content: 'Test 1', class: 'test', id: 'test1'
      assert_response_has_tag :p, content: 'Test 2'
      assert_response_has_tag :p, content: 'Test 3'
      assert_response_has_tag :p, content: 'Test 4'
      assert_response_has_tag :p, content: 'one'
      assert_response_has_tag :p, content: 'two'
      assert_response_has_no_tag :p, content: 'failed'
    end

    it 'should support tags with haml' do
      get '/haml/content_tag'
      assert_response_has_tag :p, content: 'Test 1', class: 'test', id: 'test1'
      assert_response_has_tag :p, content: 'Test 2'
      assert_response_has_tag :p, content: 'Test 3', class: 'test', id: 'test3'
      assert_response_has_tag :p, content: 'Test 4'
      assert_response_has_tag :p, content: 'one'
      assert_response_has_tag :p, content: 'two'
      assert_response_has_no_tag :p, content: 'failed'
    end

    it 'should support tags with slim' do
      get '/slim/content_tag'
      assert_response_has_tag :p, content: 'Test 1', class: 'test', id: 'test1'
      assert_response_has_tag :p, content: 'Test 2'
      assert_response_has_tag :p, content: 'Test 3', class: 'test', id: 'test3'
      assert_response_has_tag :p, content: 'Test 4'
      assert_response_has_tag :p, content: 'one'
      assert_response_has_tag :p, content: 'two'
      assert_response_has_no_tag :p, content: 'failed'
    end
  end

  describe 'for #input_tag method' do
    it 'should support field with type' do
      assert_html_has_tag(input_tag(:text), 'input[type=text]')
    end

    it 'should support field with type and options' do
      actual_html = input_tag(:text, class: 'first', id: 'texter')
      assert_html_has_tag(actual_html, 'input.first#texter[type=text]')
    end

    it 'should support checked attribute by using "checked" if true' do
      actual_html = input_tag(:checkbox, checked: true)
      assert_html_has_tag(actual_html, 'input[type=checkbox]', checked: 'checked')
    end

    it 'should remove checked attribute if false' do
      actual_html = input_tag(:checkbox, checked: false)
      assert_html_has_no_tag(actual_html, 'input[type=checkbox][checked=false]')
    end

    it 'should support disabled attribute by using "disabled" if true' do
      actual_html = input_tag(:checkbox, disabled: true)
      assert_html_has_tag(actual_html, 'input[type=checkbox]', disabled: 'disabled')
    end
  end

  describe 'for #class_names method' do
    it 'should join Strings, Symbols and other values' do
      assert_equal 'btn primary 2', class_names('btn', :primary, 2)
    end

    it 'should split Strings on whitespace' do
      assert_equal 'btn btn-lg primary', class_names("  btn\tbtn-lg\n", ' primary ')
    end

    it 'should split Strings only on ASCII whitespace' do
      assert_equal "a\u00a0b c\u3000d", class_names("a\u00a0b", "c\u3000d")
    end

    it 'should split and dedupe Hash keys as other values' do
      assert_equal 'a b x y', class_names('a', { 'a b' => true, %w[x y] => true })
    end

    it 'should keep the Hash keys whose values are truthy' do
      assert_equal 'active is-big a b', class_names(active: true, disabled: false, open: nil, 'is-big' => 1, 'a b' => 'yes')
    end

    it 'should flatten nested Arrays and the Hashes in them' do
      assert_equal 'card card--wide shadow selected', class_names(['card', ['card--wide', [:shadow, { selected: true, off: false }]]])
    end

    it 'should keep each name once, where it first appears' do
      assert_equal 'b a c', class_names('b a', :a, %w[b c], { c: true }, 'a b')
    end

    it 'should leave out nil, false and blank values' do
      assert_equal 'x', class_names(nil, 'x', false)
      assert_equal '', class_names(nil, false, '', " \t ", [], {}, [nil, false], { nil => true, '' => true })
      assert_equal '', class_names
    end

    it 'should return a String that is not marked html_safe and leave its arguments alone' do
      buffer = 'btn <b>'.html_safe
      names = ['a b', { 'c' => true }]
      result = class_names(buffer, names)
      assert_equal 'btn <b> a b c', result
      assert_instance_of String, result
      refute result.html_safe?
      assert_equal 'btn <b>', buffer
      assert_equal ['a b', { 'c' => true }], names
    end

    it 'should be escaped when written into a class attribute' do
      assert_equal '<div class="say&quot;hi &lt;b&gt;&amp;">x</div>',
                   content_tag(:div, 'x', class: class_names('say"hi', { '<b>&' => true }))
      assert_equal '<hr class="a&quot; b" />', tag(:hr, class: class_names('a"', :b, 'a"'))
    end
  end

  describe 'for #csp_nonce method' do
    def app
      Rack::Lint.new(@app)
    end

    def nonces(html)
      html.scan(/ nonce="([^"]*)"/).flatten
    end

    it 'should return one nonce for the whole request and write it for nonce: true' do
      mock_app do
        before { response['Content-Security-Policy'] = "script-src 'self' 'nonce-#{csp_nonce}'" }
        get '/' do
          [
            csp_nonce,
            javascript_include_tag('app', nonce: true),
            stylesheet_link_tag('site', nonce: true),
            javascript_importmap_tag('app', imports: { 'app' => '/app.js' }, preload: true, nonce: true),
            preload_link_tag('app.js', nonce: true),
            content_tag(:script, 'start()', nonce: true),
            content_tag(:style, 'p { color: red }', nonce: true),
            tag(:link, rel: 'stylesheet', href: '/x.css', 'nonce' => true),
            csp_nonce
          ].join("\n")
        end
      end
      get '/'
      lines = body.split("\n")
      nonce = lines.first
      assert_equal 16, nonce.unpack1('m0').bytesize
      assert_equal "script-src 'self' 'nonce-#{nonce}'", last_response.headers['Content-Security-Policy']
      assert_equal nonce, lines.last
      assert_equal [nonce] * 9, nonces(body)
      assert_equal %(<script nonce="#{nonce}">start()</script>), lines[5]
    end

    it 'should return a new nonce on each request' do
      mock_app do
        get('/') { content_tag(:script, 'start()', nonce: true) }
      end
      get '/'
      first = nonces(body)
      get '/'
      second = nonces(body)
      assert_equal 1, first.size
      assert_equal 1, second.size
      refute_equal first, second
    end

    it 'should keep a given nonce and write none for false or nil' do
      mock_app do
        get '/' do
          [
            content_tag(:script, 'a()', nonce: true),
            javascript_include_tag('/given.js', nonce: 'r4nd"om'),
            stylesheet_link_tag('/off.css', nonce: false),
            content_tag(:script, 'b()', nonce: nil)
          ].join("\n")
        end
      end
      get '/'
      lines = body.split("\n")
      assert_equal 1, nonces(lines[0]).size
      refute_equal 'true', nonces(lines[0]).first
      assert_equal '<script src="/given.js" nonce="r4nd&quot;om"></script>', lines[1]
      assert_equal '<link href="/off.css" rel="stylesheet" />', lines[2]
      assert_equal '<script>b()</script>', lines[3]
    end

    it 'should put the nonce on other tags given nonce: true, since it is a global attribute' do
      mock_app do
        get('/') { csp_nonce + tag(:div, nonce: true) }
      end
      get '/'
      nonce = body[0, 24]
      assert_equal %(#{nonce}<div nonce="#{nonce}" />), body
    end

    it 'should share the nonce with an app the request is forwarded to' do
      inner = Sinatra.new(Sinatra::Base) do
        register Padrino::Helpers
        get('/') { content_tag(:script, 'start()', nonce: true) }
      end
      outer = Sinatra.new(Sinatra::Base) do
        register Padrino::Helpers
        before { response['Content-Security-Policy'] = "script-src 'nonce-#{csp_nonce}'" }
        get('/') { forward }
      end
      @app = Rack::Builder.new do
        use outer
        run inner
      end
      get '/'
      assert_equal "script-src 'nonce-#{nonces(body).first}'", last_response.headers['Content-Security-Policy']
      assert_equal 1, nonces(body).size
    end

    it 'should return nil for an application instance outside a request' do
      mock_app {}
      instance = @app.new!
      assert_nil instance.csp_nonce
      assert_equal '<script>start()</script>', instance.content_tag(:script, 'start()', nonce: true)
    end

    it 'should return nil outside a request and write no nonce for nonce: true' do
      helpers = Class.new { include Padrino::Helpers }.new
      assert_nil helpers.csp_nonce
      assert_equal '<script>start()</script>', helpers.content_tag(:script, 'start()', nonce: true)
      assert_equal '<script src="/app.js"></script>', helpers.javascript_include_tag('/app.js', nonce: true)
      assert_equal '<link href="/site.css" rel="stylesheet" />', helpers.stylesheet_link_tag('/site.css', nonce: true)
    end
  end

  describe 'for what tags are built from' do
    it 'should keep single quotes unescaped when escaping attribute values with other HTML characters' do
      assert_equal %(<input type="text" value="O'Brien &amp; &quot;Co&quot; &lt;1&gt;" />),
                   input_tag(:text, value: %(O'Brien & "Co" <1>))
      assert_equal %(<div title="a &amp; b">O&#39;Brien &amp; Co</div>),
                   content_tag(:div, "O'Brien & Co", title: 'a & b')
    end

    it 'should write what a String of a class of its own gives as text' do
      loud = Class.new(String) { def to_s; upcase; end }
      assert_equal '<a title="ABC" />', tag(:a, title: loud.new('abc'))
      assert_equal '<b>ABC</b>', content_tag(:b, loud.new('abc'))
      lines = Class.new(String) { def each; yield 'x'; end }
      assert_equal '<b>a &amp; b</b>', content_tag(:b, lines.new('a & b'))
    end

    it 'should write content whose to_s gives nil or a symbol' do
      nothing = Class.new { def to_s; nil; end }.new
      assert_equal '<b></b>', content_tag(:b, nothing)
      assert_equal "<ul>a\n\n</ul>", content_tag(:ul, ['a', nothing])
      assert_equal '<b>a&lt;b</b>', content_tag(:b, Class.new { def to_s; :'a<b'; end }.new)
      assert_equal '<b>&lt;i&gt;</b>', content_tag(:b, Class.new { def html_safe?; true; end; def to_s; '<i>'; end }.new)
    end

    it 'should call the methods an app can override' do
      seen = []
      custom = Class.new do
        include Padrino::Helpers
        define_method(:parse_data_options) { |t, o| seen << :parse_data_options; super(t, o) }
        define_method(:tag_attributes) { |o| seen << :tag_attributes; super(o) }
        define_method(:nested_values) { |a, h| seen << :nested_values; super(a, h) }
        define_method(:escape_value) { |v| seen << :escape_value; super(v) }
      end.new
      assert_equal '<div data-k="1&amp;2">ok</div>', custom.content_tag(:div, 'ok', data: { k: '1&2' })
      assert_equal %i[parse_data_options tag_attributes nested_values escape_value], seen
    end

    it 'should handle SafeBuffer subclasses, html_safe attributes, nil/false content, and custom each content' do
      sub_class = Class.new(Padrino::SafeBuffer)
      assert_equal '<div title="&quot;a&quot; &amp; \'b\'"><b>hi</b></div>',
                   content_tag(:div, sub_class.new('<b>hi</b>'), title: '"a" & \'b\''.html_safe)
      assert_equal '<p></p>', content_tag(:p, nil)
      assert_equal '<p>false</p>', content_tag(:p, false)
      enumerable = Class.new { def each; yield 'a & b'; yield '<i>c</i>'.html_safe; end }.new
      assert_equal "<ul>a &amp; b\n<i>c</i>\n</ul>", content_tag(:ul, enumerable)
    end
  end
end
