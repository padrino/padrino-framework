require_relative 'helper'
require 'securerandom'

describe 'A template named .plain' do
  let(:sons) { "O'Brien & <i>Sons</i>" }
  let(:escaped) { 'O&#39;Brien &amp; &lt;i&gt;Sons&lt;/i&gt;' }

  before do
    # Templates are cached by path, and Ruby 2.7 can give a removed folder's name again.
    @tmp = Dir.mktmpdir(SecureRandom.hex)
    views = File.join(@tmp, 'views')
    locals = { name: sons }
    mock_app do
      register Padrino::Mailer
      set :views, views
      set :delivery_method, :test
      set :reload_templates, false
      set :mailer_defaults, from: 'app@padrino.com', to: 'you@padrino.com', locals: locals
    end
    Mail::TestMailer.deliveries.clear
  end

  after { FileUtils.rm_rf(@tmp) }

  def view(path, content = '<%= name %>')
    file = File.join(@tmp, 'views', 'mailers', path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, content)
  end

  # What the text and the HTML of an email read when it's received, by type.
  def received(attributes = {}, &block)
    email = Mail.new(@app.email(attributes, &block).encoded)
    parts = email.multipart? ? email.parts.reject(&:attachment?) : [email]
    parts.to_h { |part| [part.mime_type, part.decoded.strip] }
  end

  it 'should give its values as they are in a plain text email or part' do
    view 'hello.plain.erb'
    view 'hello.html.erb'
    text = { 'text/plain' => sons }
    both = { 'text/plain' => sons, 'text/html' => escaped }
    locals = { name: sons }

    assert_equal(text, received { render 'hello' })
    assert_equal(text, received { render 'hello.plain' })
    assert_equal(text, received { render :erb, :'hello.plain' })
    assert_equal text, received(render: 'hello')
    assert_equal({ 'text/html' => escaped }, received(render: 'hello', content_type: :html))
    [:plain, 'text/plain', 'TEXT/PLAIN; charset=UTF-8'].each { |type| assert_equal(text, received { content_type type; render 'hello' }) }
    assert_equal(both, received { provides :plain, :html; render 'hello' })
    assert_equal(both, received { text_part { locals locals; render 'hello' }; html_part { locals locals; render 'hello' } })
    assert_equal(both, received { %i[plain html].each { |type| part(content_type: type) { |part| part.send(:render, 'hello', {}, locals) } } })
  end

  it 'should give them in text that the template renders itself, from a mailer or with the engine as a String' do
    inner = "'Dear <' + '%= name %' + '>'"
    view 'sample/hello.plain.erb', "<%= render :erb, #{inner}, layout: false %>"
    view 'hello.plain.erb', "<%= render 'erb', #{inner}, layout: false %>"
    @app.mailer(:sample) { email(:hello) { render 'hello' } }
    @app.deliver(:sample, :hello)
    assert_equal "Dear #{sons}", Mail::TestMailer.deliveries.last.body.to_s
    assert_equal({ 'text/plain' => "Dear #{sons}" }, received { render 'hello' })
  end

  it 'should give them with a file, attached before or after' do
    view 'hello.plain.erb'
    file = { filename: 'a.csv', content: 'file' }
    assert_equal({ 'text/plain' => sons }, received { render 'hello'; add_file file.dup })
    assert_equal({ 'text/plain' => sons }, received { add_file file.dup; render 'hello' })
  end

  it 'should give them with a locale in its name, on either side' do
    view 'hello.en.plain.erb'
    view 'bye.plain.en.erb'
    assert_equal({ 'text/plain' => sons }, received { render 'hello' })
    assert_equal({ 'text/plain' => sons }, received { render 'bye' })
  end

  it 'should take what it renders as the same text, but for a file that is HTML' do
    view 'hello.plain.erb', [
      "<%= partial 'one', locals: { name: name } %>",
      '<% content_for(:footer) do %>for <%= name %><% end %><%= yield_content :footer %>',
      "<%= erb '<%= name %' + '>', layout: false, locals: { name: name } %>",
      "<%= partial 'card.html', locals: { name: name } %>"
    ].join(' | ')
    view '_one.erb', "one <%= partial 'two', collection: [name] %>"
    view '_two.erb', 'two <%= two %>'
    view '_card.html.erb'
    view 'layouts/letter.erb', 'Dear <%= name %> | <%= yield %>'
    text = "Dear #{sons} | one two #{sons} | for #{sons} | #{sons} | #{escaped}"
    assert_equal({ 'text/plain' => text }, received { render 'hello', layout: 'letter' })
  end

  it 'should leave helpers and strings escaped by hand as they are' do
    view 'hello.plain.erb', '<%= link_to name, "/" %> <%= h name %> <%= name.html_safe %> <%= nil %><%= 1 %>'
    assert_equal({ 'text/plain' => %(<a href="/">#{escaped}</a> #{escaped} #{sons} 1) }, received { render 'hello' })
  end

  it 'should be escaped in anything else than plain text' do
    view 'hello.plain.erb'
    file = { filename: 'a.csv', content: 'file' }
    html = { 'text/html' => escaped }
    locals = { name: sons }
    assert_equal(html, received { content_type :html; render 'hello' })
    assert_equal(html, received { content_type :html; render 'hello'; add_file file.dup })
    assert_equal(html, received(content_type: :html) { render 'hello' })
    assert_equal(html, received { html_part { locals locals; render 'hello' } })
    assert_equal(html, received { html_part { locals locals; render 'hello.plain' } })
    assert_equal({ 'text/csv' => escaped }, received { content_type 'text/csv'; render 'hello' })
  end

  it 'should be escaped in a template that is not plain text' do
    view 'card.erb', "<p><%= partial 'sign', locals: { name: name } %></p>"
    view '_sign.plain.erb'
    view 'layouts/letter.plain.erb', '<%= name %> <%= yield %>'
    assert_equal({ 'text/plain' => "#{escaped} <p>#{escaped}</p>" }, received { render 'card', layout: 'letter' })
    html = received { html_part erb("<p><%= partial 'sign', locals: { name: name } %></p>") }['text/html']
    assert_equal "<p>#{escaped}</p>", html
  end

  it 'should be escaped as text when a template of the HTML part shows it' do
    view 'hello.plain.erb'
    view 'page.html.erb', '<pre><%= text %></pre>'
    email = received { text = render('hello'); html_part { render 'page', {}, text: text } }
    assert_equal({ 'text/plain' => sons, 'text/html' => "<pre>#{escaped}</pre>" }, email)
    view '_sign.plain.erb'
    locals = { name: sons }
    email = received do
      text = partial('sign', locals: locals)
      content_type :html
      render 'page', {}, text: text
    end
    assert_equal({ 'text/html' => "<pre>#{escaped}</pre>" }, email)
  end

  it 'should be escaped after another one raised an error' do
    view 'broken.plain.erb', '<% raise ArgumentError, "broken" %>'
    view '_broken.plain.erb', '<% raise ArgumentError, "broken" %>'
    view 'hello.plain.erb'
    %i[render partial].each do |method|
      error = nil
      email = received do
        begin
          send(method, 'broken')
        rescue ArgumentError => e
          error = e.message
        end
        content_type :html
        render 'hello'
      end
      assert_equal 'broken', error
      assert_equal({ 'text/html' => escaped }, email)
    end
  end

  it 'should be the only kind that is not escaped' do
    view 'hello.erb'
    view 'welcome.html.erb'
    view 'plain.erb'
    view 'folder.plain.d/hello.erb'
    view 'letter.plain.haml', "= partial 'sign', locals: { name: name }"
    view '_sign.erb'
    ['plain', 'folder.plain.d/hello', 'letter'].each { |name| assert_equal({ 'text/plain' => escaped }, received { render name }, name) }
    assert_equal({ 'text/plain' => escaped }, received { render 'hello' })
    assert_equal({ 'text/plain' => escaped }, received { content_type :plain; render 'hello' })
    assert_equal({ 'text/plain' => escaped }, received { content_type :plain; render 'welcome.html' })
    assert_equal({ 'text/plain' => escaped }, received { content_type :plain; body erb('<%= name %>') })
    assert_equal({ 'text/plain' => escaped, 'text/html' => escaped }, received { provides :plain, :html; render 'hello' })
  end

  it 'should be escaped in a file named .html too, and in what Haml or Slim renders' do
    %w[one.plain.html.erb two.html.plain.erb three.plain.htm.erb].each do |file|
      view file
      assert_equal({ 'text/plain' => escaped }, received { render :erb, file.delete_suffix('.erb').to_sym }, file)
    end
    view 'hello.plain.erb', "<%= name %> <%= partial 'card', locals: { name: name } %><%= name %>"
    view '_card.haml', "= name\n= partial 'sign', locals: { name: name }"
    view '_sign.erb'
    assert_equal([sons, escaped, escaped, sons], received { render 'hello' }['text/plain'].split(/\n| (?=O&)/))
  end

  it 'should share a layout and partials with the HTML, whichever comes first and in any thread' do
    %w[text_first html_first].each do |name|
      view "#{name}.plain.erb", "<%= partial '#{name}_name', locals: { name: name } %>"
      view "#{name}.html.erb", "<%= partial '#{name}_name', locals: { name: name } %>"
      view "_#{name}_name.erb"
      view "layouts/#{name}_frame.erb", '<%= name %>: <%= yield %>'
    end
    text = { 'text/plain' => "#{sons}: #{sons}" }
    html = { 'text/html' => "#{escaped}: #{escaped}" }
    render_text = -> { received { render 'text_first', layout: 'text_first_frame' } }
    render_html = -> { received { content_type :html; render 'text_first', layout: 'text_first_frame' } }
    assert_equal [text, html, text], [render_text, render_html, render_text].map(&:call)

    render_text = -> { received { render 'html_first', layout: 'html_first_frame' } }
    render_html = -> { received { content_type :html; render 'html_first', layout: 'html_first_frame' } }
    assert_equal [html, text, html], [render_html, render_text, render_html].map(&:call)

    threads = Array.new(8) { |i| Thread.new { Array.new(20) { i.even? ? render_text.call : render_html.call }.uniq } }
    assert_equal [[text], [html]] * 4, threads.map(&:value)
  end
end
