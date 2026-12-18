# Boots the Padrino project in the current directory and serves requests for test_legacy_admin.rb, which
# runs it in a separate process under the repository's bundle. Each command is one JSON line on stdin;
# each answer is one JSON line on file descriptor 3.
# Development, as `padrino start` and `padrino g` run by default; the generated config/apps.rb turns CSRF
# protection off only in the test environment.
ENV['RACK_ENV'] = 'development'
answers = IO.new(3, 'w')
require 'json'
require 'rack/test'
require 'sequel'
require 'erubi'

# bcrypt isn't bundled for the tests, so this stands in for the BCrypt::Password the account model uses.
module BCrypt
  class Password < String
    def self.create(secret)
      new("hashed:#{secret}")
    end

    def ==(other)
      super("hashed:#{other}")
    end
    alias is_password? ==
  end
end

Sequel.extension :migration
Sequel.sqlite('db/legacy_development.db') { |db| Sequel::Migrator.run(db, 'db/migrate') }
require File.expand_path('config/boot')

browser = Rack::Test::Session.new(Padrino.application)
$stdin.each_line do |line|
  command = JSON.parse(line)
  answer =
    begin
      case command['do']
      when 'request'
        browser.custom_request(command['method'], command['path'], command['params'])
        response = browser.last_response
        raised = browser.last_request.env['sinatra.error']
        { 'status' => response.status, 'location' => response.location, 'body' => response.body.dup.force_encoding(Encoding::UTF_8),
          'raised' => raised && "#{raised.class}: #{raised.message}" }
      when 'ruby'
        { 'value' => TOPLEVEL_BINDING.eval(command['code'], 'legacy_admin_command') }
      else
        { 'error' => "unknown command #{command['do'].inspect}" }
      end
    rescue StandardError => e
      { 'error' => ["#{e.class}: #{e.message}", *e.backtrace.first(15)].join("\n") }
    end
  answers.puts(JSON.generate(answer))
  answers.flush
end
