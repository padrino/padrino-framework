apply_component_for(:rspec, :test)

CUCUMBER_SETUP = <<~TEST unless defined?(CUCUMBER_SETUP)
  RACK_ENV = 'test' unless defined?(RACK_ENV)
  require_relative '../../config/boot'
  Padrino.mounted_apps.each { |app| Padrino.require_dependencies(File.join(app.app_root, '{helpers.rb,helpers/**/*.rb}')) }

  require 'capybara/cucumber'
  require 'rspec/expectations'

  ##
  # You can handle all padrino applications using instead:
  #   Padrino.application
  Capybara.app = CLASS_NAME.tap { |app|  }
TEST

CUCUMBER_YML = <<~TEST unless defined?(CUCUMBER_YML)
  # Cucumber 12 always fails on undefined and pending steps; older versions need --strict for that.
  <% strict = Gem::Version.new(Cucumber::VERSION) < Gem::Version.new('12') ? '--strict ' : '' %>
  default: <%= strict %>--tags 'not @wip' features
  html_report: <%= strict %>--tags 'not @wip' --format html --out=features_report.html features
TEST

CUCUMBER_FEATURE = <<~TEST unless defined?(CUCUMBER_FEATURE)
  Feature: Addition
    In order to avoid silly mistakes
    As a math idiot
    I want to be told the sum of two numbers

    Scenario: Add two numbers
      Given I visit the calculator page
      And I fill in '50' for 'first'
      And I fill in '70' for 'second'
      When I press 'Add'
      Then I should see 'Answer: 120'
TEST

CUCUMBER_STEP = <<~TEST unless defined?(CUCUMBER_STEP)
  Given /^I visit the calculator page$/ do
    visit '/add'
  end

  Given /^I fill in '(.*)' for '(.*)'$/ do |value, field|
    fill_in(field, with: value)
  end

  When /^I press '(.*)'$/ do |name|
    click_button(name)
  end

  Then /^I should see '(.*)'$/ do |text|
    page.should have_content(text)
  end
TEST

CUCUMBER_URL = <<~TEST unless defined?(CUCUMBER_URL)
  module Cucumber
    module Web
      module URLs
        def url_for(*names)
          return Capybara.app.url_for(*names) if Capybara.app.respond_to?(:url_for)

          # Here Capybara.app is Padrino.application, which has them all. The one at '/' comes first, so
          # that a name it shares with the admin is its own.
          # For another application's page, ask that one by its class, as in: visit Demo::Admin.url(:posts, :index)
          error = nil
          Padrino.mounted_apps.partition { |mounted| mounted.uri_root == '/' }.flatten.each do |mounted|
            return mounted.app_obj.url_for(*names) if mounted.app_obj.respond_to?(:url_for)
          rescue Padrino::Routing::UnrecognizedException
            next
          rescue Mustermann::ExpandError => e
            error ||= e # the parameters don't fit this application's route
          end
          raise error || Padrino::Routing::UnrecognizedException.new("Route mapping for url(\#{names.inspect}) could not be found")
        end
        alias_method :url, :url_for

        def absolute_url_for(*names)
          "http://www.example.com" + url_for(*names)
        end
        alias_method :absolute_url, :absolute_url_for
      end
    end
  end

  World(Cucumber::Web::URLs)
TEST

def setup_test
  require_dependencies 'rack-test', require: 'rack/test', group: 'test'
  require_dependencies 'cucumber', version: '>= 3.0', group: 'test'
  require_dependencies 'capybara', group: 'test'
  # A --lean project has no app yet.
  env = options[:lean] ? CUCUMBER_SETUP.sub('CLASS_NAME.tap { |app|  }', 'defined?(CLASS_NAME) ? CLASS_NAME : Padrino.application') : CUCUMBER_SETUP
  insert_test_suite_setup env, path: 'features/support/env.rb'
  reapplying = reapplying_component?(:test)
  create_file destination_root('features/support/url.rb'), CUCUMBER_URL, skip: reapplying
  unless reapplying
    create_file destination_root('features/add.feature'), CUCUMBER_FEATURE
    create_file destination_root('features/step_definitions/add_steps.rb'), CUCUMBER_STEP
  end
  create_file destination_root('cucumber.yml'), CUCUMBER_YML, skip: reapplying
  require_dependencies 'rspec', group: 'test'
  insert_test_suite_setup RSPEC_SETUP, path: 'spec/spec_helper.rb'
  create_file destination_root('spec/spec.rake'), RSPEC_RAKE, skip: reapplying
end
