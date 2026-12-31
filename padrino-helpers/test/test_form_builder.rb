require_relative 'helper'
require_relative 'fixtures/markup_app/app'
require 'bigdecimal'
require 'cgi'
require 'sequel'

describe 'FormBuilder' do
  include Padrino::Helpers::FormHelpers

  def app
    MarkupDemo
  end

  # Dummy form builder for testing
  module Padrino::Helpers::FormBuilder
    class FakeFormBuilder < AbstractFormBuilder
      def foo_field; @template.content_tag(:span, 'bar'); end
    end
  end

  def setup
    role_types = [
      mock_model('Role', name: 'Admin', id: 1),
      mock_model('Role', name: 'Moderate', id: 2),
      mock_model('Role', name: 'Limited', id: 3)
    ]

    @user = mock_model('User', first_name: 'Joe', email: '', session_id: 54)
    @user.stubs(errors: { a: 'must be present', b: 'must be valid', email: 'Must be valid', first_name: [] })
    @user.stubs(role_types: role_types, role: '1', roles: [1, 3])
    @user_none = mock_model('User')
  end

  def standard_builder(object = @user)
    Padrino::Helpers::FormBuilder::StandardFormBuilder.new(self, object)
  end

  describe 'for #object_model_name method' do
    it 'should work without String#underscore from ActiveSupport or padrino-gen' do
      hidden = String.method_defined?(:underscore)
      if hidden
        String.send(:alias_method, :__hidden_underscore, :underscore)
        String.send(:remove_method, :underscore)
      end
      assert_equal 'user', standard_builder.send(:object_model_name)
    ensure
      if hidden
        String.send(:alias_method, :underscore, :__hidden_underscore)
        String.send(:remove_method, :__hidden_underscore)
      end
    end
  end

  describe 'for #form_for method' do
    it 'should display correct form html' do
      actual_html = form_for(@user, '/register', id: 'register', "accept-charset": 'UTF-8', method: 'post') { 'Demo' }
      assert_html_has_tag(actual_html, 'form', "accept-charset": 'UTF-8', action: '/register', id: 'register', method: 'post', content: 'Demo')
      assert_html_has_tag(actual_html, 'form input[type=hidden]', name: '_method', count: 0) # no method action field
    end

    it 'should leave the options it is given as they are' do
      options = { builder: 'AbstractFormBuilder', id: 'register', class: 'wide' }.freeze
      2.times do
        actual_html = form_for(@user, '/register', options) { |f| f.class.name }
        assert_html_has_tag(actual_html, 'form#register.wide', content: 'Padrino::Helpers::FormBuilder::AbstractFormBuilder')
        refute_includes actual_html, 'builder='
      end
    end

    it 'should work in a Sinatra app that includes the helpers' do
      user = @user
      app = Class.new(Sinatra::Base) do
        set :host_authorization, {}
        helpers Padrino::Helpers
        get('/') { form_for(user, '/register') { |f| f.text_field(:first_name) + fields_for(user) { 'Demo' } } }
      end
      response = Rack::MockRequest.new(app).get('/')
      assert_equal 200, response.status, response.errors
      assert_html_has_tag(response.body.html_safe, 'form input', type: 'text', name: 'user[first_name]')
    end

    it 'should display correct form html with fake object' do
      actual_html = form_for(:markup_user, '/register', id: 'register', "accept-charset": 'UTF-8', method: 'post') { |f| f.text_field :username }
      assert_html_has_tag(actual_html, 'form', "accept-charset": 'UTF-8', action: '/register', id: 'register', method: 'post')
      assert_html_has_tag(actual_html, 'form input', type: 'text', name: 'markup_user[username]')
      assert_html_has_tag(actual_html, 'form input[type=hidden]', name: '_method', count: 0) # no method action field
    end

    it 'should display correct form html for namespaced object' do
      actual_html = form_for(Outer::UserAccount.new, '/register', "accept-charset": 'UTF-8', method: 'post') { |f| f.text_field :username }
      assert_html_has_tag(actual_html, 'form', "accept-charset": 'UTF-8', action: '/register', method: 'post')
      assert_html_has_tag(actual_html, 'form input', type: 'text', name: 'outer_user_account[username]')
    end

    it 'should display form specifying default builder setting' do
      self.expects(:settings).returns(stub(default_builder: 'FakeFormBuilder', protect_from_csrf: false)).at_least_once
      actual_html = form_for(@user, '/register', id: 'register', "accept-charset": 'UTF-8', method: 'post', &:foo_field)
      assert_html_has_tag(actual_html, 'form', "accept-charset": 'UTF-8', action: '/register', method: 'post')
      assert_html_has_tag(actual_html, 'span', content: 'bar')
    end

    it 'should display correct form html with remote option' do
      actual_html = form_for(@user, '/update', 'accept-charset' => 'UTF-8', remote: true) { 'Demo' }
      assert_html_has_tag(actual_html, 'form', 'accept-charset' => 'UTF-8', action: '/update', method: 'post', 'data-remote' => 'true')
    end

    it 'should display correct form html with namespace option' do
      actual_html = form_for(@user, '/update', namespace: 'foo') do |f|
        f.text_field(:first_name) << f.fields_for(:role_types) { |role| role.text_field(:name) }
      end

      assert_html_has_no_tag(actual_html, :form, namespace: 'foo')
      assert_html_has_tag(actual_html, :input, type: 'text', name: 'user[first_name]', id: 'foo_user_first_name')
      assert_html_has_tag(actual_html, :input, type: 'text', name: 'user[role_types_attributes][0][name]', id: 'foo_user_role_types_attributes_0_name')
    end

    it 'should accept a frozen namespace string under frozen string literals' do
      actual_html = form_for(@user, '/update', namespace: 'foo'.freeze) { |f| f.text_field(:first_name) }
      assert_html_has_tag(actual_html, :input, type: 'text', name: 'user[first_name]', id: 'foo_user_first_name')
    end

    it 'should display correct form html with :as option' do
      actual_html = form_for(@user, '/update', as: :customer) do |f|
        f.text_field(:first_name) << f.fields_for(:role_types) { |role| role.text_field(:name) }
      end

      assert_html_has_no_tag(actual_html, :form, as: 'customer')
      assert_html_has_tag(actual_html, :input, type: 'text', name: 'customer[first_name]', id: 'customer_first_name')
      assert_html_has_tag(actual_html, :input, type: 'text', name: 'customer[role_types_attributes][0][name]', id: 'customer_role_types_attributes_0_name')
    end

    it 'should display correct form html with remote option and method put' do
      actual_html = form_for(@user, '/update', 'accept-charset' => 'UTF-8', remote: true, method: 'put') { 'Demo' }
      assert_html_has_tag(actual_html, 'form', 'accept-charset' => 'UTF-8', method: 'post', 'data-remote' => 'true')
      assert_html_has_tag(actual_html, 'form input', type: 'hidden', name: '_method', value: 'put')
    end

    it 'should display correct form html with method :put' do
      actual_html = form_for(@user, '/update', "accept-charset": 'UTF-8', method: 'put') { 'Demo' }
      assert_html_has_tag(actual_html, 'form', "accept-charset": 'UTF-8', action: '/update', method: 'post')
      assert_html_has_tag(actual_html, 'form input', type: 'hidden', name: '_method', value: 'put')
    end

    it 'should display correct form html with method :delete' do
      actual_html = form_for(@user, '/destroy', "accept-charset": 'UTF-8', method: 'delete') { 'Demo' }
      assert_html_has_tag(actual_html, 'form', "accept-charset": 'UTF-8', action: '/destroy', method: 'post')
      assert_html_has_tag(actual_html, 'form input', type: 'hidden', name: '_method', value: 'delete')
    end

    it 'should display correct form html with multipart' do
      actual_html = form_for(@user, '/register', "accept-charset": 'UTF-8', multipart: true) { 'Demo' }
      assert_html_has_tag(actual_html, 'form', "accept-charset": 'UTF-8', action: '/register', enctype: 'multipart/form-data')
    end

    it 'should support changing form builder type' do
      form_html = proc { form_for(@user, '/register', "accept-charset": 'UTF-8', builder: 'AbstractFormBuilder') { |f| f.text_field_block(:name) } }
      assert_raises(NoMethodError) { form_html.call }
    end

    it 'should support using default standard builder' do
      actual_html = form_for(@user, '/register') { |f| f.text_field_block(:name) }
      assert_html_has_tag(actual_html, 'form p input[type=text]')
    end

    it 'should display fail for form with nil object' do
      assert_raises(RuntimeError) { form_for(@not_real, '/register', id: 'register', method: 'post') { 'Demo' } }
    end

    it 'should display correct form in haml' do
      get '/haml/form_for'
      assert_response_has_tag :form, action: '/demo', id: 'demo'
      assert_response_has_tag :form, action: '/another_demo', id: 'demo2', method: 'get'
      assert_response_has_tag :form, action: '/third_demo', id: 'demo3', method: 'get'
      assert_response_has_tag :input, name: 'authenticity_token'
    end

    it 'should display correct form in erb' do
      get '/erb/form_for'
      assert_response_has_tag :form, action: '/demo', id: 'demo'
      assert_response_has_tag :form, action: '/another_demo', id: 'demo2', method: 'get'
      assert_response_has_tag :form, action: '/third_demo', id: 'demo3', method: 'get'
      assert_response_has_tag :input, name: 'authenticity_token'
    end

    it 'should display correct form in slim' do
      get '/slim/form_for'
      assert_response_has_tag :form, action: '/demo', id: 'demo'
      assert_response_has_tag :form, action: '/another_demo', id: 'demo2', method: 'get'
      assert_response_has_tag :form, action: '/third_demo', id: 'demo3', method: 'get'
      assert_response_has_tag :input, name: 'authenticity_token'
    end

    it 'should have a class of "invalid" for fields with errors' do
      actual_html = form_for(@user, '/register') { |f| f.text_field(:email) }
      assert_html_has_tag(actual_html, :input, type: 'text', name: 'user[email]', id: 'user_email', class: 'invalid')
    end

    it 'should add "invalid" to a String, Array or Hash class on fields with errors' do
      actual_html = form_for(@user, '/register') do |f|
        f.text_field(:email, class: 'a') << f.text_field(:email, class: ['b', nil]) << f.text_field(:email, class: { wide: true, off: false })
      end
      assert_includes actual_html, 'class="a invalid"'
      assert_includes actual_html, 'class="b invalid"'
      assert_includes actual_html, 'class="wide invalid"'
    end

    it 'should give a builder that reads default_options a String class on fields with errors' do
      form_builder_class = Class.new(Padrino::Helpers::FormBuilder::StandardFormBuilder) do
        def text_field(field, options = {})
          options = default_options(field, options)
          options[:class] = "form-control #{options[:class]}"
          @template.text_field_tag(field_name(field), options)
        end
      end
      actual_html = form_for(@user, '/register', builder: form_builder_class) { |f| f.text_field(:email, class: 'wide') }
      assert_includes actual_html, 'class="form-control wide invalid"'
    end

    it 'should give a builder that calls default_options the value of the field and the defaults it passes' do
      options = standard_builder.send(:default_options, :first_name, { title: 'Name' }, class: 'form-control')
      assert_equal({ value: 'Joe', id: 'user_first_name', class: 'form-control', title: 'Name' }, options)
      @user.stubs(:first_name).returns(false)
      assert_equal({ value: false, id: 'user_first_name' }, standard_builder.send(:default_options, :first_name, {}))
    end

    it 'should work for a builder with its own markup for groups' do
      builder = Class.new(Padrino::Helpers::FormBuilder::StandardFormBuilder) do
        def labeled_group(field, options = {})
          options = { id: field_id(field), selected: field_value(field) }.update(options)
          selected_values = resolve_checked_values(field, options)
          variants_for_group(options).map do |caption, value|
            text = Padrino::Helpers::TagHelpers.value_to_s(value)
            yield(value: text, checked: selected_values.include?(text)) + caption
          end.join
        end
      end
      roles = [1, 2].map { |id| Struct.new(:id, :name).new(id, "Role #{id}") }
      @user.stubs(:first_name).returns([2])
      html = builder.new(self, @user).check_box_group(:first_name, collection: roles)
      assert_equal [%w[1], ['2" checked="checked']], html.scan(%r{value="(.*?)"? />})
    end

    it 'should not choose 1 or 0 in a group for a field when selected: is given' do
      @user.stubs(:first_name).returns(true)
      group = ->(options) { standard_builder.radio_button_group(:first_name, { options: %w[1 0] }.merge(options)) }
      assert_match(/value="1"[^>]* checked/, group.call({}))
      refute_includes group.call({ selected: 'other' }), 'checked'
    end

    it 'should give a builder that overrides resolve_checked_values the value of the field' do
      builder = Class.new(Padrino::Helpers::FormBuilder::StandardFormBuilder) do
        def resolve_checked_values(_field, options)
          Array(options[:selected]).map(&:to_s)
        end
      end
      @user.stubs(:first_name).returns([2])
      assert_match(/value="2"[^>]* checked/, builder.new(self, @user).check_box_group(:first_name, options: %w[1 2]))
    end

    it 'should take the value of a select from a builder that overrides default_options' do
      builder = Class.new(Padrino::Helpers::FormBuilder::StandardFormBuilder) do
        def default_options(field, options, defaults = {})
          super(field, { value: '2' }.merge(options), defaults)
        end
      end
      @user.stubs(:first_name).returns('1')
      html = builder.new(self, @user).select(:first_name, options: %w[1 2])
      assert_equal %w[2], html.scan(/<option value="(\d)" selected/).flatten
    end

    it 'should not have a class of "invalid" for fields with no errors' do
      actual_html = form_for(@user, '/register') { |f| f.text_field(:first_name) }
      assert_html_has_no_tag(actual_html, :input, type: 'text', name: 'user[first_name]', id: 'user_first_name', class: 'invalid')
    end

    it 'should add "invalid" class on Sequel.mock models when field name is a String' do
      require 'sequel'
      db = Sequel.mock
      db.columns = %i[id email name]
      model_class = Class.new(Sequel::Model(db[:accounts])) do
        def self.name; 'Account'; end
      end
      record = model_class.new
      record.errors.add(:email, 'is not present')

      html_str = form_for(record, '/accounts') { |f| f.text_field('email') }
      assert_includes html_str, 'class="invalid"'

      html_clean = form_for(record, '/accounts') { |f| f.text_field('name') }
      refute_includes html_clean, 'class="invalid"'
    end
  end

  describe 'for #fields_for method' do
    it 'should display correct fields html' do
      actual_html = fields_for(@user) { |f| f.text_field(:first_name) }
      assert_html_has_tag(actual_html, :input, type: 'text', name: 'user[first_name]', id: 'user_first_name')
    end

    it 'should leave the options it is given as they are' do
      options = { builder: 'AbstractFormBuilder', as: :customer }.freeze
      2.times do
        actual_html = fields_for(@user, options) { |f| "#{f.class.name} #{f.text_field(:first_name)}" }
        assert_includes actual_html, 'Padrino::Helpers::FormBuilder::AbstractFormBuilder'
        assert_includes actual_html, 'name="customer[first_name]"'
      end
    end

    it 'should display correct fields html with symbol object' do
      actual_html = fields_for(:markup_user) { |f| f.text_field(:first_name) }
      assert_html_has_tag(actual_html, :input, type: 'text', name: 'markup_user[first_name]', id: 'markup_user_first_name')
    end

    it 'should display fail for nil object' do
      assert_raises(RuntimeError) { fields_for(@not_real) { |_f| 'Demo' } }
    end

    it 'should respect the builder of parent' do
      assert_raises(NoMethodError) do
        form_for(@user, '/register', builder: 'AbstractFormBuilder') do |f|
          f.fields_for(:role_types, @user.role_types) do |field|
            field.submit_block 'Submit'
          end
        end
      end
    end

    it 'should display correct simple fields in haml' do
      get '/haml/fields_for'
      assert_response_has_tag :form, action: '/demo1', id: 'demo-fields-for'
      assert_response_has_tag '#demo-fields-for input', type: 'text', name: 'markup_user[gender]', value: 'male'
      assert_response_has_tag '#demo-fields-for input', type: 'checkbox', name: 'permission[can_edit]', value: '1', checked: 'checked'
      assert_response_has_tag '#demo-fields-for input', type: 'checkbox', name: 'permission[can_delete]'
    end

    it 'should display correct simple fields in erb' do
      get '/erb/fields_for'
      assert_response_has_tag :form, action: '/demo1', id: 'demo-fields-for'
      assert_response_has_tag '#demo-fields-for input', type: 'text', name: 'markup_user[gender]', value: 'male'
      assert_response_has_tag '#demo-fields-for input', type: 'checkbox', name: 'permission[can_edit]', value: '1', checked: 'checked'
      assert_response_has_tag '#demo-fields-for input', type: 'checkbox', name: 'permission[can_delete]'
    end

    it 'should display correct simple fields in slim' do
      get '/slim/fields_for'
      assert_response_has_tag :form, action: '/demo1', id: 'demo-fields-for'
      assert_response_has_tag '#demo-fields-for input', type: 'text', name: 'markup_user[gender]', value: 'male'
      assert_response_has_tag '#demo-fields-for input', type: 'checkbox', name: 'permission[can_edit]', value: '1', checked: 'checked'
      assert_response_has_tag '#demo-fields-for input', type: 'checkbox', name: 'permission[can_delete]'
    end
  end

  # ===========================
  # AbstractFormBuilder
  # ===========================

  describe 'for #error_messages method' do
    it 'should display correct form html with no record' do
      actual_html = standard_builder(@user_none).error_messages(header_message: 'Demo form cannot be saved')
      assert_empty actual_html
    end

    it 'should display correct form html with valid record' do
      actual_html = standard_builder.error_messages(header_message: 'Demo form cannot be saved', style: 'foo:bar', class: 'mine')
      assert_html_has_tag(actual_html, '#field-errors h2', content: 'Demo form cannot be saved')
      assert_html_has_tag(actual_html, '#field-errors ul li', content: 'B must be valid')
      assert_html_has_tag(actual_html, '#field-errors ul li', content: 'A must be present')
      assert_html_has_tag(actual_html, '#field-errors', style: 'foo:bar')
      assert_html_has_tag(actual_html, '#field-errors', class: 'mine')
    end

    it 'should display correct form in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo div.field-errors h2',     content: 'custom MarkupUser cannot be saved!'
      assert_response_has_tag '#demo div.field-errors ul li',  content: 'Fake must be valid'
      assert_response_has_tag '#demo div.field-errors ul li',  content: 'Second must be present'
      assert_response_has_tag '#demo div.field-errors ul li',  content: 'Third must be a number'
      assert_response_has_tag '#demo2 div.field-errors h2',    content: 'custom MarkupUser cannot be saved!'
      assert_response_has_tag '#demo2 div.field-errors ul li', content: 'Fake must be valid'
      assert_response_has_tag '#demo2 div.field-errors ul li', content: 'Second must be present'
      assert_response_has_tag '#demo2 div.field-errors ul li', content: 'Third must be a number'
      assert_response_has_tag '#demo input', name: 'markup_user[email]', class: 'string invalid'
    end

    it 'should display correct form in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo div.field-errors h2',     content: 'custom MarkupUser cannot be saved!'
      assert_response_has_tag '#demo div.field-errors ul li',  content: 'Fake must be valid'
      assert_response_has_tag '#demo div.field-errors ul li',  content: 'Second must be present'
      assert_response_has_tag '#demo div.field-errors ul li',  content: 'Third must be a number'
      assert_response_has_tag '#demo2 div.field-errors h2',    content: 'custom MarkupUser cannot be saved!'
      assert_response_has_tag '#demo2 div.field-errors ul li', content: 'Fake must be valid'
      assert_response_has_tag '#demo2 div.field-errors ul li', content: 'Second must be present'
      assert_response_has_tag '#demo2 div.field-errors ul li', content: 'Third must be a number'
      assert_response_has_tag '#demo input', name: 'markup_user[email]', class: 'string invalid'
    end

    it 'should display correct form in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo div.field-errors h2',     content: 'custom MarkupUser cannot be saved!'
      assert_response_has_tag '#demo div.field-errors ul li',  content: 'Fake must be valid'
      assert_response_has_tag '#demo div.field-errors ul li',  content: 'Second must be present'
      assert_response_has_tag '#demo div.field-errors ul li',  content: 'Third must be a number'
      assert_response_has_tag '#demo2 div.field-errors h2',    content: 'custom MarkupUser cannot be saved!'
      assert_response_has_tag '#demo2 div.field-errors ul li', content: 'Fake must be valid'
      assert_response_has_tag '#demo2 div.field-errors ul li', content: 'Second must be present'
      assert_response_has_tag '#demo2 div.field-errors ul li', content: 'Third must be a number'
      assert_response_has_tag '#demo input', name: 'markup_user[email]', class: 'string invalid'
    end
  end

  describe 'for #error_message_on method' do
    it 'should display correct form html with no record' do
      actual_html = standard_builder(@user_none).error_message_on(:name)
      assert_empty actual_html
    end

    it 'should display error for specified invalid object' do
      actual_html = standard_builder(@user).error_message_on(:a, prepend: 'foo', append: 'bar')
      assert_html_has_tag(actual_html, 'span.error', content: 'foo must be present bar')
    end

    it 'should display error for specified invalid object not matching class name' do
      @bob = mock_model('User', first_name: 'Frank', errors: { foo: 'must be bob' })
      actual_html = standard_builder(@bob).error_message_on(:foo, prepend: 'foo', append: 'bar')
      assert_html_has_tag(actual_html, 'span.error', content: 'foo must be bob bar')
    end
  end

  describe 'for #label method' do
    it 'should display correct label html' do
      actual_html = standard_builder.label(:first_name, class: 'large', caption: 'F. Name: ')
      assert_html_has_tag(actual_html, 'label', class: 'large', for: 'user_first_name', content: 'F. Name: ')
      assert_html_has_no_tag(actual_html, 'label#user_first_name')
    end

    it 'should set specific content inside the label if a block was provided' do
      actual_html = standard_builder.label(:admin, class: 'large') { input_tag :checkbox }
      assert_html_has_tag(actual_html, 'label', class: 'large', for: 'user_admin', content: 'Admin: ')
      assert_html_has_tag(actual_html, 'label input[type=checkbox]')
    end

    it 'should display correct label in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo label', content: 'Login: ', class: 'user-label'
      assert_response_has_tag '#demo label', content: 'About Me: '
      assert_response_has_tag '#demo2 label', content: 'Nickname: ', class: 'label'
    end

    it 'should display correct label in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo label', content: 'Login: ', class: 'user-label'
      assert_response_has_tag '#demo label', content: 'About Me: '
      assert_response_has_tag '#demo2 label', content: 'Nickname: ', class: 'label'
    end

    it 'should display correct label in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo label', content: 'Login: ', class: 'user-label'
      assert_response_has_tag '#demo label', content: 'About Me: '
      assert_response_has_tag '#demo2 label', content: 'Nickname: ', class: 'label'
    end
  end

  describe 'for #hidden_field method' do
    it 'should display correct hidden field html' do
      actual_html = standard_builder.hidden_field(:session_id, class: 'hidden')
      assert_html_has_tag(actual_html, 'input.hidden[type=hidden]', value: '54', id: 'user_session_id', name: 'user[session_id]')
    end

    it 'should display correct hidden field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input[type=hidden]', id: 'markup_user_session_id', value: '45'
      assert_response_has_tag '#demo2 input', type: 'hidden', name: 'markup_user[session_id]'
    end

    it 'should display correct hidden field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input[type=hidden]', id: 'markup_user_session_id', value: '45'
      assert_response_has_tag '#demo2 input', type: 'hidden', name: 'markup_user[session_id]'
    end

    it 'should display correct hidden field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input[type=hidden]', id: 'markup_user_session_id', value: '45'
      assert_response_has_tag '#demo2 input', type: 'hidden', name: 'markup_user[session_id]'
    end
  end

  describe 'for #text_field method' do
    it 'should display correct text field html' do
      actual_html = standard_builder.text_field(:first_name, class: 'large')
      assert_html_has_tag(actual_html, 'input.large[type=text]', value: 'Joe', id: 'user_first_name', name: 'user[first_name]')
    end

    it 'should display correct text field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input.user-text[type=text]', id: 'markup_user_username', value: 'John'
      assert_response_has_tag '#demo2 input', type: 'text', class: 'input', name: 'markup_user[username]'
    end

    it 'should display correct text field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input.user-text[type=text]', id: 'markup_user_username', value: 'John'
      assert_response_has_tag '#demo2 input', type: 'text', class: 'input', name: 'markup_user[username]'
    end

    it 'should display correct text field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input.user-text[type=text]', id: 'markup_user_username', value: 'John'
      assert_response_has_tag '#demo2 input', type: 'text', class: 'input', name: 'markup_user[username]'
    end

    it 'should display a Hash field value as escaped text' do
      meta = { a: 1, tag: '<b>' }
      @user.stubs(meta: meta)
      assert_equal %(<input type="text" name="user[meta]" value="#{CGI.escapeHTML(meta.to_s)}" id="user_meta" />),
                   standard_builder.text_field(:meta)

      @user.stubs(meta: {})
      assert_equal '<input type="text" name="user[meta]" value="{}" id="user_meta" />',
                   standard_builder.text_field(:meta)
    end
  end

  describe 'for #number_field method' do
    it 'should display correct number field html' do
      actual_html = standard_builder.number_field(:age, class: 'numeric')
      assert_html_has_tag(actual_html, 'input.numeric[type=number]', id: 'user_age', name: 'user[age]')
    end

    it 'should display correct number field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input.numeric[type=number]', id: 'markup_user_age'
    end

    it 'should display correct number field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input.numeric[type=number]', id: 'markup_user_age'
    end

    it 'should display correct number field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input.numeric[type=number]', id: 'markup_user_age'
    end
  end

  describe 'for #range_field method' do
    it 'should display correct range field html' do
      actual_html = standard_builder.range_field(:volume, class: 'slider', min: 0, max: 11, step: 1)
      assert_html_has_tag(actual_html, 'input.slider[type=range]', id: 'user_volume', name: 'user[volume]', min: '0', max: '11', step: '1')
    end

    it 'should display a range field with the value of the field and a :range option' do
      @user.stubs(volume: 7)
      actual_html = standard_builder.range_field(:volume, range: 1..10)
      assert_html_has_tag(actual_html, 'input[type=range]', value: '7', min: '1', max: '10')
    end

    it 'should display the range field in a labeled block' do
      actual_html = standard_builder.range_field_block(:volume, caption: 'Volume')
      assert_html_has_tag(actual_html, 'p label', for: 'user_volume', content: 'Volume')
      assert_html_has_tag(actual_html, 'p input[type=range]', id: 'user_volume', name: 'user[volume]')
    end

    it 'should display correct range field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input.slider[type=range]', id: 'markup_user_volume', min: '0', max: '11'
    end

    it 'should display correct range field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input.slider[type=range]', id: 'markup_user_volume', min: '0', max: '11'
    end

    it 'should display correct range field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input.slider[type=range]', id: 'markup_user_volume', min: '0', max: '11'
    end
  end

  describe 'for a BigDecimal value' do
    before { @user.stubs(price: BigDecimal('9.99')) }

    # Runs the block with BigDecimal#to_s raising unless given a format. BigDecimal
    # values are frozen, so it replaces the method where it is defined and puts the
    # original back afterwards.
    def with_formatted_decimal_to_s
      owner = BigDecimal.instance_method(:to_s).owner
      original = owner.instance_method(:to_s)
      owner.send(:define_method, :to_s) do |*format|
        raise ArgumentError, 'BigDecimal#to_s called without a format' if format.empty?

        original.bind(self).call(*format)
      end
      yield
    ensure
      owner.send(:define_method, :to_s, original) if original
    end

    %i[text_field number_field hidden_field].each do |field|
      it "should write the value of a #{field} in plain decimal notation" do
        assert_html_has_tag(standard_builder.send(field, :price), 'input', value: '9.99', name: 'user[price]')
      end
    end

    it 'should write the content of a text_area in plain decimal notation' do
      assert_html_has_tag(standard_builder.text_area(:price), 'textarea', content: '9.99')
    end

    it 'should select the option that holds the value' do
      actual_html = standard_builder.select(:price, options: %w[1.5 9.99])
      assert_html_has_tag(actual_html, 'option', value: '9.99', selected: 'selected')
      assert_html_has_tag(actual_html, 'option', value: '1.5')
      assert_html_has_no_tag(actual_html, 'option[value="1.5"]', selected: 'selected')
    end

    it 'should check the radio button that holds the value' do
      actual_html = standard_builder.radio_button(:price, value: '9.99')
      assert_html_has_tag(actual_html, 'input[type=radio]', value: '9.99', id: 'user_price_9.99', checked: 'checked')
    end

    it 'should write a BigDecimal radio button value and id in plain decimal notation' do
      actual_html = standard_builder.radio_button(:price, value: BigDecimal('1.5'))
      assert_html_has_tag(actual_html, 'input[type=radio]', value: '1.5', id: 'user_price_1.5')
      assert_html_has_no_tag(actual_html, 'input[checked]')
    end

    # Active Record reads 10 from a decimal(10, 2) column as BigDecimal('10').
    describe 'that is a whole number' do
      before { @user.stubs(price: BigDecimal('10')) }

      it 'should write it without a fraction' do
        assert_html_has_tag(standard_builder.number_field(:price), 'input[type=number]', value: '10')
      end

      it 'should select the option written the way a form sends it back' do
        actual_html = standard_builder.select(:price, options: %w[5 10 20])
        assert_html_has_tag(actual_html, 'option', value: '10', selected: 'selected')
        assert_html_has_tag(actual_html, 'option[selected]', count: 1)
      end

      it 'should check the radio button written the way a form sends it back' do
        assert_html_has_tag(standard_builder.radio_button(:price, value: '10'), 'input[type=radio]', value: '10', checked: 'checked')
      end
    end

    describe 'compared with the value of an option or button' do
      before { @user.stubs(price: BigDecimal('2')) }

      ['2', '2.0', '2.00', 2, 2.0, BigDecimal('2.0')].each do |two|
        it "should select an option whose value is the same number, #{two.inspect}" do
          actual_html = standard_builder.select(:price, options: [['Five', '5'], ['Two', two], ['Other', 'abc'], ['None', '']])
          assert_html_has_tag(actual_html, 'option[selected]', content: 'Two', count: 1)
        end

        it "should check a radio button whose value is the same number, #{two.inspect}" do
          assert_html_has_tag(standard_builder.radio_button(:price, value: two), 'input[type=radio]', checked: 'checked')
        end
      end

      it 'should not select an option whose value is another number or not a number' do
        assert_html_has_no_tag(standard_builder.select(:price, options: %w[2.5 20 abc] + ['']), 'option[selected]')
      end

      ['2.5', 'abc', nil].each do |other|
        it "should not check a radio button whose value is #{other.inspect}" do
          assert_html_has_no_tag(standard_builder.radio_button(:price, value: other), 'input[checked]')
        end
      end

      it 'should not raise for an option that is not a finite number when BigDecimal raises on it' do
        flags = [BigDecimal::EXCEPTION_NaN, BigDecimal::EXCEPTION_INFINITY, BigDecimal::EXCEPTION_OVERFLOW]
        saved = flags.map { |flag| BigDecimal.mode(BigDecimal::EXCEPTION_ALL).anybits?(flag) }
        flags.each { |flag| BigDecimal.mode(flag, true) }
        actual_html = standard_builder.select(:price, options: %w[NaN Infinity 1e99999999999999999999 2])
        assert_html_has_tag(actual_html, 'option[selected]', content: '2', count: 1)
      ensure
        flags.zip(saved).each { |flag, on| BigDecimal.mode(flag, on) }
      end

      it 'should select an option written with trailing zeros' do
        @user.stubs(price: BigDecimal('9.5'))
        assert_html_has_tag(standard_builder.select(:price, options: %w[9.05 9.50]), 'option[selected]', value: '9.50', count: 1)
      end

      it 'should check the boxes of a group whose values are the same number' do
        actual_html = standard_builder.check_box_group(:price, options: [%w[Two 2.0], %w[Five 5]])
        assert_html_has_tag(actual_html, 'input[type=checkbox][checked]', value: '2.0', count: 1)
      end

      it 'should check the radio button of a collection whose id is the same number' do
        prices = [mock_model('Price', name: 'Two', id: BigDecimal('2')), mock_model('Price', name: 'Five', id: BigDecimal('5'))]
        actual_html = standard_builder.radio_button_group(:price, collection: prices, selected: ['2.0'])
        assert_html_has_tag(actual_html, 'input[type=radio][checked]', value: '2', count: 1)
      end

      ['2', '2.00', 2].each do |two|
        it "should check the radio button of a collection whose id is the same number, #{two.inspect}" do
          prices = [mock_model('Price', name: 'Two', id: two), mock_model('Price', name: 'Five', id: 5)]
          actual_html = standard_builder.radio_button_group(:price, collection: prices)
          assert_html_has_tag(actual_html, 'input[type=radio][checked]', value: two.to_s, count: 1)
        end

        it "should check the box of a collection whose id is the same number, #{two.inspect}" do
          prices = [mock_model('Price', name: 'Two', id: two), mock_model('Price', name: 'Five', id: 5)]
          actual_html = standard_builder.check_box_group(:price, collection: prices)
          assert_html_has_tag(actual_html, 'input[type=checkbox][checked]', value: two.to_s, count: 1)
        end
      end

      it 'should not check a box of a collection whose id is another number or not a number' do
        prices = [mock_model('Price', name: 'Half', id: '2.5'), mock_model('Price', name: 'Other', id: 'abc')]
        assert_html_has_no_tag(standard_builder.check_box_group(:price, collection: prices), 'input[checked]')
      end

      describe 'without its to_s text' do
        it 'should select the option that is the same number' do
          actual_html = with_formatted_decimal_to_s { standard_builder.select(:price, options: %w[5 2.0]) }
          assert_html_has_tag(actual_html, 'option[selected]', value: '2.0', count: 1)
        end

        it 'should check the radio button that is the same number' do
          actual_html = with_formatted_decimal_to_s { standard_builder.radio_button(:price, value: '2') }
          assert_html_has_tag(actual_html, 'input[type=radio]', value: '2', checked: 'checked')
        end

        it 'should check the check box that is the same number' do
          actual_html = with_formatted_decimal_to_s { standard_builder.check_box(:price, value: '2.00') }
          assert_html_has_tag(actual_html, 'input[type=checkbox]', value: '2.00', checked: 'checked')
        end

        it 'should check the radio button of a collection whose id is the same number' do
          prices = [mock_model('Price', name: 'Two', id: 2), mock_model('Price', name: 'Five', id: 5)]
          actual_html = with_formatted_decimal_to_s { standard_builder.radio_button_group(:price, collection: prices) }
          assert_html_has_tag(actual_html, 'input[type=radio][checked]', value: '2', count: 1)
        end
      end

      it 'should compare other numbers as text' do
        @user.stubs(price: 2)
        assert_html_has_no_tag(standard_builder.select(:price, options: %w[2.0 5]), 'option[selected]')
      end
    end

    it 'should write BigDecimal options of a group in plain decimal notation' do
      actual_html = standard_builder.check_box_group(:price, options: [BigDecimal('1.5')])
      assert_html_has_tag(actual_html, 'label', content: '1.5', for: 'user_price_1.5')
    end

    it 'should write BigDecimal values of a collection in plain decimal notation' do
      prices = [mock_model('Price', name: BigDecimal('1.5'), id: BigDecimal('2'))]
      actual_html = standard_builder.radio_button_group(:price, collection: prices)
      assert_html_has_tag(actual_html, 'input[type=radio]', value: '2', id: 'user_price_2')
      assert_html_has_tag(actual_html, 'label', content: '1.5')
    end
  end

  describe 'for #telephone_field method' do
    it 'should display correct telephone field html' do
      actual_html = standard_builder.telephone_field(:telephone, class: 'numeric')
      assert_html_has_tag(actual_html, 'input.numeric[type=tel]', id: 'user_telephone', name: 'user[telephone]')
    end

    it 'should display correct telephone field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input.numeric[type=tel]', id: 'markup_user_telephone'
    end

    it 'should display correct telephone field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input.numeric[type=tel]', id: 'markup_user_telephone'
    end

    it 'should display correct telephone field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input.numeric[type=tel]', id: 'markup_user_telephone'
    end
  end

  describe 'for #search_field method' do
    it 'should display correct search field html' do
      actual_html = standard_builder.search_field(:search, class: 'string')
      assert_html_has_tag(actual_html, 'input.string[type=search]', id: 'user_search', name: 'user[search]')
    end

    it 'should display correct search field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input.string[type=search]', id: 'markup_user_search'
    end

    it 'should display correct search field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input.string[type=search]', id: 'markup_user_search'
    end

    it 'should display correct search field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input.string[type=search]', id: 'markup_user_search'
    end
  end

  describe 'for #email_field method' do
    it 'should display correct email field html' do
      actual_html = standard_builder.email_field(:email, class: 'string')
      assert_html_has_tag(actual_html, 'input.string[type=email]', id: 'user_email', name: 'user[email]')
    end

    it 'should display correct email field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input.string[type=email]', id: 'markup_user_email'
    end

    it 'should display correct email field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input.string[type=email]', id: 'markup_user_email'
    end

    it 'should display correct email field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input.string[type=email]', id: 'markup_user_email'
    end
  end

  describe 'for #url_field method' do
    it 'should display correct url field html' do
      actual_html = standard_builder.url_field(:webpage, class: 'string')
      assert_html_has_tag(actual_html, 'input.string[type=url]', id: 'user_webpage', name: 'user[webpage]')
    end

    it 'should display correct url field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input.string[type=url]', id: 'markup_user_webpage'
    end

    it 'should display correct url field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input.string[type=url]', id: 'markup_user_webpage'
    end

    it 'should display correct url field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input.string[type=url]', id: 'markup_user_webpage'
    end
  end

  describe 'for #check_box method' do
    it 'should display correct checkbox html' do
      actual_html = standard_builder.check_box(:confirm_destroy, class: 'large')
      assert_html_has_tag(actual_html, 'input.large[type=checkbox]', id: 'user_confirm_destroy', name: 'user[confirm_destroy]')
      assert_html_has_tag(actual_html, 'input[type=hidden]', name: 'user[confirm_destroy]', value: '0')
    end

    it 'should display correct checkbox html when checked' do
      actual_html = standard_builder.check_box(:confirm_destroy, checked: true)
      assert_html_has_tag(actual_html, 'input[type=checkbox]', checked: 'checked', name: 'user[confirm_destroy]')
    end

    it 'should display correct checkbox html as checked when object value matches' do
      @user.stubs(show_favorites: 'human')
      actual_html = standard_builder.check_box(:show_favorites, value: 'human')
      assert_html_has_tag(actual_html, 'input[type=checkbox]', checked: 'checked', name: 'user[show_favorites]')
    end

    it 'should display correct checkbox html as checked when object value is true' do
      @user.stubs(show_favorites: true)
      actual_html = standard_builder.check_box(:show_favorites, value: '1')
      assert_html_has_tag(actual_html, 'input[type=checkbox]', checked: 'checked', name: 'user[show_favorites]')
    end

    it 'should display correct checkbox html as unchecked when object value does not match' do
      @user.stubs(show_favorites: 'alien')
      actual_html = standard_builder.check_box(:show_favorites, value: 'human')
      assert_html_has_no_tag(actual_html, 'input[type=checkbox]', checked: 'checked')
    end

    it 'should display correct checkbox html as unchecked when object value is false' do
      @user.stubs(show_favorites: false)
      actual_html = standard_builder.check_box(:show_favorites, value: '1')
      assert_html_has_no_tag(actual_html, 'input[type=checkbox]', checked: 'checked')
    end

    it 'should display correct unchecked hidden field when specified' do
      actual_html = standard_builder.check_box(:show_favorites, value: 'female', uncheck_value: 'false')
      assert_html_has_tag(actual_html, 'input[type=hidden]', name: 'user[show_favorites]', value: 'false')
    end

    it 'should display correct checkbox in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input[type=checkbox]', checked: 'checked', id: 'markup_user_remember_me', name: 'markup_user[remember_me]'
    end

    it 'should display correct checkbox in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input[type=checkbox]', checked: 'checked', id: 'markup_user_remember_me', name: 'markup_user[remember_me]'
    end

    it 'should display correct checkbox in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input[type=checkbox]', checked: 'checked', id: 'markup_user_remember_me', name: 'markup_user[remember_me]'
    end
  end

  describe 'for #check_box_group and #radio_button_group methods' do
    it 'should display checkbox group html' do
      checkboxes = standard_builder.check_box_group(:role, collection: @user.role_types, fields: %i[name id], selected: [2, 3])
      assert_html_has_tag(checkboxes, 'input[type=checkbox]', value: '1')
      assert_html_has_no_tag(checkboxes, 'input[type=checkbox][checked]', value: '1')
      assert_html_has_tag(checkboxes, 'input[type=checkbox]', checked: 'checked', value: '2')
      assert_html_has_tag(checkboxes, 'label[for=user_role_3] input[name="user[role][]"][value="3"][checked]')
    end

    it 'should display checkbox group html and extract selected values from the object' do
      checkboxes = standard_builder.check_box_group(:roles, collection: @user.role_types, fields: %i[name id])
      assert_html_has_tag(checkboxes, 'input[type=checkbox][name="user[roles][]"][value="1"][checked]')
      assert_html_has_tag(checkboxes, 'input[type=checkbox][name="user[roles][]"][value="3"][checked]')
      assert_html_has_no_tag(checkboxes, 'input[type=checkbox][name="user[roles][]"][value="2"][checked]')
    end

    it 'should display radio group html' do
      radios = standard_builder.radio_button_group(:role, options: %w[red yellow blue], selected: 'yellow')
      assert_html_has_tag(radios, 'input[type=radio]', value: 'red')
      assert_html_has_no_tag(radios, 'input[type=radio][checked]', value: 'red')
      assert_html_has_tag(radios, 'input[type=radio]', checked: 'checked', value: 'yellow')
      assert_html_has_tag(radios, 'label[for=user_role_blue] input[name="user[role]"][value=blue]')
    end

    it 'should display radio group html and extract selected value from the object' do
      radios = standard_builder.radio_button_group(:role, collection: @user.role_types)
      assert_html_has_tag(radios, 'input[type=radio][value="1"][checked]')
      assert_html_has_no_tag(radios, 'input[type=radio][value="2"][checked]')
    end

    it 'should keep false option pair values in radio_button_group while keeping nil fallback' do
      radios = standard_builder.radio_button_group(
        :role, options: [['Yes', true], ['No', false], ['None', nil]], selected: 'false'
      )
      assert_html_has_tag(radios, 'label[for=user_role_true] input[type=radio][value="true"]')
      assert_html_has_tag(radios, 'label[for=user_role_false] input[type=radio][value="false"][checked]')
      assert_html_has_tag(radios, 'label[for=user_role_None] input[type=radio][value="None"]')
      assert_html_has_no_tag(radios, 'input[type=radio][value="No"]')
    end

    it 'should keep false option pair values in check_box_group while keeping nil fallback' do
      checkboxes = standard_builder.check_box_group(
        :role, options: [['Yes', true], ['No', false], ['None', nil]], selected: 'false'
      )
      assert_html_has_tag(checkboxes, 'label[for=user_role_true] input[type=checkbox][value="true"]')
      assert_html_has_tag(checkboxes, 'label[for=user_role_false] input[type=checkbox][value="false"][checked]')
      assert_html_has_tag(checkboxes, 'label[for=user_role_None] input[type=checkbox][value="None"]')
      assert_html_has_no_tag(checkboxes, 'input[type=checkbox][value="No"]')
    end

    it 'should select a Time without splitting it in radio_button_group' do
      time = Time.utc(2026, 1, 2, 3, 4, 5)
      opts = [[time.to_s, time], %w[UTC UTC], %w[2026 2026], %w[5 5]]
      radios = standard_builder.radio_button_group(:when, options: opts, selected: time)
      assert_html_has_tag(radios, 'input[type=radio][checked]', count: 1)
      assert_html_has_tag(radios, 'input[type=radio][checked]', value: time.to_s)
      assert_html_has_no_tag(radios, 'input[type=radio][checked]', value: 'UTC')
    end

    it 'should check the option of a field that holds a number, a symbol, true or a range' do
      { 1 => %w[1], :red => %w[red], true => %w[true], 1..2 => %w[1 2], nil => [] }.each do |value, checked|
        @user.stubs(choice: value)
        choices = value == true ? %w[true false] : ['1', '2', 'red', '']
        %i[radio_button_group check_box_group].each do |group|
          html = standard_builder.public_send(group, :choice, options: choices)
          assert_equal checked, html.scan(/value="([^"]*)"[^>]*checked/).flatten, "#{group} #{value.inspect}"
        end
      end
    end

    it 'should check the option selected: false names, not the one of the field' do
      @user.stubs(admin: true)
      html = standard_builder.radio_button_group(:admin, options: %w[true false], selected: false)
      assert_equal %w[false], html.scan(/value="([^"]*)"[^>]*checked/).flatten
    end

    it 'should select the time that a field of select holds' do
      time = Time.utc(2026, 1, 2, 3, 4, 5)
      @user.stubs(starts_at: time)
      html = standard_builder.select(:starts_at, options: ['UTC', '2026', time])
      assert_html_has_tag(html, 'select option[selected]', count: 1)
      assert_html_has_tag(html, 'select option[selected]', value: time.to_s)
    end

    it 'should select a Time without splitting it in check_box_group' do
      time = Time.utc(2026, 1, 2, 3, 4, 5)
      opts = [[time.to_s, time], %w[UTC UTC], %w[2026 2026], %w[5 5]]
      boxes = standard_builder.check_box_group(:when, options: opts, selected: time)
      assert_html_has_tag(boxes, 'input[type=checkbox][checked]', count: 1)
      assert_html_has_tag(boxes, 'input[type=checkbox][checked]', value: time.to_s)
    end
  end

  describe 'for a field holding true or false' do
    choices = [[%w[Yes 1], %w[No 0]], [['Yes', 1], ['No', 0]], [['Yes', true], ['No', false]], [%w[Yes true], %w[No false]]]

    it 'should choose the option that stands for it' do
      { true => 'Yes', false => 'No' }.each do |value, caption|
        @user.stubs(active: value)
        (choices + choices.map(&:reverse)).each do |options|
          assert_equal [caption], standard_builder.select(:active, options: options).scan(/selected="selected">(\w+)/).flatten
          assert_equal [caption], standard_builder.select(:active, grouped_options: [['Answer', options]]).scan(/selected="selected">(\w+)/).flatten
          assert_equal [caption], standard_builder.radio_button_group(:active, options: options).scan(%r{checked="checked" /> (\w+)}).flatten
        end
      end
    end

    it 'should leave 1 and 0 alone when another choice is made' do
      @user.stubs(active: false)
      [
        { selected: 1 }, { selected_options: '1' }, { value: 1 },
        { options: [['Yes', 1, { selected: true }], ['No', 0]] }, { options: [['Yes', 1, { selected: 'selected' }], ['No', 0]] },
        { options: nil, grouped_options: [['Active', [['Yes', 1, { selected: true }], ['No', 0]], { class: 'group' }]] },
        { options: [['Yes', 1, { value: 'false' }], ['No', 0]] }
      ].each do |given|
        html = standard_builder.select(:active, { options: [['Yes', 1], ['No', 0]] }.merge(given))
        assert_equal %w[Yes], html.scan(/selected="selected">(\w+)/).flatten
      end
      refute_includes standard_builder.select(:active, options: [['Yes', 1], ['No', 0]], value: nil), 'selected='
      html = standard_builder.radio_button_group(:active, options: [['Yes', 1], ['No', 0]], selected: 1)
      assert_equal %w[Yes], html.scan(%r{checked="checked" /> (\w+)}).flatten

      options = [['Always', true], ['Once', 1], ['Never', false], ['None', 0]]
      { true => 'Always', false => 'Never' }.each do |value, caption|
        @user.stubs(active: value)
        assert_equal [caption], standard_builder.select(:active, options: options).scan(/selected="selected">(\w+)/).flatten
        assert_equal [caption], standard_builder.radio_button_group(:active, options: options).scan(%r{checked="checked" /> (\w+)}).flatten
      end
    end

    it 'should render the menu once' do
      @user.stubs(active: true)
      calls = 0
      define_singleton_method(:select_tag) do |name, options = {}|
        calls += 1
        hint = options.delete(:hint)
        super(name, options) << content_tag(:small, hint)
      end
      html = standard_builder.select(:active, options: StringIO.new("1\n0\n").each_line(chomp: true), hint: 'Shown on the site')
      assert_equal %w[1], html.scan(/value="(\d)" selected="selected">/).flatten
      assert_match(%r{\A<select [^>]*id="user_active".*<option value="0">0</option>\n</select><small>Shown on the site</small>\z}m, html)
      assert_equal 1, calls
    end

    it 'should leave the markup of the options to options_for_select' do
      define_singleton_method(:options_for_select) { |items, state = {}| super(items, state).join.sub(' selected="selected"', ' selected').html_safe }
      { true => %w[Yes true], false => %w[No false] }.each do |value, option|
        @user.stubs(active: value)
        html = standard_builder.select(:active, options: [%w[Yes true], %w[No false]])
        assert_equal [option], html.scan(/value="(\w+)" selected>(\w+)/).map(&:reverse)
      end
      html = standard_builder.select(:active, grouped_options: { 'Active' => [['Yes', 1], ['No', 0]] }, disabled_options: 1)
      assert_equal %w[No], html.scan(/ selected>(\w+)/).flatten
      assert_equal %w[Yes], html.scan(/ disabled="disabled">(\w+)/).flatten
    end

    it 'should give options_for_select its options as they are' do
      given = []
      define_singleton_method(:options_for_select) { |items, _state = {}| given << items; ''.html_safe }
      define_singleton_method(:grouped_options_for_select) { |items, _state = {}| given << items; ''.html_safe }
      markup = '<option value="true" selected>Yes</option>'.html_safe
      groups = { 'Active' => [%w[Yes true]] }
      @user.stubs(active: true)
      standard_builder.select(:active, options: markup)
      standard_builder.select(:active, options: { 'Yes' => 'true' })
      standard_builder.select(:active, grouped_options: groups)
      assert_equal [markup, { 'Yes' => 'true' }, groups], given
      standard_builder.select(:active, options: [['On', 1, 'green'], ['Off', 0, 'red']])
      assert_equal [['On', 1, 'green'], ['Off', 0, 'red']], given.last
    end

    it 'should read the field once for a select' do
      @user.expects(:active).once.returns(false)
      assert_includes standard_builder.select(:active, options: [['No', 0]]), 'selected="selected"'
    end

    it 'should choose only what selected: and disabled_options: name' do
      @user.stubs(active: nil)
      refute_match(/disabled=|selected=/, standard_builder.select(:active, options: 0..1, selected: false, disabled_options: false))
      refute_includes standard_builder.radio_button_group(:active, options: [0, 1], selected: false), 'checked='
      refute_includes standard_builder.radio_button_group(:active, options: [0, 1], selected: true), 'checked='
      @user.stubs(active: true)
      assert_equal %w[1], standard_builder.radio_button_group(:active, options: [0, 1], selected: nil).scan(/value="(\d)"[^>]*checked/).flatten
      assert_equal %w[1], standard_builder.select(:active, options: 0..1, disabled_options: true).scan(/value="(\d)" selected="selected">/).flatten
    end

    it 'should choose the record of a collection by its id' do
      records = [mock_model('Role', id: 1, name: 'One'), mock_model('Role', id: 2, name: 'Two')]
      @user.stubs(active: records.last)
      assert_equal %w[2], standard_builder.radio_button_group(:active, collection: records).scan(/value="(\d)"[^>]*checked/).flatten
    end

    it 'should not choose 1 or 0 for a field holding text, or nothing' do
      ['true', 'false', 'yes', '', nil].each do |value|
        @user.stubs(active: value)
        refute_includes standard_builder.select(:active, options: [%w[Yes 1], %w[No 0]]), 'selected='
        refute_includes standard_builder.radio_button_group(:active, options: [%w[Yes 1], %w[No 0]]), 'checked='
      end
    end
  end

  describe 'for a field holding false' do
    it 'should send false back from a hidden or text field' do
      @user.stubs(active: false)
      inputs = Padrino::Helpers::FormBuilder::AbstractFormBuilder.field_types - %i[text_area password_field file_field radio_button check_box select color_field]
      inputs.each { |input| assert_includes standard_builder.send(input, :active), 'value="false"', input.to_s }
      assert_match(%r{>\s*false</textarea>}, standard_builder.text_area(:active))
    end

    it 'should leave the value out for a field holding nil' do
      @user.stubs(active: nil)
      %i[hidden_field text_field radio_button].each { |input| refute_includes standard_builder.send(input, :active), 'value=' }
    end

    it 'should leave the value out when it is given as false' do
      @user.stubs(active: true)
      assert_html_has_no_tag(standard_builder.hidden_field(:active, value: false), 'input[value]')
    end
  end

  describe 'for #radio_button method' do
    it 'should display correct radio button html' do
      actual_html = standard_builder.radio_button(:gender, value: 'male', class: 'large')
      assert_html_has_tag(actual_html, 'input.large[type=radio]', id: 'user_gender_male', name: 'user[gender]', value: 'male')
    end

    it 'should display correct radio button html when checked' do
      actual_html = standard_builder.radio_button(:gender, checked: true)
      assert_html_has_tag(actual_html, 'input[type=radio]', checked: 'checked', name: 'user[gender]')
    end

    it 'should display correct radio button html as checked when object value matches' do
      @user.stubs(gender: 'male')
      actual_html = standard_builder.radio_button(:gender, value: 'male')
      assert_html_has_tag(actual_html, 'input[type=radio]', checked: 'checked', name: 'user[gender]')
    end

    it 'should display correct radio button html as unchecked when object value does not match' do
      @user.stubs(gender: 'male')
      actual_html = standard_builder.radio_button(:gender, value: 'female')
      assert_html_has_no_tag(actual_html, 'input[type=radio]', checked: 'checked')
    end

    it 'should check only the radio button that matches a true or false field' do
      pairs = [%w[true false], %w[1 0], [1, 0], [true, false]]
      { true => [true, false], false => [false, true], nil => [false, false] }.each do |value, expected|
        @user.stubs(active: value)
        pairs.each do |pair|
          checked = pair.map { |item| standard_builder.radio_button(:active, value: item).include?('checked="checked"') }
          assert_equal expected, checked, "field #{value.inspect}, buttons #{pair.inspect}"
        end
      end
    end

    it 'should not take the text false or true for 0 or 1' do
      %w[false true].each do |text|
        @user.stubs(active: text)
        checked = %w[true 1 false 0].select { |item| standard_builder.radio_button(:active, value: item).include?('checked="checked"') }
        assert_equal [text], checked
      end
    end

    it 'should leave the choice to the checked option' do
      @user.stubs(active: true)
      refute_includes standard_builder.radio_button(:active, value: '1', checked: false), 'checked'
      assert_includes standard_builder.radio_button(:active, value: '0', checked: true), 'checked="checked"'
    end

    it 'should check neither radio button when a true field has other values' do
      @user.stubs(active: true)
      %w[yes no].each { |item| refute_includes standard_builder.radio_button(:active, value: item), 'checked' }
    end

    it 'should submit false for a radio button whose value is false' do
      @user.stubs(active: true)
      actual_html = standard_builder.radio_button(:active, value: false)
      assert_html_has_tag(actual_html, 'input[type=radio]', id: 'user_active_false', name: 'user[active]', value: 'false')
    end

    it 'should display correct radio button in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input[type=radio]', id: 'markup_user_gender_male', name: 'markup_user[gender]', value: 'male'
      assert_response_has_tag '#demo input[type=radio]', id: 'markup_user_gender_female', name: 'markup_user[gender]', value: 'female'
      assert_response_has_tag '#demo input[type=radio][checked=checked]', id: 'markup_user_gender_male'
    end

    it 'should display correct radio button in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input[type=radio]', id: 'markup_user_gender_male', name: 'markup_user[gender]', value: 'male'
      assert_response_has_tag '#demo input[type=radio]', id: 'markup_user_gender_female', name: 'markup_user[gender]', value: 'female'
      assert_response_has_tag '#demo input[type=radio][checked=checked]', id: 'markup_user_gender_male'
    end

    it 'should display correct radio button in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input[type=radio]', id: 'markup_user_gender_male', name: 'markup_user[gender]', value: 'male'
      assert_response_has_tag '#demo input[type=radio]', id: 'markup_user_gender_female', name: 'markup_user[gender]', value: 'female'
      assert_response_has_tag '#demo input[type=radio][checked=checked]', id: 'markup_user_gender_male'
    end
  end

  describe 'for #text_area method' do
    it 'should display correct text_area html' do
      actual_html = standard_builder.text_area(:about, class: 'large')
      assert_html_has_tag(actual_html, 'textarea.large', id: 'user_about', name: 'user[about]')
    end

    it 'should display correct text_area html and content' do
      actual_html = standard_builder.text_area(:about, value: 'Demo', rows: '5', cols: '6')
      assert_html_has_tag(actual_html, 'textarea', id: 'user_about', content: 'Demo', rows: '5', cols: '6')
    end

    it 'should display correct text_area in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'user-about'
      assert_response_has_tag '#demo2 textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'textarea'
    end

    it 'should display correct text_area in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'user-about'
      assert_response_has_tag '#demo2 textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'textarea'
    end

    it 'should display correct text_area in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'user-about'
      assert_response_has_tag '#demo2 textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'textarea'
    end
  end

  describe 'for #password_field method' do
    it 'should display correct password_field html' do
      actual_html = standard_builder.password_field(:code, class: 'large')
      assert_html_has_tag(actual_html, 'input.large[type=password]', id: 'user_code', name: 'user[code]')
    end

    it 'should display correct password_field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input', type: 'password', class: 'user-password', value: 'secret'
      assert_response_has_tag '#demo2 input', type: 'password', class: 'input', name: 'markup_user[code]'
    end

    it 'should display correct password_field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input', type: 'password', class: 'user-password', value: 'secret'
      assert_response_has_tag '#demo2 input', type: 'password', class: 'input', name: 'markup_user[code]'
    end

    it 'should display correct password_field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input', type: 'password', class: 'user-password', value: 'secret'
      assert_response_has_tag '#demo2 input', type: 'password', class: 'input', name: 'markup_user[code]'
    end
  end

  describe 'for #file_field method' do
    it 'should display correct file_field html' do
      actual_html = standard_builder.file_field(:photo, class: 'large')
      assert_html_has_tag(actual_html, 'input.large[type=file]', id: 'user_photo', name: 'user[photo]')
    end

    it 'should display correct file_field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo  input.user-photo', type: 'file', name: 'markup_user[photo]', id: 'markup_user_photo'
      assert_response_has_tag '#demo2 input.upload', type: 'file', name: 'markup_user[photo]', id: 'markup_user_photo'
    end

    it 'should display correct file_field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo  input.user-photo', type: 'file', name: 'markup_user[photo]', id: 'markup_user_photo'
      assert_response_has_tag '#demo2 input.upload', type: 'file', name: 'markup_user[photo]', id: 'markup_user_photo'
    end

    it 'should display correct file_field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo  input.user-photo', type: 'file', name: 'markup_user[photo]', id: 'markup_user_photo'
      assert_response_has_tag '#demo2 input.upload', type: 'file', name: 'markup_user[photo]', id: 'markup_user_photo'
    end

    it 'should display correct form html with multipart, even if no multipart option is specified' do
      actual_html = form_for(@user, '/register', "accept-charset": 'UTF-8') { |f| f.file_field :photo }
      assert_html_has_tag(actual_html, 'form', "accept-charset": 'UTF-8', action: '/register', enctype: 'multipart/form-data')
    end

    it 'should display correct form html without multipart, if multipart option is specified false' do
      actual_html = form_for(@user, '/register', "accept-charset": 'UTF-8', multipart: false) { |f| f.file_field :photo }
      assert_html_has_no_tag(actual_html, 'form', "accept-charset": 'UTF-8', action: '/register', enctype: 'multipart/form-data')
    end
  end

  describe 'for #select method' do
    it 'should display correct select html' do
      actual_html = standard_builder.select(:state, options: %w[California Texas Wyoming], class: 'selecty')
      assert_html_has_tag(actual_html, 'select.selecty', id: 'user_state', name: 'user[state]')
      assert_html_has_tag(actual_html, 'select.selecty option', count: 3)
      assert_html_has_tag(actual_html, 'select.selecty option', value: 'California', content: 'California')
      assert_html_has_tag(actual_html, 'select.selecty option', value: 'Texas',      content: 'Texas')
      assert_html_has_tag(actual_html, 'select.selecty option', value: 'Wyoming',    content: 'Wyoming')
    end

    it 'should display correct select html with selected item if it matches value' do
      @user.stubs(state: 'California')
      actual_html = standard_builder.select(:state, options: %w[California Texas Wyoming])
      assert_html_has_tag(actual_html, 'select', id: 'user_state', name: 'user[state]')
      assert_html_has_tag(actual_html, 'select option', selected: 'selected', count: 1)
      assert_html_has_tag(actual_html, 'select option', value: 'California', selected: 'selected')
    end

    it 'should display correct select html with selected item if it matches full value' do
      @user.stubs(state: 'Cali')
      actual_html = standard_builder.select(:state, options: %w[Cali California Texas Wyoming])
      assert_html_has_tag(actual_html, 'select', id: 'user_state', name: 'user[state]')
      assert_html_has_tag(actual_html, 'select option', selected: 'selected', count: 1)
      assert_html_has_tag(actual_html, 'select option', value: 'Cali', selected: 'selected')
      assert_html_has_tag(actual_html, 'select option', value: 'California')
    end

    it 'should display correct select html with multiple selected items' do
      @user.stubs(pickles: %w[foo bar])
      actual_html = standard_builder.select(
        :pickles, options: [['Foo', 'foo'], ['Bar', 'bar'], ['Baz', 'baz'], ['Bar Buz', 'bar buz']]
      )
      assert_html_has_tag(actual_html, 'option', value: 'foo', content: 'Foo', selected: 'selected')
      assert_html_has_tag(actual_html, 'option', value: 'bar', content: 'Bar', selected: 'selected')
      assert_html_has_tag(actual_html, 'option', value: 'baz', content: 'Baz')
      assert_html_has_tag(actual_html, 'option', value: 'bar buz', content: 'Bar Buz')
    end

    it 'should display correct select html with include_blank true' do
      actual_html = standard_builder.select(:state, options: %w[California Texas Wyoming], include_blank: true)
      assert_html_has_tag(actual_html, 'select', id: 'user_state', name: 'user[state]')
      assert_html_has_tag(actual_html, 'select option', count: 4)
      assert_html_has_tag(actual_html, 'select option:first-child', content: '')
      assert_html_has_tag(actual_html, 'select option:first-child', value: '')
    end

    it 'should select a false option pair when the object field is false' do
      @user.stubs(active: false)
      actual_html = standard_builder.select(:active, options: [['Yes', true], ['No', false], ['None', nil]])
      assert_html_has_tag(actual_html, 'select option', value: 'true', content: 'Yes')
      assert_html_has_tag(actual_html, 'select option', value: 'false', content: 'No', selected: 'selected')
      assert_html_has_tag(actual_html, 'select option', value: 'None', content: 'None')
      assert_html_has_tag(actual_html, 'select option[selected]', count: 1)
    end

    it 'should display correct select html with include_blank string' do
      actual_html = standard_builder.select(:state, options: %w[California Texas Wyoming], include_blank: 'Select')
      assert_html_has_tag(actual_html, 'select', id: 'user_state', name: 'user[state]')
      assert_html_has_tag(actual_html, 'select option', count: 4)
      assert_html_has_tag(actual_html, 'select option:first-child', content: 'Select')
      assert_html_has_tag(actual_html, 'select option:first-child', value: '')
    end

    it 'should display correct select html with collection passed in' do
      actual_html = standard_builder.select(:role, collection: @user.role_types, fields: %i[name id])
      assert_html_has_tag(actual_html, 'select', id: 'user_role', name: 'user[role]')
      assert_html_has_tag(actual_html, 'select option', count: 3)
      assert_html_has_tag(actual_html, 'select option', value: '1', content: 'Admin', selected: 'selected')
      assert_html_has_tag(actual_html, 'select option', value: '2', content: 'Moderate')
      assert_html_has_tag(actual_html, 'select option', value: '3', content: 'Limited')
    end

    it 'should display correct select in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'user-about'
      assert_response_has_tag '#demo2 textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'textarea'
    end

    it 'should display correct select in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'user-about'
      assert_response_has_tag '#demo2 textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'textarea'
    end

    it 'should display correct select in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'user-about'
      assert_response_has_tag '#demo2 textarea', name: 'markup_user[about]', id: 'markup_user_about', class: 'textarea'
    end
  end

  describe 'for #submit method' do
    it 'should display correct submit button html with no options' do
      actual_html = standard_builder.submit
      assert_html_has_tag(actual_html, 'input[type=submit]', value: 'Submit')
    end

    it 'should display correct submit button html with no caption' do
      actual_html = standard_builder.submit(class: 'btn')
      assert_html_has_tag(actual_html, 'input.btn[type=submit]', value: 'Submit')
    end

    it 'should display correct submit button html with nil caption' do
      actual_html = standard_builder.submit(nil, class: 'btn')
      assert_html_has_tag(actual_html, 'input.btn[type=submit]')
      assert actual_html !~ %r{ value \* = }x
    end

    it 'should display correct submit button html' do
      actual_html = standard_builder.submit('Commit', class: 'large')
      assert_html_has_tag(actual_html, 'input.large[type=submit]', value: 'Commit')
    end

    it 'should display correct submit button in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input', type: 'submit', id: 'demo-button', class: 'success'
      assert_response_has_tag '#demo2 input', type: 'submit', class: 'button', value: 'Create'
    end

    it 'should display correct submit button in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input', type: 'submit', id: 'demo-button', class: 'success'
      assert_response_has_tag '#demo2 input', type: 'submit', class: 'button', value: 'Create'
    end

    it 'should display correct submit button in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input', type: 'submit', id: 'demo-button', class: 'success'
      assert_response_has_tag '#demo2 input', type: 'submit', class: 'button', value: 'Create'
    end
  end

  describe 'for #image_submit method' do
    before do
      @stamp = stop_time_for_test.to_i
    end

    it 'should display correct image submit button html with no options' do
      actual_html = standard_builder.image_submit('buttons/ok.png')
      assert_html_has_tag(actual_html, 'input[type=image]', src: "/images/buttons/ok.png?#{@stamp}")
    end

    it 'should display correct image submit button html' do
      actual_html = standard_builder.image_submit('/system/ok.png', class: 'large')
      assert_html_has_tag(actual_html, 'input.large[type=image]', src: '/system/ok.png')
    end

    it 'should display correct image submit button in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input', type: 'image', id: 'image-button', src: "/images/buttons/post.png?#{@stamp}"
      assert_response_has_tag '#demo2 input', type: 'image', class: 'image', src: "/images/buttons/ok.png?#{@stamp}"
    end

    it 'should display correct image submit button in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input', type: 'image', id: 'image-button', src: "/images/buttons/post.png?#{@stamp}"
      assert_response_has_tag '#demo2 input', type: 'image', class: 'image', src: "/images/buttons/ok.png?#{@stamp}"
    end

    it 'should display correct image submit button in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input', type: 'image', id: 'image-button', src: "/images/buttons/post.png?#{@stamp}"
      assert_response_has_tag '#demo2 input', type: 'image', class: 'image', src: "/images/buttons/ok.png?#{@stamp}"
    end
  end

  describe 'for #fields_for method' do
    before do
      @telephone = mock_model('Telephone', number: '4568769876')
      @user.stubs(:telephone).returns(@telephone)
      @businesses = [mock_model('Business', name: 'Silver', new_record?: false, id: 20)]
      @businesses << mock_model('Business', name: 'Gold', new_record?: true)
      @addresses = [mock_model('Address', name: 'Foo', new_record?: false, id: 20, businesses: @businesses)]
      @addresses << mock_model('Address', name: 'Bar', new_record?: true, businesses: @businesses)
      @user.stubs(:addresses).returns(@addresses)
    end

    it 'should display nested children fields one-to-one within form' do
      actual_html = standard_builder.fields_for :telephone do |child_form|
        child_form.label(:number) + child_form.text_field(:number) + child_form.check_box('_destroy')
      end

      assert_html_has_tag(actual_html, 'label', for: 'user_telephone_attributes_number')
      assert_html_has_tag(actual_html, 'input', type: 'text', id: 'user_telephone_attributes_number', name: 'user[telephone_attributes][number]', value: '4568769876')
      assert_html_has_tag(actual_html, 'input', type: 'hidden', name: 'user[telephone_attributes][_destroy]', value: '0')
      assert_html_has_tag(actual_html, 'input', type: 'checkbox', id: 'user_telephone_attributes__destroy', name: 'user[telephone_attributes][_destroy]', value: '1')
    end

    it 'should display nested children fields one-to-many within form' do
      actual_html = standard_builder.fields_for(:addresses) do |child_form|
        html = child_form.label(:name)
        html << child_form.check_box('_destroy') unless child_form.object.new_record?
        html << child_form.text_field(:name)
      end
      # Address 1 (Saved)
      assert_html_has_tag(actual_html, 'input', type: 'hidden', id: 'user_addresses_attributes_0_id', name: 'user[addresses_attributes][0][id]', value: '20')
      assert_html_has_tag(actual_html, 'label', for: 'user_addresses_attributes_0_name', content: 'Name')
      assert_html_has_tag(actual_html, 'input', type: 'text', id: 'user_addresses_attributes_0_name', name: 'user[addresses_attributes][0][name]')
      assert_html_has_tag(actual_html, 'input', type: 'checkbox', id: 'user_addresses_attributes_0__destroy', name: 'user[addresses_attributes][0][_destroy]')
      # Address 2 (New)
      assert_html_has_no_tag(actual_html, 'input', type: 'hidden', id: 'user_addresses_attributes_1_id')
      assert_html_has_tag(actual_html, 'label', for: 'user_addresses_attributes_1_name', content: 'Name')
      assert_html_has_tag(actual_html, 'input', type: 'text', id: 'user_addresses_attributes_1_name', name: 'user[addresses_attributes][1][name]')
      assert_html_has_no_tag(actual_html, 'input', type: 'checkbox', id: 'user_addresses_attributes_1__destroy')
    end

    it 'should display fields for explicit instance object' do
      address = mock_model('Address', name: 'Page', new_record?: false, id: 40)
      actual_html = standard_builder.fields_for(:addresses, address) do |child_form|
        html = child_form.label(:name)
        html << child_form.text_field(:name)
        html << child_form.check_box('_destroy')
      end
      assert_html_has_tag(actual_html, 'input', type: 'hidden', id: 'user_addresses_attributes_0_id', name: 'user[addresses_attributes][0][id]', value: '40')
      assert_html_has_tag(actual_html, 'label', for: 'user_addresses_attributes_0_name', content: 'Name')
      assert_html_has_tag(actual_html, 'input', type: 'text', id: 'user_addresses_attributes_0_name', name: 'user[addresses_attributes][0][name]', value: 'Page')
      assert_html_has_tag(actual_html, 'input', type: 'checkbox', id: 'user_addresses_attributes_0__destroy', name: 'user[addresses_attributes][0][_destroy]', value: '1')
    end

    it 'should display fields for collection object' do
      addresses = @addresses + [mock_model('Address', name: 'Walter', new_record?: false, id: 50)]
      actual_html = standard_builder.fields_for(:addresses, addresses) do |child_form|
        child_form.label(:name) + child_form.text_field(:name) + child_form.check_box('_destroy')
      end

      # Address 1
      assert_html_has_tag(actual_html, 'input', type: 'hidden', id: 'user_addresses_attributes_0_id', name: 'user[addresses_attributes][0][id]', value: '20')
      assert_html_has_tag(actual_html, 'label', for: 'user_addresses_attributes_0_name', content: 'Name')
      assert_html_has_tag(actual_html, 'input', type: 'text', id: 'user_addresses_attributes_0_name', name: 'user[addresses_attributes][0][name]', value: 'Foo')
      assert_html_has_tag(actual_html, 'input', type: 'checkbox', id: 'user_addresses_attributes_0__destroy', name: 'user[addresses_attributes][0][_destroy]')
      # Address 3
      assert_html_has_tag(actual_html, 'input', type: 'hidden', id: 'user_addresses_attributes_2_id', value: '50')
      assert_html_has_tag(actual_html, 'label', for: 'user_addresses_attributes_2_name', content: 'Name')
      assert_html_has_tag(actual_html, 'input', type: 'text', id: 'user_addresses_attributes_2_name', name: 'user[addresses_attributes][2][name]', value: 'Walter')
      assert_html_has_tag(actual_html, 'input', type: 'checkbox', id: 'user_addresses_attributes_2__destroy')
    end

    it 'should display fields for arbitrarily deep nested forms' do
      actual_html = standard_builder.fields_for :addresses do |child_form|
        child_form.fields_for(:businesses) do |second_child_form|
          second_child_form.label(:name) +
            second_child_form.text_field(:name) +
            second_child_form.check_box('_destroy')
        end
      end

      assert_html_has_tag(actual_html, 'label', for: 'user_addresses_attributes_1_businesses_attributes_0_name', content: 'Name')
      assert_html_has_tag(actual_html, 'input', type: 'text', id: 'user_addresses_attributes_1_businesses_attributes_0_name', name: 'user[addresses_attributes][1][businesses_attributes][0][name]')
    end

    it 'should display fields for nested forms with custom indices' do
      actual_html = standard_builder.fields_for :addresses do |child_form|
        html = ''.html_safe
        child_form.object.businesses.each_with_index do |business, i|
          html += child_form.fields_for(:businesses, business, index: ('a'..'z').to_a[i]) do |second_child_form|
            second_child_form.label(:name) +
              second_child_form.text_field(:name) +
              second_child_form.check_box('_destroy')
          end
        end
        html
      end

      assert_html_has_tag(actual_html, 'label', for: 'user_addresses_attributes_1_businesses_attributes_a_name', content: 'Name')
      assert_html_has_tag(actual_html, 'input', type: 'text', id: 'user_addresses_attributes_1_businesses_attributes_a_name', name: 'user[addresses_attributes][1][businesses_attributes][a][name]')
    end

    it 'should display nested children fields in erb' do
      get '/erb/fields_for'
      # Telephone
      assert_response_has_tag('label', for: 'markup_user_telephone_attributes_number')
      assert_response_has_tag('input', type: 'text', id: 'markup_user_telephone_attributes_number', name: 'markup_user[telephone_attributes][number]', value: '62634576545')
      # Address 1 (Saved)
      assert_response_has_tag('input', type: 'hidden', id: 'markup_user_addresses_attributes_0_id', name: 'markup_user[addresses_attributes][0][id]', value: '25')
      assert_response_has_tag('label', for: 'markup_user_addresses_attributes_0_name', content: 'Name')
      assert_response_has_tag('input', type: 'text', id: 'markup_user_addresses_attributes_0_name', name: 'markup_user[addresses_attributes][0][name]')
      assert_response_has_tag('input', type: 'checkbox', id: 'markup_user_addresses_attributes_0__destroy', name: 'markup_user[addresses_attributes][0][_destroy]')
      # Address 2 (New)
      assert_response_has_no_tag('input', type: 'hidden', id: 'markup_user_addresses_attributes_1_id')
      assert_response_has_tag('label', for: 'markup_user_addresses_attributes_1_name', content: 'Name')
      assert_response_has_tag('input', type: 'text', id: 'markup_user_addresses_attributes_1_name', name: 'markup_user[addresses_attributes][1][name]')
      assert_response_has_no_tag('input', type: 'checkbox', id: 'markup_user_addresses_attributes_1__destroy')
    end

    it 'should display nested children fields in haml' do
      get '/haml/fields_for'
      # Telephone
      assert_response_has_tag('label', for: 'markup_user_telephone_attributes_number')
      assert_response_has_tag('input', type: 'text', id: 'markup_user_telephone_attributes_number', name: 'markup_user[telephone_attributes][number]', value: '62634576545')
      # Address 1 (Saved)
      assert_response_has_tag('input', type: 'hidden', id: 'markup_user_addresses_attributes_0_id', name: 'markup_user[addresses_attributes][0][id]', value: '25')
      assert_response_has_tag('label', for: 'markup_user_addresses_attributes_0_name', content: 'Name')
      assert_response_has_tag('input', type: 'text', id: 'markup_user_addresses_attributes_0_name', name: 'markup_user[addresses_attributes][0][name]')
      assert_response_has_tag('input', type: 'checkbox', id: 'markup_user_addresses_attributes_0__destroy', name: 'markup_user[addresses_attributes][0][_destroy]')
      # Address 2 (New)
      assert_response_has_no_tag('input', type: 'hidden', id: 'markup_user_addresses_attributes_1_id')
      assert_response_has_tag('label', for: 'markup_user_addresses_attributes_1_name', content: 'Name')
      assert_response_has_tag('input', type: 'text', id: 'markup_user_addresses_attributes_1_name', name: 'markup_user[addresses_attributes][1][name]')
      assert_response_has_no_tag('input', type: 'checkbox', id: 'markup_user_addresses_attributes_1__destroy')
    end

    it 'should display nested children fields in slim' do
      get '/slim/fields_for'
      # Telephone
      assert_response_has_tag('label', for: 'markup_user_telephone_attributes_number')
      assert_response_has_tag('input', type: 'text', id: 'markup_user_telephone_attributes_number', name: 'markup_user[telephone_attributes][number]', value: '62634576545')
      # Address 1 (Saved)
      assert_response_has_tag('input', type: 'hidden', id: 'markup_user_addresses_attributes_0_id', name: 'markup_user[addresses_attributes][0][id]', value: '25')
      assert_response_has_tag('label', for: 'markup_user_addresses_attributes_0_name', content: 'Name')
      assert_response_has_tag('input', type: 'text', id: 'markup_user_addresses_attributes_0_name', name: 'markup_user[addresses_attributes][0][name]')
      assert_response_has_tag('input', type: 'checkbox', id: 'markup_user_addresses_attributes_0__destroy', name: 'markup_user[addresses_attributes][0][_destroy]')
      # Address 2 (New)
      assert_response_has_no_tag('input', type: 'hidden', id: 'markup_user_addresses_attributes_1_id')
      assert_response_has_tag('label', for: 'markup_user_addresses_attributes_1_name', content: 'Name')
      assert_response_has_tag('input', type: 'text', id: 'markup_user_addresses_attributes_1_name', name: 'markup_user[addresses_attributes][1][name]')
      assert_response_has_no_tag('input', type: 'checkbox', id: 'markup_user_addresses_attributes_1__destroy')
    end

    describe 'for Sequel models' do
      let(:comment_class) { Class.new(Sequel::Model(Sequel.mock(columns: %i[id body])[:comments])) }
      let(:saved) { comment_class.load(id: 7, body: 'saved') }
      let(:post_class) do
        Class.new(Sequel::Model(Sequel.mock(columns: %i[id])[:posts])).tap do |model|
          model.one_to_many(:comments, class: comment_class)
          model.one_to_one(:comment, class: comment_class)
          model.plugin(:nested_attributes)
        end
      end

      # The names, without "post", and values of the fields for the children of a post.
      def nested_fields(association, children, arguments = [], post = post_class.load(id: 1), &block)
        post.associations[association.to_sym] = children
        builder = Padrino::Helpers::FormBuilder::StandardFormBuilder.new(self, post, as: 'post')
        html = builder.fields_for(association, *arguments, &block || ->(form) { form.text_field(:body) })
        html.scan(/name="post([^"]*)"(?: value="([^"]*)")?/)
      end

      it 'should index the children and send the id of the saved ones' do
        post_class.nested_attributes(:comments)
        expected = [%w[[comments_attributes][0][body] saved], %w[[comments_attributes][0][id] 7], %w[[comments_attributes][1][body] draft]]
        assert_equal expected, nested_fields(:comments, [saved, comment_class.new(body: 'draft')])
        assert_equal expected, nested_fields(:comments, [], [[saved, comment_class.new(body: 'draft')]])
      end

      it 'should not index a single child, saved or new' do
        post_class.nested_attributes(:comment)
        assert_equal [%w[[comment_attributes][body] saved], %w[[comment_attributes][id] 7]], nested_fields('comment', saved)
        assert_equal [%w[[comment_attributes][body] saved], %w[[comment_attributes][id] 7]], nested_fields(:comment, saved)
        assert_equal [%w[[comment_attributes][body] draft]], nested_fields(:comment, comment_class.new(body: 'draft'))
        assert_equal [%w[[comment_attributes][body] draft]], nested_fields(:comment, nil, [comment_class.new(body: 'draft')])
      end

      it 'should leave the key out with include_id: false' do
        post_class.nested_attributes(:comments)
        [[{ include_id: false }], [[saved], { include_id: false }]].each do |arguments|
          assert_equal [%w[[comments_attributes][0][body] saved]], nested_fields(:comments, [saved], arguments)
        end
        assert_equal [%w[[comments_attributes][3][body] saved], %w[[comments_attributes][3][id] 7]], nested_fields(:comments, [saved], [{ index: 3 }])
      end

      it 'should send the primary key of the model as the plugin compares it' do
        values = { code: BigDecimal('12.5'), post_id: 1, position: 2, body: 'saved' }
        { code: %w[0.125e2], %i[post_id position] => %w[1 2], nil => [] }.each do |key, expected|
          model = Class.new(Sequel::Model(Sequel.mock(columns: values.keys)[:comments])) { key ? set_primary_key(key) : no_primary_key }
          post_class.one_to_many(:notes, class: model, key: :post_id)
          post_class.nested_attributes(:notes)
          names = Array(key).map { |name| "[notes_attributes][0][#{name}]" }
          assert_equal names.zip(expected), nested_fields(:notes, [model.load(values)]) { |form| form.label(:body) }
          own = nested_fields(:notes, [model.load(values)]) { |form| Array(key).last(1).map { |name| form.number_field(name) }.join.html_safe }
          assert_equal names.sort, own.map(&:first).sort
          [model.load(body: 'saved'), model.new.set_fields(values, values.keys), Struct.new(:body).new('plain')].each do |child|
            assert_empty nested_fields(:notes, [child]) { |form| form.label(:body) }
          end
        end
      end

      it 'should not send a key that the form has a field for, unless it is disabled' do
        post_class.nested_attributes(:comments)
        [[:hidden_field, '7'], [:number_field, '7'], [:hidden_field, 'x7', { value: 'x7' }]].each do |input, value, options|
          expected = [['[comments_attributes][0][id]', value], %w[[comments_attributes][0][body] saved]]
          assert_equal expected, nested_fields(:comments, [saved]) { |form| form.send(input, :id, options || {}) + form.text_field(:body) }
        end
        disabled = nested_fields(:comments, [saved]) { |form| form.text_field(:id, value: 'No. 7', title: "Can't change", disabled: true) }
        assert_equal [['[comments_attributes][0][id]', 'No. 7'], %w[[comments_attributes][0][id] 7]], disabled
      end

      it 'should send the id of a child that is not a Sequel model' do
        post_class.nested_attributes(:comments)
        child = Struct.new(:id, :body) { def new_record?; id.nil?; end }
        expected = [%w[[comments_attributes][0][body] a], %w[[comments_attributes][0][id] 5], %w[[comments_attributes][1][body] b]]
        assert_equal expected, nested_fields(:comments, [child.new(5, 'a'), child.new(nil, 'b')])
      end

      it 'should not send the keys of records that the parent can not have' do
        reply_class = Class.new(Sequel::Model(Sequel.mock(columns: %i[id body])[:replies]))
        comment_class.one_to_many(:replies, class: reply_class)
        comment_class.plugin(:nested_attributes)
        comment_class.nested_attributes(:replies)
        post_class.nested_attributes(:comments)
        saved.associations[:replies] = [reply_class.load(id: 9, body: 'reply')]
        keys = lambda do |arguments, post|
          nested_fields(:comments, [saved], arguments, post) { |form| form.fields_for(:replies) { |reply| reply.text_field(:body) } }.map(&:last)
        end

        assert_equal %w[reply 9 7], keys.call([], post_class.load(id: 1))
        assert_equal %w[reply], keys.call([], post_class.new)
        assert_equal %w[reply], keys.call([{ include_id: false }], post_class.load(id: 1))
      end

      it 'should keep what the block returns' do
        post_class.nested_attributes(:comments)
        builder = Padrino::Helpers::FormBuilder::StandardFormBuilder.new(self, post_class.load(id: 1), as: 'post')
        assert_equal %(<input type="hidden" name="post[comments_attributes][0][id]" value="7" id="post_comments_attributes_0_id" />\n), builder.fields_for(:comments, [saved]) { |_| nil }
        assert_equal '<b>plain</b>', fields_for(@user) { |_| '<b>plain</b>' }
        assert_nil(fields_for(@user) { |_| nil })
      end

      it 'should leave the fields alone when the plugin does not save them' do
        post_class.nested_attributes(:comments)
        post_class.define_method(:comment_attributes=) { |attributes| attributes }
        assert_equal [%w[[comment_attributes][0][body] saved]], nested_fields(:comment, saved)

        post_class.one_to_one(:note, class: comment_class)
        Class.new(post_class) { nested_attributes(:note) }
        assert_equal [%w[[note_attributes][0][body] saved]], nested_fields(:note, saved)

        presenter = SimpleDelegator.new(post_class.load(id: 1))
        presenter.define_singleton_method(:model) { __getobj__ }
        assert_equal [%w[[comments_attributes][0][body] saved]], nested_fields(:comments, [saved], [], presenter)
      end
    end

    it 'should send the id of a saved child once, or not at all with include_id: false' do
      @user.stubs(role: mock_model('Role', id: 5, name: 'Admin', new_record?: false), 'role_attributes=': nil)
      expected = '<input type="text" name="user[role_attributes][name]" value="Admin" id="user_role_attributes_name" />'
      own_id = '<input type="hidden" name="user[role_attributes][id]" value="5" id="user_role_attributes_id" />'
      assert_equal "#{own_id}\n", standard_builder.fields_for(:role) { |form| form.hidden_field(:id) }
      renamed = standard_builder.fields_for(:role) { |form| form.hidden_field(:id, name: 'order[]') }
      assert_equal %w[order[] user[role_attributes][id]], renamed.scan(/name="([^"]*)"/).flatten
      with_id, without_id = [[], [{ include_id: false }]].map { |options| standard_builder.fields_for(:role, *options) { |form| form.text_field(:name) } }
      assert_equal "#{expected}#{own_id}\n", with_id
      assert_equal "#{expected}\n", without_id

      # Builders from an app, with their own @options and a hidden_field that takes no options.
      builder = Class.new(Padrino::Helpers::FormBuilder::StandardFormBuilder) do
        def initialize(*)
          super
          @options = {}
        end

        def hidden_field(field)
          super(field, {})
        end
      end
      assert_equal "#{expected}#{own_id}\n", builder.new(self, @user).fields_for(:role) { |form| form.text_field(:name) }

      nested = { parent: standard_builder, association: :role }
      assert_equal "#{expected}#{own_id}", fields_for(@user.role, nested: nested) { |form| form.text_field(:name) }
    end
  end

  # ===========================
  # StandardFormBuilder
  # ===========================

  describe 'for #text_field_block method' do
    it 'should display correct text field block html' do
      actual_html = standard_builder.text_field_block(:first_name, class: 'large', caption: 'FName')
      assert_html_has_tag(actual_html, 'p label', for: 'user_first_name', content: 'FName')
      assert_html_has_tag(actual_html, 'p input.large[type=text]', value: 'Joe', id: 'user_first_name', name: 'user[first_name]')
    end

    it 'should display correct text field block in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_username', content: 'Nickname: ', class: 'label'
      assert_response_has_tag '#demo2 p input', type: 'text', name: 'markup_user[username]', id: 'markup_user_username'
    end

    it 'should display correct text field block in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_username', content: 'Nickname: ', class: 'label'
      assert_response_has_tag '#demo2 p input', type: 'text', name: 'markup_user[username]', id: 'markup_user_username'
    end

    it 'should display correct text field block in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_username', content: 'Nickname: ', class: 'label'
      assert_response_has_tag '#demo2 p input', type: 'text', name: 'markup_user[username]', id: 'markup_user_username'
    end
  end

  describe 'for #text_area_block method' do
    it 'should display correct text area block html' do
      actual_html = standard_builder.text_area_block(:about, class: 'large', caption: 'About Me')
      assert_html_has_tag(actual_html, 'p label', for: 'user_about', content: 'About Me')
      assert_html_has_tag(actual_html, 'p textarea', id: 'user_about', name: 'user[about]')
    end

    it 'should display correct text area block in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_about', content: 'About: '
      assert_response_has_tag '#demo2 p textarea', name: 'markup_user[about]', id: 'markup_user_about'
    end

    it 'should display correct text area block in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_about', content: 'About: '
      assert_response_has_tag '#demo2 p textarea', name: 'markup_user[about]', id: 'markup_user_about'
    end

    it 'should display correct text area block in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_about', content: 'About: '
      assert_response_has_tag '#demo2 p textarea', name: 'markup_user[about]', id: 'markup_user_about'
    end
  end

  describe 'for #password_field_block method' do
    it 'should display correct password field block html' do
      actual_html = standard_builder.password_field_block(:keycode, class: 'large', caption: 'Code: ')
      assert_html_has_tag(actual_html, 'p label', for: 'user_keycode', content: 'Code: ')
      assert_html_has_tag(actual_html, 'p input.large[type=password]', id: 'user_keycode', name: 'user[keycode]')
    end

    it 'should display correct password field block in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_code', content: 'Code: '
      assert_response_has_tag '#demo2 p input', type: 'password', name: 'markup_user[code]', id: 'markup_user_code'
    end

    it 'should display correct password field block in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_code', content: 'Code: '
      assert_response_has_tag '#demo2 p input', type: 'password', name: 'markup_user[code]', id: 'markup_user_code'
    end

    it 'should display correct password field block in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_code', content: 'Code: '
      assert_response_has_tag '#demo2 p input', type: 'password', name: 'markup_user[code]', id: 'markup_user_code'
    end
  end

  describe 'for #file_field_block method' do
    it 'should display correct file field block html' do
      actual_html = standard_builder.file_field_block(:photo, class: 'large', caption: 'Photo: ')
      assert_html_has_tag(actual_html, 'p label', for: 'user_photo', content: 'Photo: ')
      assert_html_has_tag(actual_html, 'p input.large[type=file]', id: 'user_photo', name: 'user[photo]')
    end

    it 'should display correct file field block in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_photo', content: 'Photo: '
      assert_response_has_tag '#demo2 p input.upload', type: 'file', name: 'markup_user[photo]', id: 'markup_user_photo'
    end

    it 'should display correct file field block in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_photo', content: 'Photo: '
      assert_response_has_tag '#demo2 p input.upload', type: 'file', name: 'markup_user[photo]', id: 'markup_user_photo'
    end

    it 'should display correct file field block in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_photo', content: 'Photo: '
      assert_response_has_tag '#demo2 p input.upload', type: 'file', name: 'markup_user[photo]', id: 'markup_user_photo'
    end
  end

  describe 'for #check_box_block method' do
    it 'should display correct check box block html' do
      actual_html = standard_builder.check_box_block(:remember_me, class: 'large', caption: 'Remember session?')
      assert_html_has_tag(actual_html, 'p label', for: 'user_remember_me', content: 'Remember session?')
      assert_html_has_tag(actual_html, 'p input.large[type=checkbox]', id: 'user_remember_me', name: 'user[remember_me]')
    end

    it 'should display correct check box block in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_remember_me', content: 'Remember me: '
      assert_response_has_tag '#demo2 p input.checker', type: 'checkbox', name: 'markup_user[remember_me]'
    end

    it 'should display correct check box block in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_remember_me', content: 'Remember me: '
      assert_response_has_tag '#demo2 p input.checker', type: 'checkbox', name: 'markup_user[remember_me]'
    end

    it 'should display correct check box block in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_remember_me', content: 'Remember me: '
      assert_response_has_tag '#demo2 p input.checker', type: 'checkbox', name: 'markup_user[remember_me]'
    end
  end

  describe 'for #select_block method' do
    it 'should display correct select_block block html' do
      actual_html = standard_builder.select_block(:country, options: %w[USA Canada], class: 'large', caption: 'Your country')
      assert_html_has_tag(actual_html, 'p label', for: 'user_country', content: 'Your country')
      assert_html_has_tag(actual_html, 'p select', id: 'user_country', name: 'user[country]')
      assert_html_has_tag(actual_html, 'p select option', content: 'USA')
      assert_html_has_tag(actual_html, 'p select option', content: 'Canada')
    end

    it 'should display correct select_block block in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_state', content: 'State: '
      assert_response_has_tag '#demo2 p select', name: 'markup_user[state]', id: 'markup_user_state'
      assert_response_has_tag '#demo2 p select option', content: 'California'
      assert_response_has_tag '#demo2 p select option', content: 'Texas'
    end

    it 'should display correct select_block block in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_state', content: 'State: '
      assert_response_has_tag '#demo2 p select', name: 'markup_user[state]', id: 'markup_user_state'
    end

    it 'should display correct select_block block in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo2 p label', for: 'markup_user_state', content: 'State: '
      assert_response_has_tag '#demo2 p select', name: 'markup_user[state]', id: 'markup_user_state'
    end
  end

  describe 'for #submit_block method' do
    it 'should display correct submit block html' do
      actual_html = standard_builder.submit_block('Update', class: 'large')
      assert_html_has_tag(actual_html, 'p input.large[type=submit]', value: 'Update')
    end

    it 'should display correct submit block in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo2 p input', type: 'submit', class: 'button'
    end

    it 'should display correct submit block in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo2 p input', type: 'submit', class: 'button'
    end

    it 'should display correct submit block in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo2 p input', type: 'submit', class: 'button'
    end
  end

  describe 'for #image_submit_block method' do
    before do
      @stamp = stop_time_for_test.to_i
    end

    it 'should display correct image submit block html' do
      actual_html = standard_builder.image_submit_block('buttons/ok.png', class: 'large')
      assert_html_has_tag(actual_html, 'p input.large[type=image]', src: "/images/buttons/ok.png?#{@stamp}")
    end

    it 'should display correct image submit block in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo2 p input', type: 'image', class: 'image', src: "/images/buttons/ok.png?#{@stamp}"
    end

    it 'should display correct image submit block in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo2 p input', type: 'image', class: 'image', src: "/images/buttons/ok.png?#{@stamp}"
    end
  end

  describe 'for #datetime_field method' do
    it 'should display correct datetime field html' do
      actual_html = standard_builder.datetime_field(:datetime)
      assert_html_has_tag(actual_html, 'input[type=datetime-local]', id: 'user_datetime', name: 'user[datetime]')
    end

    it 'should format DateTime to correct value if min and max and value options exist' do
      max = DateTime.new(2000, 4, 1, 12, 0, 0)
      min = DateTime.new(1993, 2, 24, 12, 30, 45)
      value = DateTime.new(2000, 4, 1, 12, 0, 0)
      actual_html = standard_builder.datetime_field(:datetime, max: max, min: min, value: value)
      expected = {
        id: 'user_datetime',
        max: '2000-04-01T12:00:00',
        min: '1993-02-24T12:30:45',
        value: '2000-04-01T12:00:00'
      }
      assert_html_has_tag(actual_html, 'input[type=datetime-local]', expected)
    end

    it 'should format a Time taken from the object' do
      @user.stubs(:starts_at).returns(Time.new(2000, 4, 1, 12, 0, 0, '+09:00'))
      actual_html = standard_builder.datetime_field(:starts_at)
      assert_html_has_tag(actual_html, 'input[type=datetime-local]', id: 'user_starts_at', name: 'user[starts_at]', value: '2000-04-01T12:00:00')
    end

    it 'should format a Time taken from the object in datetime_field_block' do
      @user.stubs(:starts_at).returns(Time.new(2000, 4, 1, 12, 0, 0, '+09:00'))
      actual_html = standard_builder.datetime_field_block(:starts_at)
      assert_html_has_tag(actual_html, 'p label', for: 'user_starts_at')
      assert_html_has_tag(actual_html, 'p input[type=datetime-local]', id: 'user_starts_at', value: '2000-04-01T12:00:00')
    end

    it 'should use an app override of datetime_field_tag' do
      extend(Module.new do
        def datetime_field_tag(name, options = {})
          super(name, options.merge(class: 'app-datetime'))
        end
      end)
      actual_html = standard_builder.datetime_field(:datetime)
      assert_html_has_tag(actual_html, 'input[type=datetime-local]', name: 'user[datetime]', class: 'app-datetime')
    end

    it 'should display correct datetime field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input[type=datetime-local]', id: 'markup_user_datetime', max: '2000-04-01T12:00:00'
    end

    it 'should display correct datetime field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input[type=datetime-local]', id: 'markup_user_datetime', max: '2000-04-01T12:00:00'
    end

    it 'should display correct datetime field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input[type=datetime-local]', id: 'markup_user_datetime', max: '2000-04-01T12:00:00'
    end
  end

  describe 'for #datetime_local_field method' do
    it 'should display correct datetime-local field html' do
      actual_html = standard_builder.datetime_local_field(:datetime_local)
      assert_html_has_tag(actual_html, 'input[type=datetime-local]', id: 'user_datetime_local', name: 'user[datetime_local]')
    end

    it 'should format DateTime to correct value if min and max and value options exist' do
      max = DateTime.new(2000, 4, 1, 12, 0, 0)
      min = DateTime.new(1993, 2, 24, 12, 30, 45)
      value = DateTime.new(2000, 4, 1, 12, 0, 0)
      actual_html = standard_builder.datetime_local_field(:datetime_local, max: max, min: min, value: value)
      expected = {
        id: 'user_datetime_local',
        max: '2000-04-01T12:00:00',
        min: '1993-02-24T12:30:45',
        value: '2000-04-01T12:00:00'
      }
      assert_html_has_tag(actual_html, 'input[type=datetime-local]', expected)
    end

    it 'should display correct datetime-local field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input[type=datetime-local]', id: 'markup_user_datetime_local'
    end

    it 'should display correct datetime-local field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input[type=datetime-local]', id: 'markup_user_datetime_local'
    end

    it 'should display correct datetime-local field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input[type=datetime-local]', id: 'markup_user_datetime_local'
    end
  end

  describe 'for #date_field method' do
    it 'should display correct date field html' do
      actual_html = standard_builder.date_field(:date)
      assert_html_has_tag(actual_html, 'input[type=date]', id: 'user_date', name: 'user[date]')
    end

    it 'should format DateTime to correct value if min and max and value options exist' do
      max = DateTime.new(2000, 4, 1)
      min = DateTime.new(1993, 2, 24)
      value = DateTime.new(2000, 4, 1)
      actual_html = standard_builder.date_field(:date, max: max, min: min, value: value)
      expected = {
        id: 'user_date',
        max: '2000-04-01',
        min: '1993-02-24',
        value: '2000-04-01'
      }
      assert_html_has_tag(actual_html, 'input[type=date]', expected)
    end

    it 'should display correct date field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input[type=date]', id: 'markup_user_date'
    end

    it 'should display correct date field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input[type=date]', id: 'markup_user_date'
    end

    it 'should display correct date field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input[type=date]', id: 'markup_user_date'
    end
  end

  describe 'for #month_field method' do
    it 'should display correct month field html' do
      actual_html = standard_builder.month_field(:month)
      assert_html_has_tag(actual_html, 'input[type=month]', id: 'user_month', name: 'user[month]')
    end

    it 'should format DateTime to correct value if min and max and value options exist' do
      max = DateTime.new(2000, 4, 1)
      min = DateTime.new(1993, 2, 24)
      value = DateTime.new(2000, 4, 1)
      actual_html = standard_builder.month_field(:month, max: max, min: min, value: value)
      expected = {
        id: 'user_month',
        max: '2000-04',
        min: '1993-02',
        value: '2000-04'
      }
      assert_html_has_tag(actual_html, 'input[type=month]', expected)
    end

    it 'should display correct month field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input[type=month]', id: 'markup_user_month'
    end

    it 'should display correct month field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input[type=month]', id: 'markup_user_month'
    end

    it 'should display correct month field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input[type=month]', id: 'markup_user_month'
    end
  end

  describe 'for #week_field method' do
    it 'should display correct week field html' do
      actual_html = standard_builder.week_field(:week)
      assert_html_has_tag(actual_html, 'input[type=week]', id: 'user_week', name: 'user[week]')
    end

    it 'should format DateTime to correct value if min and max and value options exist' do
      max = DateTime.new(2000, 4, 1)
      min = DateTime.new(1993, 2, 24)
      value = DateTime.new(2000, 4, 1)
      actual_html = standard_builder.week_field(:week, max: max, min: min, value: value)
      expected = {
        id: 'user_week',
        max: '2000-W13',
        min: '1993-W08',
        value: '2000-W13'
      }
      assert_html_has_tag(actual_html, 'input[type=week]', expected)
    end

    it 'should format ISO 8601 week values across year boundaries for value, min, and max' do
      @user.stubs(:week).returns('2026-W01')
      actual_html = standard_builder.week_field(:week, min: Date.new(2021, 1, 1), max: '2026-W02')
      assert_html_has_tag(actual_html, 'input[type=week]',
                          id: 'user_week',
                          min: '2020-W53',
                          max: '2026-W02',
                          value: '2026-W01')
    end

    it 'should display correct week field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input[type=week]', id: 'markup_user_week'
    end

    it 'should display correct week field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input[type=week]', id: 'markup_user_week'
    end

    it 'should display correct week field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input[type=week]', id: 'markup_user_week'
    end
  end

  describe 'for #time_field method' do
    it 'should display correct time field html' do
      actual_html = standard_builder.time_field(:time)
      assert_html_has_tag(actual_html, 'input[type=time]', id: 'user_time', name: 'user[time]')
    end

    it 'should format DateTime to correct value if min and max and value options exist' do
      max = Time.new(2008, 6, 21, 13, 30, 0)
      min = Time.new(1993, 2, 24, 1, 19, 12)
      value = Time.new(2008, 6, 21, 13, 30, 0)
      actual_html = standard_builder.time_field(:time, max: max, min: min, value: value)
      expected = {
        id: 'user_time',
        max: '13:30:00.000',
        min: '01:19:12.000',
        value: '13:30:00.000'
      }
      assert_html_has_tag(actual_html, 'input[type=time]', expected)
    end

    it 'should display correct time field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input[type=time]', id: 'markup_user_time'
    end

    it 'should display correct time field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input[type=time]', id: 'markup_user_time'
    end

    it 'should display correct time field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input[type=time]', id: 'markup_user_time'
    end
  end

  describe 'for #color_field method' do
    it 'should display correct color field html' do
      actual_html = standard_builder.color_field(:color)
      assert_html_has_tag(actual_html, 'input[type=color]', id: 'user_color', name: 'user[color]')
    end

    it 'should display correct color field in haml' do
      get '/haml/form_for'
      assert_response_has_tag '#demo input[type=color]', id: 'markup_user_color', value: '#ff0000'
    end

    it 'should display correct color field in erb' do
      get '/erb/form_for'
      assert_response_has_tag '#demo input[type=color]', id: 'markup_user_color', value: '#ff0000'
    end

    it 'should display correct color field in slim' do
      get '/slim/form_for'
      assert_response_has_tag '#demo input[type=color]', id: 'markup_user_color', value: '#ff0000'
    end
  end
end
