require File.expand_path('padrino-core/lib/padrino-core/version.rb', __dir__)

source 'https://rubygems.org'

if ENV['AS_VERSION']
  gem 'activesupport', "~> #{ENV['AS_VERSION']}"
end

group :db do
  gem 'activerecord', platforms: [:mri]
  gem 'jdbc-sqlite3', '~> 3.7.2', platform: :jruby
  gem 'sequel'
  if RUBY_VERSION < '3.1'
    gem 'sqlite3', '~> 1.7', platforms: [:mri]
  elsif RUBY_VERSION < '3.2'
    gem 'sqlite3', platforms: [:mri]
  else
    gem 'sqlite3', '>= 2.10.2', platforms: [:mri]
  end
end

group :development do
  if ENV['SINATRA_VERSION']
    puts "=> Using Sinatra version ~> #{ENV['SINATRA_VERSION']}"
    gem 'sinatra', "~> #{ENV['SINATRA_VERSION']}"
  elsif ENV['SINATRA_EDGE']
    puts '=> Using sinatra edge'
    gem 'sinatra', git: 'https://github.com/sinatra/sinatra.git', branch: 'main'
    gem 'rack-protection', git: 'https://github.com/sinatra/sinatra.git', branch: 'main'
  end

  gem 'liquid',    '>= 4.0.4'
  gem 'slim',      '>= 1.3.0'

  if ENV['HAML_ENGINE'] == 'hamlit'
    puts '=> Using Hamlit Haml engine'
    gem 'hamlit'
  elsif ENV['HAML_VERSION']
    puts "=> Using Haml version ~> #{ENV['HAML_VERSION']}"
    gem 'haml', "~> #{ENV['HAML_VERSION']}"
  else
    gem 'haml', '>= 5'
  end

  if ENV['ERB_ENGINE'] == 'stdlib'
    puts '=> Using stdlib ERB engine'
  else
    gem 'erubi', '>= 1.6.1'
  end

  gem 'builder',          '>= 2.1.2'
  gem 'logger',           '>= 1.6'
  gem 'minitest',         '>= 4.0'
  gem 'minitest-mock',    '>= 1.0' if RUBY_VERSION >= '3.1'
  gem 'mocha',            '>= 2.0'
  gem 'nokogiri',         '>= 1.13'
  gem 'ostruct',          '>= 0.6'
  gem 'rack',             '~> 3'
  gem 'rackup',           '~> 2.1'
  gem 'rack-test',        '~> 2.1'
  gem 'rake',             '>= 10.5.0'
  gem 'rb-readline',      '~> 0.4.2'
  gem 'rubocop',          '~> 1.92.0', platforms: [:mri]
  gem 'rubocop-minitest', '~>0.34.4', platforms: [:mri]
  gem 'webmock',          '~> 3.19'
  gem 'yard',             '>= 0.7.2'

  platforms :jruby do
    gem 'jruby-openssl'
  end
end

load File.expand_path('padrino/subgems.rb', __dir__)
PADRINO_GEMS.each_key do |name|
  gem name, path: File.expand_path("../#{name}", __FILE__)
end
