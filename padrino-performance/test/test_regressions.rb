require_relative 'helper'
require 'fileutils'
require 'tmpdir'
if RUBY_ENGINE == 'ruby'
  require 'rack/mock'
  require 'padrino-core'
  require 'padrino-helpers'
  require 'padrino-mailer'
end

module PerformanceRegressionHelpers
  module_function

  def require_mri!(test)
    test.skip("requires CRuby (running #{RUBY_ENGINE})") unless RUBY_ENGINE == 'ruby'
  end

  def require_pinned_ruby!(test)
    require_mri!(test)
    test.skip("allocation overhead check is pinned to Ruby 3.3 (running #{RUBY_VERSION})") unless RUBY_VERSION.start_with?('3.3.')
  end

  def allocations_per_request(mock_request, path, count)
    GC.start
    before = GC.stat(:total_allocated_objects)
    count.times { mock_request.get(path) }
    (GC.stat(:total_allocated_objects) - before).to_f / count
  end

  def count_regexp_calls(&block)
    calls = 0
    trace = TracePoint.new(:c_call) do |tp|
      calls += 1 if tp.defined_class == Regexp || (tp.defined_class == String && %i[match match? =~].include?(tp.method_id))
    end
    trace.enable(&block)
    calls
  end

  def count_template_compilations(&block)
    compilations = 0
    trace = TracePoint.new(:call) do |tp|
      compilations += 1 if tp.defined_class == Tilt::Template && tp.method_id == :initialize
    end
    result = trace.enable(&block)
    [result, compilations]
  end

  def count_directory_listings(&block)
    listings = 0
    trace = TracePoint.new(:call, :c_call) do |tp|
      listings += 1 if tp.defined_class == Dir.singleton_class && %i[glob []].include?(tp.method_id)
    end
    trace.enable(&block)
    listings
  end

  def build_route_app(route_count)
    paths = Array.new(route_count) { |i| "/#{i.to_s(36).rjust(2, '0')}/item" }
    app = Sinatra.new(Padrino::Application) do
      set :environment, :test
      disable :logging, :protection, :sessions
      paths.each do |route_path|
        get(route_path) { route_path }
      end
    end
    [app, paths]
  end

  def build_allocation_apps
    sinatra_app = Sinatra.new do
      set :environment, :test
      disable :logging, :protection, :sessions
      get('/ok') { 'ok' }
      get('/items/:id') { "item:#{params[:id]}:#{params[:q]}" }
    end

    padrino_app = Sinatra.new(Padrino::Application) do
      set :environment, :test
      disable :logging, :protection, :sessions
      get('/ok') { 'ok' }
      get('/items/:id') { "item:#{params[:id]}:#{params[:q]}" }
    end

    [Rack::MockRequest.new(sinatra_app), Rack::MockRequest.new(padrino_app)]
  end

  def with_temp_views
    dir = Dir.mktmpdir('padrino-perf-views')
    FileUtils.mkdir_p(File.join(dir, 'layouts'))
    FileUtils.mkdir_p(File.join(dir, 'mailers', 'sample'))
    File.write(File.join(dir, 'layouts', 'application.erb'), '<html><%= yield %></html>')
    File.write(File.join(dir, 'show.erb'), 'Show <%= id %>')
    File.write(File.join(dir, 'hello.erb'), 'Hello <%= name %>')
    File.write(File.join(dir, 'mailers', 'sample', 'welcome.erb'), 'Welcome <%= name %>')
    yield dir
  ensure
    FileUtils.remove_entry(dir) if dir && File.exist?(dir)
  end

  def with_quiet_logger
    previous_level = Padrino.logger.level
    Padrino.logger.level = Padrino::Logger::Levels[:fatal]
    yield
  ensure
    Padrino.logger.level = previous_level
    Mail::TestMailer.deliveries.clear if defined?(Mail::TestMailer)
  end
end

