require_relative 'helper'
require 'socket'
require 'tmpdir'

describe 'Smoke::Project admin verification' do
  def build_project(attrs = {}, root:)
    combo = Smoke::Combination.new({
      'name' => 'fixture', 'orm' => 'sequel', 'adapter' => 'sqlite', 'renderer' => 'erb',
      'test' => 'minitest', 'mock' => 'mocha', 'script' => 'none', 'stylesheet' => 'none',
      'server' => 'webrick'
    }.merge(attrs))
    Smoke::Project.new(combo, root: root)
  end

  def with_stub_http(handler)
    server = TCPServer.new('127.0.0.1', 0)
    port = server.addr[1]
    thread = Thread.new do
      loop do
        client = server.accept
        request_line = client.gets
        break unless request_line

        method, path = request_line.split(' ', 3)
        headers = {}
        while (line = client.gets) && line != "\r\n"
          k, v = line.split(':', 2)
          headers[k.downcase] = v.strip if v
        end
        length = headers['content-length'].to_i
        body = length.positive? ? client.read(length) : ''
        status, resp_headers, resp_body = handler.call(method, path, headers, body)
        client.write("HTTP/1.1 #{status}\r\n")
        resp_headers.each do |k, v|
          Array(v).each { |val| client.write("#{k}: #{val}\r\n") }
        end
        client.write("Content-Length: #{resp_body.bytesize}\r\nConnection: close\r\n\r\n#{resp_body}")
        client.close
      rescue IOError, Errno::EBADF
        break
      end
    end
    yield port
  ensure
    server&.close
    thread&.join(1)
  end

  def default_admin_handler(overrides = {})
    lambda do |method, path, headers, body|
      return overrides[path].call(method, headers, body) if overrides[path]

      case [method, path]
      when ['GET', '/admin']
        ['302 Found', { 'Location' => '/admin/sessions/new' }, '']
      when ['GET', '/admin/sessions/new']
        ['200 OK', { 'Set-Cookie' => 'rack.session=s1; path=/; HttpOnly' },
         '<form action="/admin/sessions/create"><input value="tok123" name=\'authenticity_token\' type="hidden"></form>']
      when ['POST', '/admin/sessions/create']
        if headers['cookie']&.include?('rack.session=s1') &&
           body.include?('authenticity_token=tok123') &&
           body.include?('email=smoke%40example.com') &&
           body.include?('password=smokepass1')
          ['303 See Other', { 'Location' => '/admin', 'Set-Cookie' => 'rack.session=s2; path=/' }, '']
        else
          ['403 Forbidden', {}, 'Forbidden']
        end
      when ['GET', '/admin/posts']
        if headers['cookie']&.include?('rack.session=s2')
          ['200 OK', {}, '<a href="/admin/posts/new">New</a>']
        else
          ['302 Found', { 'Location' => '/admin/sessions/new' }, '']
        end
      when ['GET', '/admin/posts/new']
        if headers['cookie']&.include?('rack.session=s2')
          ['200 OK', {}, '<form action="/admin/posts/create"><input name="post[title]"></form>']
        else
          ['302 Found', { 'Location' => '/admin/sessions/new' }, '']
        end
      else
        ['404 Not Found', {}, 'not found']
      end
    end
  end

  it 'logs into the admin with CSRF token and renders list and new form' do
    Dir.mktmpdir do |tmp|
      project = build_project({}, root: tmp)
      with_stub_http(default_admin_handler) do |port|
        project.send(:verify_admin_login, port)
      end
    end
  end

  it 'fails admin_login when CSRF token is missing or new form lacks the field' do
    Dir.mktmpdir do |tmp|
      project = build_project({}, root: tmp)
      no_csrf = default_admin_handler('/admin/sessions/new' => ->(*) { ['200 OK', { 'Set-Cookie' => 'rack.session=s1' }, '<form></form>'] })
      err = assert_raises(Smoke::StepFailed) do
        with_stub_http(no_csrf) { |port| project.send(:verify_admin_login, port) }
      end
      assert_equal 'admin_login', err.step
      assert_includes err.message, 'missing authenticity_token'

      broken_new = default_admin_handler('/admin/posts/new' => ->(*) { ['500 Internal Server Error', {}, 'boom'] })
      err2 = assert_raises(Smoke::StepFailed) do
        with_stub_http(broken_new) { |port| project.send(:verify_admin_login, port) }
      end
      assert_equal 'admin_login', err2.step
      assert_includes err2.message, '500 (want 200'
    end
  end

  it 'skips rerun_admin! when the combination has no admin' do
    Dir.mktmpdir do |tmp|
      project = build_project({ 'orm' => 'none', 'adapter' => nil }, root: tmp)
      assert_nil project.rerun_admin!
    end
  end
end
