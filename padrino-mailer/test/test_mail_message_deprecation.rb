require_relative 'helper'
require 'open3'
require 'tmpdir'
require 'fileutils'

describe 'Mail::Message deprecation' do
  def deprecation
    "Using Padrino's extensions on Mail::Message is deprecated"
  end

  def run_script(script)
    Dir.mktmpdir do |dir|
      env = { 'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__) }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: dir)
      assert status.success?, err
      [out.lines.last, err]
    end
  end

  it 'should stay silent for every Padrino mailer flow and keep message.class == Mail::Message' do
    views = File.expand_path('fixtures/views', __dir__)
    out, err = run_script(<<~RUBY)
      require 'padrino-core'
      require 'padrino-helpers'
      require 'padrino-mailer'
      app = Sinatra.new(Padrino::Application) do
        register Padrino::Helpers
        register Padrino::Mailer
        set :views, #{views.inspect}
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
          email :with_parts do
            to 'user@example.com'
            subject 'Parts'
            text_part { body 'plain body' }
            html_part { body '<b>html body</b>' }
            add_file filename: 'hello.txt', content: 'hi'
          end
          email :with_partial do
            to 'user@example.com'
            subject 'Partial'
            partial 'partial/object', object: 'Pat'
          end
        end
      end

      app.deliver(:sample, :full)
      app.deliver(:sample, :with_parts)
      app.deliver(:sample, :with_partial)
      app.email do
        to 'quick@example.com'
        subject 'Quick'
        content_type :html
        body '<em>hi</em>'
      end

      classes = Mail::TestMailer.deliveries.map(&:class).uniq
      print [Mail::TestMailer.deliveries.size, classes == [Mail::Message]].join(':')
    RUBY
    assert_equal '4:true', out
    refute_includes err, deprecation
  end

  it 'should stay silent for plain vanilla Mail::Message usage' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-core'
      require 'padrino-helpers'
      require 'padrino-mailer'
      require 'padrino-mailer/mime'
      require 'padrino-mailer/ext'
      msg = Mail::Message.new do
        from 'a@example.com'
        to 'b@example.com'
        subject 'Plain'
        content_type 'text/plain'
        part content_type: 'text/plain', body: 'hello'
      end
      print msg.parts.first.body.decoded
    RUBY
    assert_equal 'hello', out
    refute_includes err, deprecation
  end

  it 'should stay silent when a Padrino-built message is used in another thread' do
    out, err = run_script(<<~'RUBY')
      require 'padrino-core'
      require 'padrino-helpers'
      require 'padrino-mailer'
      app = Sinatra.new(Padrino::Application) do
        register Padrino::Helpers
        register Padrino::Mailer
        set :delivery_method, :test
        mailer :threaded do
          email :notice do
            from 'a@example.com'
            to 'b@example.com'
            subject 'Hi'
          end
        end
      end

      msg = app.registered_mailers[:threaded].messages[:notice].call
      Thread.new do
        msg.locals(who: 'world')
        msg.content_type(:html)
        msg.text_part { body 'plain' }
        msg.html_part { body '<b>html</b>' }
        msg.via(:test)
        msg.deliver
      end.join
      print [Mail::TestMailer.deliveries.size, msg.class == Mail::Message].join(':')
    RUBY
    assert_equal '1:true', out
    refute_includes err, deprecation
  end

  [
    ['provides', 'm = Mail::Message.new; m.provides(:plain, :html); m.provides(:plain); print m.provides.inspect', '[:plain]'],
    ['views', 'm = Mail::Message.new; m.views("/tmp"); print "ok"', 'ok'],
    ['locals', 'm = Mail::Message.new; m.locals(a: 1); print "ok"', 'ok'],
    ['via', 'm = Mail::Message.new; m.via(:test); print m.via.class.name', 'Mail::TestMailer'],
    ['defaults=', 'm = Mail::Message.new; m.defaults = { from: "a@b.com" }; print m.from.first', 'a@b.com'],
    ['render', 'm = Mail::Message.new { body erb("<%= 1 + 1 %>") }; print m.body.decoded', '2'],
    ['settings', 'm = Mail::Message.new; print m.settings == Mail::Message', 'true'],
    ['Mail::Message.new(app)', 'app = Sinatra.new(Padrino::Application); m = Mail::Message.new(app); print m.class.name', 'Mail::Message'],
    ['content_type(Symbol)', 'm = Mail::Message.new; m.content_type(:html); print m.content_type', 'html'],
    ['text_part with a String', 'm = Mail::Message.new; m.text_part("hi"); print m.text_part.body.decoded', 'hi'],
    ['html_part with a String', 'm = Mail::Message.new; m.html_part("<b>hi</b>"); print m.html_part.body.decoded', '<b>hi</b>'],
    ['Mail::Message.views=', 'Mail::Message.views = "/tmp"; print Mail::Message.views', '/tmp'],
    ['Mail::Message.reload_templates=', 'Mail::Message.reload_templates = false; print Mail::Message.reload_templates?', 'false']
  ].each do |label, snippet, expected|
    it "should warn once per process when calling #{label} on a direct Mail::Message" do
      out, err = run_script(<<~RUBY)
        require 'padrino-core'
        require 'padrino-helpers'
        require 'padrino-mailer'
        require 'padrino-mailer/mime'
        require 'padrino-mailer/ext'
        $VERBOSE = nil
        #{snippet}
        Mail::Message.new.provides(:plain)
      RUBY
      assert_equal expected, out
      assert_equal 1, err.scan(deprecation).size, err
      assert_includes err, 'Padrino 1.0'
      assert_includes err, '(first used at -e:7)'
    end
  end

  it 'should name the caller, not an installed padrino-helpers, as the first use' do
    Dir.mktmpdir do |tmp|
      # Loaded features are real paths, and the temporary folder can be behind a symlink (as on macOS).
      helpers = File.join(File.realpath(tmp), 'gems', 'padrino-helpers-9.9.9')
      FileUtils.mkdir_p(helpers)
      FileUtils.cp_r(File.expand_path('../../padrino-helpers/lib', __dir__), helpers)
      out, err = run_script(<<~RUBY)
        $LOAD_PATH.unshift #{File.join(helpers, 'lib').inspect}
        require 'padrino-core'
        require 'padrino-helpers'
        require 'padrino-mailer'
        require 'padrino-mailer/mime'
        require 'padrino-mailer/ext'
        $VERBOSE = nil
        m = Mail::Message.new
        m.form_tag('/x') { 'y' }
        print $LOADED_FEATURES.any? { |f| f.start_with?(#{helpers.inspect}) }
      RUBY
      assert_equal 'true', out
      assert_equal 1, err.scan(deprecation).size, err
      assert_includes err, '(first used at -e:9)'
    end
  end

  it 'should stay silent for a Padrino mailer rendering ERB without erubi' do
    views = File.expand_path('fixtures/views', __dir__)
    Dir.mktmpdir do |stub|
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
        print Mail::TestMailer.deliveries.size
      RUBY
      out, err = run_script(script)
      assert_equal '2', out
      refute_includes err, deprecation
    end
  end

  it 'should not warn when the mail gem makes a part of the body for a file' do
    out, err = run_script(<<~RUBY)
      require 'padrino-core'
      require 'padrino-helpers'
      require 'padrino-mailer'
      require 'padrino-mailer/mime'
      require 'padrino-mailer/ext'
      $VERBOSE = nil
      app = Class.new(Padrino::Application) do
        register Padrino::Mailer
        set :delivery_method, :test
        mailer(:sample) { email(:file) { from 'd@e.f'; to 'a@b.c'; body 'hi'; add_file filename: 'a.csv', content: 'x' } }
      end
      app.deliver(:sample, :file)
      own = Mail.new { body 'own'; add_file filename: 'a.csv', content: 'x' }
      print [Mail::TestMailer.deliveries.last, own].map { |m| m.parts.first.decoded }.join('|')
    RUBY
    assert_equal 'hi|own', out
    refute_includes err, deprecation
  end

  it "should not warn for the mail gem's own text_part and html_part blocks" do
    out, err = run_script(<<~RUBY)
      require 'padrino-core'
      require 'padrino-helpers'
      require 'padrino-mailer'
      require 'padrino-mailer/mime'
      require 'padrino-mailer/ext'
      $VERBOSE = nil
      m = Mail::Message.new do
        text_part { body 'hi' }
        html_part { body '<b>hi</b>' }
      end
      print [m.text_part.body.decoded, m.html_part.body.decoded].join('|')
    RUBY
    assert_equal 'hi|<b>hi</b>', out
    refute_includes err, deprecation
  end

  it 'should warn once per process when calling partial on a direct Mail::Message' do
    views = File.expand_path('fixtures/views/mailers', __dir__)
    out, err = run_script(<<~RUBY)
      require 'padrino-core'
      require 'padrino-helpers'
      require 'padrino-mailer'
      require 'padrino-mailer/mime'
      require 'padrino-mailer/ext'
      $VERBOSE = nil
      m = Mail::Message.new
      m.instance_variable_set(:@_views, #{views.inspect})
      m.send(:partial, 'partial/object', object: 'Pat')
      m.send(:partial, 'partial/object', object: 'Pat')
      print m.body.decoded.strip
    RUBY
    assert_equal 'Object Pat<br>', out
    assert_equal 1, err.scan(deprecation).size, err
    assert_includes err, 'Padrino 1.0'
  end
end
