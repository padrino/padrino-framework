require_relative 'helper'
require 'open3'

describe "Padrino's message and the mail gem's" do
  # A process of its own, where this file has loaded nothing.
  def run_script(script, *options)
    Dir.mktmpdir do |dir|
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', *options, '-e', script, chdir: dir)
      assert status.success?, err
      [out.lines.last, err]
    end
  end

  it "should leave the mail gem's as it is" do
    out, err = run_script(<<~'RUBY', '-w')
      require 'mail'
      require 'padrino-core'
      require 'padrino-helpers'
      state = lambda do
        [Mail::Message, Mail::Part].map do |mail|
          methods = [mail, mail.singleton_class].flat_map { |owner| (owner.instance_methods + owner.private_instance_methods).map { |name| owner.instance_method(name) }.map { |method| [method.name, method.owner, method.source_location] } }
          [mail.ancestors, mail.constants, mail.instance_variables, methods]
        end
      end
      before = state.call
      require 'padrino-mailer'
      app = Sinatra.new(Padrino::Application) do
        register Padrino::Helpers
        register Padrino::Mailer
        set :delivery_method, :test
        mailer(:sample) { email(:hello) { to 'a@example.com'; from 'b@example.com'; html_part { body erb('<%= 1 + 1 %>') }; add_file filename: 'a.csv', content: 'x' } }
      end
      app.deliver(:sample, :hello)
      app.email { to 'a@example.com'; from 'b@example.com'; provides :plain; content_type :html; body 'b' }
      print [Mail::TestMailer.deliveries.size, state.call == before].join('|')
    RUBY
    assert_equal '2|true', out
    refute_match(/padrino-mailer.*method redefined/, err)
  end

  it "should be the mail gem's own from Mail.new and a kind of it from a mailer" do
    mock_app do
      register Padrino::Mailer
      set :delivery_method, :test
    end
    message = @app.email { to 'a@example.com'; from 'b@example.com'; text_part 'text'; html_part { body 'html' } }
    assert_kind_of Mail::Message, message
    message.parts.each { |part| assert_kind_of Mail::Part, part }
    plain = Mail.new { content_type 'text/html'; body 'html' }
    assert_instance_of Mail::Message, plain
    assert_equal 'text/html', plain.content_type
    assert_equal :html, Padrino::Mailer::Message.new { content_type 'text/html' }.content_type
  end

  it "should leave an app's own Message and Part alone" do
    out, = run_script(<<~'RUBY')
      require 'padrino-core'
      require 'padrino-mailer'
      class Message; end
      class Part; end
      registering = Class.new(Padrino::Application) { register Padrino::Mailer }
      including = Class.new(Padrino::Application) { include Padrino::Mailer }
      apps = [registering, including, registering.singleton_class, including.singleton_class]
      found = apps.map { |app| [app.const_get(:Message), app.const_get(:Part)] }
      helpers = [registering, including].map { |app| app.respond_to?(:mailer) && app.method_defined?(:email) }
      print [found.uniq, helpers].inspect
    RUBY
    assert_equal '[[[Message, Part]], [true, true]]', out
  end

  it 'should give helpers to the emails of every app, their parts included' do
    out, = run_script(<<~'RUBY')
      require 'padrino-core'
      require 'padrino-helpers'
      require 'padrino-mailer'
      Padrino::Mailer.helpers(Module.new { def shout(text); text.upcase; end }) { def signature; 'The team'; end }
      Padrino::Mailer.helpers(Module.new { def number_to_currency(number); "#{super} net"; end })
      app = Sinatra.new(Padrino::Application) { register Padrino::Mailer; set :delivery_method, :test }
      message = app.email do
        to 'a@example.com'
        from 'b@example.com'
        subject shout('hi')
        text_part { body erb('<%= signature %> <%= number_to_currency(5) %>') }
        html_part { body erb('<b><%= shout(signature) %></b>') }
      end
      print [message.subject, message.text_part.body.to_s, message.html_part.body.to_s, Mail.new.respond_to?(:signature)].inspect
    RUBY
    assert_equal '["HI", "The team $5.00 net", "<b>THE TEAM</b>", false]', out
  end

  it 'should find a template that changed its engine while the app reloads templates' do
    Dir.mktmpdir do |views|
      folder = File.join(views, 'mailers', 'sample')
      FileUtils.mkdir_p(folder)
      File.write(File.join(folder, 'hello.erb'), 'from erb')
      mock_app do
        register Padrino::Mailer
        set :views, views
        set :reload_templates, true
        set :delivery_method, :test
        mailer(:sample) { email(:hello) { to 'a@example.com'; from 'b@example.com'; render 'hello' } }
      end
      assert_equal 'from erb', @app.deliver(:sample, :hello).body.to_s
      FileUtils.rm(File.join(folder, 'hello.erb'))
      File.write(File.join(folder, 'hello.haml'), '= "from haml"')
      assert_equal 'from haml', @app.deliver(:sample, :hello).body.to_s.chomp
    end
  end

  it 'should give templates the helpers that an app includes' do
    out, = run_script(<<~'RUBY')
      require 'padrino-core'
      require 'padrino-helpers'
      require 'padrino-mailer'
      require 'mail'
      module Shout
        def shout(text)
          text.upcase
        end
      end
      module Absolute
        def asset_path(*)
          "https://example.com#{super}"
        end
      end
      Mail::Message.include Shout
      Padrino::Mailer::Message.include Absolute
      Padrino::Mailer::Part.include Absolute
      app = Sinatra.new(Padrino::Application) do
        register Padrino::Mailer
        set :delivery_method, :test
      end
      template = '<%= shout("hi") %> <%= asset_path(:images, "a.png")[/[^?]+/] %>'
      email = app.email { to 'a@example.com'; from 'b@example.com'; body erb(template) }
      parts = app.email { to 'a@example.com'; from 'b@example.com'; html_part { body erb(template) } }
      print [email.body, parts.html_part.body].join('|')
    RUBY
    assert_equal(['HI https://example.com/images/a.png'] * 2, out.split('|'))
  end

  it 'should change after a mailer built it, in another thread and as a copy' do
    mock_app do
      register Padrino::Mailer
      set :delivery_method, :test
      set :mailer_defaults, to: 'a@example.com', from: 'b@example.com'
      mailer(:sample) { email(:hello) }
    end
    message = @app.registered_mailers[:sample].messages[:hello].call
    Thread.new do
      message.locals(name: 'Bob')
      message.content_type(:html)
      message.body(message.erb('Hi <%= name %>'))
      message.dup.deliver
    end.join
    email = Mail.new(pop_last_delivery.encoded)
    assert_equal ['text/html', 'Hi Bob'], [email.mime_type, email.decoded]
  end

  it 'should render the blocks of a part\'s template without erubi, and give its helpers the settings of messages' do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'views', 'mailers'))
      File.write(File.join(dir, 'erubi.rb'), "raise LoadError, 'no erubi'\n")
      File.write(File.join(dir, 'views', 'mailers', 'note.html.erb'),
                 '<% content_for :end do %>Bye <%= name %><% end %><%= yield_content :end %>|<%= image_tag "a.png" %>')
      out, = run_script(<<~RUBY)
        $LOAD_PATH.unshift #{dir.inspect}
        require 'padrino-core'
        require 'padrino-helpers'
        require 'padrino-mailer'
        Padrino::Mailer::Message.set :uri_root, '/shop'
        Padrino::Mailer::Message.set :asset_stamp, false
        app = Sinatra.new(Padrino::Application) do
          register Padrino::Mailer
          set :views, #{File.join(dir, 'views').inspect}
          set :delivery_method, :test
        end
        whole = app.email { to 'a@example.com'; from 'b@example.com'; content_type :html; locals name: 'A & B'; render 'note' }
        part = app.email { to 'a@example.com'; from 'b@example.com'; html_part { locals name: 'A & B'; render 'note' } }.html_part
        print [defined?(Erubi).inspect, part.body.to_s == whole.body.to_s, part.body].join('|')
      RUBY
      assert_equal 'nil|true|Bye A &amp; B|<img src="/shop/images/a.png" alt="A" />', out.strip
    end
  end

  it 'should render ERB without erubi' do
    views = File.expand_path('fixtures/views', __dir__)
    Dir.mktmpdir do |stub|
      File.write(File.join(stub, 'erubi.rb'), "raise LoadError, 'no erubi'\n")
      File.write(File.join(stub, 'any.erb'), "<%= 'A & B' %>")
      File.write(File.join(stub, 'name.plain.erb'), "<%= 'A & B' %><%= nil %> <%= 1 %>")
      out, = run_script(<<~RUBY)
        $LOAD_PATH.unshift #{stub.inspect}
        require 'padrino-core'
        require 'padrino-helpers'
        require 'padrino-mailer'
        app = Sinatra.new(Padrino::Application) do
          register Padrino::Mailer
          set :views, #{views.inspect}
          set :delivery_method, :test
          mailer(:sample) { email(:foo) { to 'a@example.com'; from 'b@example.com'; render 'foo' } }
          mailer(:named) { %w[any name].each { |file| email(file) { to 'a@example.com'; from 'b@example.com'; views #{stub.inspect}; render "/\#{file}" } } }
        end
        app.deliver(:sample, :foo)
        %w[any name].each { |file| app.deliver(:named, file) }
        print [defined?(Erubi).inspect, Mail::TestMailer.deliveries.map { |mail| mail.body.to_s.strip }].join('|')
      RUBY
      assert_equal 'nil|This is a foo message in mailers/sample dir|A &amp; B|A & B 1', out.strip
    end
  end

  it 'should log the mail a mailer sends' do
    log = StringIO.new
    logger = Padrino.logger
    Padrino.logger = Logger.new(log)
    mock_app do
      register Padrino::Mailer
      set :delivery_method, :test
    end
    @app.email(to: 'a@example.com', from: 'b@example.com', body: 'logged body')
    assert_includes log.string, 'Sending email to: a@example.com'
    assert_includes log.string, '  logged body'
  ensure
    Padrino.logger = logger
  end
end
