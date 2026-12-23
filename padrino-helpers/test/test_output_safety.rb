require_relative 'helper'
require 'open3'
require 'set'
require 'tmpdir'

describe 'SafeBuffer' do
  # Runs script in a new process and returns the last line it prints (the Gemfile may print first) and its stderr.
  def run_script(script)
    Dir.mktmpdir do |dir|
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: dir)
      assert status.success?, err
      [out.lines.last, err]
    end
  end

  it 'should not define or autoload the top-level SafeBuffer constant' do
    out, err = run_script(<<~RUBY)
      require 'padrino-helpers'
      raised = begin
        ::SafeBuffer
        false
      rescue NameError
        true
      end
      print [Object.const_defined?(:SafeBuffer, false), Object.autoload?(:SafeBuffer), raised, Padrino::SafeBuffer.new('a').html_safe?].inspect
    RUBY
    assert_equal [false, nil, true, true].inspect, out
    refute_includes err, 'SafeBuffer'
  end

  it 'should render erb, haml and slim templates with helpers without top-level SafeBuffer' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-core'
      require 'padrino-helpers'
      app = Sinatra.new(Padrino::Application) do
        register Padrino::Helpers
        get('/erb') { render :erb, '<%= "<b>" %><% form_tag("/") do %><%= text_field_tag :q %><% end %>' }
        get('/haml') { render :haml, "= '<b>'\n= form_tag('/') do\n  = text_field_tag :q" }
        get('/slim') { render :slim, "= '<b>'\n= form_tag('/') do\n  = text_field_tag :q" }
        get('/helpers') { content_tag(:p, 'ok') + 'x'.html_safe + link_to('a', '/') }
      end
      request = Rack::MockRequest.new(app)
      bodies = %w[erb haml slim helpers].map { |path| request.get("/#{path}").body }
      abort bodies.inspect unless bodies.first(3).all? { |body| body.include?('&lt;b&gt;') && body.include?('<form') }
      print Object.const_defined?(:SafeBuffer, false)
    RUBY
    refute_includes err, 'SafeBuffer'
    assert_equal 'false', out
  end

  it 'should render erb with the stdlib ERB engine without top-level SafeBuffer' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-core'
      require 'padrino-helpers'
      require 'padrino/rendering/erb_template'
      abort Tilt[:erb].name unless Tilt[:erb] == Padrino::Rendering::ERBTemplate
      app = Sinatra.new(Padrino::Application) do
        register Padrino::Helpers
        get('/erb') { render :erb, '<%= "<b>" %><% form_tag("/") do %><%= text_field_tag :q %><% end %>' }
      end
      body = Rack::MockRequest.new(app).get('/erb').body
      abort body unless body.include?('&lt;b&gt;') && body.include?('<form')
      print Object.const_defined?(:SafeBuffer, false)
    RUBY
    refute_includes err, 'SafeBuffer'
    assert_equal 'false', out
  end

  it 'should set Padrino::SafeBuffer to ActiveSupport::SafeBuffer without defining top-level SafeBuffer' do
    out, err = run_script(<<~RUBY)
      begin
        require 'active_support/core_ext/string/output_safety'
      rescue LoadError
        print 'no activesupport'
        exit
      end
      require 'padrino-helpers'
      print [Padrino::SafeBuffer.equal?(ActiveSupport::SafeBuffer), Object.const_defined?(:SafeBuffer, false), Object.autoload?(:SafeBuffer)].inspect
    RUBY
    skip 'activesupport is not in the bundle' if out == 'no activesupport'
    assert_equal [true, false, nil].inspect, out
    refute_includes err, 'SafeBuffer'
  end

  it 'should leave a pre-existing top-level SafeBuffer untouched' do
    out, err = run_script(<<~RUBY)
      class SafeBuffer; end
      custom = SafeBuffer
      require 'padrino-helpers'
      print SafeBuffer.equal?(custom) && !SafeBuffer.equal?(Padrino::SafeBuffer)
    RUBY
    assert_equal 'true', out
    refute_includes err, 'SafeBuffer'
  end
end

