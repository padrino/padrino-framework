require_relative 'helper'
require 'open3'
require 'securerandom'

describe 'Message settings' do
  before do
    # Templates are cached by path, and Ruby 2.7 can give a removed folder's name again.
    @tmp = Dir.mktmpdir(SecureRandom.hex)
    Mail::TestMailer.deliveries.clear
  end

  after { FileUtils.rm_rf(@tmp) }

  def view(path, content)
    file = File.join(@tmp, 'views', 'mailers', path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, content)
  end

  def mail_app(settings = {})
    views = File.join(@tmp, 'views')
    mock_app do
      register Padrino::Mailer
      set :views, views
      set :delivery_method, :test
      settings.each { |name, value| set name, value }
    end
  end

  # Defines a mailer with one message on the current app and delivers it.
  def deliver(defaults = nil, &block)
    @app.mailer(:sample) do
      defaults(defaults) if defaults
      email(:hello) do
        from 'message@padrino.com'
        to   'you@padrino.com'
        instance_eval(&block) if block
      end
    end
    @app.deliver(:sample, :hello)
  end

  # The type of an email as it's received, and the type and content of each of its parts.
  def received(email)
    email = Mail.new(email.encoded)
    [email.mime_type, *email.parts.map { |part| [part.mime_type, part.decoded] }]
  end

  it 'should keep the content type of the body when files are attached' do
    view 'hello.erb', '<b>café</b>'
    mail_app
    add = proc { add_file filename: 'a.csv', content: 'file' }
    emails = [
      deliver { content_type :html; body '<b>café</b>'; instance_eval(&add) },
      deliver { content_type 'text/html; charset=UTF-8'; render '/hello'; instance_eval(&add); instance_eval(&add) },
      deliver(content_type: :html) { render '/hello'; instance_eval(&add) },
      @app.email(to: 'you@padrino.com', from: 'app@padrino.com', content_type: :html, body: '<b>café</b>', add_file: { filename: 'a.csv', content: 'file' }),
      Mail.new { body '<b>café</b>'; content_type 'text/html'; instance_eval(&add) }
    ]
    emails.each { |email| assert_equal ['multipart/mixed', ['text/html', '<b>café</b>'], ['text/csv', 'file']], received(email).uniq }

    latin = deliver { content_type 'text/html; charset=UTF-8'; self.charset = 'iso-8859-1'; body 'café'.encode('iso-8859-1'); instance_eval(&add) }
    assert_equal ['text/html', 'café'], received(latin)[1]
    plain = deliver { body 'a < b'; instance_eval(&add) }
    assert_equal ['multipart/mixed', ['text/plain', 'a < b'], ['text/csv', 'file']], received(plain)
  end

  it 'should let an email block set another type than the default of the app, or add files' do
    [{ content_type: :html }, { 'content_type' => 'html' }, Sinatra::IndifferentHash[content_type: :html]].each do |defaults|
      mail_app mailer_defaults: defaults.merge(from: 'app@padrino.com', to: 'you@padrino.com')
      assert_equal ['text/html'], received(@app.email { body '<b>x</b>' })
      assert_equal ['text/plain'], received(@app.email { content_type :plain; body 'a < b' })
      assert_equal ['text/plain'], received(@app.email(content_type: :plain, body: 'a < b'))
      assert_equal ['text/plain'], received(@app.email(content_type: :plain) { content_type :html; body 'a < b' })
      email = @app.email { body '<b>x</b>'; add_file filename: 'a.csv', content: 'file' }
      assert_equal ['multipart/mixed', ['text/html', '<b>x</b>'], ['text/csv', 'file']], received(email)
      email = @app.email { text_part { body 'x' }; html_part { body '<b>x</b>' } }
      assert_equal ['text/plain', 'text/html'], received(email).drop(1).map(&:first)
    end
  end

  it 'should keep the files and parts of an email given as a hash, wherever its type is' do
    file = { filename: 'a.csv', content: 'file' }
    [:html, 'text/plain', nil].each do |default|
      mail_app mailer_defaults: { from: 'app@padrino.com', to: 'you@padrino.com', cc: 'all@padrino.com', content_type: default }
      email = @app.email(body: 'a < b', add_file: file.dup, content_type: :plain)
      assert_equal ['multipart/mixed', ['text/plain', 'a < b'], ['text/csv', 'file']], received(email)
      email = @app.email(text_part: 'x', html_part: '<b>x</b>', content_type: 'text/html')
      assert_equal ['multipart/alternative', ['text/plain', 'x'], ['text/html', '<b>x</b>']], received(email)
      email = @app.email(content_type: nil, cc: nil) { body 'a < b' }
      assert_equal [['text/plain'], nil], [received(email), email.cc]
    end
  end

  it 'should take the names of content types in content_type and in defaults' do
    { html: 'text/html', plain: 'text/plain', xml: 'text/xml' }.each do |symbol, type|
      [symbol, symbol.to_s, type, "#{type}; charset=UTF-8"].each do |value|
        mail_app
        emails = [deliver { body 'body'; content_type value }, deliver { body 'body'; self.content_type = value }]
        emails << deliver(content_type: value) { body 'body' } << deliver('content_type' => value) { body 'body' } << deliver { body 'body'; content_type :plain; content_type value }
        emails << @app.email(to: 'you@padrino.com', from: 'app@padrino.com', body: 'body', content_type: value)
        mail_app mailer_defaults: { content_type: value }
        emails << deliver { body 'body' }
        emails.each { |email| assert_equal [type, symbol], [Mail.new(email.encoded).mime_type, email.content_type], value.inspect }
      end
    end
    email = deliver { content_type 'text/calendar'; body 'BEGIN:VCALENDAR' }
    assert_equal 'text/calendar', Mail.new(email.encoded).mime_type
    [nil, false].each do |value|
      email = deliver(content_type: value) { add_file filename: 'a.txt', content: 'a'; body 'body' }
      assert_equal 'multipart/mixed', Mail.new(email.encoded).mime_type
    end
  end

  it 'should keep the parts for an interceptor, also when a failed delivery is tried again' do
    seen = []
    interceptor = Class.new do
      define_singleton_method(:delivering_email) do |email|
        seen << [email.text_part, email.html_part].map { |part| part&.body&.decoded }
        email.text_part&.content_type = 'text/plain; charset=iso-8859-1'
      end
    end
    server = Class.new do
      define_method(:initialize) { |_settings| }
      define_method(:deliver!) { |email| raise IOError, 'server down' if email.encoded && seen.size == 1 }
    end
    Mail.register_interceptor(interceptor)
    [[nil, proc { content_type :html; body '<b>Hi</b>' }],
     ['Hi', proc { text_part { body 'Hi' }; html_part { body '<b>Hi</b>' } }]].each do |text, block|
      mail_app
      email = deliver { instance_eval(&block); add_file filename: 'a.txt', content: 'a' }
      seen.clear
      email.delivery_method(server)
      assert_raises(IOError) { email.deliver }
      email.deliver
      assert_equal [[text, '<b>Hi</b>']] * 2, seen
      parts = Mail.new(email.encoded).parts.map { |part| [part.mime_type, part.charset] }
      assert_equal %w[text/plain iso-8859-1], parts.shift if text
      assert_equal 'text/html', parts.dig(0, 0)
    end
  ensure
    Mail.unregister_interceptor(interceptor)
  end

  it 'should deliver from a Sinatra app without padrino-helpers' do
    File.write(File.join(@tmp, 'app.rb'), <<~RUBY)
      require 'sinatra/base'
      require 'padrino-mailer'
      class Standalone < Sinatra::Base
        register Padrino::Mailer
        set :views, __dir__
        set :delivery_method, :test
      end
      Standalone.email(to: 'you@padrino.com', from: 'app@padrino.com', body: 'body')
      Standalone.email { to 'you@padrino.com'; from 'app@padrino.com'; locals name: 'Bob'; render :erb, :hello }
      print [defined?(Padrino::Rendering).inspect, *Mail::TestMailer.deliveries.map(&:body)].join('|')
    RUBY
    FileUtils.mkdir_p(File.join(@tmp, 'mailers'))
    File.write(File.join(@tmp, 'mailers', 'hello.erb'), 'Hi <%= name %>')
    env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', File.join(@tmp, 'app.rb'))
    assert status.success?, err
    assert_equal 'nil|body|Hi Bob', out.lines.last # the Gemfile prints the versions it's asked for
  end
end
