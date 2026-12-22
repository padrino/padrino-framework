require_relative '../helper'
require 'json'
require 'nokogiri'
require 'open3'
require 'rack/test'
require 'securerandom'
require 'uri'

describe 'AdminListsV2' do
  def setup
    @apptmp = "#{Dir.tmpdir}/padrino-tests/#{SecureRandom.hex(8)}"
    FileUtils.mkdir_p(@apptmp)
  end

  def teardown
    FileUtils.rm_rf(@apptmp)
  end

  it 'exposes only admin_list-prefixed public helper methods' do
    methods = Padrino::Admin::Helpers::ListHelpers.public_instance_methods(false).map(&:to_s)
    assert_equal %w[admin_list admin_list_pagination admin_list_params admin_list_sort_header], methods.sort
  end

  %w[sequel activerecord].each do |orm|
    describe "generated v2 list on #{orm} (no JS, Page model collision, sorting, search, pagination, hostile inputs)" do
      it "drives pagination, sorting, search, Page model state preservation, and hostile inputs on #{orm}" do
        skip 'activerecord and sqlite3 are only bundled on MRI' if RUBY_ENGINE == 'jruby'

        capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", "-d=#{orm}", '-e=erb') }
        project = "#{@apptmp}/sample_project"
        capture_io { generate(:admin_app, '-e=erb', "--root=#{project}") }

        script = <<~'RUBY'
          ENV['RACK_ENV'] = 'development'
          require 'json'
          require 'nokogiri'
          require 'rack/test'
          require 'uri'

          module BCrypt
            class Password < String
              def self.create(secret)
                new("hashed:#{secret}")
              end
              def ==(other)
                to_s == "hashed:#{other}"
              end
              alias is_password? ==
            end
          end

          if ENV['ORM'] == 'sequel'
            require 'sequel'
            DB = Sequel.sqlite
            DB.create_table(:accounts) do
              primary_key :id
              String :name; String :surname; String :email; String :crypted_password; String :role
            end
            DB.create_table(:pages) do
              primary_key :id
              String :title
              String :body, text: true
              String :secret_token
              Integer :rank
            end
            DB.create_table(:metrics) do
              primary_key :id
              Integer :total
              TrueClass :active
            end
            File.write('config/database.rb', "Sequel::Model.db = DB\n")
            File.write('models/page.rb', <<~MODEL)
              class Page < Sequel::Model
              end
            MODEL
            File.write('models/metric.rb', <<~MODEL)
              class Metric < Sequel::Model
              end
            MODEL
          else
            require 'active_record'
            ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
            ActiveRecord::Schema.verbose = false
            ActiveRecord::Schema.define do
              create_table(:accounts) do |t|
                t.string :name; t.string :surname; t.string :email; t.string :crypted_password; t.string :role
              end
              create_table(:pages) do |t|
                t.string :title
                t.text :body
                t.string :secret_token
                t.integer :rank
              end
              create_table(:metrics) do |t|
                t.integer :total
                t.boolean :active
              end
            end
            File.write('config/database.rb', "# already established in memory\n")
            File.write('models/page.rb', <<~MODEL)
              class Page < ActiveRecord::Base
              end
            MODEL
            File.write('models/metric.rb', <<~MODEL)
              class Metric < ActiveRecord::Base
              end
            MODEL
          end

          require File.expand_path('config/boot')
          require 'thor/group'
          require 'padrino-gen'
          Padrino::Generators.load_components!
          Padrino::Generators::AdminPage.start(%w[page metric -r .])
          # Hide secret_token from the generated allowlist to prove allowlist enforcement on a real column.
          pages_ctrl = File.read('admin/controllers/pages.rb')
          pages_ctrl = pages_ctrl.sub('"secret_token", ', '').sub(', "secret_token"', '')
          File.write('admin/controllers/pages.rb', pages_ctrl)
          load 'admin/controllers/pages.rb'
          load 'admin/controllers/metrics.rb'
          SampleProject::Admin.access_control.roles_for(:admin) do |role|
            role.project_module :pages, '/pages'
            role.project_module :metrics, '/metrics'
          end

          Account.create(name: 'Ada', surname: 'Lovelace', email: 'ada@example.com', role: 'admin',
                         password: 'password123', password_confirmation: 'password123')

          # Seed 35 pages: 31 standard ("MatchItem" / "OtherItem" with tied ranks), plus 4 special-char titles.
          31.times do |i|
            label = i < 28 ? format('MatchItem %02d', i + 1) : format('OtherItem %02d', i + 1)
            Page.create(title: label, body: "Body #{i + 1}", secret_token: "tok-#{35 - i}", rank: 10)
          end
          Page.create(title: '100% legit', body: 'percent', secret_token: 'tok-p', rank: 1)
          Page.create(title: 'a_b literal', body: 'underscore', secret_token: 'tok-u', rank: 2)
          Page.create(title: 'wow!bang', body: 'bang', secret_token: 'tok-b', rank: 3)
          Page.create(title: 'back\\slash', body: 'bslash', secret_token: 'tok-s', rank: 4)
          Metric.create(total: 42, active: true)

          browser = Rack::Test::Session.new(Padrino.application)
          extract_token = lambda do |html, selector = 'form'|
            doc = Nokogiri::HTML(html)
            form = doc.at_css(selector)
            raise "Missing form #{selector}" unless form
            form.at_css('input[name="authenticity_token"]')['value']
          end

          browser.get('/admin/sessions/new')
          token = extract_token.call(browser.last_response.body)
          browser.post('/admin/sessions/create', authenticity_token: token, email: 'ada@example.com', password: 'password123')

          # 1. Default page 1: 25 rows, PK descending, aria-sort=descending on id, Showing 1-25 of 35
          browser.get('/admin/pages')
          p1_doc = Nokogiri::HTML(browser.last_response.body)
          p1_ids = p1_doc.css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }
          id_aria = p1_doc.at_css('#list thead th[aria-sort]')['aria-sort']
          summary_p1 = p1_doc.at_css('.admin-pagination p')&.text.to_s
          search_label = p1_doc.at_css('form[role="search"] label[for="admin-search-q"]')&.text.to_s

          # 2. Page 2: 10 rows, non-overlapping with page 1, aria-current=page on 2
          browser.get('/admin/pages?page=2')
          p2_doc = Nokogiri::HTML(browser.last_response.body)
          p2_ids = p2_doc.css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }
          p2_current = p2_doc.at_css('.pagination [aria-current="page"]')&.text.to_s

          # 3. Stable sort with ties (rank=10 across 31 rows) -> page 1 + page 2 cover all 35 unique ids
          browser.get('/admin/pages?sort=rank')
          s1_ids = Nokogiri::HTML(browser.last_response.body).css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }
          browser.get('/admin/pages?sort=rank&page=2')
          s2_ids = Nokogiri::HTML(browser.last_response.body).css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }
          rank_aria = Nokogiri::HTML(browser.last_response.body).css('#list thead th').find { |th| th.text.strip.casecmp('rank').zero? }['aria-sort']

          # Ties follow the primary key in the direction of the sort, which is not the order SQLite finds them in.
          browser.get('/admin/pages?sort=-rank')
          tied_ids = Nokogiri::HTML(browser.last_response.body).css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }

          # Links and the search form carry the sort and the search, and what was typed stays text.
          browser.get('/admin/pages?sort=rank&q=MatchItem')
          link_doc = Nokogiri::HTML(browser.last_response.body)
          rank_link = link_doc.css('#list thead th a').find { |a| a.text.strip.casecmp('rank').zero? }['href']
          next_link = link_doc.at_css('.pagination a[rel="next"]')['href']
          search_sort = link_doc.at_css('form[role="search"] input[name="sort"]')&.[]('value')
          browser.get('/admin/pages?sort=rank&q=MatchItem&page=2')
          page2_doc = Nokogiri::HTML(browser.last_response.body)
          title_link = page2_doc.css('#list thead th a').find { |a| a.text.strip.casecmp('title').zero? }['href']
          clear_link = page2_doc.at_css('form[role="search"] a')['href']
          markup = '"><img src=x onerror=alert(1)>'
          browser.get("/admin/pages?q=#{URI.encode_www_form_component(markup)}")
          markup_doc = Nokogiri::HTML(browser.last_response.body)
          markup_kept = markup_doc.at_css('#admin-search-q')['value'] == markup && markup_doc.css('img[src="x"]').empty?

          # 4. Allowlist enforcement: unlisted real column & SQL injection string fall back to default PK desc
          browser.get('/admin/pages?sort=secret_token')
          unlisted_ids = Nokogiri::HTML(browser.last_response.body).css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }
          browser.get('/admin/pages?sort=id;DROP+TABLE+pages')
          sqli_status = browser.last_response.status
          sqli_ids = Nokogiri::HTML(browser.last_response.body).css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }

          # 5. Search escaping for %, _, !, \, case-insensitivity, empty query, and no-match state
          search_matches = {}
          ['100%', 'a_b', 'wow!bang', 'back\\slash', 'MATCHITEM 01'].each do |term|
            browser.get("/admin/pages?q=#{URI.encode_www_form_component(term)}")
            doc = Nokogiri::HTML(browser.last_response.body)
            search_matches[term] = doc.css('#list tbody tr td:nth-child(3)').map { |td| td.text.strip }
          end
          browser.get('/admin/pages?q=+++')
          empty_q_count = Nokogiri::HTML(browser.last_response.body).css('#list tbody tr').size
          run_sql = ->(sql) { ENV['ORM'] == 'sequel' ? Page.db.run(sql) : Page.connection.execute(sql) }
          run_sql.call('ALTER TABLE pages RENAME COLUMN title TO moved')
          browser.get('/admin/pages?q=%C3%A9t%C3%A9')
          failed_search = [browser.last_response.status, Nokogiri::HTML(browser.last_response.body).at_css('.admin-card p').text]
          run_sql.call('ALTER TABLE pages RENAME COLUMN moved TO title')
          browser.get('/admin/pages?q=zzzz-no-such-record')
          nomatch_doc = Nokogiri::HTML(browser.last_response.body)
          nomatch_status = browser.last_response.status
          nomatch_has_search_form = !nomatch_doc.at_css('form[role="search"]').nil?
          nomatch_has_clear = !nomatch_doc.at_css('a[href="/admin/pages"]').nil?

          # 6. Page past the end & huge page=10**30 render last page (200 OK, no redirect)
          browser.get('/admin/pages?page=99')
          past_status = browser.last_response.status
          past_ids = Nokogiri::HTML(browser.last_response.body).css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }
          browser.get("/admin/pages?page=#{10**30}")
          huge_status = browser.last_response.status
          huge_ids = Nokogiri::HTML(browser.last_response.body).css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }

          # 7. Capped count past the end renders page 1 with "5+"
          orig_cap = Padrino::Admin::Helpers::ListHelpers::COUNT_CAP
          Padrino::Admin::Helpers::ListHelpers.send(:remove_const, :COUNT_CAP)
          Padrino::Admin::Helpers::ListHelpers.const_set(:COUNT_CAP, 5)
          begin
            browser.get('/admin/pages?page=99')
            capped_doc = Nokogiri::HTML(browser.last_response.body)
            capped_ids = capped_doc.css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }
            capped_summary = capped_doc.at_css('.admin-pagination p')&.text.to_s
          ensure
            Padrino::Admin::Helpers::ListHelpers.send(:remove_const, :COUNT_CAP)
            Padrino::Admin::Helpers::ListHelpers.const_set(:COUNT_CAP, orig_cap)
          end

          # 8. Hostile inputs all return 200 OK
          hostile_statuses = [
            '/admin/pages?page[]=1&sort[]=title&q[]=a',
            '/admin/pages?page[a]=1&sort[a]=title&q[a]=x',
            '/admin/pages?page=%FF&sort=%FF&q=%FF%FE',
            '/admin/pages?q=abc%00def',
            "/admin/pages?q=#{'a' * 5000}"
          ].map do |path|
            browser.get(path)
            browser.last_response.status
          end

          # 9. Model without searchable columns omits search form
          browser.get('/admin/metrics')
          metrics_has_search = !Nokogiri::HTML(browser.last_response.body).at_css('form[role="search"]').nil?

          # 10. Page model collision: edit -> update, delete, destroy_many preserve page=2&sort=-title&q=MatchItem
          state_qs = 'page=2&sort=-title&q=MatchItem'
          browser.get("/admin/pages?#{state_qs}")
          st_doc = Nokogiri::HTML(browser.last_response.body)
          page2_match_ids = st_doc.css('#list tbody input.admin-row-checkbox').map { |el| el['value'].to_i }
          first_p2_id = page2_match_ids[0]
          second_p2_id = page2_match_ids[1]
          third_p2_id = page2_match_ids[2]
          edit_href = st_doc.at_css("a[href*='/pages/edit/#{first_p2_id}']")['href']

          browser.get(edit_href)
          edit_doc = Nokogiri::HTML(browser.last_response.body)
          update_action = edit_doc.at_css("form[action*='/pages/update/#{first_p2_id}']")['action']
          cancel_href = edit_doc.css("form[action*='/pages/update/'] a").last['href']
          has_hidden_page_input = !edit_doc.at_css('input[type="hidden"][name="page"]').nil?
          token = extract_token.call(browser.last_response.body, "form[action*='/pages/update/#{first_p2_id}']")
          browser.put(update_action, authenticity_token: token, page: { title: 'MatchItem 00 Updated', body: 'Edited', rank: '10' })
          update_redirect = browser.last_response['Location']
          browser.put(update_action, authenticity_token: token, page: { rank: '10' }, save_and_continue: 'true')
          continue_redirect = browser.last_response['Location']
          updated_title = (ENV['ORM'] == 'sequel' ? Page[first_p2_id] : Page.find(first_p2_id)).title

          # Single delete preserves query state
          browser.get("/admin/pages?#{state_qs}")
          del_doc = Nokogiri::HTML(browser.last_response.body)
          del_form = del_doc.at_css("form[action*='/pages/destroy/#{second_p2_id}']")
          del_token = del_form.at_css('input[name="authenticity_token"]')['value']
          browser.delete(del_form['action'], authenticity_token: del_token)
          delete_redirect = browser.last_response['Location']

          # Bulk delete on page 2 only deletes checked visible row(s) and preserves query state
          browser.get("/admin/pages?#{state_qs}")
          bulk_doc = Nokogiri::HTML(browser.last_response.body)
          bulk_form = bulk_doc.at_css('#bulk-delete-form')
          bulk_token = bulk_form.at_css('input[name="authenticity_token"]')['value']
          count_before_bulk = Page.count
          browser.delete(bulk_form['action'], authenticity_token: bulk_token)
          none_ticked_redirect = browser.last_response['Location']
          browser.delete(bulk_form['action'], authenticity_token: bulk_token, page_ids: [third_p2_id.to_s])
          bulk_redirect = browser.last_response['Location']
          count_after_bulk = Page.count

          puts "RESULTS #{JSON.generate(
            p1_size: p1_ids.size, p2_size: p2_ids.size,
            p1_desc: p1_ids == p1_ids.sort.reverse,
            pages_disjoint_total: (p1_ids + p2_ids).uniq.size,
            id_aria: id_aria, summary_p1: summary_p1, search_label: search_label, p2_current: p2_current,
            tied_in_order: tied_ids == tied_ids.sort.reverse, rank_link: rank_link, next_link: next_link, search_sort: search_sort,
            title_link: title_link, clear_link: clear_link, markup_kept: markup_kept, cancel_href: cancel_href, continue_redirect: continue_redirect,
            stable_tie_total: (s1_ids + s2_ids).uniq.size, rank_aria: rank_aria,
            unlisted_falls_back: unlisted_ids == p1_ids,
            sqli_status: sqli_status, sqli_falls_back: sqli_ids == p1_ids,
            search_matches: search_matches, empty_q_count: empty_q_count,
            failed_search: failed_search, nomatch_status: nomatch_status, nomatch_has_search_form: nomatch_has_search_form, nomatch_has_clear: nomatch_has_clear,
            past_status: past_status, past_matches_p2: past_ids == p2_ids,
            huge_status: huge_status, huge_matches_p2: huge_ids == p2_ids,
            capped_matches_p1: capped_ids == p1_ids, capped_summary: capped_summary,
            hostile_statuses: hostile_statuses, metrics_has_search: metrics_has_search,
            page2_match_size: page2_match_ids.size, edit_href: edit_href, update_action: update_action,
            has_hidden_page_input: has_hidden_page_input, updated_title: updated_title,
            update_redirect: update_redirect, delete_redirect: delete_redirect, bulk_redirect: bulk_redirect, none_ticked_redirect: none_ticked_redirect,
            bulk_deleted_only_one: (count_before_bulk - count_after_bulk) == 1
          )}"
        RUBY

        env = { 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__), 'ORM' => orm }
        out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script, chdir: project)
        raw = out[/^RESULTS (.*)$/, 1]
        assert raw, "#{status}\n#{out}\n#{err}"
        r = JSON.parse(raw)

        assert_equal 25, r['p1_size']
        assert_equal [200, "This search couldn't be done."], r['failed_search']
        assert_equal 10, r['p2_size']
        assert r['p1_desc'], 'expected default sort to be primary key descending'
        assert_equal 35, r['pages_disjoint_total']
        assert_equal 'descending', r['id_aria']
        assert_includes r['summary_p1'], '1'
        assert_includes r['summary_p1'], '25'
        assert_includes r['summary_p1'], '35'
        refute_empty r['search_label']
        assert_equal '2', r['p2_current']
        assert_equal 35, r['stable_tie_total'], 'expected tied rank rows to stay disjoint across pages'
        assert_equal 'ascending', r['rank_aria']
        assert r['tied_in_order'], 'expected ties to follow the primary key'
        assert_equal '/admin/pages?sort=-rank&q=MatchItem', r['rank_link']
        assert_equal '/admin/pages?sort=rank&q=MatchItem&page=2', r['next_link']
        assert_equal 'rank', r['search_sort']
        assert_equal '/admin/pages?sort=title&q=MatchItem', r['title_link'], 'expected a new order to start on the first page'
        assert_equal '/admin/pages?sort=rank', r['clear_link']
        assert r['markup_kept'], 'expected the searched text to be escaped'
        assert_equal '/admin/pages?page=2&sort=-title&q=MatchItem', r['cancel_href']
        assert_match(%r{/admin/pages/edit/\d+\?page=2&sort=-title&q=MatchItem\z}, r['continue_redirect'])
        assert r['unlisted_falls_back'], 'expected unlisted real column sort to fall back to default'
        assert_equal 200, r['sqli_status']
        assert r['sqli_falls_back']
        assert_equal ['100% legit'], r['search_matches']['100%']
        assert_equal ['a_b literal'], r['search_matches']['a_b']
        assert_equal ['wow!bang'], r['search_matches']['wow!bang']
        assert_equal ['back\\slash'], r['search_matches']['back\\slash']
        assert_equal ['MatchItem 01'], r['search_matches']['MATCHITEM 01']
        assert_equal 25, r['empty_q_count']
        assert_equal 200, r['nomatch_status']
        assert r['nomatch_has_search_form']
        assert r['nomatch_has_clear']
        assert_equal 200, r['past_status']
        assert r['past_matches_p2'], 'expected past-the-end page to render last page'
        assert_equal 200, r['huge_status']
        assert r['huge_matches_p2'], 'expected huge page=10**30 to bound offset and render last page'
        assert r['capped_matches_p1'], 'expected capped count past-the-end to render page 1'
        assert_includes r['capped_summary'], '5+'
        assert_equal [200, 200, 200, 200, 200], r['hostile_statuses']
        refute r['metrics_has_search'], 'expected model without string/text columns to omit search form'
        assert_equal 3, r['page2_match_size']
        refute r['has_hidden_page_input'], 'state must stay in query string, never a hidden page input'
        assert_includes r['edit_href'], 'page=2'
        assert_includes r['edit_href'], 'sort=-title'
        assert_includes r['edit_href'], 'q=MatchItem'
        assert_includes r['update_action'], 'page=2'
        assert_equal 'MatchItem 00 Updated', r['updated_title']
        assert_includes r['update_redirect'], 'page=2'
        assert_includes r['update_redirect'], 'sort=-title'
        assert_includes r['update_redirect'], 'q=MatchItem'
        assert_includes r['delete_redirect'], 'page=2'
        assert_includes r['delete_redirect'], 'sort=-title'
        assert_includes r['delete_redirect'], 'q=MatchItem'
        assert_includes r['bulk_redirect'], 'page=2'
        assert_includes r['bulk_redirect'], 'sort=-title'
        assert_includes r['bulk_redirect'], 'q=MatchItem'
        assert_equal r['bulk_redirect'], r['none_ticked_redirect']
        assert r['bulk_deleted_only_one']
      end
    end
  end

  it 'generates v2 Mongoid index action and drives admin_list against a Mongoid::Criteria double' do
    capture_io { generate(:project, 'sample_project', "--root=#{@apptmp}", '-d=mongoid', '-e=erb') }
    project = "#{@apptmp}/sample_project"
    capture_io { generate(:admin_app, '-e=erb', "--root=#{project}") }
    acct_ctrl = File.read("#{project}/admin/controllers/accounts.rb")
    assert_includes acct_ctrl, 'admin_list(Account.all, sort: ["id", "name", "surname", "email"], search: ["name", "surname", "email"])'
    assert_includes acct_ctrl, '@accounts = @list.records'

    # Exercise the Mongoid branch of ListHelpers without requiring a live MongoDB server.
    fake_mongoid = Module.new
    fake_criteria_class = Class.new do
      attr_reader :klass, :selector, :order_spec, :skip_val, :limit_val, :options

      def initialize(klass, rows, selector: {}, order_spec: nil, skip_val: 0, limit_val: nil, skip_log: [])
        @klass = klass
        @rows = rows
        @selector = selector
        @order_spec = order_spec
        @options = order_spec ? { sort: order_spec } : {}
        @skip_val = skip_val
        @limit_val = limit_val
        @skip_log = skip_log
      end

      def any_of(clauses)
        self.class.new(@klass, @rows, selector: { '$or' => clauses }, order_spec: @order_spec, skip_val: @skip_val, limit_val: @limit_val, skip_log: @skip_log)
      end

      def order_by(spec)
        # Real Mongoid appends/merges into options[:sort] rather than replacing it.
        merged = (@order_spec || {}).merge(spec.transform_keys(&:to_s))
        self.class.new(@klass, @rows, selector: @selector, order_spec: merged, skip_val: @skip_val, limit_val: @limit_val, skip_log: @skip_log)
      end

      def reorder(spec)
        self.class.new(@klass, @rows, selector: @selector, order_spec: spec.transform_keys(&:to_s), skip_val: @skip_val, limit_val: @limit_val, skip_log: @skip_log)
      end

      def skip(num)
        @skip_log << num
        self.class.new(@klass, @rows, selector: @selector, order_spec: @order_spec, skip_val: num, limit_val: @limit_val, skip_log: @skip_log)
      end

      def limit(num)
        self.class.new(@klass, @rows, selector: @selector, order_spec: @order_spec, skip_val: @skip_val, limit_val: num, skip_log: @skip_log)
      end

      def collection
        rows = filtered_rows
        Struct.new(:rows) do
          def count_documents(_sel, limit: nil)
            limit ? [rows.size, limit].min : rows.size
          end
        end.new(rows)
      end

      def to_a
        sorted = filtered_rows
        if @order_spec
          sorted = sorted.sort do |a, b|
            cmp = 0
            @order_spec.each do |col, dir|
              va = a[col]
              vb = b[col]
              cmp = dir == :desc ? (vb <=> va) : (va <=> vb)
              break unless cmp.zero?
            end
            cmp
          end
        end
        sliced = sorted.drop(@skip_val)
        @limit_val ? sliced.first(@limit_val) : sliced
      end

      private

      def filtered_rows
        return @rows unless @selector['$or']

        @rows.select do |row|
          @selector['$or'].any? { |clause| clause.all? { |k, re| re.match?(row[k].to_s) } }
        end
      end
    end
    fake_mongoid.const_set(:Criteria, fake_criteria_class)
    fake_mongoid.const_set(:Document, Module.new)
    saved_mongoid = Object.const_get(:Mongoid) if Object.const_defined?(:Mongoid, false)
    Object.send(:remove_const, :Mongoid) if Object.const_defined?(:Mongoid, false)
    Object.const_set(:Mongoid, fake_mongoid)

    fake_model = Struct.new(:fields).new({ '_id' => true, 'title' => true, 'body' => true, 'position' => true, 'secret' => true })
    rows = (1..30).map { |i| { '_id' => i, 'title' => (i == 1 ? 'a.*(b)+[c]?^$\\' : "Doc #{i}"), 'body' => "Body #{i}", 'position' => (i <= 2 ? 1 : 31 - i) } }
    skip_log = []
    criteria = fake_criteria_class.new(fake_model, rows, skip_log: skip_log)

    host = Class.new do
      include Padrino::Admin::Helpers::ListHelpers
      attr_accessor :request
    end.new
    make_req = lambda do |get_hash|
      obj = Object.new
      obj.instance_variable_set(:@get, get_hash)
      obj.singleton_class.class_eval do
        define_method('GET') { @get } # rubocop:disable Naming/MethodName
      end
      obj
    end

    # Regex escaping on Mongoid search
    host.request = make_req.call({ 'q' => 'a.*(b)+[c]?^$\\' })
    res = host.admin_list(criteria, sort: %w[title body], search: %w[title body])
    assert_equal 1, res.records.size
    assert_equal 'a.*(b)+[c]?^$\\', res.records.first['title']

    # A search MongoDB refuses
    unmatchable = Object.new.tap { |title| title.define_singleton_method(:to_s) { raise Mongo::Error, 'bad regex' } }
    refused = fake_criteria_class.new(fake_model, [{ '_id' => 1, 'title' => unmatchable }])
    Padrino.logger.stubs(:error)
    fake_mongo = Module.new.tap { |mongo| mongo.const_set(:Error, Class.new(StandardError)) }
    saved_mongo = Object.send(:remove_const, :Mongo) if Object.const_defined?(:Mongo, false)
    Object.const_set(:Mongo, fake_mongo)
    assert host.admin_list(refused, search: %w[title]).search_failed?

    # A list that fills its last page has no next one, and a cut search keeps no space at its end
    host.request = make_req.call({ 'q' => "#{'a' * 199} b" })
    assert_equal 'a' * 199, host.admin_list(criteria, search: %w[title]).query
    host.request = make_req.call({ 'page' => '2' })
    refute_predicate host.admin_list(criteria, search: %w[title], per_page: 15), :has_next?

    # Unlisted sort falls back to _id desc; huge page skips oversized offset and clamps to page 2
    skip_log.clear
    host.request = make_req.call({ 'sort' => 'secret', 'page' => (10**30).to_s })
    res2 = host.admin_list(criteria, sort: %w[title body], search: %w[title body])
    assert_equal 2, res2.page
    assert_equal 5, res2.records.size
    assert_equal([5, 4, 3, 2, 1], res2.records.map { |r| r['_id'] })
    assert_nil res2.sort_col
    assert_equal 'none', res2.aria_sort('title')
    assert(skip_log.all? { |n| n < 1000 }, "expected huge page to avoid oversized skip, got #{skip_log.inspect}")

    # Pre-ordered Mongoid criteria keeps its own order (+ _id tie-breaker) when no sort param,
    # marks no header as sorted, and replaces order via reorder when sort param is given
    ordered_criteria = criteria.order_by(position: :asc)
    host.request = make_req.call({})
    res_scoped = host.admin_list(ordered_criteria, sort: %w[title position], search: %w[title])
    assert_nil res_scoped.sort_col
    assert_equal 'none', res_scoped.aria_sort('position')
    assert_equal 'none', res_scoped.aria_sort('title')
    assert_equal([1, 2, 30], res_scoped.records.first(3).map { |r| r['_id'] })

    host.request = make_req.call({ 'sort' => '-title' })
    res_replaced = host.admin_list(ordered_criteria, sort: %w[title position], search: %w[title])
    assert_equal 'title', res_replaced.sort_col
    assert_equal 'descending', res_replaced.aria_sort('title')
    assert_equal 'a.*(b)+[c]?^$\\', res_replaced.records.first['title']

    # Hostile inputs
    host.request = make_req.call({ 'page' => ['2'], 'sort' => { 'a' => 'title' }, 'q' => "Doc\0 1" })
    res3 = host.admin_list(criteria, sort: %w[title body], search: %w[title body])
    assert_equal 1, res3.page
    assert_equal 'Doc 1', res3.query
  ensure
    Object.send(:remove_const, :Mongoid) if Object.const_defined?(:Mongoid, false)
    Object.const_set(:Mongoid, saved_mongoid) if saved_mongoid
    Object.send(:remove_const, :Mongo) if fake_mongo && Object.const_defined?(:Mongo, false)
    Object.const_set(:Mongo, saved_mongo) if saved_mongo
  end

  it 'searches only text columns and sorts only by columns a database can put in order' do
    column = Struct.new(:name, :type, :array)
    columns = [column.new(:id, :uuid), column.new(:title, :string), column.new(:body, :text), column.new(:tags, :string, true),
               column.new(:rank, :integer), column.new(:price, :decimal), column.new(:at, :datetime), column.new(:ref, :uuid),
               column.new(:meta, :json), column.new(:doc, :xml), column.new(:place, :point), column.new(:raw, nil), column.new(:photo, :binary), column.new(:crypted_password, :string)]
    %i[activerecord sequel].each do |adapter|
      orm = Padrino::Admin::Generators::Orm.new('post', adapter, columns)
      assert_equal %w[title body], orm.searchable_columns
      assert_equal %w[id title body rank price at ref crypted_password], orm.sortable_columns
    end
  end

  it 'goes by what the database holds, not by the name or the reader of a column' do
    model = Class.new do
      define_singleton_method(:db_schema) do
        { id: { type: :integer, db_type: 'integer' }, title: { type: :string, db_type: 'text' }, essay: { type: nil, db_type: 'longtext' },
          tags: { type: nil, db_type: 'text[]' }, words: { type: :string, db_type: 'text[]' }, format: { type: :enum, db_type: 'text_format' }, pair: { type: :composite, db_type: 'text_pair' },
          token: { type: :string, db_type: 'text' } }
      end
      instance_variable_set(:@column_encryption_metadata, { token: true })
    end
    Object.const_set(:ListedPost, model)
    orm = Padrino::Admin::Generators::Orm.new('listed_post', :sequel)
    assert_equal %w[title essay], orm.searchable_columns
    assert_equal %w[id title essay format], orm.sortable_columns

    column = Struct.new(:name, :type)
    list_type = Struct.new(:type, :delimiter).new(:text, ',')
    columns = [column.new('id', :integer), column.new('title', :string), column.new('tags', :text), column.new('email', :string)]
    model.define_singleton_method(:columns) { columns }
    model.define_singleton_method(:type_for_attribute) { |name| name == 'tags' ? list_type : Object.new }
    model.define_singleton_method(:encrypted_attributes) { Set[:email] }
    orm = Padrino::Admin::Generators::Orm.new('listed_post', :activerecord)
    assert_equal %w[title], orm.searchable_columns
    assert_equal %w[id title], orm.sortable_columns
  ensure
    Object.send(:remove_const, :ListedPost) if Object.const_defined?(:ListedPost, false)
  end

  it 'says and logs that the database could not do a search, but does not hide errors of the app or of a list without a search' do
    skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'

    db = Sequel.sqlite
    db.create_table(:notes) { primary_key :id; String :title }
    notes = Class.new(Sequel::Model(db[:notes]))
    notes.create(title: 'One')
    failing = lambda do |error, only|
      notes.dataset.with_extend { define_method(:all) { sql.include?(only) ? raise(error, 'no operator') : super() } }
    end
    host = Class.new do
      include Padrino::Admin::Helpers::ListHelpers
      attr_accessor :request
    end.new
    query = { 'q' => 'One', 'page' => '3' }
    host.request = Object.new.tap { |request| request.define_singleton_method('GET') { query } } # rubocop:disable Naming/MethodName
    logged = []
    Padrino.logger.stubs(:error).with { |message| logged << message }

    list = host.admin_list(failing.call(Sequel::DatabaseError, 'LIKE'), search: %w[title])
    assert_empty list.records
    assert_equal [1, 0, 'One'], [list.page, list.total_count, list.query]
    assert_equal 1, logged.size
    assert_includes logged.first, 'title'
    assert_includes logged.first, 'no operator'

    assert list.search_failed?

    [Sequel::DatabaseDisconnectError, NameError].each do |error|
      search = -> { host.admin_list(failing.call(error, 'LIKE'), search: %w[title]) }
      error == NameError ? assert_raises(error, &search) : assert(search.call.search_failed?)
    end
    raised = assert_raises(Sequel::DatabaseError) { host.admin_list(failing.call(Sequel::DatabaseError, 'SELECT'), search: %w[title]) }
    assert_equal 'no operator', raised.message
    assert_raises(Sequel::DatabaseError) { host.admin_list(notes.where(typo: 1), search: %w[title]) }
    assert_equal 2, logged.size
    refute host.admin_list(notes, search: %w[title]).search_failed?
    query = {}
    assert_raises(Sequel::DatabaseError) { host.admin_list(failing.call(Sequel::DatabaseError, 'SELECT'), search: %w[title]) }
  end

  it 'preserves a scope own order on Sequel and Active Record until a valid sort param replaces it' do
    skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'

    # Sequel ordered scope: keeps :position ASC + :id ASC tie-breaker with no header marked sorted;
    # valid sort param replaces it.
    db = Sequel.sqlite
    db.create_table(:ranked_items) do
      primary_key :id
      String :title
      Integer :position
    end
    # Sorting by position alone, SQLite follows this index and gives ties in reverse.
    db.run('CREATE INDEX ranked_items_backwards ON ranked_items (position, id DESC)')
    ranked = Class.new(Sequel::Model(db[:ranked_items]))
    ranked.create(title: 'Charlie', position: 2)
    ranked.create(title: 'Alpha', position: 1)
    ranked.create(title: 'Beta', position: 1)

    host = Class.new do
      include Padrino::Admin::Helpers::ListHelpers
      attr_accessor :request
    end.new
    make_req = lambda do |get_hash|
      obj = Object.new
      obj.instance_variable_set(:@get, get_hash)
      obj.singleton_class.class_eval do
        define_method('GET') { @get } # rubocop:disable Naming/MethodName
      end
      obj
    end

    host.request = make_req.call({})
    seq_res = host.admin_list(ranked.order(:position), sort: %w[id title position])
    assert_nil seq_res.sort_col
    assert_equal 'none', seq_res.aria_sort('id')
    assert_equal 'none', seq_res.aria_sort('position')
    assert_equal %w[Alpha Beta Charlie], seq_res.records.map(&:title)

    host.request = make_req.call({ 'sort' => '-title' })
    seq_replaced = host.admin_list(ranked.order(:position), sort: %w[id title position])
    assert_equal 'title', seq_replaced.sort_col
    assert_equal 'descending', seq_replaced.aria_sort('title')
    assert_equal %w[Charlie Beta Alpha], seq_replaced.records.map(&:title)

    # Active Record: both explicit .order(:position) and default_scope { order(:position) }
    script = <<~'RUBY'
      require 'json'
      require 'active_record'
      require 'padrino-admin'
      ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
      ActiveRecord::Schema.verbose = false
      ActiveRecord::Schema.define do
        create_table(:items) { |t| t.string :title; t.integer :position }
        create_table(:contacts) { |t| t.string :phone; t.text :tags }
      end
      class PlainItem < ActiveRecord::Base
        self.table_name = 'items'
      end
      class DefaultScopedItem < ActiveRecord::Base
        self.table_name = 'items'
        default_scope { order(:position) }
      end
      class Contact < ActiveRecord::Base
        attribute :phone, Class.new(ActiveRecord::Type::String) { def serialize(value); value && value.delete('^0-9'); end }.new
        serialize :tags, coder: Class.new { def self.dump(list); raise 'not a list' unless list.is_a?(Array); list.join(' '); end; def self.load(text); text.to_s.split; end }
      end
      Contact.create!(phone: '555-0100', tags: %w[red blue])
      PlainItem.create!(title: 'Charlie', position: 2)
      PlainItem.create!(title: 'Alpha', position: 1)
      PlainItem.create!(title: 'Beta', position: 1)

      host = Class.new do
        include Padrino::Admin::Helpers::ListHelpers
        attr_accessor :request
      end.new
      make_req = lambda do |get_hash|
        obj = Object.new
        obj.instance_variable_set(:@get, get_hash)
        obj.singleton_class.class_eval { define_method('GET') { @get } }
        obj
      end

      host.request = make_req.call({})
      r_explicit = host.admin_list(PlainItem.order(:position), sort: %w[id title position])
      r_default  = host.admin_list(DefaultScopedItem.all, sort: %w[id title position])

      host.request = make_req.call({ 'sort' => '-title' })
      r_explicit_sorted = host.admin_list(PlainItem.order(:position), sort: %w[id title position])
      r_default_sorted  = host.admin_list(DefaultScopedItem.all, sort: %w[id title position])

      host.request = make_req.call({ 'page' => '2' })
      selected = host.admin_list(PlainItem.select('items.*, 1 AS one'), sort: %w[id], per_page: 2)

      host.request = make_req.call({ 'q' => 'l' })
      found = host.admin_list(PlainItem.all, search: %w[title], per_page: 1)
      host.request = make_req.call({ 'q' => 'Alpha' })
      refusing = PlainItem.all.extending do
        def to_a; to_sql.include?('LIKE') ? raise(ActiveRecord::StatementInvalid, 'no operator') : super; end
      end
      refused = host.admin_list(refusing, search: %w[title])

      broken = begin
        after_find = PlainItem.all.extending { def to_a; to_sql.include?('LIKE') ? raise(NameError, 'typo') : super; end }
        host.admin_list(after_find, search: %w[title])
      rescue NameError => e
        e.class.name
      end

      # Column names Active Record won't take in an order's string, the primary key's included.
      ActiveRecord::Base.connection.execute('CREATE TABLE libros ("código" INTEGER PRIMARY KEY, "título" TEXT, "first-name" TEXT)')
      class Libro < ActiveRecord::Base; self.primary_key = 'código'; end
      Libro.create!('título' => 'B', 'first-name' => 'x')
      Libro.create!('título' => 'A', 'first-name' => 'y')
      odd_names = [nil, 'título', '-título', '-first-name'].map do |column|
        host.request = make_req.call(column ? { 'sort' => column } : {})
        [host.admin_list(Libro.all, sort: %w[título first-name]).records.map(&:id), host.dup.tap { |other| other.remove_instance_variable(:@_admin_list) }.admin_list_params[:sort]]
      end

      converted = %w[phone tags].zip(%w[5501 blu]).map do |column, text|
        host.request = make_req.call({ 'q' => text })
        host.admin_list(Contact.all, search: [column]).records.size
      end

      puts "RESULTS #{JSON.generate(
        converted: converted, found: [found.records.size, found.total_count, found.has_next?], selected: [selected.records.size, selected.total_count],
        refused: [refused.records.size, refused.query, refused.search_failed?], broken: broken, odd_names: odd_names,
        explicit_titles: r_explicit.records.map(&:title),
        explicit_aria: [r_explicit.aria_sort('id'), r_explicit.aria_sort('position')],
        default_titles: r_default.records.map(&:title),
        default_aria: [r_default.aria_sort('id'), r_default.aria_sort('position')],
        explicit_sorted: r_explicit_sorted.records.map(&:title),
        default_sorted: r_default_sorted.records.map(&:title)
      )}"
    RUBY
    env = { 'RACK_ENV' => 'test', 'BUNDLE_GEMFILE' => ENV['BUNDLE_GEMFILE'] || File.expand_path('../../../Gemfile', __dir__) }
    out, err, status = Open3.capture3(env, RbConfig.ruby, '-rbundler/setup', '-e', script)
    results = out[/^RESULTS (.*)$/, 1]
    assert results, "#{status}\n#{out}\n#{err}"
    r = JSON.parse(results)
    assert_equal [1, 1], r['converted'], 'expected a search to reach the stored text of columns the model converts'
    assert_equal [1, 2, true], r['found'], 'expected the count to follow the search'
    assert_equal [0, 'Alpha', true], r['refused']
    assert_equal 'NameError', r['broken']
    assert_equal [[[2, 1], nil], [[2, 1], 'título'], [[1, 2], '-título'], [[2, 1], '-first-name']], r['odd_names']
    assert_equal [1, 3], r['selected'], 'expected a scope that selects its own columns to be counted'
    assert_equal %w[Alpha Beta Charlie], r['explicit_titles']
    assert_equal %w[none none], r['explicit_aria']
    assert_equal %w[Alpha Beta Charlie], r['default_titles']
    assert_equal %w[none none], r['default_aria']
    assert_equal %w[Charlie Beta Alpha], r['explicit_sorted']
    assert_equal %w[Charlie Beta Alpha], r['default_sorted']
  end

  it 'translates pagination summary and labels using admin locale files' do
    saved_locale = I18n.locale
    skip 'sqlite3 is only bundled on MRI' if RUBY_ENGINE == 'jruby'

    db = Sequel.sqlite
    db.create_table(:localized_items) do
      primary_key :id
      String :title
    end
    model = Class.new(Sequel::Model(db[:localized_items]))
    3.times { |i| model.create(title: "Item #{i + 1}") }

    mock_app do
      register Padrino::Admin
      helpers Padrino::Admin::Helpers::ViewHelpers
      helpers Padrino::Admin::Helpers::ListHelpers
      controllers :items do
        get(:many) do
          list = Padrino::Admin::Helpers::ListHelpers::Result.new(
            records: [1], page: 60, per_page: 25, total_count: 10_000, capped: true, has_next: true,
            query: nil, sort_col: nil, sort_dir: nil, default_sort: nil, sortable_columns: [], searchable_columns: []
          )
          admin_list_pagination(%i[items index], list)
        end
        get(:header) { admin_list_sort_header(%i[items index], :id, '<b>Id</b>', admin_list(model.dataset, sort: %w[id])) }
        get(:index) do
          list = admin_list(model.dataset, sort: %w[id title], per_page: 2)
          admin_list_pagination(%i[items index], list)
        end
      end
    end

    I18n.locale = :fr
    get '/items'
    assert_equal 200, last_response.status
    assert_includes last_response.body, "Affichage de 1\u20132 sur 3"
    assert_includes last_response.body, 'Précédent'
    assert_includes last_response.body, 'Suivant'
    assert_includes last_response.body, 'aria-label="Pagination"'
    assert_includes last_response.body, 'Page 1 / 2'
    get '/items/header'
    assert_includes last_response.body, '&lt;b&gt;Id&lt;/b&gt;'
    I18n.locale = :de
    get '/items/many'
    assert_includes last_response.body, "1.476\u20131.476 von 10.000+"
  ensure
    I18n.locale = saved_locale
  end
end