describe 'Padrino Performance Regressions' do
  # 2 to 18 objects more than Sinatra when this was written; the ceiling leaves room for small changes.
  describe 'per-request allocation overhead' do
    it 'stays within ceiling above bare Sinatra for static, param, and 404 requests' do
      PerformanceRegressionHelpers.require_pinned_ruby!(self)

      sinatra_req, padrino_req = PerformanceRegressionHelpers.build_allocation_apps
      cases = [
        ['/ok', 200],
        ['/items/42?q=1', 200],
        ['/missing', 404]
      ]

      cases.each do |path, expected_status|
        20.times do
          assert_equal expected_status, sinatra_req.get(path).status
          assert_equal expected_status, padrino_req.get(path).status
        end

        sinatra_allocs = PerformanceRegressionHelpers.allocations_per_request(sinatra_req, path, 200)
        padrino_allocs = PerformanceRegressionHelpers.allocations_per_request(padrino_req, path, 200)
        overhead = padrino_allocs - sinatra_allocs

        assert_operator(
          overhead, :<=, 30.0,
          format(
            'Expected Padrino overhead on %s to be <= 30 objects/req (got %.1f: padrino=%.1f, sinatra=%.1f)',
            path, overhead, padrino_allocs, sinatra_allocs
          )
        )
      end
    end
  end

  describe 'heap retention' do
    it 'does not retain objects per request across distinct URLs, queries, and 404 paths' do
      PerformanceRegressionHelpers.require_mri!(self)

      PerformanceRegressionHelpers.with_temp_views do |views_dir|
        app = Sinatra.new(Padrino::Application) do
          set :environment, :test
          disable :logging, :protection, :sessions
          disable :reload_templates
          set :views, views_dir
          register Padrino::Rendering

          get('/items/:id') { "item:#{params[:id]}:#{params[:q]}" }
          get('/views/:id') { render :show, locals: { id: params[:id] } }
        end

        request = Rack::MockRequest.new(app)

        50.times do |i|
          assert_equal 200, request.get("/items/w#{i}?q=w#{i}").status
          assert_equal 200, request.get("/views/w#{i}?q=w#{i}").status
          assert_equal 404, request.get("/missing-w#{i}/path?q=m#{i}").status
        end

        2.times { GC.start(full_mark: true, immediate_sweep: true) }
        before = GC.stat(:heap_live_slots)

        iterations = 500
        iterations.times do |i|
          request.get("/items/u#{i}?q=v#{i}")
          request.get("/views/u#{i}?q=v#{i}")
          request.get("/missing-#{i}/path?q=m#{i}")
        end

        2.times { GC.start(full_mark: true, immediate_sweep: true) }
        after = GC.stat(:heap_live_slots)

        total_requests = iterations * 3
        retained_per_request = (after - before).to_f / total_requests

        assert_operator(
          retained_per_request, :<, 0.25,
          format(
            'Expected < 0.25 retained live objects/req (got %.4f: delta=%d across %d requests, %d -> %d)',
            retained_per_request, after - before, total_requests, before, after
          )
        )
      end
    end
  end

  describe 'router prefix-index scaling' do
    it 'tries about as many route patterns for 1000 distinct-prefix routes compared to 50' do
      PerformanceRegressionHelpers.require_mri!(self)

      small_app, small_paths = PerformanceRegressionHelpers.build_route_app(50)
      large_app, large_paths = PerformanceRegressionHelpers.build_route_app(1000)

      small_req = Rack::MockRequest.new(small_app)
      large_req = Rack::MockRequest.new(large_app)

      assert_equal 200, small_req.get(small_paths.first).status
      assert_equal 200, large_req.get(large_paths.first).status

      small_hit_calls = PerformanceRegressionHelpers.count_regexp_calls do
        assert_equal 200, small_req.get(small_paths.last).status
      end
      large_hit_calls = PerformanceRegressionHelpers.count_regexp_calls do
        assert_equal 200, large_req.get(large_paths.last).status
      end

      assert_operator(
        large_hit_calls, :<=, small_hit_calls + 5,
        "Expected O(1) regexp calls for last route (50 routes: #{small_hit_calls}, 1000 routes: #{large_hit_calls})"
      )

      small_miss_calls = PerformanceRegressionHelpers.count_regexp_calls do
        assert_equal 404, small_req.get('/zz/missing').status
      end
      large_miss_calls = PerformanceRegressionHelpers.count_regexp_calls do
        assert_equal 404, large_req.get('/zz/missing').status
      end

      assert_operator(
        large_miss_calls, :<=, small_miss_calls + 5,
        "Expected O(1) regexp calls for 404 path (50 routes: #{small_miss_calls}, 1000 routes: #{large_miss_calls})"
      )
    end
  end

  describe 'template compilation caching' do
    it 'compiles a view and layout once when reload_templates is disabled' do
      PerformanceRegressionHelpers.require_mri!(self)

      PerformanceRegressionHelpers.with_temp_views do |views_dir|
        app = Sinatra.new(Padrino::Application) do
          set :environment, :test
          disable :logging, :protection, :sessions
          disable :reload_templates
          set :views, views_dir
          register Padrino::Rendering

          get('/hello') { render :hello, locals: { name: 'Padrino' } }
        end

        request = Rack::MockRequest.new(app)

        first_res, first_compilations = PerformanceRegressionHelpers.count_template_compilations do
          request.get('/hello')
        end

        assert_equal 200, first_res.status
        assert_equal '<html>Hello Padrino</html>', first_res.body
        assert_equal 2, first_compilations, 'Expected initial render to compile view and layout once each'

        last_res, repeat_compilations = PerformanceRegressionHelpers.count_template_compilations do
          res = nil
          5.times { res = request.get('/hello') }
          res
        end

        assert_equal 200, last_res.status
        assert_equal '<html>Hello Padrino</html>', last_res.body
        assert_equal 0, repeat_compilations, "Expected 0 template recompilations on cached view+layout renders, got #{repeat_compilations}"

        listings = PerformanceRegressionHelpers.count_directory_listings { request.get('/hello') }
        assert_equal 0, listings, "Expected a cached render not to look for its template and layout again, got #{listings} directory listings"
      end
    end

    it 'compiles a mailer template once across deliveries when reload_templates is disabled' do
      PerformanceRegressionHelpers.require_mri!(self)

      PerformanceRegressionHelpers.with_temp_views do |views_dir|
        app = Sinatra.new(Padrino::Application) do
          set :environment, :test
          disable :logging, :protection, :sessions
          disable :reload_templates
          set :views, views_dir
          register Padrino::Rendering
          register Padrino::Mailer
          set :delivery_method, :test

          mailer :sample do
            email :welcome do |name|
              from 'sender@example.com'
              to 'user@example.com'
              subject 'Welcome'
              locals name: name
              render 'sample/welcome'
            end
          end
        end

        PerformanceRegressionHelpers.with_quiet_logger do
          first_msg, first_compilations = PerformanceRegressionHelpers.count_template_compilations do
            app.deliver(:sample, :welcome, 'Alice')
          end

          assert_includes first_msg.body.decoded, 'Welcome Alice'
          assert_equal 1, first_compilations, 'Expected initial delivery to compile mailer template once'

          last_msg, repeat_compilations = PerformanceRegressionHelpers.count_template_compilations do
            msg = nil
            5.times { msg = app.deliver(:sample, :welcome, 'Bob') }
            msg
          end

          assert_includes last_msg.body.decoded, 'Welcome Bob'
          assert_equal 0, repeat_compilations, "Expected 0 template recompilations on cached mailer deliveries, got #{repeat_compilations}"
        end
      end
    end
  end
end
