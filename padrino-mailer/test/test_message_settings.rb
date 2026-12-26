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

  describe 'the content type' do
    before { mail_app }

    it 'should be the one of the body when files are attached, in any order' do
      path = File.join(@tmp, 'a.csv')
      File.write(path, 'file')
      [{ filename: 'a.csv', content: 'file' }, path].each do |file|
        steps = { type: proc { content_type 'text/html' }, body: proc { body '<b>body</b>' }, file: proc { add_file file.dup } }
        steps.keys.permutation do |order|
          block = proc { order.each { |step| instance_eval(&steps[step]) } }
          emails = [deliver(&block), @app.email { to 'you@padrino.com'; from 'app@padrino.com'; instance_eval(&block) }, Mail.new(&block)]
          emails.each do |email|
            assert_equal ['multipart/mixed', ['text/html', '<b>body</b>'], ['text/csv', 'file']], received(email), order.inspect
          end
        end
      end
    end

    it 'should be the one of the body when it is a default' do
      view 'hello.erb', '<b>body</b>'
      mail_app mailer_defaults: { content_type: 'text/html' }
      file = { filename: 'a.csv', content: 'file' }
      emails = [deliver { render '/hello'; add_file file.dup }, deliver { add_file file.dup; render '/hello' }]
      emails << @app.email { to 'you@padrino.com'; from 'app@padrino.com'; render 'hello'; add_file file.dup }
      emails << @app.email(to: 'you@padrino.com', from: 'app@padrino.com', body: '<b>body</b>', add_file: file.dup)
      emails.each { |email| assert_equal ['multipart/mixed', ['text/html', '<b>body</b>'], ['text/csv', 'file']], received(email) }
    end

    it 'should keep its charset when a file is attached, in any order' do
      [['café', 'text/html'], ['café', 'text/html; charset=UTF-8'], ['café'.encode('iso-8859-1'), 'text/html; charset=iso-8859-1']].each do |text, type|
        %i[type body file].permutation do |order|
          steps = { type: proc { content_type type }, body: proc { body text }, file: proc { add_file filename: 'a.csv', content: 'file' } }
          email = deliver { order.each { |step| instance_eval(&steps[step]) } }
          assert_equal ['text/html', 'café'], received(email)[1], order.inspect
        end
      end
    end

    it 'should not depend on parts that come before the body' do
      email = deliver { content_type 'text/html'; add_part(Mail::Part.new { body 'note' }); body '<b>body</b>'; add_file filename: 'a.csv', content: 'file' }
      assert_equal ['multipart/mixed', ['text/plain', 'note'], ['text/html', '<b>body</b>'], ['text/csv', 'file']], received(email)
    end

    it 'should not add a boundary to the type of the body' do
      emails = [deliver { content_type 'text/html'; add_file filename: 'a.csv', content: 'file'; body 'body' }]
      emails << deliver { part content_type: 'text/plain', body: 'part'; content_type 'text/html'; body 'body'; add_file filename: 'a.csv', content: 'file' }
      emails.each do |email|
        email.encoded
        assert_equal({ 'charset' => 'UTF-8' }, email.html_part.content_type_parameters)
      end
    end

    it 'should leave the type of a text or an HTML file alone' do
      { 'a.html' => 'text/html', 'a.txt' => 'text/plain' }.each do |name, type|
        email = deliver { add_file filename: name, content: 'file'; content_type :html; body 'body' }
        assert_equal ['multipart/mixed', ['text/html', 'body'], [type, 'file']], received(email)
      end
    end

    it 'should leave a text part as it is' do
      email = deliver { text_part 'text'; add_file filename: 'a.csv', content: 'file'; content_type :html }
      assert_equal received(deliver { text_part 'text'; add_file filename: 'a.csv', content: 'file' }), received(email)
    end

    it 'should stay plain text on any other body with a file' do
      [:plain, 'text/plain; charset=iso-8859-1', 'text/csv'].each do |type|
        email = deliver { content_type type; body 'café'; add_file filename: 'a.csv', content: 'file' }
        assert_equal ['multipart/mixed', ['text/plain', 'café'], ['text/csv', 'file']], received(email)
      end
    end

    it 'should not split a message with a text and an HTML part' do
      email = deliver { text_part 'text'; html_part 'html'; content_type 'text/html' }
      assert_equal ['multipart/alternative', ['text/plain', 'text'], ['text/html', 'html']], received(email)
    end

    it 'should be left to Mail on a message that has none' do
      email = deliver { body << Mail::Part.new { body 'text' } << Mail::Part.new { content_type 'text/html'; body 'html' } }
      assert_equal ['multipart/mixed', ['text/plain', 'text'], ['text/html', 'html']], received(email)
    end

    it 'should still be settable on the part of the body' do
      email = deliver { content_type :html; body 'body'; add_file filename: 'a.csv', content: 'file'; text_part.content_type = 'text/html' }
      assert_equal ['multipart/mixed', ['text/html', 'body'], ['text/csv', 'file']], received(email)
    end

    it 'should be the one of the body for a delivery method that reads the parts' do
      seen = []
      read = proc { |mail| seen << [mail.mime_type, mail.html_part&.body.to_s] }
      reader = Class.new do
        define_method(:initialize) { |_settings| }
        define_method(:settings) { {} }
        define_method(:deliver!, &read)
      end
      @app.mailer(:own) do
        email(:body_first) { content_type :html; body '<b>body</b>'; add_file filename: 'a.csv', content: 'file' }
        email(:file_first) { content_type :html; add_file filename: 'a.csv', content: 'file'; body '<b>body</b>' }
      end
      %i[body_first file_first].product(%i[deliver deliver!]) do |name, deliver|
        message = @app.registered_mailers[:own].messages[name].call
        message.delivery_method(reader)
        message.public_send(deliver)
      end
      assert_equal [['multipart/mixed', '<b>body</b>']] * 4, seen
    end

    it 'should leave the text part to an interceptor that changes it' do
      changes = {
        proc { |mail| mail.text_part.content_type = 'text/html; charset=UTF-8' } => ['text/html', 'body'],
        proc { |mail| mail.text_part.body = "#{mail.text_part.body}!" } => ['text/html', 'body!'],
        proc { |mail| mail.text_part.content_type = 'text/plain; charset=iso-8859-1'; mail.text_part.body = 'café'.encode('iso-8859-1') } => ['text/plain', 'café']
      }
      changes.each do |change, body|
        interceptor = Class.new { define_singleton_method(:delivering_email, &change) }
        Mail.register_interceptor(interceptor)
        email = deliver { content_type :html; body 'body'; add_file filename: 'a.csv', content: 'file' }
        assert_equal ['multipart/mixed', body, ['text/csv', 'file']], received(email)
        email.deliver # again, as after a failed delivery
      ensure
        Mail.unregister_interceptor(interceptor)
      end
    end

    it 'should leave a new body plain when an interceptor or the block replaces an HTML one' do
      changes = [
        proc { |mail| mail.body = nil; mail.content_type = 'text/plain; charset=UTF-8'; mail.body = 'held'; mail.add_file filename: 'b.csv', content: 'file' },
        proc { |mail| mail.body = ''; mail.content_type :plain; mail.body = 'held'; mail.add_file filename: 'b.csv', content: 'file' },
        proc { |mail| mail.parts.delete(mail.text_part); mail.text_part = 'held' }
      ]
      changes.each do |change|
        html = proc { content_type :html; body '<b>body</b>'; add_file filename: 'a.csv', content: 'file' }
        emails = [deliver { instance_eval(&html); change.call(self) }]
        interceptor = Class.new { define_singleton_method(:delivering_email, &change) }
        Mail.register_interceptor(interceptor)
        emails << deliver(&html)
        emails.each { |sent| assert_equal [['text/csv', 'file'], ['text/plain', 'held']], received(sent).drop(1).sort }
      ensure
        Mail.unregister_interceptor(interceptor)
      end
    end

    it 'should leave the body alone in a part that an interceptor signed, and one with another type' do
      signed = nil
      sign = proc do |mail|
        inner = Mail::Part.new(content_type: 'multipart/mixed')
        mail.parts.to_a.each { |part| inner.add_part(part) }
        signed = inner.encoded
        mail.body = ''
        mail.content_type = 'multipart/signed'
        mail.add_part(inner)
      end
      interceptor = Class.new { define_singleton_method(:delivering_email, &sign) }
      Mail.register_interceptor(interceptor)
      sent = deliver { content_type :html; body '<b>body</b>'; add_file filename: 'a.csv', content: 'file' }.encoded
      assert_includes sent, signed

      Mail.unregister_interceptor(interceptor)
      email = deliver { content_type :html; body 'BEGIN:VCALENDAR'; add_file filename: 'a.csv', content: 'file'; text_part.content_type = 'text/calendar' }
      assert_equal ['multipart/mixed', ['text/calendar', 'BEGIN:VCALENDAR'], ['text/csv', 'file']], received(email)
    ensure
      Mail.unregister_interceptor(interceptor)
    end

    it 'should follow the last one set after a file' do
      email = deliver { body 'a < b'; add_file filename: 'a.csv', content: 'file'; content_type :plain }
      assert_equal ['multipart/mixed', ['text/plain', 'a < b'], ['text/csv', 'file']], received(email)
    end

    it 'should keep the charset of a 7-bit text' do
      email = deliver { content_type 'text/html'; self.charset = 'iso-2022-jp'; body 'こんにちは'.encode('iso-2022-jp').b; add_file filename: 'a.csv', content: 'file' }
      assert_equal ['text/html', 'こんにちは'], received(email)[1]
    end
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
