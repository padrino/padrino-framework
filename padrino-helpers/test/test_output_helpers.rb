require_relative 'helper'
require_relative 'fixtures/markup_app/app'

describe 'OutputHelpers' do
  def app
    MarkupDemo
  end

  describe 'for #content_for method' do
    it 'should work for erb templates' do
      get '/erb/content_for'
      assert_response_has_tag '.demo h1', content: 'This is content yielded from a content_for', count: 1
      assert_response_has_tag '.demo2 h1', content: 'This is content yielded with name Johnny Smith', count: 1
      assert_response_has_no_tag '.demo3 p', content: 'One', class: 'duplication'
      assert_response_has_tag '.demo3 p', content: 'Two', class: 'duplication'
    end

    it 'should work for haml templates' do
      get '/haml/content_for'
      assert_response_has_tag '.demo h1', content: 'This is content yielded from a content_for', count: 1
      assert_response_has_tag '.demo2 h1', content: 'This is content yielded with name Johnny Smith', count: 1
      assert_response_has_no_tag '.demo3 p', content: 'One', class: 'duplication'
      assert_response_has_tag '.demo3 p', content: 'Two', class: 'duplication'
    end

    it 'should work for slim templates' do
      get '/slim/content_for'
      assert_response_has_tag '.demo h1', content: 'This is content yielded from a content_for', count: 1
      assert_response_has_tag '.demo2 h1', content: 'This is content yielded with name Johnny Smith', count: 1
      assert_response_has_no_tag '.demo3 p', content: 'One', class: 'duplication'
      assert_response_has_tag '.demo3 p', content: 'Two', class: 'duplication'
    end
  end # content_for

  describe 'for #content_for? method' do
    it 'should work for erb templates' do
      get '/erb/content_for'
      assert_response_has_tag '.demo_has_content', content: 'true'
      assert_response_has_tag '.fake_has_content', content: 'false'
    end

    it 'should work for haml templates' do
      get '/haml/content_for'
      assert_response_has_tag '.demo_has_content', content: 'true'
      assert_response_has_tag '.fake_has_content', content: 'false'
    end

    it 'should work for slim templates' do
      get '/slim/content_for'
      assert_response_has_tag '.demo_has_content', content: 'true'
      assert_response_has_tag '.fake_has_content', content: 'false'
    end
  end # content_for?

  describe 'for #capture_html method' do
    it 'should work for erb templates' do
      get '/erb/capture_concat'
      assert_response_has_tag 'p span', content: 'Captured Line 1', count: 1
      assert_response_has_tag 'p span', content: 'Captured Line 2', count: 1
    end

    it 'should work for haml templates' do
      get '/haml/capture_concat'
      assert_response_has_tag 'p span', content: 'Captured Line 1', count: 1
      assert_response_has_tag 'p span', content: 'Captured Line 2', count: 1
    end

    it 'should work for slim templates' do
      get '/slim/capture_concat'
      assert_response_has_tag 'p span', content: 'Captured Line 1', count: 1
      assert_response_has_tag 'p span', content: 'Captured Line 2', count: 1
    end
  end

  describe 'for #concat_content method' do
    it 'should work for erb templates' do
      get '/erb/capture_concat'
      assert_response_has_tag 'p', content: 'Concat Line 3', count: 1
    end

    it 'should work for haml templates' do
      get '/haml/capture_concat'
      assert_response_has_tag 'p', content: 'Concat Line 3', count: 1
    end

    it 'should work for slim templates' do
      get '/slim/capture_concat'
      assert_response_has_tag 'p', content: 'Concat Line 3', count: 1
    end
  end

  describe 'for #block_is_template?' do
    it 'should work for erb templates' do
      get '/erb/capture_concat'
      assert_response_has_tag 'p', content: 'The erb block passed in is a template', class: 'is_template', count: 1
      assert_response_has_no_tag 'p', content: 'The ruby block passed in is a template', class: 'is_template'
    end

    it 'should work for haml templates' do
      get '/haml/capture_concat'
      assert_response_has_tag 'p', content: 'The haml block passed in is a template', class: 'is_template', count: 1
      assert_response_has_no_tag 'p', content: 'The ruby block passed in is a template', class: 'is_template'
    end

    it 'should work for slim templates' do
      get '/slim/capture_concat'
      assert_response_has_tag 'p', content: 'The slim block passed in is a template', class: 'is_template', count: 1
      assert_response_has_no_tag 'p', content: 'The ruby block passed in is a template', class: 'is_template'
    end

    %w[erb haml slim].each do |engine|
      it "should return true for a #{engine} template block and false for a Ruby block" do
        get "/#{engine}/block_is_template"
        html = Nokogiri::HTML(last_response.body)
        assert_equal 'true', html.at_css('p.template').text
        assert_equal 'false', html.at_css('p.ruby').text
      end
    end
  end

  describe 'for #current_engine method' do
    it 'should detect correctly current engine for erb' do
      get '/erb/current_engine'
      assert_response_has_tag 'p.start', content: 'erb'
      assert_response_has_tag 'p.haml',  content: 'haml'
      assert_response_has_tag 'p.erb',   content: 'erb'
      assert_response_has_tag 'p.slim',  content: 'slim'
      assert_response_has_tag 'p.end',   content: 'erb'
    end

    it 'should detect correctly current engine for haml' do
      get '/haml/current_engine'
      assert_response_has_tag 'p.start', content: 'haml'
      assert_response_has_tag 'p.haml',  content: 'haml'
      assert_response_has_tag 'p.erb',   content: 'erb'
      assert_response_has_tag 'p.slim',  content: 'slim'
      assert_response_has_tag 'p.end',   content: 'haml'
    end

    it 'should detect correctly current engine for slim' do
      get '/slim/current_engine'
      assert_response_has_tag 'p.start', content: 'slim'
      assert_response_has_tag 'p.haml',  content: 'haml'
      assert_response_has_tag 'p.erb',   content: 'erb'
      assert_response_has_tag 'p.slim',  content: 'slim'
      assert_response_has_tag 'p.end',   content: 'slim'
    end
  end

  describe 'for #partial method in simple sinatra application' do
    it 'should properly output in erb' do
      get '/erb/simple_partial'
      assert_response_has_tag 'p.erb', content: 'erb'
    end

    it 'should properly output in haml' do
      get '/haml/simple_partial'
      assert_response_has_tag 'p.haml', content: 'haml'
    end

    it 'should properly output in slim' do
      get '/slim/simple_partial'
      assert_response_has_tag 'p.slim', content: 'slim'
    end
  end

  describe 'for SinatraCurrentEngine#render' do
    it 'restores current_engine when a rendered template raises' do
      sinatra_app = Class.new(Sinatra::Base) do
        helpers Padrino::Helpers
        get('/top') do
          erb '<%= raise "boom" %>'
        rescue RuntimeError
          "engine=#{current_engine.inspect}"
        end
        get('/nested') do
          haml <<~HAML
            - begin
              = erb '<%= raise "inner" %>'
            - rescue RuntimeError
              %p= current_engine.inspect
          HAML
        end
      end

      mr = Rack::MockRequest.new(sinatra_app)
      assert_equal 'engine=nil', mr.get('/top').body
      assert_equal "<p>:haml</p>\n", mr.get('/nested').body
    end
  end
end