describe 'Padrino::SafeBuffer mutations' do
  it 'should escape plain strings passed to insert' do
    buffer = Padrino::SafeBuffer.new('<p></p>')
    buffer.insert(3, '<b>x</b>')
    assert_equal '<p>&lt;b&gt;x&lt;/b&gt;</p>', buffer
    assert_predicate buffer, :html_safe?

    safe = Padrino::SafeBuffer.new('<p></p>')
    safe.insert(3, Padrino::SafeBuffer.new('<b>x</b>'))
    assert_equal '<p><b>x</b></p>', safe
    assert_predicate safe, :html_safe?
  end

  it 'should escape plain strings passed to []=' do
    buffer = Padrino::SafeBuffer.new('<p>X</p>')
    buffer['X'] = '<b>x</b>'
    assert_equal '<p>&lt;b&gt;x&lt;/b&gt;</p>', buffer
    assert_predicate buffer, :html_safe?

    indexed = Padrino::SafeBuffer.new('<p>X</p>')
    indexed[3, 1] = '<i>y</i>'
    assert_equal '<p>&lt;i&gt;y&lt;/i&gt;</p>', indexed
    assert_predicate indexed, :html_safe?

    safe = Padrino::SafeBuffer.new('<p>X</p>')
    safe['X'] = Padrino::SafeBuffer.new('<b>x</b>')
    assert_equal '<p><b>x</b></p>', safe
    assert_predicate safe, :html_safe?
  end

  it 'should escape plain strings passed to replace' do
    buffer = Padrino::SafeBuffer.new('<p></p>')
    buffer.replace('<b>x</b>')
    assert_equal '&lt;b&gt;x&lt;/b&gt;', buffer
    assert_predicate buffer, :html_safe?

    safe = Padrino::SafeBuffer.new('<p></p>')
    safe.replace(Padrino::SafeBuffer.new('<b>x</b>'))
    assert_equal '<b>x</b>', safe
    assert_predicate safe, :html_safe?
  end

  it 'should clear html_safe? on setbyte' do
    buffer = Padrino::SafeBuffer.new('<p>X</p>')
    buffer.setbyte(3, 60)
    assert_equal '<p><</p>', buffer
    refute_predicate buffer, :html_safe?
  end

  it 'should clear html_safe? on bytesplice' do
    skip 'String#bytesplice not defined' unless String.method_defined?(:bytesplice)

    buffer = Padrino::SafeBuffer.new('<p>X</p>')
    buffer.bytesplice(3, 1, '<b>x</b>')
    refute_predicate buffer, :html_safe?
  end

  it 'should clear html_safe? on append_as_bytes' do
    skip 'String#append_as_bytes not defined' unless String.method_defined?(:append_as_bytes)

    buffer = Padrino::SafeBuffer.new('<p>')
    buffer.append_as_bytes('<b>x</b>', 33)
    assert_equal '<p><b>x</b>!', buffer
    refute_predicate buffer, :html_safe?
  end

  it 'should clear html_safe? for delete_prefix, delete_suffix, scrub, unicode_normalize and encode' do
    refute_predicate Padrino::SafeBuffer.new('<a>').delete_prefix('<'), :html_safe?
    refute_predicate Padrino::SafeBuffer.new('<a>').delete_suffix('>'), :html_safe?
    refute_predicate Padrino::SafeBuffer.new('<a>').scrub, :html_safe?
    refute_predicate Padrino::SafeBuffer.new('<a>').unicode_normalize, :html_safe?
    refute_predicate Padrino::SafeBuffer.new('<a>').encode('UTF-8', invalid: :replace), :html_safe?

    buf1 = Padrino::SafeBuffer.new('<a>')
    buf1.delete_prefix!('<')
    refute_predicate buf1, :html_safe?

    buf2 = Padrino::SafeBuffer.new('<a>')
    buf2.delete_suffix!('>')
    refute_predicate buf2, :html_safe?

    buf3 = Padrino::SafeBuffer.new('<a>')
    buf3.scrub!
    refute_predicate buf3, :html_safe?

    buf4 = Padrino::SafeBuffer.new('<a>')
    buf4.unicode_normalize!
    refute_predicate buf4, :html_safe?

    buf5 = Padrino::SafeBuffer.new('<a>')
    buf5.encode!('UTF-8', invalid: :replace)
    refute_predicate buf5, :html_safe?
  end

  it 'should interpolate Time, Struct, Range, Set and nil as single arguments in SafeBuffer#%' do
    time = Time.utc(2026, 1, 2, 3, 4, 5)
    assert_equal "Now: #{time}", Padrino::SafeBuffer.new('Now: %s') % time

    item = Struct.new(:a, :b).new('<b>', 'c')
    assert_equal "Item: #{CGI.escapeHTML(item.to_s)}", Padrino::SafeBuffer.new('Item: %s') % item

    assert_equal 'Range: 1..3', Padrino::SafeBuffer.new('Range: %s') % (1..3)
    assert_equal "Set: #{CGI.escapeHTML(Set['<b>'].to_s)}", Padrino::SafeBuffer.new('Set: %s') % Set['<b>']
    assert_equal 'Nil: ', Padrino::SafeBuffer.new('Nil: %s') % nil
    # rubocop:disable Style/FormatString
    assert_equal 'Pair: &lt;b&gt; &amp;', Padrino::SafeBuffer.new('Pair: %s %s') % ['<b>', '&']
    assert_equal 'Named: &lt;b&gt;', Padrino::SafeBuffer.new('Named: %{x}') % { x: '<b>' }
    # rubocop:enable Style/FormatString
  end
end
