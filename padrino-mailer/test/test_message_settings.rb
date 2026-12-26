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

  def files
    { file: { location: File.join(@tmp, 'sent') } }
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

  def mime_types(email)
    email.encoded
    email.parts.map(&:mime_type)
  end

  # The type of an email as it's received, and the type and content of each of its parts.
  def received(email)
    email = Mail.new(email.encoded)
    [email.mime_type, *email.parts.map { |part| [part.mime_type, part.decoded] }]
  end

  describe 'the delivery method' do
    it 'should use the one a mailer message sets with via' do
      mail_app delivery_method: files
      assert_instance_of Mail::TestMailer, deliver { via :test }.delivery_method
      assert_equal 1, Mail::TestMailer.deliveries.size
      refute_path_exists File.join(@tmp, 'sent')
    end

    it 'should use the one a mailer message sets with via and options' do
      mail_app
      location = File.join(@tmp, 'own')
      deliver { via :file, location: location }
      assert_path_exists File.join(location, 'you@padrino.com')
      assert_empty Mail::TestMailer.deliveries
    end

    it 'should use the one a mailer message sets with delivery_method' do
      mail_app delivery_method: files
      assert_instance_of Mail::TestMailer, deliver { delivery_method :test }.delivery_method
    end

    it 'should not carry over to the next message' do
      mail_app delivery_method: files
      @app.mailer(:sample) do
        email(:hello) do |own|
          from 'message@padrino.com'
          to   'you@padrino.com'
          via  :test if own
        end
      end
      assert_instance_of Mail::TestMailer, @app.deliver(:sample, :hello, true).delivery_method
      assert_instance_of Mail::FileDelivery, @app.deliver(:sample, :hello, false).delivery_method
    end

    it 'should follow the app when its setting changes after the mailer is defined' do
      mail_app delivery_method: files
      assert_instance_of Mail::FileDelivery, deliver.delivery_method
      @app.set :delivery_method, :test
      assert_instance_of Mail::TestMailer, @app.deliver(:sample, :hello).delivery_method
    end

    it 'should be the last one an app sets, with settings too' do
      mail_app delivery_method: { smtp: { address: 'mail.padrino.com' } }
      @app.set :delivery_method, files
      assert_instance_of Mail::FileDelivery, deliver.delivery_method
      child = Class.new(@app) { set :delivery_method, smtp: { address: 'child.padrino.com' } }
      assert_equal 'child.padrino.com', child.send(:delivery_settings).last[:address]
      assert_equal files, @app.delivery_method
      @app.set :delivery_method, smtp: { address: 'again.padrino.com' }
      assert_equal({ smtp: { address: 'again.padrino.com' } }, @app.delivery_method)
    end

    it 'should be a class or a string without settings' do
      mail_app delivery_method: Mail::TestMailer
      assert_instance_of Mail::TestMailer, deliver.delivery_method
      @app.set :delivery_method, 'test'
      assert_instance_of Mail::TestMailer, deliver.delivery_method
    end

    it 'should compare via :smtp with the current setting of the app' do
      mail_app delivery_method: { smtp: { address: 'old.example.com' } }
      @app.mailer(:sample) { email(:hello) { via :smtp; self.perform_deliveries = false } }
      @app.set :delivery_method, smtp: { address: 'new.example.com' }
      assert_equal 'new.example.com', @app.deliver(:sample, :hello).delivery_method.settings[:address]
    end

    it 'should not send the mail of an app that keeps it' do
      mail_app
      [:test, files, { logger: { logger: Logger.new(StringIO.new) } }].each do |name|
        @app.set :delivery_method, name
        kept = @app.email(to: 'you@padrino.com', from: 'app@padrino.com', body: 'body').delivery_method.class
        refute_includes [Mail::SMTP, Mail::Sendmail], kept
        emails = [deliver { via :sendmail }, deliver { via :smtp, address: 'smtp.example.com' }, deliver { delivery_method :sendmail },
                  deliver('via' => :sendmail), @app.email(to: 'you@padrino.com', from: 'app@padrino.com', body: 'body', via: :sendmail)]
        @app.mailer(:own) { email(:hello) { to 'you@padrino.com'; from 'message@padrino.com' } }.delivery_settings = :sendmail
        emails << @app.deliver(:own, :hello)
        assert_equal [kept], emails.map { |email| email.delivery_method.class }.uniq
      end
    end

    it 'should let a message leave a real method for one that keeps it' do
      mail_app delivery_method: :sendmail
      assert_instance_of Mail::TestMailer, deliver { via :test }.delivery_method
    end

    it 'should prefer the one in an email block to the default one' do
      mail_app mailer_defaults: { via: :logger }
      email = @app.email { to 'you@padrino.com'; from 'message@padrino.com'; via :test }
      assert_instance_of Mail::TestMailer, email.delivery_method
    end

    it 'should keep the settings of the app when via names its method' do
      { sendmail: { location: '/opt/sendmail' }, file: { location: @tmp }, smtp: { address: 'smtp.example.com' } }.each do |name, settings|
        mail_app delivery_method: { name => settings }, mailer_defaults: { from: 'app@padrino.com', perform_deliveries: false }
        option, value = settings.first
        emails = [deliver { via name }, @app.email(via: name), deliver { via name, option => 'own' }]
        assert_equal([value, value, 'own'], emails.map { |email| email.delivery_method.settings[option] })
      end
    end

    it 'should have the settings of the app again after another one' do
      mail_app delivery_method: { smtp: { address: 'smtp.example.com' } }, mailer_defaults: { via: :sendmail, perform_deliveries: false }
      emails = [deliver { via :smtp }, deliver { via 'smtp' }, deliver { via :test; via :smtp }]
      assert_equal(['smtp.example.com'] * 3, emails.map { |email| email.delivery_method.settings[:address] })
    end

    it 'should be what via returns without a name' do
      mail_app delivery_method: :smtp
      methods = []
      email = deliver { methods << via; self.perform_deliveries = false }
      assert_equal [email.delivery_method], methods
    end

    it 'should not mistake another method for the one via names' do
      contest = Class.new(Mail::FileDelivery) { define_singleton_method(:to_s) { 'ContestMailer' } }
      mail_app delivery_method: { contest => { location: File.join(@tmp, 'sent') } }
      assert_instance_of Mail::TestMailer, deliver { via :test }.delivery_method
    end

    it 'should keep an smtp method of the app own for via :smtp' do
      smtp = Class.new(Mail::TestMailer) { define_singleton_method(:to_s) { 'PooledSMTP' } }
      mail_app delivery_method: { smtp => {} }
      [:smtp, 'smtp'].each { |name| assert_instance_of smtp, deliver { via name }.delivery_method }
    end

    it 'should leave the location to Mail when sendmail is not found' do
      mock_app do
        register Padrino::Mailer
        define_singleton_method(:`) { |_command| '' }
      end
      message = @app.mailer(:sample) { email(:hello) { subject 'Hi' } }.messages[:hello].call
      assert_equal Mail::Sendmail::DEFAULTS[:location], message.delivery_method.settings[:location]
    end

    it 'should use the one a mailer was given' do
      mail_app delivery_method: files
      @app.mailer(:sample) { email(:hello) { to 'you@padrino.com'; from 'message@padrino.com' } }.delivery_settings = :test
      assert_instance_of Mail::TestMailer, @app.deliver(:sample, :hello).delivery_method
      sent = File.join(@tmp, 'other')
      @app.registered_mailers[:sample].delivery_settings = { file: { location: sent } }
      assert_equal sent, @app.deliver(:sample, :hello).delivery_method.settings[:location]
    end
  end

  describe 'the defaults' do
    it 'should give way to an email block' do
      mail_app mailer_defaults: { from: 'app@padrino.com', subject: 'App' }.freeze
      email = @app.email { to 'you@padrino.com'; from 'block@padrino.com' }
      assert_equal ['block@padrino.com'], email.from
      assert_equal 'App', email.subject
    end

    it 'should give way to the attributes of an email, which win over its block' do
      mail_app mailer_defaults: { from: 'app@padrino.com', subject: 'App' }
      email = @app.email(from: 'hash@padrino.com') { to 'you@padrino.com'; from 'block@padrino.com' }
      assert_equal ['hash@padrino.com'], email.from
      assert_equal 'App', email.subject
    end

    it 'should give the attributes of an email to the template its block renders' do
      view 'hello.plain.erb', 'plain <%= name %>'
      view 'hello.html.erb', 'html <%= name %>'
      view 'own/hello.erb', 'own <%= name %>'
      mail_app mailer_defaults: { from: 'app@padrino.com', to: 'you@padrino.com', locals: { name: 'Bob' } }
      assert_equal 'plain Ann', @app.email(locals: { name: 'Ann' }) { render 'hello' }.body.to_s
      assert_equal 'html Bob', @app.email(content_type: :html) { render 'hello' }.body.to_s
      assert_equal 'own Bob', @app.email(views: File.join(@tmp, 'views', 'mailers', 'own')) { render 'hello' }.body.to_s
      assert_equal %w[text/plain text/html], mime_types(@app.email(provides: %i[plain html]) { render 'hello' })
    end

    it 'should take the attributes of an email in any order' do
      view 'hello.plain.erb', 'plain <%= name %>'
      view 'hello.html.erb', 'html <%= name %>'
      mail_app mailer_defaults: { from: 'app@padrino.com', to: 'you@padrino.com' }
      assert_equal 'html Ann', @app.email(render: 'hello', locals: { name: 'Ann' }, content_type: :html).body.to_s
    end

    it 'should not be applied when an attribute replaces them' do
      mail_app mailer_defaults: { comments: 'default' }
      email = @app.email(from: 'hash@padrino.com', to: 'you@padrino.com', comments: 'own')
      assert_equal(['own'], email.header.fields.select { |field| field.name == 'Comments' }.map(&:to_s))
    end

    it 'should reach the template an email block renders' do
      view 'hello.erb', 'Hi <%= name %>'
      mail_app mailer_defaults: { from: 'app@padrino.com', locals: { name: 'Bob' }, body: 'default' }
      assert_equal 'Hi Bob', @app.email { to 'you@padrino.com'; render 'hello' }.body.to_s
    end

    it 'should be replaced by the attributes of an email before a template is rendered' do
      view 'hello.plain.erb', 'plain <%= name %>'
      view 'hello.html.erb', 'html <%= name %>'
      mail_app mailer_defaults: { from: 'app@padrino.com', to: 'you@padrino.com', locals: { name: 'Bob' }, content_type: 'text/plain' }
      assert_equal 'plain Ann', @app.email(render: 'hello', locals: { name: 'Ann' }).body.to_s
      assert_equal 'html Bob', @app.email(render: 'hello', content_type: 'text/html').body.to_s
      @app.set :mailer_defaults, from: 'app@padrino.com', to: 'you@padrino.com', locals: { name: 'Bob' }, provides: [:plain]
      assert_equal %w[text/plain text/html], mime_types(@app.email(render: 'hello', provides: %i[plain html]))
    end

    it 'should render a template with what the message sets, when the message has no body' do
      view 'welcome.erb', 'Hi <%= name %>'
      mail_app mailer_defaults: { render: '/welcome', locals: { name: 'Bob' }, from: 'app@padrino.com', to: 'you@padrino.com' }
      file = { filename: 'a.csv', content: 'file' }
      assert_equal 'Hi Bob', deliver.body.to_s
      assert_equal 'Hi Ann', deliver { locals name: 'Ann' }.body.to_s
      assert_equal 'Hi Ann', @app.email { locals name: 'Ann' }.body.to_s
      assert_equal 'Hi Bob', @app.email { add_file file }.text_part.body.to_s
      assert_equal 'own', @app.email { body 'own' }.body.to_s
      assert_equal 'own', @app.email(body: 'own').body.to_s
      assert_equal ['text/html'], mime_types(@app.email { html_part 'own' })
    end

    it 'should be settings of the message and not headers' do
      view 'own/hello.erb', 'Hi <%= name %>'
      own = File.join(@tmp, 'views', 'mailers', 'own')
      defaults = { views: own, locals: { name: 'Bob' }, via: :test, charset: 'iso-8859-1', perform_deliveries: true,
                   add_file: { filename: 'a.csv', content: 'file' }, 'X-Campaign' => 'spring' }
      mail_app delivery_method: files
      emails = [deliver(defaults) { render '/hello' }]
      mail_app delivery_method: files, mailer_defaults: defaults
      emails << deliver { render '/hello' }
      emails << @app.email { to 'you@padrino.com'; from 'app@padrino.com'; render 'hello' }
      emails.each do |email|
        assert_instance_of Mail::TestMailer, email.delivery_method
        assert_equal ['Hi Bob', 'file'], email.parts.sort_by { |part| part.attachment? ? 1 : 0 }.map(&:decoded)
        refute_match(/^(views|locals|via|charset|perform.deliveries|add.file):/i, email.encoded)
        assert_equal 'spring', email['X-Campaign'].to_s
      end
    end

    it 'should set the parts, the body and the headers of a message' do
      view 'hello.plain.erb', 'plain'
      view 'hello.html.erb', 'html'
      %w[_box.erb sample/_box.erb].each { |path| view path, 'box' }
      part = Mail::Part.new { content_type 'text/html'; body 'own' }
      { { text_part: 'text', html_part: 'html' } => ['multipart/alternative', ['text/plain', 'text'], ['text/html', 'html']],
        { text_part: 'text' } => ['multipart/alternative', ['text/plain', 'text']],
        { html_part: 'html' } => ['multipart/alternative', ['text/html', 'html']],
        { part: { content_type: 'text/html', body: 'part' } } => ['multipart/mixed', ['text/html', 'part']],
        { add_part: part } => ['multipart/mixed', ['text/html', 'own']],
        { provides: %i[plain html], render: '/hello' } => ['multipart/alternative', ['text/plain', 'plain'], ['text/html', 'html']] }.each do |defaults, expected|
        [defaults, defaults.transform_keys(&:to_s)].each do |given|
          mail_app mailer_defaults: given
          [deliver, @app.email(to: 'you@padrino.com', from: 'app@padrino.com')].each { |email| assert_equal expected, received(email) }
        end
      end
      mail_app mailer_defaults: { 'partial' => 'box', 'headers' => { 'X-Campaign' => 'spring' } }
      [deliver, @app.email(to: 'you@padrino.com', from: 'app@padrino.com')].each do |email|
        assert_equal %w[box spring], [email.body.to_s, email['X-Campaign'].to_s]
        refute_match(/^(partial|headers):/i, email.encoded)
      end
    end

    it 'should set the delivery method with delivery_method' do
      mail_app delivery_method: files, mailer_defaults: { 'delivery_method' => :test }
      [deliver, @app.email(to: 'you@padrino.com', from: 'app@padrino.com', body: 'body')].each do |email|
        assert_instance_of Mail::TestMailer, email.delivery_method
        refute_match(/^delivery.method:/i, email.encoded)
      end
    end

    it 'should give way to the body of a message' do
      view 'sample/_box.erb', 'default'
      [{ 'body' => 'default' }, { partial: 'box' }].each do |defaults|
        mail_app mailer_defaults: defaults
        assert_equal 'default', deliver.body.to_s
        email = deliver { text_part 'text'; html_part 'html' }
        assert_equal ['multipart/alternative', ['text/plain', 'text'], ['text/html', 'html']], received(email)
      end
    end

    it 'should not drop the files of a message without a body' do
      [nil, ''].each do |empty|
        mail_app mailer_defaults: { body: empty }
        assert_equal ['multipart/mixed', ['text/csv', 'file']], received(deliver { add_file filename: 'a.csv', content: 'file' })
      end
    end

    it 'should render a template for each type a message provides when it only adds a file' do
      view 'report.plain.erb', 'plain <%= name %>'
      view 'report.html.erb', 'html <%= name %>'
      template = { from: 'app@padrino.com', to: 'you@padrino.com', locals: { name: 'Ann' }, render: 'report' }
      file = proc { add_file(filename: 'a.csv', content: 'x') }
      mail_app mailer_defaults: template
      block = @app.email { provides(:plain, :html) && instance_eval(&file) }
      mail_app mailer_defaults: template.merge(provides: %i[plain html])
      [block, @app.email(&file)].each do |email|
        assert_equal ['multipart/alternative', ['text/plain', 'plain Ann'], ['text/html', 'html Ann'], ['text/csv', 'x']], received(email)
      end
    end

    it 'should not have the body read in their transfer encoding' do
      [:content_transfer_encoding, 'Content-Transfer-Encoding'].each do |name|
        mail_app mailer_defaults: { name => 'base64', body: 'default' }
        assert_equal(%w[default body], [deliver, deliver { body 'body' }].map { |email| Mail.new(email.encoded).decoded })
      end
    end

    it 'should be the same given as strings and as symbols' do
      mail_app mailer_defaults: { 'from' => 'app@padrino.com', to: 'app@padrino.com', 'comments' => 'app' }
      email = @app.email('to' => 'call@padrino.com', from: 'call@padrino.com')
      assert_equal [['call@padrino.com']] * 2, [email.to, email.from]
      assert_equal(['mailer'], deliver({ comments: 'mailer' }) {}.header.fields.select { |field| field.name == 'Comments' }.map(&:to_s))
    end

    it 'should prefer the message to its mailer and the mailer to the app' do
      mail_app mailer_defaults: { from: 'app@padrino.com', reply_to: 'app@padrino.com', subject: 'App' }
      email = deliver(from: 'mailer@padrino.com', reply_to: 'mailer@padrino.com')
      assert_equal ['message@padrino.com'], email.from
      assert_equal ['mailer@padrino.com'], email.reply_to
      assert_equal 'App', email.subject
    end
  end

  it 'should give the message to the block of an email' do
    mail_app
    assert_equal ['you@padrino.com'], @app.email { |mail| mail.to 'you@padrino.com'; mail.from 'app@padrino.com' }.to
  end

  describe 'the content type' do
    before { mail_app }

    it 'should be the one of the body when a file is added' do
      %w[text/plain text/html text/csv].each do |type|
        email = deliver { content_type type; body 'café'; add_file filename: 'a.csv', content: 'file' }
        assert_equal ['multipart/mixed', [type, 'café'], ['text/csv', 'file']], received(email)
      end
    end

    it 'should keep its charset on a body with a file' do
      [[], [{ filename: 'a.csv', content: 'file' }]].product(%w[text/plain text/html]).each do |files, type|
        email = deliver { content_type "#{type}; charset=iso-8859-1"; body 'café'.encode('iso-8859-1'); files.each { |file| add_file file.dup } }
        sent = Mail.new(email.encoded)
        sent = sent.parts.first if files.any?
        assert_equal [type, 'iso-8859-1', 'café'], [sent.mime_type, sent.charset, sent.decoded.encode('utf-8')]
      end
    end

    it 'should be left to Mail on a message that has none' do
      email = deliver { body << Mail::Part.new { body 'text' } << Mail::Part.new { content_type 'text/html'; body 'html' } }
      assert_equal ['multipart/mixed', ['text/plain', 'text'], ['text/html', 'html']], received(email)
    end

    it 'should keep the charset of a 7-bit text' do
      email = deliver { content_type 'text/html'; self.charset = 'iso-2022-jp'; body 'こんにちは'.encode('iso-2022-jp').b; add_file filename: 'a.csv', content: 'file' }
      assert_equal ['text/html', 'こんにちは'], received(email)[1]
    end
  end

  describe 'a name for the content type' do
    before do
      view 'sample/hello.plain.erb', 'plain'
      view 'sample/hello.html.erb', 'html'
      view 'hello.plain.erb', 'plain'
      view 'hello.html.erb', 'html'
    end

    [:html, 'html', 'HTML', 'text/html', 'html; charset=iso-8859-1', 'text/html; charset=iso-8859-1'].each do |type|
      it "should send and render #{type.inspect} as HTML wherever it is set" do
        mail_app
        emails = [deliver { content_type type; render 'hello' }, deliver(content_type: type) { render 'hello' }]
        emails << @app.email { to 'you@padrino.com'; from 'app@padrino.com'; content_type type; render 'hello' }
        mail_app mailer_defaults: { content_type: type }
        emails << deliver { render 'hello' }
        emails << @app.email { to 'you@padrino.com'; from 'app@padrino.com'; render 'hello' }
        charset = type.to_s[/charset=(.*)/, 1] || 'UTF-8'
        emails.each do |email|
          email.encoded
          assert_equal "text/html; charset=#{charset}", email.header[:content_type].to_s
          assert_equal 'html', email.body.to_s
        end
        email = @app.email(to: 'you@padrino.com', from: 'app@padrino.com', content_type: type, body: 'body')
        assert_equal 'text/html', email.mime_type
      end
    end

    it 'should keep a full MIME type, and one it has no name for, as before' do
      mail_app
      assert_equal 'text/csv; header=present', deliver { content_type 'text/csv; header=present' }.header[:content_type].to_s
      assert_equal 'text/csv', deliver(content_type: 'text/csv').header[:content_type].to_s
      [:unknown, 'unknown'].each { |type| assert_equal 'text/plain', deliver { content_type type }.mime_type }
    end

    it 'should be a default a message with a plain body and an HTML part can replace' do
      mail_app mailer_defaults: { content_type: 'html' }
      email = deliver { content_type :plain; render 'hello'; html_part { body 'part' } }
      assert_equal ['multipart/alternative', ['text/plain', 'plain'], ['text/html', 'part']], received(email)
    end

    it 'should let a message replace the default one' do
      mail_app mailer_defaults: { content_type: :html }
      email = deliver { content_type :plain; render 'hello' }
      assert_equal ['text/plain', 'plain'], [email.mime_type, email.body.to_s]
    end

    it 'should be read from a name in parts' do
      mail_app
      [:html, 'html', 'text/html'].each do |type|
        assert_equal ['text/html'], mime_types(deliver { part content_type: type, body: 'body' })
        assert_equal(['text/html'], mime_types(deliver { part { |part| part.content_type type; part.body 'body' } }))
      end
    end

    it 'should be left to Mail in a part with none or with another kind of value' do
      mail_app
      type = ['text', 'html', { 'charset' => 'UTF-8' }]
      assert_equal ['text/html'], mime_types(deliver { part content_type: type, body: 'body' })
      assert_equal ['text/html'], mime_types(deliver { part 'content_type' => 'text/html', 'body' => 'body' })
    end

    it 'should be read from a name in provides' do
      mail_app
      [%i[plain html], %w[plain html], %w[PLAIN HTML], %w[text/plain text/html]].each do |types|
        email = deliver { provides(*types); render 'hello' }
        assert_equal 'multipart/alternative', email.mime_type
        assert_equal(%w[plain html], email.parts.map { |part| part.body.to_s })
        assert_equal %w[text/plain text/html], mime_types(email)
      end
    end

    it 'should not split the parts of a multipart email it is set on' do
      mail_app mailer_defaults: { content_type: :html }
      email = @app.email { to 'you@padrino.com'; from 'app@padrino.com'; provides :plain, :html; render 'hello' }
      assert_equal %w[text/plain text/html], mime_types(email)
      assert_equal 'multipart/alternative', email.mime_type
    end
  end

  it 'should find the MIME type of a name' do
    { html: 'text/html', 'HTML; charset=iso-8859-1' => 'text/html; charset=iso-8859-1', 'unknown' => 'unknown',
      'text/csv' => 'text/csv', nil => nil, %w[text html] => %w[text html] }.each do |value, type|
      assert_equal [type], [Padrino::Mailer::Mime.content_type(value)]
    end
    Padrino::Mailer::Mime::MIME_TYPES['text/calendar'] = :iCal
    assert_equal('text/calendar; a=b', Padrino::Mailer::Mime.content_type('iCal; a=b'))
  ensure
    Padrino::Mailer::Mime::MIME_TYPES.delete('text/calendar')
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

  it 'should add a default file to an email of any type' do
    file = { filename: 'a.csv', content: 'file' }
    [[{}, :html], [{}, 'text/plain'], [{ content_type: :html }, nil], [{ content_type: 'text/plain' }, nil], [{ 'content_type' => 'html' }, :plain]].each do |defaults, type|
      whole = ['multipart/mixed', [(type || defaults[:content_type]).to_s.include?('html') ? 'text/html' : 'text/plain', '<b>x</b>'], ['text/csv', 'file']]
      mail_app mailer_defaults: { add_file: file }.merge(defaults)
      assert_equal whole, received(deliver { content_type type if type; body '<b>x</b>' })
      assert_equal whole, received(deliver { body '<b>x</b>'; content_type type if type })
      email = @app.email({ to: 'you@padrino.com', from: 'app@padrino.com', body: '<b>x</b>', content_type: type }.compact)
      assert_equal whole, received(email)
      mail_app
      assert_equal whole, received(deliver({ add_file: file }.merge(defaults)) { content_type type if type; body '<b>x</b>' })
    end
    mail_app mailer_defaults: { content_type: :html, body: '<b>x</b>' }
    assert_equal ['multipart/mixed', ['text/html', '<b>x</b>'], ['text/csv', 'file']], received(deliver { add_file file.dup })
    mail_app mailer_defaults: { content_type: :html }
    assert_equal ['multipart/mixed', ['text/csv', 'file']], received(deliver { add_file file.dup })
    view 'sample/hello.erb', '<b>view</b>'
    mail_app mailer_defaults: { content_type: :html, render: 'hello' }
    assert_equal ['multipart/mixed', ['text/html', '<b>view</b>'], ['text/csv', 'file']], received(deliver { add_file file.dup })
  end

  it 'should use a default text or HTML part in an email that has none' do
    mail_app mailer_defaults: { text_part: 'default' }
    both = ['multipart/alternative', ['text/plain', 'default'], ['text/html', '<b>x</b>']]
    assert_equal both, received(deliver { content_type :html; body '<b>x</b>' })
    assert_equal both, received(deliver { html_part '<b>x</b>' })
    assert_equal ['text/plain'], received(deliver { body 'own' })
    assert_equal ['multipart/alternative', ['text/plain', 'own'], ['text/html', '<b>x</b>']], received(deliver { text_part 'own'; html_part '<b>x</b>' })
    mail_app mailer_defaults: { html_part: '<b>default</b>' }
    assert_equal ['multipart/alternative', ['text/plain', 'own'], ['text/html', '<b>default</b>']], received(deliver { body 'own' })
    assert_equal ['text/html'], received(deliver { content_type :html; body 'own' })
  end

  it 'should add a default part to the ones of an email' do
    note = { content_type: 'text/calendar', body: 'note' }
    mail_app mailer_defaults: { part: note }
    email = deliver { content_type :html; body '<b>x</b>' }
    assert_equal [['text/calendar', 'note'], ['text/html', '<b>x</b>'], 'multipart/mixed'], received(email).sort_by(&:to_s)
    assert_equal ['text/calendar', 'text/html', 'text/plain'], received(deliver { text_part 'x'; html_part '<b>x</b>' }).drop(1).map(&:first).sort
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

  it 'should set the type ahead of a charset, and parts ahead of files, in whatever order a hash has them' do
    address = { from: 'app@padrino.com', to: 'you@padrino.com' }
    mail_app mailer_defaults: address.merge(charset: 'iso-8859-1', content_type: 'text/plain; charset=UTF-8')
    assert_equal 'text/plain; charset=iso-8859-1', @app.email(body: 'text').header[:content_type].to_s
    mail_app mailer_defaults: address
    file = { filename: 'a.csv', content: 'file' }
    email = @app.email(body: 'text', add_file: file, part: { content_type: 'text/html', body: 'html' })
    assert_equal ['multipart/alternative', ['text/plain', 'text'], ['text/html', 'html'], ['text/csv', 'file']], received(email)
  end

  it 'should keep the body of an email given as a hash with a transfer encoding' do
    mail_app
    [{ add_file: { filename: 'a.csv', content: 'x' } }, { html_part: 'Hi' }].each do |other|
      email = @app.email(to: 'you@padrino.com', from: 'message@padrino.com', content_transfer_encoding: 'base64', body: 'Hello there', **other)
      assert_equal ['text/plain', 'Hello there'], received(email)[1]
    end
  end

  it 'should keep the parts of an email whose attributes name the type of one' do
    mail_app
    email = @app.email(content_type: 'text/html', to: 'you@padrino.com', from: 'message@padrino.com') do
      text_part 'Text'
      html_part 'HTML'
    end
    assert_equal ['multipart/alternative', ['text/plain', 'Text'], ['text/html', 'HTML']], received(email)
  end

  it 'should give templates the constants of the app' do
    names = %i[SETTINGS BODIES PARTS SHARED_TEMPLATES].reject { |name| Object.const_defined?(name) }
    names.each { |name| Object.const_set(name, "own #{name.downcase}") }
    view('sample/constants.erb', names.join(' ').gsub(/\w+/, '<%= \0 %>'))
    mail_app
    whole = deliver { render 'sample/constants' }
    part = deliver { html_part { render 'sample/constants' } }.html_part
    assert_equal [names.map { |name| "own #{name.downcase}" }.join(' ')] * 2, [whole.body.to_s, part.body.to_s]
  ensure
    names.each { |name| Object.send(:remove_const, name) }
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
