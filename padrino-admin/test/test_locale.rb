require_relative 'helper'

describe 'Filters' do
  Dir[File.expand_path('../lib/padrino-admin/locale/admin/*.yml', __dir__)].each do |file|
    name = File.basename(file, '.yml')
    it "should have a vaild #{name} locale for admin" do
      base = YAML.load_file(file)
      base = base[name]['padrino']['admin']
      assert base
      assert base['save']
      assert base['cancel']
      assert base['list']
      assert base['edit']
      assert base['new']
      assert base['show']
      assert base['delete']
      assert base['confirm']
      assert base['created_at']
      assert base['all']
      assert base['profile']
      assert base['settings']
      assert base['logout']
      %w[
        previous next pagination search search_placeholder
        clear clear_search no_search_results search_failed showing page_of page_num
      ].each do |key|
        assert base[key], "Missing admin locale key #{key} in #{name}.yml"
      end
      assert_includes base['showing'], '%{from}'
      assert_includes base['showing'], '%{to}'
      assert_includes base['showing'], '%{total}'
      assert_includes base['page_of'], '%{page}'
      assert_includes base['page_of'], '%{total}'
      assert_includes base['page_num'], '%{page}'
    end
  end
end
