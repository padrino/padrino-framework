require_relative 'helper'
require 'open3'
require 'tmpdir'
require 'fileutils'

describe 'Padrino::Mailer::Message subclass isolation' do
  it 'leaves plain Mail::Message and Mail::Part free of Padrino extensions and behaviors' do
    msg = Mail::Message.new
    part = Mail::Part.new

    %i[provides views locals via defaults= render partial settings mailer_name message_name
       reload_templates? reload_templates=].each do |method_name|
      refute_respond_to msg, method_name, "Mail::Message should not respond to #{method_name}"
      refute_respond_to part, method_name, "Mail::Part should not respond to #{method_name}"
    end

    %i[views views= reload_templates= reload_templates? set templates].each do |class_method|
      refute_respond_to Mail::Message, class_method, "Mail::Message should not respond to .#{class_method}"
    end

    refute_includes Mail::Message.ancestors, Sinatra::Templates
    refute_includes Mail::Message.ancestors, Padrino::Rendering::InstanceMethods
    refute_includes Mail::Message.ancestors, Padrino::Helpers::RenderHelpers
    refute_includes Mail::Message.ancestors, Padrino::Helpers

    # Mail gem's own content_type behavior (Strings/nil, no Padrino Symbol mapping)
    assert_nil msg.content_type
    msg.content_type('text/html')
    assert_equal 'text/html', msg.content_type

    # Mail gem's own text_part / html_part (0-arg block API; rejects String arg)
    assert_raises(ArgumentError) { Mail::Message.new.text_part('plain text') }
    assert_raises(ArgumentError) { Mail::Message.new.html_part('<b>html</b>') }

    vanilla = Mail::Message.new do
      from 'a@example.com'
      to 'b@example.com'
      subject 'Vanilla'
      text_part { body 'plain body' }
      html_part { body '<b>html body</b>' }
    end
    assert_equal 'plain body', vanilla.text_part.body.decoded
    assert_equal '<b>html body</b>', vanilla.html_part.body.decoded
    assert_instance_of Mail::Part, vanilla.text_part
    assert_instance_of Mail::Part, vanilla.html_part
  end

  it 'builds Padrino::Mailer::Message and Padrino::Mailer::Part through mailer, deliver, and email helpers' do
    views = File.expand_path('fixtures/views', __dir__)
    Mail::TestMailer.deliveries.clear

    _, err = capture_io do
      app = Sinatra.new(Padrino::Application) do
        register Padrino::Helpers
        register Padrino::Mailer
        set :views, views
        set :delivery_method, :test
        set :mailer_defaults, from: 'default@example.com'

        mailer :sample do
          defaults subject: 'Default Subject'
          email :full do
            to 'user@example.com'
            via :test
            locals name: 'Pat'
            provides :plain, :html
            render 'multipart/basic', layout: 'sample'
          end
          email :with_string_parts do
            to 'user@example.com'
            subject 'String Parts'
            text_part 'plain string body'
            html_part '<b>html string body</b>'
          end
          email :with_partial do
            to 'user@example.com'
            subject 'Partial'
            partial 'partial/object', object: 'Pat'
          end
        end
      end

      app.deliver(:sample, :full)
      app.deliver(:sample, :with_string_parts)
      app.deliver(:sample, :with_partial)
      app.email do
        to 'quick@example.com'
        subject 'Quick'
        content_type :html
        body '<em>hi</em>'
      end
      app.email(to: 'hash@example.com', subject: 'Hash', body: 'hello')
    end

    assert_equal '', err
    assert_equal 5, Mail::TestMailer.deliveries.size
    Mail::TestMailer.deliveries.each do |delivery|
      assert_instance_of Padrino::Mailer::Message, delivery
      assert_kind_of Mail::Message, delivery
    end

    full = Mail::TestMailer.deliveries[0]
    assert_equal 2, full.parts.size
    full.parts.each do |p|
      assert_instance_of Padrino::Mailer::Part, p
      assert_kind_of Mail::Part, p
    end
    assert_equal :plain, full.parts[0].content_type
    assert_equal :html, full.parts[1].content_type

    string_parts = Mail::TestMailer.deliveries[1]
    assert_equal 'plain string body', string_parts.text_part.body.decoded
    assert_equal '<b>html string body</b>', string_parts.html_part.body.decoded

    quick = Mail::TestMailer.deliveries[3]
    assert_equal :html, quick.content_type
    assert_equal 'text/html', quick.mime_type
  ensure
    Mail::TestMailer.deliveries.clear
  end

  it 'carries all documented WARN #2604 extensions on Padrino::Mailer::Message' do
    app = Sinatra.new(Padrino::Application) do
      set :views, File.expand_path('fixtures/views', __dir__)
      set :reload_templates, true
    end

    msg = Padrino::Mailer::Message.new(app)
    assert_instance_of Padrino::Mailer::Message, msg
    assert_equal Padrino::Mailer::Message, msg.settings

    msg.provides(:plain, :html)
    assert_equal %i[plain html], msg.provides
    msg.via(:test)
    assert_instance_of Mail::TestMailer, msg.via
    msg.defaults = { from: 'a@example.com' }
    assert_equal ['a@example.com'], msg.from
    msg.locals(who: 'Pat')
    msg.content_type(:html)
    assert_equal :html, msg.content_type
    assert_equal 'text/html', msg.mime_type

    msg.text_part('plain text')
    msg.html_part('<b>html text</b>')
    assert_equal 'plain text', msg.text_part.body.decoded
    assert_equal '<b>html text</b>', msg.html_part.body.decoded

    saved_views = Padrino::Mailer::Message.views
    saved_reload = Padrino::Mailer::Message.reload_templates?
    begin
      Padrino::Mailer::Message.views = File.expand_path('fixtures/views/mailers', __dir__)
      assert_equal File.expand_path('fixtures/views/mailers', __dir__), Padrino::Mailer::Message.views
      Padrino::Mailer::Message.reload_templates = false
      refute Padrino::Mailer::Message.reload_templates?
    ensure
      Padrino::Mailer::Message.views = saved_views
      Padrino::Mailer::Message.reload_templates = saved_reload
    end
  end

  it 'keeps per-message views and shared template names isolated across concurrent threads' do
    Dir.mktmpdir do |tmp|
      views_one = File.join(tmp, 'one', 'views')
      views_two = File.join(tmp, 'two', 'views')
      {
        File.join(views_one, 'mailers', 'alpha', 'greet.erb') => 'one-alpha <%= who %>',
        File.join(views_one, 'mailers', 'beta', 'greet.erb') => 'one-beta <%= who %>',
        File.join(views_two, 'mailers', 'alpha', 'greet.erb') => 'two-alpha <%= who %>'
      }.each do |path, content|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, content)
      end

      app = Sinatra.new(Padrino::Application) do
        register Padrino::Helpers
        register Padrino::Mailer
        set :views, views_one
        set :reload_templates, false
        set :delivery_method, :test
        set :mailer_defaults, from: 'sender@example.com', to: 'recv@example.com'

        mailer(:alpha) do
          email(:greet) do |who|
            locals who: who
            render :greet
          end
        end

        mailer(:beta) do
          email(:greet) do |who|
            locals who: who
            render :greet
          end
        end
      end

      barrier = Queue.new
      threads = []
      12.times do |i|
        threads << Thread.new do
          barrier.pop
          results = []
          10.times do |j|
            case (i + j) % 3
            when 0
              msg = app.deliver(:alpha, :greet, "u#{i}-#{j}")
              results << [msg.body.to_s, "one-alpha u#{i}-#{j}"]
            when 1
              msg = app.deliver(:beta, :greet, "u#{i}-#{j}")
              results << [msg.body.to_s, "one-beta u#{i}-#{j}"]
            else
              msg = Padrino::Mailer::Message.new do
                views File.join(views_two, 'mailers')
                locals who: "u#{i}-#{j}"
                render 'alpha/greet'
              end
              results << [msg.body.to_s, "two-alpha u#{i}-#{j}"]
            end
          end
          results
        end
      end

      12.times { barrier << true }
      threads.flat_map(&:value).each do |actual, expected|
        assert_equal expected, actual
      end
    ensure
      Mail::TestMailer.deliveries.clear
    end
  end

  it 'renders ERB mail in a process without erubi' do
    views = File.expand_path('fixtures/views', __dir__)
    Dir.mktmpdir do |dir|
      stub = File.join(dir, 'stub')
      FileUtils.mkdir_p(stub)
      File.write(File.join(stub, 'erubi.rb'), "raise LoadError, 'no erubi'\n")
      script = <<~RUBY
        $LOAD_PATH.unshift #{stub.inspect}
        require 'padrino-core'
        require 'padrino-helpers'
        require 'padrino-mailer'
        app = Sinatra.new(Padrino::Application) do
          register Padrino::Mailer
          set :views, #{views.inspect}
          set :delivery_method, :test
          mailer(:sample) { email(:foo) { to 'a@example.com'; from 'b@example.com'; render 'foo' } }
        end
        app.deliver(:sample, :foo)
        app.email { to 'a@example.com'; from 'b@example.com'; body 'quick' }
        classes = Mail::TestMailer.deliveries.map { |m| m.class.name }.uniq
        print [Mail::TestMailer.deliveries.size, classes.join(','), defined?(::Erubi).nil?,
               Mail::TestMailer.deliveries.first.body.decoded.strip].join('|')
      RUBY
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: dir)
      assert status.success?, err
      assert_equal '2|Padrino::Mailer::Message|true|This is a foo message in mailers/sample dir', out.lines.last
      refute_includes err, 'Mail::Message'
      refute_includes err, 'padrino-mailer'
    end
  end

  it "uses an app's own subclass for its settings, and Padrino's message class for a part's" do
    subclass = Class.new(Padrino::Mailer::Message)
    assert_equal subclass, subclass.new.settings
    assert_equal Padrino::Mailer::Message, Padrino::Mailer::Part.new.settings
  end

  it 'keeps settings, views and locals when a message built on one thread is delivered on another' do
    Mail::TestMailer.deliveries.clear

    Dir.mktmpdir do |tmp|
      views = File.join(tmp, 'views')
      FileUtils.mkdir_p(File.join(views, 'mailers', 'threaded'))
      File.write(File.join(views, 'mailers', 'threaded', 'notice.html.erb'), '<p>Hello <%= name %></p>')

      _, err = capture_io do
        app = Sinatra.new(Padrino::Application) do
          register Padrino::Helpers
          register Padrino::Mailer
          set :views, views
          set :reload_templates, false
          set :delivery_method, :test
          set :mailer_defaults, from: 'default@example.com'

          mailer :threaded do
            email :notice do |name|
              to 'b@example.com'
              subject 'Hi'
              locals name: name
            end
          end
        end

        msg = app.registered_mailers[:threaded].messages[:notice].call('Ada')
        delivered = Thread.new do
          msg.via(:test)
          msg.content_type(:html)
          msg.instance_eval { body render('threaded/notice') }
          msg.deliver
          [msg.class, msg.settings, msg.reload_templates?]
        end.value

        assert_equal Padrino::Mailer::Message, delivered[0]
        assert_equal Padrino::Mailer::Message, delivered[1]
        refute delivered[2]
      end

      assert_equal '', err
      assert_equal 1, Mail::TestMailer.deliveries.size
      delivery = Mail::TestMailer.deliveries.first
      assert_instance_of Padrino::Mailer::Message, delivery
      assert_equal ['default@example.com'], delivery.from
      assert_equal :html, delivery.content_type
      assert_equal '<p>Hello Ada</p>', delivery.body.decoded
    end
  ensure
    Mail::TestMailer.deliveries.clear
  end

  it 'does not extend a plain Mail::Message given an app or map Symbol content_type' do
    app = Sinatra.new(Padrino::Application) do
      set :views, File.expand_path('fixtures/views', __dir__)
      set :delivery_method, :test
    end

    msg = Mail::Message.new(app)
    assert_instance_of Mail::Message, msg
    refute_respond_to msg, :render
    refute_respond_to msg, :views
    refute_respond_to msg, :locals
    refute_respond_to msg, :via
    refute msg.instance_variable_defined?(:@app)

    plain = Mail::Message.new
    plain.content_type(:html)
    refute_equal :html, plain.content_type
    refute_equal 'text/html', plain.mime_type
  end

  it 'keeps delivery settings isolated across mailers and plain Mail.new' do
    Mail::TestMailer.deliveries.clear
    recorded = []
    custom_delivery = Class.new do
      define_method(:initialize) { |_values = {}| nil }
      define_method(:deliver!) { |mail| recorded << mail }
    end

    app_a = Sinatra.new(Padrino::Application) do
      register Padrino::Mailer
      set :delivery_method, :test
      set :mailer_defaults, from: 'alpha@example.com'
      mailer(:alpha) { email(:ping) { to 'to-a@example.com'; subject 'A'; body 'from A' } }
    end

    app_b = Sinatra.new(Padrino::Application) do
      register Padrino::Mailer
      set :delivery_method, custom_delivery => {}
      set :mailer_defaults, from: 'beta@example.com'
      mailer(:beta) { email(:ping) { to 'to-b@example.com'; subject 'B'; body 'from B' } }
    end

    default_delivery_class = Mail.new.delivery_method.class
    app_a.deliver(:alpha, :ping)
    app_b.deliver(:beta, :ping)

    assert_equal 1, Mail::TestMailer.deliveries.size
    assert_equal 1, recorded.size
    assert_instance_of Padrino::Mailer::Message, Mail::TestMailer.deliveries.first
    assert_instance_of Padrino::Mailer::Message, recorded.first
    assert_equal ['alpha@example.com'], Mail::TestMailer.deliveries.first.from
    assert_equal ['beta@example.com'], recorded.first.from
    assert_instance_of Mail::TestMailer, Mail::TestMailer.deliveries.first.delivery_method
    assert_instance_of custom_delivery, recorded.first.delivery_method

    plain = Mail.new { from 'plain@example.com'; to 'dest@example.com'; body 'vanilla' }
    assert_instance_of Mail::Message, plain
    assert_equal default_delivery_class, plain.delivery_method.class
    refute_respond_to plain, :via
    refute_respond_to plain, :render
  ensure
    Mail::TestMailer.deliveries.clear
  end

  it 'lazily autoloads Mail on first message without defining _padrino_mailer' do
    Dir.mktmpdir do |dir|
      script = <<~'RUBY'
        require 'padrino-core'
        require 'padrino-mailer'
        app = Sinatra.new(Padrino::Application) do
          register Padrino::Mailer
          set :delivery_method, :test
          mailer(:ping) { email(:hi) { to 'a@example.com'; from 'b@example.com'; body 'ok' } }
        end
        before_mail = defined?(Mail).nil?
        has_setting = app.respond_to?(:_padrino_mailer)
        msg = app.deliver(:ping, :hi)
        after_mail = !defined?(Mail).nil?
        print [before_mail, has_setting, after_mail, msg.class.name, msg.body.decoded].join('|')
      RUBY
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: dir)
      assert status.success?, err
      assert_equal 'true|false|true|Padrino::Mailer::Message|ok', out.lines.last
      refute_includes err, 'Mail::Message'
      refute_includes err, 'padrino-mailer'
    end
  end

  it 'gives mailer templates the helpers an app adds, and lets it override Padrino helpers' do
    Dir.mktmpdir do |dir|
      script = <<~'RUBY'
        require 'padrino-core'
        require 'padrino-helpers'
        require 'padrino-mailer'
        require 'mail'
        module AppHelpers
          def mail_tag(name)
            "<#{name}>"
          end
        end
        module AbsoluteUrls
          def asset_path(kind, source = nil)
            "https://example.com#{super}"
          end
        end
        module Trace
          def initialize(*)
            super
            header['X-Trace'] = '1'
          end
        end
        app = Sinatra.new(Padrino::Application) do
          register Padrino::Mailer
          set :delivery_method, :test
          set :mailer_defaults, to: 'a@example.com', from: 'b@example.com'
          mailer :sample do
            email(:single) { render :erb, '<%= mail_tag(:one) %><%= asset_path(:images, "a.png") %>' }
            email(:multi) { html_part { render :erb, '<%= mail_tag(:two) %><%= asset_path(:images, "a.png") %>' } }
          end
        end
        app.email { body 'loads the message classes' }
        Mail::Message.include AppHelpers
        Mail::Message.prepend Trace
        [Padrino::Mailer::Message, Padrino::Mailer::Part].each { |mail| mail.include AbsoluteUrls }
        single = app.deliver(:sample, :single)
        multi = app.deliver(:sample, :multi)
        print [single.body, multi.html_part.body, single['X-Trace']].join('|')
      RUBY
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: dir)
      assert status.success?, err
      assert_match(%r{\A&lt;one&gt;https://example\.com/images/a\.png[^|]*\|&lt;two&gt;https://example\.com/images/a\.png[^|]*\|1\z}, out.lines.last)
    end
  end

  it 'makes a Padrino part of the text given to text_part= and html_part=' do
    message = Padrino::Mailer::Message.new
    message.text_part = 'plain'
    message.html_part = '<b>html</b>'
    assert_equal [Padrino::Mailer::Part] * 2, message.parts.map(&:class)
    assert_equal(['plain', '<b>html</b>'], message.parts.map { |part| part.body.decoded })
  end

  it 'logs a delivery with its recipients and source' do
    log = StringIO.new
    saved_logger = Padrino.logger
    Padrino.logger = Logger.new(log)
    message = Padrino::Mailer::Message.new do
      from 'a@example.com'
      to 'b@example.com'
      body 'logged body'
      delivery_method :test
    end
    message.deliver
    assert_includes log.string, 'Sending email to: b@example.com'
    assert_includes log.string, '  logged body'
  ensure
    Padrino.logger = saved_logger
  end
end
